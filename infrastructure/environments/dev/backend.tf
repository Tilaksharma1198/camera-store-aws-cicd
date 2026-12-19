terraform {
  # Partial backend configuration — values are passed at terraform init time
  # via -backend-config flags in the GitHub Actions pipeline.
  # See .github/workflows/infrastructure.yml and bootstrap.yml.
  backend "s3" {}
}
