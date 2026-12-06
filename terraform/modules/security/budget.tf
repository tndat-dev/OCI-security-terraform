# ---------------------------------------------------------------- Budget (Cost governance)
# Budget luôn đặt ở root compartment nhưng target là compartment LZ.
resource "oci_budget_budget" "this" {
  count          = var.budget == null ? 0 : 1
  compartment_id = var.tenancy_id
  display_name   = "budget-${local.name}"
  description    = "Monthly budget for ${local.name}" # API HTML-escape ký tự Unicode => giữ ASCII để tránh drift
  amount         = var.budget.monthly_amount
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [var.lz_compartment_id]
  freeform_tags  = var.freeform_tags
}

resource "oci_budget_alert_rule" "this" {
  for_each       = var.budget == null ? {} : { for t in var.budget.alert_thresholds : tostring(t.percent) => t }
  budget_id      = oci_budget_budget.this[0].id
  display_name   = "alert-${each.value.type == "FORECAST" ? "fc" : "act"}-${each.key}pct"
  type           = each.value.type
  threshold      = each.value.percent
  threshold_type = "PERCENTAGE"
  recipients     = length(var.notification_emails) > 0 ? join(",", var.notification_emails) : null
  message        = "Cost of ${local.name} reached ${each.key}% of budget (${each.value.type})"
}
