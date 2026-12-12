#!/usr/bin/env bash

# Build and deploy the React frontend to Amazon S3 and invalidate CloudFront.

set -Eeuo pipefail

# --------------------------------------------------
# 1. Resolve paths and deployment configuration
# --------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

FRONTEND_DIR="$REPO_ROOT/Client"
BUILD_DIR="$FRONTEND_DIR/dist"

AWS_REGION="${AWS_REGION:-us-east-1}"
EXPECTED_AWS_ACCOUNT_ID="${EXPECTED_AWS_ACCOUNT_ID:-797260139832}"
S3_BUCKET="${S3_BUCKET:-starttech-frontend-bucket-ezekiel-2026}"
CLOUDFRONT_DISTRIBUTION_ID="${CLOUDFRONT_DISTRIBUTION_ID:-E1YZUP8ENFH4NX}"

export AWS_REGION
export AWS_DEFAULT_REGION="$AWS_REGION"

# --------------------------------------------------
# 2. Logging and error handling
# --------------------------------------------------

log() {
    printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1"
}

fail() {
    printf '\nERROR: %s\n' "$1" >&2
    exit 1
}

# --------------------------------------------------
# 3. Check required tools
# --------------------------------------------------

for tool in aws npm; do
    command -v "$tool" >/dev/null 2>&1 ||
        fail "Required command '$tool' is not installed or not in PATH."
done

command -v find >/dev/null 2>&1 ||
    fail "Required command 'find' is not installed or not in PATH."

# --------------------------------------------------
# 4. Verify AWS authentication and account
# --------------------------------------------------

log "Checking AWS credentials..."

CALLER_ACCOUNT_ID="$(
    aws sts get-caller-identity \
        --query 'Account' \
        --output text
)" || fail "AWS authentication failed. Configure or refresh your AWS credentials."

[[ "$CALLER_ACCOUNT_ID" == "$EXPECTED_AWS_ACCOUNT_ID" ]] ||
    fail "Wrong AWS account. Expected $EXPECTED_AWS_ACCOUNT_ID but authenticated as $CALLER_ACCOUNT_ID."

log "AWS authentication and account verification successful."

# --------------------------------------------------
# 5. Validate the frontend project
# --------------------------------------------------

[[ -d "$FRONTEND_DIR" ]] ||
    fail "Frontend directory not found: $FRONTEND_DIR"

[[ -f "$FRONTEND_DIR/package.json" ]] ||
    fail "package.json not found in Client."

[[ -f "$FRONTEND_DIR/package-lock.json" ]] ||
    fail "package-lock.json not found in Client."

# --------------------------------------------------
# 6. Validate the S3 bucket and its ownership
# --------------------------------------------------

log "Verifying S3 bucket..."

aws s3api head-bucket \
    --bucket "$S3_BUCKET" \
    --expected-bucket-owner "$EXPECTED_AWS_ACCOUNT_ID" \
    >/dev/null ||
    fail "S3 bucket does not exist, is inaccessible, or is not owned by the expected AWS account."

BUCKET_REGION="$(
    aws s3api get-bucket-location \
        --bucket "$S3_BUCKET" \
        --expected-bucket-owner "$EXPECTED_AWS_ACCOUNT_ID" \
        --query 'LocationConstraint' \
        --output text
)" || fail "Could not determine the S3 bucket region."

# AWS reports a null location constraint for us-east-1.
[[ "$BUCKET_REGION" == "None" || -z "$BUCKET_REGION" ]] &&
    BUCKET_REGION="us-east-1"

[[ "$BUCKET_REGION" == "$AWS_REGION" ]] ||
    fail "S3 bucket region mismatch. Expected $AWS_REGION but found $BUCKET_REGION."

log "S3 bucket ownership and region verified."

# --------------------------------------------------
# 7. Verify the CloudFront distribution
# --------------------------------------------------

log "Verifying CloudFront distribution..."

DISTRIBUTION_ENABLED="$(
    aws cloudfront get-distribution \
        --id "$CLOUDFRONT_DISTRIBUTION_ID" \
        --query 'Distribution.DistributionConfig.Enabled' \
        --output text
)" || fail "Could not retrieve the CloudFront distribution."

