# ---------------------------------------------------------------- Cloud Guard
# Cloud Guard phải được bật sẵn ở tenancy (reporting region). Module chỉ tạo
# target cho compartment LZ và gắn các recipe do Oracle quản lý.

data "oci_cloud_guard_detector_recipes" "oracle" {
  count          = var.enable_cloud_guard_target ? 1 : 0
  compartment_id = var.tenancy_id
}

data "oci_cloud_guard_responder_recipes" "oracle" {
  count          = var.enable_cloud_guard_target ? 1 : 0
  compartment_id = var.tenancy_id
}

locals {
  cg_detector_ids = var.enable_cloud_guard_target ? [
    for r in data.oci_cloud_guard_detector_recipes.oracle[0].detector_recipe_collection[0].items :
    r.id if r.owner == "ORACLE" && contains(var.cloud_guard_detector_recipe_names, r.display_name)
  ] : []
  cg_responder_ids = var.enable_cloud_guard_target ? [
    for r in data.oci_cloud_guard_responder_recipes.oracle[0].responder_recipe_collection[0].items :
    r.id if r.owner == "ORACLE"
  ] : []
}

resource "oci_cloud_guard_target" "lz" {
  count                = var.enable_cloud_guard_target ? 1 : 0
  compartment_id       = var.lz_compartment_id
  display_name         = "cg-target-${local.name}"
  target_resource_id   = var.lz_compartment_id
  target_resource_type = "COMPARTMENT"

  dynamic "target_detector_recipes" {
    for_each = toset(local.cg_detector_ids)
    content {
      detector_recipe_id = target_detector_recipes.value
    }
  }
  dynamic "target_responder_recipes" {
    for_each = toset(local.cg_responder_ids)
    content {
      responder_recipe_id = target_responder_recipes.value
    }
  }
  freeform_tags = var.freeform_tags

  lifecycle {
    precondition {
      condition     = length(local.cg_detector_ids) == length(var.cloud_guard_detector_recipe_names)
      error_message = "Không tìm thấy đủ detector recipe Oracle-managed theo tên đã khai báo."
    }
  }
}

# ---------------------------------------------------------------- Security Zones
data "oci_cloud_guard_security_policies" "all" {
  count          = length(var.security_zones) > 0 ? 1 : 0
  compartment_id = var.tenancy_id
}

locals {
  sz_policy_by_name = length(var.security_zones) > 0 ? {
    for p in data.oci_cloud_guard_security_policies.all[0].security_policy_collection[0].items : p.friendly_name => p.id
  } : {}
}

resource "oci_cloud_guard_security_recipe" "this" {
  for_each          = var.security_zones
  compartment_id    = var.security_compartment_id
  display_name      = "szr-${local.name}-${each.key}"
  description       = "Security zone recipe tùy biến cho ${each.key}"
  security_policies = [for n in each.value.policy_names : local.sz_policy_by_name[n]]
  freeform_tags     = var.freeform_tags
}

resource "oci_cloud_guard_security_zone" "this" {
  for_each                = var.security_zones
  compartment_id          = each.value.compartment_id
  display_name            = "sz-${local.name}-${each.key}"
  security_zone_recipe_id = oci_cloud_guard_security_recipe.this[each.key].id
  freeform_tags           = var.freeform_tags
}
