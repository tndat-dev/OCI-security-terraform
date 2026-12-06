data "oci_identity_region_subscriptions" "home" {
  tenancy_id = var.tenancy_ocid
  filter {
    name   = "is_home_region"
    values = [true]
  }
}

# Stack tạo IAM => bắt buộc chạy ở home region
resource "terraform_data" "home_region_check" {
  lifecycle {
    precondition {
      condition     = data.oci_identity_region_subscriptions.home.region_subscriptions[0].region_name == var.region
      error_message = "lz-core phải chạy ở home region (${data.oci_identity_region_subscriptions.home.region_subscriptions[0].region_name})."
    }
  }
}

module "compartments" {
  source        = "../../modules/compartments"
  parent_id     = var.lz_compartment_id
  compartments  = local.compartments
  freeform_tags = local.tags
}

module "iam" {
  source                        = "../../modules/iam"
  tenancy_id                    = var.tenancy_ocid
  default_policy_compartment_id = var.lz_compartment_id
  groups                        = local.groups
  dynamic_groups                = local.dynamic_groups
  policies                      = local.policies
  freeform_tags                 = local.tags
}

module "network" {
  source        = "../../modules/network"
  drg           = local.drg
  vcns          = merge(local.hub_vcn, local.platform_vcns, local.spoke_vcns)
  freeform_tags = local.tags
}

module "security" {
  source                  = "../../modules/security"
  tenancy_id              = var.tenancy_ocid
  region                  = var.region
  name_prefix             = local.prefix
  lz_compartment_id       = var.lz_compartment_id
  security_compartment_id = local.sec
  policy_compartment_id   = var.lz_compartment_id

  enable_vault              = true
  enable_cloud_guard_target = var.enable_cloud_guard_target
  security_zones = var.enable_security_zone ? {
    security = { compartment_id = local.sec, policy_names = var.security_zone_policies }
  } : {}

  vss_target_compartment_ids = { for k, e in local.wles : k => local.cmp["${k}-project"] }

  bastion = {
    name         = "bastion${local.label}${local.env}"
    subnet_id    = module.network.subnet_ids["hub.mgmt"]
    client_cidrs = var.bastion_client_cidrs
  }

  flow_log_subnet_ids  = module.network.subnet_ids
  log_retention_days   = var.log_retention_days
  enable_audit_archive = var.enable_audit_archive
  notification_emails  = var.notification_emails
  budget               = var.budget_monthly_amount > 0 ? { monthly_amount = var.budget_monthly_amount } : null
  freeform_tags        = local.tags
}

