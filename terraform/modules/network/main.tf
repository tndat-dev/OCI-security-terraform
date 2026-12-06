# Module network — dựng topology nhiều VCN (hub-spoke) quanh 1 DRG.
# Mọi thứ khai báo bằng dữ liệu (var.vcns, var.drg); target của route rule
# dùng ký hiệu: igw | natgw | sgw | drg | id (OCID cụ thể, vd private IP firewall) ; peer "osn" = All Services in Oracle Services Network.

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

locals {
  osn_service_id   = data.oci_core_services.all.services[0].id
  osn_service_cidr = data.oci_core_services.all.services[0].cidr_block

  proto = { all = "all", tcp = "6", udp = "17", icmp = "1" }

  # ---- flatten các map lồng nhau thành map phẳng "vcn.key" ----
  route_tables = merge([
    for vk, v in var.vcns : { for rk, r in v.route_tables : "${vk}.${rk}" => merge(r, { vcn_key = vk }) }
  ]...)

  ingress_route_tables = merge([
    for vk, v in var.vcns : { for rk, r in v.ingress_route_tables : "${vk}.${rk}" => merge(r, { vcn_key = vk }) }
  ]...)

  security_lists = merge([
    for vk, v in var.vcns : { for sk, s in v.security_lists : "${vk}.${sk}" => merge(s, { vcn_key = vk }) }
  ]...)

  nsgs = merge([
    for vk, v in var.vcns : { for nk, n in v.nsgs : "${vk}.${nk}" => merge(n, { vcn_key = vk }) }
  ]...)

  nsg_rules = merge([
    for nkey, n in local.nsgs : {
      for i, r in n.rules : "${nkey}.${i}" => merge(r, { nsg_key = nkey, vcn_key = n.vcn_key })
    }
  ]...)

  subnets = merge([
    for vk, v in var.vcns : { for sk, s in v.subnets : "${vk}.${sk}" => merge(s, { vcn_key = vk }) }
  ]...)

  drg_attached_vcns = { for vk, v in var.vcns : vk => v if v.attach_to_drg && var.drg != null }

  drg_rt_rules = var.drg == null ? {} : merge([
    for rtk, rt in var.drg.route_tables : {
      for i, r in rt.rules : "${rtk}.${i}" => merge(r, { rt_key = rtk })
    }
  ]...)
}

# ------------------------------------------------------------------ DRG
resource "oci_core_drg" "this" {
  count          = var.drg == null ? 0 : 1
  compartment_id = var.drg.compartment_id
  display_name   = var.drg.name
  freeform_tags  = var.freeform_tags
}

resource "oci_core_drg_route_table" "this" {
  for_each     = var.drg == null ? {} : var.drg.route_tables
  drg_id       = oci_core_drg.this[0].id
  display_name = each.value.name
  # Không import động: định tuyến DRG hoàn toàn bằng static rule (kiểm soát spoke<->spoke)
  freeform_tags = var.freeform_tags
}

# ------------------------------------------------------------------ VCN
resource "oci_core_vcn" "this" {
  for_each       = var.vcns
  compartment_id = each.value.compartment_id
  display_name   = each.value.name
  cidr_blocks    = each.value.cidr_blocks
  dns_label      = each.value.dns_label
  freeform_tags  = var.freeform_tags
}

# CIS: default security list không mở gì cả (mọi subnet dùng SL/NSG tường minh)
resource "oci_core_default_security_list" "this" {
  for_each                   = var.vcns
  manage_default_resource_id = oci_core_vcn.this[each.key].default_security_list_id
  display_name               = "${each.value.name}-default-sl-locked"
}

resource "oci_core_internet_gateway" "this" {
  for_each       = { for k, v in var.vcns : k => v if v.create_igw }
  compartment_id = each.value.compartment_id
  vcn_id         = oci_core_vcn.this[each.key].id
  display_name   = "igw-${each.value.name}"
  enabled        = true
  route_table_id = each.value.igw_route_table_key == null ? null : oci_core_route_table.ingress["${each.key}.${each.value.igw_route_table_key}"].id
  freeform_tags  = var.freeform_tags
}

resource "oci_core_nat_gateway" "this" {
  for_each       = { for k, v in var.vcns : k => v if v.create_natgw }
  compartment_id = each.value.compartment_id
  vcn_id         = oci_core_vcn.this[each.key].id
  display_name   = "natgw-${each.value.name}"
  route_table_id = each.value.natgw_route_table_key == null ? null : oci_core_route_table.ingress["${each.key}.${each.value.natgw_route_table_key}"].id
  freeform_tags  = var.freeform_tags

  # Khi gỡ NAT (Hub A bỏ NAT ở spoke) phải sửa route table đang trỏ vào nó TRƯỚC rồi mới xóa,
  # nếu không OCI trả 409 "The Route Table references the NAT_GATEWAY". Mặc định Terraform
  # xóa trước - cập nhật phụ thuộc sau; create_before_destroy đảo lại thứ tự đó.
  lifecycle {
    create_before_destroy = true
  }
}

