# Stack lz-core: Compartment + IAM + Network + Security của Landing Zone.
# Chạy được bằng Terraform CLI và OCI Resource Manager (ORM chỉ hỗ trợ tới TF 1.5.x
# => không dùng cú pháp mới hơn 1.5).
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 6.0.0, < 10.0.0"
    }
    time = {
      source  = "hashicorp/time"
      version = ">= 0.9.0"
    }
  }
}

# Local: dùng ~/.oci/config (profile qua biến môi trường OCI_CLI_PROFILE nếu cần).
# ORM: provider tự xác thực bằng principal của người chạy job.
provider "oci" {
  region = var.region
}
