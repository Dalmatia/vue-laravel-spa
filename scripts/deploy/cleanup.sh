#!/usr/bin/env bash

# ==========================================
# Deployment cleanup and EXIT handler
# ==========================================

cleanup() {
    local exit_code=$?
    local current_target

    trap - EXIT
    trap '' INT TERM
    set +e

    # --------------------------------------
    # Remove only this invocation's staging directory
    # --------------------------------------

    if [[ -n "$STAGING_DIR" \
        && ( -e "$STAGING_DIR" || -L "$STAGING_DIR" ) ]]; then

        case "$STAGING_DIR" in
            "${RELEASES_DIR}/.staging-${RELEASE_ID}".*)
                log "Removing incomplete staging directory."

                if ! rm -rf -- "$STAGING_DIR"; then
                    log "WARNING: Could not remove staging directory."
                fi
                ;;
            *)
                log "WARNING: Unexpected staging path. Skipping cleanup."
                ;;
        esac
    fi

    # --------------------------------------
    # Remove incomplete temporary current pointer
    # --------------------------------------

    if [[ -n "$CURRENT_LINK_TMP" \
        && ( -e "$CURRENT_LINK_TMP" || -L "$CURRENT_LINK_TMP" ) ]]; then

        rm -f -- "$CURRENT_LINK_TMP"
    fi

    # --------------------------------------
    # Automatic rollback
    # --------------------------------------

    if [[ "$ROLLBACK_REQUIRED" -eq 1 ]]; then
        perform_rollback
    fi

    # --------------------------------------
    # Remove only this invocation's failed release
    # --------------------------------------

    if [[ "$exit_code" -ne 0 && "$RELEASE_CREATED" -eq 1 ]]; then

        if [[ "$ROLLBACK_FAILED" -eq 1 ]]; then
            log "Keeping failed release for manual investigation."

        else
            current_target="$(
                readlink -f -- "$CURRENT_LINK" 2>/dev/null || true
            )"

            if [[ "$current_target" == "$RELEASE_DIR" ]]; then
                log "ERROR: Current pointer still references the failed release."
                log "Keeping release and deployment lock for manual investigation."
                ROLLBACK_FAILED=1

            elif [[ "$RELEASE_DIR" != "${RELEASES_DIR}/${RELEASE_ID}" ]]; then
                log "ERROR: Unexpected release path. Skipping cleanup."
                ROLLBACK_FAILED=1

            elif [[ -L "$RELEASE_DIR" ]]; then
                log "ERROR: Release path is a symbolic link. Skipping cleanup."
                ROLLBACK_FAILED=1

            elif [[ -d "$RELEASE_DIR" ]]; then
                log "Removing failed release created by this deployment."

                if rm -rf -- "$RELEASE_DIR"; then
                    log "Failed release directory removed."
                else
                    log "ERROR: Could not remove failed release."
                    ROLLBACK_FAILED=1
                fi

            elif [[ -e "$RELEASE_DIR" ]]; then
                log "ERROR: Unexpected release path type. Skipping cleanup."
                ROLLBACK_FAILED=1
            fi
        fi
    fi

    # --------------------------------------
    # Release lock only when rollback is safe
    # --------------------------------------

    if [[ "$LOCK_ACQUIRED" -eq 1 ]]; then
        if [[ "$ROLLBACK_FAILED" -eq 1 ]]; then
            log "CRITICAL: Deployment lock is being retained."
            log "Manual investigation is required."

        elif ! rmdir -- "$LOCK_DIR" 2>/dev/null; then
            log "WARNING: Could not remove deployment lock."
        fi
    fi

    if [[ "$exit_code" -ne 0 ]]; then
        log "Deployment failed."
    fi

    exit "$exit_code"
}
