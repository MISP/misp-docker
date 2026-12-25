#!/bin/bash

source /rest_client.sh
source /utilities.sh

# We now use envsubst for safe variable substitution with pseudo-json objects for env var enforcement
# envsubst won't evaluate anything like $() or conditional variable expansion so lets do that here
export PYTHON_BIN="$(which python3)"
export GPG_BINARY="$(which gpg)"
export SETTING_CONTACT="${MISP_CONTACT}"
export SETTING_EMAIL="${MISP_EMAIL}"
# Default kept here (rather than only in minimum_config.defaults.json) so
# envsubst - which has no ${VAR:-default} fallback of its own - still gets
# a usable value when MISP_OSUSER isn't set. Needed on platforms (e.g.
# OpenShift's arbitrary, per-namespace UID assignment) where nss_wrapper's
# posix_getpwuid() shim doesn't resolve for every code path that calls it,
# and MISP.osuser must instead be pinned to the raw UID string it falls
# back to - see AdminShell::__assertOsUserMayWrite() upstream.
export MISP_OSUSER="${MISP_OSUSER:-www-data}"

init_minimum_config() {
    # Temporarily disable DB to apply config file settings, reenable after if needed
    /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.system_setting_db" false
    init_settings "minimum_config"
}

init_configuration() {
    init_settings "db_enable"
    init_settings "initialisation"
}

init_workers() {
    echo "... starting background workers"
    stdbuf -oL supervisorctl start misp-workers:*
}

configure_gnupg() {
    if [ "$AUTOCONF_GPG" != "true" ]; then
        echo "... GPG auto configuration disabled"
        return
    fi

    export GPG_DIR=/var/www/MISP/.gnupg
    GPG_ASC=$GPG_DIR/gpg.asc
    GPG_TMP=/tmp/gpg.tmp

    if [ ! -f "${GPG_DIR}/trustdb.gpg" ]; then
        echo "... generating new GPG key in ${GPG_DIR}"
        cat >${GPG_TMP} <<GPGEOF
%echo Generating a basic OpenPGP key
Key-Type: RSA
Key-Length: 3072
Name-Real: MISP Admin
Name-Email: ${MISP_EMAIL}
Expire-Date: 0
Passphrase: $GPG_PASSPHRASE
%commit
%echo Done
GPGEOF
        mkdir -p ${GPG_DIR}
        gpg --homedir ${GPG_DIR} --gen-key --batch ${GPG_TMP}
        rm -f ${GPG_TMP}
    else
        echo "... found pre-generated GPG key in ${GPG_DIR}"
    fi

    # Fix permissions. No chown here: we're not root, and mkdir/gpg already
    # create these files owned by our own identity.
    find ${GPG_DIR} -type f -exec chmod 600 {} \;
    find ${GPG_DIR} -type d -exec chmod 700 {} \;

    if [ ! -f ${GPG_ASC} ]; then
        echo "... exporting GPG key"
        gpg --homedir ${GPG_DIR} --export --armor ${MISP_EMAIL} > ${GPG_ASC}

        # misp looks for hardcoded webroot path to show link in footer template
        ln -s ${GPG_ASC} /var/www/MISP/app/webroot/gpg.asc
    else
        echo "... found exported key ${GPG_ASC}"
    fi

    init_settings "gpg"
}

