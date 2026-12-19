terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.name
  oidc_host  = "token.actions.githubusercontent.com"
}

# ─── GitHub OIDC Identity Provider ───────────────────────────────────────────
# Trusts GitHub's OIDC endpoint so GitHub Actions workflows can exchange a
# short-lived JWT for temporary AWS STS credentials without storing any secret.
#
# The thumbprint is the SHA-1 of GitHub's OIDC TLS certificate chain root.
# GitHub's current thumbprint: 6938fd4d98bab03faadb97b34396831e3780aea1
# Second value is a backup to allow rotation without downtime.
resource "aws_iam_openid_connect_provider" "github" {
  url = "https://${local.oidc_host}"

  client_id_list = ["sts.amazonaws.com"]

  # GitHub rotated their cert in 2023. Both thumbprints are valid.
  thumbprint_list = [
    "6938fd4d98bab03faadb97b34396831e3780aea1",
    "1c58a3a8518e8759bf075b76b750d4f2df264fcd"
  ]

  tags = merge(var.tags, { Name = "github-oidc-provider" })
}

# ─────────────────────────────────────────────────────────────────────────────
# ROLE 1: Infrastructure Provisioning Role
#
# Used exclusively by the infrastructure GitHub Actions pipeline.
# Trust policy binds this role to a specific GitHub repo + environment,
# preventing any other workflow or repo from assuming it.
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_iam_role" "infra_provisioning" {
  name                 = "${var.name_prefix}-infra-provisioning"
  max_session_duration = 3600  # 1 hour — minimum practical for Terraform apply

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "GitHubOIDCInfraApply"
        Effect = "Allow"
        Principal = {
          Federated = aws_iam_openid_connect_provider.github.arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${local.oidc_host}:aud" = "sts.amazonaws.com"
            # Restrict to the production environment (manual approval required) for apply.
            # Terraform plan is also allowed from main branch without an environment.
            "${local.oidc_host}:sub" = [
              "repo:${var.github_repository}:environment:production",
              "repo:${var.github_repository}:ref:refs/heads/main"
            ]
          }
          StringLike = {
            # Secondary check: must be this exact repo
            "${local.oidc_host}:sub" = "repo:${var.github_repository}:*"
          }
        }
      }
    ]
  })

  tags = merge(var.tags, { Name = "${var.name_prefix}-infra-provisioning" })
}

