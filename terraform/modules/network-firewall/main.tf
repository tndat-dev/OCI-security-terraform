# Module network-firewall — OCI Network Firewall (NGFW + IDS/IPS, Palo Alto bên dưới)
# kèm policy khai báo bằng dữ liệu: address list, service, service list, security rule.
# Mỗi phần tử var.firewalls = 1 firewall + 1 policy riêng (OE Hub A: DMZ + Internal).
#
# Lưu ý thiết kế:
# - OCI KHÔNG cho sửa policy (và address list, service, rule bên trong) khi policy đang
#   gắn vào firewall ("IncorrectState"). Vì vậy mỗi khi nội dung policy đổi, module tạo
#   POLICY MỚI (replace_triggered_by theo hash nội dung), gắn firewall sang policy mới,
#   rồi mới xóa policy cũ (create_before_destroy ở mọi resource của policy).
# - Các rule cho phép được viết KHÔNG chồng lấn nhau nên thứ tự giữa chúng không quan trọng.
#   Rule DROP tường minh (deny_all) được tạo SAU CÙNG (depends_on) nên nằm cuối policy:
#   implicit deny của engine không ghi traffic log, còn rule DROP tường minh thì có.

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

locals {
  address_lists = merge([
    for fk, f in var.firewalls : { for ak, a in f.address_lists : "${fk}.${ak}" => { fw = fk, name = ak, addresses = a } }
  ]...)
  services = merge([
    for fk, f in var.firewalls : { for sk, s in f.services : "${fk}.${sk}" => merge(s, { fw = fk, name = sk }) }
  ]...)
  service_lists = merge([
    for fk, f in var.firewalls : { for lk, l in f.service_lists : "${fk}.${lk}" => { fw = fk, name = lk, services = l } }
  ]...)
  rules = merge([
    for fk, f in var.firewalls : { for r in f.rules : "${fk}.${r.name}" => merge(r, { fw = fk }) }
  ]...)
}

# Hash nội dung policy: đổi bất kỳ list/service/rule nào => policy mới
resource "terraform_data" "policy_rev" {
  for_each = var.firewalls
  input = sha1(jsonencode({
    a = each.value.address_lists, s = each.value.services, l = each.value.service_lists,
    r = each.value.rules, d = each.value.deny_all
  }))
}

resource "oci_network_firewall_network_firewall_policy" "this" {
  for_each       = var.firewalls
  compartment_id = var.compartment_id
  display_name   = "nfwp-${each.value.name}-${substr(terraform_data.policy_rev[each.key].output, 0, 7)}"
  # API chỉ nhận chữ/số, khoảng trắng và - _ , . / ( )
  description   = each.value.description == null ? null : replace(each.value.description, "/[^A-Za-z0-9 _,./()-]/", "")
  freeform_tags = var.freeform_tags
  lifecycle {
    create_before_destroy = true
    replace_triggered_by  = [terraform_data.policy_rev[each.key]]
    # Tên chỉ đặt lúc tạo; đổi tên policy đang gắn cũng bị OCI từ chối (nội dung đổi => policy mới)
    ignore_changes = [display_name]
  }
}

resource "oci_network_firewall_network_firewall_policy_address_list" "this" {
  for_each                   = local.address_lists
  network_firewall_policy_id = oci_network_firewall_network_firewall_policy.this[each.value.fw].id
  name                       = each.value.name
  type                       = "IP"
  addresses                  = each.value.addresses
  lifecycle {
    create_before_destroy = true
  }
}

