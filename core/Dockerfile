ARG DOCKER_HUB_PROXY=""

# --- php-base
FROM "${DOCKER_HUB_PROXY}python:3.14-slim-trixie" AS php-base

ARG CORE_TAG
ARG CORE_COMMIT
ARG PHP_API_VERSION
RUN : "${PHP_API_VERSION:?Build argument PHP_API_VERSION is required and cannot be empty.}"
ARG PHP_PACKAGE_VERSION
RUN : "${PHP_PACKAGE_VERSION:?Build argument PHP_PACKAGE_VERSION is required and cannot be empty.}"

# environment
ENV DEBIAN_FRONTEND=noninteractive

# Uncomment when building in corporate environments
# COPY ./cert.pem /usr/local/share/ca-certificates/rootca.pem
# COPY ./cert.pem /usr/lib/ssl/cert.pem

RUN <<-EOF
    apt-get update
    apt-get install -y --no-install-recommends \
        lsb-release \
        ca-certificates \
        tini \
        gettext \
        procps \
        sudo \
        openssl \
        gpg \
        gpg-agent \
        mariadb-client \
        rsync \
        rsyslog \
        php${PHP_PACKAGE_VERSION} \
        php${PHP_PACKAGE_VERSION}-apcu \
        php${PHP_PACKAGE_VERSION}-curl \
        php${PHP_PACKAGE_VERSION}-xml \
        php${PHP_PACKAGE_VERSION}-intl \
        php${PHP_PACKAGE_VERSION}-bcmath \
        php${PHP_PACKAGE_VERSION}-mbstring \
        php${PHP_PACKAGE_VERSION}-mysql \
        php${PHP_PACKAGE_VERSION}-redis \
        php${PHP_PACKAGE_VERSION}-gd \
        php${PHP_PACKAGE_VERSION}-fpm \
        php${PHP_PACKAGE_VERSION}-zip \
        php${PHP_PACKAGE_VERSION}-ldap \
        libmagic1 \
        libldap-common \
        librdkafka1 \
        libbrotli1 \
        libzstd1 \
        libsimdjson25 \
        ssdeep \
        stunnel4 \
        libfuzzy2 \
        unzip \
        zip \
        curl \
        uuid-runtime \
        jq
EOF

# --- composer-build
FROM php-base AS composer-build

# environment
WORKDIR /tmp
ENV COMPOSER_ALLOW_SUPERUSER=1
ARG CORE_TAG
ARG CORE_COMMIT

# prepare composer.json
RUN curl -o /tmp/composer.json https://raw.githubusercontent.com/MISP/MISP/${CORE_COMMIT:-${CORE_TAG}}/app/composer.json && \
    sed -i '/cake-resque/d' /tmp/composer.json && \
    sed -i 's/authentication",/authentication"/' /tmp/composer.json

# inject composer binary
COPY --from=composer:latest /usr/bin/composer /usr/bin/composer

# install dependencies
RUN --mount=type=secret,id=github_token <<-EOF
    set -e
    if [ -s /run/secrets/github_token ]; then
        GITHUB_TOKEN=$(cat /run/secrets/github_token)
        export COMPOSER_AUTH="{\"github-oauth\":{\"github.com\":\"${GITHUB_TOKEN}\"}}"
    fi
    composer config --no-interaction allow-plugins.composer/installers true
    composer install
    composer require --with-all-dependencies --no-interaction \
        elasticsearch/elasticsearch:^8.7.0 \
        jakub-onderka/openid-connect-php:^1.0.0 \
        certmichelin/openid-connect-php:1.3.0 \
        phpseclib/phpseclib:^3.0.47 \
        aws/aws-sdk-php
EOF

# --- php-build
FROM php-base AS php-build

# environment
ENV TZ=Etc/UTC
ARG CORE_TAG
ARG CORE_COMMIT
ARG PHP_API_VERSION
ARG PHP_PACKAGE_VERSION

