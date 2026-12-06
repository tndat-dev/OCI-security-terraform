locals {
  created = merge(
    oci_identity_compartment.l1,
    oci_identity_compartment.l2,
    oci_identity_compartment.l3,
    oci_identity_compartment.l4,
  )
}

output "ids" {
  description = "Map key => OCID compartment."
  value       = { for k, c in local.created : k => c.id }
}

output "names" {
  description = "Map key => tên compartment."
  value       = { for k, c in local.created : k => c.name }
}
