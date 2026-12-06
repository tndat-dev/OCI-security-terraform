# Module security — các dịch vụ bảo mật/giám sát của Landing Zone
# (tương ứng add-on và "SEC - POSTURE" trong OCI Operating Entities LZ).
# Mỗi khối bật/tắt bằng biến enable_* để tái sử dụng cho case khác.
#
#   vault.tf          Vault (virtual private) + Master Encryption Key (HSM)
#   cloudguard.tf     Cloud Guard target + Security Zone (recipe tùy biến)
#   vss.tf            Vulnerability Scanning Service (host scan)
#   bastion.tf        OCI Bastion (truy cập quản trị không cần public IP)
#   logging.tf        Log group, VCN Flow Logs, Audit -> Object Storage (Service Connector)
#   notifications.tf  ONS topic + Events rules (IAM/Network/Cloud Guard)
#   budget.tf         Budget + alert rule

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci  = { source = "oracle/oci" }
    time = { source = "hashicorp/time" }
  }
}

data "oci_objectstorage_namespace" "this" {
  compartment_id = var.tenancy_id
}

locals {
  name = var.name_prefix
  ns   = data.oci_objectstorage_namespace.this.namespace
}
