# Security Architecture

## Threat Model and Mitigations

### 1. Credential Leakage

**Risk:** AWS credentials stored in GitHub Secrets are leaked if the repo is compromised.

**Mitigation:** No long-lived AWS credentials are used anywhere.
- GitHub OIDC exchanges a short-lived JWT for STS credentials (max TTL: 1 hour).
- Credentials are scoped to a single role per pipeline.
- `mask-aws-account-id: true` prevents account ID from appearing in logs.
- STS credentials are never uploaded as artifacts or printed to logs.
- Each workflow job requests its own credentials independently.

### 2. OIDC Trust Policy Misconfiguration

**Risk:** A wildcard or overly-broad trust policy allows any GitHub repo to assume the role.

**Mitigation:** Trust policies are locked to exact values, not patterns:
```json
"Condition": {
  "StringEquals": {
    "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
    "token.actions.githubusercontent.com:sub": [
      "repo:your-org/camera-store:environment:production",
      "repo:your-org/camera-store:ref:refs/heads/main"
    ]
  }
}
```
- `aud` must equal `sts.amazonaws.com` — prevents token reuse across services.
- `sub` is locked to this exact repository and environment/branch.
- No wildcards. A fork of this repo **cannot** assume these roles.

### 3. Excessive IAM Permissions

**Risk:** A compromised pipeline role has blast radius across the entire AWS account.

**Mitigation:** Three-role separation with explicit Deny statements:
- **InfraProvisioningRole:** Cannot create IAM users, access keys, or login profiles. Cannot access application secrets. Explicit `DenyDangerousIAM` statement.
- **AppDeploymentRole:** Explicit `DenyInfrastructureChanges` statement covering EC2, IAM, S3 bucket creation, KMS key creation. Can only upload to `artifacts/*` prefix.
- **EC2RuntimeRole:** Uses `AmazonSSMManagedInstanceCore` managed policy (minimum for SSM). Can only read from `artifacts/*` S3 prefix and `/camera-store/*` SSM parameters.

### 4. Untrusted Pull Request Execution

**Risk:** A malicious PR adds a step that exfiltrates the deployment role credentials.

**Mitigation:**
- Application pipeline never runs the `deploy` job on pull requests (`if: github.ref == 'refs/heads/main'`).
- Infrastructure pipeline runs only `plan` on PRs (read-only, no state mutation).
- Both deployment roles require `environment:production` in the OIDC sub claim — PRs do not run in GitHub Environments.
- `pull_request_target` is never used (it has access to repo secrets from the base branch).

### 5. Terraform State Exposure

**Risk:** Terraform state contains sensitive resource attributes (passwords, private keys).

**Mitigation:**
- State stored in S3 with SSE-KMS encryption (dedicated CMK with key rotation enabled).
- Bucket policy denies non-TLS access and unencrypted PutObject.
- Block Public Access enabled on state bucket (all 4 flags).
- DynamoDB state lock table also encrypted with the same CMK.
- State bucket access restricted to InfraProvisioningRole via IAM.
- MFA Delete: recommended to enable manually using root credentials (documented in backend/main.tf).
- `sensitive = true` on Terraform outputs that contain secrets.

### 6. S3 Artifact Exposure

**Risk:** A tampered or leaked artifact is deployed, introducing malicious code.

**Mitigation:**
- Artifact bucket blocks all public access.
- Bucket policy enforces SSE-KMS and TLS.
- Artifact integrity verified with SHA-256 checksum before deployment.
- S3 Object Versioning enabled — allows investigation and recovery.
- Bucket policy explicitly lists the two roles that may read/write (DeployRole and EC2RuntimeRole).
- Artifacts auto-expire after 90 days.

### 7. EC2 Unauthorized Access

**Risk:** Direct SSH access or EC2 Instance Connect exposes the server.

**Mitigation:**
- Security group has **no inbound rule for port 22**.
- No SSH key pair is associated with the instance.
- No EC2 Instance Connect IAM permissions granted.
- Management is exclusively via AWS SSM Session Manager / Run Command.
- IMDSv2 required (`http_tokens = "required"`) — prevents SSRF attacks from stealing instance credentials.
- Root EBS volume encrypted with dedicated KMS CMK.

### 8. SSM Privilege Escalation

**Risk:** An attacker with SSM access uses Run Command to escalate privileges on EC2.

