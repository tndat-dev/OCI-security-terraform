# Lab LZ OCI (tndat) — kế hoạch & tiến độ

Bắt đầu: 2026-12-06. Tenancy dùng chung (svtech), region ap-tokyo-1 (home).
Parent: `mb-home-cmp` (`...dx6mpmfimpaq`, dưới root — KHÔNG phải bản trong DBK_Security_Zone).

## Quyết định thiết kế
- Bootstrap bằng OCI CLI: `tndat-lz-cmp` + bucket tfstate (`scripts/`).
- Code Terraform tự viết, module hóa: `terraform/modules/{compartments,iam,network,network-firewall,security,oke-cluster,public-ingress,workload-vm}`.
- Stack `terraform/stacks/lz-core` (compartment + IAM + network + security) → đóng zip, triển khai qua
  **OCI Resource Manager** bằng OCI CLI. Phải tương thích Terraform 1.5 (giới hạn của ORM).
- Stack `terraform/stacks/app-aims` (OKE + Public LB + WAF + secrets) → Terraform CLI local, backend `oci` (Object Storage).
- App AIMS (từ 2026-12-06 tối): chạy trên **OKE** (API private, 3 node E4.Flex 2/16, CMK) theo HLD spoke
  (workers-db /23, app-lb /26, oke-api /28, data-svc /26); ingress-nginx = Private LB ở app-lb; Public LB + WAF ở hub
  trỏ vào Private LB. Phần K8s: scripts/31-aims-k8s.sh (CNPG PostgreSQL HA, chart AIMS; không chạy Kafka theo yêu cầu, secret Kafka rỗng). VM cũ đã gỡ.
- Hub theo HLD đủ 6 subnet (thêm dns .80/28, monitoring .128/27); thêm vcn-lzp-platform 10.157.1.0/24 + DRG_RT_PLATFORM.
- Policy NFW có rule DROP tường minh `deny-all-log` ở cuối; policy đổi nội dung => tạo policy mới (không sửa được policy đang gắn).
- Mặc định Hub E (không firewall, spoke có NAT riêng). Hub A (2 OCI NFW DMZ + Internal, theo HLD) bật/tắt bằng
  `scripts/20-orm-deploy.sh fw-on|fw-off` (2 pha: tạo FW -> đổi routing). Chỉ bật khi chụp ảnh (~5,5 USD/giờ).
- Chỉ còn 1 slot DRG trong tenancy (4/5) → 1 DRG hub-spoke.
- Cloud Guard đã ENABLED ở tenancy, chưa có target → tạo target cho `tndat-lz-cmp`.
- Group/dynamic group tạo trong Default domain, prefix `tndat-` (tenancy dùng chung).

## Checklist
- [x] 1. Bootstrap OCI CLI (cmp + bucket)
- [x] 2. Modules + stack lz-core, validate
- [x] 3. Deploy lz-core qua ORM (OCI CLI)
- [x] 4. Stack app-aims, deploy Terraform CLI, kiểm tra http
- [x] 5. Security addons hoạt động (CG, SZ, VSS, Vault, Bastion, Logging, Events, WAF, Budget)
- [x] 6. Drawio: HLD_LZ_OCI_tndat_LAB.drawio — 5 trang LẤY TỪ MẪU HLD LPBank (docs/architecture/build_lab_hld.py + hld_kit.py, không tự vẽ); PNG docs/architecture/png/hld-lab-*.png
- [x] 7. Dọn OE: 587MB -> 118MB -> 101MB (lần 2 bỏ json/yml/sh, ảnh không dùng, 0_archive); chỉ còn md + sơ đồ (KNOWLEDGE-INDEX.md)
- [x] 8. Báo cáo 1: Terraform; Báo cáo 2: Cloud security
- [ ] 9. Hub A (OCI NFW) bật để chụp ảnh -> fw-off sau khi chụp xong (user sẽ báo)
- [x] 10. OKE + platform VCN + subnet dns/monitoring + deny-all-log (kiểm chứng 07/12/2026: 40-verify-security.sh, 42-verify-hub-fw.sh)
- [x] 11. Báo cáo không chứa code; bảng route/SL/NSG/NFW/IAM/dịch vụ sinh từ cấu hình thật (scripts/50-inventory.py -> docs/reports/gen_inventory_md.py); ảnh chụp ở docs/reports/img/bc1 (chèn bằng markdown, build lại không mất)

## Nhật ký
- 2026-12-06: bootstrap xong (tndat-lz-cmp, bucket tndat-lz-tfstate). ORM stack `orm-tndat-lz-core` apply OK,
  87 tài nguyên, plan lại = No changes. Bài học: (1) KMS management endpoint cần ~1-2 phút DNS → time_sleep;
  (2) Budget API HTML-escape Unicode → description ASCII.
- 2026-12-06: app-aims apply bằng Terraform CLI (backend oci). LB 141.147.178.109, VM 10.157.4.235.
  /api/health/ 200, catalog seed OK, HTTPS self-signed OK. WAF: SQLi/XSS/LFI/RCE/scanner => 403.
  Bài học: hàm IP WAF là address_in(ip,[cidr]); nhóm collaborative dùng ngưỡng điểm => thêm 942100/942130/932100/932105.
