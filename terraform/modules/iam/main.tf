# Module iam — Group, Dynamic Group (Default identity domain) và Policy.
# Module không tự sinh statement: stack gọi truyền statement đã render sẵn
# (thường dùng "compartment id <ocid>" để không phụ thuộc đường dẫn tên).
# Group/Dynamic group là đối tượng cấp tenancy => luôn tạo ở root (tenancy_id)
# và PHẢI chạy ở home region (provider truyền vào nên là alias home).

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

resource "oci_identity_group" "this" {
  for_each       = var.groups
  compartment_id = var.tenancy_id
  name           = each.value.name
  description    = each.value.description
  freeform_tags  = var.freeform_tags
}

resource "oci_identity_dynamic_group" "this" {
  for_each       = var.dynamic_groups
  compartment_id = var.tenancy_id
  name           = each.value.name
  description    = each.value.description
  matching_rule  = each.value.matching_rule
  freeform_tags  = var.freeform_tags
}

resource "oci_identity_policy" "this" {
  for_each       = var.policies
  compartment_id = coalesce(each.value.compartment_id, var.default_policy_compartment_id)
  name           = each.value.name
  description    = each.value.description
  statements     = each.value.statements
  freeform_tags  = var.freeform_tags

  # Policy tham chiếu group/dynamic group theo tên => phải tạo group trước.
  depends_on = [oci_identity_group.this, oci_identity_dynamic_group.this]
}
