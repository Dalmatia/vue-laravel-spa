#!/usr/bin/env bash

preflight_fail() {
    printf '[preflight] ERROR: %s\n' "$*" >&2
    exit 1
}

preflight_require_directory() {
    [[ -d "$1" ]] ||
        preflight_fail "Directory not found: $1"
}

preflight_require_file() {
    [[ -f "$1" && ! -L "$1" ]] ||
        preflight_fail "File missing or invalid: $1"
}

preflight_compose() {
    docker compose \
        -p "$PROJECT" \
        --project-directory "$COMPOSE_DIR" \
        --env-file "$APP_DIR/.env" \
        -f "$COMPOSE_FILE" \
        "$@"
}
