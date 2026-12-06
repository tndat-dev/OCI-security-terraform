variable "tenancy_id" {
  type = string
}

variable "region" {
  description = "Region (dùng cho tên service principal objectstorage-<region>)."
  type        = string
}

variable "name_prefix" {
  description = "Tiền tố tên tài nguyên, vd tndat-lzp."
  type        = string
}

variable "lz_compartment_id" {
  description = "Compartment gốc của LZ (Cloud Guard target, Events, Audit, Budget)."
  type        = string
}

variable "security_compartment_id" {
  description = "Compartment chứa tài nguyên bảo mật (vault, log, topic, bastion...)."
  type        = string
}

variable "policy_compartment_id" {
  description = "Compartment để gắn policy dịch vụ (thường = lz_compartment_id)."
  type        = string
}

variable "enable_vault" {
  type    = bool
  default = true
}

variable "enable_cloud_guard_target" {
  type    = bool
  default = true
}

variable "cloud_guard_detector_recipe_names" {
  type = list(string)
  default = [
    "OCI Configuration Detector Recipe",
    "OCI Activity Detector Recipe",
    "OCI Threat Detector Recipe",
  ]
}

variable "security_zones" {
  description = "Map key => {compartment_id, policy_names}: tên policy dạng 'deny public_buckets'."
  type = map(object({
    compartment_id = string
    policy_names   = list(string)
  }))
  default = {}
}

variable "vss_target_compartment_ids" {
  description = "Map tên => OCID compartment chứa compute cần quét lỗ hổng (key phải tĩnh)."
  type        = map(string)
  default     = {}
}

variable "bastion" {
  type = object({
    name            = string
    subnet_id       = string
    client_cidrs    = list(string)
    max_session_ttl = optional(number, 10800)
  })
  default = null
}

variable "flow_log_subnet_ids" {
  description = "Map tên => subnet OCID để bật VCN Flow Logs."
  type        = map(string)
  default     = {}
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "enable_audit_archive" {
  type    = bool
  default = true
}

variable "enable_event_rules" {
  type    = bool
  default = true
}

variable "notification_emails" {
  description = "Email nhận cảnh báo (cần bấm xác nhận subscription). Để trống nếu chưa cần."
  type        = list(string)
  default     = []
}

variable "budget" {
  type = object({
    monthly_amount = number
    alert_thresholds = optional(list(object({
      percent = number
      type    = optional(string, "ACTUAL")
    })), [{ percent = 80 }, { percent = 100, type = "FORECAST" }])
  })
  default = null
}

variable "freeform_tags" {
  type    = map(string)
  default = {}
}