- Yêu cầu báo cáo (user): chi tiết, hướng dẫn chụp ảnh console từng phần, tài liệu tham khảo đầy đủ,
  báo cáo security phải mapping PCI-DSS v4.0 + CIS OCI Benchmark. Drawio: dựa vào mẫu drawio trong repo OE.
- Câu hỏi user "firewall dùng mô hình gì": trả lời = WAF (L7) trên LB + NSG/SL (L3-4, stateful) + Security Zone;
  KHÔNG triển khai OCI Network Firewall (đắt) — HLD có OCI-FW-DMZ/INT (= Hub A: 2 OCI NFW), lab = Hub E (spoke có NAT riêng — đúng OE hub_e readme).
  Sửa BC2: Hub B = 1 OCI NFW, Hub C = 3rd-party AA, Hub D = 3rd-party AP (trước ghi sai).
- 2026-12-06: scripts/40-verify-security.sh + 41-bastion-ssh.sh OK. Security Zone chặn bucket public (bằng chứng).
  Bài học Bastion: port-forwarding/managed SSH chỉ tới target CÙNG VCN => dùng dynamic SOCKS5 + dns_proxy ENABLED
  (đúng add-on oci-bastion OE). VM: IMDSv1 404, IMDSv2 200, SecureBoot enabled.
- 2026-12-06: thêm Object Storage write log (CIS 4.17). Bằng chứng WAF trong Logging (type com.oraclecloud.loadbalancer.waf,
  action=block, matchedIds 913100_v001...) lưu scripts/out/waf-blocked-sample.jsonl. Rate limit: 300x200 + 40x429, hồi sau 60s.
  Cloud Guard problem / VSS findings: chưa có (quét định kỳ) — báo cáo hướng dẫn chụp sau.
- 2026-12-06: XONG 2 báo cáo: docs/reports/BaoCao1_Terraform_LZ_OCI.md, BaoCao2_CloudSecurity_OCI.md
  (+ docs/reports/build_reports.sh -> build/*.docx; Phụ lục A = 42 file/3078 dòng code; Phụ lục B = verify, đã che OCID/IP).
  Báo cáo 2: mapping CIS OCI v3.0.0 (54 mục: 20 Đạt/10 Một phần/10 Chưa/14 N/A), PCI DSS v4.0.1 (req 1-12), ISO 27001:2022 Annex A, NIST CSF 2.0.
  Example tfvars: IP thật -> 203.0.113.10/32 (placeholder).
- Việc còn lại cho user: chụp ảnh theo checklist (BC1 §10, BC2 §10); Cloud Guard problem (tạo bucket public test ở cmp-lzp-platform) và VSS report (sau 24h).
- 2026-12-06: Hub A. Module mới terraform/modules/network-firewall; module network thêm ingress route table
  (IGW/NAT/DRG attachment). Routing theo trang "8. Routing (PROD)" của HLD, đối xứng qua FW (stateful).
  Bài học: (1) description policy/rule NFW chỉ nhận chữ/số, space, - _ , . / ( ) -> regex sanitize;
  (2) chu trình phụ thuộc subnet FW -> RT -> IGW -> ingress RT -> FW => 2 pha + data source private IP;
  (3) for_each log không được phụ thuộc giá trị unknown -> bool enable_logging;
  (4) virtual-network-family không gồm network-firewall-family -> thêm vào policy network-admins;
  (5) gỡ NAT spoke cùng lần đổi route => 409 (Terraform xóa trước, sửa RT sau) -> fw-on 3 bước (keep_spoke_natgw)
      + create_before_destroy cho NAT/ingress RT; (6) log NFW: configuration.compartment_id phải = cmp của log group.
  Kiểm chứng: scripts/42-verify-hub-fw.sh -> scripts/out/verify-hub-fw.txt. BC1 §4.6, §6.8, §12 (rà soát OE); BC2 §1.5, §2.14.
- 2026-12-06 (tối): chuyển AIMS sang OKE + bổ sung mạng theo HLD. Bài học: (13) policy NFW đang gắn không sửa được
  -> xoay vòng policy (hash + replace_triggered_by + CBD), lần đầu cần 2 pha (pha 1 ghi cờ CBD vào state bằng apply no-op);
  (14) replace_triggered_by không kích hoạt khi terraform_data mới được tạo; (15) CBD lan sang mọi dependency kể cả qua biến
  -> subnet_id phải tách khỏi var.firewalls, nếu không subnet thay thế bị tạo trước (trùng CIDR); (16) OKE + kms_key_id cần
  policy cho request.principal.type='cluster' dùng key.
  (17) node bật PV in-transit encryption => StorageClass phải attachment-type: paravirtualized; PV dùng kms-key-id thì
  cluster principal (CSI) cần thêm `use key-delegate` trên key. Kafka/Strimzi bỏ khỏi lab theo yêu cầu user (secret Kafka rỗng).
