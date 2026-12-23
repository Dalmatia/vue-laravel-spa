#!/usr/bin/env bash

set -Eeuo pipefail

# ==========================================
# Prepare SSM remote command
# ==========================================
fail() {
  echo "::error::$1"
  exit 1
}

# ------------------------------------------
# Validate environment
# ------------------------------------------
: "${SSM_WORK_DIR:?SSM_WORK_DIR is required}"

[[ -d "$SSM_WORK_DIR" ]] ||
  fail "Working directory does not exist."

CONFIG_FILE="${SSM_WORK_DIR}/validated-inputs.json"
ARGS_FILE="${SSM_WORK_DIR}/script-args.json"

[[ -f "$CONFIG_FILE" && -f "$ARGS_FILE" ]] ||
  fail "Validated input files are missing."

command -v jq >/dev/null 2>&1 || fail "jq is required."
command -v gzip >/dev/null 2>&1 || fail "gzip is required."
command -v base64 >/dev/null 2>&1 || fail "base64 is required."
command -v tar >/dev/null 2>&1 || fail "tar is required."

# ------------------------------------------
# Read validated configuration
# ------------------------------------------
WORKSPACE=$(jq -er '.workspace' "$CONFIG_FILE") ||
  fail "Workspace path is missing."

SCRIPT_PATH=$(jq -er '.script_path' "$CONFIG_FILE") ||
  fail "Script path is missing."

jq -e '.files | type == "array" and length > 0' "$CONFIG_FILE" >/dev/null ||
  fail "Validated file list is invalid."

# ------------------------------------------
# Validate script syntax
# ------------------------------------------
SCRIPT_ABSOLUTE_PATH="${WORKSPACE}/${SCRIPT_PATH}"

bash -n "$SCRIPT_ABSOLUTE_PATH" ||
  fail "Script syntax validation failed."

echo "Entrypoint syntax validated successfully."

# ------------------------------------------
# Read validated file list
# ------------------------------------------
declare -a FILES=()

mapfile -t FILES < <(
  jq -r '.files[]' "$CONFIG_FILE"
)

(( ${#FILES[@]} > 0 )) ||
  fail "No files were provided."

# ------------------------------------------
# Create archive
# ------------------------------------------
ARCHIVE_FILE="${SSM_WORK_DIR}/scripts.tar.gz"

tar -czf "$ARCHIVE_FILE" \
  -C "$WORKSPACE" \
  -- "${FILES[@]}" ||
  fail "Failed to create script archive."

[[ -s "$ARCHIVE_FILE" ]] ||
  fail "Script archive is empty."

echo "Script archive created successfully."
echo "Files included: ${#FILES[@]}"

# ------------------------------------------
# Compress and encode archive
# ------------------------------------------
ARCHIVE_B64=$(
  base64 < "$ARCHIVE_FILE" | tr -d '\n'
) ||
  fail "Failed to encode script archive."

[[ -n "$ARCHIVE_B64" ]] ||
  fail "Encoded archive is empty."

# ------------------------------------------
# Safely quote positional arguments
# ------------------------------------------
ARGS_SHELL=$(jq -er '
  if type == "array" and all(.[]; type == "string")
  then map(@sh) | join(" ")
  else error("Invalid argument array.")
  end
' "$ARGS_FILE") ||
  fail "Failed to prepare script arguments."

# ------------------------------------------
# Safely quote entrypoint path
# ------------------------------------------
ENTRYPOINT_SHELL=$(
  jq -nr --arg value "$SCRIPT_PATH" '$value | @sh'
) ||
  fail "Failed to prepare entrypoint path."

# ------------------------------------------
# Build remote command
# ------------------------------------------
REMOTE_COMMAND="set -eu; REMOTE_DIR=\$(mktemp -d /tmp/run-ssm-script.XXXXXX) || exit 1; trap 'rm -rf -- \"\$REMOTE_DIR\"' EXIT; printf '%s' '${ARCHIVE_B64}' | base64 -d | gzip -dc | tar -xf - -C \"\$REMOTE_DIR\" || exit 1; cd \"\$REMOTE_DIR\" || exit 1; bash -- ${ENTRYPOINT_SHELL} ${ARGS_SHELL}"

# ------------------------------------------
# Validate SSM command length
# ------------------------------------------
export LC_ALL=C

(( ${#REMOTE_COMMAND} <= 7000 )) ||
  fail "SSM command exceeds 7000 characters."

# ------------------------------------------
# Create SSM parameters JSON
# ------------------------------------------
jq -n \
  --arg command "$REMOTE_COMMAND" \
  '{commands: [$command]}' \
  > "${SSM_WORK_DIR}/ssm-parameters.json"

echo "SSM command prepared successfully."
