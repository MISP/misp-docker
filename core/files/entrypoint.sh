#!/bin/bash

# export env variables again so they are not mandatory in docker-compose.yml in a backward compatible manner
export NUM_WORKERS_DEFAULT=${NUM_WORKERS_DEFAULT:-${WORKERS:-5}}
export NUM_WORKERS_PRIO=${NUM_WORKERS_PRIO:-${WORKERS:-5}}
export NUM_WORKERS_EMAIL=${NUM_WORKERS_EMAIL:-${WORKERS:-5}}
export NUM_WORKERS_UPDATE=${NUM_WORKERS_UPDATE:-${WORKERS:-1}}
export NUM_WORKERS_CACHE=${NUM_WORKERS_CACHE:-${WORKERS:-5}}

export DB_ENGINE="${DB_ENGINE:-mysql}"

export POSTGRES_HOST="${POSTGRES_HOST:-db}"
export POSTGRES_PORT="${POSTGRES_PORT:-5432}"
export POSTGRES_USER="${POSTGRES_USER:-misp}"
export POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-example}"
export POSTGRES_DB="${POSTGRES_DB:-misp}"

export PGPASSWORD="${POSTGRES_PASSWORD}"

export POSTGRES_CMD="psql \
  --host=${POSTGRES_HOST} \
  --port=${POSTGRES_PORT} \
  --username=${POSTGRES_USER} \
  --dbname=${POSTGRES_DB} \
  --no-psqlrc \
  --tuples-only \
  --no-align \
  --set=ON_ERROR_STOP=1"

export MYSQL_HOST=${MYSQL_HOST:-db}
export MYSQL_PORT=${MYSQL_PORT:-3306}
export MYSQL_USER=${MYSQL_USER:-misp}
export MYSQL_PASSWORD=${MYSQL_PASSWORD:-example}
export MYSQL_DATABASE=${MYSQL_DATABASE:-misp}
export MYSQL_CMD="mysql -u $MYSQL_USER -p$MYSQL_PASSWORD -P $MYSQL_PORT -h $MYSQL_HOST -r -N $MYSQL_DATABASE"
export MYSQL_TLS=${MYSQL_TLS:-false}
export MYSQL_TLS_CA=${MYSQL_TLS_CA}
export MYSQL_TLS_CERT=${MYSQL_TLS_CERT}
export MYSQL_TLS_KEY=${MYSQL_TLS_KEY}
if [[ "${MYSQL_TLS}" != true ]]; then
  MYSQL_CMD+=" --skip-ssl"
  export MYSQL_CMD
fi

# Select the database engine used by the scripts. configure_misp.sh and utilities.sh only use DB_CMD and DB_DATABASE.
case "${DB_ENGINE}" in
  postgres)
    export DB_CMD="${POSTGRES_CMD}"
    export DB_DATABASE="${POSTGRES_DB}"
    ;;
  mysql)
    export DB_CMD="${MYSQL_CMD}"
    export DB_DATABASE="${MYSQL_DATABASE}"
    ;;
  *)
    echo "ERROR: DB_ENGINE must be 'postgres' or 'mysql', got '${DB_ENGINE}'" >&2
    exit 1
    ;;
esac

export REDIS_HOST=${REDIS_HOST:-redis}
export REDIS_PORT=${REDIS_PORT:-6379}
export ENABLE_REDIS_EMPTY_PASSWORD=${ENABLE_REDIS_EMPTY_PASSWORD:-false}

# Set Redis password based on ENABLE_REDIS_EMPTY_PASSWORD setting
if [ "$ENABLE_REDIS_EMPTY_PASSWORD" = "true" ]; then
    # This still need to be set to empty string to ensure all places where it's used got the correct value
    export REDIS_PASSWORD=""
else
    export REDIS_PASSWORD=${REDIS_PASSWORD:-redispassword}
fi
export BASE_URL=${BASE_URL}
export DISABLE_IPV6=${DISABLE_IPV6:-false}
export DISABLE_CA_REFRESH=${DISABLE_CA_REFRESH:-false}
export SMTP_FQDN=${SMTP_FQDN:-mail}
export SMTP_PORT=${SMTP_PORT:-25}

export CRON_USER_ID=${CRON_USER_ID:-1}
export CRON_PULLALL=${CRON_PULLALL:-86400}
export CRON_PUSHALL=${CRON_PUSHALL:-86400}
export FETCH_FEED_INTERVAL=${FETCH_FEED_INTERVAL:-86400}
export CACHE_FEED_INTERVAL=${CACHE_FEED_INTERVAL:-86400}

