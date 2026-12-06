# ---------------------------------------------------------------- Notifications + Events
resource "oci_ons_notification_topic" "security" {
  compartment_id = var.security_compartment_id
  name           = "topic-${local.name}-security"
  description    = "Cảnh báo bảo mật của Landing Zone"
  freeform_tags  = var.freeform_tags
}

resource "oci_ons_subscription" "email" {
  for_each       = toset(var.notification_emails)
  compartment_id = var.security_compartment_id
  topic_id       = oci_ons_notification_topic.security.id
  protocol       = "EMAIL"
  endpoint       = each.value
}

locals {
  default_event_rules = {
    iam-changes = {
      description = "Thay đổi IAM policy/compartment trong LZ"
      event_types = [
        "com.oraclecloud.identitycontrolplane.createpolicy",
        "com.oraclecloud.identitycontrolplane.updatepolicy",
        "com.oraclecloud.identitycontrolplane.deletepolicy",
        "com.oraclecloud.identitycontrolplane.createcompartment",
        "com.oraclecloud.identitycontrolplane.updatecompartment",
        "com.oraclecloud.identitycontrolplane.deletecompartment",
      ]
    }
    network-changes = {
      description = "Thay đổi gateway/route/security list/NSG trong LZ"
      event_types = [
        "com.oraclecloud.virtualnetwork.createinternetgateway",
        "com.oraclecloud.virtualnetwork.deleteinternetgateway",
        "com.oraclecloud.virtualnetwork.updateroutetable",
        "com.oraclecloud.virtualnetwork.updatesecuritylist",
        "com.oraclecloud.virtualnetwork.updatenetworksecuritygroupsecurityrules",
        "com.oraclecloud.virtualnetwork.addnetworksecuritygroupsecurityrules",
        "com.oraclecloud.virtualnetwork.removenetworksecuritygroupsecurityrules",
        "com.oraclecloud.virtualnetwork.createdrgattachment",
        "com.oraclecloud.virtualnetwork.deletedrgattachment",
      ]
    }
    cloudguard-problems = {
      description = "Cloud Guard phát hiện / xử lý problem"
      event_types = [
        "com.oraclecloud.cloudguard.problemdetected",
        "com.oraclecloud.cloudguard.problemthresholdreached",
        "com.oraclecloud.cloudguard.problemremediated",
      ]
    }
    vault-key-changes = {
      description = "Key bị disable/xóa (nguy cơ mất dữ liệu mã hóa)"
      event_types = [
        "com.oraclecloud.kms.disablekey",
        "com.oraclecloud.kms.schedulekeydeletion",
        "com.oraclecloud.kms.schedulevaultdeletion",
      ]
    }
  }
}

resource "oci_events_rule" "this" {
  for_each       = var.enable_event_rules ? local.default_event_rules : {}
  compartment_id = var.lz_compartment_id # rule áp dụng cho compartment này và mọi compartment con
  display_name   = "evt-${local.name}-${each.key}"
  description    = each.value.description
  is_enabled     = true
  condition      = jsonencode({ eventType = each.value.event_types })
  actions {
    actions {
      action_type = "ONS"
      is_enabled  = true
      topic_id    = oci_ons_notification_topic.security.id
    }
  }
  freeform_tags = var.freeform_tags
}
