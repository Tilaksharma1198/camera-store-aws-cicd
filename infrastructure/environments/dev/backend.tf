terraform {
  backend "s3" {
    # Fill in values from `terraform output` in infrastructure/backend/
    bucket         = "REPLACE_WITH_STATE_BUCKET_NAME"
    key            = "camera-store/dev/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    kms_key_id     = "REPLACE_WITH_KMS_KEY_ARN"
    dynamodb_table = "camera-store-tfstate-lock"
  }
}