RUN <<-EOF
    apt-get install -y --no-install-recommends \
        gcc \
        g++ \
        git \
        make \
        php${PHP_PACKAGE_VERSION}-dev \
        php-pear \
        libbrotli-dev \
        libfuzzy-dev \
        librdkafka-dev \
        libsimdjson-dev \
        libzstd-dev
    apt-get autoremove -y && apt-get clean -y && rm -rf /var/lib/apt/lists/*
EOF

# configure alternatives for php
RUN update-alternatives --set php /usr/bin/php${PHP_PACKAGE_VERSION} && \
    update-alternatives --set php-config /usr/bin/php-config${PHP_PACKAGE_VERSION} && \
    update-alternatives --set phpize /usr/bin/phpize${PHP_PACKAGE_VERSION}

WORKDIR /tmp
RUN --mount=type=bind,from=ghcr.io/php/pie:bin,source=/pie,target=/usr/local/bin/pie \
    --mount=type=secret,id=github_token <<-EOF
    set -e
    if [ -s /run/secrets/github_token ]; then
        GITHUB_TOKEN=$(cat /run/secrets/github_token)
        export COMPOSER_AUTH="{\"github-oauth\":{\"github.com\":\"${GITHUB_TOKEN}\"}}"
        AUTH_HEADER=$(printf 'x-access-token:%s' "${GITHUB_TOKEN}" | base64 | tr -d '\n')
        export GIT_CONFIG_COUNT=1
        export GIT_CONFIG_KEY_0="http.https://github.com/.extraheader"
        export GIT_CONFIG_VALUE_0="Authorization: Basic ${AUTH_HEADER}"
    fi
    cp "/usr/lib/$(gcc -dumpmachine)"/libfuzzy.* /usr/lib
    pie install --no-cache \
        rdkafka/rdkafka \
        kjdev/zstd \
        kjdev/brotli
    git clone --recursive --depth=1 https://github.com/JakubOnderka/pecl-text-ssdeep.git /tmp/pecl-text-ssdeep
    git clone --recursive --depth=1 https://github.com/JakubOnderka/simdjson_php.git /tmp/simdjson_php
EOF

WORKDIR /tmp/pecl-text-ssdeep
RUN phpize && ./configure && make && make install

# TODO: re-enable simdjson when safe
# RUN 
# WORKDIR /tmp/simdjson_php
# RUN phpize && ./configure && make && make install

WORKDIR /tmp
RUN tar -czf /pecl_libs.tar.gz \
    /usr/lib/php/${PHP_API_VERSION}/ssdeep.so \
    /usr/lib/php/${PHP_API_VERSION}/rdkafka.so \
    /usr/lib/php/${PHP_API_VERSION}/brotli.so \
    /usr/lib/php/${PHP_API_VERSION}/zstd.so
# TODO: re-enable simdjson when safe
# RUN tar -czf /pecl_libs.tar.gz \
#     /usr/lib/php/${PHP_API_VERSION}/ssdeep.so \
#     /usr/lib/php/${PHP_API_VERSION}/rdkafka.so \
#     /usr/lib/php/${PHP_API_VERSION}/brotli.so \
#     /usr/lib/php/${PHP_API_VERSION}/simdjson.so \
#     /usr/lib/php/${PHP_API_VERSION}/zstd.so


# --- python-build
FROM php-base AS python-build
ARG CORE_TAG
ARG CORE_COMMIT

RUN apt-get install -y --no-install-recommends \
    gcc \
    g++ \
    git \
    make \
    libfuzzy-dev \
    && apt-get autoremove -y && apt-get clean -y && rm -rf /var/lib/apt/lists/*

# Download MISP using git in the /var/www/ directory. Remove unnecessary items.
WORKDIR /var/www/MISP

RUN --mount=type=secret,id=github_token <<-EOF
    set -e
    if [ -s /run/secrets/github_token ]; then
        GITHUB_TOKEN=$(cat /run/secrets/github_token)
        AUTH_HEADER=$(printf 'x-access-token:%s' "${GITHUB_TOKEN}" | base64 | tr -d '\n')
        export GIT_CONFIG_COUNT=1
        export GIT_CONFIG_KEY_0="http.https://github.com/.extraheader"
        export GIT_CONFIG_VALUE_0="Authorization: Basic ${AUTH_HEADER}"
    fi
    if [ -n "${CORE_COMMIT}" ]; then
        git clone https://github.com/MISP/MISP.git . && git checkout "${CORE_COMMIT}"
    else
        git clone --branch "${CORE_TAG}" --depth 1 https://github.com/MISP/MISP.git .
    fi
    git submodule update --init --recursive --depth 1 .
EOF

ARG PYPI_SETUPTOOLS_VERSION
RUN : "${PYPI_SETUPTOOLS_VERSION:?Build argument PYPI_SETUPTOOLS_VERSION is required and cannot be empty.}"
ARG PYPI_SUPERVISOR_VERSION
RUN : "${PYPI_SUPERVISOR_VERSION:?Build argument PYPI_SUPERVISOR_VERSION is required and cannot be empty.}"
ARG PYPI_JSONSCHEMA_VERSION
ARG PYPI_LIEF_VERSION
ARG PYPI_MISP_STIX_VERSION
ARG PYPI_PLYARA_VERSION
ARG PYPI_PYDEEP2_VERSION
ARG PYPI_PYMISP_VERSION
ARG PYPI_PYTHON_MAGIC_VERSION
ARG PYPI_PYZMQ_VERSION
ARG PYPI_REDIS_VERSION
ARG PYPI_TAXII2_CLIENT_VERSION
RUN <<-EOF
    mkdir /wheels

    # Add additional dependencies (container specific)
    # The "set" line contains the list of modules we want to ensure are present.
    # PYPI_MODULE_NAME_VERSION env vars can be set to specify the version desired,
    # e.g. PYPI_SURICATA_VERSION="==2.0" to specify exactly version 2.0 for the suricata package
    #
    # 1. Check for presence of each module in requirements.txt
    # 2. If missing, add it (with optional version from env (defaults to empty string))
    # 3. If present, replace with our specified version if it exists, otherwise leave
    #    the upstream version alone.
    set -- "jsonschema" "lief" "misp-stix" "plyara" "pydeep2" "pymisp" "python-magic" "pyzmq" "redis" "taxii2-client" "setuptools" "supervisor"
    for mod in "$@"; do
        mod_version_var=$(echo "PYPI_${mod}_VERSION" | tr '[:lower:]' '[:upper:]' | tr '-' '_')
        mod_version=$(eval "echo \"\$$mod_version_var\"")
        grep -q "${mod}" /var/www/MISP/requirements.txt
        exists=$?
        if [ "${exists}" -eq "1" ]; then
            echo "Adding missing module ${mod} with version '${mod_version}'"
            echo "${mod}${mod_version}" >> /var/www/MISP/requirements.txt
        else
            if [ -n "${mod_version}" ]; then
                echo "Overwriting existing module ${mod}, version '${mod_version}'"
                sed -i "/${mod}/s/.*/${mod}${mod_version}/" /var/www/MISP/requirements.txt
            else
                echo "Skipping overwriting ${mod} due to missing version variable"
            fi
        fi
    done;

    pip wheel --no-cache-dir -w /wheels/ -r /var/www/MISP/requirements.txt

    # Remove files we do not care for
    find /var/www/MISP/INSTALL/* ! -name 'MYSQL.sql' -type f -exec rm {} +
    find /var/www/MISP/INSTALL/* ! -name 'MYSQL.sql' -type d -exec rm -r {} +
    find /var/www/MISP/INSTALL/* ! -name 'MYSQL.sql' -type l -exec rm {} +
    # Remove most files in .git - we do not use git functionality in docker
    find /var/www/MISP/.git/* ! -name HEAD -exec rm -rf {} +
    # Remove libraries submodules
    rm -rf /var/www/MISP/PyMISP
    rm -rf /var/www/MISP/app/files/scripts/cti-python-stix2
    rm -rf /var/www/MISP/app/files/scripts/misp-stix
    rm -rf /var/www/MISP/app/files/scripts/mixbox
    rm -rf /var/www/MISP/app/files/scripts/python-cybox
    rm -rf /var/www/MISP/app/files/scripts/python-maec
    rm -rf /var/www/MISP/app/files/scripts/python-stix
    # Remove unneded directories
    rm -rf /var/www/MISP/.forgejo
    rm -rf /var/www/MISP/.github
    rm -rf /var/www/MISP/build
    rm -rf /var/www/MISP/format
    rm -rf /var/www/MISP/debian
    rm -rf /var/www/MISP/docs
    rm -rf /var/www/MISP/tools
    find /var/www/MISP/tests/* ! -name 'modify_config.php' -type f -exec rm {} +
    find /var/www/MISP/tests/* ! -name 'modify_config.php' -type d -exec rm -r {} +
    find /var/www/MISP/tests/* ! -name 'modify_config.php' -type l -exec rm {} +
EOF

# --- final stage
FROM php-base
ARG CORE_TAG
ARG CORE_COMMIT
ARG PHP_PACKAGE_VERSION

ENV PATH="/var/www/MISP/app/Console:${PATH}"

# Remove some defaults (kernel logging) and fix alternatives
RUN sed -i '/imklog/s/^/#/' /etc/rsyslog.conf && \
    update-alternatives --set php /usr/bin/php${PHP_PACKAGE_VERSION} && \
    ln -sf /usr/sbin/php-fpm${PHP_PACKAGE_VERSION} /usr/local/sbin/php-fpm && \
    apt-get autoremove -y && apt-get clean -y && rm -rf /var/lib/apt/lists/*

# Install python modules.
#
# The wheels are bind-mounted rather than COPYed. A COPY commits them to their own
# layer, and the `rm -rf /wheels` that used to follow could only write a whiteout on
# top of that layer -- it cannot remove the layer from the image, so the wheels
# shipped in everything we publish. A bind mount is never committed to a layer.
RUN --mount=type=bind,from=python-build,source=/wheels,target=/wheels \
    pip install --no-cache-dir /wheels/*.whl

# Installation is complete. Keep pip and its vendored dependencies out of the
# runtime, including the bundled wheel that could reinstall them via ensurepip.
RUN python -m pip uninstall --yes pip && \
    python -c 'import pathlib, shutil, sysconfig; shutil.rmtree(pathlib.Path(sysconfig.get_path("stdlib")) / "ensurepip")'

# PHP: install prebuilt libraries, then install the app's PHP deps
COPY --from=php-build /pecl_libs.tar.gz /
RUN tar -xzf /pecl_libs.tar.gz && rm /pecl_libs.tar.gz

# Do an early chown to limit image size
COPY --from=python-build --chown=www-data:www-data --chmod=0550 /var/www/MISP /var/www/MISP
COPY --from=composer-build --chown=www-data:www-data --chmod=0550 /tmp/composer.lock /var/www/MISP/app/composer.lock
COPY --from=composer-build --chown=www-data:www-data --chmod=0550 /tmp/Vendor /var/www/MISP/app/Vendor
# From 2.5.51 there is no /tmp/Plugin
# COPY --from=composer-build --chown=www-data:www-data --chmod=0550 /tmp/Plugin /var/www/MISP/app/Plugin

# Gather these in one layer, only act on actual directories under /etc/php/
RUN <<-EOF
    set -- "ssdeep" "rdkafka" "brotli" "zstd"
    # TODO: re-enable simdjson when safe
    # set -- "ssdeep" "rdkafka" "brotli" "simdjson" "zstd"
    for mod in "$@"; do
        for dir in /etc/php/*/; do
            echo "extension=${mod}.so" > "${dir}mods-available/${mod}.ini"
        done;
        phpenmod "${mod}"
    done;
    phpenmod redis
