#!/usr/bin/env bash

set -Eeuo pipefail

# ==========================================
# Execute SSM command
# ==========================================
fail() {
    echo "::error::$1"
    exit 1
}

# ------------------------------------------
# Validate environment
# ------------------------------------------
: "${SSM_WORK_DIR:?SSM_WORK_DIR is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

[[ -d "$SSM_WORK_DIR" ]] ||
    fail "Working directory does not exist."

CONFIG_FILE="${SSM_WORK_DIR}/validated-inputs.json"
PARAMETERS_FILE="${SSM_WORK_DIR}/ssm-parameters.json"

[[ -f "$CONFIG_FILE" && -f "$PARAMETERS_FILE" ]] ||
    fail "SSM request files are missing."

command -v aws >/dev/null 2>&1 || fail "AWS CLI is required."
command -v jq >/dev/null 2>&1 || fail "jq is required."

# ------------------------------------------
# Read configuration
# ------------------------------------------
INSTANCE_ID=$(jq -er '.instance_id' "$CONFIG_FILE")
COMMENT=$(jq -er '.comment' "$CONFIG_FILE")
TIMEOUT_SECONDS=$(jq -er '.timeout_seconds' "$CONFIG_FILE")
DISPLAY_NAME=$(jq -er '.display_name' "$CONFIG_FILE")

# ------------------------------------------
# Send SSM command
# ------------------------------------------
echo "Sending SSM command..."
echo "Target EC2: $INSTANCE_ID"
echo "Display name: $DISPLAY_NAME"

if ! COMMAND_ID=$(aws ssm send-command \
    --instance-ids "$INSTANCE_ID" \
    --document-name "AWS-RunShellScript" \
    --comment "$COMMENT" \
    --timeout-seconds "$TIMEOUT_SECONDS" \
    --parameters "file://${PARAMETERS_FILE}" \
    --query 'Command.CommandId' \
    --output text); then

    fail "Failed to send SSM command."
fi

# ------------------------------------------
# Validate Command ID
# ------------------------------------------
[[ "$COMMAND_ID" =~ ^[0-9a-fA-F-]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
    fail "Failed to obtain a valid SSM Command ID."

# ------------------------------------------
# Export Command ID
# ------------------------------------------
printf 'command-id=%s\n' "$COMMAND_ID" >> "$GITHUB_OUTPUT"

echo "SSM Command ID: $COMMAND_ID"
echo "SSM command submitted successfully."
