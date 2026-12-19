# Setup and Execution Guide

## Prerequisites

| Tool | Minimum Version | Purpose |
|---|---|---|
| AWS CLI | 2.x | Bootstrap and verification |
| Terraform | 1.9+ | Infrastructure provisioning |
| Node.js | 18+ | Local development |
| Git | 2.x | Version control |

You need an AWS account with an IAM user or role that has permissions to create
IAM resources, S3 buckets, DynamoDB tables, KMS keys, EC2 instances, and VPCs.
This is used only for the one-time bootstrap — all subsequent operations use
the OIDC roles.

---

## Step 1: Fork and Clone

```bash
# Fork https://github.com/iam-veeramalla/camera-store to your GitHub org
git clone https://github.com/YOUR-ORG/camera-store.git
cd camera-store
```

---

## Step 2: Bootstrap the Terraform State Backend

The state backend (S3 + DynamoDB) must exist before any environment can store state.
This step uses local state and is a one-time operation.

```bash
# Configure AWS credentials (admin for bootstrap only)
export AWS_PROFILE=your-admin-profile
# or: aws configure

# Run the bootstrap script
bash scripts/bootstrap-backend.sh us-east-1
```

The script outputs:
- `state_bucket_name` — copy this value
- `kms_key_arn` — copy this value

---

## Step 3: Configure Environment Backends

Edit `infrastructure/environments/dev/backend.tf`:
```hcl
terraform {
  backend "s3" {
    bucket         = "camera-store-tfstate-XXXX"   # from step 2
    key            = "camera-store/dev/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    kms_key_id     = "arn:aws:kms:us-east-1:ACCOUNT:key/KEY-ID"  # from step 2
    dynamodb_table = "camera-store-tfstate-lock"
  }
}
```

Do the same for `infrastructure/environments/prod/backend.tf` (change key to `prod`).

---

## Step 4: Configure Your GitHub Repository

Edit `infrastructure/environments/dev/terraform.tfvars`:
```hcl
github_repository = "YOUR-ORG/camera-store"   # e.g. "acme/camera-store"
environment       = "dev"
aws_region        = "us-east-1"
```

Edit `infrastructure/environments/prod/terraform.tfvars` similarly with `environment = "prod"`.

---

## Step 5: Run the Infrastructure Pipeline (First Time — Local)

For the very first deploy, run Terraform locally to provision the OIDC provider and IAM roles.
After this, all future changes go through GitHub Actions.

```bash
cd infrastructure/environments/dev

terraform init
terraform validate
terraform plan -var="github_repository=YOUR-ORG/camera-store"
terraform apply -var="github_repository=YOUR-ORG/camera-store"
```

After apply, note the outputs:
```
infra_role_arn       = "arn:aws:iam::ACCOUNT:role/camera-store-dev-infra-provisioning"
deploy_role_arn      = "arn:aws:iam::ACCOUNT:role/camera-store-dev-app-deployment"
ec2_instance_id      = "i-0abc123def456"
artifact_bucket_name = "camera-store-dev-artifacts-XXXX"
```

---

## Step 6: Configure GitHub Actions Variables and Environments

In your GitHub repository → Settings → Environments → Create "production":
- Add required reviewers
- Set environment secrets/variables

In Settings → Variables → New repository variable, create:

| Variable | Value |
|---|---|
| `AWS_REGION` | `us-east-1` |
| `INFRA_ROLE_ARN` | `arn:aws:iam::ACCOUNT:role/camera-store-prod-infra-provisioning` |
| `DEPLOY_ROLE_ARN` | `arn:aws:iam::ACCOUNT:role/camera-store-prod-app-deployment` |
| `EC2_INSTANCE_ID` | `i-0abc123def456` |
| `ARTIFACT_BUCKET_NAME` | `camera-store-prod-artifacts-XXXX` |

> **Note:** Use the **prod** role ARNs here (not dev). The dev ARNs are for local testing.

---

## Step 7: Enable GitHub OIDC Permissions

In GitHub repository → Settings → Actions → General:
- Under "Workflow permissions": select "Read and write permissions"
- Check "Allow GitHub Actions to create and approve pull requests"

Under "Permissions" for each workflow, set:
- `id-token: write` (already set in the workflow files)

---

## Step 8: Configure Branch Protection

In Settings → Branches → Add rule for `main`:
- Require a pull request before merging
- Require status checks to pass: `Security Scan`, `Terraform Plan`, `Test`, `Build`
- Require branches to be up to date
- Do not allow bypassing the above settings

---

## Step 9: First Application Deployment

Push a change to the application code on main to trigger the application pipeline:

```bash
git add -A
git commit -m "feat: add CI/CD infrastructure"
git push origin main
```

The pipeline will:
1. Run tests and security scan
2. Build the client bundle and package a tar.gz
3. Wait for GitHub Environment approval (you approve in the Actions UI)
4. Upload the artifact to S3
5. Deploy to EC2 via SSM
6. Run health checks

---

## Step 10: Verify

```bash
# Check EC2 instance SSM connectivity
aws ssm describe-instance-information \
  --filters Key=InstanceIds,Values=i-INSTANCE-ID

# Run a health check manually via SSM
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters '{"commands":["curl -s http://localhost:3000/api/health"]}' \
  --query "Command.CommandId" --output text

# Access the application
curl http://EC2-PUBLIC-IP/api/health
# → {"status":"ok","mode":"local"}
```

---

## Ongoing Operations

### Triggering an Infrastructure Change
Push a change to any file under `infrastructure/` on the `main` branch.
The infra pipeline runs plan, waits for approval, then applies.

### Triggering an Application Deployment
Push a change to `server.js`, `routes/`, `src/`, or `package.json` on `main`.
The app pipeline runs test → build → deploy (with approval gate).

### Manual Deployment
Go to Actions → Application CI/CD → Run workflow → select environment.

### Rollback
Via SSM (from your terminal):
```bash
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters '{"commands":["/opt/camera-store/deployment/rollback.sh"]}' \
  --timeout-seconds 120
```

### Rotating the Database Password
```bash
# Generate a new password and store in SSM
NEW_PASSWORD=$(openssl rand -base64 32)
aws ssm put-parameter \
  --name /camera-store/prod/db/password \
  --value "$NEW_PASSWORD" \
  --type SecureString \
  --overwrite

# Update PostgreSQL on EC2 via SSM
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters "{\"commands\":[\"sudo -u postgres psql -c \\\"ALTER ROLE app PASSWORD '$NEW_PASSWORD'\\\";\"]}"

# Update DATABASE_URL SSM parameter
aws ssm put-parameter \
  --name /camera-store/prod/app/database-url \
  --value "postgres://app:$NEW_PASSWORD@localhost:5432/camera_store" \
  --type SecureString \
  --overwrite

# Restart app to pick up new DATABASE_URL
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters '{"commands":["aws ssm get-parameter --name /camera-store/prod/app/database-url --with-decryption --query Parameter.Value --output text > /opt/camera-store/.env.new && mv /opt/camera-store/.env.new /opt/camera-store/.env && systemctl restart camera-store"]}'
```