# Infrastructure provisioning policy: least-privilege for Terraform operations.
# Covers EC2, VPC, IAM, S3, KMS, SSM, DynamoDB, CloudWatch.
resource "aws_iam_policy" "infra_provisioning" {
  name = "${var.name_prefix}-infra-provisioning-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # EC2 and VPC — required to manage all networking and instance resources
      {
        Sid    = "EC2VPC"
        Effect = "Allow"
        Action = [
          "ec2:*"
        ]
        Resource = "*"
      },
      # IAM — required to create/manage roles and instance profiles for Terraform
      # Restricted: cannot create users, cannot create/delete access keys.
      {
        Sid    = "IAMRolesAndPolicies"
        Effect = "Allow"
        Action = [
          "iam:CreateRole", "iam:DeleteRole", "iam:GetRole",
          "iam:UpdateRole", "iam:TagRole", "iam:UntagRole",
          "iam:ListRoles", "iam:ListRoleTags",
          "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:GetRolePolicy",
          "iam:ListRolePolicies",
          "iam:AttachRolePolicy", "iam:DetachRolePolicy",
          "iam:ListAttachedRolePolicies",
          "iam:CreatePolicy", "iam:DeletePolicy", "iam:GetPolicy",
          "iam:GetPolicyVersion", "iam:CreatePolicyVersion",
          "iam:DeletePolicyVersion", "iam:ListPolicies",
          "iam:ListPolicyVersions",
          "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile",
          "iam:GetInstanceProfile", "iam:ListInstanceProfiles",
          "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile",
          "iam:ListInstanceProfilesForRole",
          "iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider",
          "iam:GetOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint",
          "iam:ListOpenIDConnectProviders",
          "iam:PassRole"   # Required for EC2 to pass role to instance profile
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:RequestedRegion" = data.aws_region.current.name
          }
        }
      },
      # Explicitly DENY dangerous IAM actions this role doesn't need.
      # Defense-in-depth even if the above Statement is too broad.
      {
        Sid    = "DenyDangerousIAM"
        Effect = "Deny"
        Action = [
          "iam:CreateUser", "iam:DeleteUser",
          "iam:CreateAccessKey", "iam:DeleteAccessKey",
          "iam:CreateLoginProfile",
          "iam:UpdateAccountPasswordPolicy"
        ]
        Resource = "*"
      },
      # S3 — Terraform state bucket + artifact bucket
      {
        Sid    = "S3TerraformState"
        Effect = "Allow"
        Action = [
          "s3:CreateBucket", "s3:DeleteBucket",
          "s3:GetBucketVersioning", "s3:PutBucketVersioning",
          "s3:GetBucketPolicy", "s3:PutBucketPolicy", "s3:DeleteBucketPolicy",
          "s3:GetEncryptionConfiguration", "s3:PutEncryptionConfiguration",
          "s3:GetBucketPublicAccessBlock", "s3:PutBucketPublicAccessBlock",
          "s3:GetBucketLogging", "s3:PutBucketLogging",
          "s3:GetBucketTagging", "s3:PutBucketTagging",
          "s3:GetBucketAcl", "s3:PutBucketAcl",
          "s3:GetLifecycleConfiguration", "s3:PutLifecycleConfiguration",
          "s3:ListBucket",
          "s3:GetObject", "s3:PutObject", "s3:DeleteObject",
          "s3:GetObjectVersion", "s3:DeleteObjectVersion"
        ]
        Resource = [
          "arn:aws:s3:::camera-store-*",
          "arn:aws:s3:::camera-store-*/*"
        ]
      },
      # DynamoDB — Terraform state locking table
      {
        Sid    = "DynamoDBStateLock"
        Effect = "Allow"
        Action = [
          "dynamodb:CreateTable", "dynamodb:DeleteTable",
          "dynamodb:DescribeTable", "dynamodb:UpdateTable",
          "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:DeleteItem",
          "dynamodb:TagResource", "dynamodb:ListTagsOfResource",
          "dynamodb:DescribeTimeToLive", "dynamodb:UpdateTimeToLive",
          "dynamodb:DescribeContinuousBackups", "dynamodb:UpdateContinuousBackups"
        ]
        Resource = "arn:aws:dynamodb:*:${local.account_id}:table/camera-store-*"
      },
      # KMS — manage CMKs for S3 and EBS encryption
      {
        Sid    = "KMSManagement"
        Effect = "Allow"
        Action = [
          "kms:CreateKey", "kms:DescribeKey", "kms:GetKeyPolicy",
          "kms:GetKeyRotationStatus", "kms:EnableKeyRotation",
          "kms:ScheduleKeyDeletion", "kms:CancelKeyDeletion",
          "kms:CreateAlias", "kms:DeleteAlias", "kms:ListAliases",
          "kms:TagResource", "kms:UntagResource", "kms:ListResourceTags",
          "kms:PutKeyPolicy", "kms:UpdateKeyDescription",
          "kms:EnableKey", "kms:DisableKey",
          "kms:GenerateDataKey", "kms:Decrypt", "kms:Encrypt"
        ]
        Resource = "*"
      },
      # SSM Parameter Store — write runtime config for the app pipeline to read
      {
        Sid    = "SSMParameterWrite"
        Effect = "Allow"
        Action = [
          "ssm:PutParameter", "ssm:GetParameter", "ssm:GetParameters",
          "ssm:DeleteParameter", "ssm:DescribeParameters",
          "ssm:AddTagsToResource", "ssm:ListTagsForResource",
          "ssm:GetParametersByPath"
        ]
        Resource = "arn:aws:ssm:*:${local.account_id}:parameter/camera-store/*"
      },
      # CloudWatch Logs — VPC Flow Logs
      {
        Sid    = "CloudWatchLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup", "logs:DeleteLogGroup",
          "logs:DescribeLogGroups", "logs:ListTagsLogGroup",
          "logs:TagLogGroup", "logs:UntagLogGroup",
          "logs:PutRetentionPolicy", "logs:DeleteRetentionPolicy",
          "logs:AssociateKmsKey", "logs:DisassociateKmsKey"
        ]
        Resource = "arn:aws:logs:*:${local.account_id}:log-group:/aws/*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "infra_provisioning" {
  role       = aws_iam_role.infra_provisioning.name
  policy_arn = aws_iam_policy.infra_provisioning.arn
}

# ─────────────────────────────────────────────────────────────────────────────
# ROLE 2: Application Deployment Role
#
# Used exclusively by the application build/deploy pipeline.
# CAN: upload artifacts to S3, trigger SSM Run Command on tagged EC2.
# CANNOT: create/modify/destroy any infrastructure, touch IAM, access state.
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_iam_role" "app_deployment" {
  name                 = "${var.name_prefix}-app-deployment"
  max_session_duration = 3600  # 1 hour — AWS minimum; sufficient for upload + deploy + health check

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "GitHubOIDCAppDeploy"
        Effect = "Allow"
        Principal = {
          Federated = aws_iam_openid_connect_provider.github.arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${local.oidc_host}:aud" = "sts.amazonaws.com"
            # Only the production GitHub Environment may assume this role.
            # PRs cannot deploy because they never run in the production environment.
            "${local.oidc_host}:sub" = "repo:${var.github_repository}:environment:production"
          }
        }
      }
    ]
  })

  tags = merge(var.tags, { Name = "${var.name_prefix}-app-deployment" })
}

