output "github_oidc_provider_arn" {
  value       = aws_iam_openid_connect_provider.github.arn
  description = "ARN of the GitHub OIDC identity provider."
}

output "infra_provisioning_role_arn" {
  value       = aws_iam_role.infra_provisioning.arn
  description = "ARN of the Infrastructure Provisioning IAM role. Set as INFRA_ROLE_ARN GitHub variable."
}

output "app_deployment_role_arn" {
  value       = aws_iam_role.app_deployment.arn
  description = "ARN of the Application Deployment IAM role. Set as DEPLOY_ROLE_ARN GitHub variable."
}

output "ec2_runtime_role_arn" {
  value       = aws_iam_role.ec2_runtime.arn
  description = "ARN of the EC2 Runtime IAM role."
}

output "ec2_instance_profile_name" {
  value       = aws_iam_instance_profile.ec2_app.name
  description = "EC2 instance profile name. Referenced by the EC2 module."
}

output "ec2_instance_profile_arn" {
  value       = aws_iam_instance_profile.ec2_app.arn
  description = "EC2 instance profile ARN."
}
