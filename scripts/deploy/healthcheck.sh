#!/usr/bin/env bash

# ==========================================
# Service and HTTP health check
# ==========================================

wait_for_healthy() {
    local compose_dir="$1"
    local image_tag="$2"

    local attempt
    local service
    local container_id
    local running
    local services_running

    log "Waiting for application health check."

    for ((attempt = 1; attempt <= HEALTHCHECK_ATTEMPTS; attempt++)); do
        services_running=1

        for service in app reverb nginx; do
            container_id="$(
                run_compose "$compose_dir" "$image_tag" ps -q "$service" \
                    2>/dev/null
            )" || services_running=0

            if [[ -z "$container_id" ]]; then
                services_running=0
                break
            fi

            running="$(
                docker inspect \
                    --format '{{.State.Running}}' \
                    "$container_id" 2>/dev/null
            )" || services_running=0

            if [[ "$running" != "true" ]]; then
                services_running=0
                break
            fi
        done

        if [[ "$services_running" -eq 1 ]] \
            && curl -fsS \
                --max-time 5 \
                --output /dev/null \
                "$HEALTHCHECK_URL" 2>/dev/null; then

            log "All services are running."
            log "HTTP health check passed."
            return 0
        fi

        log "Health check attempt ${attempt}/${HEALTHCHECK_ATTEMPTS} failed."
        sleep "$HEALTHCHECK_INTERVAL"
    done

    log "Health check timed out."
    return 1
}
