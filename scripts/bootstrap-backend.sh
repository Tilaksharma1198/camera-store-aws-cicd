#!/bin/bash
# bootstrap-backend.sh — One-time setup: creates the S3 + DynamoDB Terraform state backend.
# Run this ONCE before anything else. Requires AWS credentials with S3/DynamoDB/KMS access.
#
# Usage:
#   AWS_PROFILE=my-admin-profile bash scripts/bootstrap-backend.sh [aws-region]

set -euo pipefail

REGION="${1:-us-east-1}"
BACKEND_DIR="$(cd "$(dirname "$0")/../infrastructure/backend" && pwd)"

echo "=== Bootstrapping Terraform state backend in region: $REGION ==="

cd "$BACKEND_DIR"

# Confirm AWS identity before making changes
echo "Using AWS identity:"
aws sts get-caller-identity --output table

echo ""
read -rp "Continue with backend bootstrap? (yes/no): " CONFIRM
[ "$CONFIRM" = "yes" ] || { echo "Aborted."; exit 1; }

terraform init
terraform apply -var="aws_region=$REGION" -auto-approve

echo ""
echo "=== Bootstrap complete. Outputs: ==="
terraform output

echo ""
echo "=== NEXT STEPS ==="
echo "1. Copy the bucket name and KMS key ARN from the outputs above."
echo "2. Update infrastructure/environments/dev/backend.tf with these values."
echo "3. Update infrastructure/environments/prod/backend.tf with these values."
echo "4. Update terraform.tfvars in each environment with your GitHub repository."
echo ""
echo "5. For dev environment:"
echo "   cd infrastructure/environments/dev"
echo "   terraform init"
echo "   terraform apply"
echo ""
echo "6. After apply, set these GitHub Actions variables:"
echo "   INFRA_ROLE_ARN      = (from terraform output infra_role_arn)"
echo "   DEPLOY_ROLE_ARN     = (from terraform output deploy_role_arn)"
echo "   EC2_INSTANCE_ID     = (from terraform output ec2_instance_id)"
echo "   ARTIFACT_BUCKET_NAME = (from terraform output artifact_bucket_name)"
echo "   AWS_REGION          = $REGION"
