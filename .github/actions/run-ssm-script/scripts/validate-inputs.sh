#!/usr/bin/env bash

set -Eeuo pipefail

# ==========================================
# Validate Composite Action inputs
# ==========================================
fail() {
  echo "::error::$1"
  exit 1
}

# ------------------------------------------
# Required environment variables
# ------------------------------------------
: "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is required}"
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

command -v jq >/dev/null 2>&1 || fail "jq is required."
command -v realpath >/dev/null 2>&1 || fail "realpath is required."

# ------------------------------------------
# Read inputs
# ------------------------------------------
SCRIPT_PATH="${INPUT_SCRIPT_PATH:-}"
SCRIPT_FILES_JSON="${INPUT_SCRIPT_FILES_JSON:-[]}"
SCRIPT_ARGS_JSON="${INPUT_SCRIPT_ARGS_JSON:-[]}"
INSTANCE_ID="${INPUT_INSTANCE_ID:-}"
COMMENT="${INPUT_COMMENT:-}"
TIMEOUT_SECONDS="${INPUT_TIMEOUT_SECONDS:-}"
POLL_INTERVAL="${INPUT_POLL_INTERVAL:-}"
MAX_ATTEMPTS="${INPUT_MAX_ATTEMPTS:-}"
DISPLAY_NAME="${INPUT_DISPLAY_NAME:-SSM script}"

# ------------------------------------------
# Validate required inputs
# ------------------------------------------
[[ -n "$SCRIPT_PATH" ]] || fail "script-path is required."
[[ -n "$INSTANCE_ID" ]] || fail "instance-id is required."
[[ -n "$TIMEOUT_SECONDS" ]] || fail "timeout-seconds is required."
[[ -n "$POLL_INTERVAL" ]] || fail "poll-interval is required."
[[ -n "$MAX_ATTEMPTS" ]] || fail "max-attempts is required."
[[ -n "$DISPLAY_NAME" ]] || fail "display-name must not be empty."
[[ -n "$COMMENT" ]] || fail "comment is required."

# ------------------------------------------
# Validate EC2 Instance ID
# ------------------------------------------
if [[ ! "$INSTANCE_ID" =~ ^i-[0-9a-f]{8}([0-9a-f]{9})?$ ]]; then
  fail "Invalid EC2 Instance ID format."
fi

