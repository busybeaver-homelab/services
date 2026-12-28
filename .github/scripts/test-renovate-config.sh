#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
# Run with a Renovate CLI and GitHub API access to resolve the shared preset.
renovate_bin=${1:-renovate}
LOG_FORMAT=json LOG_LEVEL=info "${renovate_bin}" --platform=local --dry-run=extract --print-config=true |
  jq -es '
    any(.[]; .msg == "Dependency extraction complete" and .stats.managers["docker-compose"].depCount > 0) and
    any(.[];
      .msg == "Full resolved config and hostRules including presets" and
      .config.internalChecksFilter == "strict" and
      (.config.packageRules | any(.pinDigests == true and .matchDepTypes == ["action", "workflow"])) and
      (.config.packageRules | map(select(.minimumReleaseAgeBehaviour == "timestamp-optional")) |
        length == 1 and
        .[0].matchDatasources == ["docker"] and
        .[0].matchPackageNames == ["ghcr.io/**"]))
  '
