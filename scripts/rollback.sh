#!/usr/bin/env bash

# Roll back the MuchToDo backend Kubernetes Deployment.

set -Eeuo pipefail

K8S_NAMESPACE="${K8S_NAMESPACE:-starttech}"
K8S_DEPLOYMENT="${K8S_DEPLOYMENT:-backend-api}"

REVISION="${1:-}"

log() {
    printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1"
}

fail() {
    printf '\nERROR: %s\n' "$1" >&2
    exit 1
}

if [[ "$#" -gt 1 ]]; then
    fail "Usage: $0 [revision-number]"
fi

if [[ -n "$REVISION" && ! "$REVISION" =~ ^[1-9][0-9]*$ ]]; then
    fail "Revision must be a positive integer."
fi

command -v kubectl >/dev/null 2>&1 ||
    fail "kubectl is not installed or not in PATH."

CONTEXT="$(kubectl config current-context)" ||
    fail "Could not determine the current Kubernetes context."

log "Current Kubernetes context: $CONTEXT"
log "Target namespace: $K8S_NAMESPACE"
log "Target Deployment: $K8S_DEPLOYMENT"

kubectl get deployment "$K8S_DEPLOYMENT" \
    -n "$K8S_NAMESPACE" ||
    fail "Target Deployment could not be found or accessed."

printf '\nCurrent rollout history:\n'

kubectl rollout history \
    "deployment/$K8S_DEPLOYMENT" \
    -n "$K8S_NAMESPACE" ||
    fail "Could not retrieve rollout history."

if [[ -n "$REVISION" ]]; then
    printf '\nSelected rollback revision: %s\n' "$REVISION"
    ROLLBACK_COMMAND=(kubectl rollout undo
        "deployment/$K8S_DEPLOYMENT"
        -n "$K8S_NAMESPACE"
        --to-revision="$REVISION")
else
    printf '\nSelected action: Roll back to the previous revision.\n'
    ROLLBACK_COMMAND=(kubectl rollout undo
        "deployment/$K8S_DEPLOYMENT"
        -n "$K8S_NAMESPACE")
fi

printf '\nWARNING: This operation will change the live Kubernetes Deployment.\n'
read -r -p "Type yes to confirm the rollback: " CONFIRMATION

[[ "$CONFIRMATION" == "yes" ]] ||
    fail "Rollback cancelled by user."

log "Starting Kubernetes rollback..."

"${ROLLBACK_COMMAND[@]}" ||
    fail "Kubernetes rollback command failed."

log "Waiting for rollback to complete..."

kubectl rollout status \
    "deployment/$K8S_DEPLOYMENT" \
    -n "$K8S_NAMESPACE" \
    --timeout=180s ||
    fail "Rollback did not complete successfully."

log "Current Deployment status:"

kubectl get deployment "$K8S_DEPLOYMENT" \
    -n "$K8S_NAMESPACE"

log "Rollback completed successfully."
