#!/usr/bin/env bash

# ==========================================
# Restore current release pointer
# ==========================================

restore_current_pointer() {
    local current_target

    current_target="$(
        readlink -f -- "$CURRENT_LINK" 2>/dev/null || true
    )"

    if [[ "$current_target" != "$RELEASE_DIR" ]]; then
        return 0
    fi

    if [[ "$PREVIOUS_CURRENT_EXISTS" -eq 1 ]]; then
        local restore_tmp="${PROJECT_ROOT}/.current-rollback.$$"

        if ! ln -s "$ROLLBACK_COMPOSE_DIR" "$restore_tmp"; then
            return 1
        fi

        if ! mv -Tf -- "$restore_tmp" "$CURRENT_LINK"; then
            rm -f -- "$restore_tmp"
            return 1
        fi
    else
        if ! rm -f -- "$CURRENT_LINK"; then
            return 1
        fi
    fi

    log "Previous current release pointer restored."
    return 0
}

# ==========================================
# Automatic rollback
# ==========================================

perform_rollback() {
    log "Deployment failed after production update started."
    log "Starting automatic rollback."

    if ! run_compose \
        "$ROLLBACK_COMPOSE_DIR" \
        "$ROLLBACK_IMAGE_TAG" \
        up -d --no-build app reverb nginx; then

        log "ERROR: Rollback Compose update failed."
        ROLLBACK_FAILED=1
        return 1
    fi

    if ! wait_for_healthy \
        "$ROLLBACK_COMPOSE_DIR" \
        "$ROLLBACK_IMAGE_TAG"; then

        log "ERROR: Rollback health check failed."
        ROLLBACK_FAILED=1
        return 1
    fi

    log "Rollback completed successfully."

    if ! restore_current_pointer; then
        log "ERROR: Could not restore current release pointer."
        ROLLBACK_FAILED=1
        return 1
    fi

    return 0
}
