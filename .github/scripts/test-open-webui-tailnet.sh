#!/usr/bin/env bash
# Check the rendered release and the HTTP backend from the Tailscale sidecar.
set -Eeuo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml)
if [[ ${1:-} == --runtime ]]; then
  compose+=(-f docker-compose.homelab.ci.yaml)
  "${compose[@]}" exec -T open-webui-ts wget -q -O /dev/null -T 5 http://open-webui:8080/health
  exit
fi

if ! "${compose[@]}" config --format json | jq -e '
  .services["open-webui"] as $app |
  .services["open-webui-ts"] as $sidecar |
  ($app.networks | keys == ["ai_network", "open-webui_internal", "postgres_internal"]) and
  ($sidecar.networks | keys == ["open-webui_internal", "ts_egress"]) and
  .networks["open-webui_internal"].driver == "bridge" and
  .networks["open-webui_internal"].internal == true and
  .networks.postgres_internal.internal == true and
  ((.services.postgres.ports // []) == []) and
  $app.mac_address == null and
  (($app.ports // []) == []) and
  (($sidecar.ports // []) == []) and
  $app.environment.PORT == "8080" and
  $app.environment.OPENAI_API_BASE_URL == "http://litellm:4000/v1" and
  ($sidecar.dns | length == 1) and $sidecar.dns == $app.dns and
  $sidecar.environment.TS_HOSTNAME == "open-webui" and
  $sidecar.environment.TS_SERVE_CONFIG == null and
  $sidecar.environment.TS_STATE_DIR == "/var/lib/tailscale" and
  ($sidecar.volumes | length == 1 and
    (.[0] | .target == "/var/lib/tailscale" and (.source | endswith("/tailscale/open-webui"))))
' >/dev/null; then
  printf '%s\n' 'Open WebUI must use only Docker bridges and persistent Serve CLI state with no published ports.' >&2
  exit 1
fi
