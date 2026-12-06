output "app_url_http" {
  value = "http://${module.ingress.lb_public_ip}/"
}

output "app_url_https" {
  value = "https://${module.ingress.lb_public_ip}/ (self-signed)"
}

output "lb_public_ip" {
  value = module.ingress.lb_public_ip
}

output "waf_id" {
  value = module.ingress.waf_id
}

output "oke_cluster_id" {
  value = module.oke.cluster_id
}

output "oke_private_endpoint" {
  value = module.oke.private_endpoint
}

output "oke_node_image" {
  value = module.oke.node_image
}

output "private_lb_ip" {
  value = var.private_lb_ip
}

output "secret_ids" {
  value = {
    db_password       = oci_vault_secret.db_password.id
    django_secret_key = oci_vault_secret.django_secret_key.id
  }
}
