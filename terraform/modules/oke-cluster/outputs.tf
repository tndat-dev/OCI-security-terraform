output "cluster_id" {
  value = oci_containerengine_cluster.this.id
}

output "private_endpoint" {
  value = oci_containerengine_cluster.this.endpoints[0].private_endpoint
}

output "node_pool_id" {
  value = oci_containerengine_node_pool.this.id
}

output "node_image" {
  value = try(local.node_images[0].source_name, var.node_image_id)
}
