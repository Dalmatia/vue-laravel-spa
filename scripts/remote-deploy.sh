#!/usr/bin/env bash

set -Eeuo pipefail

# ==========================================
# Remote deployment bootstrap
# ==========================================

APP_DIR="/home/ssm-user/vue-laravel-spa"
GIT_REMOTE="origin"
GIT_BRANCH="main"

TARGET_SHA="${1:-}"
DEPLOYMENT_ID="${2:-}"
DEPLOY_MODE="${3:-}"

STAGING_DIR=""

log() {
    printf '[remote-deploy] %s\n' "$*"
}

fail() {
    printf '[remote-deploy] ERROR: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    local exit_code=$?

    trap - EXIT

    if [[ -n "$STAGING_DIR" &&
          -d "$STAGING_DIR" &&
          ! -L "$STAGING_DIR" &&
          "$(dirname "$STAGING_DIR")" == "/tmp" &&
          "$(basename "$STAGING_DIR")" == daily-outfit-deploy."${TARGET_SHA}".* ]]; then

        rm -rf -- "$STAGING_DIR"
    fi

    exit "$exit_code"
}

trap cleanup EXIT

# ------------------------------------------
# Validate inputs
# ------------------------------------------

[[ "$TARGET_SHA" =~ ^[0-9a-f]{40}$ ]] ||
    fail "Invalid target SHA."

[[ "$DEPLOYMENT_ID" =~ ^[0-9]+-[0-9]+$ ]] ||
    fail "Invalid deployment ID."

[[ "$DEPLOY_MODE" == "workflow_run" ||
   "$DEPLOY_MODE" == "workflow_dispatch" ]] ||
    fail "Invalid deployment mode."

[[ -d "$APP_DIR/.git" ]] ||
    fail "Production Git repository not found."

[[ -f "$APP_DIR/.env" && ! -L "$APP_DIR/.env" ]] ||
    fail "Production .env file is missing or invalid."

export HOME="${HOME:-/root}"

git_safe() {
    git -c safe.directory="$APP_DIR" -C "$APP_DIR" "$@"
}

# ------------------------------------------
# Verify target commit
# ------------------------------------------

log "Fetching the latest main branch..."

git_safe fetch --no-tags "$GIT_REMOTE" \
    "refs/heads/${GIT_BRANCH}:refs/remotes/${GIT_REMOTE}/${GIT_BRANCH}"

git_safe cat-file -e "${TARGET_SHA}^{commit}" ||
    fail "Target commit does not exist in the production repository."

MAIN_REF="refs/remotes/${GIT_REMOTE}/${GIT_BRANCH}"

git_safe merge-base --is-ancestor "$TARGET_SHA" "$MAIN_REF" ||
    fail "Target commit is not an ancestor of origin/main."

# Prevent an older workflow_run event from deploying over newer main.
if [[ "$DEPLOY_MODE" == "workflow_run" ]]; then
    MAIN_SHA="$(git_safe rev-parse "$MAIN_REF")"

    if [[ "$TARGET_SHA" != "$MAIN_SHA" ]]; then
        log "Automatic deployment aborted: target is no longer the latest main commit."
        log "Target SHA: $TARGET_SHA"
        log "Main SHA:   $MAIN_SHA"
        exit 1
    fi
fi

# ------------------------------------------
# Create a private temporary directory
# ------------------------------------------

STAGING_DIR="$(mktemp -d \
    "/tmp/daily-outfit-deploy.${TARGET_SHA}.XXXXXX")"

[[ -d "$STAGING_DIR" && ! -L "$STAGING_DIR" ]] ||
    fail "Failed to create a safe staging directory."

log "Staging directory created."


# ------------------------------------------
# Validate Git tree before extraction
# ------------------------------------------

log "Checking deployment file entries in the Git tree..."

TREE_ENTRIES="$(git_safe ls-tree -r "$TARGET_SHA" \
    -- scripts/deploy-production.sh scripts/deploy)"

TREE_FILE_COUNT=0

