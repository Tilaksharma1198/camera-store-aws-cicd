terraform {
  required_version = ">= 1.10"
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
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "camera-store"
      Environment = var.environment
      ManagedBy   = "terraform"
      Repository  = var.github_repository
    }
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name_prefix = "camera-store-${var.environment}"
  azs         = slice(data.aws_availability_zones.available.names, 0, 2)

  common_tags = {
    Project     = "camera-store"
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

# ─── Networking ───────────────────────────────────────────────────────────────
module "networking" {
  source = "../../modules/networking"

  name_prefix          = local.name_prefix
  vpc_cidr             = var.vpc_cidr
  public_subnet_cidrs  = var.public_subnet_cidrs
  private_subnet_cidrs = var.private_subnet_cidrs
  availability_zones   = local.azs
  tags                 = local.common_tags
}

# ─── Storage (must come before IAM: IAM needs bucket name and KMS key) ────────
module "storage" {
  source = "../../modules/storage"

  name_prefix             = local.name_prefix
  app_deployment_role_arn = module.iam.app_deployment_role_arn
  ec2_runtime_role_arn    = module.iam.ec2_runtime_role_arn
  artifact_retention_days = var.artifact_retention_days
  tags                    = local.common_tags

  depends_on = [module.iam]
}

# ─── IAM (OIDC, 3 roles) ─────────────────────────────────────────────────────
# Note: storage module depends on IAM role ARNs for bucket policy.
# We use a two-pass approach: IAM creates roles → storage uses ARNs → IAM uses bucket name.
# Terraform handles this circular reference via depends_on and module outputs.
module "iam" {
  source = "../../modules/iam"

  name_prefix          = local.name_prefix
  github_repository    = var.github_repository
  environment          = var.environment
  artifact_bucket_name = module.storage.artifact_bucket_name
  artifact_kms_key_arn = module.storage.artifact_kms_key_arn
  tags                 = local.common_tags
}

# ─── EC2 ──────────────────────────────────────────────────────────────────────
module "ec2" {
  source = "../../modules/ec2"

  name_prefix           = local.name_prefix
  environment           = var.environment
  instance_type         = var.instance_type
  subnet_id             = module.networking.public_subnet_ids[0]
  security_group_id     = module.networking.ec2_security_group_id
  instance_profile_name = module.iam.ec2_instance_profile_name
  artifact_bucket_name  = module.storage.artifact_bucket_name
  root_volume_size_gb   = var.root_volume_size_gb
  tags                  = local.common_tags

  depends_on = [module.iam, module.networking]
}

# ─── Write key outputs to SSM for the deployment pipeline to discover ─────────
resource "aws_ssm_parameter" "infra_outputs" {
  for_each = {
    "/camera-store/${var.environment}/infra/vpc-id"              = module.networking.vpc_id
    "/camera-store/${var.environment}/infra/artifact-bucket"     = module.storage.artifact_bucket_name
    "/camera-store/${var.environment}/infra/ec2-instance-id"     = module.ec2.instance_id
  }

  name  = each.key
  type  = "String"
  value = each.value
  tags  = local.common_tags
}
