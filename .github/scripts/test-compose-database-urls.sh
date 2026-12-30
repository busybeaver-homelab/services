#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
raw_password='ci/p@ss:#?%'
encoded_password=$(jq -rn --arg value "${raw_password}" '$value | @uri')
compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml -f docker-compose.homelab.ci.yaml config)

HOMELAB_SECRETS_DIRECTORY=/test/homelab-secrets POSTGRES_PASSWORD_URLENCODED="${encoded_password}" \
  "${compose[@]}" --format json |
  jq -e --arg encoded "${encoded_password}" '
    . as $model | .services as $services |
    [
      ["adguard-home-ts", "ts_authkey_adguard_home"],
      ["beszel-hub-ts", "ts_authkey_beszel"],
      ["node-red-ts", "ts_authkey_node_red"],
      ["litellm-ts", "ts_authkey_litellm"],
      ["open-webui-ts", "ts_authkey_open_webui"],
      ["postgres", "postgres_password"],
      ["open-webui", "open_webui_secret_key"]
    ] as $grants |
    $services.postgres.environment.POSTGRES_PASSWORD_FILE == "/run/secrets/postgres_password" and
    ($services.postgres.environment | has("POSTGRES_PASSWORD") | not) and
    $services["open-webui"].environment.WEBUI_SECRET_KEY_FILE == "/run/secrets/open_webui_secret_key" and
    ($services["open-webui"].environment | has("WEBUI_SECRET_KEY") | not) and
    ([.secrets | keys[]] | sort) == ([$grants[][1]] | sort) and
    all($grants[]; . as [$service, $secret] |
      ($services[$service].secrets[0].target // $secret) as $target |
      $model.secrets[$secret].file == "/test/homelab-secrets/\($secret)" and
      ($services[$service].secrets | length) == 1 and
      $services[$service].secrets[0].source == $secret and
      ($target == $secret or $target == "/run/secrets/\($secret)") and
      if ($service | endswith("-ts")) then
        $services[$service].environment.TS_AUTHKEY == "file:/run/secrets/\($secret)"
      else true end
    ) and
    ([.services[] | .secrets[]?] | length) == ($grants | length) and
    $services.litellm.environment.DATABASE_URL == "postgresql://appuser:\($encoded)@postgres:5432/litellm" and
    $services["open-webui"].environment.DATABASE_URL == "postgresql://appuser:\($encoded)@postgres:5432/openwebui"
  ' >/dev/null

if POSTGRES_PASSWORD_URLENCODED='' "${compose[@]}" --quiet 2>/dev/null; then
  printf 'Compose accepted an empty URL-encoded password\n' >&2
  exit 1
fi

if HOMELAB_SECRETS_DIRECTORY='' "${compose[@]}" --quiet 2>/dev/null; then
  printf 'Compose accepted an empty host secret directory\n' >&2
  exit 1
fi
