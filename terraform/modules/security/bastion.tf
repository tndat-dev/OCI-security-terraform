# ---------------------------------------------------------------- OCI Bastion
# Truy cập SSH/port-forward tạm thời (TTL) vào tài nguyên private, không cần
# public IP hay jump host tự quản. Chỉ cho phép từ các CIDR khai báo.
# Bastion đặt ở subnet mgmt của Hub (theo add-on oci-bastion của OE). Phiên managed SSH /
# port-forwarding chỉ tới được target CÙNG VCN với bastion; để vào spoke qua DRG phải dùng
# phiên dynamic port forwarding (SOCKS5) => cần bật DNS proxy.
resource "oci_bastion_bastion" "this" {
  dns_proxy_status             = "ENABLED"
  count                        = var.bastion == null ? 0 : 1
  bastion_type                 = "STANDARD"
  compartment_id               = var.security_compartment_id
  name                         = var.bastion.name
  target_subnet_id             = var.bastion.subnet_id
  client_cidr_block_allow_list = var.bastion.client_cidrs
  max_session_ttl_in_seconds   = var.bastion.max_session_ttl
  freeform_tags                = var.freeform_tags
}
