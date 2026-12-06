locals {
  w    = var.workload_landing[var.workload_key]
  name = var.workload_key
  tags = { workload = var.workload_key, "managed-by" = "terraform", app = "aims" }
}

# ------------------------------------------------------------------ Secrets (OCI Vault)
# Vault tự sinh giá trị (enable_auto_generation) => mật khẩu KHÔNG đi qua Terraform
# và không nằm trong state. scripts/31-aims-k8s.sh đọc secret bundle (quyền của admin
# workload, policy chỉ cho secret có tiền tố "<workload>-") rồi tạo Kubernetes Secret.
resource "oci_vault_secret" "db_password" {
  compartment_id         = local.w.security_compartment_id
  vault_id               = local.w.vault_id
  key_id                 = local.w.master_key_id
  secret_name            = "${local.w.secret_name_prefix}db-password"
  description            = "PostgreSQL password cho ${local.name}"
  enable_auto_generation = true
  secret_generation_context {
    generation_type     = "PASSPHRASE"
    generation_template = "DBAAS_DEFAULT_PASSWORD"
    passphrase_length   = 24
  }
  freeform_tags = local.tags
}

resource "oci_vault_secret" "django_secret_key" {
  compartment_id         = local.w.security_compartment_id
  vault_id               = local.w.vault_id
  key_id                 = local.w.master_key_id
  secret_name            = "${local.w.secret_name_prefix}django-secret-key"
  description            = "DJANGO_SECRET_KEY cho ${local.name}"
  enable_auto_generation = true
  secret_generation_context {
    generation_type     = "BYTES"
    generation_template = "BYTES_512"
  }
  freeform_tags = local.tags
}

# ------------------------------------------------------------------ OKE (spoke)
module "oke" {
  source = "../../modules/oke-cluster"

  name               = local.name
  compartment_id     = local.w.project_compartment_id
  vcn_id             = local.w.vcn_id
  kubernetes_version = var.kubernetes_version
  kms_key_id         = local.w.master_key_id

  api_subnet_id    = local.w.oke_api_subnet_id
  api_nsg_ids      = [local.w.oke_api_nsg_id]
  worker_subnet_id = local.w.workers_subnet_id
  worker_nsg_ids   = [local.w.workers_nsg_id]
  lb_subnet_id     = local.w.app_lb_subnet_id

  node_count      = var.node_count
  node_shape      = "VM.Standard.E4.Flex" # image AIMS chỉ có amd64
  node_ocpus      = var.node_ocpus
  node_memory_gbs = var.node_memory_gbs
  ssh_public_key  = var.ssh_public_key

  alarm_topic_id = local.w.topic_id
  freeform_tags  = local.tags
}

# ------------------------------------------------------------------ Public ingress (hub)
# Internet -> (FW-DMZ) -> Public LB + WAF (hub) -> (FW-INT) -> Private LB (spoke app-lb,
# do OKE tạo cho ingress-nginx) -> NodePort -> pod. IP Private LB do scripts/31-aims-k8s.sh
# ghi vào private-lb.auto.tfvars.json sau khi cài ingress-nginx (triển khai 2 pha).
module "ingress" {
  source = "../../modules/public-ingress"

  name           = local.name
  compartment_id = local.w.project_compartment_id
  lb_subnet_id   = local.w.public_lb_subnet_id
  lb_nsg_ids     = [local.w.public_lb_nsg_id]
  backends       = var.private_lb_ip == null ? [] : [{ ip = var.private_lb_ip, port = 80 }]
  backend_port   = 80
  health_path    = var.health_path

  waf = {
    mode        = var.waf_mode
    admin_paths = ["/admin"]
    admin_cidrs = var.admin_cidrs
  }

  log_group_id   = local.w.log_group_id
  alarm_topic_id = local.w.topic_id
  freeform_tags  = local.tags
}
