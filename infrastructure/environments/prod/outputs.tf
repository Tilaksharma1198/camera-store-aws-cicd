output "vpc_id" {
  value = module.networking.vpc_id
}

output "ec2_instance_id" {
  description = "Set as EC2_INSTANCE_ID GitHub variable."
  value       = module.ec2.instance_id
}

output "ec2_public_ip" {
  value = module.ec2.instance_public_ip
}

output "artifact_bucket_name" {
  description = "Set as ARTIFACT_BUCKET_NAME GitHub variable."
  value       = module.storage.artifact_bucket_name
}

output "infra_role_arn" {
  description = "Set as INFRA_ROLE_ARN GitHub variable."
  value       = module.iam.infra_provisioning_role_arn
}

output "deploy_role_arn" {
  description = "Set as DEPLOY_ROLE_ARN GitHub variable."
  value       = module.iam.app_deployment_role_arn
}

output "app_log_group" {
  value = module.ec2.app_log_group
}

output "github_oidc_provider_arn" {
  value = module.iam.github_oidc_provider_arn
}
