#!/usr/bin/env bash

set -Eeuo pipefail

export HOME="${HOME:-/root}"

APP_DIR="/home/ssm-user/vue-laravel-spa"
GIT_REMOTE="origin"
GIT_BRANCH="main"

TARGET_SHA="${1:-}"
DEPLOYMENT_ID="${2:-}"
DEPLOY_MODE="${3:-}"

git_safe() {
    git -c safe.directory="$APP_DIR" -C "$APP_DIR" "$@"
}

# ------------------------------------------
# Validate arguments
# ------------------------------------------
if [[ ! "$TARGET_SHA" =~ ^[0-9a-f]{40}$ ]]; then
    echo "Invalid target SHA."
    exit 1
fi

if [[ ! "$DEPLOYMENT_ID" =~ ^[0-9]+-[0-9]+$ ]]; then
    echo "Invalid deployment ID."
    exit 1
fi

if [[ "$DEPLOY_MODE" != "workflow_run" &&
      "$DEPLOY_MODE" != "workflow_dispatch" ]]; then
    echo "Invalid deployment mode."
    exit 1
fi

[[ -d "$APP_DIR/.git" ]] || {
    echo "Production Git repository not found."
    exit 1
}

# ------------------------------------------
# Verify target commit before Bootstrap
# ------------------------------------------
echo "===== Verify Target Commit Before Bootstrap Retrieval ====="

git_safe fetch --no-tags "$GIT_REMOTE" \
    "refs/heads/${GIT_BRANCH}:refs/remotes/${GIT_REMOTE}/${GIT_BRANCH}"

git_safe cat-file -e "${TARGET_SHA}^{commit}" || {
    echo "Target commit does not exist in the production repository."
    exit 1
}

MAIN_REF="refs/remotes/${GIT_REMOTE}/${GIT_BRANCH}"

git_safe merge-base --is-ancestor "$TARGET_SHA" "$MAIN_REF" || {
    echo "Target commit is not an ancestor of origin/main."
    exit 1
}

if [[ "$DEPLOY_MODE" == "workflow_run" ]]; then
    MAIN_SHA="$(git_safe rev-parse "$MAIN_REF")"

    if [[ "$TARGET_SHA" != "$MAIN_SHA" ]]; then
        echo "Automatic deployment aborted: target is no longer latest main."
        echo "Target SHA: $TARGET_SHA"
        echo "Main SHA: $MAIN_SHA"
        exit 1
    fi
fi

# ------------------------------------------
# Validate Bootstrap Git tree entry
# ------------------------------------------
echo ""
echo "===== Validate Remote Deployment Bootstrap ====="

TREE_ENTRY="$(git_safe ls-tree "$TARGET_SHA" -- scripts/remote-deploy.sh)"

[[ -n "$TREE_ENTRY" ]] || {
    echo "Remote deployment bootstrap is missing from target commit."
    exit 1
}

[[ "$(printf '%s\n' "$TREE_ENTRY" | wc -l | tr -d '[:space:]')" == "1" ]] || {
    echo "Unexpected number of Bootstrap Git tree entries."
    exit 1
}

IFS=$'\t' read -r METADATA TREE_PATH <<< "$TREE_ENTRY"
read -r TREE_MODE TREE_TYPE TREE_OBJECT_ID <<< "$METADATA"

[[ "$TREE_PATH" == "scripts/remote-deploy.sh" ]] || {
    echo "Unexpected Bootstrap Git tree path."
    exit 1
}

[[ "$TREE_TYPE" == "blob" ]] || {
    echo "Bootstrap entry is not a regular Git blob."
    exit 1
}

[[ "$TREE_MODE" == "100644" || "$TREE_MODE" == "100755" ]] || {
    echo "Unsupported Bootstrap Git file mode."
    exit 1
}

[[ "$TREE_OBJECT_ID" =~ ^[0-9a-f]{40,64}$ ]] || {
    echo "Invalid Bootstrap Git object ID."
    exit 1
}

# ------------------------------------------
# Retrieve Bootstrap from verified SHA
# ------------------------------------------
echo ""
echo "===== Retrieve Remote Deployment Bootstrap ====="

BOOTSTRAP_DIR="$(mktemp -d /tmp/daily-outfit-bootstrap.XXXXXX)"

cleanup_bootstrap() {
    local exit_code=$?

    trap - EXIT

    if [[ -n "${BOOTSTRAP_DIR:-}" &&
          -d "$BOOTSTRAP_DIR" &&
          ! -L "$BOOTSTRAP_DIR" &&
          "$(dirname "$BOOTSTRAP_DIR")" == "/tmp" &&
          "$(basename "$BOOTSTRAP_DIR")" == daily-outfit-bootstrap.* ]]; then
        rm -rf -- "$BOOTSTRAP_DIR"
    fi

    exit "$exit_code"
}

trap cleanup_bootstrap EXIT

git_safe archive --format=tar "$TARGET_SHA" \
    scripts/remote-deploy.sh |
    tar -xf - -C "$BOOTSTRAP_DIR"

BOOTSTRAP_SCRIPT="${BOOTSTRAP_DIR}/scripts/remote-deploy.sh"

[[ -f "$BOOTSTRAP_SCRIPT" &&
   ! -L "$BOOTSTRAP_SCRIPT" &&
   -s "$BOOTSTRAP_SCRIPT" ]] || {
    echo "Remote deployment bootstrap is missing or invalid."
    exit 1
}

bash -n "$BOOTSTRAP_SCRIPT" || {
    echo "Remote deployment bootstrap syntax validation failed."
    exit 1
}

chmod 700 "$BOOTSTRAP_SCRIPT"

echo "Remote deployment bootstrap retrieved from target commit."
echo "Starting remote deployment..."

bash "$BOOTSTRAP_SCRIPT" \
    "$TARGET_SHA" \
    "$DEPLOYMENT_ID" \
    "$DEPLOY_MODE"

echo "Remote deployment completed."
