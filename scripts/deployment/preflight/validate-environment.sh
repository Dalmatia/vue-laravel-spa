#!/usr/bin/env bash

validate_environment() {
    APP_DIR="/home/ssm-user/vue-laravel-spa"
    RELEASES_DIR="${APP_DIR}/releases"
    CURRENT_LINK="${APP_DIR}/current"
    PROJECT="vue-laravel-spa"

    preflight_require_directory "$APP_DIR"
    preflight_require_directory "$APP_DIR/.git"
    preflight_require_file "$APP_DIR/.env"

    if [[ -L "$CURRENT_LINK" ]]; then
        preflight_require_directory "$RELEASES_DIR"

        local releases_path current_release release_id

        releases_path="$(readlink -f "$RELEASES_DIR")"
        current_release="$(readlink -f "$CURRENT_LINK")"

        [[ -n "$releases_path" && -d "$releases_path" ]] ||
            preflight_fail "Unable to resolve releases directory."

        [[ -n "$current_release" && -d "$current_release" ]] ||
            preflight_fail "Current release is invalid."

        [[ "$current_release" == "$releases_path/"* ]] ||
            preflight_fail "Current release is outside releases directory."

        release_id="$(basename "$current_release")"

        [[ "$release_id" =~ ^[0-9a-f]{40}(-[0-9]+-[0-9]+)?$ ]] ||
            preflight_fail "Invalid current release ID."

        COMPOSE_DIR="$current_release"
        DEPLOY_IMAGE_TAG="$release_id"

    elif [[ -e "$CURRENT_LINK" ]]; then
        preflight_fail "Current path is not a valid symbolic link."
    else
        COMPOSE_DIR="$APP_DIR"
        DEPLOY_IMAGE_TAG="latest"
    fi

    COMPOSE_FILE="${COMPOSE_DIR}/compose.prod.yml"

    preflight_require_file "$COMPOSE_FILE"

    export DEPLOY_IMAGE_TAG
}
