# Sinh toàn bộ topology (compartment, VCN, IAM) từ var.workloads.
locals {
  env    = var.lz_env                    # lzp
  label  = var.service_label             # tndat
  prefix = "${local.label}-${local.env}" # tndat-lzp  (tên tài nguyên)
  tags   = { lz = local.prefix, "managed-by" = "terraform" }

  # Hub firewall (OE Hub A)
  fw_on    = var.enable_hub_firewall
  fw_route = var.enable_hub_firewall && var.hub_firewall_routing
  fw_ip_id = { for k, d in data.oci_core_private_ips.fw : k => d.private_ips[0].id }

  # Danh sách phẳng workload-environment: key "aims-prod"
  wles = merge([
    for wk, w in var.workloads : {
      for ek, e in w.environments : "${wk}-${ek}" => merge(e, { wl = wk, env = ek, wl_desc = w.description })
    }
  ]...)

  # ------------------------------------------------------------ Compartments
  # Cấu trúc (rút gọn từ HLD "2. COMPARTMENT (L5)"):
  # tndat-lz-cmp
  # ├── cmp-lzp-security   (Vault, Log, Topic, Bastion, Security Zone)
  # ├── cmp-lzp-network    (Hub VCN, DRG)
  # ├── cmp-lzp-platform   (dịch vụ nền tảng dùng chung — dự phòng)
  # └── cmp-lzp-<wl>
  #     └── cmp-lzp-<wl>-<env>
  #         ├── cmp-lzp-<wl>-<env>-network  (spoke VCN)
  #         └── cmp-lzp-<wl>-<env>-project  (compute, LB, WAF của ứng dụng)
  base_compartments = {
    security = { name = "cmp-${local.env}-security", description = "LZ shared security: vault, logging, bastion, security zone", parent_key = null }
    network  = { name = "cmp-${local.env}-network", description = "LZ shared network: hub VCN, DRG", parent_key = null }
    platform = { name = "cmp-${local.env}-platform", description = "LZ shared platform services", parent_key = null }
  }
  wl_compartments = {
    for wk, w in var.workloads : "wl-${wk}" => {
      name = "cmp-${local.env}-${wk}", description = "Workload/OE ${w.description}", parent_key = null
    }
  }
  wle_compartments = merge([
    for k, e in local.wles : {
      "${k}" = {
        name = "cmp-${local.env}-${k}", description = "${e.wl_desc} - ${e.env}", parent_key = "wl-${e.wl}"
      }
      "${k}-network" = {
        name = "cmp-${local.env}-${k}-network", description = "Network ${k} (spoke VCN)", parent_key = k
      }
      "${k}-project" = {
        name = "cmp-${local.env}-${k}-project", description = "Project ${k} (compute, LB, WAF)", parent_key = k
      }
    }
  ]...)
  compartments = merge(local.base_compartments, local.wl_compartments, local.wle_compartments)

  cmp = module.compartments.ids

  # ------------------------------------------------------------ Network
  spoke_cidrs = { for k, e in local.wles : k => e.vcn_cidr }
  platform_on = var.platform_vcn != null
  # Mọi VCN nằm sau DRG (platform + spoke): hub tới chúng qua DRG (Hub E) hoặc qua FW-INT (Hub A)
  drg_vcns = merge(local.platform_on ? { platform = var.platform_vcn.cidr } : {}, local.spoke_cidrs)

  spoke_app_lb_cidrs = [for k, e in local.wles : e.subnets.app_lb]
  spoke_worker_cidrs = [for k, e in local.wles : e.subnets.workers_db]
  spoke_api_cidrs    = [for k, e in local.wles : e.subnets.oke_api]
  # Subnet hub dùng chung route table VCN_RT_HUB_MGMT (HLD: mgmt, monitoring, dns)
  hub_internal = { dns = var.hub_subnets.dns, mgmt = var.hub_subnets.mgmt, monitoring = var.hub_subnets.monitoring }

  icmp_base = [
    { protocol = "icmp", peer = "0.0.0.0/0", icmp_type = 3, icmp_code = 4, description = "Path MTU discovery" },
    { protocol = "icmp", peer = "10.0.0.0/8", icmp_type = 3, description = "Destination unreachable (nội bộ)" },
  ]

  # Tới các VCN sau DRG: Hub A qua FW-INT (target id), Hub E thẳng DRG
  to_drg_vcns = [for k, c in local.drg_vcns : local.fw_route ?
    { destination = c, target = "id", network_entity_id = local.fw_ip_id["int"], description = "${k} qua FW-INT" } :
    { destination = c, target = "drg", network_entity_id = null, description = "${k} qua DRG" }
  ]
  fw_int_ingress = { for k, c in merge(local.hub_internal, local.drg_vcns) : k => c } # nguồn quay về/đi qua FW-INT

  hub_vcn = {
    hub = {
      compartment_id      = local.cmp["network"]
      name                = "vcn-${local.env}-hub"
      cidr_blocks         = [var.hub_vcn_cidr]
      dns_label           = "${local.env}hub"
      create_igw          = true
      create_natgw        = true
      create_sgw          = true
      attach_to_drg       = true
      drg_route_table_key = "hub"
      route_tables = merge({
        public = {
          name = "rt-${local.env}-hub-public-lb" # HLD VCN_RT_HUB_LB
          rules = concat(
            [local.fw_route ?
              { destination = "0.0.0.0/0", target = "id", network_entity_id = local.fw_ip_id["dmz"], description = "Internet qua FW-DMZ" } :
            { destination = "0.0.0.0/0", target = "igw", network_entity_id = null, description = "Internet" }],
            local.to_drg_vcns
          )
        }
        private = {
          name = "rt-${local.env}-hub-mgmt" # HLD VCN_RT_HUB_MGMT (mgmt, dns, monitoring)
          rules = local.fw_route ? [
            # Hub A: mọi traffic (Internet + platform + spoke) qua FW-INT
            { destination = "0.0.0.0/0", target = "id", network_entity_id = local.fw_ip_id["int"], description = "Internet + platform + spoke qua FW-INT" },
            { target = "sgw", description = "Oracle Services Network" },
            ] : concat(
            [{ destination = "0.0.0.0/0", target = "natgw", description = "Egress qua NAT" },
            { target = "sgw", description = "Oracle Services Network" }],
            local.to_drg_vcns
          )
        }
        }, local.fw_on ? {
        fw-dmz = {
          name  = "rt-${local.env}-hub-fw-dmz" # HLD VCN_RT_HUB_DMZ
          rules = [{ destination = "0.0.0.0/0", target = "igw", description = "FW-DMZ -> Internet" }]
        }
        fw-int = {
          name = "rt-${local.env}-hub-fw-int" # HLD VCN_RT_HUB_INTERNAL
          rules = concat(
            [{ destination = "0.0.0.0/0", target = "natgw", description = "FW-INT -> NAT -> Internet" }],
            [for k, c in local.drg_vcns : { destination = c, target = "drg", description = "FW-INT -> ${k}" }]
          )
        }
      } : {})

      # Ingress route table của IGW / NAT / DRG attachment (HLD VCN_RT_HUB_IGW/NATGW/INGRESS).
      # LUÔN tồn tại và luôn gắn vào gateway; khi không có firewall thì RỖNG (= không chuyển hướng).
      # Lý do: route_table_id của gateway là Optional+Computed, đặt null KHÔNG gỡ được bảng ra,
      # nên nếu xóa bảng lúc tắt Hub A thì OCI từ chối (bảng còn đang gắn vào IGW/NAT/DRG).
      ingress_route_tables = {
        igw = {
          name  = "rt-${local.env}-hub-igw-ingress"
          rules = local.fw_route ? [{ destination = var.hub_subnets.public_lb, network_entity_id = local.fw_ip_id["dmz"], description = "Internet -> Public LB qua FW-DMZ" }] : []
        }
        natgw = {
          name = "rt-${local.env}-hub-natgw-ingress"
          rules = !local.fw_route ? [] : [
            for k, c in merge(local.hub_internal, local.drg_vcns) : { destination = c, network_entity_id = local.fw_ip_id["int"], description = "Return -> ${k} qua FW-INT" }
          ]
        }
        drg = {
          name = "rt-${local.env}-hub-drg-ingress"
          rules = !local.fw_route ? [] : concat(
            [
              { destination = "0.0.0.0/0", network_entity_id = local.fw_ip_id["int"], description = "Platform/spoke -> Internet qua FW-INT" },
              { destination = var.hub_subnets.public_lb, network_entity_id = local.fw_ip_id["int"], description = "-> Public LB (return) qua FW-INT" },
            ],
            [for k, c in merge(local.hub_internal, local.drg_vcns) : { destination = c, network_entity_id = local.fw_ip_id["int"], description = "-> ${k} qua FW-INT" }]
          )
        }
      }
      igw_route_table_key         = "igw"
      natgw_route_table_key       = "natgw"
      drg_ingress_route_table_key = "drg"
      security_lists = merge({
        base = { name = "sl-${local.env}-hub-base", ingress = local.icmp_base }
        mgmt = {
          name    = "sl-${local.env}-hub-mgmt"
          ingress = local.icmp_base
          # Bastion không gắn được NSG => giới hạn egress ở security list
          egress = concat(
            [for c in local.spoke_worker_cidrs : { protocol = "tcp", peer = c, port_min = 22, description = "Bastion -> SSH worker node" }],
            [for c in local.spoke_api_cidrs : { protocol = "tcp", peer = c, port_min = 6443, description = "Bastion -> Kubernetes API (kubectl)" }]
          )
        }
        dns = {
          name = "sl-${local.env}-hub-dns"
          ingress = concat(local.icmp_base, flatten([for k, c in merge({ hub = var.hub_vcn_cidr }, local.drg_vcns) : [
            { protocol = "udp", peer = c, port_min = 53, description = "DNS query từ ${k}" },
            { protocol = "tcp", peer = c, port_min = 53, description = "DNS query (TCP) từ ${k}" },
          ]]))
          egress = [
            { protocol = "udp", peer = "10.0.0.0/8", port_min = 53, description = "Forward DNS nội bộ / on-prem" },
            { protocol = "tcp", peer = "10.0.0.0/8", port_min = 53, description = "Forward DNS nội bộ / on-prem (TCP)" },
          ]
        }
        monitoring = {
          name    = "sl-${local.env}-hub-monitoring"
          ingress = local.icmp_base
          egress = [
            { protocol = "tcp", peer = "osn", description = "Monitoring/Logging Analytics qua SGW" },
            { protocol = "tcp", peer = "0.0.0.0/0", port_min = 443, description = "HTTPS ra ngoài (qua FW-INT khi Hub A)" },
          ]
        }
        }, local.fw_on ? {
        # Firewall tự lọc theo policy; SL chỉ mở đúng luồng đi qua firewall (không mở 22/3389 từ Internet — CIS 2.1)
        fw-dmz = {
          name = "sl-${local.env}-hub-fw-dmz"
          ingress = concat(local.icmp_base, [
            { protocol = "tcp", peer = "0.0.0.0/0", port_min = 80, description = "Internet -> LB (HTTP) qua FW-DMZ" },
            { protocol = "tcp", peer = "0.0.0.0/0", port_min = 443, description = "Internet -> LB (HTTPS) qua FW-DMZ" },
            { protocol = "all", peer = var.hub_subnets.public_lb, description = "LB -> Internet (return) qua FW-DMZ" },
          ])
          egress = [{ protocol = "all", peer = "0.0.0.0/0", description = "FW-DMZ chuyển tiếp" }]
        }
        fw-int = {
          name = "sl-${local.env}-hub-fw-int"
          ingress = concat(local.icmp_base,
            [{ protocol = "all", peer = var.hub_vcn_cidr, description = "Hub -> FW-INT" }],
          [for k, c in local.drg_vcns : { protocol = "all", peer = c, description = "${k} -> FW-INT" }])
          egress = [{ protocol = "all", peer = "0.0.0.0/0", description = "FW-INT chuyển tiếp" }]
        }
      } : {})
      nsgs = {
        public-lb = {
          name = "nsg-${local.env}-hub-public-lb"
          rules = concat(
            [
              { direction = "INGRESS", protocol = "tcp", peer = "0.0.0.0/0", port_min = 80, description = "HTTP từ Internet" },
              { direction = "INGRESS", protocol = "tcp", peer = "0.0.0.0/0", port_min = 443, description = "HTTPS từ Internet" },
            ],
            flatten([for k, e in local.wles : [
              for p in e.app_ports : { direction = "EGRESS", protocol = "tcp", peer = e.subnets.app_lb, port_min = p, description = "Public LB -> Private LB ${k}" }
            ]])
          )
        }
      }
      subnets = merge({
        public-lb = {
          name   = "sn-${local.env}-hub-public-lb", cidr = var.hub_subnets.public_lb, dns_label = "publb"
          public = true, route_table_key = "public", security_list_keys = ["base"]
        }
        dns = {
          name   = "sn-${local.env}-hub-dns", cidr = var.hub_subnets.dns, dns_label = "dns"
          public = false, route_table_key = "private", security_list_keys = ["dns"]
        }
        mgmt = {
          name   = "sn-${local.env}-hub-mgmt", cidr = var.hub_subnets.mgmt, dns_label = "mgmt"
          public = false, route_table_key = "private", security_list_keys = ["mgmt"]
        }
        monitoring = {
          name   = "sn-${local.env}-hub-monitoring", cidr = var.hub_subnets.monitoring, dns_label = "monitoring"
          public = false, route_table_key = "private", security_list_keys = ["monitoring"]
        }
        }, local.fw_on ? {
        # OE Hub A: subnet FW-DMZ là public subnet nhưng firewall chỉ có private IP
        fw-dmz = {
          name   = "sn-${local.env}-hub-fw-dmz", cidr = var.hub_fw_subnets.dmz_cidr, dns_label = "fwdmz"
          public = true, route_table_key = "fw-dmz", security_list_keys = ["fw-dmz"]
        }
        fw-int = {
          name   = "sn-${local.env}-hub-fw-int", cidr = var.hub_fw_subnets.int_cidr, dns_label = "fwint"
          public = false, route_table_key = "fw-int", security_list_keys = ["fw-int"]
        }
      } : {})
    }
  }

  # VCN platform (HLD vcn-lzp-platform): dịch vụ dùng chung (CI/CD, observability, shared-svc)
  platform_vcns = local.platform_on ? {
    platform = {
      compartment_id      = local.cmp["platform"]
      name                = "vcn-${local.env}-platform"
      cidr_blocks         = [var.platform_vcn.cidr]
      dns_label           = "${local.env}platform"
      create_natgw        = !local.fw_route || var.keep_spoke_natgw
      create_sgw          = true
      attach_to_drg       = true
      drg_route_table_key = "platform" # HLD DRG_RT_PLATFORM
      route_tables = {
        private = {
          name = "rt-${local.env}-platform" # HLD VCN_RT_PLATFORM
          rules = local.fw_route ? [
            { destination = "0.0.0.0/0", target = "drg", description = "Mọi traffic -> DRG -> hub (FW-INT)" },
            { target = "sgw", description = "Oracle Services Network" },
            ] : [
            { destination = "0.0.0.0/0", target = "natgw", description = "Egress qua NAT" },
            { target = "sgw", description = "Oracle Services Network" },
            { destination = var.hub_vcn_cidr, target = "drg", description = "Hub" },
          ]
        }
      }
      security_lists = {
        base = {
          name    = "sl-${local.env}-platform-base"
          ingress = concat(local.icmp_base, [{ protocol = "tcp", peer = var.hub_subnets.mgmt, port_min = 22, description = "SSH qua Bastion" }])
          egress = [
            { protocol = "tcp", peer = "osn", description = "Oracle Services Network" },
            { protocol = "tcp", peer = "0.0.0.0/0", port_min = 443, description = "HTTPS ra ngoài (qua FW-INT khi Hub A)" },
          ]
        }
      }
      subnets = {
        for sk, c in var.platform_vcn.subnets : sk => {
          name            = "sn-${local.env}-platform-${sk}", cidr = c, dns_label = substr(replace(sk, "-", ""), 0, 15)
          route_table_key = "private", security_list_keys = ["base"]
        }
      }
    }
  } : {}

  # Spoke workload: OKE theo HLD (workers-db, app-lb, oke-api, data-svc), luật theo tài liệu
  # "Network Resource Configuration for Cluster Creation" của OKE (flannel overlay).
  node_ports = { min = 30000, max = 32767 } # NodePort của Service (ingress-nginx) mà Private LB trỏ vào
  spoke_vcns = {
    for k, e in local.wles : k => {
      compartment_id      = local.cmp["${k}-network"]
      name                = "vcn-${local.env}-${k}"
      cidr_blocks         = [e.vcn_cidr]
      dns_label           = substr(replace(k, "-", ""), 0, 15)
      create_natgw        = !local.fw_route || var.keep_spoke_natgw # Hub A: egress tập trung qua FW-INT + NAT của hub
      create_sgw          = true
      attach_to_drg       = true
      drg_route_table_key = "spoke"
      route_tables = {
        private = {
          name = "rt-${local.env}-${k}-private"
          rules = local.fw_route ? [
            # HLD VCN_RT_NHUB: mọi traffic về hub (FW-INT), OSN đi SGW riêng
            { destination = "0.0.0.0/0", target = "drg", description = "Mọi traffic -> DRG -> hub (FW-INT)" },
            { target = "sgw", description = "Oracle Services Network" },
            ] : [
            { destination = "0.0.0.0/0", target = "natgw", description = "Egress qua NAT (pull image, update)" },
            { target = "sgw", description = "Oracle Services Network" },
            { destination = var.hub_vcn_cidr, target = "drg", description = "Hub (LB, Bastion)" },
          ]
        }
      }
      security_lists = {
        base = { name = "sl-${local.env}-${k}-base", ingress = local.icmp_base }
      }
      nsgs = {
        oke-api = {
          name = "nsg-${local.env}-${k}-oke-api"
          rules = [
            { direction = "INGRESS", protocol = "tcp", peer = "nsg:workers", port_min = 6443, description = "Worker -> Kubernetes API" },
            { direction = "INGRESS", protocol = "tcp", peer = "nsg:workers", port_min = 12250, description = "Worker -> control plane (12250)" },
            { direction = "INGRESS", protocol = "icmp", peer = "nsg:workers", icmp_type = 3, icmp_code = 4, description = "Path MTU discovery" },
            { direction = "INGRESS", protocol = "tcp", peer = var.hub_subnets.mgmt, port_min = 6443, description = "Bastion (hub mgmt) -> Kubernetes API" },
            { direction = "EGRESS", protocol = "tcp", peer = "osn", description = "Control plane -> dịch vụ OKE (OSN)" },
            { direction = "EGRESS", protocol = "tcp", peer = "nsg:workers", description = "Control plane -> worker (kubelet...)" },
            { direction = "EGRESS", protocol = "icmp", peer = "nsg:workers", icmp_type = 3, icmp_code = 4, description = "Path MTU discovery" },
          ]
        }
        workers = {
          name = "nsg-${local.env}-${k}-workers"
          rules = [
            { direction = "INGRESS", protocol = "all", peer = "nsg:workers", description = "Node <-> node, pod <-> pod (flannel VXLAN)" },
            { direction = "INGRESS", protocol = "tcp", peer = "nsg:oke-api", description = "Control plane -> worker" },
            { direction = "INGRESS", protocol = "tcp", peer = e.subnets.app_lb, port_min = local.node_ports.min, port_max = local.node_ports.max, description = "Private LB -> NodePort" },
            { direction = "INGRESS", protocol = "tcp", peer = e.subnets.app_lb, port_min = 10256, description = "Private LB health check (kube-proxy)" },
            { direction = "INGRESS", protocol = "tcp", peer = var.hub_subnets.mgmt, port_min = 22, description = "SSH qua Bastion" },
            { direction = "INGRESS", protocol = "icmp", peer = "0.0.0.0/0", icmp_type = 3, icmp_code = 4, description = "Path MTU discovery" },
            { direction = "EGRESS", protocol = "all", peer = "nsg:workers", description = "Node <-> node, pod <-> pod" },
            { direction = "EGRESS", protocol = "tcp", peer = "nsg:oke-api", port_min = 6443, description = "Worker -> Kubernetes API" },
            { direction = "EGRESS", protocol = "tcp", peer = "nsg:oke-api", port_min = 12250, description = "Worker -> control plane (12250)" },
            { direction = "EGRESS", protocol = "icmp", peer = "nsg:oke-api", icmp_type = 3, icmp_code = 4, description = "Path MTU discovery" },
            { direction = "EGRESS", protocol = "tcp", peer = "osn", description = "OCIR, Object Storage, OKE (OSN)" },
            { direction = "EGRESS", protocol = "tcp", peer = "0.0.0.0/0", port_min = 443, description = "Pull image HTTPS (qua FW-INT khi Hub A)" },
            { direction = "EGRESS", protocol = "tcp", peer = "0.0.0.0/0", port_min = 80, description = "HTTP (package mirror)" },
            { direction = "EGRESS", protocol = "all", peer = "169.254.0.0/16", description = "Metadata, DNS, NTP, iSCSI block volume" },
            { direction = "EGRESS", protocol = "tcp", peer = "nsg:data", port_min = e.db_port, description = "Worker -> DB managed (data-svc)" },
          ]
        }
        app-lb = {
          name = "nsg-${local.env}-${k}-app-lb"
          rules = concat(
            [for p in e.app_ports : { direction = "INGRESS", protocol = "tcp", peer = var.hub_subnets.public_lb, port_min = p, description = "Public LB (hub) -> Private LB" }],
            [
              { direction = "EGRESS", protocol = "tcp", peer = e.subnets.workers_db, port_min = local.node_ports.min, port_max = local.node_ports.max, description = "Private LB -> NodePort" },
              { direction = "EGRESS", protocol = "tcp", peer = e.subnets.workers_db, port_min = 10256, description = "Health check kube-proxy" },
            ]
          )
        }
        data = {
          name = "nsg-${local.env}-${k}-data"
          rules = [
            { direction = "INGRESS", protocol = "tcp", peer = "nsg:workers", port_min = e.db_port, description = "Chỉ worker được vào DB" },
          ]
        }
      }
      subnets = {
        workers-db = {
          name            = "sn-${local.env}-${k}-workers-db", cidr = e.subnets.workers_db, dns_label = "workers"
          route_table_key = "private", security_list_keys = ["base"]
        }
        app-lb = {
          name            = "sn-${local.env}-${k}-app-lb", cidr = e.subnets.app_lb, dns_label = "applb"
          route_table_key = "private", security_list_keys = ["base"]
        }
        oke-api = {
          name            = "sn-${local.env}-${k}-oke-api", cidr = e.subnets.oke_api, dns_label = "okeapi"
          route_table_key = "private", security_list_keys = ["base"]
        }
        data-svc = {
          name            = "sn-${local.env}-${k}-data-svc", cidr = e.subnets.data_svc, dns_label = "datasvc"
          route_table_key = "private", security_list_keys = ["base"]
        }
      }
    }
  }

  # DRG route table (HLD): hub thấy mọi VCN sau DRG; platform/spoke chỉ đi về hub
  # (Hub A: 0.0.0.0/0 -> hub -> FW-INT quyết định; Hub E: chỉ thấy CIDR hub => spoke<->spoke, spoke<->platform bị cô lập)
  drg = {
    compartment_id = local.cmp["network"]
    name           = "drg-${local.env}-hub"
    route_tables = merge({
      hub = {
        name  = "drgrt-${local.env}-hub" # DRG_RT_HUB
        rules = [for k, c in local.drg_vcns : { destination = c, next_hop_vcn_key = k }]
      }
      spoke = {
        name  = "drgrt-${local.env}-spoke" # DRG_RT_SPOKE
        rules = [{ destination = local.fw_route ? "0.0.0.0/0" : var.hub_vcn_cidr, next_hop_vcn_key = "hub" }]
      }
      }, local.platform_on ? {
      platform = {
        name  = "drgrt-${local.env}-platform" # DRG_RT_PLATFORM
        rules = [{ destination = local.fw_route ? "0.0.0.0/0" : var.hub_vcn_cidr, next_hop_vcn_key = "hub" }]
      }
    } : {})
  }

  # ------------------------------------------------------------ IAM
  g = {
    lz_admins       = "grp-${local.prefix}-admins"
    security_admins = "grp-${local.prefix}-security-admins"
    network_admins  = "grp-${local.prefix}-network-admins"
    auditors        = "grp-${local.prefix}-auditors"
  }
  wle_group = { for k, e in local.wles : k => "grp-${local.prefix}-${k}-admins" }
  wle_dg    = { for k, e in local.wles : k => "dg-${local.prefix}-${k}-instances" }

  lz  = var.lz_compartment_id
  sec = local.cmp["security"]
  net = local.cmp["network"]

  groups = merge(
    {
      lz_admins       = { name = local.g.lz_admins, description = "Quản trị toàn bộ LZ ${local.prefix}" }
      security_admins = { name = local.g.security_admins, description = "Quản trị bảo mật LZ: vault, cloud guard, VSS, log" }
      network_admins  = { name = local.g.network_admins, description = "Quản trị mạng LZ: hub, DRG, spoke VCN" }
      auditors        = { name = local.g.auditors, description = "Chỉ đọc + audit toàn LZ" }
    },
    { for k, n in local.wle_group : "wle_${k}" => { name = n, description = "Quản trị workload ${k}" } }
  )

  dynamic_groups = {
    for k, n in local.wle_dg : k => {
      name          = n
      description   = "Instance của workload ${k}"
      matching_rule = "ALL {instance.compartment.id = '${local.cmp["${k}-project"]}'}"
    }
  }

  policies = merge(
    {
      # Dịch vụ OKE dùng CMK của LZ (encrypt Kubernetes secret, boot volume node pool)
      oke-service = {
        name        = "pol-${local.prefix}-oke-service"
        description = "OKE service uses LZ master key"
        statements = [
          "Allow service oke to use keys in compartment id ${local.sec} where target.key.id = '${module.security.master_key_id}'",
          "Allow service oke to use key-delegate in compartment id ${local.sec} where target.key.id = '${module.security.master_key_id}'",
        ]
      }
      lz-admins = {
        name        = "pol-${local.prefix}-admins"
        description = "LZ admins"
        statements = [
          "Allow group ${local.g.lz_admins} to manage all-resources in compartment id ${local.lz}",
        ]
      }
      security-admins = {
        name        = "pol-${local.prefix}-security-admins"
        description = "Security admins"
        statements = [
          "Allow group ${local.g.security_admins} to manage all-resources in compartment id ${local.sec}",
          "Allow group ${local.g.security_admins} to read all-resources in compartment id ${local.lz}",
          "Allow group ${local.g.security_admins} to manage cloud-guard-family in compartment id ${local.lz}",
          "Allow group ${local.g.security_admins} to manage vss-family in compartment id ${local.lz}",
          "Allow group ${local.g.security_admins} to manage cloudevents-rules in compartment id ${local.lz}",
          "Allow group ${local.g.security_admins} to read audit-events in compartment id ${local.lz}",
        ]
      }
      network-admins = {
        name        = "pol-${local.prefix}-network-admins"
        description = "Network admins"
        statements = concat(
          [
            "Allow group ${local.g.network_admins} to manage virtual-network-family in compartment id ${local.net}",
            "Allow group ${local.g.network_admins} to manage load-balancers in compartment id ${local.net}",
            # virtual-network-family KHÔNG bao gồm OCI Network Firewall (Hub A)
            "Allow group ${local.g.network_admins} to manage network-firewall-family in compartment id ${local.net}",
            "Allow group ${local.g.network_admins} to read all-resources in compartment id ${local.lz}",
          ],
          [for k, e in local.wles : "Allow group ${local.g.network_admins} to manage virtual-network-family in compartment id ${local.cmp["${k}-network"]}"],
          local.platform_on ? ["Allow group ${local.g.network_admins} to manage virtual-network-family in compartment id ${local.cmp["platform"]}"] : []
        )
      }
      auditors = {
        name        = "pol-${local.prefix}-auditors"
        description = "Auditors (read-only)"
        statements = [
          "Allow group ${local.g.auditors} to read all-resources in compartment id ${local.lz}",
          "Allow group ${local.g.auditors} to read audit-events in compartment id ${local.lz}",
        ]
      }
    },
    {
      for k, e in local.wles : "wle-${k}" => {
        name        = "pol-${local.prefix}-${k}"
        description = "Workload ${k}: admin group + instance principal"
        statements = [
          # Nhóm quản trị workload: toàn quyền trong project, dùng (không sửa) mạng
          "Allow group ${local.wle_group[k]} to manage all-resources in compartment id ${local.cmp["${k}-project"]}",
          "Allow group ${local.wle_group[k]} to read virtual-network-family in compartment id ${local.cmp["${k}-network"]}",
          "Allow group ${local.wle_group[k]} to use subnets in compartment id ${local.cmp["${k}-network"]}",
          "Allow group ${local.wle_group[k]} to use vnics in compartment id ${local.cmp["${k}-network"]}",
          "Allow group ${local.wle_group[k]} to use network-security-groups in compartment id ${local.cmp["${k}-network"]}",
          "Allow group ${local.wle_group[k]} to use subnets in compartment id ${local.net}",
          "Allow group ${local.wle_group[k]} to use network-security-groups in compartment id ${local.net}",
          "Allow group ${local.wle_group[k]} to use vnics in compartment id ${local.net}",
          "Allow group ${local.wle_group[k]} to manage secret-family in compartment id ${local.sec} where target.secret.name = /${k}-*/",
          "Allow group ${local.wle_group[k]} to use vaults in compartment id ${local.sec}",
          "Allow group ${local.wle_group[k]} to use keys in compartment id ${local.sec}",
          "Allow group ${local.wle_group[k]} to use bastion in compartment id ${local.sec}",
          "Allow group ${local.wle_group[k]} to manage bastion-session in compartment id ${local.sec}",
          "Allow group ${local.wle_group[k]} to use log-groups in compartment id ${local.sec}",
          "Allow group ${local.wle_group[k]} to manage logs in compartment id ${local.sec}",
          # Instance principal: chỉ đọc đúng secret của workload mình
          "Allow dynamic-group ${local.wle_dg[k]} to read secret-bundles in compartment id ${local.sec} where target.secret.name = /${k}-*/",
          # OKE: cluster principal (cloud-controller tạo Private LB, CSI tạo block volume cho PVC)
          # chỉ trong phạm vi project/network của workload này
          "Allow any-user to manage load-balancers in compartment id ${local.cmp["${k}-project"]} where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '${local.cmp["${k}-project"]}'}",
          "Allow any-user to use virtual-network-family in compartment id ${local.cmp["${k}-network"]} where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '${local.cmp["${k}-project"]}'}",
          "Allow any-user to manage volume-family in compartment id ${local.cmp["${k}-project"]} where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '${local.cmp["${k}-project"]}'}",
          "Allow any-user to use instances in compartment id ${local.cmp["${k}-project"]} where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '${local.cmp["${k}-project"]}'}",
          # OKE mã hóa Kubernetes secret + boot volume node bằng CMK của LZ (PCI DSS 3.5/3.6)
          "Allow any-user to use keys in compartment id ${local.sec} where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '${local.cmp["${k}-project"]}', target.key.id = '${module.security.master_key_id}'}",
          # CSI Block Volume (chạy bằng cluster principal) tạo PV với kms-key-id => cần key-delegate
          "Allow any-user to use key-delegate in compartment id ${local.sec} where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '${local.cmp["${k}-project"]}', target.key.id = '${module.security.master_key_id}'}",
          "Allow any-user to use key-delegate in compartment id ${local.sec} where ALL {request.principal.type = 'nodepool', target.key.id = '${module.security.master_key_id}'}",
        ]
      }
    }
  )
}
