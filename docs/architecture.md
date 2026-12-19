# Architecture

## Overview

Two independent GitHub Actions pipelines deploy the camera-store application on AWS:

```
┌─────────────────────────────────────────────────────────────────────┐
│  GitHub Repository: your-org/camera-store                           │
│                                                                     │
│  ┌─────────────────────────┐  ┌──────────────────────────────────┐  │
│  │  Pipeline 1             │  │  Pipeline 2                      │  │
│  │  infrastructure.yml     │  │  application.yml                 │  │
│  │                         │  │                                  │  │
│  │  Trigger: infra/** push │  │  Trigger: src/server.js push     │  │
│  │  Auth:    OIDC → IAM    │  │  Auth:    OIDC → IAM             │  │
│  │  Role:    InfraRole     │  │  Role:    DeployRole             │  │
│  └───────────┬─────────────┘  └──────────────┬───────────────────┘  │
└──────────────┼─────────────────────────────── ┼─────────────────────┘
               │ sts:AssumeRoleWithWebIdentity   │ sts:AssumeRoleWithWebIdentity
               ▼                                 ▼
┌──────────────────────────────────────────────────────────────────────┐
│  AWS Account                                                         │
│                                                                     │
│  IAM OIDC Provider                                                  │
│  token.actions.githubusercontent.com                                 │
│                                                                     │
│  ┌────────────────────┐  ┌──────────────────────┐                   │
│  │  InfraRole         │  │  DeployRole           │                  │
│  │  (Terraform ops)   │  │  (S3 upload +         │                  │
│  │                    │  │   SSM SendCommand)     │                  │
│  └────────┬───────────┘  └────────┬──────────────┘                  │
│           │ terraform apply        │ aws s3 cp + ssm send-command    │
│           ▼                        ▼                                 │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │  AWS Infrastructure                                            │  │
│  │                                                                │  │
│  │  VPC (10.0.0.0/16)                                             │  │
│  │  ├── Public Subnet (10.0.1.0/24, 10.0.2.0/24)                 │  │
│  │  │   └── EC2 (t3.small, AL2023, no SSH inbound)               │  │
│  │  │       ├── SSM Agent → SSM Run Command                       │  │
│  │  │       ├── nginx :80 → Node.js :3000                         │  │
│  │  │       └── PostgreSQL 16 (localhost:5432)                    │  │
│  │  ├── Private Subnets (reserved)                                │  │
│  │  ├── Internet Gateway (outbound only on EC2)                   │  │
│  │  └── Security Group: 80/443 in, all out, NO port 22            │  │
│  │                                                                │  │
│  │  S3 Buckets                                                    │  │
│  │  ├── Terraform state (encrypted, versioned, MFA-delete)        │  │
│  │  └── Artifacts (encrypted, versioned, lifecycle 90d)           │  │
│  │                                                                │  │
│  │  KMS Keys                                                      │  │
│  │  ├── Terraform state encryption                                │  │
│  │  ├── Artifact encryption                                       │  │
│  │  └── EBS volume encryption                                     │  │
│  │                                                                │  │
│  │  DynamoDB: Terraform state lock table                          │  │
│  │  SSM Parameter Store: DB password, DATABASE_URL, instance IDs  │  │
│  └────────────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────────────┘
```

## Authentication Flow (OIDC)

```
1. GitHub Actions workflow starts
2. Workflow requests OIDC JWT from GitHub's token endpoint
   Token claims:
     aud:  sts.amazonaws.com
     iss:  https://token.actions.githubusercontent.com
     sub:  repo:org/camera-store:environment:production
     ref:  refs/heads/main
3. aws-actions/configure-aws-credentials calls:
   AWS STS AssumeRoleWithWebIdentity(
     RoleArn=arn:aws:iam::ACCOUNT:role/camera-store-prod-infra-provisioning,
     WebIdentityToken=<GitHub JWT>
   )
4. AWS validates JWT signature against OIDC provider's JWK set
5. AWS evaluates trust policy Conditions against JWT claims
6. If valid, AWS STS issues temporary credentials:
   AccessKeyId, SecretAccessKey, SessionToken (expire in 1-3600s)
7. GitHub Actions uses these credentials for the workflow duration
8. Credentials automatically expire — no revocation needed
```

**Key distinction:** The GitHub OIDC JWT is single-use and expires in minutes.
AWS STS credentials remain valid until their configured TTL (1 hour for infra,
30 minutes for deployment). They cannot be extended but are automatically replaced
on the next workflow run.

## Deployment Flow (Application)

```
GitHub Actions
  │
  ├── 1. Checkout source code
  ├── 2. npm ci + tests + security scan
  ├── 3. npm run build:client (esbuild bundle)
  ├── 4. tar -czf camera-store-SHA-TS.tar.gz <app files>
  ├── 5. sha256sum → .sha256 checksum file
  ├── 6. OIDC → STS (DeployRole, 30min TTL)
  ├── 7. aws s3 cp artifact + checksum → s3://bucket/artifacts/prod/
  └── 8. aws ssm send-command → EC2 instance
            │
            └── EC2 (via SSM Agent, no SSH)
                  ├── 1. aws s3 cp artifact from S3
                  ├── 2. sha256sum --check (verify integrity)
                  ├── 3. tar -xzf to /opt/camera-store/releases/TIMESTAMP/
                  ├── 4. npm ci --omit=dev
                  ├── 5. psql migrations/*.sql (idempotent)
                  ├── 6. ln -sfn releases/TIMESTAMP current  (atomic)
                  ├── 7. systemctl restart camera-store
                  ├── 8. curl localhost:3000/api/health → pass or rollback
                  └── 9. ln -sfn old_release previous  (rollback pointer)
```

## Pipeline Independence

The two pipelines are intentionally independent:

| Concern | Infrastructure Pipeline | Application Pipeline |
|---|---|---|
| IAM Role | InfraProvisioningRole | AppDeploymentRole |
| Can create EC2? | Yes | **No** (Deny statement) |
| Can push to S3? | Infrastructure S3 only | Artifact bucket only |
| Can run SSM? | No | Yes, tagged instances only |
| Can modify IAM? | Yes | **No** (Deny statement) |
| Requires approval? | Yes (GitHub Environment) | Yes (GitHub Environment) |
| Runs on PR? | Plan only | Never |

The application pipeline discovers infrastructure via GitHub Actions variables
(`EC2_INSTANCE_ID`, `ARTIFACT_BUCKET_NAME`) set after the infra pipeline runs.
These values are also written to SSM Parameter Store by Terraform for durability.
