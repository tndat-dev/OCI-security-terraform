# Stack demo-labs: các lab nhỏ bổ sung ảnh cho kịch bản demo (docs/demo/KichBan_Demo_Security_OCI.md).
#   Lab A — Phát hiện và phản ứng:
#     cmp-demo-sz : Security Zone cấm bucket public, IGW, subnet public, LB public
#     cmp-demo-cg : bucket để thử cấu hình sai; Cloud Guard target (toàn tndat-lz-cmp) với
#                   responder MAKE_BUCKET_PRIVATE tự chạy; Events rule -> topic
#   Lab B — OS và workload:
#     cmp-demo-os : 1 VM Shielded (Secure Boot, Measured Boot, vTPM), không public IP,
#                   đăng ký OS Management Hub với profile Autonomous Linux 8
# Chạy: terraform init && terraform apply  (state local, provider đọc ~/.oci/config)
# Xóa:  terraform destroy. Nếu compartment báo CompartmentNotEmpty: xóa Cloud Guard target mà
#       Security Zone tự tạo trong cmp-demo-sz, rồi chạy lại.

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci  = { source = "oracle/oci", version = ">= 6.0.0, < 10.0.0" }
    time = { source = "hashicorp/time", version = ">= 0.9.0" }
  }
}

provider "oci" {
  region = var.region
}

locals {
  name = "tndat-demo"
  tags = { owner = "tndat", purpose = "security-demo" }
}

# ------------------------------------------------------------------ Compartments
resource "oci_identity_compartment" "root" {
  compartment_id = var.parent_compartment_id
  name           = "tndat-lz-cmp"
  description    = "Lab tndat: các lab nhỏ cho demo bảo mật OCI"
  enable_delete  = true
  freeform_tags  = local.tags
}

resource "oci_identity_compartment" "child" {
  for_each = {
    sz = "Lab A: compartment nằm trong Security Zone"
    cg = "Lab A: compartment ngoài zone, thử cấu hình sai cho Cloud Guard"
    os = "Lab B: VM Shielded + OS Management Hub"
  }
  compartment_id = oci_identity_compartment.root.id
  name           = "cmp-demo-${each.key}"
  description    = each.value
  enable_delete  = true
  freeform_tags  = local.tags
}

locals {
  root_id = oci_identity_compartment.root.id
  sz_id   = oci_identity_compartment.child["sz"].id
  cg_id   = oci_identity_compartment.child["cg"].id
  os_id   = oci_identity_compartment.child["os"].id
}

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.tenancy_id
}

# ------------------------------------------------------------------ IAM
resource "oci_identity_dynamic_group" "osmh" {
  compartment_id = var.tenancy_id
  name           = "dg-${local.name}-osmh"
  description    = "VM của lab B (cmp-demo-os) đăng ký OS Management Hub"
  matching_rule  = "ANY {instance.compartment.id = '${local.os_id}'}"
  freeform_tags  = local.tags
}

resource "oci_identity_policy" "demo" {
  compartment_id = local.root_id
  name           = "pol-${local.name}"
  description    = "Quyền cho Cloud Guard responder và OS Management Hub của các lab demo"
  statements = [
    # Responder MAKE_BUCKET_PRIVATE chỉ được sửa bucket trong compartment thử nghiệm
    "Allow service cloudguard to manage buckets in compartment id ${local.cg_id}",
    # VM chỉ truy cập được managed instance của chính nó
    "Allow dynamic-group ${oci_identity_dynamic_group.osmh.name} to {OSMH_MANAGED_INSTANCE_ACCESS} in compartment id ${local.os_id} where request.principal.id = target.managed-instance.id",
  ]
  freeform_tags = local.tags
}

resource "time_sleep" "iam" {
  create_duration = "60s"
  depends_on      = [oci_identity_policy.demo, oci_identity_dynamic_group.osmh]
}

# ------------------------------------------------------------------ Lab A: Security Zone
data "oci_cloud_guard_security_policies" "all" {
  compartment_id = var.tenancy_id
}

