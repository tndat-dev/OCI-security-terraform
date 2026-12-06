output "vault_id" {
  value = try(oci_kms_vault.this[0].id, null)
}

output "vault_management_endpoint" {
  value = try(oci_kms_vault.this[0].management_endpoint, null)
}

output "master_key_id" {
  value = try(oci_kms_key.mek[0].id, null)
}

output "cloud_guard_target_id" {
  value = try(oci_cloud_guard_target.lz[0].id, null)
}

output "security_zone_ids" {
  value = { for k, z in oci_cloud_guard_security_zone.this : k => z.id }
}

output "bastion_id" {
  value = try(oci_bastion_bastion.this[0].id, null)
}

output "log_group_id" {
  value = oci_logging_log_group.this.id
}

output "security_topic_id" {
  value = oci_ons_notification_topic.security.id
}

output "audit_archive_bucket" {
  value = try(oci_objectstorage_bucket.audit_archive[0].name, null)
}

output "vss_recipe_id" {
  value = try(oci_vulnerability_scanning_host_scan_recipe.this[0].id, null)
}
