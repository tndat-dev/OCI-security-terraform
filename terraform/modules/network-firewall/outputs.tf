output "firewall_ids" {
  value = { for k, f in oci_network_firewall_network_firewall.this : k => f.id }
}

output "firewall_ips" {
  value = { for k, f in oci_network_firewall_network_firewall.this : k => f.ipv4address }
}

output "policy_ids" {
  value = { for k, p in oci_network_firewall_network_firewall_policy.this : k => p.id }
}

output "log_ids" {
  value = { for k, l in oci_logging_log.this : k => l.id }
}
