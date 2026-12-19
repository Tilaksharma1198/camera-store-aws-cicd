output "instance_id" {
  value       = aws_instance.app.id
  description = "EC2 instance ID. Set as EC2_INSTANCE_ID GitHub variable."
}

output "instance_public_ip" {
  value       = aws_instance.app.public_ip
  description = "EC2 public IP address."
}

output "instance_public_dns" {
  value       = aws_instance.app.public_dns
  description = "EC2 public DNS hostname."
}

output "db_password_ssm_path" {
  value       = aws_ssm_parameter.db_password.name
  description = "SSM parameter path for the DB password."
  sensitive   = true
}

output "database_url_ssm_path" {
  value       = aws_ssm_parameter.database_url.name
  description = "SSM parameter path for DATABASE_URL."
  sensitive   = true
}

output "ebs_kms_key_arn" {
  value       = aws_kms_key.ebs.arn
  description = "KMS key ARN used to encrypt EBS volumes."
}

output "app_log_group" {
  value       = aws_cloudwatch_log_group.app.name
  description = "CloudWatch log group for application logs."
}