set_up_oidc() {
    if [[ "$OIDC_ENABLE" == "true" ]]; then
        if [[ -z "$OIDC_ROLES_MAPPING" ]]; then
            OIDC_ROLES_MAPPING="\"\""
        fi

        # Check required variables
        # OIDC_ISSUER may be empty
        check_env_vars OIDC_PROVIDER_URL OIDC_CLIENT_ID OIDC_ROLES_PROPERTY OIDC_ROLES_MAPPING OIDC_DEFAULT_ORG

        # Configure OIDC in MISP
        php /var/www/MISP/tests/modify_config.php modify "{
            \"Security\": {
                \"auth\": [\"OidcAuth.Oidc\"]
            }
        }" > /dev/null

        # Set OIDC authentication details in MISP
        php /var/www/MISP/tests/modify_config.php modify "{
            \"OidcAuth\": {
                \"provider_url\": \"${OIDC_PROVIDER_URL}\",
                ${OIDC_ISSUER:+\"issuer\": \"${OIDC_ISSUER}\",}
                \"client_id\": \"${OIDC_CLIENT_ID}\",
                \"client_secret\": \"${OIDC_CLIENT_SECRET}\",
                \"code_challenge_method\": \"${OIDC_CODE_CHALLENGE_METHOD}\",
                \"roles_property\": \"${OIDC_ROLES_PROPERTY}\",
                \"role_mapper\": ${OIDC_ROLES_MAPPING},
                \"default_org\": \"${OIDC_DEFAULT_ORG}\",
                \"mixedAuth\": ${OIDC_MIXEDAUTH},
                \"authentication_method\": \"${OIDC_AUTH_METHOD}\",
                \"redirect_uri\": \"${OIDC_REDIRECT_URI}\",
                \"disable_request_object\": \"${OIDC_DISABLE_REQUEST_OBJECT}\",
                \"disable_pushed_authorization_request\": \"${OIDC_DISABLE_PUSHED_AUTHORIZATION_REQUEST}\",
                \"skipProxy\": ${OIDC_SKIP_PROXY},
                \"allow_email_linking\": ${OIDC_ALLOW_EMAIL_LINKING},
                \"require_email_verified\": ${OIDC_REQUIRE_EMAIL_VERIFIED},
                \"update_user_role\": ${OIDC_UPDATE_USER_ROLE}  
            }
        }" > /dev/null

        # Check if OIDC_SCOPES is set and is an array
        if [[ "$(echo "$OIDC_SCOPES" | jq type -r)" == "array" ]]; then
            # Run the modify_config.php script to update OidcAuth configuration with the provided OIDC_SCOPES
            # The 'scopes' field will only be added if OIDC_SCOPES has a value
            php /var/www/MISP/tests/modify_config.php modify "{
                \"OidcAuth\": {
                    \"scopes\": ${OIDC_SCOPES}
                }
            }" > /dev/null
        fi

        # Set a custom label for the OIDC login button (shown when OIDC_MIXEDAUTH is enabled).
        # Enforced on every start: when unset, clear any previous value so MISP falls back to
        # its default ("Login with OIDC") instead of keeping a stale label.
        if [[ -n "${OIDC_LOGIN_TEXT}" ]]; then
            # JSON-encode the value so labels containing quotes/backslashes don't break the payload
            OIDC_LOGIN_TEXT_JSON=$(printf '%s' "${OIDC_LOGIN_TEXT}" | jq -Rs .)
        else
            OIDC_LOGIN_TEXT_JSON='""'
        fi
        php /var/www/MISP/tests/modify_config.php modify "{
            \"OidcAuth\": {
                \"login_button_text\": ${OIDC_LOGIN_TEXT_JSON}
            }
        }" > /dev/null

        # Set the custom logout URL for OIDC if it is defined
        if [[ -n "${OIDC_LOGOUT_URL}" ]]; then
            if [[ "${OIDC_LOGOUT_URL}" == *"?"* ]]; then
                OIDC_LOGOUT_URL_COMPLETE="${OIDC_LOGOUT_URL}&post_logout_redirect_uri=${BASE_URL}/users/login"
            else
                OIDC_LOGOUT_URL_COMPLETE="${OIDC_LOGOUT_URL}?post_logout_redirect_uri=${BASE_URL}/users/login"
            fi
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_custom_logout" "${OIDC_LOGOUT_URL_COMPLETE}"
        else
            echo "OIDC_LOGOUT_URL is not set"
        fi

        # Disable password confirmation as recommended in https://github.com/MISP/MISP/issues/8116
        /var/www/MISP/app/Console/cake Admin setSetting -q "Security.require_password_confirmation" false

        echo "... OIDC authentication enabled"

    else
        # Reset OIDC authentication settings to empty values
        php /var/www/MISP/tests/modify_config.php modify "{
            \"OidcAuth\": {
                \"provider_url\": \"\",
                \"issuer\": \"\",
                \"client_id\": \"\",
                \"client_secret\": \"\",
                \"code_challenge_method\": \"\",
                \"roles_property\": \"\",
                \"role_mapper\": \"\",
                \"default_org\": \"\",
                \"login_button_text\": \"\"
            }
        }" > /dev/null

        # Remove the line containing 'scopes' => from config.php
        # This prevents an empty scopes entry from being loaded in the configuration.
        sed -i "/'scopes' =>/d" /var/www/MISP/app/Config/config.php

        # Use sed to remove the OidcAuth.Oidc entry from the 'auth' array in the config.php
        sed -i "/'auth' =>/,/)/ { /0 => 'OidcAuth.Oidc',/d; }" /var/www/MISP/app/Config/config.php

        # Remove the custom logout URL
        sed -i "/'CustomAuth_custom_logout' =>/d" /var/www/MISP/app/Config/config.php

        # Re-enable password confirmation if necessary
        /var/www/MISP/app/Console/cake Admin setSetting -q "Security.require_password_confirmation" true

        echo "... OIDC authentication disabled"
    fi
}

set_up_apachesecureauth() {
    if [[ "$APACHESECUREAUTH_LDAP_ENABLE" != "true" ]]; then
        echo "... LDAP APACHESECUREAUTH authentication disabled"
        return
    fi


    if [ ! -z "$APACHESECUREAUTH_LDAP_OLD_VAR_DETECT" ]; then
        echo "WARNING: old variables used for APACHESECUREAUTH bloc in env file. Switch to the new naming convention."
    fi

    # Check required variables
    # APACHESECUREAUTH_LDAP_SEARCH_FILTER may be empty
    check_env_vars APACHESECUREAUTH_LDAP_APACHE_ENV APACHESECUREAUTH_LDAP_SERVER APACHESECUREAUTH_LDAP_STARTTLS APACHESECUREAUTH_LDAP_READER_USER APACHESECUREAUTH_LDAP_READER_PASSWORD APACHESECUREAUTH_LDAP_DN APACHESECUREAUTH_LDAP_SEARCH_ATTRIBUTE APACHESECUREAUTH_LDAP_FILTER APACHESECUREAUTH_LDAP_DEFAULT_ROLE_ID APACHESECUREAUTH_LDAP_DEFAULT_ORG APACHESECUREAUTH_LDAP_OPT_PROTOCOL_VERSION APACHESECUREAUTH_LDAP_OPT_NETWORK_TIMEOUT APACHESECUREAUTH_LDAP_OPT_REFERRALS

    php /var/www/MISP/tests/modify_config.php modify "{
        \"ApacheSecureAuth\": {
            \"apacheEnv\": \"${APACHESECUREAUTH_LDAP_APACHE_ENV}\",
            \"ldapServer\": \"${APACHESECUREAUTH_LDAP_SERVER}\",
            \"starttls\": ${APACHESECUREAUTH_LDAP_STARTTLS},
            \"ldapProtocol\": ${APACHESECUREAUTH_LDAP_OPT_PROTOCOL_VERSION},
            \"ldapNetworkTimeout\": ${APACHESECUREAUTH_LDAP_OPT_NETWORK_TIMEOUT},
            \"ldapReaderUser\": \"${APACHESECUREAUTH_LDAP_READER_USER}\",
            \"ldapReaderPassword\": \"${APACHESECUREAUTH_LDAP_READER_PASSWORD}\",
            \"ldapDN\": \"${APACHESECUREAUTH_LDAP_DN}\",
            \"ldapSearchFilter\": \"${APACHESECUREAUTH_LDAP_SEARCH_FILTER}\",
            \"ldapSearchAttribut\": \"${APACHESECUREAUTH_LDAP_SEARCH_ATTRIBUTE}\",
            \"ldapFilter\": ${APACHESECUREAUTH_LDAP_FILTER},
            \"ldapDefaultRoleId\": ${APACHESECUREAUTH_LDAP_DEFAULT_ROLE_ID},
            \"ldapDefaultOrg\": \"${APACHESECUREAUTH_LDAP_DEFAULT_ORG}\",
            \"ldapAllowReferrals\": ${APACHESECUREAUTH_LDAP_OPT_REFERRALS},
            \"ldapEmailField\": [\"${APACHESECUREAUTH_LDAP_EMAIL_FIELD}\"]
        }
    }" > /dev/null

    # Disable password confirmation as stated at https://github.com/MISP/MISP/issues/8116
    /var/www/MISP/app/Console/cake Admin setSetting -q "Security.require_password_confirmation" false
}

