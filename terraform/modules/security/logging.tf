# ---------------------------------------------------------------- Logging
resource "oci_logging_log_group" "this" {
  compartment_id = var.security_compartment_id
  display_name   = "lg-${local.name}-security"
  description    = "Log group tập trung của LZ (flow logs, LB, WAF...)"
  freeform_tags  = var.freeform_tags
}

# VCN Flow Logs cho từng subnet (truy vết lưu lượng, điều tra sự cố)
resource "oci_logging_log" "flow" {
  for_each           = var.flow_log_subnet_ids
  display_name       = "flowlog-${replace(each.key, ".", "-")}"
  log_group_id       = oci_logging_log_group.this.id
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = var.log_retention_days
  configuration {
    compartment_id = var.security_compartment_id
    source {
      category    = "all"
      resource    = each.value
      service     = "flowlogs"
      source_type = "OCISERVICE"
    }
  }
  freeform_tags = var.freeform_tags
}

# ---------------------------------------------------------------- Audit -> Object Storage
# Audit log mặc định chỉ giữ 365 ngày và nằm ở dịch vụ Audit. Service Connector
# đẩy liên tục audit của toàn bộ LZ vào bucket mã hóa bằng CMK để lưu trữ lâu dài.
resource "oci_objectstorage_bucket" "audit_archive" {
  count          = var.enable_audit_archive ? 1 : 0
  compartment_id = var.security_compartment_id
  namespace      = local.ns
  name           = "bkt-${local.name}-audit-archive"
  access_type    = "NoPublicAccess"
  versioning     = "Enabled"
  kms_key_id     = var.enable_vault ? oci_kms_key.mek[0].id : null
  freeform_tags  = var.freeform_tags
  depends_on     = [time_sleep.iam_propagation]
}

# CIS OCI 4.17: bật write-level logging cho bucket (ai ghi/xóa object audit)
resource "oci_logging_log" "audit_bucket_write" {
  count              = var.enable_audit_archive ? 1 : 0
  display_name       = "oslog-${local.name}-audit-archive-write"
  log_group_id       = oci_logging_log_group.this.id
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = var.log_retention_days
  configuration {
    compartment_id = var.security_compartment_id
    source {
      category    = "write"
      resource    = oci_objectstorage_bucket.audit_archive[0].name
      service     = "objectstorage"
      source_type = "OCISERVICE"
    }
  }
  freeform_tags = var.freeform_tags
}

resource "oci_identity_policy" "sch" {
  count          = var.enable_audit_archive ? 1 : 0
  compartment_id = var.policy_compartment_id
  name           = "pol-${local.name}-sch-audit"
  description    = "Cho phép Service Connector ghi audit log vào bucket lưu trữ"
  statements = [
    "Allow any-user to manage objects in compartment id ${var.security_compartment_id} where all {request.principal.type='serviceconnector', target.bucket.name='bkt-${local.name}-audit-archive', request.principal.compartment.id='${var.security_compartment_id}'}",
    "Allow any-user to read buckets in compartment id ${var.security_compartment_id} where all {request.principal.type='serviceconnector', request.principal.compartment.id='${var.security_compartment_id}'}",
  ]
  freeform_tags = var.freeform_tags
}

resource "oci_sch_service_connector" "audit" {
  count          = var.enable_audit_archive ? 1 : 0
  compartment_id = var.security_compartment_id
  display_name   = "sch-${local.name}-audit-to-os"
  description    = "Audit (bao gồm compartment con) -> Object Storage"
  source {
    kind = "logging"
    log_sources {
      compartment_id = var.lz_compartment_id
      log_group_id   = "_Audit_Include_Subcompartment"
    }
  }
  target {
    kind                       = "objectStorage"
    bucket                     = oci_objectstorage_bucket.audit_archive[0].name
    namespace                  = local.ns
    object_name_prefix         = "audit"
    batch_rollover_time_in_ms  = 420000
    batch_rollover_size_in_mbs = 100
  }
  freeform_tags = var.freeform_tags
  depends_on    = [time_sleep.iam_propagation]
}
