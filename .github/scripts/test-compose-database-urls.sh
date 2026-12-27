#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
raw_password='ci/p@ss:#?%'
encoded_password=$(jq -rn --arg value "${raw_password}" '$value | @uri')
compose=(docker compose --env-file .env.ci -f docker-compose.homelab.yaml -f docker-compose.homelab.ci.yaml config)

POSTGRES_PASSWORD="${raw_password}" POSTGRES_PASSWORD_URLENCODED="${encoded_password}" \
  "${compose[@]}" --format json |
  jq -e --arg raw "${raw_password}" --arg encoded "${encoded_password}" '
    .services as $services |
    $services.postgres.environment.POSTGRES_PASSWORD == $raw and
    $services.litellm.environment.DATABASE_URL == "postgresql://appuser:\($encoded)@postgres:5432/litellm" and
    $services["open-webui"].environment.DATABASE_URL == "postgresql://appuser:\($encoded)@postgres:5432/openwebui"
  ' >/dev/null

if POSTGRES_PASSWORD_URLENCODED='' "${compose[@]}" --quiet 2>/dev/null; then
  printf 'Compose accepted an empty URL-encoded password\n' >&2
  exit 1
fi
