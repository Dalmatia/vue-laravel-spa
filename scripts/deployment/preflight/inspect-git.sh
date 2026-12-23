#!/usr/bin/env bash

inspect_git() {
    echo "Git status"

    local head_sha working_tree

    head_sha="$(
        git -c safe.directory="$APP_DIR" \
            -C "$APP_DIR" rev-parse HEAD
    )"

    working_tree="$(
        GIT_OPTIONAL_LOCKS=0 \
        git -c safe.directory="$APP_DIR" \
        -C "$APP_DIR" status --short
    )"

    echo "HEAD: ${head_sha}"

    if [[ -z "$working_tree" ]]; then
        echo "Working tree: clean"
    else
        echo "Working tree: changes detected"
        printf '%s\n' "$working_tree"
    fi
}