[[ "$DISTRIBUTION_ENABLED" == "True" ]] ||
    fail "CloudFront distribution is not enabled."

S3_ORIGIN="$(
    aws cloudfront get-distribution \
        --id "$CLOUDFRONT_DISTRIBUTION_ID" \
        --query "Distribution.DistributionConfig.Origins.Items[?contains(DomainName, '$S3_BUCKET')].DomainName | [0]" \
        --output text
)" || fail "Could not verify the CloudFront S3 origin."

[[ -n "$S3_ORIGIN" && "$S3_ORIGIN" != "None" ]] ||
    fail "The CloudFront distribution does not appear to contain the expected S3 bucket origin."

log "CloudFront distribution and S3 origin verified."

# --------------------------------------------------
# 8. Install dependencies and build the frontend
# --------------------------------------------------

cd "$FRONTEND_DIR"

log "Installing frontend dependencies..."
npm ci

log "Running frontend security audit..."
npm audit

log "Running ESLint..."
npm run lint

log "Building frontend..."
npm run build

[[ -d "$BUILD_DIR" ]] ||
    fail "Frontend build directory was not created: $BUILD_DIR"

[[ -n "$(find "$BUILD_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ]] ||
    fail "Frontend build directory is empty."

log "Frontend build completed successfully."

# --------------------------------------------------
# 9. Display deployment details and request approval
# --------------------------------------------------

printf '\n'
printf '%s\n' "========== FRONTEND DEPLOYMENT REVIEW =========="
printf 'AWS account:             %s\n' "$CALLER_ACCOUNT_ID"
printf 'AWS region:              %s\n' "$AWS_REGION"
printf 'S3 bucket:               %s\n' "$S3_BUCKET"
printf 'CloudFront distribution: %s\n' "$CLOUDFRONT_DISTRIBUTION_ID"
printf 'CloudFront S3 origin:    %s\n' "$S3_ORIGIN"
printf 'Frontend build:          %s\n' "$BUILD_DIR"
printf '\n'
printf '%s\n' "WARNING: The S3 sync uses --delete."
printf '%s\n' "Objects in the destination bucket that are absent from the local build may be deleted."
printf '\n'

read -r -p "Type 'yes' to approve the frontend deployment: " CONFIRMATION

[[ "$CONFIRMATION" == "yes" ]] ||
    fail "Deployment cancelled. No S3 upload or CloudFront invalidation was performed."

# --------------------------------------------------
# 10. Synchronise the frontend with S3
# --------------------------------------------------

log "Uploading frontend files to Amazon S3..."

aws s3 sync \
    "$BUILD_DIR/" \
    "s3://$S3_BUCKET/" \
    --delete \
    --expected-bucket-owner "$EXPECTED_AWS_ACCOUNT_ID" ||
    fail "S3 deployment failed."

log "S3 upload completed."

# --------------------------------------------------
# 11. Invalidate CloudFront cache
# --------------------------------------------------

log "Creating CloudFront invalidation..."

INVALIDATION_ID="$(
    aws cloudfront create-invalidation \
        --distribution-id "$CLOUDFRONT_DISTRIBUTION_ID" \
        --paths "/*" \
        --query 'Invalidation.Id' \
        --output text
)" || fail "Could not create CloudFront invalidation."

[[ -n "$INVALIDATION_ID" && "$INVALIDATION_ID" != "None" ]] ||
    fail "CloudFront did not return a valid invalidation ID."

printf 'Invalidation ID: %s\n' "$INVALIDATION_ID"

# --------------------------------------------------
# 12. Wait for invalidation to complete
# --------------------------------------------------

log "Waiting for CloudFront invalidation to complete..."

aws cloudfront wait invalidation-completed \
    --distribution-id "$CLOUDFRONT_DISTRIBUTION_ID" \
    --id "$INVALIDATION_ID" ||
    fail "CloudFront invalidation did not complete successfully."

log "Frontend deployment completed successfully."
