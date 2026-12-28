#!/usr/bin/env bash
# Check the rendered release and the local ingress listeners in Docker CI.
set -Eeuo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml)

if [[ ${1:-} == --runtime ]]; then
  compose+=(-f docker-compose.homelab.ci.yaml)
  "${compose[@]}" exec -T litellm-ts cat /etc/tailscale/serve/serve.json |
    cmp .github/scripts/fixtures/litellm-serve.json -
  status() {
    "${compose[@]}" exec -T litellm-ingress wget -S -O /dev/null -T 5 "$@" 2>&1 |
      awk '/HTTP\/[0-9.]+ [1-5][0-9][0-9]/ { sub(/^.*HTTP\/[0-9.]+ /, ""); status = $1 } END { if (status) print status; else exit 1 }'
  }

  expect_status() {
    local expected=$1 actual
    shift
    actual=$(status "$@" || true)
    if [[ $actual != "$expected" ]]; then
      printf 'Expected HTTP %s, got %s for %s\n' "$expected" "${actual:-no response}" "$*" >&2
      return 1
    fi
  }

  admin=http://127.0.0.1:8080
  api=http://127.0.0.1:8081
  expect_status 200 "$admin/ui/"
  expect_status 401 "$api/v1/models"
  expect_status 401 --post-data='{}' "$api/v1/chat/completions"
  expect_status 401 --post-data='{}' "$api/v1/responses"
  expect_status 403 "$api/ui/"
  expect_status 403 "$api/health/liveliness"
  expect_status 403 "$api/v1/models/"
  expect_status 403 "$api/v1/models?unexpected=1"
  expect_status 403 --post-data='{}' "$api/v1/models"
  expect_status 403 --post-data='{}' "$api/key/generate"
  expect_status 403 "$api/v1/responses"
  # Exercise the existing address from Open WebUI's own network namespace.
  "${compose[@]}" exec -T open-webui python3 -c '
import os
import urllib.request

base = os.environ["OPENAI_API_BASE_URL"]
assert base == "http://litellm:4000/v1", base
with urllib.request.urlopen(base.removesuffix("/v1") + "/health/liveliness", timeout=5) as response:
    assert response.status == 200
'
  exit
fi

if ! "${compose[@]}" config --format json | jq -e '
  .services as $s |
  $s["open-webui"].environment.OPENAI_API_BASE_URL == "http://litellm:4000/v1" and
  ($s["open-webui"].environment.OPENAI_API_KEY | length > 0) and
  $s["open-webui"].depends_on.litellm.condition == "service_healthy" and
  ($s["open-webui"].networks | has("ai_network") and (has("litellm_internal") | not)) and
  ($s.litellm.networks | has("ai_network") and has("postgres_internal") and has("litellm_internal")) and
  .networks.litellm_internal.internal == true and
  ($s["litellm-ts"].networks | keys == ["litellm_internal", "ts_egress"]) and
  $s["litellm-ts"].environment.TS_EXTRA_ARGS == "--advertise-tags=tag:svc-litellm" and
  $s["litellm-ts"].entrypoint == null and $s["litellm-ts"].command == null and
  $s["litellm-ts"].environment.TS_SERVE_CONFIG == "/etc/tailscale/serve/serve.json" and
  any($s["litellm-ts"].volumes[];
    .type == "bind" and .target == "/etc/tailscale/serve" and .read_only == true and
    (.source | endswith("/tailscale/litellm-serve"))) and
  $s["litellm-ingress"].network_mode == "service:litellm-ts" and
  $s["litellm-ingress"].depends_on["litellm-ts"].restart == true and
  ($s | [.litellm, .["litellm-ts"], .["litellm-ingress"]] | all(.[]; (.ports // []) == []))
' >/dev/null; then
  printf '%s\n' 'LiteLLM ingress isolation or the existing Open WebUI path is missing from the release.' >&2
  exit 1
fi

jq -e --arg domain '${TS_CERT_DOMAIN}' '
  .TCP == {"443": {"HTTPS": true}, "8443": {"HTTPS": true}} and
  .AllowFunnel == {} and
  .Web == {
    ($domain + ":443"): {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8080"}}},
    ($domain + ":8443"): {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8081"}}}
  }
' .github/scripts/fixtures/litellm-serve.json >/dev/null
