# Module workload-vm — 1 ứng dụng chạy trên compute private (Shielded VM, CMK, IMDSv2,
# không public IP) + alarm CPU. Publish ra Internet bằng module public-ingress
# (backends = [{ ip = module.<vm>.private_ip, port = ... }]).
# Không biết gì về ứng dụng cụ thể: nội dung cài đặt truyền qua var.user_data.

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.compartment_id
}

data "oci_core_images" "ubuntu" {
  compartment_id           = var.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = var.ubuntu_version
  shape                    = var.shape
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

locals {
  image_id = coalesce(var.image_id, data.oci_core_images.ubuntu.images[0].id)
}

# ------------------------------------------------------------------ Compute
resource "oci_core_instance" "this" {
  compartment_id      = var.compartment_id
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  display_name        = "vm-${var.name}"
  shape               = var.shape

  shape_config {
    ocpus         = var.ocpus
    memory_in_gbs = var.memory_gbs
  }

  source_details {
    source_type             = "image"
    source_id               = local.image_id
    boot_volume_size_in_gbs = var.boot_volume_gbs
    kms_key_id              = var.boot_volume_kms_key_id # boot volume mã hóa bằng CMK trong Vault
  }

  create_vnic_details {
    subnet_id        = var.subnet_id
    assign_public_ip = false # chỉ private IP; vào quản trị qua OCI Bastion
    nsg_ids          = var.nsg_ids
    hostname_label   = replace(var.name, "-", "")
  }

  # Shielded instance: Secure Boot + Measured Boot + vTPM
  platform_config {
    type                               = "AMD_VM"
    is_secure_boot_enabled             = true
    is_measured_boot_enabled           = true
    is_trusted_platform_module_enabled = true
  }

  # Tắt IMDSv1 (chỉ cho phép /opc/v2 có header) — chống SSRF lấy token instance principal
  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  is_pv_encryption_in_transit_enabled = true

  agent_config {
    is_management_disabled = false
    is_monitoring_disabled = false
    plugins_config {
      name          = "Bastion"
      desired_state = "ENABLED"
    }
    plugins_config {
      name          = "Vulnerability Scanning"
      desired_state = "ENABLED"
    }
    plugins_config {
      name          = "Compute Instance Monitoring"
      desired_state = "ENABLED"
    }
    dynamic "plugins_config" {
      for_each = toset(var.extra_agent_plugins)
      content {
        name          = plugins_config.value
        desired_state = "ENABLED"
      }
    }
  }

  metadata = {
    ssh_authorized_keys = var.ssh_public_key
    user_data           = base64encode(var.user_data)
  }

  freeform_tags = var.freeform_tags

  lifecycle {
    ignore_changes = [source_details[0].source_id] # không tạo lại VM khi có image mới
  }
}

# ------------------------------------------------------------------ Alarms
resource "oci_monitoring_alarm" "cpu" {
  count                 = var.alarm_topic_id == null ? 0 : 1
  compartment_id        = var.compartment_id
  display_name          = "alarm-${var.name}-cpu-high"
  is_enabled            = true
  metric_compartment_id = var.compartment_id
  namespace             = "oci_computeagent"
  query                 = "CpuUtilization[5m]{resourceId = \"${oci_core_instance.this.id}\"}.mean() > 85"
  severity              = "WARNING"
  pending_duration      = "PT10M"
  body                  = "CPU của vm-${var.name} > 85% trong 10 phút"
  destinations          = [var.alarm_topic_id]
  freeform_tags         = var.freeform_tags
}
