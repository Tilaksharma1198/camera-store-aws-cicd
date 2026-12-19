# Terraform Backend Bootstrap
#
# PURPOSE: Creates the S3 bucket and DynamoDB table used as the remote backend
# for all other Terraform configurations. Must be applied ONCE with local state
# before any other environment configuration can run.
#
# USAGE:
#   cd infrastructure/backend
#   terraform init      # local backend only
#   terraform apply
#   # Then configure backend.tf in each environment with the output values.
#
# IMPORTANT: After this apply, migrate the backend state itself to S3:
#   terraform init -migrate-state   # (after adding the backend block below)
# Or keep backend state local and check it in (small, no sensitive values).

terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
  # Backend state for this config lives locally (bootstrap chicken-and-egg).
  # Do not add an S3 backend block here.
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "camera-store"
      ManagedBy   = "terraform"
      Component   = "backend-bootstrap"
    }
  }
}

# Random suffix ensures globally unique bucket name without hardcoding.
resource "random_id" "suffix" {
  byte_length = 4
}

locals {
  bucket_name = "camera-store-tfstate-${random_id.suffix.hex}"
  table_name  = "camera-store-tfstate-lock-${random_id.suffix.hex}"
}

# ─── KMS key for encrypting Terraform state ───────────────────────────────────
# State files can contain sensitive data (passwords, keys from resources).
# A dedicated CMK gives full audit trail and rotation control.
resource "aws_kms_key" "terraform_state" {
  description             = "KMS key for encrypting camera-store Terraform state"
  deletion_window_in_days = 10
  enable_key_rotation     = false

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "RootAccountFullControl"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      }
    ]
  })

  tags = {
    Name = "camera-store-tfstate-key"
  }
}

resource "aws_kms_alias" "terraform_state" {
  name          = "alias/camera-store-tfstate-${random_id.suffix.hex}"
  target_key_id = aws_kms_key.terraform_state.key_id
}

# ─── S3 bucket for Terraform state ───────────────────────────────────────────
resource "aws_s3_bucket" "terraform_state" {
  bucket = local.bucket_name

  # Prevent accidental destruction of state.
  # Remove this only when decommissioning the entire project.
  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name    = local.bucket_name
    Purpose = "terraform-state"
  }
}

resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.terraform_state.arn
    }
    bucket_key_enabled = true  # Reduces KMS API calls and cost
  }
}

# Block all public access — state files must never be publicly readable.
resource "aws_s3_bucket_public_access_block" "terraform_state" {
  bucket                  = aws_s3_bucket.terraform_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Enforce TLS-only access — reject any HTTP requests.
resource "aws_s3_bucket_policy" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyNonTLS"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          "${aws_s3_bucket.terraform_state.arn}",
          "${aws_s3_bucket.terraform_state.arn}/*"
        ]
        Condition = {
          Bool = { "aws:SecureTransport" = "false" }
        }
      },
      {
        Sid       = "DenyNonEncryptedPut"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.terraform_state.arn}/*"
        Condition = {
          StringNotEquals = {
            "s3:x-amz-server-side-encryption" = "aws:kms"
          }
        }
      }
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.terraform_state]
}

# MFA Delete cannot be enabled via Terraform (requires root credentials).
# After bootstrapping: manually enable via AWS CLI as root:
#   aws s3api put-bucket-versioning \
#     --bucket BUCKET_NAME \
#     --versioning-configuration Status=Enabled,MFADelete=Enabled \
#     --mfa "arn:aws:iam::ACCOUNT:mfa/root-account-mfa TOTP_CODE"

# ─── DynamoDB table for state locking ─────────────────────────────────────────
# Prevents concurrent Terraform runs from corrupting state.
resource "aws_dynamodb_table" "terraform_lock" {
  name         = local.table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.terraform_state.arn
  }

  point_in_time_recovery {
    enabled = true
  }

  tags = {
    Name    = local.table_name
    Purpose = "terraform-state-lock"
  }
}

data "aws_caller_identity" "current" {}
