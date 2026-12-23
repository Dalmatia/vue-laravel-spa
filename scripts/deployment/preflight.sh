#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(
    cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd
)"

HELPER_DIR="${SCRIPT_DIR}/preflight"

export HOME="${HOME:-/root}"

TARGET_SHA="${1:-}"

source "${HELPER_DIR}/common.sh"
source "${HELPER_DIR}/validate-environment.sh"
source "${HELPER_DIR}/inspect-git.sh"
source "${HELPER_DIR}/inspect-compose.sh"
source "${HELPER_DIR}/inspect-resources.sh"

[[ "$TARGET_SHA" =~ ^[0-9a-f]{40}$ ]] ||
    preflight_fail "Invalid target SHA."

echo "Production preflight: READ ONLY"
echo "Candidate: ${TARGET_SHA}"

validate_environment
inspect_git
inspect_compose
inspect_resources

echo "Preflight completed successfully."
echo "No deployment or modification was performed."
