variable "name" {
  description = "Tên ngắn của workload, vd aims-prod."
  type        = string
}

variable "compartment_id" {
  description = "Compartment project chứa VM, LB, WAF."
  type        = string
}

# ---- Compute ----
variable "subnet_id" {
  type = string
}

variable "nsg_ids" {
  type    = list(string)
  default = []
}

variable "shape" {
  type    = string
  default = "VM.Standard.E4.Flex"
}

variable "ocpus" {
  type    = number
  default = 1
}

variable "memory_gbs" {
  type    = number
  default = 8
}

variable "ubuntu_version" {
  type    = string
  default = "24.04"
}

variable "image_id" {
  description = "Ghi đè image (mặc định: Ubuntu mới nhất cho shape)."
  type        = string
  default     = null
}

variable "boot_volume_gbs" {
  type    = number
  default = 50
}

variable "boot_volume_kms_key_id" {
  description = "Master key để mã hóa boot volume (null = Oracle-managed key)."
  type        = string
  default     = null
}

variable "ssh_public_key" {
  type = string
}

variable "user_data" {
  description = "Nội dung cloud-init (plain text, module tự base64)."
  type        = string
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

variable "extra_agent_plugins" {
  description = "Plugin Oracle Cloud Agent bật thêm, ví dụ [\"OS Management Hub Agent\"]."
  type        = list(string)
  default     = []
}