resource "aws_iam_policy" "app_deployment" {
  name = "${var.name_prefix}-app-deployment-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # Upload artifacts to the designated prefix only — cannot read other prefixes.
      {
        Sid    = "S3ArtifactUpload"
        Effect = "Allow"
        Action = [
          "s3:PutObject",
          "s3:GetObject",           # Needed for checksum verification after upload
          "s3:AbortMultipartUpload"
        ]
        Resource = "arn:aws:s3:::${var.artifact_bucket_name}/artifacts/*"
      },
      {
        Sid      = "S3ArtifactList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::${var.artifact_bucket_name}"
        Condition = {
          StringLike = { "s3:prefix" = "artifacts/*" }
        }
      },
      # Use KMS to encrypt artifacts (bucket enforces SSE-KMS, so this is required).
      {
        Sid    = "KMSEncryptArtifact"
        Effect = "Allow"
        Action = ["kms:GenerateDataKey", "kms:Decrypt"]
        Resource = var.artifact_kms_key_arn
      },
      # SSM Run Command — can only target EC2 instances tagged with our app tag.
      # This prevents the deployment role from accidentally running commands on
      # unrelated infrastructure.
      {
        Sid    = "SSMSendCommand"
        Effect = "Allow"
        Action = ["ssm:SendCommand"]
        Resource = [
          "arn:aws:ssm:${local.region}::document/AWS-RunShellScript"
        ]
      },
      {
        Sid    = "SSMSendCommandTargetedEC2"
        Effect = "Allow"
        Action = ["ssm:SendCommand"]
        Resource = "arn:aws:ec2:${local.region}:${local.account_id}:instance/*"
        Condition = {
          StringEquals = {
            "ssm:resourceTag/Application" = var.app_name
            "ssm:resourceTag/Environment" = var.environment
          }
        }
      },
      # Monitor command execution status and retrieve output.
      {
        Sid    = "SSMCommandStatus"
        Effect = "Allow"
        Action = [
          "ssm:GetCommandInvocation",
          "ssm:ListCommandInvocations",
          "ssm:ListCommands"
        ]
        Resource = "*"
      },
      # SSM Describe — read-only, needed to verify instance is SSM-managed.
      {
        Sid    = "SSMDescribeInstances"
        Effect = "Allow"
        Action = ["ssm:DescribeInstanceInformation"]
        Resource = "*"
      },
      # Explicitly deny all infrastructure-modifying actions.
      # Belt-and-suspenders: even if the policy above is misconfigured, this Deny wins.
      {
        Sid    = "DenyInfrastructureChanges"
        Effect = "Deny"
        Action = [
          "ec2:RunInstances", "ec2:TerminateInstances",
          "ec2:CreateVpc", "ec2:DeleteVpc",
          "ec2:CreateSubnet", "ec2:DeleteSubnet",
          "ec2:CreateSecurityGroup", "ec2:DeleteSecurityGroup",
          "iam:*",
          "s3:CreateBucket", "s3:DeleteBucket",
          "kms:CreateKey", "kms:ScheduleKeyDeletion",
          "dynamodb:CreateTable", "dynamodb:DeleteTable",
          "cloudformation:*"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "app_deployment" {
  role       = aws_iam_role.app_deployment.name
  policy_arn = aws_iam_policy.app_deployment.arn
}

# ─────────────────────────────────────────────────────────────────────────────
# ROLE 3: EC2 Runtime Role
#
# Attached to EC2 through an instance profile.
# CAN: communicate with SSM Agent, download artifacts from S3, write logs.
# CANNOT: create resources, access other buckets, assume other roles.
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_iam_role" "ec2_runtime" {
  name = "${var.name_prefix}-ec2-runtime"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = merge(var.tags, { Name = "${var.name_prefix}-ec2-runtime" })
}

# AWS managed policy: minimum permissions for SSM Agent to function.
# Covers: SSM, SSMMessages, EC2Messages endpoints — nothing more.
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_runtime.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Additional app-specific permissions: S3 artifact download + KMS decrypt.
resource "aws_iam_policy" "ec2_runtime_app" {
  name = "${var.name_prefix}-ec2-runtime-app-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # Download application artifacts from S3.
      {
        Sid    = "S3ArtifactDownload"
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:HeadObject"]
        Resource = "arn:aws:s3:::${var.artifact_bucket_name}/artifacts/*"
      },
      # Decrypt artifacts (SSE-KMS enforced on bucket).
      {
        Sid    = "KMSDecryptArtifact"
        Effect = "Allow"
        Action = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = var.artifact_kms_key_arn
      },
      # Read runtime configuration from SSM Parameter Store.
      # Restricted to app-specific parameter path only.
      {
        Sid    = "SSMReadConfig"
        Effect = "Allow"
        Action = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
        Resource = "arn:aws:ssm:${local.region}:${local.account_id}:parameter/camera-store/*"
      },
      # Write application logs to CloudWatch.
      {
        Sid    = "CloudWatchLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "arn:aws:logs:${local.region}:${local.account_id}:log-group:/camera-store/*:*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ec2_runtime_app" {
  role       = aws_iam_role.ec2_runtime.name
  policy_arn = aws_iam_policy.ec2_runtime_app.arn
}

# Instance profile is what EC2 uses to reference the role.
resource "aws_iam_instance_profile" "ec2_app" {
  name = "${var.name_prefix}-ec2-instance-profile"
  role = aws_iam_role.ec2_runtime.name
  tags = var.tags
}
