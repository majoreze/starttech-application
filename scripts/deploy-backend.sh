#!/usr/bin/env bash

# Build, publish and deploy the MuchToDo backend to Amazon EKS.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BACKEND_DIR="$REPO_ROOT/Server/MuchToDo"

AWS_REGION="${AWS_REGION:-us-east-1}"
AWS_ACCOUNT_ID="${AWS_ACCOUNT_ID:-797260139832}"
ECR_REPOSITORY="${ECR_REPOSITORY:-starttech-backend-api}"
EKS_CLUSTER="${EKS_CLUSTER:-starttech-cluster}"
K8S_NAMESPACE="${K8S_NAMESPACE:-starttech}"
K8S_DEPLOYMENT="${K8S_DEPLOYMENT:-backend-api}"
K8S_CONTAINER="${K8S_CONTAINER:-backend-api}"

export AWS_REGION
export AWS_DEFAULT_REGION="$AWS_REGION"

log() {
    printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1"
}

fail() {
    printf '\nERROR: %s\n' "$1" >&2
    exit 1
}

# Check required tools.
for tool in aws docker kubectl git; do
    command -v "$tool" >/dev/null 2>&1 ||
        fail "Required command '$tool' is not installed or in PATH."
done

# Validate backend source files.
[[ -d "$BACKEND_DIR" ]] ||
    fail "Backend directory not found: $BACKEND_DIR"

[[ -f "$BACKEND_DIR/Dockerfile" ]] ||
    fail "Backend Dockerfile not found."

[[ -f "$BACKEND_DIR/go.mod" ]] ||
    fail "Backend go.mod file not found."

# Require a clean backend working tree.
BACKEND_CHANGES="$(git -C "$REPO_ROOT" status --porcelain -- Server/MuchToDo)"

[[ -z "$BACKEND_CHANGES" ]] ||
    fail "Backend source has uncommitted changes. Commit or deliberately resolve them before deployment."

# Use the committed source version as the image tag.
IMAGE_TAG="$(git -C "$REPO_ROOT" rev-parse HEAD)"

[[ -n "$IMAGE_TAG" ]] ||
    fail "Could not determine the Git commit SHA."

ECR_REGISTRY="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
IMAGE_URI="${ECR_REGISTRY}/${ECR_REPOSITORY}:${IMAGE_TAG}"

# Verify AWS identity.
log "Checking AWS credentials..."

ACTUAL_ACCOUNT_ID="$(
    aws sts get-caller-identity \
        --query 'Account' \
        --output text
)" || fail "AWS authentication failed."

[[ "$ACTUAL_ACCOUNT_ID" == "$AWS_ACCOUNT_ID" ]] ||
    fail "Authenticated AWS account does not match the expected account."

log "AWS account verified."

# Confirm deployment target.
printf '\nBackend deployment configuration\n'
printf '  AWS account:    %s\n' "$AWS_ACCOUNT_ID"
printf '  AWS region:     %s\n' "$AWS_REGION"
printf '  ECR repository: %s\n' "$ECR_REPOSITORY"
printf '  EKS cluster:    %s\n' "$EKS_CLUSTER"
printf '  Namespace:      %s\n' "$K8S_NAMESPACE"
printf '  Deployment:     %s\n' "$K8S_DEPLOYMENT"
printf '  Container:      %s\n' "$K8S_CONTAINER"
printf '  Image tag:      %s\n' "$IMAGE_TAG"
printf '  Image URI:      %s\n' "$IMAGE_URI"

printf '\nThis operation will publish an image and update the live EKS Deployment.\n'
read -r -p "Type yes to continue: " CONFIRMATION

[[ "$CONFIRMATION" == "yes" ]] ||
    fail "Deployment cancelled by user."

# Verify ECR repository.
log "Checking Amazon ECR repository..."

aws ecr describe-repositories \
    --repository-names "$ECR_REPOSITORY" \
    >/dev/null ||
    fail "ECR repository could not be found or accessed."

