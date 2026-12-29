#!/usr/bin/env bash
# Check the release wiring and test reachability from the sidecar in Docker CI.
set -Eeuo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml)
if [[ ${1:-} == --runtime ]]; then
  compose+=(-f docker-compose.homelab.ci.yaml)
  "${compose[@]}" exec -T node-red-ts wget -q -O /dev/null -T 5 http://node-red:1880/
  curl -fsS --max-time 5 http://127.0.0.1:1880/ >/dev/null
  exit
fi

if ! "${compose[@]}" config --format json | jq -e '
  .services["node-red"] as $app |
  .services["node-red-ts"] as $sidecar |
  ($app.networks | keys == ["node-red_bridge"]) and
  ($sidecar.networks | keys == ["node-red_bridge"]) and
  .networks["node-red_bridge"].driver == "bridge" and
  (.networks["node-red_bridge"].internal != true) and
  $app.mac_address == null and
  $app.environment.PORT == "1880" and
  ($app.volumes | map(.target) == ["/data"]) and
  ($app.ports | length == 1 and
    (.[0] | .host_ip == "127.0.0.1" and .target == 1880 and .published == "1880" and .protocol == "tcp")) and
  $sidecar.dns == $app.dns and
  $sidecar.environment.TS_HOSTNAME == "node-red" and
  $sidecar.environment.TS_SERVE_CONFIG == "/var/lib/tailscale/serve.json" and
  $sidecar.environment.TS_STATE_DIR == "/var/lib/tailscale" and
  ($sidecar.volumes | length == 1 and
    (.[0] | .target == "/var/lib/tailscale" and (.source | endswith("/tailscale/node-red")))) and
  (($sidecar.ports // []) == [])
' >/dev/null; then
  printf '%s\n' 'Node-RED must use the dedicated HTTP bridge, explicit host binding, and persistent Serve config.' >&2
  exit 1
fi
