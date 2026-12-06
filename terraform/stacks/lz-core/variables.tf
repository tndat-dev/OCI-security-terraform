# ---- ORM tự điền các biến này; chạy local thì khai báo trong tfvars ----
variable "tenancy_ocid" {
  type = string
}

variable "region" {
  description = "Region triển khai. Phải là home region vì stack tạo IAM."
  type        = string
}

variable "compartment_ocid" {
  description = "(ORM) compartment chứa stack — không dùng trực tiếp."
  type        = string
  default     = ""
}

variable "current_user_ocid" {
  description = "(ORM) user chạy job — không dùng trực tiếp."
  type        = string
  default     = ""
}

# ---- Định danh Landing Zone ----
variable "lz_compartment_id" {
  description = "OCID compartment gốc của LZ (tạo bằng scripts/00-bootstrap.sh, vd tndat-lz-cmp)."
  type        = string
}

variable "service_label" {
  description = "Nhãn chủ sở hữu, dùng làm tiền tố cho đối tượng cấp tenancy (group, dynamic group, budget)."
  type        = string
  default     = "tndat"
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,11}$", var.service_label))
    error_message = "service_label: chữ thường + số, 2-12 ký tự, bắt đầu bằng chữ."
  }
}

variable "lz_env" {
  description = "Mã môi trường LZ theo HLD: lzp (prod) | lznp (non-prod)."
  type        = string
  default     = "lzp"
  validation {
    condition     = contains(["lzp", "lznp"], var.lz_env)
    error_message = "lz_env phải là lzp hoặc lznp."
  }
}

# ---- Network ----
variable "hub_vcn_cidr" {
  type    = string
  default = "10.157.0.0/24"
}

variable "hub_subnets" {
  description = "CIDR subnet của Hub (theo trang 8. Routing (PROD) của HLD). Subnet firewall ở hub_fw_subnets."
  type = object({
    public_lb  = string
    dns        = string
    mgmt       = string
    monitoring = string
  })
  default = {
    public_lb  = "10.157.0.32/27"  # sn-lzp-hub-public-lb  (Public LB + WAF)
    dns        = "10.157.0.80/28"  # sn-lzp-hub-dns        (DNS resolver endpoint)
    mgmt       = "10.157.0.96/27"  # sn-lzp-hub-mgmt       (Bastion)
    monitoring = "10.157.0.128/27" # sn-lzp-hub-monitoring (giám sát tập trung)
  }
}

variable "platform_vcn" {
  description = "VCN dịch vụ nền tảng dùng chung (HLD vcn-lzp-platform, compartment cmp-lzp-platform). null = không tạo."
  type = object({
    cidr    = string
    subnets = map(string) # tên ngắn => CIDR, sinh subnet sn-<env>-platform-<tên>
  })
  default = {
    cidr = "10.157.1.0/24"
    subnets = {
      mgmt          = "10.157.1.0/27"
      shared-svc    = "10.157.1.32/27"
      cicd          = "10.157.1.64/27"
      observability = "10.157.1.96/27"
    }
  }
}

variable "workloads" {
  description = <<-EOT
    Các workload (OE/dự án) và môi trường của chúng. Mỗi workload-env sinh ra:
    compartment cmp-<lz_env>-<wl>-<env>{,-network,-project}, 1 spoke VCN gắn DRG,
    4 subnet cho OKE theo HLD (workers-db, app-lb, oke-api, data-svc) + NSG tương ứng,
    group admin riêng, dynamic group cho instance.
  EOT
  type = map(object({
    description = string
    environments = map(object({
      vcn_cidr = string
      subnets = object({
        workers_db = string # worker node OKE (+ DB chạy trong cluster: CloudNativePG)
        app_lb     = string # Private LB (ingress) — backend của Public LB ở hub
        oke_api    = string # Kubernetes API endpoint (private)
        data_svc   = string # dịch vụ dữ liệu managed (OCI PostgreSQL/Cache...) — dự phòng
      })
      app_ports = optional(list(number), [80]) # Public LB (hub) -> Private LB (spoke)
      db_port   = optional(number, 5432)
    }))
  }))
  default = {
    aims = {
      description = "AIMS - An Internet Media Store"
      environments = {
        prod = {
          vcn_cidr = "10.157.4.0/22"
          subnets = {
            workers_db = "10.157.4.0/23"
            app_lb     = "10.157.6.0/26"
            oke_api    = "10.157.6.64/28"
            data_svc   = "10.157.6.128/26"
          }
        }
      }
    }
  }
}

