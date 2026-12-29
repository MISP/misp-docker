#!/bin/bash

term_proc() {
    echo "Entrypoint FPM caught SIGTERM signal!"
    echo "Killing process $master_pid"
    kill -TERM "$master_pid" 2>/dev/null
}

trap term_proc SIGTERM

init_database() {
    # Test when the database is ready....
    # wait for Database come ready
    isDBup () {
        echo "SELECT 1;" | $DB_CMD 1>/dev/null
        echo $?
    }

    isDBinitDone () {
        # Table attributes has existed since at least v2.1
        if [ "${DB_ENGINE}" = "mysql" ]; then
            echo "DESCRIBE attributes" | $DB_CMD 1>/dev/null
        else
            [[ "$(echo "SELECT to_regclass('attributes') IS NOT NULL;" | $DB_CMD)" == "t" ]]
        fi
        echo $?
    }

    RETRY=100
    until [ $(isDBup) -eq 0 ] || [ $RETRY -le 0 ] ; do
        echo "... waiting for database to come up"
        sleep 5
        RETRY=$(( RETRY - 1))
    done
    if [ $RETRY -le 0 ]; then
        >&2 echo "... error: Could not connect to ${DB_ENGINE} database on ${DB_HOST}:${DB_PORT}"
        exit 1
    fi

    if [ $(isDBinitDone) -eq 0 ]; then
        echo "... database has already been initialized"
        export DB_ALREADY_INITIALISED=true
    else
        if [ "${DB_ENGINE}" = "mysql" ]; then
            if [[ -f /var/www/MISP/INSTALL/MARIADB.sql ]] && echo "SELECT VERSION()" | $DB_CMD | grep -qi mariadb; then
                SCHEMA_FILE=/var/www/MISP/INSTALL/MARIADB.sql
            else
                SCHEMA_FILE=/var/www/MISP/INSTALL/MYSQL.sql
            fi
        else
            SCHEMA_FILE=/var/www/MISP/INSTALL/POSTGRESQL.sql
        fi
        if [[ ! -f "$SCHEMA_FILE" ]]; then
            >&2 echo "... error: Database schema file not found: ${SCHEMA_FILE}"
            exit 1
        fi
        echo "... database has not been initialized, importing $(basename "$SCHEMA_FILE") scheme..."
        if ! $DB_CMD < "$SCHEMA_FILE"; then
            >&2 echo "... error: Failed to import database schema ${SCHEMA_FILE}"
            exit 1
        fi
    fi
}

redirect_logs() {
    tail -F /var/www/MISP/app/tmp/logs/error.log > /dev/stdout 2>/dev/null &
}