set_up_ldap() {
    if [[ "$LDAPAUTH_ENABLE" != "true" ]]; then
        echo "... LDAPAUTH authentication disabled"
        return
    fi

    # Check required variables
    # LDAPAUTH_LDAPSEARCHFILTER may be empty
    check_env_vars LDAPAUTH_LDAPSERVER LDAPAUTH_LDAPDN LDAPAUTH_LDAPREADERUSER LDAPAUTH_LDAPREADERPASSWORD LDAPAUTH_LDAPSEARCHATTRIBUTE LDAPAUTH_LDAPDEFAULTROLEID LDAPAUTH_LDAPDEFAULTORGID LDAPAUTH_LDAPEMAILFIELD LDAPAUTH_LDAPNETWORKTIMEOUT LDAPAUTH_LDAPPROTOCOL LDAPAUTH_LDAPALLOWREFERRALS LDAPAUTH_STARTTLS LDAPAUTH_MIXEDAUTH LDAPAUTH_UPDATEUSER LDAPAUTH_DEBUG LDAPAUTH_LDAPTLSREQUIRECERT LDAPAUTH_LDAPTLSCUSTOMCACERT LDAPAUTH_LDAPTLSCRLCHECK LDAPAUTH_LDAPTLSPROTOCOLMIN

    # This variable can be false or a string, but the value in the below json object handed to modify_config.php is unquoted,
    # so we quote the value if it's not true or false we to end up with a valid json object.
    if [[ ! "$LDAPAUTH_LDAPTLSCUSTOMCACERT" =~ ^(0|false|1|true)$ ]]; then
        LDAPAUTH_LDAPTLSCUSTOMCACERT="\"$LDAPAUTH_LDAPTLSCUSTOMCACERT\""
    fi

    # The LdapAuth plugin hands these three values straight to ldap_set_option(), which expects the
    # integer value of the PHP constant. A constant name written as a string is silently coerced to 0
    # (LDAP_OPT_X_TLS_NEVER / LDAP_OPT_X_TLS_CRL_NONE / no minimum protocol), so resolve the names to
    # their integer values here and emit them unquoted below.
    LDAPAUTH_LDAPTLSREQUIRECERT=$(resolve_php_constant "$LDAPAUTH_LDAPTLSREQUIRECERT") || exit 1
    LDAPAUTH_LDAPTLSCRLCHECK=$(resolve_php_constant "$LDAPAUTH_LDAPTLSCRLCHECK") || exit 1
    LDAPAUTH_LDAPTLSPROTOCOLMIN=$(resolve_php_constant "$LDAPAUTH_LDAPTLSPROTOCOLMIN") || exit 1

    php /var/www/MISP/tests/modify_config.php modify "{
        \"LdapAuth\": {
          \"ldapServer\": \"${LDAPAUTH_LDAPSERVER}\",
          \"ldapDn\": \"${LDAPAUTH_LDAPDN}\",
          \"ldapReaderUser\": \"${LDAPAUTH_LDAPREADERUSER}\",
          \"ldapReaderPassword\": \"${LDAPAUTH_LDAPREADERPASSWORD}\",
          \"ldapSearchFilter\": \"${LDAPAUTH_LDAPSEARCHFILTER}\",
          \"ldapSearchAttribute\": \"${LDAPAUTH_LDAPSEARCHATTRIBUTE}\",
          \"ldapEmailField\": [\"${LDAPAUTH_LDAPEMAILFIELD}\"],
          \"ldapNetworkTimeout\": ${LDAPAUTH_LDAPNETWORKTIMEOUT},
          \"ldapProtocol\": ${LDAPAUTH_LDAPPROTOCOL},
          \"ldapAllowReferrals\": ${LDAPAUTH_LDAPALLOWREFERRALS},
          \"starttls\": ${LDAPAUTH_STARTTLS},
          \"mixedAuth\": ${LDAPAUTH_MIXEDAUTH},
          \"ldapDefaultOrgId\": ${LDAPAUTH_LDAPDEFAULTORGID},
          \"ldapDefaultRoleId\": ${LDAPAUTH_LDAPDEFAULTROLEID},
          \"updateUser\": ${LDAPAUTH_UPDATEUSER},
          \"debug\": ${LDAPAUTH_DEBUG},
          \"ldapTlsRequireCert\": ${LDAPAUTH_LDAPTLSREQUIRECERT},
          \"ldapTlsCustomCaCert\": ${LDAPAUTH_LDAPTLSCUSTOMCACERT},
          \"ldapTlsCrlCheck\": ${LDAPAUTH_LDAPTLSCRLCHECK},
          \"ldapTlsProtocolMin\": ${LDAPAUTH_LDAPTLSPROTOCOLMIN}
       }
    }" > /dev/null

    # Optional, so only written when set: a value configured in config.php by
    # other means is left alone. Names the server variable holding the address
    # LdapAuth header authentication checks against its trusted proxies; with
    # NGINX_X_FORWARDED_FOR=true that is REALIP_REMOTE_ADDR, as REMOTE_ADDR
    # then holds the client's address.
    if [[ -n "$LDAPAUTH_LDAPHEADERAUTHPROXYADDRVARIABLE" ]]; then
        if [[ ! "$LDAPAUTH_LDAPHEADERAUTHPROXYADDRVARIABLE" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            echo "LDAPAUTH_LDAPHEADERAUTHPROXYADDRVARIABLE must be a server variable name, e.g. REALIP_REMOTE_ADDR" >&2
            exit 1
        fi
        php /var/www/MISP/tests/modify_config.php modify "{
            \"LdapAuth\": {
              \"ldapHeaderAuthProxyAddrVariable\": \"${LDAPAUTH_LDAPHEADERAUTHPROXYADDRVARIABLE}\"
            }
        }" > /dev/null
    fi

    # Configure LdapAuth in MISP
    php /var/www/MISP/tests/modify_config.php modify "{
            \"Security\": {
                \"auth\": [\"LdapAuth.Ldap\"]
            }
        }" > /dev/null


    # Disable password confirmation as stated at https://github.com/MISP/MISP/issues/8116
    /var/www/MISP/app/Console/cake Admin setSetting -q "Security.require_password_confirmation" false
}

