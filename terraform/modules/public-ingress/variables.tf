variable "name" {
  description = "Tên ngắn của workload, vd aims-prod."
  type        = string
}

variable "compartment_id" {
  description = "Compartment project chứa LB, WAF."
  type        = string
}

# ---- Load balancer ----
variable "lb_subnet_id" {
  type = string
}

variable "lb_nsg_ids" {
  type    = list(string)
  default = []
}

variable "lb_max_mbps" {
  type    = number
  default = 10
}

variable "backends" {
  description = "Backend IP:port. Rỗng = LB chưa có backend (vd chờ Private LB của OKE)."
  type = list(object({
    ip   = string
    port = number
  }))
  default = []
}

variable "backend_port" {
  description = "Port health check của backend."
  type        = number
  default     = 80
}

variable "health_path" {
  type    = string
  default = "/"
}

# ---- WAF ----
variable "waf" {
  description = "null = không gắn WAF."
  type = object({
    mode                  = optional(string, "BLOCK") # BLOCK | DETECT
    admin_paths           = optional(list(string), ["/admin"])
    admin_cidrs           = list(string)
    rate_limit_per_minute = optional(number, 300)
    protection_capabilities = optional(list(object({
      key     = string
      version = number
      })), [
      { key = "9420000", version = 2 },   # SQL Injection - collaborative
      { key = "9410000", version = 3 },   # XSS - collaborative
      { key = "9300000", version = 2 },   # Local File Inclusion - collaborative
      { key = "9320000", version = 2 },   # Unix RCE - collaborative
      { key = "942100", version = 1 },    # SQLi - libinjection (bắt tautology đơn giản mà nhóm collaborative bỏ sót)
      { key = "942130", version = 3 },    # SQLi - SQL tautologies
      { key = "932100", version = 3 },    # Unix command injection
      { key = "932105", version = 3 },    # Unix command injection
      { key = "913100", version = 1 },    # User-Agent của scanner
      { key = "202555182", version = 1 }, # React/Next RSC (CVE-2025-55182)
    ])
  })
  default = null
}

# ---- Observability ----
variable "log_group_id" {
  type    = string
  default = null
}

variable "alarm_topic_id" {
  type    = string
  default = null
}

variable "freeform_tags" {
  type    = map(string)
  default = {}
}