locals {
  sz_policy_by_name = {
    for p in data.oci_cloud_guard_security_policies.all.security_policy_collection[0].items : p.friendly_name => p.id
  }
  sz_policy_names = [
    "deny public_buckets",
    "deny internet_gateway",
    "deny public_subnets",
    "deny public_load_balancer",
  ]
}

resource "oci_cloud_guard_security_recipe" "demo" {
  compartment_id    = local.sz_id
  display_name      = "szr-${local.name}"
  description       = "Recipe demo: cấm bucket public, IGW, subnet public, LB public"
  security_policies = [for n in local.sz_policy_names : local.sz_policy_by_name[n]]
  freeform_tags     = local.tags
}

resource "oci_cloud_guard_security_zone" "demo" {
  compartment_id          = local.sz_id
  display_name            = "sz-${local.name}"
  security_zone_recipe_id = oci_cloud_guard_security_recipe.demo.id
  freeform_tags           = local.tags
}

# Bucket private hợp lệ trong zone: người demo thử đổi sang public để thấy bị từ chối
resource "oci_objectstorage_bucket" "sz" {
  compartment_id = local.sz_id
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = "bkt-${local.name}-in-zone"
  access_type    = "NoPublicAccess"
  freeform_tags  = local.tags
  depends_on     = [oci_cloud_guard_security_zone.demo]
}

# ------------------------------------------------------------------ Lab A: Cloud Guard
data "oci_cloud_guard_detector_recipes" "oracle" {
  compartment_id = var.tenancy_id
}

data "oci_cloud_guard_responder_recipes" "oracle" {
  compartment_id = var.tenancy_id
}

locals {
  cg_detector_ids = [
    for r in data.oci_cloud_guard_detector_recipes.oracle.detector_recipe_collection[0].items :
    r.id if r.owner == "ORACLE" && contains(["OCI Configuration Detector Recipe", "OCI Activity Detector Recipe"], r.display_name)
  ]
  cg_responder_id = one([
    for r in data.oci_cloud_guard_responder_recipes.oracle.responder_recipe_collection[0].items :
    r.id if r.owner == "ORACLE" && r.display_name == "OCI Responder Recipe"
  ])
}

# Bucket ngoài zone: người demo đổi sang public, Cloud Guard phát hiện, responder đưa về private
resource "oci_objectstorage_bucket" "cg" {
  compartment_id = local.cg_id
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = "bkt-${local.name}-misconfig"
  access_type    = "NoPublicAccess"
  freeform_tags  = local.tags
  lifecycle {
    ignore_changes = [access_type] # trạng thái public/private do demo và responder thay đổi
  }
}

resource "oci_cloud_guard_target" "demo" {
  compartment_id       = local.root_id
  display_name         = "cg-target-${local.name}"
  target_resource_id   = local.root_id
  target_resource_type = "COMPARTMENT"

  dynamic "target_detector_recipes" {
    for_each = toset(local.cg_detector_ids)
    content {
      detector_recipe_id = target_detector_recipes.value
    }
  }

  target_responder_recipes {
    responder_recipe_id = local.cg_responder_id
    responder_rules {
      responder_rule_id = "MAKE_BUCKET_PRIVATE"
      details {
        mode = "AUTOACTION" # tự khắc phục, không chờ người bấm
        # OCI bắt buộc có điều kiện khi tự chạy; giới hạn đúng bucket thử nghiệm
        condition = jsonencode({
          kind      = "SIMPLE"
          parameter = "resourceName"
          operator  = "EQUALS"
          value     = oci_objectstorage_bucket.cg.name
          valueType = "CUSTOM"
        })
      }
    }
  }

  freeform_tags = local.tags
  depends_on    = [time_sleep.iam]

  lifecycle {
    precondition {
      condition     = length(local.cg_detector_ids) == 2 && local.cg_responder_id != null
      error_message = "Không tìm thấy recipe Cloud Guard do Oracle quản lý."
    }
  }
}

# ------------------------------------------------------------------ Lab A: Events -> Notifications
resource "oci_ons_notification_topic" "demo" {
  compartment_id = local.root_id
  name           = "topic-${local.name}-security"
  description    = "Thông báo của lab demo: bucket đổi quyền, problem Cloud Guard"
  freeform_tags  = local.tags
}

