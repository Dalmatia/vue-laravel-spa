#!/usr/bin/env bash

# ==========================================
# Common configuration and helpers
# ==========================================

PROJECT_ROOT="/home/ssm-user/vue-laravel-spa"
RELEASES_DIR="${PROJECT_ROOT}/releases"
CURRENT_LINK="${PROJECT_ROOT}/current"

GIT_REMOTE="origin"
GIT_BRANCH="main"
COMPOSE_PROJECT="vue-laravel-spa"

HEALTHCHECK_URL="${HEALTHCHECK_URL:-http://127.0.0.1/up}"
HEALTHCHECK_ATTEMPTS=24
HEALTHCHECK_INTERVAL=5

EXPECTED_VOLUMES=(
    "vue-laravel-spa_public_dummy_uploads"
    "vue-laravel-spa_public_file_uploads"
    "vue-laravel-spa_public_item_uploads"
    "vue-laravel-spa_public_outfit_uploads"
    "vue-laravel-spa_public_user_uploads"
)

# ==========================================
# Deployment state
# ==========================================

STAGING_DIR=""
TARGET_SHA=""
DEPLOYMENT_ID=""
RELEASE_ID=""
RELEASE_DIR=""
RELEASE_CREATED=0

LOCK_DIR="${PROJECT_ROOT}/.deploy-production.lock"
LOCK_ACQUIRED=0

CURRENT_LINK_TMP=""
PREVIOUS_CURRENT_EXISTS=0

ROLLBACK_COMPOSE_DIR=""
ROLLBACK_IMAGE_TAG=""
ROLLBACK_REQUIRED=0
ROLLBACK_FAILED=0

# ==========================================
# Logging
# ==========================================

log() {
    printf '[deploy] %s\n' "$1"
}

fail() {
    printf '[deploy] ERROR: %s\n' "$1" >&2
    exit 1
}

# ==========================================
# Docker Compose helper
# ==========================================

run_compose() {
    local compose_dir="$1"
    local image_tag="$2"

    shift 2

    DEPLOY_IMAGE_TAG="$image_tag" \
    COMPOSE_PARALLEL_LIMIT=1 \
    docker compose \
        -p "$COMPOSE_PROJECT" \
        --project-directory "$compose_dir" \
        --env-file "$PROJECT_ROOT/.env" \
        -f "$compose_dir/compose.prod.yml" \
        "$@"
}
