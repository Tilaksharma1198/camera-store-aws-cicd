output "artifact_bucket_name" {
  value       = aws_s3_bucket.artifacts.id
  description = "S3 bucket name for application artifacts. Set as ARTIFACT_BUCKET_NAME GitHub variable."
}

output "artifact_bucket_arn" {
  value       = aws_s3_bucket.artifacts.arn
  description = "S3 artifact bucket ARN."
}

output "artifact_kms_key_arn" {
  value       = aws_kms_key.artifacts.arn
  description = "KMS key ARN for artifact encryption."
}

output "artifact_kms_key_id" {
  value       = aws_kms_key.artifacts.key_id
  description = "KMS key ID for artifact encryption."
}
