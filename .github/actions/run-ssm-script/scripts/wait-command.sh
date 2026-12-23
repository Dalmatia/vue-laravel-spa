#!/usr/bin/env bash

set -Eeuo pipefail

# ==========================================
# Wait for SSM command completion
# ==========================================
fail() {
    echo "::error::$1"
    exit 1
}

# ------------------------------------------
# Validate environment
# ------------------------------------------
: "${SSM_WORK_DIR:?SSM_WORK_DIR is required}"
: "${SSM_COMMAND_ID:?SSM_COMMAND_ID is required}"
: "${GITHUB_STEP_SUMMARY:?GITHUB_STEP_SUMMARY is required}"

[[ -d "$SSM_WORK_DIR" ]] ||
    fail "Working directory does not exist."

CONFIG_FILE="${SSM_WORK_DIR}/validated-inputs.json"
ERROR_FILE="${SSM_WORK_DIR}/poll-error.txt"

[[ -f "$CONFIG_FILE" ]] ||
    fail "Validated configuration is missing."

command -v aws >/dev/null 2>&1 || fail "AWS CLI is required."
command -v jq >/dev/null 2>&1 || fail "jq is required."

[[ "$SSM_COMMAND_ID" =~ ^[0-9a-fA-F-]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
    fail "Failed to obtain a valid SSM Command ID."

# ------------------------------------------
# Read configuration
# ------------------------------------------
INSTANCE_ID=$(jq -er '.instance_id' "$CONFIG_FILE")
DISPLAY_NAME=$(jq -er '.display_name' "$CONFIG_FILE")
POLL_INTERVAL=$(jq -er '.poll_interval' "$CONFIG_FILE")
MAX_ATTEMPTS=$(jq -er '.max_attempts' "$CONFIG_FILE")

LAST_RESULT=""

# ------------------------------------------
# Output invocation logs
# ------------------------------------------
print_logs() {
    local result="$1"

    echo ""
    echo "===== SSM Standard Output ====="
    jq -r '.StandardOutputContent // ""' <<< "$result"

    echo ""
    echo "===== SSM Standard Error ====="
    jq -r '.StandardErrorContent // ""' <<< "$result"
}

# ------------------------------------------
# Write GitHub Actions summary
# ------------------------------------------
write_summary() {
    local status="$1"

    {
        echo "## $DISPLAY_NAME"
        echo ""
        echo "- EC2 Instance: \`$INSTANCE_ID\`"
        echo "- SSM Command ID: \`$SSM_COMMAND_ID\`"
        echo "- SSM Status: $status"
    } >> "$GITHUB_STEP_SUMMARY"
}

# ------------------------------------------
# Poll SSM invocation status
# ------------------------------------------
for ((attempt = 1; attempt <= MAX_ATTEMPTS; attempt++)); do

    if RESULT=$(aws ssm get-command-invocation \
        --command-id "$SSM_COMMAND_ID" \
        --instance-id "$INSTANCE_ID" \
        --output json 2>"$ERROR_FILE"); then

        LAST_RESULT="$RESULT"

        STATUS=$(jq -r '.Status // "Unknown"' <<< "$RESULT")

        if [[ "$STATUS" == "Success" ]]; then
            print_logs "$RESULT"
            write_summary "SUCCESS"

            echo "SSM command completed successfully."
            exit 0
        fi

        case "$STATUS" in
            Failed|Cancelled|TimedOut|DeliveryTimedOut|ExecutionTimedOut|Undeliverable|Terminated|InvalidPlatform|AccessDenied)

                echo "::error::SSM command failed. Status: $STATUS"

                print_logs "$RESULT"
                write_summary "FAILED ($STATUS)"

                exit 1
                ;;
        esac

    else
        if ! grep -Eq \
            'InvocationDoesNotExist|ThrottlingException|InternalServerError' \
            "$ERROR_FILE"; then

            cat "$ERROR_FILE" >&2
            fail "Failed to retrieve SSM invocation status."
        fi
    fi

    echo "Waiting for SSM command... ($attempt/$MAX_ATTEMPTS)"

    if (( attempt < MAX_ATTEMPTS )); then
        sleep "$POLL_INTERVAL"
    fi
done

# ------------------------------------------
# Polling timeout
# ------------------------------------------
echo "::error::Timed out while waiting for SSM command."

if [[ -n "$LAST_RESULT" ]]; then
    print_logs "$LAST_RESULT"
fi

write_summary "POLLING TIMEOUT"

echo "The SSM command was not cancelled."
exit 1
