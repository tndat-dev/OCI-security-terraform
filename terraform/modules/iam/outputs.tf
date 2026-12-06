output "group_names" {
  value = { for k, g in oci_identity_group.this : k => g.name }
}

output "group_ids" {
  value = { for k, g in oci_identity_group.this : k => g.id }
}

output "dynamic_group_names" {
  value = { for k, g in oci_identity_dynamic_group.this : k => g.name }
}

output "policy_ids" {
  value = { for k, p in oci_identity_policy.this : k => p.id }
}
