# Stack vss-test: mô hình tối thiểu để kiểm chứng Vulnerability Scanning Service (VSS).
#   1 VCN + 1 subnet private, chỉ ra ngoài qua Service Gateway (Oracle Cloud Agent gửi kết quả quét)
#   1 VM Oracle Linux 8 (module workload-vm: Shielded, IMDSv2, không public IP, bật plugin VSS)
#   Policy cho dịch vụ VSS + scan recipe + scan target trỏ vào compartment chứa VM
# Chạy: terraform init && terraform apply  (state local, provider đọc ~/.oci/config)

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
  name = "tndat-vss-test"
  tags = { owner = "tndat", purpose = "vss-test" }
}

# ------------------------------------------------------------------ Mạng tối thiểu
data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

resource "oci_core_vcn" "this" {
  compartment_id = var.compartment_id
  display_name   = "vcn-${local.name}"
  cidr_blocks    = [var.vcn_cidr]
  dns_label      = "vsstest"
  freeform_tags  = local.tags
}

resource "oci_core_service_gateway" "this" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "sgw-${local.name}"
  services {
    service_id = data.oci_core_services.all.services[0].id
  }
  freeform_tags = local.tags
}

resource "oci_core_route_table" "private" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "rt-${local.name}-private"
  route_rules {
    destination       = data.oci_core_services.all.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.this.id
    description       = "Oracle Services Network (agent, yum) qua Service Gateway"
  }
  freeform_tags = local.tags
}

# Không có ingress; egress chỉ tới Oracle Services Network
resource "oci_core_security_list" "private" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.this.id
  display_name   = "sl-${local.name}-private"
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

resource "oci_core_subnet" "private" {
  compartment_id             = var.compartment_id
  vcn_id                     = oci_core_vcn.this.id
  display_name               = "sn-${local.name}-private"
  cidr_block                 = cidrsubnet(var.vcn_cidr, 4, 0)
  dns_label                  = "priv"
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.private.id
  security_list_ids          = [oci_core_security_list.private.id]
  freeform_tags              = local.tags
}

# ------------------------------------------------------------------ VM cần quét
module "vm" {
  source         = "../../modules/workload-vm"
  name           = local.name
  compartment_id = var.compartment_id
  subnet_id      = oci_core_subnet.private.id
  image_id       = var.image_id
  ocpus          = 1
  memory_gbs     = 8
  ssh_public_key = var.ssh_public_key
  user_data      = "#cloud-config\n{}\n"
  freeform_tags  = local.tags
}

# ------------------------------------------------------------------ Vulnerability Scanning
resource "oci_identity_policy" "vss" {
  compartment_id = var.compartment_id
  name           = "pol-${local.name}"
  description    = "Quyền cho Vulnerability Scanning Service quét compute của lab vss-test"
  statements = [
    "Allow service vulnerability-scanning-service to manage instances in compartment id ${var.compartment_id}",
    "Allow service vulnerability-scanning-service to read compartments in compartment id ${var.compartment_id}",
    "Allow service vulnerability-scanning-service to read vnics in compartment id ${var.compartment_id}",
    "Allow service vulnerability-scanning-service to read vnic-attachments in compartment id ${var.compartment_id}",
  ]
  freeform_tags = local.tags
}

# IAM cần thời gian lan truyền trước khi tạo target
resource "time_sleep" "iam" {
  create_duration = "90s"
  depends_on      = [oci_identity_policy.vss]
}

resource "oci_vulnerability_scanning_host_scan_recipe" "this" {
  compartment_id = var.compartment_id
  display_name   = "vss-recipe-${local.name}"
  port_settings {
    scan_level = "NONE" # VM không có public IP => không quét cổng từ Internet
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
  freeform_tags = local.tags
}

resource "oci_vulnerability_scanning_host_scan_target" "this" {
  compartment_id        = var.compartment_id
  display_name          = "vss-target-${local.name}"
  host_scan_recipe_id   = oci_vulnerability_scanning_host_scan_recipe.this.id
  target_compartment_id = var.compartment_id
  instance_ids          = [module.vm.instance_id]
  freeform_tags         = local.tags
  depends_on            = [time_sleep.iam]
}
