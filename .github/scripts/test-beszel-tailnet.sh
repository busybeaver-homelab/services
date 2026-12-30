#!/usr/bin/env bash
# Check the rendered sidecar wiring and Beszel HTTP access from its private bridge.
set -Eeuo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml)
if [[ ${1:-} == --runtime ]]; then
  compose+=(-f docker-compose.homelab.ci.yaml)
  "${compose[@]}" exec -T beszel-hub-ts wget -q -O /dev/null -T 5 http://beszel-hub:8090/
  exit
fi

if ! "${compose[@]}" config --format json | jq -e '
  .services["beszel-hub"] as $hub |
  .services["beszel-hub-ts"] as $sidecar |
  ($hub.networks | keys == ["beszel-hub_internal", "dockervlan"]) and
  ($sidecar.networks | keys == ["beszel-hub_internal", "ts_egress"]) and
  .networks["beszel-hub_internal"].driver == "bridge" and
  .networks["beszel-hub_internal"].internal == true and
  (($hub.ports // []) == []) and
  (($sidecar.ports // []) == []) and
  ($sidecar.dns | length == 1) and $sidecar.dns == $hub.dns and
  $sidecar.environment.TS_HOSTNAME == "beszel" and
  $sidecar.environment.TS_SERVE_CONFIG == null and
  $sidecar.environment.TS_STATE_DIR == "/var/lib/tailscale" and
  ($sidecar.volumes | length == 1 and
    (.[0] | .target == "/var/lib/tailscale" and (.source | endswith("/tailscale/beszel"))))
' >/dev/null; then
  printf '%s\n' 'Beszel must keep its LAN attachment and private sidecar bridge, with explicit sidecar DNS and CLI-managed Serve.' >&2
  exit 1
fi