resource "oci_core_service_gateway" "this" {
  for_each       = { for k, v in var.vcns : k => v if v.create_sgw }
  compartment_id = each.value.compartment_id
  vcn_id         = oci_core_vcn.this[each.key].id
  display_name   = "sgw-${each.value.name}"
  services {
    service_id = local.osn_service_id
  }
  freeform_tags = var.freeform_tags
}

resource "oci_core_drg_attachment" "this" {
  for_each     = local.drg_attached_vcns
  drg_id       = oci_core_drg.this[0].id
  display_name = "${each.value.name}-drg-attachment"
  network_details {
    id             = oci_core_vcn.this[each.key].id
    type           = "VCN"
    route_table_id = each.value.drg_ingress_route_table_key == null ? null : oci_core_route_table.ingress["${each.key}.${each.value.drg_ingress_route_table_key}"].id
  }
  drg_route_table_id = each.value.drg_route_table_key == null ? null : oci_core_drg_route_table.this[each.value.drg_route_table_key].id
  freeform_tags      = var.freeform_tags
}

resource "oci_core_drg_route_table_route_rule" "this" {
  for_each                   = local.drg_rt_rules
  drg_route_table_id         = oci_core_drg_route_table.this[each.value.rt_key].id
  destination                = each.value.destination
  destination_type           = "CIDR_BLOCK"
  next_hop_drg_attachment_id = oci_core_drg_attachment.this[each.value.next_hop_vcn_key].id
}

# ------------------------------------------------------------------ Route tables
resource "oci_core_route_table" "this" {
  for_each       = local.route_tables
  compartment_id = var.vcns[each.value.vcn_key].compartment_id
  vcn_id         = oci_core_vcn.this[each.value.vcn_key].id
  display_name   = each.value.name
  freeform_tags  = var.freeform_tags

  dynamic "route_rules" {
    for_each = each.value.rules
    content {
      description      = route_rules.value.description
      destination      = route_rules.value.target == "sgw" ? local.osn_service_cidr : route_rules.value.destination
      destination_type = route_rules.value.target == "sgw" ? "SERVICE_CIDR_BLOCK" : "CIDR_BLOCK"
      network_entity_id = lookup({
        igw   = try(oci_core_internet_gateway.this[each.value.vcn_key].id, null)
        natgw = try(oci_core_nat_gateway.this[each.value.vcn_key].id, null)
        sgw   = try(oci_core_service_gateway.this[each.value.vcn_key].id, null)
        drg   = try(oci_core_drg.this[0].id, null)
        id    = route_rules.value.network_entity_id
      }, route_rules.value.target, null)
    }
  }

  # Route tới DRG chỉ hợp lệ khi DRG đã attach vào VCN
  depends_on = [oci_core_drg_attachment.this]
}

# Ingress route table của gateway/attachment: tách resource riêng để không tạo vòng
# phụ thuộc (IGW/NAT -> ingress RT; route table subnet -> IGW/NAT).
resource "oci_core_route_table" "ingress" {
  for_each       = local.ingress_route_tables
  compartment_id = var.vcns[each.value.vcn_key].compartment_id
  vcn_id         = oci_core_vcn.this[each.value.vcn_key].id
  display_name   = each.value.name
  freeform_tags  = var.freeform_tags

  # Tắt Hub A: phải gỡ route_table_id khỏi IGW/NAT/DRG attachment trước khi xóa bảng này
  lifecycle {
    create_before_destroy = true
  }

  dynamic "route_rules" {
    for_each = each.value.rules
    content {
      description       = route_rules.value.description
      destination       = route_rules.value.destination
      destination_type  = "CIDR_BLOCK"
      network_entity_id = route_rules.value.network_entity_id
    }
  }
}

