# Module public-ingress — điểm vào Internet của 1 workload: Public Load Balancer (ở subnet
# public-lb của Hub) + chứng chỉ + listener HTTP/HTTPS + WAF (OWASP, rate limit, allowlist
# đường dẫn quản trị) + log LB/WAF + alarm backend unhealthy.
# Backend là danh sách IP:port (VM private hoặc Private LB của OKE trong spoke).

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = { source = "oracle/oci" }
    tls = { source = "hashicorp/tls" }
  }
}

# ------------------------------------------------------------------ Load Balancer
resource "tls_private_key" "lb" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

# Lab: chứng chỉ tự ký (production: OCI Certificates hoặc CA công khai)
resource "tls_self_signed_cert" "lb" {
  private_key_pem       = tls_private_key.lb.private_key_pem
  validity_period_hours = 24 * 365
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  subject {
    common_name  = "${var.name}.lab.local"
    organization = "LZ lab"
  }
}

resource "oci_load_balancer_load_balancer" "this" {
  compartment_id             = var.compartment_id
  display_name               = "lb-${var.name}"
  shape                      = "flexible"
  subnet_ids                 = [var.lb_subnet_id]
  network_security_group_ids = var.lb_nsg_ids
  is_private                 = false
  shape_details {
    minimum_bandwidth_in_mbps = 10
    maximum_bandwidth_in_mbps = var.lb_max_mbps
  }
  freeform_tags = var.freeform_tags
}

resource "oci_load_balancer_backend_set" "app" {
  load_balancer_id = oci_load_balancer_load_balancer.this.id
  name             = "bs-app"
  policy           = "ROUND_ROBIN"
  health_checker {
    protocol          = "HTTP"
    port              = var.backend_port
    url_path          = var.health_path
    return_code       = 200
    interval_ms       = 10000
    timeout_in_millis = 3000
    retries           = 3
  }
}

# Backend theo IP: VM private, hoặc Private LB của OKE ở spoke (đi qua DRG / FW-INT khi Hub A)
resource "oci_load_balancer_backend" "app" {
  for_each         = { for b in var.backends : "${b.ip}:${b.port}" => b }
  load_balancer_id = oci_load_balancer_load_balancer.this.id
  backendset_name  = oci_load_balancer_backend_set.app.name
  ip_address       = each.value.ip
  port             = each.value.port
}

resource "oci_load_balancer_certificate" "self_signed" {
  load_balancer_id   = oci_load_balancer_load_balancer.this.id
  certificate_name   = "cert-${var.name}"
  public_certificate = tls_self_signed_cert.lb.cert_pem
  private_key        = tls_private_key.lb.private_key_pem
  lifecycle {
    create_before_destroy = true
  }
}

resource "oci_load_balancer_listener" "http" {
  load_balancer_id         = oci_load_balancer_load_balancer.this.id
  name                     = "http"
  default_backend_set_name = oci_load_balancer_backend_set.app.name
  port                     = 80
  protocol                 = "HTTP"
}

resource "oci_load_balancer_listener" "https" {
  load_balancer_id         = oci_load_balancer_load_balancer.this.id
  name                     = "https"
  default_backend_set_name = oci_load_balancer_backend_set.app.name
  port                     = 443
  protocol                 = "HTTP"
  ssl_configuration {
    certificate_name        = oci_load_balancer_certificate.self_signed.certificate_name
    protocols               = ["TLSv1.2"]
    cipher_suite_name       = "oci-modern-ssl-cipher-suite-v1"
    verify_peer_certificate = false
  }
}

