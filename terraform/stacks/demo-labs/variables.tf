variable "region" {
  type    = string
  default = "ap-tokyo-1"
}

variable "tenancy_id" {
  description = "OCID tenancy (để tra recipe Cloud Guard, policy Security Zone, profile OSMH và tạo dynamic group)."
  type        = string
}

variable "parent_compartment_id" {
  description = "Compartment cha của tndat-lz-cmp."
  type        = string
}

variable "vcn_cidr" {
  type    = string
  default = "10.201.0.0/24"
}

variable "image_id" {
  description = "Image Oracle Autonomous Linux 8 (x86_64) cho VM lab B, phải khớp osmh_profile_name."
  type        = string
}

variable "ssh_public_key" {
  type = string
}

variable "osmh_profile_name" {
  description = "Profile OS Management Hub do Oracle cung cấp (ở root tenancy)."
  type        = string
  default     = "autonomous_linux_8_x86_64_profile"
}

variable "notification_email" {
  description = "Email nhận thông báo từ topic (để trống thì không tạo subscription)."
  type        = string
  default     = ""
}
