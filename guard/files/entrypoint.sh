#!/bin/sh

# Entry point for misp-guard.
# This ensures MISP-core's IP is set at runtime when misp-guard starts.
# config.json must reflect this structure to ensure the source container is targeted
# {
#   "instances": {
#     "misp_container": {
#       "ip": "placeholder"
#     }
#   }
# }


set -e

# resolve misp-core from docker dns
if [ -z "$MISP_IP" ]; then
  MISP_IP=$(getent hosts misp-core | awk '{print $1}')
fi

# replace runtime ip into config.json
jq --arg ip "$MISP_IP" \
   '.instances.misp_container.ip = $ip' \
   /config.json > /srv/misp-guard/src/config.json

# optional proxy authentication
AUTH_ARGS=""
if [ -n "$GUARD_USER" ]; then
  AUTH_ARGS="--proxyauth=${GUARD_USER}:${GUARD_PASSWORD}"
fi

# start mitmdump in background
mitmdump \
  -s mispguard.py \
  -p "${GUARD_PORT:-8888}" \
  ${AUTH_ARGS:+"$AUTH_ARGS"} \
  ${GUARD_ARGS:+$GUARD_ARGS} \
  --set config=config.json &

MITM_PID=$!

# wait for mitmproxy CA certificate to exist
while [ ! -f "${HOME:-/home/guard}/.mitmproxy/mitmproxy-ca-cert.pem" ]; do
  sleep 1
done

# Share only the CA certificate with misp-core. mitmproxy-ca.pem also holds
# the CA private key (mitmproxy writes it 0600 on purpose), so it must never
# leave this container. install sets a known mode even when the target
# already exists in the volume, where cp would keep the old mode and owner.
# A failure here must not take the proxy down (set -e would): without the
# certificate only misp-core's TLS verification through misp-guard fails,
# while every other proxied request keeps working.
if ! install -m 0644 "${HOME:-/home/guard}/.mitmproxy/mitmproxy-ca-cert.pem" /misp_guard_ca/mitmproxy-ca-cert.pem; then
  echo "ERROR: could not publish the misp-guard CA certificate to /misp_guard_ca (uid $(id -u), volume owner $(stat -c '%u:%g' /misp_guard_ca))." >&2
  echo "ERROR: misp-core will not trust TLS connections through misp-guard. Run 'docker compose up -d' so misp-core-init fixes the volume ownership, or remove the misp_guard_ca volume and start again." >&2
fi

# Earlier versions copied the key-bearing mitmproxy-ca.pem into the shared
# volume; remove it from existing volumes.
rm -f /misp_guard_ca/mitmproxy-ca.pem || echo "warning: could not remove stale /misp_guard_ca/mitmproxy-ca.pem (contains the CA private key), remove it manually"

wait "$MITM_PID"
