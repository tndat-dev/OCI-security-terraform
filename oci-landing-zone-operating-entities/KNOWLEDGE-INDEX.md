# Chỉ mục kiến thức — OCI Operating Entities Landing Zone (bản rút gọn cho lab)

Thư mục này là bản **đã dọn** của repo
<https://github.com/oci-landing-zones/oci-landing-zone-operating-entities> (UPL 1.0, xem `LICENSE.txt`).
Dọn 2 lần ngày 2026-12-06: 587 MB → 118 MB → **101 MB** (830 → 521 file). Chỉ giữ **kiến thức**: tài liệu và sơ đồ.

**Đã bỏ** (lấy lại bằng `git clone` repo gốc nếu cần): `.git/`, `gen/` (bộ sinh cấu hình jsonnet),
`tests/`, `addons/oci-landingzone-studio/` (ứng dụng web TypeScript), mọi file `*.jsonnet`, `*.libsonnet`,
`*.ts`, `*.tsx`, `*.out`, metadata repo (`AGENTS.md`, `CODEOWNERS`, `CONTRIBUTING.md`, `SECURITY.md`, `.github/`).
Lần 2: mọi cấu hình/script triển khai (`*.json` orchestrator, `*.yml`, `*.sh`, `*.ini`, `*.xml`, `*.template`, `*.old`),
27 ảnh không được tài liệu nào tham chiếu, thư mục lưu trữ cũ `workload-extensions/ebs/0_archive/`.
Vì vậy một số link trong các `runtime/readme.md` trỏ tới file JSON sẽ không còn — xem bản gốc trên GitHub.

**Giữ lại**: 169 tài liệu `.md`, 346 ảnh được tài liệu sử dụng (`.png/.jpg/.svg/.gif`), 4 sơ đồ gốc `.drawio`, 1 `.pdf`, `LICENSE.txt` (UPL yêu cầu giữ).

## Đọc theo thứ tự

| # | Chủ đề | File | Dùng trong lab |
|---|---|---|---|
| 1 | Tổng quan OE LZ, các repo module | `README.md` | Báo cáo 1 §1 |
| 2 | Chọn blueprint (One-OE / Multi-OE / Multi-tenancy) | `blueprints/readme.md`, `blueprints/one-oe/readme.md`, `blueprints/multi-oe/readme.md` | Lab theo mô hình Multi-OE rút gọn |
| 3 | Thiết kế Multi-OE (compartment L0–L6, IAM, posture, network) | `blueprints/multi-oe/generic_v2/design/` (drawio + ảnh) | Nguồn icon/màu cho `docs/architecture` |
| 4 | Hub models A–E (firewall hay không) | `addons/oci-hub-models/readme.md`, `hub_a/` … `hub_e/` | Lab = **Hub E**; HLD LPBank = **Hub A** |
| 5 | Bastion (SOCKS5, DNS proxy) | `addons/oci-bastion/README.md` | `scripts/41-bastion-ssh.sh` |
| 6 | Security Zones (recipe 01/02) | `addons/oci-security-zones/README.md` | Security Zone cho `cmp-lzp-security` |
| 7 | CIS Benchmark trong OE LZ | `commons/content/cis.md` | Báo cáo 2 — mapping CIS |
| 8 | PCI DSS v4.0.1 | `addons/oci-pci-dss-guidance/README.md` | Báo cáo 2 — mapping PCI-DSS |
| 9 | ORM & Terraform trong OE LZ | `commons/content/orm.md`, `orm_bp.md`, `terraform.md`, `terraform_authentication.md` | Báo cáo 1 |
| 10 | Quy ước đặt tên | `commons/content/resource_naming_conventions.md` | Tên `cmp-lzp-*`, `vcn-*`, `sn-*` |
| 11 | Chia dải IP | `addons/oci-lz-subnetting/` | CIDR 10.157.0.0/24 (hub), 10.157.4.0/22 (spoke) |
| 12 | IAM domains, TBAC, Private DNS | `addons/oci-iam-domains/`, `addons/oci-tbac/`, `addons/oci-private-dns/` | Hướng mở rộng |
| 13 | Runtime One-OE (cách triển khai bằng orchestrator, observability, cost — chỉ còn readme) | `blueprints/one-oe/runtime/one-stack/` | So sánh với module tự viết |
| 14 | FAQ thiết kế/triển khai | `faq/*.md` | Tham khảo |
| 15 | Workload extensions (OKE, ExaCS, EBS, AI…) | `workload-extensions/*` | Mở rộng sau lab |

## Liên hệ với code của lab
- Code Terraform tự viết: `../terraform/` (module `compartments`, `iam`, `network`, `security`, `workload-vm`).
- Sơ đồ lab: `../docs/architecture/tndat-lz-lab.drawio`, `../HLD_LZ_OCI_tndat_LAB.drawio`.
- Báo cáo: `../docs/reports/`.
