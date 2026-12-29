#!/usr/bin/env bash

inspect_resources() {
    echo "Checking persistent volumes"

    local volume

    for volume in \
        vue-laravel-spa_public_file_uploads \
        vue-laravel-spa_public_user_uploads \
        vue-laravel-spa_public_dummy_uploads \
        vue-laravel-spa_public_item_uploads \
        vue-laravel-spa_public_outfit_uploads
    do
        docker volume inspect "$volume" >/dev/null ||
            preflight_fail "Persistent volume not found: $volume"
    done

    echo "Persistent volumes: OK"

    echo "Checking production images"

    docker image inspect \
        "daily-outfit-app:${DEPLOY_IMAGE_TAG}" \
        --format 'app: {{.Id}}'

    docker image inspect \
        "daily-outfit-nginx:${DEPLOY_IMAGE_TAG}" \
        --format 'nginx: {{.Id}}'

    echo "Disk usage"
    df -h /

    echo "Memory"
    free -h
}