# ------------------------------------------------------------------ WAF
resource "oci_waf_web_app_firewall_policy" "this" {
  count          = var.waf == null ? 0 : 1
  compartment_id = var.compartment_id
  display_name   = "wafp-${var.name}"

  actions {
    name = "allow"
    type = "ALLOW"
  }
  actions {
    name = "check"
    type = "CHECK"
  }
  actions {
    name = "block-403"
    type = "RETURN_HTTP_RESPONSE"
    code = 403
    body {
      type = "STATIC_TEXT"
      text = "{\"error\":\"blocked by WAF\"}"
    }
    headers {
      name  = "Content-Type"
      value = "application/json"
    }
  }
  actions {
    name = "rate-429"
    type = "RETURN_HTTP_RESPONSE"
    code = 429
    body {
      type = "STATIC_TEXT"
      text = "{\"error\":\"too many requests\"}"
    }
  }

  # Access control: đường dẫn quản trị chỉ mở cho IP quản trị
  request_access_control {
    default_action_name = "allow"
    dynamic "rules" {
      for_each = var.waf.admin_paths
      content {
        name               = "admin-${replace(trim(rules.value, "/"), "/", "-")}-allowlist"
        type               = "ACCESS_CONTROL"
        action_name        = "block-403"
        condition_language = "JMESPATH"
        # Hàm IP của OCI WAF: address_in(ip, ['cidr', ...]) — xem docs "Understanding Conditions"
        condition = format("i_starts_with(http.request.url.path, '%s') && !address_in(connection.source.address, [%s])",
        rules.value, join(", ", [for c in var.waf.admin_cidrs : "'${c}'"]))
      }
    }
  }

  # Rate limit chống brute-force/DoS lớp 7 theo IP
  request_rate_limiting {
    rules {
      name        = "per-ip-limit"
      type        = "REQUEST_RATE_LIMITING"
      action_name = "rate-429"
      configurations {
        period_in_seconds          = 60
        requests_limit             = var.waf.rate_limit_per_minute
        action_duration_in_seconds = 60
      }
    }
  }

  # Protection rules (OWASP CRS do Oracle quản lý)
  request_protection {
    rules {
      name                       = "owasp-core"
      type                       = "PROTECTION"
      action_name                = var.waf.mode == "BLOCK" ? "block-403" : "check"
      is_body_inspection_enabled = true
      dynamic "protection_capabilities" {
        for_each = var.waf.protection_capabilities
        content {
          key     = protection_capabilities.value.key
          version = protection_capabilities.value.version
        }
      }
    }
  }

  freeform_tags = var.freeform_tags
}

resource "oci_waf_web_app_firewall" "this" {
  count                      = var.waf == null ? 0 : 1
  compartment_id             = var.compartment_id
  display_name               = "waf-${var.name}"
  backend_type               = "LOAD_BALANCER"
  load_balancer_id           = oci_load_balancer_load_balancer.this.id
  web_app_firewall_policy_id = oci_waf_web_app_firewall_policy.this[0].id
  freeform_tags              = var.freeform_tags
}

# ------------------------------------------------------------------ Logging
locals {
  service_logs = merge(
    {
      lb-access = { service = "loadbalancer", category = "access", resource = oci_load_balancer_load_balancer.this.id }
      lb-error  = { service = "loadbalancer", category = "error", resource = oci_load_balancer_load_balancer.this.id }
    },
    var.waf == null ? {} : {
      waf = { service = "waf", category = "all", resource = oci_waf_web_app_firewall.this[0].id }
    }
  )
}

resource "oci_logging_log" "service" {
  for_each           = var.log_group_id == null ? {} : local.service_logs
  display_name       = "${each.key}-${var.name}"
  log_group_id       = var.log_group_id
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = 30
  configuration {
    source {
      category    = each.value.category
      resource    = each.value.resource
      service     = each.value.service
      source_type = "OCISERVICE"
    }
  }
  freeform_tags = var.freeform_tags
}

# ------------------------------------------------------------------ Alarms
resource "oci_monitoring_alarm" "lb_unhealthy" {
  count                 = var.alarm_topic_id == null ? 0 : 1
  compartment_id        = var.compartment_id
  display_name          = "alarm-${var.name}-lb-unhealthy-backend"
  is_enabled            = true
  metric_compartment_id = var.compartment_id
  namespace             = "oci_lbaas"
  query                 = "UnHealthyBackendServers[1m]{resourceId = \"${oci_load_balancer_load_balancer.this.id}\"}.max() > 0"
  severity              = "CRITICAL"
  pending_duration      = "PT5M"
  body                  = "Backend của ${var.name} không healthy sau LB"
  destinations          = [var.alarm_topic_id]
  freeform_tags         = var.freeform_tags
}