set_up_aad() {
    if [[ "$AAD_ENABLE" != "true" ]]; then
        echo "... Entra (AzureAD) authentication disabled"
        return
    fi

    # Check required variables
    check_env_vars AAD_CLIENT_ID AAD_TENANT_ID AAD_CLIENT_SECRET AAD_REDIRECT_URI AAD_PROVIDER AAD_PROVIDER_USER AAD_MISP_ORGADMIN AAD_MISP_SITEADMIN AAD_CHECK_GROUPS

    # Note: Not necessary to edit bootstrap.php to load AadAuth Cake plugin because
    # existing loadAll() call in bootstrap.php already loads all available Cake plugins

    # Set auth mechanism to AAD in config.php file
    php /var/www/MISP/tests/modify_config.php modify "{
        \"Security\": {
            \"auth\": [\"AadAuth.AadAuthenticate\"]
        }
    }" > /dev/null

    # Configure AAD auth settings from environment variables in config.php file
    php /var/www/MISP/tests/modify_config.php modify "{
        \"AadAuth\": {
            \"client_id\": \"${AAD_CLIENT_ID}\",
            \"ad_tenant\": \"${AAD_TENANT_ID}\",
            \"client_secret\": \"${AAD_CLIENT_SECRET}\",
            \"redirect_uri\": \"${AAD_REDIRECT_URI}\",
            \"auth_provider\": \"${AAD_PROVIDER}\",
            \"auth_provider_user\": \"${AAD_PROVIDER_USER}\",
            \"auth_property_name\": \"${AAD_AUTH_PROPERTY_NAME:-userPrincipalName}\",
            \"misp_user\": \"${AAD_MISP_USER}\",
            \"misp_orgadmin\": \"${AAD_MISP_ORGADMIN}\",
            \"misp_siteadmin\": \"${AAD_MISP_SITEADMIN}\",
            \"check_ad_groups\": ${AAD_CHECK_GROUPS}
        }
    }" > /dev/null

    # Disable self-management, username change, and password change to prevent users from circumventing AAD login flow
    # Recommended per https://github.com/MISP/MISP/blob/2.4/app/Plugin/AadAuth/README.md
    /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.disableUserSelfManagement" true
    /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.disable_user_login_change" true
    /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.disable_user_password_change" true

    # Disable password confirmation as stated at https://github.com/MISP/MISP/issues/8116
    /var/www/MISP/app/Console/cake Admin setSetting -q "Security.require_password_confirmation" false
}