change_php_vars() {
    ESCAPED=$(printf '%s\n' "$REDIS_PASSWORD" | sed -e 's/[\/&]/\\&/g')
    for FILE in /etc/php/*/fpm/php.ini
    do
        [[ -e $FILE ]] || break
        echo "Configure PHP | Setting 'memory_limit = ${PHP_MEMORY_LIMIT}'"
        sed -i "s/memory_limit = .*/memory_limit = ${PHP_MEMORY_LIMIT}/" "$FILE"
        echo "Configure PHP | Setting 'max_execution_time = ${PHP_MAX_EXECUTION_TIME}'"
        sed -i "s/max_execution_time = .*/max_execution_time = ${PHP_MAX_EXECUTION_TIME}/" "$FILE"
        echo "Configure PHP | Setting 'upload_max_filesize = ${PHP_UPLOAD_MAX_FILESIZE}'"
        sed -i "s/upload_max_filesize = .*/upload_max_filesize = ${PHP_UPLOAD_MAX_FILESIZE}/" "$FILE"
        echo "Configure PHP | Setting 'max_file_uploads = ${PHP_MAX_FILE_UPLOADS}'"
        sed -i "s/max_file_uploads = .*/max_file_uploads = ${PHP_MAX_FILE_UPLOADS}/" "$FILE"
        echo "Configure PHP | Setting 'post_max_size = ${PHP_POST_MAX_SIZE}'"
        sed -i "s/post_max_size = .*/post_max_size = ${PHP_POST_MAX_SIZE}/" "$FILE"
        echo "Configure PHP | Setting 'max_input_time = ${PHP_MAX_INPUT_TIME}'"
        sed -i "s/max_input_time = .*/max_input_time = ${PHP_MAX_INPUT_TIME}/" "$FILE"
        sed -i "s/session.save_handler = .*/session.save_handler = redis/" "$FILE"
        if [[ "$ENABLE_REDIS_EMPTY_PASSWORD" = "true" ]]; then
            echo "Configure PHP | Setting 'session.save_path = '$(echo $REDIS_HOST | grep -E '^\w+://' || echo tcp://$REDIS_HOST):$REDIS_PORT' (passwordless)"
            sed -i "s|.*session.save_path = .*|session.save_path = '$(echo $REDIS_HOST | grep -E '^\w+://' || echo tcp://$REDIS_HOST):$REDIS_PORT'|" "$FILE"
        elif [[ -n "$REDIS_PASSWORD" ]]; then
            if [ "$DISABLE_PRINTING_PLAINTEXT_CREDENTIALS" == "true" ]; then
                echo "Configure PHP | Setting 'session.save_path = '$(echo $REDIS_HOST | grep -E '^\w+://' || echo tcp://$REDIS_HOST):$REDIS_PORT?auth=<hidden>'"
            else
                echo "Configure PHP | Setting 'session.save_path = '$(echo $REDIS_HOST | grep -E '^\w+://' || echo tcp://$REDIS_HOST):$REDIS_PORT?auth=${ESCAPED}'"
            fi
            sed -i "s|.*session.save_path = .*|session.save_path = '$(echo $REDIS_HOST | grep -E '^\w+://' || echo tcp://$REDIS_HOST):$REDIS_PORT?auth=${ESCAPED}'|" "$FILE"
        else
            echo "ERROR: REDIS_PASSWORD is not set but ENABLE_REDIS_EMPTY_PASSWORD is false. Please set REDIS_PASSWORD or enable ENABLE_REDIS_EMPTY_PASSWORD=true for passwordless Redis."
            exit 1
        fi
        # Optionally namespace the phpredis session keys (default prefix PHPREDIS_SESSION:).
        # Appends prefix=<value> to the session.save_path query string so sessions can be
        # isolated when Redis is shared with other applications.
        if [[ -n "$PHP_REDIS_SESSION_PREFIX" ]]; then
            # NOTE: '&' must be escaped in the sed replacement (an unescaped '&' expands to the
            # whole match, duplicating session.save_path when it already has '?auth=...').
            # The prefix value is escaped as well so '\', '&' and the '|' delimiter are literal.
            if grep -qE "session.save_path = '[^']*\\?" "$FILE"; then
                SESSION_PATH_SEP='\&'
            else
                SESSION_PATH_SEP='?'
            fi
            ESCAPED_SESSION_PREFIX=$(printf '%s\n' "$PHP_REDIS_SESSION_PREFIX" | sed -e 's/[\\&|]/\\&/g')
            sed -i "s|\(session.save_path = '[^']*\)'|\1${SESSION_PATH_SEP}prefix=${ESCAPED_SESSION_PREFIX}'|" "$FILE"
            echo "Configure PHP | Setting session key prefix 'prefix=${PHP_REDIS_SESSION_PREFIX}'"
        fi
        sed -i "s/session.sid_length = .*/session.sid_length = 64/" "$FILE"
        sed -i "s/session.use_strict_mode = .*/session.use_strict_mode = 1/" "$FILE"
        echo "Configure PHP | Setting 'date.timezone = ${TZ}'"
        sed -i "s|^;date.timezone =.*|date.timezone = ${TZ}|" "$FILE"
    done

    for FILE in /etc/php/*/cli/php.ini
    do
        [[ -e $FILE ]] || break
        echo "Configure PHP (CLI) | Setting 'date.timezone = ${TZ}'"
        sed -i "s|^;date.timezone =.*|date.timezone = ${TZ}|" "$FILE"
    done

    for FILE in /etc/php/*/fpm/pool.d/www.conf
    do
        [[ -e $FILE ]] || break
        # Master never runs as root anymore, so it can't setuid/setgid to a
        # different identity (e.g. the packaged default "www-data") -
        # user/group are only enforced when running as root anyway, php-fpm
        # just uses its own identity otherwise. listen.owner/listen.group
        # are a *separate* pair of directives (Debian's default pool ships
        # all four hardcoded to www-data) that unconditionally chown() the
        # unix socket if set at all, regardless of root - even pointing
        # them at our own uid/gid isn't safe, since that still depends on
        # the chown() call being treated as a same-owner no-op rather than
        # actually requiring CAP_CHOWN. Comment all four out instead, so
        # the socket is just left with the ownership it naturally gets
        # from being created by us, and no chown() is attempted at all.
        echo "Configure PHP | Disabling pool 'user'/'group'/'listen.owner'/'listen.group' directives"
        sed -i -E "s/^user = .*/;&/" "$FILE"
        sed -i -E "s/^group = .*/;&/" "$FILE"
        sed -i -E "s/^listen\.owner = .*/;&/" "$FILE"
        sed -i -E "s/^listen\.group = .*/;&/" "$FILE"
        echo "Configure PHP | Setting 'pm.max_children = ${PHP_FCGI_CHILDREN}'"
        sed -i -E "s/;?pm.max_children = .*/pm.max_children = ${PHP_FCGI_CHILDREN}/" "$FILE"
        echo "Configure PHP | Setting 'pm.start_servers = ${PHP_FCGI_START_SERVERS}'"
        sed -i -E "s/;?pm.start_servers = .*/pm.start_servers = ${PHP_FCGI_START_SERVERS}/" "$FILE"
        echo "Configure PHP | Setting 'pm.(min|max)_spare_servers = ${PHP_FCGI_START_SERVERS}'"
        sed -i -E "s/;?pm.min_spare_servers = .*/pm.min_spare_servers = ${PHP_FCGI_SPARE_SERVERS}/" "$FILE"
        if [[ "$PHP_FCGI_START_SERVERS" -gt "$PHP_FCGI_SPARE_SERVERS" ]]; then
            sed -i -E "s/;?pm.max_spare_servers = .*/pm.max_spare_servers = ${PHP_FCGI_START_SERVERS}/" "$FILE"
        else
            sed -i -E "s/;?pm.max_spare_servers = .*/pm.max_spare_servers = ${PHP_FCGI_SPARE_SERVERS}/" "$FILE"
        fi
        echo "Configure PHP | Setting 'pm.max_requests = ${PHP_FCGI_MAX_REQUESTS}'"
        sed -i -E "s/;?pm.max_requests = .*/pm.max_requests = ${PHP_FCGI_MAX_REQUESTS}/" "$FILE"
        if [[ "$FASTCGI_LISTEN_STATUS" != "" ]]; then
            echo "Configure PHP | Setting 'pm.status_path = /fpm-status'"
            sed -i -E "s/;?pm.status_path = .*/pm.status_path = \/fpm-status/" "$FILE"
            if [[ -n "$PHP_LISTEN_FPM" ]]; then
                if [[ "$DISABLE_IPV6" = "true" ]]; then
                    echo "Configure PHP | Setting 'pm.status_listen' to 0.0.0.0:9003"
                    sed -i -E "s/;?pm.status_listen = .*/pm.status_listen = 0.0.0.0:9003/" "$FILE"
                else
                    echo "Configure PHP | Setting 'pm.status_listen' to [::]:9003"
                    sed -i -E "s/;?pm.status_listen = .*/pm.status_listen = [::]:9003/" "$FILE"
                fi
            else
                echo "Configure PHP | Setting 'pm.status_listen = /run/php/php-fpm-status.sock'"
                sed -i -E "s/;?pm.status_listen = .*/pm.status_listen = \/run\/php\/php-fpm-status.sock/" "$FILE"
            fi
        else
            echo "Configure PHP | Disabling 'pm.status_path'"
            sed -i -E "s/^pm.status_path = /;pm.status_path = /" "$FILE"
            echo "Configure PHP | Disabling 'pm.status_listen'"
            sed -i -E "s/^pm.status_listen =/;pm.status_listen =/" "$FILE"
        fi
        if [[ -n "$PHP_LISTEN_FPM" ]]; then
            if [[ "$DISABLE_IPV6" = "true" ]]; then
                echo "Configure PHP | Setting 'listen' to 0.0.0.0:9002"
                sed -i "/^listen =/s@=.*@= 0.0.0.0:9002@" "$FILE"
            else
                echo "Configure PHP | Setting 'listen' to [::]:9002"
                sed -i "/^listen =/s@=.*@= [::]:9002@" "$FILE"
            fi
        fi

    done
}

# Hinders further execution when sourced from other scripts
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    return
fi

echo "INIT | Loading environment and functions"

# Initialize the database
echo "INIT | Initialize ${DB_ENGINE} ..."
init_database

echo "INIT | Change PHP values ..."
change_php_vars

# Initialize MISP
echo "INIT | Initialize MISP installation ..."
/init_misp.sh

# Run configure MISP script
echo "INIT | Configure MISP installation ..."
/configure_misp.sh

# Run customization scripts
if [[ -x /custom/files/customize_misp.sh ]]; then
    echo "INIT | Customize MISP installation ..."
    /custom/files/customize_misp.sh
fi

echo "MISP | Starting PHP FPM"
/usr/local/sbin/php-fpm -F & master_pid=$!

# Wait for it
wait "$master_pid"
