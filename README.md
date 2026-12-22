# OCI-security-terraform

Landing Zone trên Oracle Cloud Infrastructure theo mô hình **OCI Operating Entities Landing Zone** (hub-spoke, Hub A với 2 OCI Network Firewall), viết bằng Terraform module tự xây dựng, chạy thử ứng dụng AIMS trên OKE. Lab đã chạy và kiểm chứng ngày 06–07/12/2026, sau đó gỡ toàn bộ tài nguyên.

| Thư mục | Nội dung |
|---|---|
| `terraform/modules/` | Module: `compartments`, `iam`, `network`, `network-firewall`, `security`, `oke-cluster`, `public-ingress`, `workload-vm` |
| `terraform/stacks/lz-core` | Stack Landing Zone (OCI Resource Manager, Terraform 1.5.x) |
| `terraform/stacks/app-aims` | Stack ứng dụng AIMS (OKE, Public LB, WAF) |
| `terraform/examples/` | File biến mẫu: 1 OE và multi-OE |
| `k8s/aims-oke/` | Phần Kubernetes riêng cho LZ: StorageClass mã hóa bằng CMK, PostgreSQL HA, ingress Private LB |
| `docs/reports/` | **Báo cáo 1** — Terraform & Landing Zone; **Báo cáo 2** — Dịch vụ bảo mật OCI và mapping CIS / PCI DSS / ISO 27001 / NIST CSF (cả hai có bản `.docx`, Báo cáo 2 có thêm bản `.md`; ảnh chụp Console trong `img/`) |
| `docs/architecture/png/`, `HLD_LZ_OCI_tndat_LAB.drawio` | Sơ đồ kiến trúc của lab (theo mẫu HLD) |
| `docs/PROGRESS.md` | Nhật ký tiến độ và các quyết định |
| `oci-landing-zone-operating-entities/` | Bản tham chiếu OE Landing Zone của Oracle (blueprint generic_v1) |

Không có trong repo: script vận hành (OCI CLI), file biến thật (`*.tfvars`), state và cấu hình xác thực.
