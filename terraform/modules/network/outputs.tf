output "vcn_ids" {
  value = { for k, v in oci_core_vcn.this : k => v.id }
}

output "subnet_ids" {
  description = "Key dạng <vcn>.<subnet>."
  value       = { for k, s in oci_core_subnet.this : k => s.id }
}

output "subnet_cidrs" {
  value = { for k, s in oci_core_subnet.this : k => s.cidr_block }
}

output "nsg_ids" {
  description = "Key dạng <vcn>.<nsg>."
  value       = { for k, n in oci_core_network_security_group.this : k => n.id }
}

output "route_table_ids" {
  value = { for k, r in oci_core_route_table.this : k => r.id }
}

output "drg_id" {
  value = try(oci_core_drg.this[0].id, null)
}

output "drg_attachment_ids" {
  value = { for k, a in oci_core_drg_attachment.this : k => a.id }
}

output "nat_gateway_ids" {
  value = { for k, g in oci_core_nat_gateway.this : k => g.id }
}
