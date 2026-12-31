#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml)

if [[ ${1:-} == --runtime ]]; then
  compose+=(-f docker-compose.homelab.ci.yaml)
  "${compose[@]}" exec -T litellm python3 -c '
import urllib.error
import urllib.request

try:
    urllib.request.urlopen("http://magpie:3425/v1/models", timeout=5)
except urllib.error.HTTPError as error:
    assert error.code == 401, error.code
else:
    raise AssertionError("Magpie accepted a request without a gateway key")
'
  status=$(
    "${compose[@]}" exec -T magpie-ts \
      wget -S -O /dev/null -T 5 http://magpie:3430/ 2>&1 || true
  )
  if [[ $status != *'HTTP/1.1 401 '* ]]; then
    printf '%s\n' 'Magpie Web must be reachable and reject a request without its web key.' >&2
    exit 1
  fi
  exit
fi

if ! "${compose[@]}" config --format json | jq -e '
  .services as $s |
  .networks.magpie_internal.internal == true and
  (.networks.magpie_bridge | .driver == "bridge" and .internal != true) and
  ($s.magpie.networks | keys == ["magpie_bridge", "magpie_internal"]) and
  ($s["magpie-ts"].networks | keys == ["magpie_bridge"]) and
  ($s.litellm.networks | keys == ["ai_network", "magpie_internal", "postgres_internal"]) and
  ([ $s | to_entries[] | select((.value.networks // {}) | has("magpie_internal")) | .key ] | sort) == ["litellm", "magpie"] and
  ($s | [.magpie, .["magpie-ts"]] | all(.[]; (.ports // []) == [] and .network_mode == null)) and
  $s["magpie-ts"].environment.TS_USERSPACE == "false" and
  $s["magpie-ts"].environment.TS_EXTRA_ARGS == "--advertise-tags=tag:type-docker,tag:hosting-onpremise,tag:svc-magpie" and
  $s.magpie.dns == $s["magpie-ts"].dns and
  ($s.magpie.environment.MAGPIE_WEB_KEY | length >= 16) and
  $s["open-webui"].environment.OPENAI_API_BASE_URL == "http://litellm:4000/v1"
' >/dev/null; then
  printf '%s\n' 'Magpie must have private Docker paths for LiteLLM and its Tailscale sidecar.' >&2
  exit 1
fi
