variable "parent_id" {
  description = "OCID compartment cha của cả cây (vd tndat-lz-cmp)."
  type        = string
}

variable "compartments" {
  description = "Map key => {name, description, parent_key}. parent_key = null nghĩa là con trực tiếp của parent_id."
  type = map(object({
    name          = string
    description   = string
    parent_key    = optional(string)
    freeform_tags = optional(map(string), {})
  }))
}

variable "enable_delete" {
  description = "Cho phép terraform destroy xóa compartment (lab = true)."
  type        = bool
  default     = true
}

variable "freeform_tags" {
  type    = map(string)
  default = {}
}
