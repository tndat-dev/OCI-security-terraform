output "instance_id" {
  value = module.vm.instance_id
}

output "private_ip" {
  value = module.vm.private_ip
}

output "host_scan_target_id" {
  value = oci_vulnerability_scanning_host_scan_target.this.id
}
