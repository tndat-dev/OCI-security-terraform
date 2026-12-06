output "lb_id" {
  value = oci_load_balancer_load_balancer.this.id
}

output "lb_public_ip" {
  value = [for ip in oci_load_balancer_load_balancer.this.ip_address_details : ip.ip_address if ip.is_public][0]
}

output "waf_id" {
  value = try(oci_waf_web_app_firewall.this[0].id, null)
}
