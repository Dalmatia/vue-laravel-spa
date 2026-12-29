#!/usr/bin/env bash

# ==========================================
# Input validation
# ==========================================
validate_inputs() {
    if [[ $# -ne 2 ]]; then
        fail "Usage: deploy-production.sh <40-character-commit-sha> <deployment-id>"
    fi

    TARGET_SHA="$1"
    DEPLOYMENT_ID="$2"

    if [[ ! "$TARGET_SHA" =~ ^[0-9a-f]{40}$ ]]; then
        fail "Invalid commit SHA."
    fi

    if [[ ! "$DEPLOYMENT_ID" =~ ^[0-9]+-[0-9]+$ ]]; then
        fail "Invalid deployment ID."
    fi

    RELEASE_ID="${TARGET_SHA}-${DEPLOYMENT_ID}"
    RELEASE_DIR="${RELEASES_DIR}/${RELEASE_ID}"
}

# ==========================================
# Environment validation
# ==========================================
validate_environment() {
    [[ -d "$PROJECT_ROOT" ]] \
        || fail "Project directory not found."

    [[ -d "$PROJECT_ROOT/.git" ]] \
        || fail "Git repository not found."

    [[ -f "$PROJECT_ROOT/.env" ]] \
        || fail "Production .env not found."

    [[ ! -L "$PROJECT_ROOT/.env" ]] \
        || fail "Production .env must be a regular file."

    [[ -r "$PROJECT_ROOT/.env" ]] \
        || fail "Production .env is not readable."

    if [[ -L "$RELEASES_DIR" ]]; then
        fail "Releases directory must not be a symbolic link."
    elif [[ -e "$RELEASES_DIR" ]]; then
        [[ -d "$RELEASES_DIR" ]] \
            || fail "Releases path exists but is not a directory."
    else
        mkdir -p "$RELEASES_DIR" \
            || fail "Could not create releases directory."
    fi

    local command_name

    for command_name in \
        docker \
        git \
        tar \
        jq \
        curl \
        readlink \
        mv
    do
        command -v "$command_name" >/dev/null 2>&1 \
            || fail "${command_name} is unavailable."
    done

    local git_root

    git_root="$(
        git -c safe.directory="$PROJECT_ROOT" \
            -C "$PROJECT_ROOT" \
            rev-parse --show-toplevel
    )"

    [[ "$git_root" == "$PROJECT_ROOT" ]] \
        || fail "Unexpected Git repository root."
}

# ==========================================
# Deployment lock
# ==========================================
acquire_deployment_lock() {
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        fail "Another deployment may be running. Check the existing lock."
    fi

    LOCK_ACQUIRED=1

    log "Deployment lock acquired."
}

# ==========================================
# Existing release path validation
# ==========================================
validate_release_paths() {
    if [[ -e "$RELEASE_DIR" || -L "$RELEASE_DIR" ]]; then
        fail "Release already exists: ${RELEASE_ID}"
    fi

    if [[ -e "$CURRENT_LINK" && ! -L "$CURRENT_LINK" ]]; then
        fail "Current release path exists but is not a symbolic link."
    fi
}

# ==========================================
# Docker image validation
# ==========================================
verify_images() {
    local image_tag="$1"

    docker image inspect \
        "daily-outfit-app:${image_tag}" \
        >/dev/null 2>&1 \
        || return 1

    docker image inspect \
        "daily-outfit-nginx:${image_tag}" \
        >/dev/null 2>&1 \
        || return 1

    return 0
}

# ==========================================
# Docker volume validation
# ==========================================
verify_existing_volumes() {
    local volume

    log "Checking existing Docker volumes."

    for volume in "${EXPECTED_VOLUMES[@]}"; do
        if ! docker volume inspect "$volume" >/dev/null 2>&1; then
            fail "Required existing volume is missing: ${volume}"
        fi
    done
}

# ==========================================
# Compose volume mapping validation
# ==========================================
validate_volume_mapping() {
    local compose_dir="$1"
    local image_tag="$2"

    local volume
    local logical_name
    local target_path
    local service
    local expected_read_only
    local output

    output="$(
        run_compose "$compose_dir" "$image_tag" config --format json
    )" || return 1

    for volume in "${EXPECTED_VOLUMES[@]}"; do
        logical_name="${volume#vue-laravel-spa_}"

        case "$logical_name" in
            public_file_uploads)
                target_path="/var/www/public/file"
                ;;
            public_user_uploads)
                target_path="/var/www/public/user"
                ;;
            public_dummy_uploads)
                target_path="/var/www/public/dummy"
                ;;
            public_item_uploads)
                target_path="/var/www/public/item"
                ;;
            public_outfit_uploads)
                target_path="/var/www/public/outfit"
                ;;
            *)
                log "Unexpected logical volume: ${logical_name}"
                return 1
                ;;
        esac

        # Verify the logical volume maps to the expected Docker volume.
        if ! printf '%s' "$output" \
            | jq -e \
                --arg logical "$logical_name" \
                --arg expected "$volume" \
                '.volumes[$logical].name == $expected' \
                >/dev/null; then

            log "Invalid Docker volume definition: ${logical_name}"
            return 1
        fi

        # Verify the volume mount for each service.
        for service in app nginx; do
            if [[ "$service" == "app" ]]; then
                expected_read_only=false
            else
                expected_read_only=true
            fi

            if ! printf '%s' "$output" \
                | jq -e \
                    --arg service "$service" \
                    --arg logical "$logical_name" \
                    --arg target "$target_path" \
                    --argjson expected_read_only "$expected_read_only" \
                    '
                    (
                        [
                            .services[$service].volumes[]?
                            | select(
                                .type == "volume"
                                and .source == $logical
                                and .target == $target
                            )
                        ]
                    ) as $mounts
                    |
                    ($mounts | length) == 1
                    and
                    (($mounts[0].read_only // false) == $expected_read_only)
                    ' \
                    >/dev/null; then

                log "Invalid volume mount: ${service} ${logical_name} -> ${target_path}"
                return 1
            fi
        done
    done

    log "Compose volume mappings verified."

    return 0
}
