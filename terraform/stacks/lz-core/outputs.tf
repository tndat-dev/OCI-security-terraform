output "compartment_ids" {
  value = module.compartments.ids
}

output "compartment_names" {
  value = module.compartments.names
}

output "group_names" {
  value = module.iam.group_names
}

output "dynamic_group_names" {
  value = module.iam.dynamic_group_names
}

output "drg_id" {
  value = module.network.drg_id
}

output "vcn_ids" {
  value = module.network.vcn_ids
}

output "subnet_ids" {
  value = module.network.subnet_ids
}

output "nsg_ids" {
  value = module.network.nsg_ids
}

output "security" {
  value = {
    vault_id                  = module.security.vault_id
    vault_management_endpoint = module.security.vault_management_endpoint
    master_key_id             = module.security.master_key_id
    cloud_guard_target_id     = module.security.cloud_guard_target_id
    security_zone_ids         = module.security.security_zone_ids
    bastion_id                = module.security.bastion_id
    log_group_id              = module.security.log_group_id
    security_topic_id         = module.security.security_topic_id
    audit_archive_bucket      = module.security.audit_archive_bucket
  }
}

# Gói gọn thông tin cho từng workload-env — stack ứng dụng (app-*) chỉ cần output này.
output "workload_landing" {
  value = {
    for k, e in local.wles : k => {
      project_compartment_id  = module.compartments.ids["${k}-project"]
      network_compartment_id  = module.compartments.ids["${k}-network"]
      security_compartment_id = module.compartments.ids["security"]
      vcn_id                  = module.network.vcn_ids[k]
      workers_subnet_id       = module.network.subnet_ids["${k}.workers-db"]
      app_lb_subnet_id        = module.network.subnet_ids["${k}.app-lb"]
      oke_api_subnet_id       = module.network.subnet_ids["${k}.oke-api"]
      data_subnet_id          = module.network.subnet_ids["${k}.data-svc"]
      workers_nsg_id          = module.network.nsg_ids["${k}.workers"]
      app_lb_nsg_id           = module.network.nsg_ids["${k}.app-lb"]
      oke_api_nsg_id          = module.network.nsg_ids["${k}.oke-api"]
      data_nsg_id             = module.network.nsg_ids["${k}.data"]
      subnet_cidrs            = e.subnets
      app_ports               = e.app_ports
      public_lb_subnet_id     = module.network.subnet_ids["hub.public-lb"]
      public_lb_nsg_id        = module.network.nsg_ids["hub.public-lb"]
      hub_mgmt_cidr           = var.hub_subnets.mgmt
      vault_id                = module.security.vault_id
      master_key_id           = module.security.master_key_id
      log_group_id            = module.security.log_group_id
      topic_id                = module.security.security_topic_id
      bastion_id              = module.security.bastion_id
      secret_name_prefix      = "${k}-"
    }
  }
}

output "platform" {
  description = "VCN platform (HLD vcn-lzp-platform)"
  value = local.platform_on ? {
    compartment_id = module.compartments.ids["platform"]
    vcn_id         = module.network.vcn_ids["platform"]
    subnet_ids     = { for sk, c in var.platform_vcn.subnets : sk => module.network.subnet_ids["platform.${sk}"] }
  } : null
}

output "hub_firewall" {
  description = "OE Hub A: firewall DMZ/INT, IP, trạng thái routing"
  value = {
    enabled        = local.fw_on
    routing_active = local.fw_route
    firewall_ids   = module.hub_firewall.firewall_ids
    firewall_ips   = module.hub_firewall.firewall_ips
    policy_ids     = module.hub_firewall.policy_ids
    private_ip_ids = local.fw_ip_id
  }
}