export ADMIN_EMAIL=${ADMIN_EMAIL:-admin@admin.test}
export MISP_CONTACT=${MISP_CONTACT:-$ADMIN_EMAIL}
export MISP_EMAIL=${MISP_EMAIL:-$ADMIN_EMAIL}
export GPG_PASSPHRASE=${GPG_PASSPHRASE:-passphrase}
export MISP_MODULES_FQDN=${MISP_MODULES_FQDN:-http://misp-modules}
export ATTACHMENTS_DIR=${ATTACHMENTS_DIR:-/var/www/MISP/app/files}

export AUTH_ENFORCED=${AUTH_ENFORCED:-false}
export AUTOCONF_GPG=${AUTOCONF_GPG:-true}
export AUTOGEN_ADMIN_KEY=${AUTOGEN_ADMIN_KEY:-${AUTOCONF_ADMIN_KEY:-true}}
export OIDC_ENABLE=${OIDC_ENABLE:-false}
export OIDC_MIXEDAUTH=${OIDC_MIXEDAUTH:-false}
export OIDC_AUTH_METHOD=${OIDC_AUTH_METHOD:-client_secret_post}
export OIDC_DISABLE_REQUEST_OBJECT=${OIDC_DISABLE_REQUEST_OBJECT:-false}
export OIDC_DISABLE_PUSHED_AUTHORIZATION_REQUEST=${OIDC_DISABLE_PUSHED_AUTHORIZATION_REQUEST:-false}
export OIDC_SKIP_PROXY=${OIDC_SKIP_PROXY:-true}
export OIDC_ALLOW_EMAIL_LINKING=${OIDC_ALLOW_EMAIL_LINKING:-false}
export OIDC_REQUIRE_EMAIL_VERIFIED=${OIDC_REQUIRE_EMAIL_VERIFIED:-true}
export OIDC_UPDATE_USER_ROLE=${OIDC_UPDATE_USER_ROLE:-true}
export LDAP_ENABLE=${LDAP_ENABLE:-false}
export ENABLE_DB_SETTINGS=${ENABLE_DB_SETTINGS:-false}
export ENABLE_BACKGROUND_UPDATES=${ENABLE_BACKGROUND_UPDATES:-false}
export PROXY_ENABLE=${PROXY_ENABLE:-false}
export DEBUG=${DEBUG:-0}
export ENABLE_THEMES=${ENABLE_THEMES:-false}

export PHP_LISTEN_FPM=true
export PHP_FCGI_CHILDREN=${PHP_FCGI_CHILDREN:-5}
export PHP_FCGI_START_SERVERS=${PHP_FCGI_START_SERVERS:-2}
export PHP_FCGI_SPARE_SERVERS=${PHP_FCGI_SPARE_SERVERS:-1}
export PHP_FCGI_MAX_REQUESTS=${PHP_FCGI_MAX_REQUESTS:-0}

export PHP_MEMORY_LIMIT=${PHP_MEMORY_LIMIT:-2048M}
export PHP_MAX_EXECUTION_TIME=${PHP_MAX_EXECUTION_TIME:-300}
export PHP_UPLOAD_MAX_FILESIZE=${PHP_UPLOAD_MAX_FILESIZE:-50M}
export PHP_POST_MAX_SIZE=${PHP_POST_MAX_SIZE:-50M}
export PHP_MAX_INPUT_TIME=${PHP_MAX_INPUT_TIME:-300}
export PHP_MAX_FILE_UPLOADS=${PHP_MAX_FILE_UPLOADS:-50}

export PHP_SESSION_TIMEOUT=${PHP_SESSION_TIMEOUT:-60}
export PHP_SESSION_COOKIE_TIMEOUT=${PHP_SESSION_COOKIE_TIMEOUT:-10080}
export PHP_SESSION_DEFAULTS=${PHP_SESSION_DEFAULTS:-php}
export PHP_SESSION_AUTO_REGENERATE=${PHP_SESSION_AUTO_REGENERATE:-false}
export PHP_SESSION_CHECK_AGENT=${PHP_SESSION_CHECK_AGENT:-false}
export PHP_SESSION_COOKIE_DOMAIN=${PHP_SESSION_COOKIE_DOMAIN}
export PHP_SESSION_COOKIE_SAMESITE=${PHP_SESSION_COOKIE_SAMESITE:-Lax}
# Optional prefix for PHP (phpredis) session keys in Redis. Empty keeps phpredis'
# default (PHPREDIS_SESSION:). Set e.g. "misp:session:" to namespace sessions when
# Redis is shared with other applications.
export PHP_REDIS_SESSION_PREFIX=${PHP_REDIS_SESSION_PREFIX:-}

export TZ=${TZ:-UTC}

# Redis key namespace for MISP SimpleBackgroundJobs. Default 'background_jobs' keeps
# backward compatibility; override (e.g. 'misp:background_jobs') to namespace background
# job keys when Redis is shared with other applications.
export BACKGROUND_JOBS_REDIS_NAMESPACE=${BACKGROUND_JOBS_REDIS_NAMESPACE:-background_jobs}

# Redis logical DB index per MISP subsystem. Defaults match MISP's historical values
# (MISP generic=13, background jobs=1, ZeroMQ=1). Set all to 0 when using a single-DB
# backend such as Azure Managed Redis (only DB 0 exists); key isolation is by prefix.
export MISP_REDIS_DATABASE=${MISP_REDIS_DATABASE:-13}
export BACKGROUND_JOBS_REDIS_DATABASE=${BACKGROUND_JOBS_REDIS_DATABASE:-1}
export ZEROMQ_REDIS_DATABASE=${ZEROMQ_REDIS_DATABASE:-1}

# OpenShift (and similar platforms) start the container under an
# arbitrary UID with no matching /etc/passwd entry, and their default
# restricted SCC also runs it with a read-only root filesystem, so we
# can't just append to /etc/passwd the way a writable Docker/Compose root
# would allow. Besides being generally surprising to anything that
# resolves the current user by uid, MISP's own `cake Admin runUpdates`
# refuses to run (breaking all DB schema updates on startup) unless PHP's
# posix_getpwuid() resolves the running uid to a name it recognises -
# "www-data" being one of them, the same identity Docker/Compose already
# runs as by default. Work around both constraints with nss_wrapper:
# preload a shim NSS module backed by passwd/group files under /tmp
# (writable regardless of root filesystem mode), seeded from the real
# /etc/passwd plus a synthetic "www-data" entry for our own uid.
if ! whoami &>/dev/null; then
    if ldconfig -p 2>/dev/null | grep -q libnss_wrapper.so && mkdir -p /tmp/nss_wrapper 2>/dev/null; then
        cp /etc/passwd /tmp/nss_wrapper/passwd
        echo "www-data:x:$(id -u):0:www-data user:/var/www/MISP:/sbin/nologin" >> /tmp/nss_wrapper/passwd
        export NSS_WRAPPER_PASSWD=/tmp/nss_wrapper/passwd
        export NSS_WRAPPER_GROUP=/etc/group
        export LD_PRELOAD=libnss_wrapper.so
    else
        echo "WARNING: nss_wrapper unavailable, cannot register the current UID $(id -u) as a known user. MISP commands requiring a resolvable OS user (e.g. 'cake Admin runUpdates') will fail." >&2
    fi
fi

export STUNNEL=${STUNNEL:-false}
export STUNNEL_CONFIG=${STUNNEL_CONFIG}

export SUPERVISOR_HOST=${SUPERVISOR_HOST:-127.0.0.1}
export SUPERVISOR_USERNAME=${SUPERVISOR_USERNAME:-supervisor}
export SUPERVISOR_PASSWORD=${SUPERVISOR_PASSWORD:-supervisor}

# error out on legacy variables
check_deprecated_env() {
    local fail=0
    local msg="This variable was renamed or removed in a breaking change. See the migration notes in the README: https://github.com/misp/misp-docker"
    local deprecated_vars=(CORE_HTTP_PORT CORE_HTTPS_PORT HSTS_MAX_AGE X_FRAME_OPTIONS CONTENT_SECURITY_POLICY)

    for var in "${deprecated_vars[@]}"; do
        if [ -n "${!var:-}" ]; then
            echo "ERROR: ${var} is deprecated. ${msg}" >&2
            fail=1
        fi
    done

    if [ "$fail" -eq 1 ]; then
        exit 1
    fi
}

check_deprecated_env

# Setting Timezone for supervisord. Symlinking /etc/localtime requires
# root, which we no longer have; the $TZ export above is already
# respected directly by bash/python/etc, and change_php_vars() sets PHP's
# date.timezone explicitly, so this is only needed for legacy root use.
if [[ "$(id -u)" -eq 0 ]]; then
    update-alternatives --install /etc/localtime localtime /usr/share/zoneinfo/${TZ} 0
fi

# Hinders further execution when sourced from other scripts
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    return
fi

# start supervisord using the main configuration file so we have a socket interface
exec /usr/bin/tini -- /usr/local/bin/supervisord -c /etc/supervisor/supervisord.conf