# ---- Security ----
variable "bastion_client_cidrs" {
  description = "CIDR được phép tạo phiên Bastion (IP public của quản trị viên)."
  type        = list(string)
}

variable "notification_emails" {
  description = "Email nhận cảnh báo bảo mật/budget (phải xác nhận subscription)."
  type        = list(string)
  default     = []
}

variable "budget_monthly_amount" {
  description = "Ngân sách tháng (đơn vị tiền tệ của tenancy). 0 = không tạo budget."
  type        = number
  default     = 100
}

variable "enable_cloud_guard_target" {
  type    = bool
  default = true
}

variable "enable_security_zone" {
  type    = bool
  default = true
}

variable "security_zone_policies" {
  description = "Policy của Security Zone gắn vào compartment security."
  type        = list(string)
  default = [
    "deny public_buckets",
    "deny buckets_without_vault_key",
    "deny bucket_in_security_zone_move_to_compartment_not_in_security_zone",
    "deny public_subnets",
    "deny internet_gateway",
    "deny public_load_balancer",
    "deny db_instance_public_access",
  ]
}

variable "enable_audit_archive" {
  type    = bool
  default = true
}

variable "log_retention_days" {
  type    = number
  default = 30
}

# ---- Hub firewall (OE Hub A: 2 OCI Network Firewall — DMZ + Internal) ----
# Triển khai 2 bước (giống OE Hub A, vì route table cần OCID private IP của firewall
# mà firewall lại nằm trong subnet của chính VCN đó):
#   Bước 1: enable_hub_firewall = true,  hub_firewall_routing = false  -> tạo subnet + firewall + policy + log
#   Bước 2: enable_hub_firewall = true,  hub_firewall_routing = true, keep_spoke_natgw = true
#           -> chuyển routing qua firewall (vẫn giữ NAT của spoke, không còn route nào trỏ vào)
#   Bước 3: keep_spoke_natgw = false -> xóa NAT của spoke (OCI không cho xóa NAT khi route table
#           còn tham chiếu, mà Terraform lại xóa trước - sửa route table sau nếu làm chung 1 lần)
# Tắt: làm ngược lại (routing=false trước, rồi enable=false). CHI PHÍ: ~2.75 USD/giờ/firewall.
variable "enable_hub_firewall" {
  description = "Tạo 2 OCI Network Firewall trong hub (Hub A). Tốn phí theo giờ."
  type        = bool
  default     = false
}

variable "hub_firewall_routing" {
  description = "Định tuyến traffic qua firewall (chỉ bật sau khi firewall đã tạo xong)."
  type        = bool
  default     = false
}

variable "keep_spoke_natgw" {
  description = "Giữ NAT gateway của spoke khi Hub A routing đã bật (chỉ dùng cho bước chuyển tiếp)."
  type        = bool
  default     = false
}

variable "hub_fw_subnets" {
  description = "Subnet firewall trong hub (theo HLD trang 8. Routing)."
  type = object({
    dmz_cidr = string
    dmz_ip   = string
    int_cidr = string
    int_ip   = string
  })
  default = {
    dmz_cidr = "10.157.0.0/27"
    dmz_ip   = "10.157.0.10"
    int_cidr = "10.157.0.64/28"
    int_ip   = "10.157.0.74"
  }
}