resource "oci_ons_subscription" "email" {
  count          = var.notification_email == "" ? 0 : 1
  compartment_id = local.root_id
  topic_id       = oci_ons_notification_topic.demo.id
  protocol       = "EMAIL"
  endpoint       = var.notification_email
  freeform_tags  = local.tags
}

resource "oci_events_rule" "demo" {
  compartment_id = local.root_id
  display_name   = "evt-${local.name}-security"
  description    = "Bucket đổi cấu hình và problem Cloud Guard trong tndat-lz-cmp"
  is_enabled     = true
  condition = jsonencode({
    eventType = [
      "com.oraclecloud.objectstorage.updatebucket",
      "com.oraclecloud.cloudguard.problemdetected",
      "com.oraclecloud.cloudguard.problemremediated",
    ]
  })
  actions {
    actions {
      action_type = "ONS"
      is_enabled  = true
      topic_id    = oci_ons_notification_topic.demo.id
    }
  }
  freeform_tags = local.tags
}

# ------------------------------------------------------------------ Lab B: mạng tối thiểu
data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

resource "oci_core_vcn" "os" {
  compartment_id = local.os_id
  display_name   = "vcn-${local.name}-os"
  cidr_blocks    = [var.vcn_cidr]
  dns_label      = "demoos"
  freeform_tags  = local.tags
}

resource "oci_core_service_gateway" "os" {
  compartment_id = local.os_id
  vcn_id         = oci_core_vcn.os.id
  display_name   = "sgw-${local.name}-os"
  services {
    service_id = data.oci_core_services.all.services[0].id
  }
  freeform_tags = local.tags
}

resource "oci_core_route_table" "os" {
  compartment_id = local.os_id
  vcn_id         = oci_core_vcn.os.id
  display_name   = "rt-${local.name}-os-private"
  route_rules {
    destination       = data.oci_core_services.all.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.os.id
    description       = "Oracle Services Network (Cloud Agent, OS Management Hub, yum) qua Service Gateway"
  }
  freeform_tags = local.tags
}

resource "oci_core_security_list" "os" {
  compartment_id = local.os_id
  vcn_id         = oci_core_vcn.os.id
  display_name   = "sl-${local.name}-os-private"
  egress_security_rules {
    destination      = data.oci_core_services.all.services[0].cidr_block
    destination_type = "SERVICE_CIDR_BLOCK"
    protocol         = "6"
    description      = "HTTPS tới Oracle Services Network"
    tcp_options {
      min = 443
      max = 443
    }
  }
  freeform_tags = local.tags
}

resource "oci_core_subnet" "os" {
  compartment_id             = local.os_id
  vcn_id                     = oci_core_vcn.os.id
  display_name               = "sn-${local.name}-os-private"
  cidr_block                 = cidrsubnet(var.vcn_cidr, 4, 0)
  dns_label                  = "priv"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.os.id
  security_list_ids          = [oci_core_security_list.os.id]
  freeform_tags              = local.tags
}

# ------------------------------------------------------------------ Lab B: VM Shielded + OS Management Hub
data "oci_os_management_hub_profiles" "al8" {
  compartment_id              = var.tenancy_id
  display_name                = [var.osmh_profile_name]
  is_service_provided_profile = true
}

locals {
  osmh_profile_id = one(data.oci_os_management_hub_profiles.al8.profile_collection[0].items[*].id)
}

module "vm" {
  source              = "../../modules/workload-vm"
  name                = "${local.name}-os"
  compartment_id      = local.os_id
  subnet_id           = oci_core_subnet.os.id
  image_id            = var.image_id
  ocpus               = 1
  memory_gbs          = 8
  ssh_public_key      = var.ssh_public_key
  user_data           = "#cloud-config\n{}\n"
  extra_agent_plugins = ["OS Management Hub Agent"]
  # Tag OsmhProfile: cách đăng ký OS Management Hub không qua console (tài liệu OSMH)
  freeform_tags = merge(local.tags, { OsmhProfile = local.osmh_profile_id })
  depends_on    = [time_sleep.iam]
}
