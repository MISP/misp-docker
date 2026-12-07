# --- sources stage
FROM ghcr.io/nginx/nginx-unprivileged:1.31.10-trixie AS sources

ARG CORE_TAG
ARG CORE_COMMIT

# environment
ENV DEBIAN_FRONTEND=noninteractive

# ensure directory exists with permissions for nginx user
WORKDIR /var/www/MISP

# install git (UID 0 = root, UID 101 = nginx in nginx-unprivileged)
USER 0
RUN apt-get update && \
    apt-get install -y --no-install-recommends git && \
    apt-get autoremove -y && \
    apt-get clean -y && \
    rm -rf /var/lib/apt/lists/* && \
    chown -R 101:101 /var/www
USER 101

# clone source code into /var/www/MISP directory
RUN --mount=type=secret,id=github_token,uid=101 <<-EOF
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

    git submodule update --init --recursive ./app/webroot
EOF

# --- final stage
FROM ghcr.io/nginx/nginx-unprivileged:1.31.10-trixie

# environment
ENV NGINX_INTERNAL_HTTP_PORT=8080
ENV NGINX_INTERNAL_HTTPS_PORT=8443
ENV NGINX_INTERNAL_STATUS_PORT=8081
ENV NGINX_INCLUDE_DIR=/etc/nginx/conf.d/include

# remove default page
RUN rm -rf /etc/nginx/conf.d/*

# copy entrypoints
COPY files/00-misp.envsh /docker-entrypoint.d/00-misp.envsh
COPY files/01-listen.sh /docker-entrypoint.d/01-listen.sh
COPY files/02-real-ip.sh /docker-entrypoint.d/02-real-ip.sh
COPY files/03-conditional-headers.sh /docker-entrypoint.d/03-conditional-headers.sh
COPY files/04-ssl.sh /docker-entrypoint.d/04-ssl.sh

# copy nginx configs
COPY --chown=nginx:nginx files/misp.conf /etc/nginx/templates/misp.conf.template
COPY --chown=nginx:nginx files/status.conf /etc/nginx/templates/status.conf.template

# copy source code
COPY --from=sources --chown=nginx:nginx /var/www/MISP/app/webroot /var/www/MISP/app/webroot

# expose port
EXPOSE ${NGINX_INTERNAL_HTTP_PORT} ${NGINX_INTERNAL_HTTPS_PORT}

# health check via status page
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD [ "bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/${NGINX_INTERNAL_STATUS_PORT}; printf \"GET / HTTP/1.1\\r\\nHost: localhost\\r\\nConnection: close\\r\\n\\r\\n\" >&3; head -1 <&3 | grep -q \"200\" || exit 1" ]
