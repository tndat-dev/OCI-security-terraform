variable "region" {
  type    = string
  default = "ap-tokyo-1"
}

variable "compartment_id" {
  description = "Compartment chứa VM, mạng và cấu hình VSS (lab: tndat-lz-cmp)."
  type        = string
}

variable "vcn_cidr" {
  type    = string
  default = "10.200.0.0/24"
}

variable "image_id" {
  description = "Image Oracle Linux 8 (chọn bản cũ để có gói chưa vá cho VSS phát hiện)."
  type        = string
}

variable "ssh_public_key" {
  type = string
}
