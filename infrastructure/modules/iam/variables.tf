variable "name_prefix" {
  description = "Prefix for all IAM resource names."
  type        = string
}

variable "github_repository" {
  description = "GitHub repository in 'owner/repo' format. Used to scope the OIDC trust policy."
  type        = string
  validation {
    condition     = can(regex("^[^/]+/[^/]+$", var.github_repository))
    error_message = "Must be in 'owner/repo' format, e.g. 'my-org/camera-store'."
  }
}

variable "artifact_bucket_name" {
  description = "Name of the S3 bucket used for application artifacts."
  type        = string
}

variable "artifact_kms_key_arn" {
  description = "ARN of the KMS key used to encrypt/decrypt artifacts in S3."
  type        = string
}

variable "app_name" {
  description = "Application name tag value used to scope SSM Run Command permissions."
  type        = string
  default     = "camera-store"
}

variable "environment" {
  description = "Deployment environment (dev|prod). Used in SSM condition."
  type        = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Must be 'dev' or 'prod'."
  }
}

variable "tags" {
  description = "Tags applied to all IAM resources."
  type        = map(string)
  default     = {}
}