EOF

# Make a copy of the file and configuration stores, so we can sync from it

# The spirit of the upstream dockerization is to make:
#   1) User and group aligned in terms of permissions
#   2) Files executable and read only, because of some rogue scripts like 'cake'
#   3) Directories writable, because sometimes MISP add new files

RUN <<-EOF
    cp -R /var/www/MISP/app/files /var/www/MISP/app/files.dist
    cp -R /var/www/MISP/app/Config /var/www/MISP/app/Config.dist
    echo "${CORE_COMMIT:-${CORE_TAG}}" > /var/www/MISP/app/files/VERSION
    find /var/www/MISP \( ! -user www-data -or ! -group www-data \) -exec chown www-data:www-data '{}' +;
    find /var/www/MISP -not -perm 550 -type f -exec chmod 0550 '{}' +;
    find /var/www/MISP -not -perm 770 -type d -exec chmod 0770 '{}' +;
    # Diagnostics wants this file to be present and writable even if we do not use git in docker land
    touch /var/www/MISP/.git/ORIG_HEAD && chmod 0600 /var/www/MISP/.git/ORIG_HEAD && chown www-data:www-data /var/www/MISP/.git/ORIG_HEAD
EOF

# Copy all our image specific files to appropriate locations
COPY files/ /

# expose fastcgi port
EXPOSE 9002

# health check via fastcgi port
HEALTHCHECK --interval=30s --timeout=3s --start-period=60s --retries=3 \
    CMD [ "bash", "-c", "echo > /dev/tcp/127.0.0.1/9002 || exit 1" ]

# define entrypoint
ENTRYPOINT [ "/entrypoint.sh" ]

# Change Workdirectory
WORKDIR /var/www/MISP
