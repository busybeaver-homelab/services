#!/usr/bin/env bash
# Check the rendered release and the local ingress listeners in Docker CI.
set -Eeuo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml)

if [[ ${1:-} == --runtime ]]; then
  compose+=(-f docker-compose.homelab.ci.yaml)
  # Serve resolves the LiteLLM service name on the shared Docker bridge.
  "${compose[@]}" exec -T litellm-ts wget -q -O /dev/null -T 5 http://litellm:4000/ui/
  api_status=$(
    "${compose[@]}" exec -T litellm-ts \
      wget -S -O /dev/null -T 5 http://litellm:4000/v1/models 2>&1 || true
  )
  if [[ $api_status != *'HTTP/1.1 401 '* ]]; then
    printf '%s\n' 'LiteLLM must reject API calls without a key.' >&2
    exit 1
  fi
  "${compose[@]}" exec -T litellm python3 -c '
import json
import os
import urllib.error
import urllib.request

def login(password):
    request = urllib.request.Request(
        "http://127.0.0.1:4000/v2/login",
        data=json.dumps({"username": os.environ["UI_USERNAME"], "password": password}).encode(),
        headers={"Content-Type": "application/json"},
    )
    return urllib.request.urlopen(request, timeout=5)

with login(os.environ["UI_PASSWORD"]) as response:
    assert response.status == 200 and json.load(response)["token"]

try:
    with login(os.environ["LITELLM_MASTER_KEY"]):
        raise AssertionError("The master key must not substitute for the configured UI password")
except urllib.error.HTTPError as error:
    assert error.code == 401, error.code
'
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
  ($s["open-webui"].networks | has("ai_network")) and
  ($s.litellm.networks | keys == ["ai_network", "postgres_internal"]) and
  ($s.litellm.environment.UI_USERNAME | length > 0) and
  ($s.litellm.environment.UI_PASSWORD | length > 0) and
  ($s.litellm.environment.UI_PASSWORD != $s.litellm.environment.LITELLM_MASTER_KEY) and
  ($s | has("litellm-ingress") | not) and
  (.networks | has("litellm_internal") | not) and
  $s["litellm-ts"].network_mode == null and
  ($s["litellm-ts"].networks | keys == ["ai_network", "ts_egress"]) and
  $s["litellm-ts"].environment.TS_USERSPACE == "false" and
  ($s["litellm-ts"].devices | length == 1) and
  $s["litellm-ts"].devices == $s["open-webui-ts"].devices and
  ($s["litellm-ts"].cap_add | sort) == ["NET_ADMIN", "NET_RAW"] and
  $s["litellm-ts"].cap_drop == ["ALL"] and
  $s["litellm-ts"].environment.TS_EXTRA_ARGS == "--advertise-tags=tag:type-docker,tag:hosting-onpremise,tag:svc-litellm" and
  $s["litellm-ts"].entrypoint == null and $s["litellm-ts"].command == null and
  $s["litellm-ts"].environment.TS_SERVE_CONFIG == null and
  ($s["litellm-ts"].dns | length == 1) and
  $s["litellm-ts"].dns == $s["node-red-ts"].dns and
  $s["litellm-ts"].environment.TS_STATE_DIR == "/var/lib/tailscale" and
  ($s["litellm-ts"].volumes | length == 1 and
    (.[0] | .type == "bind" and .target == "/var/lib/tailscale" and (.read_only != true) and
      (.source | endswith("/tailscale/litellm")))) and
  ($s | [.litellm, .["litellm-ts"]] | all(.[]; (.ports // []) == []))
' >/dev/null; then
  printf '%s\n' 'LiteLLM ingress isolation or the existing Open WebUI path is missing from the release.' >&2
  exit 1
fi
