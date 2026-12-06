variable "name" {
  description = "Tên ngắn của workload, vd aims-prod."
  type        = string
}

variable "compartment_id" {
  description = "Compartment project chứa cluster và node."
  type        = string
}

variable "vcn_id" {
  type = string
}

variable "kubernetes_version" {
  type    = string
  default = "v1.36.4"
}

variable "cluster_type" {
  description = "BASIC_CLUSTER (control plane miễn phí) | ENHANCED_CLUSTER (SLA, add-on, workload identity)."
  type        = string
  default     = "BASIC_CLUSTER"
}

variable "kms_key_id" {
  description = "CMK mã hóa Kubernetes secret và boot volume node (null = Oracle-managed)."
  type        = string
  default     = null
}

# ---- Network ----
variable "api_subnet_id" {
  type = string
}

variable "api_nsg_ids" {
  type    = list(string)
  default = []
}

variable "worker_subnet_id" {
  type = string
}

variable "worker_nsg_ids" {
  type    = list(string)
  default = []
}

variable "lb_subnet_id" {
  description = "Subnet cho Service type=LoadBalancer (Private LB)."
  type        = string
}

variable "pods_cidr" {
  type    = string
  default = "10.244.0.0/16"
}

variable "services_cidr" {
  type    = string
  default = "10.96.0.0/16"
}

# ---- Node pool ----
variable "node_count" {
  type    = number
  default = 3
}

variable "node_shape" {
  type    = string
  default = "VM.Standard.E4.Flex"
}

variable "node_ocpus" {
  type    = number
  default = 2
}

variable "node_memory_gbs" {
  type    = number
  default = 16
}

variable "node_boot_volume_gbs" {
  type    = number
  default = 50
}

variable "node_os_version" {
  type    = string
  default = "9.8"
}

variable "node_image_id" {
  description = "Ghi đè image node (mặc định: image OKE mới nhất đúng phiên bản)."
  type        = string
  default     = null
}

variable "ssh_public_key" {
  type    = string
  default = null
}

# ---- Observability ----
variable "alarm_topic_id" {
  type    = string
  default = null
}

variable "freeform_tags" {
  type    = map(string)
  default = {}
}
