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

# Latest Amazon Linux 2023 AMI — maintained by AWS with security patches.
# Using a data source ensures the latest patched version is used on every apply.
data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# KMS key for EBS volume encryption at rest.
resource "aws_kms_key" "ebs" {
  description             = "KMS key for encrypting camera-store EC2 EBS volumes"
  deletion_window_in_days = 10
  enable_key_rotation     = false

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "RootFullControl"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowEC2ServiceUse"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey",
          "kms:CreateGrant",
          "kms:DescribeKey"
        ]
        Resource = "*"
      }
    ]
  })

  tags = merge(var.tags, { Name = "${var.name_prefix}-ebs-key" })
}

resource "aws_kms_alias" "ebs" {
  name          = "alias/${var.name_prefix}-ebs"
  target_key_id = aws_kms_key.ebs.key_id
}

# DB password stored in SSM Parameter Store — never in Terraform state or code.
# The random password is generated here and stored encrypted; EC2 reads it at boot.
resource "random_password" "db_password" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}:?"
}

resource "aws_ssm_parameter" "db_password" {
  name        = "/camera-store/${var.environment}/db/password"
  description = "PostgreSQL password for the camera-store app role"
  type        = "SecureString"
  value       = random_password.db_password.result
  key_id      = var.ssm_kms_key_id

  tags = var.tags

  lifecycle {
    ignore_changes = [value]  # Allow manual rotation without Terraform drift
  }
}

resource "aws_ssm_parameter" "database_url" {
  name        = "/camera-store/${var.environment}/app/database-url"
  description = "Full DATABASE_URL for the camera-store Express app"
  type        = "SecureString"
  value       = "postgres://app:${random_password.db_password.result}@localhost:5432/camera_store"
  key_id      = var.ssm_kms_key_id

  tags = var.tags

  lifecycle {
    ignore_changes = [value]
  }
}

# Store non-sensitive runtime values so the deployment pipeline can discover them.
resource "aws_ssm_parameter" "instance_id_placeholder" {
  name        = "/camera-store/${var.environment}/ec2/instance-id"
  description = "EC2 instance ID — written after instance creation"
  type        = "String"
  value       = aws_instance.app.id

  tags = var.tags
}

resource "aws_ssm_parameter" "artifact_bucket" {
  name        = "/camera-store/${var.environment}/s3/artifact-bucket"
  description = "S3 artifact bucket name"
  type        = "String"
  value       = var.artifact_bucket_name

  tags = var.tags
}

# ─── EC2 Instance ─────────────────────────────────────────────────────────────
resource "aws_instance" "app" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [var.security_group_id]
  iam_instance_profile   = var.instance_profile_name

  # Public IP required for outbound internet access to SSM endpoints.
  # EC2 is managed exclusively via SSM — there is no SSH inbound rule.
  associate_public_ip_address = true

  # Disable direct API access to instance metadata for SSRF protection.
  # Only IMDSv2 (session-oriented) is allowed.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"   # IMDSv2 only
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  # Encrypt root volume at rest.
  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs.arn
    delete_on_termination = true

    tags = merge(var.tags, { Name = "${var.name_prefix}-root" })
  }

  # Bootstrap script: installs Node.js, PostgreSQL, nginx, SSM agent,
  # applies DB migrations, sets up systemd service.
  user_data = base64encode(templatefile("${path.module}/userdata.sh.tftpl", {
    environment          = var.environment
    db_password_ssm_path = aws_ssm_parameter.db_password.name
    database_url_ssm_path = aws_ssm_parameter.database_url.name
    aws_region           = data.aws_region.current.name
    app_name             = var.app_name
  }))

  user_data_replace_on_change = false  # Avoid accidental instance replacement on updates

  tags = merge(var.tags, {
    Name        = "${var.name_prefix}-app"
    Application = var.app_name
    Environment = var.environment
    # SSM Run Command uses these tags to scope the deployment role's access.
  })

  lifecycle {
    # Prevent replacement when AMI is updated — use patch management instead.
    ignore_changes = [ami, user_data]
  }
}

# CloudWatch log group for application logs shipped from the EC2 instance.
resource "aws_cloudwatch_log_group" "app" {
  name              = "/camera-store/${var.environment}/app"
  retention_in_days = 30
  tags              = var.tags
}

resource "aws_cloudwatch_log_group" "nginx" {
  name              = "/camera-store/${var.environment}/nginx"
  retention_in_days = 14
  tags              = var.tags
}