**Mitigation:**
- AppDeploymentRole can only target instances tagged `Application=camera-store,Environment=prod` — cannot target other instances.
- EC2 instance runs as `csapp` (non-root) user via systemd `User=`.
- `NoNewPrivileges=yes`, `PrivateTmp=yes`, `ProtectSystem=strict` in systemd unit.
- SSM Run Command logs are written to CloudWatch Logs.
- Deployment scripts have minimal capabilities.

### 9. GitHub Actions Supply-Chain Risk

**Risk:** A compromised third-party GitHub Action injects malicious code.

**Mitigation:**
- All third-party actions are pinned to immutable commit SHAs:
  ```yaml
  uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683  # v4.2.2
  ```
- Tags like `@v4` are mutable and can be changed by the action author without notice.
- SHA pins can only be overridden by an attacker who also compromises the action's git history.
- Review and update SHAs periodically using tools like `dependabot` or `pin-github-action`.

### 10. Secret Exposure Through Logs

**Risk:** Credentials or passwords appear in GitHub Actions logs or EC2 system logs.

**Mitigation:**
- `mask-aws-account-id: true` on all `configure-aws-credentials` steps.
- DB password retrieved from SSM inside userdata — never passed as a Terraform variable.
- Database passwords never logged (`set -euo pipefail` but not `set -x` in scripts with secrets).
- GitHub Actions secrets are automatically masked in log output.
- `DATABASE_URL` stored as SSM SecureString (KMS-encrypted at rest).
- `.env` file has `chmod 600` and is owned by `csapp` user.

### 11. Unauthorized Production Deployments

**Risk:** A developer triggers a production deploy from a feature branch.

**Mitigation:**
- GitHub Environment `production` requires manual reviewer approval.
- OIDC trust policy restricts `sub` to `environment:production` — only workflows running inside the approved GitHub Environment can get credentials.
- Both pipelines use `if: github.ref == 'refs/heads/main'` for deploy jobs.
- Concurrency groups prevent two deployments running in parallel.

### 12. Artifact Tampering

**Risk:** An artifact is modified in S3 or in transit between upload and deployment.

**Mitigation:**
- SHA-256 checksum computed at build time, uploaded alongside artifact.
- `sha256sum --check` runs on EC2 before extraction.
- S3 SSE-KMS ensures artifacts are encrypted at rest; data corruption is detectable.
- S3 Object Versioning allows recovery of a replaced artifact.

### 13. Compromised GitHub Repository

**Risk:** An attacker with write access to the repo modifies a workflow to exfiltrate credentials.

**Mitigation:**
- GitHub Environments with required reviewers add a human gate on deployments.
- Branch protection rules: require PR review before merging to `main`.
- OIDC credentials are short-lived and scoped — even if stolen, they expire and have minimal blast radius.
- AppDeploymentRole has explicit Deny on infrastructure changes — cannot modify IAM, EC2, networking.

## IAM Policy Summary

| Role | Can Do | Cannot Do |
|---|---|---|
| InfraProvisioningRole | EC2, VPC, IAM roles/policies, S3 camera-store-*, KMS, SSM params | Create IAM users, access keys; access app secrets |
| AppDeploymentRole | S3 PutObject artifacts/*, SSM SendCommand on tagged EC2 | Create infrastructure, modify IAM, access state bucket |
| EC2RuntimeRole | SSM Agent (AmazonSSMManagedInstanceCore), S3 GetObject artifacts/*, SSM GetParameter camera-store/* | Anything else |

## Security Checklist

- [ ] Never store `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY` in GitHub Secrets
- [ ] GitHub Environments "production" configured with required reviewers
- [ ] Branch protection on `main`: require PR review + status checks
- [ ] OIDC trust policy `sub` locked to exact repo and environment
- [ ] All third-party Actions pinned to commit SHAs
- [ ] State bucket MFA Delete enabled (manual root operation)
- [ ] EC2 security group has no port 22 inbound rule
- [ ] EC2 instance profile has no `AdministratorAccess`
- [ ] IMDSv2 required on EC2 instance
- [ ] KMS key rotation enabled on all CMKs
- [ ] VPC Flow Logs enabled and retained in CloudWatch
- [ ] CloudWatch Log Groups have retention policies set
- [ ] No sensitive values in `terraform.tfvars` or Terraform outputs (non-sensitive)
- [ ] `.gitignore` excludes `.terraform/`, `*.tfstate`, `.env`
