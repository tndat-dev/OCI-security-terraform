# Bản trước chạy AIMS trên 1 VM (module workload-vm gồm cả LB/WAF). Chuyển LB/WAF sang
# module public-ingress mà KHÔNG tạo lại => giữ nguyên IP public, chứng chỉ, WAF, log.
moved {
  from = module.aims.tls_private_key.lb
  to   = module.ingress.tls_private_key.lb
}
moved {
  from = module.aims.tls_self_signed_cert.lb
  to   = module.ingress.tls_self_signed_cert.lb
}
moved {
  from = module.aims.oci_load_balancer_load_balancer.this
  to   = module.ingress.oci_load_balancer_load_balancer.this
}
moved {
  from = module.aims.oci_load_balancer_backend_set.app
  to   = module.ingress.oci_load_balancer_backend_set.app
}
moved {
  from = module.aims.oci_load_balancer_certificate.self_signed
  to   = module.ingress.oci_load_balancer_certificate.self_signed
}
moved {
  from = module.aims.oci_load_balancer_listener.http
  to   = module.ingress.oci_load_balancer_listener.http
}
moved {
  from = module.aims.oci_load_balancer_listener.https
  to   = module.ingress.oci_load_balancer_listener.https
}
moved {
  from = module.aims.oci_waf_web_app_firewall_policy.this
  to   = module.ingress.oci_waf_web_app_firewall_policy.this
}
moved {
  from = module.aims.oci_waf_web_app_firewall.this
  to   = module.ingress.oci_waf_web_app_firewall.this
}
moved {
  from = module.aims.oci_logging_log.service
  to   = module.ingress.oci_logging_log.service
}
moved {
  from = module.aims.oci_monitoring_alarm.lb_unhealthy
  to   = module.ingress.oci_monitoring_alarm.lb_unhealthy
}
