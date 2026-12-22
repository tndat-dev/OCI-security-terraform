output "compartments" {
  value = merge(
    { "tndat-lz-cmp" = oci_identity_compartment.root.id },
    { for k, c in oci_identity_compartment.child : c.name => c.id }
  )
}

output "security_zone_id" {
  value = oci_cloud_guard_security_zone.demo.id
}

output "cloud_guard_target_id" {
  value = oci_cloud_guard_target.demo.id
}

output "buckets" {
  value = {
    in_zone   = oci_objectstorage_bucket.sz.name
    misconfig = oci_objectstorage_bucket.cg.name
  }
}

output "topic_id" {
  value = oci_ons_notification_topic.demo.id
}

output "vm" {
  value = {
    id              = module.vm.instance_id
    osmh_profile_id = local.osmh_profile_id
  }
}
