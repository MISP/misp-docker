#!/bin/bash

sensitive_settings=(
    "MISP.redis_password"
    "Plugin.ZeroMQ_redis_password"
    "SimpleBackgroundJobs.redis_password"
    "SimpleBackgroundJobs.supervisor_password"
    "Plugin.S3_aws_secret_key"
    "Security.encryption_key"
    "GnuPG.password"
    "Security.salt"
    "Proxy.password"
)

# With DISABLE_PRINTING_PLAINTEXT_CREDENTIALS=true, a setting's value is hidden from the log if the setting
# is in sensitive_settings or its name ends in password, _key or salt, so a new secret is hidden as well.
is_sensitive_setting() {
    local setting="$1"
    [[ " ${sensitive_settings[*]} " == *" ${setting} "* ]] || [[ "${setting,,}" =~ (password|_key|salt)$ ]]
}

# Check whether passed env variables are defined
check_env_vars() {
    local required_vars=("$@")

    missing_vars=()
    for i in "${required_vars[@]}"
    do
        test -n "${!i:+y}" || missing_vars+=("$i")
    done
    if [ ${#missing_vars[@]} -ne 0 ]
    then
        echo "The following env variables are not set:"
        printf ' %q\n' "${missing_vars[@]}"
        exit 1
    fi
}

# SQL fragments that differ between MySQL/MariaDB and PostgreSQL
sql_string_literal() {
    # Hex avoids SQL-mode-dependent quote and backslash escaping.
    local hex
    hex=$(printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n')
    if [ "${DB_ENGINE}" = "mysql" ]; then
        printf "CONVERT(UNHEX('%s') USING utf8mb4)" "$hex"
    else
        printf "convert_from(decode('%s', 'hex'), 'UTF8')" "$hex"
    fi
}

sql_epoch_now() {
    if [ "${DB_ENGINE}" = "mysql" ]; then
        echo "UNIX_TIMESTAMP()"
    else
        echo "EXTRACT(EPOCH FROM NOW())::bigint"
    fi
}

# $1 = column assignments applied on conflict with the scheduled_tasks primary key
sql_upsert_clause() {
    if [ "${DB_ENGINE}" = "mysql" ]; then
        echo "ON DUPLICATE KEY UPDATE $1;"
    else
        echo "ON CONFLICT (id) DO UPDATE SET $1;"
    fi
}

# Kludgy alternative to using cake Admin getSetting.
setting_is_set_alt() {
    local setting="$1"
    local config_json=$(echo '<?php require_once "/var/www/MISP/app/Config/config.php"; echo json_encode($config, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES); ?>'|/usr/bin/php)
    local db_settings_enabled=$(jq -e 'getpath(("MISP.system_setting_db" | split("."))) // false' <<< $config_json)
    local setting_in_config_file=$(jq -e 'getpath(("'"$setting"'" | split("."))) != null' <<< $config_json)
    if $setting_in_config_file; then
        return 0
    elif $db_settings_enabled; then
        local setting_in_db=$(echo "SELECT CASE WHEN EXISTS(SELECT 1 FROM system_settings WHERE setting = '${setting}') THEN 1 ELSE 0 END;" | ${DB_CMD})
        if [[ "$setting_in_db" == "1" ]]; then
            return 0
        fi
    fi
    return 1
}

set_default_settings() {
    local settings_json="$1"
    local description="$2"

    for setting in $(jq -r 'keys[]' <<< $settings_json); do
        local default_value="$(jq -r '."'"$setting"'"["default_value"]' <<< $settings_json)"
        local command_args="$(jq -r '."'"$setting"'"["command_args"] // ""' <<< $settings_json)"

        set_safe_default "$setting" "$default_value" "$description" "$command_args"
    done
}

enforce_env_settings() {
    local settings_json="$1"
    local description="$2"
    for setting in $(jq -r 'keys[]' <<< $settings_json); do
        local default_value="$(jq -r '."'"$setting"'"["default_value"]' <<< $settings_json)"
        local command_args="$(jq -r '."'"$setting"'"["command_args"] // ""' <<< $settings_json)"
        local blank_protection="$(jq -r '."'"$setting"'"["blank_protection"] // false' <<< $settings_json)"
        local print_value="$default_value"
        if [[ "$DISABLE_PRINTING_PLAINTEXT_CREDENTIALS" == "true" ]] && is_sensitive_setting "$setting"; then
            print_value='<hidden>'
        fi

        if [[ "$blank_protection" != "true" || -n "$default_value" ]]; then
            echo "Enforcing $description setting '$setting' to env var or default value '$print_value'..."
            /var/www/MISP/app/Console/cake Admin setSetting -q $command_args "$setting" "$default_value"
        else
            echo "Not enforcing $description setting '$setting' as value is blank..."
        fi
    done
}

set_safe_default() {
    local setting="$1"
    local default_value="$2"
    local description="$3"
    local command_args="$4"

    if ! setting_is_set_alt "$setting"; then
        local print_value="$default_value"
        if [[ "$DISABLE_PRINTING_PLAINTEXT_CREDENTIALS" == "true" ]] && is_sensitive_setting "$setting"; then
            print_value='<hidden>'
        fi
        echo "Updating unset $description setting '$setting' to '$print_value'..."
        /var/www/MISP/app/Console/cake Admin setSetting -q $command_args "$setting" "$default_value"
    fi
}

init_settings() {
    local description="$1"
    local enforced="/etc/misp-docker/${description}.envars.json"
    local defaults="/etc/misp-docker/${description}.defaults.json"

    if [[ -e "$enforced" ]]; then
        echo "... enforcing env var settings"
        local settings_json="$(envsubst < $enforced)"
        enforce_env_settings "$settings_json" "$description"
    fi

    if [[ -e "$defaults" ]]; then
        echo "... checking for unset default settings"
        local settings_json="$(cat $defaults)"
        set_default_settings "$settings_json" "$description"
    fi
}

# Resolve a PHP constant name (e.g. LDAP_OPT_X_TLS_ALLOW) to its integer value, so it can be written
# as a number into config.php. Values that are already numeric are passed through unchanged.
resolve_php_constant() {
    local value="$1"

    if [[ "$value" =~ ^-?[0-9]+$ ]]; then
        echo "$value"
        return 0
    fi

    local resolved
    resolved=$(php -r 'echo defined($argv[1]) ? (int)constant($argv[1]) : "";' "$value")
    if [ -z "$resolved" ]; then
        echo "Unknown PHP constant: ${value}" >&2
        return 1
    fi

    echo "$resolved"
}
