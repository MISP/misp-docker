ARG DOCKER_HUB_PROXY=""

FROM ghcr.io/astral-sh/uv:0.13.12 AS uv

FROM "${DOCKER_HUB_PROXY}python:3.14-slim-trixie" AS python-build
ENV DEBIAN_FRONTEND=noninteractive
ARG GUARD_TAG
ARG GUARD_COMMIT

RUN <<-EOF
    apt-get update
    apt-get install -y --no-install-recommends \
        ca-certificates \
        git
    apt-get autoremove -y && apt-get clean -y && rm -rf /var/lib/apt/lists/*
EOF

RUN mkdir /wheels

WORKDIR /srv/misp-guard

RUN --mount=type=secret,id=github_token <<-EOF
    set -e
    if [ -s /run/secrets/github_token ]; then
        GITHUB_TOKEN=$(cat /run/secrets/github_token)
        AUTH_HEADER=$(printf 'x-access-token:%s' "${GITHUB_TOKEN}" | base64 | tr -d '\n')
        export GIT_CONFIG_COUNT=1
        export GIT_CONFIG_KEY_0="http.https://github.com/.extraheader"
        export GIT_CONFIG_VALUE_0="Authorization: Basic ${AUTH_HEADER}"
    fi
    if [ -n "${GUARD_COMMIT}" ]; then
        git clone https://github.com/MISP/misp-guard.git . && git checkout "${GUARD_COMMIT}"
    else
        git clone --branch "${GUARD_TAG}" --depth 1 https://github.com/MISP/misp-guard.git .
    fi
EOF

WORKDIR /srv/misp-guard/src
# install uv
COPY --from=uv /uv /uvx /bin/
# lock requirements and ignore the pinning of tornado
RUN echo "tornado" > overrides.txt
RUN uv pip compile requirements.txt --override overrides.txt -o locked.txt
# install as usual
RUN pip wheel -r locked.txt --no-deps --no-cache-dir -w /wheels/


FROM "${DOCKER_HUB_PROXY}python:3.14-slim-trixie"
ENV DEBIAN_FRONTEND=noninteractive
ARG GUARD_UID=1001
ARG GUARD_GID=1001

RUN <<-EOF
    apt-get update
    apt-get install -y --no-install-recommends \
        jq
    apt-get autoremove -y && apt-get clean -y && rm -rf /var/lib/apt/lists/*
EOF

RUN --mount=type=bind,from=python-build,source=/wheels,target=/wheels \
    pip install --no-cache-dir --no-deps --no-index /wheels/*.whl

# Installation is complete. Keep pip and its vendored dependencies out of the
# runtime, including the bundled wheel that could reinstall them via ensurepip.
RUN python -m pip uninstall --yes pip && \
    python -c 'import pathlib, shutil, sysconfig; shutil.rmtree(pathlib.Path(sysconfig.get_path("stdlib")) / "ensurepip")'

COPY --from=python-build /srv /srv
COPY files/ /

# Non-root by default, and group-0-writable so this also works when
# OpenShift runs the container under its own arbitrary UID (always
# paired with primary group 0, regardless of this image's USER).
RUN groupadd -g "${GUARD_GID}" guard && \
    useradd -l -u "${GUARD_UID}" -g "${GUARD_GID}" -m -d /home/guard -s /usr/sbin/nologin guard && \
    usermod -aG 0 guard && \
    mkdir -p /home/guard/.mitmproxy /misp_guard_ca && \
    chown -R guard:0 /srv /home/guard /misp_guard_ca && \
    chmod -R g=u /srv /home/guard /misp_guard_ca && \
    find /srv /home/guard /misp_guard_ca -type d -exec chmod g+s {} +

ENV HOME=/home/guard
ENV GUARD_PORT=8888
EXPOSE 8888

HEALTHCHECK --interval=2m --timeout=5s --start-period=10s --retries=3 \
    CMD [ "bash", "-c", "</dev/tcp/127.0.0.1/${GUARD_PORT} || exit 1" ]

# Numeric, not "guard": the kubelet can only verify runAsNonRoot against
# a numeric image USER when the pod spec doesn't pin runAsUser itself.
USER ${GUARD_UID}
WORKDIR /srv/misp-guard/src
ENTRYPOINT [ "/entrypoint.sh" ]