set_up_custom_auth() {
    if [[ "$CUSTOM_AUTH_ENABLE" == "true" ]]; then
        # OPTIONAL:
        # - CUSTOM_AUTH_HEADER
        # - CUSTOM_AUTH_USE_HEADER_NAMESPACE
        # - CUSTOM_AUTH_REQUIRED
        # - CUSTOM_AUTH_HEADER_NAMESPACE
        # - CUSTOM_AUTH_NAME
        # - CUSTOM_AUTH_DISABLE_LOGOUT
        # - CUSTOM_AUTH_ONLY_ALLOW_SOURCE
        # - CUSTOM_AUTH_CUSTOM_PASSWORD_RESET
        # - CUSTOM_AUTH_CUSTOM_LOGOUT

        # Configure CustomAuth in MISP
        /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_enable" true

        if [[ -n "$CUSTOM_AUTH_HEADER" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_header" "${CUSTOM_AUTH_HEADER}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_header"
        fi

        if [[ -n "$CUSTOM_AUTH_USE_HEADER_NAMESPACE" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_use_header_namespace" "${CUSTOM_AUTH_USE_HEADER_NAMESPACE}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_use_header_namespace" true
        fi

        if [[ -n "$CUSTOM_AUTH_REQUIRED" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_required" "${CUSTOM_AUTH_REQUIRED}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_required" false
        fi

        if [[ -n "$CUSTOM_AUTH_HEADER_NAMESPACE" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_header_namespace" "${CUSTOM_AUTH_HEADER_NAMESPACE}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_header_namespace" "HTTP_"
        fi

        if [[ -n "$CUSTOM_AUTH_NAME" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_name" "${CUSTOM_AUTH_NAME}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_name" "External Authentication"
        fi

        if [[ -n "$CUSTOM_AUTH_DISABLE_LOGOUT" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_disable_logout" "${CUSTOM_AUTH_DISABLE_LOGOUT}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_disable_logout" false
        fi

        if [[ -n "$CUSTOM_AUTH_ONLY_ALLOW_SOURCE" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_only_allow_source" "${CUSTOM_AUTH_ONLY_ALLOW_SOURCE}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_only_allow_source"
        fi

        if [[ -n "$CUSTOM_AUTH_CUSTOM_PASSWORD_RESET" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_custom_password_reset" "${CUSTOM_AUTH_CUSTOM_PASSWORD_RESET}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_custom_password_reset"
        fi

        if [[ -n "$CUSTOM_AUTH_CUSTOM_LOGOUT" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_custom_logout" "${CUSTOM_AUTH_CUSTOM_LOGOUT}"
        else
            /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_custom_logout"
        fi

        # normally users need to enter their password on updating their profile even if they are using external authentication, which can be problematic if the password is not known due to external management. Disable this confirmation as recommended.
        /var/www/MISP/app/Console/cake Admin setSetting -q "Security.require_password_confirmation" false
        # Disable auth logging as it doesn't add much value when using external authentication. Otherwise each single request triggers a authentication log entry.
        /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.log_auth" false

        echo "... CUSTOM_AUTH authentication enabled"

    else
        /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_enable" false
        /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_header"
        /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_use_header_namespace" true
        /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_required" false
        /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_header_namespace" "HTTP_"
        /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_only_allow_source"
        /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_name" "External Authentication"
        /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.CustomAuth_disable_logout" false
        /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_custom_password_reset"
        if [[ "$OIDC_ENABLE" != "true" || -z "${OIDC_LOGOUT_URL:-}" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q -n "Plugin.CustomAuth_custom_logout"
        fi
        # Re-enable settings if no other external auth is on, they have no local password
        if [[ "$OIDC_ENABLE" != "true" && "$APACHESECUREAUTH_LDAP_ENABLE" != "true" && "$LDAPAUTH_ENABLE" != "true" && "$AAD_ENABLE" != "true" ]]; then
            /var/www/MISP/app/Console/cake Admin setSetting -q "Security.require_password_confirmation" true
        fi
        /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.log_auth" true

        echo "... CUSTOM_AUTH authentication disabled"
    fi
}

set_up_session() {
    local cookie_secure=true
    case "${BASE_URL}" in
        http://*)
            cookie_secure=false
            ;;
    esac

    # Command to modify MISP session configuration
    php /var/www/MISP/tests/modify_config.php modify "{
        \"Session\": {
            \"timeout\": ${PHP_SESSION_TIMEOUT},
            \"cookieTimeout\": ${PHP_SESSION_COOKIE_TIMEOUT},
            \"defaults\": \"${PHP_SESSION_DEFAULTS}\",
            \"autoRegenerate\": ${PHP_SESSION_AUTO_REGENERATE},
            \"checkAgent\": ${PHP_SESSION_CHECK_AGENT},
            \"ini\": {
                \"session.cookie_secure\": ${cookie_secure},
                \"session.cookie_domain\": \"${PHP_SESSION_COOKIE_DOMAIN}\",
                \"session.cookie_samesite\": \"${PHP_SESSION_COOKIE_SAMESITE}\"
            }
        }
    }" > /dev/null

    echo "... Session configured"
}

set_up_proxy() {
    if [[ "$PROXY_ENABLE" == "true" ]]; then
        echo "... configuring proxy settings"
        init_settings "proxy"
    else
        echo "... Proxy disabled"
    fi
}

apply_updates() {
    # Disable 'ZeroMQ_enable' to get better logs when applying updates
    # /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.ZeroMQ_enable" false
    # Run updates (strip colors since output might end up in a log)
    /var/www/MISP/app/Console/cake Admin runUpdates | stdbuf -oL sed -r "s/[[:cntrl:]]\[[0-9]{1,3}m//g"
    # Re-enable 'ZeroMQ_enable'
    # /var/www/MISP/app/Console/cake Admin setSetting -q "Plugin.ZeroMQ_enable" true
}

init_user() {
    # Create the main user if it is not there already
    /var/www/MISP/app/Console/cake user init -q > /dev/null 2>&1

    echo "UPDATE $MYSQL_DATABASE.users SET email = \"${ADMIN_EMAIL}\" WHERE id = 1;" | ${MYSQL_CMD}

    if [ ! -z "$ADMIN_ORG" ]; then
        echo "... setting admin org to '${ADMIN_ORG}'"
        echo "UPDATE $MYSQL_DATABASE.organisations SET name = \"${ADMIN_ORG}\" where id = 1;" | ${MYSQL_CMD}
        /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.org" "${ADMIN_ORG}"
    fi

    if [ ! -z "$ADMIN_ORG_UUID" ]; then
        echo "... setting admin org uuid to '${ADMIN_ORG_UUID}'"
        echo "UPDATE $MYSQL_DATABASE.organisations SET uuid = \"${ADMIN_ORG_UUID}\" where id = 1;" | ${MYSQL_CMD}
    fi

    if [ -n "$ADMIN_KEY" ]; then
        ADMIN_KEY_ALREADY_SET=$($MYSQL_CMD -N -s -e 'SELECT authkey FROM auth_keys WHERE user_id = 1 AND (expiration = 0 OR expiration > UNIX_TIMESTAMP());' |
            php -r '$match = false; while (($hash = fgets(STDIN)) !== false) { $match = $match || password_verify(getenv("ADMIN_KEY"), trim($hash)); } echo (int) $match;')
        if [ "$ADMIN_KEY_ALREADY_SET" = "1" ]; then
            echo "... configured admin key already active, not changing"
        else
            if [ "$DISABLE_PRINTING_PLAINTEXT_CREDENTIALS" == "true" ]; then
                echo "... setting admin key from environment variable"
            else
                echo "... setting admin key to '${ADMIN_KEY}'"
            fi
            CHANGE_CMD=(/var/www/MISP/app/Console/cake User change_authkey 1 "${ADMIN_KEY}")
        fi
    elif [ -z "$ADMIN_KEY" ] && [ "$AUTOGEN_ADMIN_KEY" == "true" ]; then
        HAS_VALID_KEY=$($MYSQL_CMD -N -s -e 'SELECT EXISTS(SELECT 1 FROM auth_keys WHERE user_id = 1 AND (expiration = 0 OR expiration > UNIX_TIMESTAMP()));')
	    if (( HAS_VALID_KEY == 0 )); then
            echo "... regenerating admin key (set \$ADMIN_KEY if you want it to change)"
            CHANGE_CMD=(/var/www/MISP/app/Console/cake User change_authkey 1)
	    else
	        echo "... valid admin key for admin user found, not changing"
	fi
    else
        echo "... admin user key auto generation disabled"
    fi

    if [[ -v CHANGE_CMD[@] ]]; then
        ADMIN_KEY=$("${CHANGE_CMD[@]}" | awk 'END {print $NF; exit}')
        if [ "$DISABLE_PRINTING_PLAINTEXT_CREDENTIALS" == "true" ]; then
            echo "... admin user key set"
        else
            echo "... admin user key set to '${ADMIN_KEY}'"
        fi
    fi

    if [ ! -z "$ADMIN_PASSWORD" ]; then
        if [ "$DISABLE_PRINTING_PLAINTEXT_CREDENTIALS" == "true" ]; then
            echo "... setting admin password from environment variable"
        else
            echo "... setting admin password to '${ADMIN_PASSWORD}'"
        fi
        PASSWORD_POLICY=$(/var/www/MISP/app/Console/cake Admin getSetting "Security.password_policy_complexity" | jq ".value" -r)
        PASSWORD_LENGTH=$(/var/www/MISP/app/Console/cake Admin getSetting "Security.password_policy_length" | jq ".value" -r)
        /var/www/MISP/app/Console/cake Admin setSetting -q "Security.password_policy_length" 1
        /var/www/MISP/app/Console/cake Admin setSetting -q "Security.password_policy_complexity" '/.*/'
        /var/www/MISP/app/Console/cake User change_pw "${ADMIN_EMAIL}" "${ADMIN_PASSWORD}"
        /var/www/MISP/app/Console/cake Admin setSetting -q "Security.password_policy_complexity" "${PASSWORD_POLICY}"
        /var/www/MISP/app/Console/cake Admin setSetting -q "Security.password_policy_length" "${PASSWORD_LENGTH}"
    else
        echo "... setting admin password skipped"
    fi
    echo "UPDATE $MYSQL_DATABASE.users SET change_pw = 0 WHERE id = 1;" | ${MYSQL_CMD}
}

apply_critical_fixes() {
    init_settings "critical"

    # Kludge for handling Security.auth array.  Unrecognised by tools like cake admin setsetting.
    local config_json=$(echo '<?php require_once "/var/www/MISP/app/Config/config.php"; echo json_encode($config, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES); ?>'|/usr/bin/php)
    if $(echo $config_json |jq -e 'getpath(("Security.auth" | split("."))) == null'); then
        echo "Updating unset critical setting 'Security.auth' to 'Array()'..."
        php /var/www/MISP/tests/modify_config.php modify "{
            \"Security\": {
                \"auth\": {}
            }
        }" > /dev/null
    fi
}

apply_optional_fixes() {
    init_settings "optional"
}

apply_storage_settings() {
    if [[ -n "$S3_ACCESS_KEY" && -n "$S3_SECRET_KEY" && -n "$S3_BUCKET" && -n "$S3_ENDPOINT" ]]; then
        init_settings "s3"
    fi
}

# Some settings return a value from cake Admin getSetting even if not set in config.php and database.
# This means we cannot rely on that tool which inspects both db and file.
# Leaving this here though in case the serverSettings model for those odd settings is fixed one day.
#setting_is_set() {
#    local setting="$1"
#    local current_value="$(/var/www/MISP/app/Console/cake Admin getSetting $setting)"
#    local error_value="$(jq -r '.errorMessage' <<< $current_value)"
#
#    if [[ "$current_value" =~ ^\{.*\}$ && "$error_value" != "Value not set." && "$error_value" != Invalid* ]]; then
#       return 0
#    else
#       return 1
#    fi
#}

update_components() {
    UPDATE_CMD=(/var/www/MISP/app/Console/cake)
    RUN_IN_BACKGROUND=false
    if [ ! -z "${DB_ALREADY_INITIALISED}" ]; then
        if [[ "$ENABLE_BACKGROUND_UPDATES" = "true" ]]; then
            echo "... updates will run in the background"
            RUN_IN_BACKGROUND=true
        fi
    fi
    if [[ "$RUN_IN_BACKGROUND" = "true" ]]; then
        (
            "${UPDATE_CMD[@]}" Admin updateGalaxies
            "${UPDATE_CMD[@]}" Admin updateTaxonomies
            "${UPDATE_CMD[@]}" Admin updateWarningLists
            "${UPDATE_CMD[@]}" Admin updateNoticeLists
            "${UPDATE_CMD[@]}" Admin updateObjectTemplates "$CRON_USER_ID"
        ) &
    else
        "${UPDATE_CMD[@]}" Admin updateGalaxies
        "${UPDATE_CMD[@]}" Admin updateTaxonomies
        "${UPDATE_CMD[@]}" Admin updateWarningLists
        "${UPDATE_CMD[@]}" Admin updateNoticeLists
        "${UPDATE_CMD[@]}" Admin updateObjectTemplates "$CRON_USER_ID"
    fi
}

update_ca_certificates() {
    # Updating the system-wide CA trust store requires root, which we no
    # longer have. Custom CAs must be baked into the image at build time
    # instead (see README). This is a no-op everywhere except for anyone
    # still explicitly running the container as root.
    if [[ "$(id -u)" -eq 0 ]]; then
        update-ca-certificates
    fi
    # Enforce MISP permissions (see init_misp.sh) has already locked these
    # down to 0550 by the time this runs - make them writable again first,
    # same as the bootstrap.php/database.php handling above.
    chmod +w /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/cacert.pem /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/etag.txt 2>/dev/null || true
    if [[ "$DISABLE_CA_REFRESH" = "true" ]]; then
        echo "Updating /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/cacert.pem using local data..."
        cp /etc/ssl/certs/ca-certificates.crt /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/cacert.pem
    else
        # This used to be a blind, unbounded curl - on a host with no
        # outbound internet access it hangs until the OS's own TCP timeout
        # (well over a minute), which alone can blow the pod's startup
        # probe budget and put it in a restart loop before it ever gets a
        # chance to fail. Bound both the connection and the whole request,
        # and fall back to the local (build-time) bundle rather than
        # leaving cacert.pem untouched if the remote isn't reachable.
        echo "Updating /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/cacert.pem using curl data..."
        if ! curl -s --connect-timeout 3 --max-time 10 --etag-compare /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/etag.txt --etag-save /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/etag.txt https://curl.se/ca/cacert.pem -o /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/cacert.pem; then
            echo "... curl.se unreachable, falling back to local data for cacert.pem..."
            cp /etc/ssl/certs/ca-certificates.crt /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/cacert.pem
        fi
    fi
    chmod 0550 /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/cacert.pem /var/www/MISP/app/Lib/cakephp/lib/Cake/Config/etag.txt 2>/dev/null || true
}

configure_misp_guard_ca() {
    if [[ "$COMPOSE_PROFILES" = "misp-guard" ]]; then
        echo "... configuring misp-guard CA certificate"
        # Only possible when still running as root; misp-guard's own
        # entrypoint already writes this file world-readable otherwise.
        if [[ "$(id -u)" -eq 0 ]]; then
            chown www-data:www-data /usr/local/share/ca-certificates/misp_guard/mitmproxy-ca.pem
        fi
        /var/www/MISP/app/Console/cake Admin setSetting -q "MISP.ca_path" "/usr/local/share/ca-certificates/misp_guard/mitmproxy-ca.pem"
    fi
}

create_sync_servers() {
    if [ -z "$ADMIN_KEY" ]; then
        echo "... admin key auto configuration is required to configure sync servers"
        return
    fi

    SPLITTED_SYNCSERVERS=$(echo $SYNCSERVERS | tr ',' '\n')
    for ID in $SPLITTED_SYNCSERVERS; do
        DATA="SYNCSERVERS_${ID}_DATA"

        # Validate #1
        NAME=$(echo "${!DATA}" | jq -r '.name')
        if [[ -z $NAME ]]; then
            echo "... error missing sync server name"
            continue
        fi

        # Skip sync server if we can
        echo "... searching sync server ${NAME}"
        SERVER_ID=$(get_server ${BASE_URL} ${ADMIN_KEY} ${NAME})
        if [[ -n "$SERVER_ID" ]]; then
            echo "... found existing sync server ${NAME} with id ${SERVER_ID}"
            continue
        fi

        # Validate #2
        UUID=$(echo "${!DATA}" | jq -r '.remote_org_uuid')
        if [[ -z "$UUID" ]]; then
            echo "... error missing sync server remote_org_uuid"
            continue
        fi

        # Get remote organization
        echo "... searching remote organization ${UUID}"
        ORG_ID=$(get_organization ${BASE_URL} ${ADMIN_KEY} ${UUID})
        if [[ -z "$ORG_ID" ]]; then
            # Add remote organization if missing
            echo "... adding missing organization ${UUID}"
            add_organization ${BASE_URL} ${ADMIN_KEY} ${NAME} false ${UUID} > /dev/null
            ORG_ID=$(get_organization ${BASE_URL} ${ADMIN_KEY} ${UUID})
        fi

        # Add sync server
        echo "... adding new sync server ${NAME} with organization id ${ORG_ID}"
        JSON_DATA=$(echo "${!DATA}" | jq --arg org_id ${ORG_ID} 'del(.remote_org_uuid) | . + {remote_org_id: $org_id} | del(..|select(. == ""))')
        add_server ${BASE_URL} ${ADMIN_KEY} "$JSON_DATA" > /dev/null
    done
}

convert_cron_to_seconds() {
    local expr="$1"

    # Match "*/N * * * *" -> every N minutes
    if [[ "$expr" =~ ^\*/([0-9]+)\ \*\ \*\ \*\ \*$ ]]; then
        echo "$(( ${BASH_REMATCH[1]} * 60 ))"
        return
    fi

    # Match "* */N * * *" -> every N hours
    if [[ "$expr" =~ ^\*\ \*/([0-9]+)\ \*\ \*\ \*$ ]]; then
        echo "$(( ${BASH_REMATCH[1]} * 3600 ))"
        return
    fi

    # Default fallback -> warn and use 86400 (daily)
    echo "WARNING: Unrecognized cron pattern '$expr', using default 86400 seconds (daily)" >&2
    echo "86400"
}

create_default_scheduled_tasks() {
    # Create default scheduled tasks

    if [[ "$CRON_PULLALL" =~ ^([0-9]+)$ ]]; then
        # Already seconds
        PULLALL_INTERVAL="$CRON_PULLALL"
    else
        # Convert old cron format
        PULLALL_INTERVAL="$(convert_cron_to_seconds "$CRON_PULLALL")"
    fi

    if [[ "$CRON_PUSHALL" =~ ^([0-9]+)$ ]]; then
        # Already seconds
        PUSHALL_INTERVAL="$CRON_PUSHALL"
    else
        # Convert old cron format
        PUSHALL_INTERVAL="$(convert_cron_to_seconds "$CRON_PUSHALL")"
    fi

    echo "INSERT INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, params, enabled, next_execution_time, message) \
        VALUES (1, 'Feed', $FETCH_FEED_INTERVAL, 'Daily fetch of all Feeds', $CRON_USER_ID, 'fetch', 'all', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID, timer=$FETCH_FEED_INTERVAL;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, params, enabled, next_execution_time, message) \
        VALUES (2, 'Feed', $CACHE_FEED_INTERVAL, 'Daily cache of all Feeds', $CRON_USER_ID, 'cache', 'all,all', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID, timer=$CACHE_FEED_INTERVAL;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, params, enabled, next_execution_time, message) \
        VALUES (3, 'Server', $PULLALL_INTERVAL, 'Daily pull of all Servers', $CRON_USER_ID, 'pull', 'all,full', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID, timer=$PULLALL_INTERVAL;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, params, enabled, next_execution_time, message) \
        VALUES (4, 'Server', $PUSHALL_INTERVAL, 'Daily push of all Servers', $CRON_USER_ID, 'push', 'all,full', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID, timer=$PUSHALL_INTERVAL;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, enabled, next_execution_time, message) \
        VALUES (5, 'Admin', 86400, 'Daily update of Galaxies', $CRON_USER_ID, 'updateGalaxies', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, enabled, next_execution_time, message) \
        VALUES (6, 'Admin', 86400, 'Daily update of Taxonomies', $CRON_USER_ID, 'updateTaxonomies', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, enabled, next_execution_time, message) \
        VALUES (7, 'Admin', 86400, 'Daily update of Warninglists', $CRON_USER_ID, 'updateWarningLists', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, enabled, next_execution_time, message) \
        VALUES (8, 'Admin', 86400, 'Daily update of Noticelists', $CRON_USER_ID, 'updateNoticeLists', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID;" | ${MYSQL_CMD}
    echo "INSERT IGNORE INTO $MYSQL_DATABASE.scheduled_tasks (id, type, timer, description, user_id, action, enabled, next_execution_time, message) \
        VALUES (9, 'Admin', 86400, 'Daily update of Object Templates', $CRON_USER_ID, 'updateObjectTemplates', 1, 0, '') \
        ON DUPLICATE KEY UPDATE user_id=$CRON_USER_ID;" | ${MYSQL_CMD}
}

print_version() {
    VERSION_FILE="/var/www/MISP/VERSION.json"
    if [[ -f "$VERSION_FILE" ]]; then
        VERSION=$(jq -r '"\(.major).\(.minor).\(.hotfix)"' ${VERSION_FILE})
    else
        VERSION="unknown"
    fi
    echo "MISP | Version: ${VERSION}"
}

echo "MISP | Update CA certificates ..." && update_ca_certificates

echo "MISP | Apply minimum configuration directives ..." && init_minimum_config

echo "MISP | Initialize configuration ..." && init_configuration

echo "MISP | Initialize workers ..." && init_workers

echo "MISP | Apply DB updates ..." && apply_updates

echo "MISP | Configure GPG key ..." && configure_gnupg

echo "MISP | Init default user and organization ..." && init_user

echo "MISP | Resolve critical issues ..." && apply_critical_fixes

echo "MISP | Start component updates ..." && update_components

echo "MISP | Resolve non-critical issues ..." && apply_optional_fixes

echo "MISP | Configure storage ..." && apply_storage_settings

echo "MISP | Create sync servers ..." && create_sync_servers

echo "MISP | Set Up OIDC ..." && set_up_oidc

echo "MISP | Set Up apachesecureauth ..." && set_up_apachesecureauth

echo "MISP | Set Up LDAP ..." && set_up_ldap

echo "MISP | Set Up AAD ..." && set_up_aad

echo "MISP | Set Up CustomAuth ..." && set_up_custom_auth

echo "MISP | Set Up Session ..." && set_up_session

echo "MISP | Set Up Proxy ..." && set_up_proxy

echo "MISP | Create default Scheduled Tasks ..." && create_default_scheduled_tasks

echo "MISP | Configure misp-guard CA certificate ..." && configure_misp_guard_ca

echo "MISP | Mark instance live" && print_version

/var/www/MISP/app/Console/cake Admin live 1
