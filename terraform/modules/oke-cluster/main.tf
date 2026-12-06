# Module oke-cluster — cụm OKE kiểu production cho 1 workload trong spoke của LZ:
# - Kubernetes API endpoint PRIVATE (subnet oke-api + NSG), vào bằng OCI Bastion ở hub
# - Kubernetes secret (etcd) mã hóa bằng CMK của LZ (kms_key_id)
# - Node pool: worker private ở subnet workers-db, rải đều các fault domain, boot volume
#   mã hóa bằng CMK + mã hóa in-transit, tắt IMDSv1
# - Service type=LoadBalancer chỉ được tạo ở subnet app-lb (Private LB)
# Không cài ứng dụng: phần Kubernetes (ingress, DB, app) do script/helm đảm nhận.

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.compartment_id
}

data "oci_identity_fault_domains" "fds" {
  compartment_id      = var.compartment_id
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
}

# Image node chính thức của OKE đúng phiên bản Kubernetes (Oracle Linux, x86_64)
data "oci_containerengine_node_pool_option" "this" {
  node_pool_option_id = "all"
  compartment_id      = var.compartment_id
}

locals {
  k8s_ver = trimprefix(var.kubernetes_version, "v")
  node_images = [
    for s in data.oci_containerengine_node_pool_option.this.sources : s
    if can(regex("^Oracle-Linux-${var.node_os_version}-[0-9.]+-[0-9]+-OKE-${replace(local.k8s_ver, ".", "\\.")}-[0-9]+$", s.source_name))
  ]
  node_image_id = coalesce(var.node_image_id, try(local.node_images[0].image_id, null))
  ad            = data.oci_identity_availability_domains.ads.availability_domains[0].name
  fds           = [for f in data.oci_identity_fault_domains.fds.fault_domains : f.name]
}

resource "oci_containerengine_cluster" "this" {
  compartment_id     = var.compartment_id
  name               = "oke-${var.name}"
  kubernetes_version = var.kubernetes_version
  vcn_id             = var.vcn_id
  type               = var.cluster_type
  kms_key_id         = var.kms_key_id # mã hóa Kubernetes secret bằng CMK

  endpoint_config {
    subnet_id            = var.api_subnet_id
    nsg_ids              = var.api_nsg_ids
    is_public_ip_enabled = false
  }

  cluster_pod_network_options {
    cni_type = "FLANNEL_OVERLAY"
  }

  options {
    service_lb_subnet_ids = [var.lb_subnet_id]
    kubernetes_network_config {
      pods_cidr     = var.pods_cidr
      services_cidr = var.services_cidr
    }
    persistent_volume_config {
      freeform_tags = var.freeform_tags
    }
    service_lb_config {
      freeform_tags = var.freeform_tags
    }
  }

  freeform_tags = var.freeform_tags

  lifecycle {
    precondition {
      condition     = local.node_image_id != null
      error_message = "Không tìm thấy image OKE cho Kubernetes ${var.kubernetes_version} (Oracle Linux ${var.node_os_version})."
    }
  }
}

resource "oci_containerengine_node_pool" "this" {
  compartment_id     = var.compartment_id
  cluster_id         = oci_containerengine_cluster.this.id
  name               = "np-${var.name}"
  kubernetes_version = var.kubernetes_version
  node_shape         = var.node_shape
  ssh_public_key     = var.ssh_public_key

  node_shape_config {
    ocpus         = var.node_ocpus
    memory_in_gbs = var.node_memory_gbs
  }

  node_source_details {
    source_type             = "IMAGE"
    image_id                = local.node_image_id
    boot_volume_size_in_gbs = var.node_boot_volume_gbs
  }

  node_config_details {
    size                                = var.node_count
    nsg_ids                             = var.worker_nsg_ids
    kms_key_id                          = var.kms_key_id # boot volume mã hóa bằng CMK
    is_pv_encryption_in_transit_enabled = true
    freeform_tags                       = var.freeform_tags

    # Region 1 AD (Tokyo) => rải node qua 3 fault domain để chịu lỗi phần cứng
    placement_configs {
      availability_domain = local.ad
      subnet_id           = var.worker_subnet_id
      fault_domains       = local.fds
    }

    node_pool_pod_network_option_details {
      cni_type = "FLANNEL_OVERLAY"
    }
  }

  # Tắt IMDSv1 trên worker (chống SSRF lấy token instance principal)
  node_metadata = {
    areLegacyImdsEndpointsDisabled = "true"
  }

  initial_node_labels {
    key   = "workload"
    value = var.name
  }

  node_eviction_node_pool_settings {
    eviction_grace_duration              = "PT30M"
    is_force_delete_after_grace_duration = false
  }

  freeform_tags = var.freeform_tags

  lifecycle {
    ignore_changes = [node_source_details[0].image_id] # không thay node khi OKE ra image mới
  }
}

# ------------------------------------------------------------------ Alarm
resource "oci_monitoring_alarm" "node_not_ready" {
  count                 = var.alarm_topic_id == null ? 0 : 1
  compartment_id        = var.compartment_id
  display_name          = "alarm-${var.name}-oke-node-not-ready"
  is_enabled            = true
  metric_compartment_id = var.compartment_id
  namespace             = "oci_oke"
  # NodeState = số node ở trạng thái nodeState (docs: contengmetrics.htm); cửa sổ 1m + sum
  # cho đúng tổng node ACTIVE dù metric phát theo node hay theo cluster.
  query                 = "NodeState[1m]{clusterId = \"${oci_containerengine_cluster.this.id}\", nodeState = \"ACTIVE\"}.grouping().sum() < ${var.node_count}"
  severity              = "CRITICAL"
  pending_duration      = "PT10M"
  body                  = "Cụm OKE ${var.name}: số worker ACTIVE < ${var.node_count}"
  destinations          = [var.alarm_topic_id]
  freeform_tags         = var.freeform_tags
}
