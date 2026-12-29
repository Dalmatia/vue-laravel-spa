#!/usr/bin/env bash

# ==========================================
# Determine rollback target
# ==========================================

determine_rollback_target() {
    if [[ -L "$CURRENT_LINK" ]]; then
        log "Existing release pointer found."

        ROLLBACK_COMPOSE_DIR="$(
            readlink -f -- "$CURRENT_LINK"
        )" || fail "Could not resolve current release pointer."

        local releases_real

        releases_real="$(readlink -f -- "$RELEASES_DIR")"

        [[ -d "$ROLLBACK_COMPOSE_DIR" ]] \
            || fail "Current release directory is missing."

        [[ "$(dirname "$ROLLBACK_COMPOSE_DIR")" == "$releases_real" ]] \
            || fail "Current release points outside releases directory."

        ROLLBACK_IMAGE_TAG="$(basename "$ROLLBACK_COMPOSE_DIR")"

        # Support legacy SHA-only and new SHA-deployment-ID releases.
        if [[ ! "$ROLLBACK_IMAGE_TAG" =~ ^[0-9a-f]{40}$ \
            && ! "$ROLLBACK_IMAGE_TAG" =~ ^[0-9a-f]{40}-[0-9]+-[0-9]+$ ]]; then

            fail "Current release has an invalid release identifier."
        fi

        PREVIOUS_CURRENT_EXISTS=1
    else
        log "No previous release pointer found."
        log "Using existing production configuration for rollback."

        ROLLBACK_COMPOSE_DIR="$PROJECT_ROOT"
        ROLLBACK_IMAGE_TAG="latest"

        [[ -f "$PROJECT_ROOT/compose.prod.yml" ]] \
            || fail "Existing production Compose file is unavailable."
    fi

    # Validate rollback configuration and images before building.
    run_compose \
        "$ROLLBACK_COMPOSE_DIR" \
        "$ROLLBACK_IMAGE_TAG" \
        config --quiet \
        || fail "Rollback Compose configuration is invalid."

    verify_images "$ROLLBACK_IMAGE_TAG" \
        || fail "Rollback images are unavailable."

    validate_volume_mapping \
        "$ROLLBACK_COMPOSE_DIR" \
        "$ROLLBACK_IMAGE_TAG" \
        || fail "Rollback volume mapping is invalid."

    log "Rollback target verified."
    log "Rollback image tag: ${ROLLBACK_IMAGE_TAG}"
}

# ==========================================
# Fetch and verify target commit
# ==========================================

fetch_and_verify_target() {
    log "Fetching origin/main."

    git -c safe.directory="$PROJECT_ROOT" \
        -C "$PROJECT_ROOT" fetch \
        --no-tags \
        "$GIT_REMOTE" \
        "refs/heads/${GIT_BRANCH}:refs/remotes/${GIT_REMOTE}/${GIT_BRANCH}"

    log "Checking target commit."

    if ! git -c safe.directory="$PROJECT_ROOT" \
        -C "$PROJECT_ROOT" cat-file -e \
        "${TARGET_SHA}^{commit}" 2>/dev/null; then

        fail "Target commit does not exist."
    fi

    if ! git -c safe.directory="$PROJECT_ROOT" \
        -C "$PROJECT_ROOT" merge-base --is-ancestor \
        "$TARGET_SHA" \
        "refs/remotes/${GIT_REMOTE}/${GIT_BRANCH}"; then

        fail "Target commit is not contained in origin/main."
    fi

    log "Target commit verified."
}

# ==========================================
# Create staging directory
# ==========================================

create_staging_directory() {
    STAGING_DIR="$(
        mktemp -d "${RELEASES_DIR}/.staging-${RELEASE_ID}.XXXXXX"
    )"

    log "Staging directory created."
}

# ==========================================
# Extract source archive
# ==========================================

extract_release_source() {
    log "Extracting source archive."

    git -c safe.directory="$PROJECT_ROOT" \
        -C "$PROJECT_ROOT" archive "$TARGET_SHA" \
        | tar -x -C "$STAGING_DIR"

    chmod 755 "$STAGING_DIR" \
        || fail "Could not set staging directory permissions."

    [[ -f "$STAGING_DIR/compose.prod.yml" ]] \
        || fail "Compose file missing from target commit."

    [[ -f "$STAGING_DIR/.dockerignore" ]] \
        || fail ".dockerignore missing from target commit."

    [[ -f "$STAGING_DIR/docker/php/Dockerfile.prod" ]] \
        || fail "Production Dockerfile not found."

    [[ -f "$STAGING_DIR/docker/nginx/default.prod.conf" ]] \
        || fail "Production Nginx configuration not found."

    ln -s ../../.env "$STAGING_DIR/.env"

    [[ -L "$STAGING_DIR/.env" ]] \
        || fail "Environment symlink creation failed."
}

# ==========================================
# Validate candidate Compose configuration
# ==========================================

validate_candidate_release() {
    local image_output
    local expected_app_image
    local expected_nginx_image
    local app_count
    local nginx_count

    log "Validating candidate Compose configuration."

    run_compose \
        "$STAGING_DIR" \
        "$RELEASE_ID" \
        config --quiet

    image_output="$(
        run_compose \
            "$STAGING_DIR" \
            "$RELEASE_ID" \
            config --images
    )"

    expected_app_image="daily-outfit-app:${RELEASE_ID}"
    expected_nginx_image="daily-outfit-nginx:${RELEASE_ID}"

    app_count="$(
        printf '%s\n' "$image_output" \
            | grep -Fxc "$expected_app_image" || true
    )"

    nginx_count="$(
        printf '%s\n' "$image_output" \
            | grep -Fxc "$expected_nginx_image" || true
    )"

    [[ "$app_count" -eq 2 ]] \
        || fail "Unexpected application image configuration."

    [[ "$nginx_count" -eq 1 ]] \
        || fail "Unexpected Nginx image configuration."

    validate_volume_mapping \
        "$STAGING_DIR" \
        "$RELEASE_ID" \
        || fail "Candidate volume mapping is invalid."

    log "Candidate configuration verified."
}

# ==========================================
# Finalize release directory
# ==========================================

finalize_release_directory() {
    log "Finalizing release."

    if [[ -e "$RELEASE_DIR" || -L "$RELEASE_DIR" ]]; then
        fail "Release directory appeared during deployment."
    fi

    if ! mv -Tn -- "$STAGING_DIR" "$RELEASE_DIR"; then
        fail "Could not finalize release directory."
    fi

    # GNU mv -n may return success without moving when the destination
    # already exists. Confirm that the staging directory disappeared.
    if [[ -e "$STAGING_DIR" || -L "$STAGING_DIR" ]]; then
        fail "Release finalization was skipped or incomplete."
    fi

    # The staging directory was moved and the destination is a real
    # directory. Mark ownership immediately so cleanup can handle failures.
    [[ -d "$RELEASE_DIR" && ! -L "$RELEASE_DIR" ]] \
        || fail "Final release directory is invalid."

    RELEASE_CREATED=1
    STAGING_DIR=""

    log "Release prepared successfully."
}

# ==========================================
# Build release images
# ==========================================

build_release_images() {
    log "Building application image."

    run_compose \
        "$RELEASE_DIR" \
        "$RELEASE_ID" \
        build app

    log "Application image build completed."

    log "Building Nginx image."

    run_compose \
        "$RELEASE_DIR" \
        "$RELEASE_ID" \
        build nginx

    log "Nginx image build completed."

    verify_images "$RELEASE_ID" \
        || fail "Newly built images are unavailable."

    log "New images verified."
}
