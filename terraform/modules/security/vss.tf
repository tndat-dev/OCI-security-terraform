# ---------------------------------------------------------------- Vulnerability Scanning
resource "oci_identity_policy" "vss" {
  count          = length(var.vss_target_compartment_ids) > 0 ? 1 : 0
  compartment_id = var.policy_compartment_id
  name           = "pol-${local.name}-vss-service"
  description    = "Quyền cho Vulnerability Scanning Service quét compute trong LZ"
  statements = flatten([
    for id in values(var.vss_target_compartment_ids) : [
      "Allow service vulnerability-scanning-service to manage instances in compartment id ${id}",
      "Allow service vulnerability-scanning-service to read compartments in compartment id ${id}",
      "Allow service vulnerability-scanning-service to read vnics in compartment id ${id}",
      "Allow service vulnerability-scanning-service to read vnic-attachments in compartment id ${id}",
    ]
  ])
  freeform_tags = var.freeform_tags
}

resource "oci_vulnerability_scanning_host_scan_recipe" "this" {
  count          = length(var.vss_target_compartment_ids) > 0 ? 1 : 0
  compartment_id = var.security_compartment_id
  display_name   = "vss-recipe-${local.name}"

  port_settings {
    scan_level = "STANDARD"
  }
  agent_settings {
    scan_level = "STANDARD"
    agent_configuration {
      vendor = "OCI"
      cis_benchmark_settings {
        scan_level = "MEDIUM"
      }
    }
  }
  schedule {
    type = "DAILY"
  }
  freeform_tags = var.freeform_tags
}

resource "oci_vulnerability_scanning_host_scan_target" "this" {
  for_each              = var.vss_target_compartment_ids
  compartment_id        = var.security_compartment_id
  display_name          = "vss-target-${local.name}-${each.key}"
  host_scan_recipe_id   = oci_vulnerability_scanning_host_scan_recipe.this[0].id
  target_compartment_id = each.value
  freeform_tags         = var.freeform_tags
  depends_on            = [time_sleep.iam_propagation]
}