# Authenticate Docker with ECR.
log "Authenticating Docker with Amazon ECR..."

aws ecr get-login-password --region "$AWS_REGION" |
    docker login \
        --username AWS \
        --password-stdin "$ECR_REGISTRY" ||
    fail "Docker authentication with ECR failed."

# Determine whether the image already exists.
log "Checking whether the image exists in ECR..."

ECR_ERROR_FILE="$(mktemp)"
trap 'rm -f "$ECR_ERROR_FILE"' EXIT

if aws ecr describe-images \
    --repository-name "$ECR_REPOSITORY" \
    --image-ids "imageTag=$IMAGE_TAG" \
    >/dev/null 2>"$ECR_ERROR_FILE"; then

    log "Image already exists. Reusing $IMAGE_URI."

else
    if grep -q "ImageNotFoundException" "$ECR_ERROR_FILE"; then
        log "Image does not exist. Building backend image..."

        docker build \
            --platform linux/amd64 \
            -t "$IMAGE_URI" \
            "$BACKEND_DIR" ||
            fail "Docker image build failed."

        log "Publishing backend image to ECR..."

        docker push "$IMAGE_URI" ||
            fail "Docker image push failed."

    else
        cat "$ECR_ERROR_FILE" >&2
        fail "Could not determine whether the ECR image exists. Check AWS permissions and connectivity."
    fi
fi

# Configure kubectl for the intended EKS cluster.
log "Configuring kubectl for Amazon EKS..."

aws eks update-kubeconfig \
    --region "$AWS_REGION" \
    --name "$EKS_CLUSTER" ||
    fail "Could not configure kubectl for EKS."

EXPECTED_CONTEXT="arn:aws:eks:${AWS_REGION}:${AWS_ACCOUNT_ID}:cluster/${EKS_CLUSTER}"
ACTUAL_CONTEXT="$(kubectl config current-context)" ||
    fail "Could not determine the active Kubernetes context."

[[ "$ACTUAL_CONTEXT" == "$EXPECTED_CONTEXT" ]] ||
    fail "Active Kubernetes context does not match the expected EKS cluster."

# Verify access to the Deployment and container.
kubectl get deployment "$K8S_DEPLOYMENT" \
    -n "$K8S_NAMESPACE" >/dev/null ||
    fail "Cannot access the target Kubernetes Deployment."

kubectl get deployment "$K8S_DEPLOYMENT" \
    -n "$K8S_NAMESPACE" \
    -o=jsonpath="{.spec.template.spec.containers[?(@.name==\"$K8S_CONTAINER\")].name}" |
    grep -Fxq "$K8S_CONTAINER" ||
    fail "Target container was not found in the Deployment."

# Update the Deployment image.
log "Updating Kubernetes Deployment image..."

kubectl set image \
    "deployment/$K8S_DEPLOYMENT" \
    "$K8S_CONTAINER=$IMAGE_URI" \
    -n "$K8S_NAMESPACE" ||
    fail "Could not update the backend Deployment image."

# Wait for rollout completion.
log "Waiting for Kubernetes rollout..."

kubectl rollout status \
    "deployment/$K8S_DEPLOYMENT" \
    -n "$K8S_NAMESPACE" \
    --timeout=180s ||
    fail "Backend rollout failed or timed out."

# Verify deployed image.
log "Verifying deployed image..."

ACTUAL_IMAGE="$(
    kubectl get deployment "$K8S_DEPLOYMENT" \
        -n "$K8S_NAMESPACE" \
        -o=jsonpath="{.spec.template.spec.containers[?(@.name==\"$K8S_CONTAINER\")].image}"
)" || fail "Could not verify the deployed image."

printf '\nExpected image: %s\n' "$IMAGE_URI"
printf 'Actual image:   %s\n' "$ACTUAL_IMAGE"

[[ "$ACTUAL_IMAGE" == "$IMAGE_URI" ]] ||
    fail "Deployed image does not match the expected image."

log "Backend deployment completed successfully."
