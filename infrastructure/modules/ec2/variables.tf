variable "name_prefix" { type = string }
variable "environment" { type = string }
variable "app_name" {
  type    = string
  default = "camera-store"
}

variable "instance_type" {
  description = "EC2 instance type."
  type        = string
  default     = "t3.small"
}

variable "subnet_id" {
  description = "Public subnet ID where EC2 will be launched."
  type        = string
}

variable "security_group_id" {
  description = "Security group ID for the EC2 instance."
  type        = string
}

variable "instance_profile_name" {
  description = "IAM instance profile name to attach to EC2."
  type        = string
}

variable "artifact_bucket_name" {
  description = "S3 artifact bucket name (stored in SSM for reference)."
  type        = string
}

variable "root_volume_size_gb" {
  description = "Size of the EC2 root EBS volume in GB."
  type        = number
  default     = 20
}

variable "ssm_kms_key_id" {
  description = "KMS key ID for encrypting SSM SecureString parameters."
  type        = string
  default     = "alias/aws/ssm"
}

variable "tags" {
  type    = map(string)
  default = {}
}
