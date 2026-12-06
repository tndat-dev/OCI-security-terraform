# ---------------------------------------------------------------- OCI Vault / KMS
resource "oci_kms_vault" "this" {
  count          = var.enable_vault ? 1 : 0
  compartment_id = var.security_compartment_id
  display_name   = "vault-${local.name}"
  vault_type     = "DEFAULT" # virtual private vault dùng chung partition HSM (không tốn phí vault)
  freeform_tags  = var.freeform_tags
}

# Endpoint quản trị của vault mới cần thời gian để DNS lan truyền
# (nếu không: "lookup <id>-management.kms...: no such host")
resource "time_sleep" "vault_dns" {
  count           = var.enable_vault ? 1 : 0
  create_duration = "90s"
  depends_on      = [oci_kms_vault.this]
}

# Master Encryption Key (AES-256, lưu trong HSM)
resource "oci_kms_key" "mek" {
  count               = var.enable_vault ? 1 : 0
  depends_on          = [time_sleep.vault_dns]
  compartment_id      = var.security_compartment_id
  display_name        = "key-${local.name}-mek"
  management_endpoint = oci_kms_vault.this[0].management_endpoint
  protection_mode     = "HSM"
  key_shape {
    algorithm = "AES"
    length    = 32
  }
  freeform_tags = var.freeform_tags
}

# Object Storage cần quyền dùng key để mã hóa bucket bằng CMK (customer-managed key)
resource "oci_identity_policy" "kms_services" {
  count          = var.enable_vault ? 1 : 0
  compartment_id = var.policy_compartment_id
  name           = "pol-${local.name}-kms-services"
  description    = "Cho phép dịch vụ OCI dùng Master Encryption Key của LZ"
  statements = [
    "Allow service objectstorage-${var.region} to use keys in compartment id ${var.security_compartment_id}",
    "Allow service blockstorage to use keys in compartment id ${var.security_compartment_id}",
  ]
  freeform_tags = var.freeform_tags
}

# IAM có độ trễ lan truyền: chờ trước khi tạo tài nguyên dùng CMK
resource "time_sleep" "iam_propagation" {
  create_duration = "45s"
  depends_on      = [oci_identity_policy.kms_services, oci_identity_policy.sch, oci_identity_policy.vss]
}
