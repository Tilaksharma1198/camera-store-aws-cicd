output "state_bucket_name" {
  description = "S3 bucket name for Terraform state. Use in backend.tf of each environment."
  value       = aws_s3_bucket.terraform_state.id
}

output "state_bucket_arn" {
  description = "ARN of the Terraform state S3 bucket."
  value       = aws_s3_bucket.terraform_state.arn
}

output "lock_table_name" {
  description = "DynamoDB table name for state locking."
  value       = aws_dynamodb_table.terraform_lock.id
}

output "kms_key_arn" {
  description = "KMS key ARN used to encrypt state files."
  value       = aws_kms_key.terraform_state.arn
}

output "aws_region" {
  description = "AWS region."
  value       = var.aws_region
}

output "backend_config_snippet" {
  description = "Copy this into infrastructure/environments/*/backend.tf"
  value = <<-EOT
    terraform {
      backend "s3" {
        bucket         = "${aws_s3_bucket.terraform_state.id}"
        key            = "camera-store/ENVIRONMENT/terraform.tfstate"
        region         = "${var.aws_region}"
        encrypt        = true
        kms_key_id     = "${aws_kms_key.terraform_state.arn}"
        dynamodb_table = "${aws_dynamodb_table.terraform_lock.id}"
      }
    }
  EOT
}
