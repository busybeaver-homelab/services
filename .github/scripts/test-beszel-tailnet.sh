#!/usr/bin/env bash
# Check the rendered sidecar wiring and Beszel HTTP access from its private bridge.
set -Eeuo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml)
if [[ ${1:-} == --runtime ]]; then
  compose+=(-f docker-compose.homelab.ci.yaml)
  "${compose[@]}" exec -T beszel-hub-ts wget -q -O /dev/null -T 5 http://beszel-hub:8090/
  curl -fsS --max-time 5 http://127.0.0.1:8090/ >/dev/null
  exit
fi

if ! "${compose[@]}" config --format json | jq -e '
  .services["beszel-hub"] as $hub |
  .services["beszel-hub-ts"] as $sidecar |
  ($hub.networks | keys == ["beszel-hub_bridge"]) and
  ($sidecar.networks | keys == ["beszel-hub_bridge"]) and
  .networks["beszel-hub_bridge"].driver == "bridge" and
  (.networks["beszel-hub_bridge"].internal != true) and
  $hub.mac_address == null and
  $hub.environment.APP_URL == "http://127.0.0.1:8090" and
  ($hub.ports | length == 1 and
    (.[0] | .host_ip == "127.0.0.1" and .target == 8090 and .published == "8090" and .protocol == "tcp")) and
  (($sidecar.ports // []) == []) and
  ($sidecar.dns | length == 1) and $sidecar.dns == $hub.dns and
  $sidecar.environment.TS_HOSTNAME == "beszel" and
  $sidecar.environment.TS_SERVE_CONFIG == null and
  $sidecar.environment.TS_STATE_DIR == "/var/lib/tailscale" and
  ($sidecar.volumes | length == 1 and
    (.[0] | .target == "/var/lib/tailscale" and (.source | endswith("/tailscale/beszel"))))
' >/dev/null; then
  printf '%s\n' 'Beszel must use a dedicated Docker bridge, an explicit LAN binding, and persistent Serve CLI state.' >&2
  exit 1
fi
