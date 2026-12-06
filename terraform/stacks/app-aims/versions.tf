# Stack app-aims: triển khai ứng dụng AIMS lên landing zone đã có (output của lz-core).
# Chạy bằng Terraform CLI; state lưu trong Object Storage (backend "oci", TF >= 1.12),
# cấu hình backend nằm ở backend.hcl do scripts/30-app-deploy.sh sinh ra.
terraform {
  required_version = ">= 1.12.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 6.0.0, < 10.0.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.0.0"
    }
  }
  backend "oci" {}
}

provider "oci" {
  region = var.region
}