while IFS=$'\t' read -r metadata path; do
    [[ -n "$metadata" && -n "$path" ]] ||
        fail "Invalid Git tree entry."

    read -r mode type object_id <<< "$metadata"

    [[ "$object_id" =~ ^[0-9a-f]{40,64}$ ]] ||
        fail "Invalid Git object ID: $path"

    [[ "$type" == "blob" ]] ||
        fail "Deployment entry is not a regular Git blob: $path"

    [[ "$mode" == "100644" || "$mode" == "100755" ]] ||
        fail "Unsupported Git file mode: $mode ($path)"

    case "$path" in
        scripts/deploy-production.sh|\
        scripts/deploy/common.sh|\
        scripts/deploy/validation.sh|\
        scripts/deploy/release.sh|\
        scripts/deploy/healthcheck.sh|\
        scripts/deploy/rollback.sh|\
        scripts/deploy/cleanup.sh)
            ;;
        *)
            fail "Unexpected deployment file: $path"
            ;;
    esac

    TREE_FILE_COUNT=$((TREE_FILE_COUNT + 1))
done <<< "$TREE_ENTRIES"

[[ "$TREE_FILE_COUNT" -eq 7 ]] ||
    fail "Unexpected Git tree file count: $TREE_FILE_COUNT (expected 7)."

log "Git tree validation passed."

# ------------------------------------------
# Retrieve all deployment files from one SHA
# ------------------------------------------

log "Retrieving deployment files from target commit..."

git_safe archive --format=tar "$TARGET_SHA" \
    scripts/deploy-production.sh \
    scripts/deploy |
    tar -xf - -C "$STAGING_DIR"

ENTRYPOINT="${STAGING_DIR}/scripts/deploy-production.sh"
HELPER_DIR="${STAGING_DIR}/scripts/deploy"

# ------------------------------------------
# Validate retrieved files
# ------------------------------------------

EXPECTED_FILES=(
    "$ENTRYPOINT"
    "${HELPER_DIR}/common.sh"
    "${HELPER_DIR}/validation.sh"
    "${HELPER_DIR}/release.sh"
    "${HELPER_DIR}/healthcheck.sh"
    "${HELPER_DIR}/rollback.sh"
    "${HELPER_DIR}/cleanup.sh"
)

log "Validating retrieved deployment files..."

for file in "${EXPECTED_FILES[@]}"; do
    [[ -f "$file" ]] ||
        fail "Required deployment file is missing: ${file#"$STAGING_DIR"/}"

    [[ ! -L "$file" ]] ||
        fail "Symbolic links are not allowed: ${file#"$STAGING_DIR"/}"

    [[ -s "$file" ]] ||
        fail "Deployment file is empty: ${file#"$STAGING_DIR"/}"

    bash -n "$file" ||
        fail "Bash syntax validation failed: ${file#"$STAGING_DIR"/}"

    log "Validated: ${file#"$STAGING_DIR"/}"
done

# Reject unexpected symbolic links anywhere in the extracted tree.
SYMLINK_FOUND="$(find "$STAGING_DIR" -type l -print -quit)"

if [[ -n "$SYMLINK_FOUND" ]]; then
    fail "Unexpected symbolic link found in the staging directory."
fi

# Ensure the expected set contains exactly seven regular files.
ACTUAL_FILE_COUNT="$(
    find "$STAGING_DIR/scripts" -type f | wc -l | tr -d '[:space:]'
)"

[[ "$ACTUAL_FILE_COUNT" == "7" ]] ||
    fail "Unexpected deployment file count: ${ACTUAL_FILE_COUNT} (expected 7)."

# ------------------------------------------
# Execute the verified deployment entrypoint
# ------------------------------------------

log "All seven deployment files passed validation."
log "Starting deployment: ${TARGET_SHA}-${DEPLOYMENT_ID}"

bash "$ENTRYPOINT" "$TARGET_SHA" "$DEPLOYMENT_ID"

log "Deployment entrypoint completed successfully."
