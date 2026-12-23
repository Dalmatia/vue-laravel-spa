#!/usr/bin/env bash

set -Eeuo pipefail

# ==========================================
# Load deployment helpers
# ==========================================
SCRIPT_DIR="$(
    cd -- "$(dirname -- "${BASH_SOURCE[0]}")" \
        && pwd
)"

DEPLOY_HELPER_DIR="${SCRIPT_DIR}/deploy"

for helper in \
    common.sh \
    validation.sh \
    release.sh \
    healthcheck.sh \
    rollback.sh \
    cleanup.sh
do
    helper_path="${DEPLOY_HELPER_DIR}/${helper}"

    [[ -f "$helper_path" ]] \
        || {
            printf '[deploy] ERROR: Helper not found: %s\n' "$helper_path" >&2
            exit 1
        }

    # shellcheck source=/dev/null
    source "$helper_path"
done

# ==========================================
# Register signal and exit handlers
# ==========================================
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ==========================================
# 1. Input validation
# ==========================================
validate_inputs "$@"

# ==========================================
# 2. Environment validation
# ==========================================
validate_environment

# ==========================================
# 3. Deployment lock
# ==========================================
acquire_deployment_lock

# ==========================================
# 4. Existing release path validation
# ==========================================
validate_release_paths

# ==========================================
# 5. Determine and validate rollback target
# ==========================================
determine_rollback_target

# ==========================================
# 6. Fetch and verify target commit
# ==========================================
fetch_and_verify_target

# ==========================================
# 7. Create staging directory
# ==========================================
create_staging_directory

# ==========================================
# 8. Extract and validate source
# ==========================================
extract_release_source

verify_existing_volumes

validate_candidate_release

# ==========================================
# 9. Finalize release directory
# ==========================================
finalize_release_directory

# ==========================================
# 10. Build release images
# ==========================================
build_release_images

# ==========================================
# 11. Update production containers
# ==========================================
log "Starting production container update."

# From this point, failures require rollback.
ROLLBACK_REQUIRED=1

run_compose \
    "$RELEASE_DIR" \
    "$RELEASE_ID" \
    up -d --no-build app reverb nginx

log "Compose update command completed."

# ==========================================
# 12. Health check
# ==========================================
if ! wait_for_healthy "$RELEASE_DIR" "$RELEASE_ID"; then
    fail "New deployment failed health checks."
fi

# ==========================================
# 13. Update current release pointer
# ==========================================
log "Updating current release pointer."

CURRENT_LINK_TMP="${PROJECT_ROOT}/.current-${RELEASE_ID}.$$"

if [[ -e "$CURRENT_LINK_TMP" || -L "$CURRENT_LINK_TMP" ]]; then
    fail "Temporary current pointer already exists."
fi

ln -s "$RELEASE_DIR" "$CURRENT_LINK_TMP"

mv -Tf -- "$CURRENT_LINK_TMP" "$CURRENT_LINK"

CURRENT_LINK_TMP=""

# Deployment is now considered successful.
ROLLBACK_REQUIRED=0

# ==========================================
# 14. Deployment completed
# ==========================================
log "Production deployment completed successfully."
log "Commit: ${TARGET_SHA}"
log "Deployment ID: ${DEPLOYMENT_ID}"
log "Release ID: ${RELEASE_ID}"
log "Release directory: ${RELEASE_DIR}"
log "Current release: ${CURRENT_LINK}"
