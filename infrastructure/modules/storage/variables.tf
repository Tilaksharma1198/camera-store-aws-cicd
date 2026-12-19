variable "name_prefix" {
  type = string
}

variable "app_deployment_role_arn" {
  description = "ARN of the app deployment IAM role that may upload artifacts."
  type        = string
}

variable "ec2_runtime_role_arn" {
  description = "ARN of the EC2 runtime IAM role that may download artifacts."
  type        = string
}

variable "artifact_retention_days" {
  description = "Number of days before artifacts are automatically deleted."
  type        = number
  default     = 90
}

variable "tags" {
  type    = map(string)
  default = {}
}
