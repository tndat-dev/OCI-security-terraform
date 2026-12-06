variable "compartment_id" {
  description = "Compartment chứa firewall + policy (thường là compartment network của hub)."
  type        = string
}

variable "firewalls" {
  description = <<-EOT
    Map firewall. Mỗi firewall có policy riêng:
      address_lists = { <tên> = [CIDR...] }
      services      = { <tên> = { protocol = "tcp"|"udp", ports = [80, 443] } }
      service_lists = { <tên> = [<tên service>...] }
      rules         = [{ name, action = ALLOW|DROP|REJECT|INSPECT, inspection = INTRUSION_PREVENTION|INTRUSION_DETECTION,
                         source_address_lists = [], destination_address_lists = [], service_lists = [] }]  ([] = any)
  EOT
  type = map(object({
    name          = string
    description   = optional(string)
    ipv4address   = optional(string)
    address_lists = optional(map(list(string)), {})
    services = optional(map(object({
      protocol = string
      ports    = list(number)
    })), {})
    service_lists = optional(map(list(string)), {})
    rules = optional(list(object({
      name                      = string
      description               = optional(string)
      action                    = string
      inspection                = optional(string, "INTRUSION_PREVENTION")
      source_address_lists      = optional(list(string), [])
      destination_address_lists = optional(list(string), [])
      service_lists             = optional(list(string), [])
    })), [])
    deny_all = optional(bool, true) # rule DROP tường minh ở cuối (để có traffic log cho kết nối bị chặn)
  }))
  default = {}
}

variable "enable_logging" {
  description = "Bật threat/traffic log (bool tĩnh để for_each biết key lúc plan)."
  type        = bool
  default     = true
}

variable "log_group_id" {
  description = "Log group nhận threat/traffic log (bắt buộc khi enable_logging = true)."
  type        = string
  default     = null
}

variable "log_compartment_id" {
  description = "Compartment của log group (mặc định = compartment_id)."
  type        = string
  default     = null
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "freeform_tags" {
  type    = map(string)
  default = {}
}

variable "subnet_ids" {
  description = <<-EOT
    Subnet của từng firewall (cùng key với var.firewalls). Tách khỏi var.firewalls có chủ ý:
    policy dùng create_before_destroy, mà Terraform áp CBD cho MỌI thứ policy phụ thuộc
    (kể cả qua biến) => nếu nội dung policy chứa subnet_id thì mọi subnet của module network
    cũng thành CBD và việc thay subnet (tạo mới trùng CIDR trước khi xóa) sẽ lỗi.
  EOT
  type        = map(string)
}
