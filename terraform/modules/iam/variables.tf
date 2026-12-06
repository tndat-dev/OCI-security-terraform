variable "tenancy_id" {
  type = string
}

variable "default_policy_compartment_id" {
  description = "Compartment mặc định để gắn policy (vd tndat-lz-cmp)."
  type        = string
}

variable "groups" {
  type = map(object({
    name        = string
    description = string
  }))
  default = {}
}

variable "dynamic_groups" {
  type = map(object({
    name          = string
    description   = string
    matching_rule = string
  }))
  default = {}
}

variable "policies" {
  type = map(object({
    name           = string
    description    = string
    statements     = list(string)
    compartment_id = optional(string)
  }))
  default = {}
}

variable "freeform_tags" {
  type    = map(string)
  default = {}
}
