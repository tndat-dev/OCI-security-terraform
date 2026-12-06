variable "region" {
  type = string
}

variable "workload_key" {
  description = "Key workload-env trong output workload_landing của lz-core."
  type        = string
  default     = "aims-prod"
}

variable "workload_landing" {
  description = "Output workload_landing của lz-core (scripts/30-app-deploy.sh tự điền)."
  type = map(object({
    project_compartment_id  = string
    security_compartment_id = string
    vcn_id                  = string
    workers_subnet_id       = string
    app_lb_subnet_id        = string
    oke_api_subnet_id       = string
    workers_nsg_id          = string
    app_lb_nsg_id           = string
    oke_api_nsg_id          = string
    public_lb_subnet_id     = string
    public_lb_nsg_id        = string
    vault_id                = string
    master_key_id           = string
    log_group_id            = string
    topic_id                = string
    secret_name_prefix      = string
  }))
}

variable "ssh_public_key" {
  description = "Public key SSH cho worker node (opc, vào qua Bastion)."
  type        = string
}

variable "admin_cidrs" {
  description = "IP quản trị được vào /admin qua WAF."
  type        = list(string)
}

variable "waf_mode" {
  type    = string
  default = "BLOCK"
}

# ---- OKE ----
variable "kubernetes_version" {
  type    = string
  default = "v1.36.4"
}

variable "node_count" {
  type    = number
  default = 3
}

variable "node_ocpus" {
  type    = number
  default = 2
}

variable "node_memory_gbs" {
  type    = number
  default = 16
}

# ---- Ingress ----
variable "private_lb_ip" {
  description = "IP Private LB (ingress-nginx) trong subnet app-lb. null = Public LB chưa có backend."
  type        = string
  default     = null
}

variable "health_path" {
  description = "Đường dẫn health check của Public LB tới Private LB."
  type        = string
  default     = "/api/health/"
}
