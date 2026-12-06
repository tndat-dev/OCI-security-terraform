# Module compartments — tạo cây compartment tối đa 4 cấp từ một map phẳng.
# Mỗi phần tử khai báo parent_key (null = gắn thẳng vào var.parent_id).
# Terraform không cho for_each tự tham chiếu nên tách thành 4 resource theo cấp.

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

locals {
  all = var.compartments

  l1 = { for k, v in local.all : k => v if v.parent_key == null }
  l2 = { for k, v in local.all : k => v if v.parent_key != null && contains(keys(local.l1), coalesce(v.parent_key, "#")) }
  l3 = { for k, v in local.all : k => v if v.parent_key != null && contains(keys(local.l2), coalesce(v.parent_key, "#")) }
  l4 = { for k, v in local.all : k => v if v.parent_key != null && contains(keys(local.l3), coalesce(v.parent_key, "#")) }

  placed = length(local.l1) + length(local.l2) + length(local.l3) + length(local.l4)
}

resource "oci_identity_compartment" "l1" {
  for_each       = local.l1
  compartment_id = var.parent_id
  name           = each.value.name
  description    = each.value.description
  enable_delete  = var.enable_delete
  freeform_tags  = merge(var.freeform_tags, each.value.freeform_tags)
}

resource "oci_identity_compartment" "l2" {
  for_each       = local.l2
  compartment_id = oci_identity_compartment.l1[each.value.parent_key].id
  name           = each.value.name
  description    = each.value.description
  enable_delete  = var.enable_delete
  freeform_tags  = merge(var.freeform_tags, each.value.freeform_tags)
}

resource "oci_identity_compartment" "l3" {
  for_each       = local.l3
  compartment_id = oci_identity_compartment.l2[each.value.parent_key].id
  name           = each.value.name
  description    = each.value.description
  enable_delete  = var.enable_delete
  freeform_tags  = merge(var.freeform_tags, each.value.freeform_tags)
}

resource "oci_identity_compartment" "l4" {
  for_each       = local.l4
  compartment_id = oci_identity_compartment.l3[each.value.parent_key].id
  name           = each.value.name
  description    = each.value.description
  enable_delete  = var.enable_delete
  freeform_tags  = merge(var.freeform_tags, each.value.freeform_tags)
}

# Chặn cấu hình sai (parent_key không tồn tại hoặc sâu hơn 4 cấp) ngay lúc plan.
resource "terraform_data" "check" {
  lifecycle {
    precondition {
      condition     = local.placed == length(local.all)
      error_message = "Có compartment có parent_key không hợp lệ hoặc cây sâu hơn 4 cấp."
    }
  }
}
