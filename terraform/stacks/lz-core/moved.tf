# Chuyển spoke từ mô hình VM (subnet app/db) sang OKE theo HLD (workers-db, app-lb, oke-api, data-svc).
# Giữ cùng instance để Terraform THAY THẾ tuần tự (xóa subnet cũ rồi mới tạo subnet mới cùng dải),
# thay vì xóa + tạo song song (OCI từ chối tạo subnet trùng CIDR với subnet đang tồn tại).
# Không ảnh hưởng LZ khác: địa chỉ không tồn tại trong state thì moved bị bỏ qua.
moved {
  from = module.network.oci_core_subnet.this["aims-prod.app"]
  to   = module.network.oci_core_subnet.this["aims-prod.workers-db"]
}
moved {
  from = module.network.oci_core_subnet.this["aims-prod.db"]
  to   = module.network.oci_core_subnet.this["aims-prod.app-lb"]
}
moved {
  from = module.network.oci_core_network_security_group.this["aims-prod.app"]
  to   = module.network.oci_core_network_security_group.this["aims-prod.workers"]
}
moved {
  from = module.network.oci_core_network_security_group.this["aims-prod.db"]
  to   = module.network.oci_core_network_security_group.this["aims-prod.data"]
}
