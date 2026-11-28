# Bucket, key and region are passed by scripts/up.sh (-backend-config)
terraform {
  backend "s3" {}
}
