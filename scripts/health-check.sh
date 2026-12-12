#!/usr/bin/env bash

# Check the availability of the deployed frontend and backend.

set -Eeuo pipefail

FRONTEND_URL="${FRONTEND_URL:-https://djfnymvfosx8s.cloudfront.net}"
BACKEND_HEALTH_URL="${BACKEND_HEALTH_URL:-https://djfnymvfosx8s.cloudfront.net/api/health}"

for tool in curl; do
    command -v "$tool" >/dev/null 2>&1 || {
        printf 'ERROR: Required command %s is not installed.\n' "$tool" >&2
        exit 1
    }
done

check_endpoint() {
    local name="$1"
    local url="$2"
    local http_status

    printf '\nChecking %s...\n' "$name"
    printf 'URL: %s\n' "$url"

    if http_status="$(curl --silent --show-error \
        --location \
        --output /dev/null \
        --write-out '%{http_code}' \
        --connect-timeout 10 \
        --max-time 30 \
        "$url")"; then

        if [[ "$http_status" =~ ^2[0-9][0-9]$ ]]; then
            printf 'PASS: %s returned HTTP %s.\n' "$name" "$http_status"
            return 0
        fi
    else
        http_status="connection error"
    fi

    printf 'FAIL: %s returned %s.\n' "$name" "$http_status"
    return 1
}

failures=0

check_endpoint "Frontend" "$FRONTEND_URL" || failures=$((failures + 1))
check_endpoint "Backend health endpoint" "$BACKEND_HEALTH_URL" || failures=$((failures + 1))

printf '\nHealth-check summary: '

if [[ "$failures" -eq 0 ]]; then
    printf 'All checks passed.\n'
    exit 0
else
    printf '%s check(s) failed.\n' "$failures"
    exit 1
fi