resource "oci_network_firewall_network_firewall_policy_service" "this" {
  for_each                   = local.services
  network_firewall_policy_id = oci_network_firewall_network_firewall_policy.this[each.value.fw].id
  name                       = each.value.name
  type                       = upper(each.value.protocol) == "UDP" ? "UDP_SERVICE" : "TCP_SERVICE"
  dynamic "port_ranges" {
    for_each = each.value.ports
    content {
      minimum_port = port_ranges.value
      maximum_port = port_ranges.value
    }
  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "oci_network_firewall_network_firewall_policy_service_list" "this" {
  for_each                   = local.service_lists
  network_firewall_policy_id = oci_network_firewall_network_firewall_policy.this[each.value.fw].id
  name                       = each.value.name
  services                   = each.value.services
  depends_on                 = [oci_network_firewall_network_firewall_policy_service.this]
  lifecycle {
    create_before_destroy = true
  }
}

resource "oci_network_firewall_network_firewall_policy_security_rule" "this" {
  for_each                   = local.rules
  network_firewall_policy_id = oci_network_firewall_network_firewall_policy.this[each.value.fw].id
  name                       = each.value.name
  description                = each.value.description == null ? null : replace(each.value.description, "/[^A-Za-z0-9 _,./()-]/", "")
  action                     = each.value.action # ALLOW | DROP | REJECT | INSPECT
  inspection                 = each.value.action == "INSPECT" ? each.value.inspection : null
  condition {
    source_address      = each.value.source_address_lists
    destination_address = each.value.destination_address_lists
    service             = each.value.service_lists
    application         = []
    url                 = []
  }
  depends_on = [
    oci_network_firewall_network_firewall_policy_address_list.this,
    oci_network_firewall_network_firewall_policy_service_list.this,
  ]
  lifecycle {
    create_before_destroy = true
  }
}

# Rule DROP tường minh, tạo sau mọi rule khác => nằm cuối (rule mới được thêm vào cuối policy)
resource "oci_network_firewall_network_firewall_policy_security_rule" "deny_all" {
  for_each                   = { for k, f in var.firewalls : k => f if f.deny_all }
  network_firewall_policy_id = oci_network_firewall_network_firewall_policy.this[each.key].id
  name                       = "deny-all-log"
  description                = "Explicit deny at the end, logged in traffic log"
  action                     = "DROP"
  condition {
    source_address      = []
    destination_address = []
    service             = []
    application         = []
    url                 = []
  }
  depends_on = [oci_network_firewall_network_firewall_policy_security_rule.this]
  lifecycle {
    create_before_destroy = true
  }
}

resource "oci_network_firewall_network_firewall" "this" {
  for_each                   = var.firewalls
  compartment_id             = var.compartment_id
  display_name               = "nfw-${each.value.name}"
  subnet_id                  = var.subnet_ids[each.key]
  ipv4address                = each.value.ipv4address
  network_firewall_policy_id = oci_network_firewall_network_firewall_policy.this[each.key].id
  freeform_tags              = var.freeform_tags

  timeouts {
    create = "90m"
    delete = "90m"
  }
  # Policy phải đủ rule trước khi gắn vào firewall
  depends_on = [
    oci_network_firewall_network_firewall_policy_security_rule.this,
    oci_network_firewall_network_firewall_policy_security_rule.deny_all,
  ]
}

# Threat log (IDS/IPS) + Traffic log (allow/deny theo rule) của từng firewall
resource "oci_logging_log" "this" {
  for_each = var.enable_logging ? merge([
    for fk, f in var.firewalls : { for c in ["threatlog", "trafficlog"] : "${fk}.${c}" => { fw = fk, cat = c } }
  ]...) : {}
  display_name       = "${each.value.cat}-nfw-${var.firewalls[each.value.fw].name}"
  log_group_id       = var.log_group_id
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = var.log_retention_days
  configuration {
    # OCI lưu giá trị này = compartment của LOG GROUP (không phải của firewall);
    # để khác đi thì lần apply sau sẽ thấy lệch và replace log.
    compartment_id = coalesce(var.log_compartment_id, var.compartment_id)
    source {
      category    = each.value.cat
      resource    = oci_network_firewall_network_firewall.this[each.value.fw].id
      service     = "ocinetworkfirewall"
      source_type = "OCISERVICE"
    }
  }
  freeform_tags = var.freeform_tags
}
