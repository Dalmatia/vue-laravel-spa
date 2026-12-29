#!/usr/bin/env bash

inspect_compose() {
    echo "Docker environment"

    echo "User: $(whoami)"
    echo "Compose directory: ${COMPOSE_DIR}"
    echo "Image tag: ${DEPLOY_IMAGE_TAG}"

    docker buildx version
    docker info --format '{{json .ClientInfo.Plugins}}'

    echo "Validating Compose configuration"

    preflight_compose config --quiet

    local app_image="daily-outfit-app:${DEPLOY_IMAGE_TAG}"
    local nginx_image="daily-outfit-nginx:${DEPLOY_IMAGE_TAG}"
    local app_count=0
    local nginx_count=0
    local configured_images_raw
    local -a configured_images=()

    configured_images_raw="$(preflight_compose config --images)"
    mapfile -t configured_images <<< "$configured_images_raw"

    local image
    for image in "${configured_images[@]}"; do
        [[ -n "$image" ]] || continue

        case "$image" in
            "$app_image")
                app_count=$((app_count + 1))
                ;;
            "$nginx_image")
                nginx_count=$((nginx_count + 1))
                ;;
            *)
                preflight_fail "Unexpected image: $image"
                ;;
        esac
    done

    [[ "$app_count" -eq 2 && "$nginx_count" -eq 1 ]] ||
        preflight_fail "Unexpected Compose image references."

    [[ "${#configured_images[@]}" -eq 3 ]] ||
        preflight_fail "Unexpected Compose image count."

    echo "Compose images: OK"

    local running_services_raw
    local -a running_services=()

    running_services_raw="$(
        preflight_compose ps --status running --services
    )"

    mapfile -t running_services <<< "$running_services_raw"

    for service in app reverb nginx; do
        [[ " ${running_services[*]} " == *" ${service} "* ]] ||
            preflight_fail "Service is not running: ${service}"
    done

    echo "Running services: OK"
}
