#!/usr/bin/env bash

set -Eeuo pipefail

GH_REPO="${GH_REPO:-}"
CALLER_REF="${CALLER_REF:-}"
TARGET_SHA="${TARGET_SHA:-}"

[[ -n "$GH_REPO" && -n "$TARGET_SHA" ]] || {
  echo "::error::Required manual deployment information is missing."
  exit 1
}

# ------------------------------------------
# Validate manual deployment request
# ------------------------------------------
[[ "$CALLER_REF" == "refs/heads/main" ]] || {
  echo "::error::Manual deployment must be started from main."
  exit 1
}

[[ "$TARGET_SHA" =~ ^[0-9a-f]{40}$ ]] || {
  echo "::error::Invalid target SHA."
  exit 1
}

# ------------------------------------------
# Retrieve all matching CI runs
# ------------------------------------------
RUNS_JSON="$(gh api --paginate \
  "repos/${GH_REPO}/actions/workflows/ci.yml/runs" \
  -f "head_sha=${TARGET_SHA}" \
  -f "branch=main" \
  -f "event=push" \
  -F "per_page=100" \
  --jq '.workflow_runs[]' | jq -s '.')"

# ------------------------------------------
# Select the latest CI run
# ------------------------------------------
LATEST_RUN="$(jq -cer \
  --arg target_sha "$TARGET_SHA" \
  '
    [
      .[]
      | select(
          .head_sha == $target_sha
          and .head_branch == "main"
          and .event == "push"
          and .name == "CI"
        )
    ]
    | sort_by([.run_number, (.run_attempt // 1)])
    | last
    | select(. != null)
  ' <<< "$RUNS_JSON")" || {
  echo "::error::No matching CI run was found."
  exit 1
}

RUN_STATUS="$(jq -r '.status' <<< "$LATEST_RUN")"
RUN_CONCLUSION="$(jq -r '.conclusion // ""' <<< "$LATEST_RUN")"
RUN_NUMBER="$(jq -r '.run_number' <<< "$LATEST_RUN")"
RUN_ATTEMPT="$(jq -r '.run_attempt // 1' <<< "$LATEST_RUN")"
RUN_URL="$(jq -r '.html_url' <<< "$LATEST_RUN")"

if [[ "$RUN_STATUS" != "completed" || "$RUN_CONCLUSION" != "success" ]]; then
  echo "::error::The latest CI run for this SHA did not succeed."
  echo "Status: $RUN_STATUS"
  echo "Conclusion: $RUN_CONCLUSION"
  echo "Run: $RUN_URL"
  exit 1
fi

# ------------------------------------------
# Export validated target
# ------------------------------------------
echo "target_sha=$TARGET_SHA" >> "$GITHUB_OUTPUT"

{
  echo "### Manual Deployment Target"
  echo ""
  echo "- Target SHA: \`$TARGET_SHA\`"
  echo "- CI Run: \`$RUN_NUMBER\`"
  echo "- CI Attempt: \`$RUN_ATTEMPT\`"
  echo "- CI Result: \`$RUN_CONCLUSION\`"
  echo "- CI URL: $RUN_URL"
} >> "$GITHUB_STEP_SUMMARY"

echo "Manual deployment target validated."