# ------------------------------------------------------------------ Hub firewall (OE Hub A)
# Hai OCI Network Firewall theo HLD: FW-DMZ (Internet -> Public LB) và FW-INT
# (egress, đông-tây, LB -> backend). Policy viết dạng allow-list, còn lại bị chặn.
locals {
  internet_cidrs = [ # = 0.0.0.0/0 trừ 10.0.0.0/8 (toàn bộ dải nội bộ của LZ)
    "0.0.0.0/5", "8.0.0.0/7", "11.0.0.0/8", "12.0.0.0/6", "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/2", "128.0.0.0/1",
  ]
  app_ports = distinct(flatten([for k, e in local.wles : e.app_ports]))

  hub_firewalls_all = {
    dmz = {
      name        = "${local.env}-hub-dmz"
      description = "FW-DMZ - Internet to Public LB (IPS)"
      ipv4address = var.hub_fw_subnets.dmz_ip
      address_lists = {
        public-lb = [var.hub_subnets.public_lb]
      }
      services      = { http = { protocol = "tcp", ports = [80] }, https = { protocol = "tcp", ports = [443] } }
      service_lists = { web = ["http", "https"] }
      rules = [
        { name = "allow-internet-to-public-lb", action = "INSPECT", inspection = "INTRUSION_PREVENTION",
        destination_address_lists = ["public-lb"], service_lists = ["web"], description = "Only HTTP/HTTPS to Public LB, IPS inspection" },
      ]
    }
    int = {
      name        = "${local.env}-hub-int"
      description = "FW-INT - egress, east-west, LB to backend (IPS)"
      ipv4address = var.hub_fw_subnets.int_ip
      address_lists = {
        public-lb     = [var.hub_subnets.public_lb]
        mgmt          = [var.hub_subnets.mgmt]
        spoke-apps    = local.spoke_app_lb_cidrs # subnet app-lb (Private LB của OKE)
        spoke-workers = local.spoke_worker_cidrs
        spoke-api     = local.spoke_api_cidrs
        internal-src  = concat(values(local.hub_internal), values(local.drg_vcns))
        internet      = local.internet_cidrs
      }
      services = merge(
        { http = { protocol = "tcp", ports = [80] }, https = { protocol = "tcp", ports = [443] }, ssh = { protocol = "tcp", ports = [22] },
        k8s-api = { protocol = "tcp", ports = [6443] } },
        { for p in local.app_ports : "app-${p}" => { protocol = "tcp", ports = [p] } }
      )
      service_lists = {
        web     = ["http", "https"]
        ssh     = ["ssh"]
        k8s-api = ["k8s-api"]
        app     = [for p in local.app_ports : "app-${p}"]
      }
      # Không có rule spoke <-> spoke, spoke <-> platform => rơi vào rule deny-all-log ở cuối (cô lập + có log)
      rules = [
        { name = "allow-lb-to-app", action = "INSPECT", inspection = "INTRUSION_PREVENTION",
        source_address_lists = ["public-lb"], destination_address_lists = ["spoke-apps"], service_lists = ["app"], description = "Public LB to Private LB (OKE ingress), IPS" },
        { name = "allow-bastion-ssh", action = "ALLOW",
        source_address_lists = ["mgmt"], destination_address_lists = ["spoke-workers"], service_lists = ["ssh"], description = "Bastion (mgmt subnet) to SSH on worker nodes" },
        { name = "allow-bastion-k8s-api", action = "ALLOW",
        source_address_lists = ["mgmt"], destination_address_lists = ["spoke-api"], service_lists = ["k8s-api"], description = "Bastion (mgmt subnet) to private Kubernetes API" },
        { name = "allow-egress-web", action = "INSPECT", inspection = "INTRUSION_PREVENTION",
        source_address_lists = ["internal-src"], destination_address_lists = ["internet"], service_lists = ["web"], description = "Hub internal, platform, spokes to Internet 80/443, IPS" },
      ]
    }
  }
  hub_firewalls = { for k, v in local.hub_firewalls_all : k => v if local.fw_on }
}

module "hub_firewall" {
  source             = "../../modules/network-firewall"
  compartment_id     = local.net
  firewalls          = local.hub_firewalls # chỉ nội dung policy, KHÔNG tham chiếu network (xem var.subnet_ids)
  subnet_ids         = { for k, f in local.hub_firewalls : k => module.network.subnet_ids["hub.fw-${k}"] }
  log_group_id       = module.security.log_group_id
  log_compartment_id = local.sec # = compartment của log group
  log_retention_days = var.log_retention_days
  freeform_tags      = local.tags
}

# OCID private IP của firewall cho route table. Đọc bằng data source theo TÊN subnet + IP
# (không tham chiếu resource) để tránh vòng phụ thuộc subnet -> route table -> firewall -> subnet.
data "oci_core_subnets" "fw" {
  for_each       = local.fw_route ? { dmz = "sn-${local.env}-hub-fw-dmz", int = "sn-${local.env}-hub-fw-int" } : {}
  compartment_id = local.net
  display_name   = each.value
  state          = "AVAILABLE"
  lifecycle {
    postcondition {
      condition     = length(self.subnets) == 1
      error_message = "Chưa có subnet firewall: chạy bước 1 (enable_hub_firewall=true, hub_firewall_routing=false) trước."
    }
  }
}

data "oci_core_private_ips" "fw" {
  for_each   = data.oci_core_subnets.fw
  subnet_id  = each.value.subnets[0].id
  ip_address = each.key == "dmz" ? var.hub_fw_subnets.dmz_ip : var.hub_fw_subnets.int_ip
  lifecycle {
    postcondition {
      condition     = length(self.private_ips) == 1
      error_message = "Chưa thấy private IP của firewall: đợi bước 1 tạo firewall xong (ACTIVE) rồi mới bật routing."
    }
  }
}

resource "terraform_data" "hub_firewall_check" {
  lifecycle {
    precondition {
      condition     = !var.hub_firewall_routing || var.enable_hub_firewall
      error_message = "hub_firewall_routing=true cần enable_hub_firewall=true."
    }
  }
}