# ------------------------------------------------------------------ Security lists
resource "oci_core_security_list" "this" {
  for_each       = local.security_lists
  compartment_id = var.vcns[each.value.vcn_key].compartment_id
  vcn_id         = oci_core_vcn.this[each.value.vcn_key].id
  display_name   = each.value.name
  freeform_tags  = var.freeform_tags

  dynamic "ingress_security_rules" {
    for_each = each.value.ingress
    iterator = r
    content {
      description = r.value.description
      protocol    = local.proto[r.value.protocol]
      source      = r.value.peer == "osn" ? local.osn_service_cidr : r.value.peer
      source_type = r.value.peer == "osn" ? "SERVICE_CIDR_BLOCK" : "CIDR_BLOCK"
      stateless   = false
      dynamic "tcp_options" {
        for_each = r.value.protocol == "tcp" && r.value.port_min != null ? [1] : []
        content {
          min = r.value.port_min
          max = coalesce(r.value.port_max, r.value.port_min)
        }
      }
      dynamic "udp_options" {
        for_each = r.value.protocol == "udp" && r.value.port_min != null ? [1] : []
        content {
          min = r.value.port_min
          max = coalesce(r.value.port_max, r.value.port_min)
        }
      }
      dynamic "icmp_options" {
        for_each = r.value.protocol == "icmp" && r.value.icmp_type != null ? [1] : []
        content {
          type = r.value.icmp_type
          code = r.value.icmp_code
        }
      }
    }
  }

  dynamic "egress_security_rules" {
    for_each = each.value.egress
    iterator = r
    content {
      description      = r.value.description
      protocol         = local.proto[r.value.protocol]
      destination      = r.value.peer == "osn" ? local.osn_service_cidr : r.value.peer
      destination_type = r.value.peer == "osn" ? "SERVICE_CIDR_BLOCK" : "CIDR_BLOCK"
      stateless        = false
      dynamic "tcp_options" {
        for_each = r.value.protocol == "tcp" && r.value.port_min != null ? [1] : []
        content {
          min = r.value.port_min
          max = coalesce(r.value.port_max, r.value.port_min)
        }
      }
      dynamic "udp_options" {
        for_each = r.value.protocol == "udp" && r.value.port_min != null ? [1] : []
        content {
          min = r.value.port_min
          max = coalesce(r.value.port_max, r.value.port_min)
        }
      }
      dynamic "icmp_options" {
        for_each = r.value.protocol == "icmp" && r.value.icmp_type != null ? [1] : []
        content {
          type = r.value.icmp_type
          code = r.value.icmp_code
        }
      }
    }
  }
}

# ------------------------------------------------------------------ NSGs
resource "oci_core_network_security_group" "this" {
  for_each       = local.nsgs
  compartment_id = var.vcns[each.value.vcn_key].compartment_id
  vcn_id         = oci_core_vcn.this[each.value.vcn_key].id
  display_name   = each.value.name
  freeform_tags  = var.freeform_tags
}

resource "oci_core_network_security_group_security_rule" "this" {
  for_each                  = local.nsg_rules
  network_security_group_id = oci_core_network_security_group.this[each.value.nsg_key].id
  direction                 = each.value.direction
  protocol                  = local.proto[each.value.protocol]
  description               = each.value.description
  stateless                 = false

  # peer: CIDR | "osn" | "nsg:<key cùng VCN>"
  source = each.value.direction == "INGRESS" ? (
    startswith(each.value.peer, "nsg:") ? oci_core_network_security_group.this["${each.value.vcn_key}.${trimprefix(each.value.peer, "nsg:")}"].id :
    each.value.peer == "osn" ? local.osn_service_cidr : each.value.peer
  ) : null
  source_type = each.value.direction == "INGRESS" ? (
    startswith(each.value.peer, "nsg:") ? "NETWORK_SECURITY_GROUP" :
    each.value.peer == "osn" ? "SERVICE_CIDR_BLOCK" : "CIDR_BLOCK"
  ) : null
  destination = each.value.direction == "EGRESS" ? (
    startswith(each.value.peer, "nsg:") ? oci_core_network_security_group.this["${each.value.vcn_key}.${trimprefix(each.value.peer, "nsg:")}"].id :
    each.value.peer == "osn" ? local.osn_service_cidr : each.value.peer
  ) : null
  destination_type = each.value.direction == "EGRESS" ? (
    startswith(each.value.peer, "nsg:") ? "NETWORK_SECURITY_GROUP" :
    each.value.peer == "osn" ? "SERVICE_CIDR_BLOCK" : "CIDR_BLOCK"
  ) : null

  dynamic "tcp_options" {
    for_each = each.value.protocol == "tcp" && each.value.port_min != null ? [1] : []
    content {
      destination_port_range {
        min = each.value.port_min
        max = coalesce(each.value.port_max, each.value.port_min)
      }
    }
  }
  dynamic "udp_options" {
    for_each = each.value.protocol == "udp" && each.value.port_min != null ? [1] : []
    content {
      destination_port_range {
        min = each.value.port_min
        max = coalesce(each.value.port_max, each.value.port_min)
      }
    }
  }
  dynamic "icmp_options" {
    for_each = each.value.protocol == "icmp" && each.value.icmp_type != null ? [1] : []
    content {
      type = each.value.icmp_type
      code = each.value.icmp_code
    }
  }
}

# ------------------------------------------------------------------ Subnets
resource "oci_core_subnet" "this" {
  for_each                   = local.subnets
  compartment_id             = var.vcns[each.value.vcn_key].compartment_id
  vcn_id                     = oci_core_vcn.this[each.value.vcn_key].id
  display_name               = each.value.name
  cidr_block                 = each.value.cidr
  dns_label                  = each.value.dns_label
  prohibit_public_ip_on_vnic = !each.value.public
  route_table_id             = oci_core_route_table.this["${each.value.vcn_key}.${each.value.route_table_key}"].id
  security_list_ids          = [for k in each.value.security_list_keys : oci_core_security_list.this["${each.value.vcn_key}.${k}"].id]
  freeform_tags              = var.freeform_tags
}
