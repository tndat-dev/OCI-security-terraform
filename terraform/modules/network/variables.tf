variable "drg" {
  description = "DRG trung tâm (null = không tạo). route_tables: DRG route table + static rule tới attachment của VCN nào."
  type = object({
    compartment_id = string
    name           = string
    route_tables = optional(map(object({
      name = string
      rules = optional(list(object({
        destination      = string
        next_hop_vcn_key = string
      })), [])
    })), {})
  })
  default = null
}

variable "vcns" {
  description = "Map VCN. Route rule target: igw|natgw|sgw|drg|id. Peer của rule: CIDR, \"osn\" hoặc \"nsg:<key>\" (chỉ NSG)."
  type = map(object({
    compartment_id      = string
    name                = string
    cidr_blocks         = list(string)
    dns_label           = string
    create_igw          = optional(bool, false)
    create_natgw        = optional(bool, false)
    create_sgw          = optional(bool, false)
    attach_to_drg       = optional(bool, false)
    drg_route_table_key = optional(string)

    route_tables = optional(map(object({
      name = string
      rules = optional(list(object({
        destination       = optional(string, "0.0.0.0/0")
        target            = string           # igw | natgw | sgw | drg | id
        network_entity_id = optional(string) # khi target = "id" (vd OCID private IP của firewall)
        description       = optional(string)
      })), [])
    })), {})

    # Ingress route table (gắn vào IGW / NAT GW / DRG attachment của VCN) — chỉ chứa
    # route tới private IP (firewall). Dùng cho hub có firewall (OE Hub A/B).
    ingress_route_tables = optional(map(object({
      name = string
      rules = optional(list(object({
        destination       = string
        network_entity_id = string
        description       = optional(string)
      })), [])
    })), {})
    igw_route_table_key         = optional(string)
    natgw_route_table_key       = optional(string)
    drg_ingress_route_table_key = optional(string)

    security_lists = optional(map(object({
      name = string
      ingress = optional(list(object({
        protocol    = string
        peer        = string
        port_min    = optional(number)
        port_max    = optional(number)
        icmp_type   = optional(number)
        icmp_code   = optional(number)
        description = optional(string)
      })), [])
      egress = optional(list(object({
        protocol    = string
        peer        = string
        port_min    = optional(number)
        port_max    = optional(number)
        icmp_type   = optional(number)
        icmp_code   = optional(number)
        description = optional(string)
      })), [])
    })), {})

    nsgs = optional(map(object({
      name = string
      rules = optional(list(object({
        direction   = string # INGRESS | EGRESS
        protocol    = string # all | tcp | udp | icmp
        peer        = string
        port_min    = optional(number)
        port_max    = optional(number)
        icmp_type   = optional(number)
        icmp_code   = optional(number)
        description = optional(string)
      })), [])
    })), {})

    subnets = optional(map(object({
      name               = string
      cidr               = string
      dns_label          = string
      public             = optional(bool, false)
      route_table_key    = string
      security_list_keys = optional(list(string), [])
    })), {})
  }))
}

variable "freeform_tags" {
  type    = map(string)
  default = {}
}
