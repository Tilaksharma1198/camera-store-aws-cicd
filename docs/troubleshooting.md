# Troubleshooting Guide

## Infrastructure Pipeline Issues

### Error: `AccessDenied: not authorized to perform sts:AssumeRoleWithWebIdentity`

**Cause:** OIDC trust policy does not match the GitHub token claims.

**Check:**
```bash
# Decode the OIDC token claims (from a failed workflow run)
# The 'sub' claim must match what's in the trust policy.

# Trust policy expects:
# "repo:YOUR-ORG/camera-store:environment:production"
# GitHub is sending something different (wrong repo, wrong environment name)
```

**Fix:**
1. Verify `github_repository` in `terraform.tfvars` matches `YOUR-ORG/camera-store` exactly.
2. Verify the GitHub Environment name is exactly `production` (case-sensitive).
3. Check the trust policy on the IAM role in the AWS console.

---

### Error: `Error: Backend initialization required`

**Cause:** Backend values in `backend.tf` have not been filled in.

**Fix:** Replace the `REPLACE_WITH_*` placeholders in `infrastructure/environments/*/backend.tf`
with the actual values from `terraform output` in `infrastructure/backend/`.

---

### Error: `Error acquiring the state lock`

**Cause:** A previous Terraform run crashed and left a lock in DynamoDB.

**Fix:**
```bash
# Check who holds the lock
aws dynamodb get-item \
  --table-name camera-store-tfstate-lock \
  --key '{"LockID":{"S":"camera-store/prod/terraform.tfstate"}}'

# Force-unlock (only if you are certain no other plan/apply is running)
terraform force-unlock LOCK-ID
```

---

### Error: `The OIDC provider thumbprint list must include the thumbprint`

**Cause:** GitHub rotated their TLS certificate and the thumbprint changed.

**Fix:** Update the `thumbprint_list` in `infrastructure/modules/iam/main.tf`:
```bash
# Get the current GitHub OIDC thumbprint
openssl s_client -connect token.actions.githubusercontent.com:443 \
  -servername token.actions.githubusercontent.com 2>/dev/null \
  | openssl x509 -fingerprint -sha1 -noout \
  | tr -d ':' \
  | cut -d= -f2 \
  | tr '[:upper:]' '[:lower:]'
```

---

## Application Pipeline Issues

### Error: `sha256sum: WARNING: 1 computed checksum did NOT match`

**Cause:** Artifact was corrupted during upload or the checksum file doesn't match.

**Fix:**
1. Re-run the workflow — a new artifact will be built and uploaded.
2. If this happens repeatedly, check for S3 bucket replication or versioning issues.
3. Verify the deployment role has `s3:PutObject` on the artifact prefix.

---

### Error: SSM command status is `Delivery Timed Out` or `No instances matched target`

**Cause A:** EC2 instance is not registered with SSM.

**Check:**
```bash
aws ssm describe-instance-information \
  --filters Key=InstanceIds,Values=i-INSTANCE-ID \
  --output table
```

**Fix A:** Instance not registered:
1. Verify the EC2 instance profile has `AmazonSSMManagedInstanceCore` attached.
2. Verify the SSM agent is running: via SSM console → Fleet Manager → check instance.
3. Check that the EC2 security group allows outbound HTTPS (443) to AWS endpoints.
4. The instance may still be bootstrapping — wait 2-3 minutes after first launch.

**Cause B:** Instance tags don't match the deployment role's condition.

**Check:**
```bash
aws ec2 describe-instances \
  --instance-ids i-INSTANCE-ID \
  --query "Reservations[].Instances[].Tags"
```

**Fix B:** Tags must include `Application=camera-store` and `Environment=prod`.
Run `terraform apply` to re-apply the correct tags.

---

### Error: `npm ci` fails during deployment

**Cause:** `package-lock.json` in the artifact is inconsistent with `package.json`.

**Fix:**
1. Run `npm install` locally to regenerate `package-lock.json`.
2. Commit the updated `package-lock.json`.
3. Push to trigger a new deployment.

---

### Error: Health check fails after deployment

**Cause A:** Application failed to start (crashes on startup).

**Check via SSM:**
```bash
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters '{"commands":["journalctl -u camera-store --no-pager -n 50"]}'
```

**Fix A:** Review Node.js errors. Common cause: `DATABASE_URL` incorrect or PostgreSQL not running.

**Cause B:** PostgreSQL service stopped.

**Check via SSM:**
```bash
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters '{"commands":["systemctl status postgresql", "systemctl status camera-store"]}'
```

---

### Error: `DATABASE_URL` incorrect — PostgreSQL authentication failed

**Cause:** The password in SSM Parameter Store doesn't match PostgreSQL's `app` role.

**Fix:**
1. Get the current SSM password:
   ```bash
   aws ssm get-parameter --name /camera-store/prod/db/password --with-decryption
   ```
2. Connect to PostgreSQL via SSM and reset:
   ```bash
   aws ssm send-command \
     --instance-ids i-INSTANCE-ID \
     --document-name AWS-RunShellScript \
     --parameters '{"commands":["sudo -u postgres psql -c \"\\du app\""]}'
   ```
3. Follow the password rotation procedure in `docs/setup.md`.

---

## EC2 / System Issues

### How to get a shell on the EC2 instance (no SSH)

```bash
# Start an interactive SSM Session Manager session
aws ssm start-session --target i-INSTANCE-ID
# This requires: AWS CLI SSM plugin installed + ssm:StartSession permission
```

Install the SSM plugin: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html

---

### Application serving a stale version

```bash
# Check which release is active
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters '{"commands":["readlink /opt/camera-store/current", "cat /opt/camera-store/last-deployment.json"]}'
```

---

### Check all service statuses at once

```bash
aws ssm send-command \
  --instance-ids i-INSTANCE-ID \
  --document-name AWS-RunShellScript \
  --parameters '{"commands":["systemctl status camera-store postgresql nginx --no-pager"]}'
```

---

## Terraform State Issues

### Recovering from a corrupt state

1. Find the previous good state version in S3:
   ```bash
   aws s3api list-object-versions \
     --bucket STATE-BUCKET \
     --prefix camera-store/prod/terraform.tfstate
   ```
2. Restore a previous version:
   ```bash
   aws s3api get-object \
     --bucket STATE-BUCKET \
     --key camera-store/prod/terraform.tfstate \
     --version-id VERSION-ID \
     terraform.tfstate.restored
   ```
3. Inspect and manually fix the state, then upload:
   ```bash
   aws s3 cp terraform.tfstate.restored \
     s3://STATE-BUCKET/camera-store/prod/terraform.tfstate \
     --sse aws:kms --sse-kms-key-id KMS-KEY-ARN
   ```
