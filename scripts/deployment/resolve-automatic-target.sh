#!/usr/bin/env bash

set -Eeuo pipefail

CI_RUN_JSON="${CI_RUN_JSON:-}"
GH_REPO="${GH_REPO:-}"

[[ -n "$GH_REPO" && -n "$CI_RUN_JSON" ]] || {
  echo "::error::Required automatic deployment information is missing."
  exit 1
}

# ------------------------------------------
# Validate CI workflow run information
# ------------------------------------------
CI_NAME="$(jq -r '.name // ""' <<< "$CI_RUN_JSON")"
CI_CONCLUSION="$(jq -r '.conclusion // ""' <<< "$CI_RUN_JSON")"
CI_EVENT="$(jq -r '.event // ""' <<< "$CI_RUN_JSON")"
CI_BRANCH="$(jq -r '.head_branch // ""' <<< "$CI_RUN_JSON")"
CI_REPOSITORY="$(jq -r '.head_repository.full_name // ""' <<< "$CI_RUN_JSON")"
TARGET_SHA="$(jq -r '.head_sha // ""' <<< "$CI_RUN_JSON")"
CI_RUN_ID="$(jq -r '.id // ""' <<< "$CI_RUN_JSON")"
CI_RUN_NUMBER="$(jq -r '.run_number // ""' <<< "$CI_RUN_JSON")"

[[ "$CI_NAME" == "CI" ]] || {
  echo "::error::Unexpected CI workflow name."
  exit 1
}

[[ "$CI_CONCLUSION" == "success" ]] || {
  echo "::error::CI did not succeed."
  exit 1
}

[[ "$CI_EVENT" == "push" && "$CI_BRANCH" == "main" ]] || {
  echo "::error::CI was not triggered by a push to main."
  exit 1
}

[[ "$CI_REPOSITORY" == "$GH_REPO" ]] || {
  echo "::error::CI repository mismatch."
  exit 1
}

[[ "$TARGET_SHA" =~ ^[0-9a-f]{40}$ ]] || {
  echo "::error::Invalid CI commit SHA."
  exit 1
}

[[ "$CI_RUN_ID" =~ ^[0-9]+$ && "$CI_RUN_NUMBER" =~ ^[0-9]+$ ]] || {
  echo "::error::Invalid CI run information."
  exit 1
}

# ------------------------------------------
# Verify latest main commit
# ------------------------------------------
MAIN_SHA="$(gh api \
  "repos/${GH_REPO}/commits/main" \
  --jq '.sha')"

[[ "$MAIN_SHA" =~ ^[0-9a-f]{40}$ ]] || {
  echo "::error::Could not resolve the latest main SHA."
  exit 1
}

if [[ "$TARGET_SHA" != "$MAIN_SHA" ]]; then
  echo "::error::Target SHA is no longer the latest main commit."
  echo "CI SHA: $TARGET_SHA"
  echo "Main SHA: $MAIN_SHA"
  exit 1
fi

# ------------------------------------------
# Export validated target
# ------------------------------------------
echo "target_sha=$TARGET_SHA" >> "$GITHUB_OUTPUT"

{
  echo "### Automatic Deployment Target"
  echo ""
  echo "- Target SHA: \`$TARGET_SHA\`"
  echo "- CI Run ID: \`$CI_RUN_ID\`"
  echo "- CI Run Number: \`$CI_RUN_NUMBER\`"
  echo "- Latest main: CONFIRMED"
} >> "$GITHUB_STEP_SUMMARY"

echo "Automatic deployment target validated."