# ------------------------------------------
# Validate numeric inputs
# ------------------------------------------
validate_number() {
  local name="$1"
  local value="$2"
  local minimum="$3"
  local maximum="$4"

  [[ "$value" =~ ^[0-9]{1,4}$ ]] ||
    fail "$name must be an integer."

  local number=$((10#$value))

  (( number >= minimum && number <= maximum )) ||
    fail "$name must be between $minimum and $maximum."

  printf '%s' "$number"
}

TIMEOUT_SECONDS=$(
  validate_number "timeout-seconds" "$TIMEOUT_SECONDS" 30 3600
)

POLL_INTERVAL=$(
  validate_number "poll-interval" "$POLL_INTERVAL" 1 60
)

MAX_ATTEMPTS=$(
  validate_number "max-attempts" "$MAX_ATTEMPTS" 1 360
)

# ------------------------------------------
# Validate comment and display name
# ------------------------------------------
COMMENT_LENGTH=$(jq -nr --arg value "$COMMENT" '$value | length')

(( COMMENT_LENGTH <= 100 )) ||
  fail "comment must not exceed 100 characters."

if jq -en \
  --arg value "$COMMENT" \
  '$value | test("[\\u0000-\\u001F\\u007F]")' >/dev/null; then
  fail "comment contains control characters."
fi

DISPLAY_LENGTH=$(jq -nr --arg value "$DISPLAY_NAME" '$value | length')

(( DISPLAY_LENGTH <= 100 )) ||
  fail "display-name must not exceed 100 characters."

if jq -en \
  --arg value "$DISPLAY_NAME" \
  '$value | test("[\\u0000-\\u001F\\u007F]")' >/dev/null; then
  fail "display-name contains control characters."
fi

# ------------------------------------------
# Resolve workspace
# ------------------------------------------

WORKSPACE=$(realpath -e "$GITHUB_WORKSPACE") ||
  fail "GITHUB_WORKSPACE could not be resolved."

# ------------------------------------------
# Validate script path format
# ------------------------------------------
validate_relative_path() {
  local path="$1"
  local name="$2"

  [[ -n "$path" ]] ||
    fail "$name must not be empty."

  [[ "$path" != /* ]] ||
    fail "$name must be relative."

  [[ "$path" != *$'\n'* && "$path" != *$'\r'* ]] ||
    fail "$name contains an invalid newline."

  [[ "$path" != *$'\t'* ]] ||
    fail "$name contains an invalid tab."

  case "/${path}/" in
    *"/../"*)
      fail "$name must not contain parent directory traversal."
      ;;
  esac
}

validate_relative_path "$SCRIPT_PATH" "script-path"

# ------------------------------------------
# Validate additional files JSON
# ------------------------------------------
printf '%s' "$SCRIPT_FILES_JSON" |
  jq -e '
    type == "array"
    and length <= 50
    and all(
      .[];
      type == "string"
      and length > 0
      and (test("[\\u0000-\\u001F\\u007F]") | not)
    )
  ' >/dev/null ||
  fail "script-files-json must be an array of valid file paths."

# ------------------------------------------
# Validate script arguments JSON
# ------------------------------------------
printf '%s' "$SCRIPT_ARGS_JSON" |
  jq -e '
    type == "array"
    and all(.[]; type == "string")
  ' >/dev/null ||
  fail "script-args-json must be a JSON array containing only strings."

# ------------------------------------------
# Resolve and validate all files
# ------------------------------------------
declare -a INPUT_FILES=()
declare -a FILE_PATHS=()
declare -A SEEN_FILES=()

INPUT_FILES+=("$SCRIPT_PATH")

while IFS= read -r path; do
  INPUT_FILES+=("$path")
done < <(jq -r '.[]' <<< "$SCRIPT_FILES_JSON")

for path in "${INPUT_FILES[@]}"; do

  validate_relative_path "$path" "script file path"

  CANDIDATE_PATH="${WORKSPACE}/${path}"

  [[ ! -L "$CANDIDATE_PATH" ]] ||
    fail "Symbolic links are not allowed: $path"

  RESOLVED_PATH=$(realpath -e "$CANDIDATE_PATH") ||
    fail "File does not exist: $path"

  [[ -f "$RESOLVED_PATH" && -r "$RESOLVED_PATH" ]] ||
    fail "File must be a readable regular file: $path"

  [[ "$RESOLVED_PATH" == "$WORKSPACE/"* ]] ||
    fail "File must be located inside GITHUB_WORKSPACE: $path"

  RELATIVE_PATH="${RESOLVED_PATH#"$WORKSPACE"/}"

  [[ -n "$RELATIVE_PATH" ]] ||
    fail "Invalid relative file path: $path"

  if [[ -z "${SEEN_FILES[$RELATIVE_PATH]+x}" ]]; then
    SEEN_FILES["$RELATIVE_PATH"]=1
    FILE_PATHS+=("$RELATIVE_PATH")
  fi

done

# ------------------------------------------
# Create protected temporary directory
# ------------------------------------------
umask 077

WORK_DIR=$(mktemp -d "${RUNNER_TEMP}/run-ssm-script.XXXXXX") ||
  fail "Could not create temporary directory."

chmod 700 "$WORK_DIR"

printf 'work-dir=%s\n' "$WORK_DIR" >> "$GITHUB_OUTPUT"

# ------------------------------------------
# Save validated file list
# ------------------------------------------
FILES_JSON=$(
  printf '%s\n' "${FILE_PATHS[@]}" |
    jq -R . |
    jq -s .
)

# ------------------------------------------
# Save validated arguments
# ------------------------------------------
printf '%s' "$SCRIPT_ARGS_JSON" |
  jq -c '.' > "${WORK_DIR}/script-args.json"

# ------------------------------------------
# Save validated configuration
# ------------------------------------------
jq -n \
  --arg workspace "$WORKSPACE" \
  --arg script_path "${FILE_PATHS[0]}" \
  --argjson files "$FILES_JSON" \
  --arg instance_id "$INSTANCE_ID" \
  --arg comment "$COMMENT" \
  --arg display_name "$DISPLAY_NAME" \
  --arg timeout "$TIMEOUT_SECONDS" \
  --arg interval "$POLL_INTERVAL" \
  --arg attempts "$MAX_ATTEMPTS" \
  '{
    workspace: $workspace,
    script_path: $script_path,
    files: $files,
    instance_id: $instance_id,
    comment: $comment,
    display_name: $display_name,
    timeout_seconds: ($timeout | tonumber),
    poll_interval: ($interval | tonumber),
    max_attempts: ($attempts | tonumber)
  }' > "${WORK_DIR}/validated-inputs.json"

echo "Input validation completed successfully."
