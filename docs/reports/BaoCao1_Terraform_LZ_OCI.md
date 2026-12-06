---
title: "BÁO CÁO 1 — TRIỂN KHAI LANDING ZONE OCI BẰNG TERRAFORM VÀ OCI RESOURCE MANAGER"
subtitle: "Mô hình OCI Operating Entities (tùy biến) · Compartment · IAM · Network · Security · Ứng dụng AIMS trên OKE"
author: "tndat"
date: "07/12/2026"
lang: vi
---

# Tóm tắt

| Hạng mục | Kết quả |
|---|---|
| Mục tiêu | Dựng Landing Zone (LZ) trên Oracle Cloud Infrastructure (OCI) theo mô hình **OCI Operating Entities Landing Zone (OE LZ)**, tùy biến từ thiết kế HLD LPBank; triển khai hoàn toàn bằng **Infrastructure-as-Code**; chạy thử ứng dụng **AIMS – An Internet Media Store** trên LZ. |
| Phạm vi | Compartment `tndat-lz-cmp` dưới `mb-home-cmp`, tenancy dùng chung, region `ap-tokyo-1` (home region). |
| Công cụ | OCI CLI 3.97.1 · Terraform 1.16.4 (máy cá nhân) / 1.5.x (ORM) · provider `oracle/oci` 9.15.0 · OCI Resource Manager (ORM) · Helm, kubectl. |
| Thành phần bằng Terraform | **Compartment, IAM, Network, Security** (yêu cầu bắt buộc) + tầng ứng dụng (cụm OKE private, Public LB + WAF). |
| Số tài nguyên | Stack `lz-core` (qua ORM): **89** tài nguyên trong state · Stack `app-aims` (Terraform CLI): **18** tài nguyên. |
| Mô hình hub | **Hub A** theo HLD: 2 OCI Network Firewall (FW-DMZ 10.157.0.10, FW-INT 10.157.0.74); policy allow-list kết thúc bằng rule **DROP tường minh có log**. |
| Ứng dụng | AIMS chạy trên **OKE** (API private, 3 worker ở 3 fault domain), PostgreSQL HA trong cluster, Private LB trong spoke, Public LB + WAF ở hub. |
| Kiểm chứng | ORM plan lại = **No changes** · App trả HTTP 200 qua FW-DMZ → WAF/Public LB → FW-INT → Private LB → OKE · WAF chặn tấn công (403) · `kubectl`/SSH tới OKE private qua OCI Bastion. |

---

# 1. Kiến thức cơ bản

## 1.1. Infrastructure as Code (IaC) và Terraform

**IaC** là cách mô tả hạ tầng bằng mã nguồn (khai báo trạng thái mong muốn) thay cho thao tác tay trên giao diện. Lợi ích: lặp lại được, review được (Git/PR), có lịch sử thay đổi, giảm sai sót và *configuration drift*.

**Terraform** (HashiCorp) là công cụ IaC khai báo, dùng ngôn ngữ **HCL**. Các khái niệm chính:

| Khái niệm | Ý nghĩa | Ví dụ trong lab |
|---|---|---|
| **Provider** | Plugin gọi API của nền tảng | `oracle/oci`, `hashicorp/time`, `hashicorp/tls` |
| **Resource** | Đối tượng hạ tầng Terraform tạo/sửa/xóa | VCN, key mã hóa, firewall |
| **Data source** | Đọc dữ liệu có sẵn (không tạo) | Danh sách dịch vụ OCI, recipe Cloud Guard của Oracle |
| **Variable / Output / Local** | Tham số vào, giá trị ra, biến tính toán nội bộ | Biến `workloads`, output `workload_landing` |
| **Module** | Gói tài nguyên tái sử dụng có input/output | `network`, `security`, `oke-cluster` |
| **State** | File ánh xạ cấu hình ↔ tài nguyên thật | ORM quản lý (lz-core); Object Storage (app-aims) |
| **Backend** | Nơi lưu state | OCI Object Storage |
| **Plan / Apply / Destroy** | Xem trước thay đổi / thực thi / gỡ bỏ | ORM *plan job*, *apply job* |
| **Meta-argument** | `count`, `for_each`, `depends_on`, `lifecycle` | `for_each` sinh N VCN/subnet từ một map |
| **Dependency graph** | Terraform tự suy ra thứ tự tạo từ tham chiếu | Route table tạo sau DRG attachment |

Quy trình làm việc: khởi tạo (tải provider, cấu hình backend) → kiểm tra cú pháp → **plan** (xem trước) → **apply** (thực thi) → khi cần thì **destroy**.

## 1.2. OCI provider và cách xác thực

| Phương thức | Dùng khi | Trong lab |
|---|---|---|
| **API Key** (user, fingerprint, private key, tenancy, region) | Chạy Terraform/CLI từ máy cá nhân | Terraform CLI, OCI CLI |
| **Instance Principal** | Code chạy trên máy OCI gọi API OCI, không cần key | Worker OKE đọc secret trong Vault |
| **Resource Principal** | Dịch vụ OCI gọi API thay mặt người dùng | ORM job chạy Terraform; cụm OKE dùng key mã hóa |
| Security Token (session) | Đăng nhập trình duyệt tạm thời | Không dùng |

Cấu hình provider trong lab chỉ khai báo region, nên cùng một bộ mã chạy được cả trên máy cá nhân lẫn trên ORM.

## 1.3. OCI Resource Manager (ORM)

ORM là dịch vụ **Terraform-as-a-Service** của OCI:

- **Stack**: một cấu hình Terraform (file .zip, Git, Object Storage hoặc template) + biến + phiên bản Terraform. Stack lưu **state** do OCI quản lý (có khóa, có lịch sử).
- **Job**: Plan, Apply, Destroy, Import state; mỗi job có log, output, phiên bản state.
- **Drift detection**: so sánh state với hạ tầng thật.
- **schema.yaml**: mô tả form nhập biến trên Console.
- **Giới hạn quan trọng**: ORM chỉ hỗ trợ Terraform **0.12 → 1.5.x** ⇒ stack `lz-core` phải tương thích Terraform 1.5 (đã kiểm bằng bản 1.5.7).

## 1.4. OCI CLI

OCI CLI là công cụ dòng lệnh gọi toàn bộ API OCI. Trong lab dùng để: tạo compartment gốc và bucket state (bootstrap), đóng gói và đẩy stack lên ORM, chạy job plan/apply, lấy output/state, tạo phiên Bastion, kiểm chứng và **thống kê tài nguyên** (các bảng ở §6 được sinh từ dữ liệu thật đọc bằng OCI CLI).

## 1.5. Các khái niệm OCI nền tảng

| Khái niệm | Mô tả ngắn |
|---|---|
| **Tenancy / Root compartment** | Tài khoản OCI; compartment gốc chứa mọi thứ. |
| **Compartment** | Thùng chứa logic để phân quyền, phân bổ chi phí, đặt quota; lồng tối đa 6 cấp. |
| **IAM Policy** | Câu lệnh dạng *Allow &lt;chủ thể&gt; to &lt;động từ&gt; &lt;loại tài nguyên&gt; in &lt;nơi&gt; [where &lt;điều kiện&gt;]*; động từ tăng dần: inspect < read < use < manage. |
| **Group / Dynamic Group** | Nhóm user / nhóm tài nguyên (instance, cluster…) xác định bằng *matching rule*. |
| **Identity Domain** | Thư mục danh tính (user, group, SSO, MFA); tenancy có domain *Default*. |
| **VCN / Subnet** | Mạng ảo riêng / phân đoạn mạng (public hoặc private). |
| **Route Table** | Định tuyến theo đích → next hop (IGW, NAT, SGW, DRG, private IP của firewall). Gắn vào subnet, hoặc gắn vào gateway/DRG attachment làm *ingress route table*. |
| **Security List vs NSG** | Tường lửa stateful cấp subnet vs cấp VNIC (nhóm theo vai trò, có thể tham chiếu NSG khác). |
| **IGW / NAT / SGW** | Internet Gateway (2 chiều), NAT Gateway (chỉ đi ra), Service Gateway (tới dịch vụ OCI không qua Internet). |
| **DRG** | Dynamic Routing Gateway — router trung tâm nối nhiều VCN (hub-spoke), on-prem; có **DRG route table** riêng cho từng attachment. |

## 1.6. OCI Operating Entities Landing Zone (OE LZ)

Landing Zone là **nền móng chuẩn hóa** (tổ chức tài nguyên, danh tính, mạng, bảo mật, giám sát, chi phí) dựng sẵn trước khi đưa workload lên cloud. **OE LZ** (Oracle, mã nguồn mở) dành cho tổ chức có nhiều đơn vị vận hành (*Operating Entities*):

- **Blueprint** theo quy mô: *One-OE*, *Multi-OE*, *Multi-Tenancy*.
- **Phân lớp compartment**: L0 tenancy → L1 LZ environment → L2 OE / shared → L3 workload environment → L4 platform/project.
- **Add-on**: Hub models A–E, Bastion, Security Zones, IAM Domains, Private DNS…
- **Runtime IaC chính thức**: *OCI Landing Zones Orchestrator* đọc file cấu hình JSON và gọi các module của Oracle.

**Cách làm của lab:** giữ **thiết kế** OE LZ (phân lớp compartment, hub-spoke, posture bảo mật) nhưng **tự viết module Terraform gọn**, sinh topology từ một biến dữ liệu `workloads`. Lý do: (1) dễ đọc, dễ giải thích từng tài nguyên; (2) chạy được trên ORM với Terraform 1.5; (3) tái sử dụng bằng cách đổi dữ liệu.

---

# 2. Kiến trúc triển khai

## 2.1. Đối chiếu HLD → Lab

| HLD LPBank (PROD) | Lab `tndat-lz-cmp` | Ghi chú |
|---|---|---|
| L1 `cmp-landingzone-prod` | `tndat-lz-cmp` (OCI CLI) | Tenancy dùng chung ⇒ LZ nằm dưới `mb-home-cmp` |
| L2 `cmp-lzp-security / network / platform` | Giữ nguyên tên | `cmp-lzp-platform` chứa `vcn-lzp-platform` |
| L2 OE `cmp-lzp-nhub` | `cmp-lzp-aims` | Workload là ứng dụng AIMS |
| L3 `cmp-lzp-nhub-prod` | `cmp-lzp-aims-prod` | |
| L4 `-network`, `-project` | Giữ | `-platform`, `-security` cấp môi trường lược bỏ |
| Hub VCN `vcn-lzp-hub` 10.157.0.0/24 — 6 subnet: fw-dmz, public-lb, fw-int, dns, mgmt, monitoring | **Giữ đủ 6 subnet, đúng CIDR** | dns, monitoring tạo sẵn (dự phòng resolver endpoint / collector) |
| `vcn-lzp-platform` 10.157.1.0/24 + `DRG_RT_PLATFORM` | **Giữ**: 4 subnet mgmt, shared-svc, cicd, observability | Chưa đặt tài nguyên; định tuyến qua hub giống spoke |
| Spoke 10.157.4.0/22: workers-db /23, app-lb /26, oke-api /28, data-svc /26 | `vcn-lzp-aims-prod` **đúng 4 subnet** | Workload chạy trên **OKE**, Private LB ở app-lb |
| **Hub A**: OCI Network Firewall DMZ + Internal | **Hub A**, đủ route table của HLD | Firewall ~2.75 USD/giờ/cái |
| Policy firewall | Allow-list + **rule DROP tường minh ở cuối** (`deny-all-log`) | Kết nối bị chặn có traffic log |
| DRG + IPSec/FastConnect on-prem | DRG nội bộ (hub ↔ platform ↔ spoke) | Không có on-prem trong lab |

## 2.2. Sơ đồ

Các sơ đồ dưới đây **lấy từ HLD LPBank** (cùng bố cục, icon, màu compartment/VCN), chỉ sửa tên, CIDR, IP cho đúng tài nguyên thật của lab; phần HLD có nhưng lab chưa triển khai được làm mờ, phần lab không có (on-prem, nonprod) được bỏ.

![Sơ đồ 1 — Compartment (theo trang "2. COMPARTMENT" của HLD)](../architecture/png/hld-lab-1.png){width=6.5in}

![Sơ đồ 2 — IAM: group, policy, identity domain (theo trang "3. SEC - IAM")](../architecture/png/hld-lab-2.png){width=6.5in}

![Sơ đồ 3 — Tổng quan mạng hub-spoke (theo trang "5. NET - OVERVIEW")](../architecture/png/hld-lab-3.png){width=6.5in}

![Sơ đồ 4 — Mạng của project AIMS trên OKE (theo trang "7. NET - PROJECT")](../architecture/png/hld-lab-4.png){width=6.5in}

![Sơ đồ 5 — Routing Hub A (theo trang "8. Routing (PROD)")](../architecture/png/hld-lab-5.png){width=6.5in}

## 2.3. Cây compartment

| Compartment | Cấp | Nằm trong | Chứa gì | Tạo bằng |
|---|---|---|---|---|
| `tndat-lz-cmp` | L1 | `mb-home-cmp` | Toàn bộ LZ; policy IAM, Events rule, bucket state | OCI CLI |
| `cmp-lzp-security` | L2 | `tndat-lz-cmp` | Vault + key, secret, Bastion, log group + log, Service Connector, topic, Security Zone, VSS | Terraform |
| `cmp-lzp-network` | L2 | `tndat-lz-cmp` | `vcn-lzp-hub`, `drg-lzp-hub`, 2 Network Firewall + policy | Terraform |
| `cmp-lzp-platform` | L2 | `tndat-lz-cmp` | `vcn-lzp-platform` (dự phòng dịch vụ dùng chung) | Terraform |
| `cmp-lzp-aims` | L2 (OE) | `tndat-lz-cmp` | Các môi trường của AIMS | Terraform |
| `cmp-lzp-aims-prod` | L3 | `cmp-lzp-aims` | Môi trường production | Terraform |
| `cmp-lzp-aims-prod-network` | L4 | `cmp-lzp-aims-prod` | `vcn-lzp-aims-prod`, 4 NSG | Terraform |
| `cmp-lzp-aims-prod-project` | L4 | `cmp-lzp-aims-prod` | Cụm OKE + node pool, Public/Private LB, WAF, alarm | Terraform |

## 2.4. Quy hoạch mạng

| VCN / Subnet | CIDR | Loại | Vai trò |
|---|---|---|---|
| `vcn-lzp-hub` | 10.157.0.0/24 | — | Hub dùng chung: lối vào/ra Internet, firewall, quản trị |
| `sn-lzp-hub-fw-dmz` | 10.157.0.0/27 | public | FW-DMZ 10.157.0.10 — kiểm soát chiều vào từ Internet |
| `sn-lzp-hub-public-lb` | 10.157.0.32/27 | public | Public LB + WAF (141.147.178.109) |
| `sn-lzp-hub-fw-int` | 10.157.0.64/28 | private | FW-INT 10.157.0.74 — kiểm soát đông–tây và egress |
| `sn-lzp-hub-dns` | 10.157.0.80/28 | private | Dự phòng DNS resolver endpoint |
| `sn-lzp-hub-mgmt` | 10.157.0.96/27 | private | OCI Bastion |
| `sn-lzp-hub-monitoring` | 10.157.0.128/27 | private | Dự phòng collector giám sát |
| `vcn-lzp-platform` | 10.157.1.0/24 | — | Dịch vụ dùng chung: mgmt, shared-svc, cicd, observability (4 subnet /27) |
| `vcn-lzp-aims-prod` | 10.157.4.0/22 | — | Spoke production của AIMS |
| `sn-lzp-aims-prod-workers-db` | 10.157.4.0/23 | private | Worker OKE (+ PostgreSQL trong cluster) |
| `sn-lzp-aims-prod-app-lb` | 10.157.6.0/26 | private | Private LB do OKE tạo (10.157.6.30) |
| `sn-lzp-aims-prod-oke-api` | 10.157.6.64/28 | private | Kubernetes API endpoint private |
| `sn-lzp-aims-prod-data-svc` | 10.157.6.128/26 | private | Dự phòng DB managed |

Luồng traffic chính khi chạy Hub A:

| Luồng | Đường đi |
|---|---|
| Người dùng → ứng dụng | Internet → IGW → **FW-DMZ** (IPS) → Public LB + WAF → **FW-INT** (IPS) → DRG → Private LB → worker OKE |
| Spoke/platform → Internet | Worker → DRG → hub → **FW-INT** (chỉ 80/443, IPS) → NAT Gateway của hub |
| Quản trị | Admin → OCI Bastion (subnet mgmt) → **FW-INT** (22, 6443) → DRG → worker / Kubernetes API |
| Spoke ↔ spoke, spoke ↔ platform | Đi tới FW-INT và bị rule `deny-all-log` chặn, có ghi log |
| Tới dịch vụ OCI (Vault, Object Storage, OKE) | Service Gateway, không qua Internet |

Chi tiết từng route rule, security rule, NSG rule và firewall rule nằm ở §6.5 và §6.8, sinh tự động từ cấu hình thật.

## 2.5. Vai trò của từng thành phần

| Nhóm | Thành phần | Dùng để làm gì | Cấu hình trong lab |
|---|---|---|---|
| Tổ chức | **Compartment** | Ranh giới phân quyền, chi phí, chính sách; mọi tài nguyên phải nằm trong một compartment | 8 compartment theo phân lớp OE (§2.3) |
| Danh tính | **Group** | Gom người theo vai trò để cấp quyền | 5 group: admin LZ, security, network, auditor, admin workload |
| Danh tính | **Dynamic group** | Cho **máy** (instance) có danh tính để gọi API OCI mà không cần lưu key | Mọi instance trong `cmp-lzp-aims-prod-project` |
| Danh tính | **Policy** | Câu lệnh cấp quyền: ai được làm gì, ở compartment nào, với điều kiện gì | 9 policy, least privilege, điều kiện theo tên secret/key |
| Mạng | **VCN, subnet** | Mạng riêng ảo và các phân đoạn mạng | 3 VCN, 14 subnet (§2.4) |
| Mạng | **Route table** | Quyết định gói tin đi đâu theo đích; *ingress route table* lái traffic vào gateway sang firewall | 9 route table của lab (§6.8) |
| Mạng | **Internet / NAT / Service Gateway** | Cổng ra/vào Internet; cổng chỉ đi ra; cổng tới dịch vụ OCI qua mạng riêng của Oracle | Chỉ hub có IGW và NAT; mỗi VCN có SGW |
| Mạng | **DRG** | Router trung tâm nối hub, platform, spoke; DRG route table quyết định spoke "nhìn thấy" mạng nào | 3 attachment, 3 DRG route table: spoke và platform chỉ đi tới hub |
| Mạng | **Security list** | Tường lửa cấp **subnet** (mọi VNIC trong subnet) | Rule nền tối thiểu; default SL của mọi VCN bị khóa trống |
| Mạng | **NSG** | Tường lửa cấp **VNIC** theo vai trò, rule có thể tham chiếu NSG khác ("chỉ worker được vào DB") | 5 NSG: Public LB, Private LB, Kubernetes API, worker, data |
| Mạng | **OCI Network Firewall** | Tường lửa thế hệ mới do Oracle quản lý: lọc theo địa chỉ/cổng, **IPS** chặn tấn công, ghi log traffic và threat | FW-DMZ cho chiều vào, FW-INT cho egress và đông–tây; rule cuối DROP có log |
| Bảo mật | **Vault + Master Encryption Key** | Lưu và quản lý khóa mã hóa (HSM) và secret; dữ liệu mã hóa bằng khóa của khách hàng (CMK) thay vì khóa của Oracle | 1 vault, key AES-256 HSM; mã hóa boot volume, PV, Kubernetes secret, bucket audit; 2 secret do Vault tự sinh |
| Bảo mật | **Cloud Guard** | Liên tục phát hiện cấu hình sai và hoạt động bất thường, sinh *problem* | Target phủ toàn LZ với recipe của Oracle |
| Bảo mật | **Security Zone** | **Chặn ngay** thao tác vi phạm chính sách (bucket public, subnet public…) thay vì chỉ cảnh báo | Zone trên `cmp-lzp-security`, 7 policy |
| Bảo mật | **Vulnerability Scanning (VSS)** | Quét lỗ hổng hệ điều hành/cổng mở của máy | Host scan target cho project AIMS |
| Bảo mật | **Bastion** | Truy cập quản trị vào tài nguyên private mà không cần IP public hay VPN; phiên có thời hạn, có audit | Bastion ở subnet mgmt, chỉ cho IP admin, phiên SOCKS5 cho kubectl/SSH |
| Bảo mật | **WAF** | Lọc HTTP trước khi tới ứng dụng: chặn SQLi/XSS/RCE, giới hạn tần suất, giới hạn đường dẫn quản trị | Gắn vào Public LB; OWASP, rate limit, allowlist `/admin` |
| Giám sát | **Logging** | Thu log của dịch vụ: VCN flow log, log LB, WAF, firewall, ghi bucket | 22 log trong `lg-tndat-lzp-security` |
| Giám sát | **Audit + Service Connector** | Audit ghi mọi lời gọi API; Service Connector chuyển audit sang bucket để lưu lâu dài | Audit → bucket `bkt-tndat-lzp-audit-archive` (CMK) |
| Giám sát | **Events + Notifications** | Bắt sự kiện thay đổi nhạy cảm (IAM, mạng, key, Cloud Guard) và gửi thông báo | 4 Events rule → topic `topic-tndat-lzp-security` |
| Giám sát | **Monitoring alarm** | Cảnh báo theo metric | Node OKE không ACTIVE; backend LB không khỏe |
| Chi phí | **Budget** | Ngân sách và cảnh báo khi chi tiêu vượt ngưỡng | 100 USD/tháng, 2 alert rule |
| Ứng dụng | **OKE** | Kubernetes do Oracle quản lý control plane | API private, 3 worker ở 3 fault domain, secret mã hóa bằng CMK |
| Ứng dụng | **Load balancer** | Phân phối traffic; Public LB nhận Internet, Private LB nhận traffic nội bộ vào cluster | Public LB ở hub (HTTPS, TLS 1.2), Private LB ở spoke do OKE tạo |
| IaC | **ORM, Object Storage (state)** | Chạy Terraform và lưu state an toàn, có khóa và phiên bản | Stack `orm-tndat-lz-core`; bucket `tndat-lz-tfstate` |

---

# 3. Cấu trúc mã nguồn

| Thư mục | Nội dung |
|---|---|
| `terraform/modules/compartments` | Cây compartment tối đa 4 cấp từ một map phẳng |
| `terraform/modules/iam` | Group, dynamic group, policy |
| `terraform/modules/network` | Nhiều VCN + DRG; route table, security list, NSG, ingress route table khai báo bằng dữ liệu |
| `terraform/modules/network-firewall` | OCI Network Firewall + policy (address list, service, rule, `deny-all-log`) + log |
| `terraform/modules/security` | Vault, Cloud Guard, Security Zone, VSS, Bastion, Logging, Events, Budget |
| `terraform/modules/oke-cluster` | Cụm OKE private, CMK, node pool 3 fault domain, alarm |
| `terraform/modules/public-ingress` | Public LB (HTTP/HTTPS) + WAF + log + alarm |
| `terraform/modules/workload-vm` | VM hardened cho workload dạng máy ảo |
| `terraform/stacks/lz-core` | Stack LZ (chạy trên ORM, Terraform 1.5.x) |
| `terraform/stacks/app-aims` | Stack ứng dụng AIMS (Terraform CLI, state trên Object Storage) |
| `terraform/examples` | File biến mẫu: 1 OE và multi-OE |
| `k8s/aims-oke` | Phần Kubernetes bổ sung riêng cho LZ (StorageClass CMK, PostgreSQL dùng secret Vault, Private LB) |
| `docs/reports` | Hai báo cáo (bản Word và bản Markdown) cùng ảnh chụp Console |
| `docs/architecture/png`, `HLD_LZ_OCI_tndat_LAB.drawio` | Sơ đồ kiến trúc của lab (theo mẫu HLD) |
| `oci-landing-zone-operating-entities` | Bản tham chiếu OCI OE Landing Zone của Oracle (blueprint generic_v1) |

Các script vận hành dùng trong quá trình làm lab (khởi tạo bằng OCI CLI, đẩy stack lên ORM, bật/tắt firewall, kiểm chứng, thống kê cấu hình, gỡ bỏ) không đưa vào repo; báo cáo mô tả các bước đó ở mục 6 và mục 9.

**Nguyên tắc thiết kế module**

1. Module **không biết gì về tndat/AIMS** — mọi tên, CIDR, quyền đều là input.
2. Topology khai báo bằng **dữ liệu** (map lồng nhau); module tự sinh tài nguyên bằng `for_each`.
3. Khóa của `for_each` luôn **tĩnh** (biết lúc plan), giá trị OCID có thể chưa biết.
4. Mọi thành phần bảo mật có cờ bật/tắt riêng.
5. Stack `lz-core` tương thích Terraform 1.5 (ORM).

---

# 4. Chi tiết các module

## 4.1. Module `compartments`

**Bài toán:** Terraform không cho một tài nguyên dùng `for_each` tham chiếu chính nó, nên không dựng được cây compartment đệ quy bằng một tài nguyên. **Giải pháp:** module nhận map phẳng (mỗi phần tử khai báo compartment cha), tách thành 4 cấp; mỗi cấp là một tài nguyên, cấp sau tham chiếu id cấp trước. Một điều kiện kiểm tra chặn cấu hình sai (cha không tồn tại hoặc sâu quá 4 cấp). Cờ `enable_delete` cho phép Terraform xóa compartment khi destroy.

## 4.2. Module `iam`

Tạo **group**, **dynamic group** (ở Default identity domain — đối tượng cấp tenancy) và **policy** (gắn ở compartment LZ). Câu lệnh policy do stack sinh sẵn và dùng cú pháp *compartment id &lt;OCID&gt;* để không phụ thuộc đường dẫn tên. Policy luôn được tạo sau group vì câu lệnh tham chiếu tên group.

| Group / Dynamic group | Vai trò |
|---|---|
| `grp-tndat-lzp-admins` | Toàn quyền nhưng chỉ trong `tndat-lz-cmp` |
| `grp-tndat-lzp-security-admins` | Toàn quyền compartment security; vận hành Cloud Guard, VSS, Events; đọc audit |
| `grp-tndat-lzp-network-admins` | Quản lý mạng, load balancer, firewall ở các compartment network |
| `grp-tndat-lzp-auditors` | Chỉ đọc toàn LZ và audit |
| `grp-tndat-lzp-aims-prod-admins` | Toàn quyền project; chỉ **dùng** (không sửa) mạng; secret `aims-prod-*`; phiên Bastion |
| `dg-tndat-lzp-aims-prod-instances` | Máy trong project: chỉ đọc secret `aims-prod-*` |

Toàn bộ câu lệnh policy thực tế ở §6.5 (phần IAM).

## 4.3. Module `network`

Một module dựng **toàn bộ topology hub-spoke**: nhiều VCN, gateway, route table, security list, NSG, subnet và một DRG kèm DRG route table. Điểm thiết kế:

- **Next hop ký hiệu** cho route rule: Internet Gateway, NAT, Service Gateway, DRG, hoặc OCID bất kỳ (private IP của firewall). Với Service Gateway, module tự lấy nhãn "All &lt;region&gt; Services In Oracle Services Network".
- **Đối tượng ký hiệu** cho rule bảo mật: CIDR, Oracle Services Network, hoặc một NSG khác cùng VCN.
- **Default security list** của mọi VCN bị **khóa trống** (CIS 2.5).
- Route table tạo **sau** DRG attachment vì route tới DRG chỉ hợp lệ khi DRG đã gắn vào VCN.
- **DRG route table tĩnh** (không import động): hub thấy mọi spoke, spoke chỉ thấy hub ⇒ spoke không nói chuyện trực tiếp được với nhau.
- **Ingress route table** gắn vào IGW, NAT Gateway và DRG attachment của hub, tách khỏi route table của subnet để tránh vòng phụ thuộc.

NSG của spoke viết theo tài liệu *Network Resource Configuration for Cluster Creation* của OKE (flannel overlay): worker ↔ worker mọi giao thức; worker → API 6443/12250; API → worker; Private LB → NodePort 30000–32767 và 10256 (health check kube-proxy); Bastion (hub mgmt) → API 6443 và worker 22; chỉ worker được vào cổng 5432 của NSG data.

## 4.4. Module `security`

Gom các dịch vụ bảo mật/giám sát của LZ (tương ứng trang "4. SEC - POSTURE" của HLD và các add-on OE):

| Nhóm | Tài nguyên | Bật/tắt |
|---|---|---|
| Vault | Vault, Master Encryption Key AES-256 **HSM**, policy cho Object Storage/Block Storage dùng key, thời gian chờ DNS và IAM lan truyền | `enable_vault` |
| Cloud Guard, Security Zone | Cloud Guard **target** cho `tndat-lz-cmp` với recipe của Oracle; **Security Zone** + recipe tùy biến (chọn policy theo tên dễ đọc) | `enable_cloud_guard_target`, `security_zones` |
| VSS | Host scan recipe + target, policy cho dịch vụ VSS | danh sách compartment cần quét |
| Bastion | OCI Bastion, bật DNS proxy cho phiên SOCKS5 | đặt `bastion` rỗng để tắt |
| Logging | Log group, **VCN Flow Logs** mọi subnet, bucket audit (CMK), **Service Connector** đưa audit sang Object Storage, write log của bucket | `enable_audit_archive` |
| Notifications | Topic + 4 Events rule (IAM, mạng, Cloud Guard, KMS) | `enable_event_rules` |
| Budget | Budget + alert rule | đặt `budget` rỗng để tắt |

Recipe Cloud Guard của Oracle được tìm theo tên; nếu không tìm đủ thì plan dừng với thông báo lỗi rõ ràng thay vì tạo target thiếu recipe.

## 4.5. Module `oke-cluster`, `public-ingress` và `workload-vm`

| Module | Tạo gì | Hardening mặc định |
|---|---|---|
| `oke-cluster` | Cụm OKE + node pool | API endpoint **private** (subnet oke-api + NSG); Kubernetes secret mã hóa bằng **CMK**; worker không IP public, rải **3 fault domain**; boot volume CMK + mã hóa in-transit; **tắt IMDSv1**; Service LoadBalancer chỉ đặt ở subnet app-lb; alarm số node ACTIVE |
| `public-ingress` | Public LB (subnet public-lb của hub) + chứng chỉ + listener HTTP/HTTPS + WAF + log LB/WAF + alarm backend unhealthy | TLS 1.2, cipher `oci-modern-ssl-cipher-suite-v1`; WAF OWASP + rate limit + allowlist `/admin`; backend là danh sách IP:port |
| `workload-vm` | 1 VM private cho workload dạng máy ảo | Shielded instance, CMK, IMDSv2, mã hóa in-transit, agent Bastion/VSS |

AIMS dùng `oke-cluster` + `public-ingress`. Cụm: Kubernetes v1.36.4, BASIC_CLUSTER, CNI flannel overlay, node pool 3 × VM.Standard.E4.Flex (2 OCPU / 16 GB).

## 4.6. Module `network-firewall` (Hub A)

Tạo **OCI Network Firewall** (NGFW có IDS/IPS, do Oracle quản lý) cùng **policy** khai báo bằng dữ liệu: address list, service, service list và security rule. Mỗi firewall có policy riêng, kèm threat log và traffic log.

- **Rule DROP tường minh ở cuối.** Các rule cho phép được viết không chồng lấn; rule `deny-all-log` luôn được tạo sau cùng nên nằm cuối policy. Kết nối rơi vào *implicit deny* của firewall **không được ghi** traffic log, còn rule DROP tường minh thì có — cần cho điều tra và PCI DSS 10.2.
- **Policy đang gắn vào firewall không sửa được** (OCI báo *IncorrectState*). Module **xoay vòng policy**: tên policy chứa mã hash nội dung; khi nội dung đổi, Terraform tạo **policy mới** đủ rule → chuyển firewall sang policy mới → xóa policy cũ. Firewall không lúc nào ở trạng thái không có policy.
- **Bẫy create_before_destroy lan truyền.** Cờ này lan sang mọi tài nguyên mà policy phụ thuộc. Bản đầu truyền subnet vào cùng biến với nội dung policy nên mọi subnet bị ảnh hưởng: khi thay subnet spoke, Terraform tạo subnet mới trước khi xóa subnet cũ và OCI từ chối vì trùng CIDR. Sửa: tách subnet thành biến riêng.
- **Bật firewall theo 3 bước** (giống OE Hub A). Route table cần OCID private IP của firewall, mà firewall lại nằm trong subnet của chính VCN hub ⇒ tham chiếu trực tiếp tạo vòng phụ thuộc. Cách làm:
  1. Tạo subnet, firewall, policy, log; routing giữ như Hub E.
  2. Đọc OCID private IP bằng data source theo tên subnet và IP (không tạo vòng), chuyển toàn bộ route table sang firewall; NAT của spoke vẫn giữ.
  3. Xóa NAT của spoke. Phải tách bước vì Terraform mặc định xóa tài nguyên trước rồi mới sửa route table đang trỏ vào nó (OCI báo *409-Conflict*).
  4. Gỡ firewall làm ngược lại: trả routing về Hub E trước rồi mới xóa firewall.

Policy firewall thực tế ở §6.8.

---

# 5. Các stack

## 5.1. Stack `lz-core` (Compartment + IAM + Network + Security)

Toàn bộ topology sinh từ **một biến dữ liệu** `workloads`:

| Mức | Giá trị trong lab | Sinh ra |
|---|---|---|
| Workload (OE) | `aims` — "AIMS - An Internet Media Store" | `cmp-lzp-aims` |
| Môi trường | `prod`, VCN 10.157.4.0/22 | `cmp-lzp-aims-prod`, `-network`, `-project`; `vcn-lzp-aims-prod` |
| Subnet | workers-db /23, app-lb /26, oke-api /28, data-svc /26 | 4 subnet, 4 NSG theo OKE, flow log |
| Quyền | admin workload, instance principal | group, dynamic group, policy, VSS target |
| Định tuyến | spoke sau DRG | DRG attachment, DRG route rule, address list firewall |

Biến `platform_vcn` (mặc định 10.157.1.0/24, 4 subnet) sinh `vcn-lzp-platform` và `drgrt-lzp-platform`. Stack kiểm tra đang chạy ở **home region** (IAM chỉ tạo được ở home region), sau đó ghép 5 module: compartments, iam, network, security, network-firewall.

Output `workload_landing` gói mọi OCID mà stack ứng dụng cần (compartment, subnet, NSG, vault, key, log group, topic, bastion) — đây là **hợp đồng** giữa tầng LZ và tầng ứng dụng. File `schema.yaml` sinh form nhập biến trên ORM.

## 5.2. Stack `app-aims`

- **State** lưu ở Object Storage `tndat-lz-tfstate` (có versioning), không nằm trên máy cá nhân.
- **Secret do Vault tự sinh**: mật khẩu PostgreSQL và khóa bí mật của Django không đi qua Terraform nên **không nằm trong state**; bước cài Kubernetes đọc secret bằng quyền admin workload rồi tạo Kubernetes Secret, không ghi ra đĩa.
- Gồm cụm OKE + node pool và Public LB + WAF. Public LB trỏ tới **IP Private LB** do OKE tạo ⇒ triển khai 2 pha: hạ tầng → Kubernetes (lấy IP Private LB) → gắn backend cho Public LB.
- LB/WAF từ bản chạy VM trước được chuyển sang module mới mà **không tạo lại**, giữ nguyên IP public 141.147.178.109, chứng chỉ, WAF, log.
- Image ứng dụng **pin theo digest** (bản CI đã ký) để tag không bị ghi đè.

**Phần Kubernetes:**

| Thành phần | Triển khai | Ghi chú |
|---|---|---|
| Truy cập cluster | kubeconfig trỏ endpoint private, đi qua tunnel SOCKS5 của Bastion | Không mở API ra Internet |
| Namespace | `aims`, `data`, `ingress-system`, `cnpg-system`, `cicd` | Pod Security Admission **restricted** |
| StorageClass | `oci-bv-retain`: gắn kiểu paravirtualized, volume mã hóa bằng MEK, giữ volume khi xóa PVC | Bắt buộc paravirtualized vì node bật mã hóa in-transit |
| PostgreSQL HA | Operator CloudNativePG 0.29.0, 3 instance × PVC 50 GiB | Mật khẩu lấy từ Vault |
| Kafka | **Không triển khai** (giảm tài nguyên) | Dịch vụ tự tắt Kafka; luồng sự kiện order → inventory → payment không chạy; duyệt sản phẩm, giỏ hàng, đăng nhập vẫn chạy |
| AIMS | Helm chart: 11 dịch vụ × 2 replica | Image pin digest |
| Ingress | ingress-nginx 4.15.1, Service LoadBalancer **internal** ở subnet app-lb, NSG `nsg-lzp-aims-prod-app-lb` | IP Private LB 10.157.6.30 là backend của Public LB |

---

# 6. Quy trình triển khai từng bước và kết quả

## 6.1. Chuẩn bị

| Kiểm tra | Kết quả |
|---|---|
| Phiên bản OCI CLI / Terraform | 3.97.1 / 1.16.4 |
| Home region | `ap-tokyo-1` |
| Quyền của user | Thuộc group có quyền quản trị tenancy |

## 6.2. Bước 1 — Bootstrap bằng OCI CLI

Script bootstrap tạo compartment `tndat-lz-cmp` dưới `mb-home-cmp`, bucket `tndat-lz-tfstate` (private, bật versioning) và ghi file môi trường cho các bước sau.

![Ảnh 1.1 — Compartment tndat-lz-cmp dưới mb-home-cmp](img/bc1/anh-1.01-compartment-tndat-lz-cmp.png){width=6.3in}

![Ảnh 1.2 — Bucket tndat-lz-tfstate](img/bc1/anh-1.02-bucket-tfstate.png){width=6.3in}

## 6.3. Bước 2 — Kiểm tra và plan trên máy cá nhân

Kiểm tra cú pháp và định dạng toàn bộ mã: hợp lệ. Plan lần đầu: 87 tài nguyên cần tạo. Kiểm tra lại bằng Terraform 1.5.7 (phiên bản ORM hỗ trợ): hợp lệ.

## 6.4. Bước 3 — Triển khai lz-core qua OCI Resource Manager

Script đóng gói `modules/` và `stacks/lz-core/` thành file zip, tạo stack `orm-tndat-lz-core` (Terraform 1.5.x), chạy job plan, job apply (tự duyệt) rồi xuất output. Kết quả: plan và apply SUCCEEDED; plan chạy lại cho kết quả **No changes**.

![Ảnh 1.3 — Stack ORM orm-tndat-lz-core](img/bc1/anh-1.03-orm-stack.png){width=6.3in}

![Ảnh 1.4 — Job Plan/Apply của stack](img/bc1/anh-1.04-orm-jobs.png){width=6.3in}

![Ảnh 1.5 — Log job Apply](img/bc1/anh-1.05-orm-apply-log.png){width=6.3in}

![Ảnh 1.6 — Outputs của job Apply mới nhất (compartment_ids, workload_landing, hub_firewall)](img/bc1/anh-1.6.png){width=6.3in}

![Ảnh 1.7 — Variables sinh từ schema.yaml](img/bc1/anh-1.07-orm-variables.png){width=6.3in}

![Ảnh 1.8 — Detect drift](img/bc1/anh-1.08-orm-drift.png){width=6.3in}

## 6.5. Bước 4 — Kiểm tra từng thành phần

Các bảng trong mục này được **sinh tự động từ cấu hình thật** (đọc bằng OCI CLI ngày 07/12/2026), bổ sung cho ảnh chụp Console (Console chỉ hiện danh sách, muốn xem rule phải mở từng mục).

### Compartment

![Ảnh 1.9a — Compartment con của tndat-lz-cmp](img/bc1/anh-1.09a-child-compartments.png){width=6.3in}

![Ảnh 1.9b — cmp-lzp-aims-prod và 2 compartment con](img/bc1/anh-1.09b-cmp-lzp-aims-prod.png){width=6.3in}

| Compartment | Compartment cha | Mô tả |
|-------------------------|-----------------|------------------------------------------------|
| tndat-lz-cmp | mb-home-cmp | Landing Zone lab (Terraform + ORM) - owner tndat |
| cmp-lzp-aims-prod | cmp-lzp-aims | AIMS - An Internet Media Store - prod |
| cmp-lzp-aims-prod-network | cmp-lzp-aims-prod | Network aims-prod (spoke VCN) |
| cmp-lzp-aims-prod-project | cmp-lzp-aims-prod | Project aims-prod (compute, LB, WAF) |
| cmp-lzp-network | tndat-lz-cmp | LZ shared network: hub VCN, DRG |
| cmp-lzp-platform | tndat-lz-cmp | LZ shared platform services |
| cmp-lzp-security | tndat-lz-cmp | LZ shared security: vault, logging, bastion, security zone |
| cmp-lzp-aims | tndat-lz-cmp | Workload/OE AIMS - An Internet Media Store |

### IAM

Domain *Default* và mọi group/dynamic group nằm ở **root compartment** của tenancy, còn policy của lab nằm ở `tndat-lz-cmp`. Trang Group **không hiển thị quyền**: quyền nằm ở Policy, và policy tham chiếu group bằng tên. Terraform chỉ tạo group (vai trò) và policy (quyền); việc gán người vào group do quản trị danh tính làm, nên group mới tạo sẽ rỗng.

![Ảnh 1.10 — 5 group grp-tndat-lzp-*](img/bc1/anh-1.10-groups.png){width=6.3in}

![Ảnh 1.11 — Thành viên của grp-tndat-lzp-admins](img/bc1/anh-1.11-group-users.png){width=6.3in}

![Ảnh 1.12 — 9 policy pol-tndat-lzp-* trong tndat-lz-cmp](img/bc1/anh-1.12.png){width=6.3in}

![Ảnh 1.13d — Statement của pol-tndat-lzp-auditors](img/bc1/anh-1.13d-pol-auditors.png){width=6.3in}

![Ảnh 1.14 — Statement của pol-tndat-lzp-aims-prod](img/bc1/anh-1.14-pol-aims-prod.png){width=6.3in}

![Ảnh 1.15 — Matching rule của dynamic group](img/bc1/anh-1.15-dynamic-group.png){width=6.3in}

**Group, dynamic group và toàn bộ câu lệnh policy** (tên compartment/key thay cho OCID):

| Group | Mô tả |
|------------------------------|-------------------------------------|
| grp-tndat-lzp-admins | Quản trị toàn bộ LZ tndat-lzp |
| grp-tndat-lzp-aims-prod-admins | Quản trị workload aims-prod |
| grp-tndat-lzp-auditors | Chỉ đọc + audit toàn LZ |
| grp-tndat-lzp-network-admins | Quản trị mạng LZ: hub, DRG, spoke VCN |
| grp-tndat-lzp-security-admins | Quản trị bảo mật LZ: vault, cloud guard, VSS, log |


| Dynamic group | Matching rule |
|--------------------------------|------------------------------------------------------------|
| dg-tndat-lzp-aims-prod-instances | ALL {instance.compartment.id = '\<cmp-lzp-aims-prod-project>'} |


**pol-tndat-lzp-admins** — đặt ở compartment `tndat-lz-cmp`, 1 câu. LZ admins

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow group grp-tndat-lzp-admins to manage all-resources in compartment id \<tndat-lz-cmp> |


**pol-tndat-lzp-aims-prod** — đặt ở compartment `tndat-lz-cmp`, 23 câu. Workload aims-prod: admin group + instance principal

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow group grp-tndat-lzp-aims-prod-admins to manage all-resources in compartment id \<cmp-lzp-aims-prod-project> |
| 2 | Allow group grp-tndat-lzp-aims-prod-admins to read virtual-network-family in compartment id \<cmp-lzp-aims-prod-network> |
| 3 | Allow group grp-tndat-lzp-aims-prod-admins to use subnets in compartment id \<cmp-lzp-aims-prod-network> |
| 4 | Allow group grp-tndat-lzp-aims-prod-admins to use vnics in compartment id \<cmp-lzp-aims-prod-network> |
| 5 | Allow group grp-tndat-lzp-aims-prod-admins to use network-security-groups in compartment id \<cmp-lzp-aims-prod-network> |
| 6 | Allow group grp-tndat-lzp-aims-prod-admins to use subnets in compartment id \<cmp-lzp-network> |
| 7 | Allow group grp-tndat-lzp-aims-prod-admins to use network-security-groups in compartment id \<cmp-lzp-network> |
| 8 | Allow group grp-tndat-lzp-aims-prod-admins to use vnics in compartment id \<cmp-lzp-network> |
| 9 | Allow group grp-tndat-lzp-aims-prod-admins to manage secret-family in compartment id \<cmp-lzp-security> where target.secret.name = /aims-prod-*/ |
| 10 | Allow group grp-tndat-lzp-aims-prod-admins to use vaults in compartment id \<cmp-lzp-security> |
| 11 | Allow group grp-tndat-lzp-aims-prod-admins to use keys in compartment id \<cmp-lzp-security> |
| 12 | Allow group grp-tndat-lzp-aims-prod-admins to use bastion in compartment id \<cmp-lzp-security> |
| 13 | Allow group grp-tndat-lzp-aims-prod-admins to manage bastion-session in compartment id \<cmp-lzp-security> |
| 14 | Allow group grp-tndat-lzp-aims-prod-admins to use log-groups in compartment id \<cmp-lzp-security> |
| 15 | Allow group grp-tndat-lzp-aims-prod-admins to manage logs in compartment id \<cmp-lzp-security> |
| 16 | Allow dynamic-group dg-tndat-lzp-aims-prod-instances to read secret-bundles in compartment id \<cmp-lzp-security> where target.secret.name = /aims-prod-*/ |
| 17 | Allow any-user to manage load-balancers in compartment id \<cmp-lzp-aims-prod-project> where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '\<cmp-lzp-aims-prod-project>'} |
| 18 | Allow any-user to use virtual-network-family in compartment id \<cmp-lzp-aims-prod-network> where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '\<cmp-lzp-aims-prod-project>'} |
| 19 | Allow any-user to manage volume-family in compartment id \<cmp-lzp-aims-prod-project> where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '\<cmp-lzp-aims-prod-project>'} |
| 20 | Allow any-user to use instances in compartment id \<cmp-lzp-aims-prod-project> where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '\<cmp-lzp-aims-prod-project>'} |
| 21 | Allow any-user to use keys in compartment id \<cmp-lzp-security> where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '\<cmp-lzp-aims-prod-project>', target.key.id = '\<ocid>.abxhiljrpidzfhsfsmta6brrtcuacfd5r4ppwzq3377jndbypwidvhksb5bq'} |
| 22 | Allow any-user to use key-delegate in compartment id \<cmp-lzp-security> where ALL {request.principal.type = 'cluster', request.principal.compartment.id = '\<cmp-lzp-aims-prod-project>', target.key.id = '\<ocid>.abxhiljrpidzfhsfsmta6brrtcuacfd5r4ppwzq3377jndbypwidvhksb5bq'} |
| 23 | Allow any-user to use key-delegate in compartment id \<cmp-lzp-security> where ALL {request.principal.type = 'nodepool', target.key.id = '\<ocid>.abxhiljrpidzfhsfsmta6brrtcuacfd5r4ppwzq3377jndbypwidvhksb5bq'} |


**pol-tndat-lzp-auditors** — đặt ở compartment `tndat-lz-cmp`, 2 câu. Auditors (read-only)

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow group grp-tndat-lzp-auditors to read all-resources in compartment id \<tndat-lz-cmp> |
| 2 | Allow group grp-tndat-lzp-auditors to read audit-events in compartment id \<tndat-lz-cmp> |


**pol-tndat-lzp-kms-services** — đặt ở compartment `tndat-lz-cmp`, 2 câu. Cho phép dịch vụ OCI dùng Master Encryption Key của LZ

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow service objectstorage-ap-tokyo-1 to use keys in compartment id \<cmp-lzp-security> |
| 2 | Allow service blockstorage to use keys in compartment id \<cmp-lzp-security> |


**pol-tndat-lzp-network-admins** — đặt ở compartment `tndat-lz-cmp`, 6 câu. Network admins

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow group grp-tndat-lzp-network-admins to manage virtual-network-family in compartment id \<cmp-lzp-network> |
| 2 | Allow group grp-tndat-lzp-network-admins to manage load-balancers in compartment id \<cmp-lzp-network> |
| 3 | Allow group grp-tndat-lzp-network-admins to manage network-firewall-family in compartment id \<cmp-lzp-network> |
| 4 | Allow group grp-tndat-lzp-network-admins to read all-resources in compartment id \<tndat-lz-cmp> |
| 5 | Allow group grp-tndat-lzp-network-admins to manage virtual-network-family in compartment id \<cmp-lzp-aims-prod-network> |
| 6 | Allow group grp-tndat-lzp-network-admins to manage virtual-network-family in compartment id \<cmp-lzp-platform> |


**pol-tndat-lzp-oke-service** — đặt ở compartment `tndat-lz-cmp`, 2 câu. OKE service uses LZ master key

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow service oke to use keys in compartment id \<cmp-lzp-security> where target.key.id = '\<ocid>.abxhiljrpidzfhsfsmta6brrtcuacfd5r4ppwzq3377jndbypwidvhksb5bq' |
| 2 | Allow service oke to use key-delegate in compartment id \<cmp-lzp-security> where target.key.id = '\<ocid>.abxhiljrpidzfhsfsmta6brrtcuacfd5r4ppwzq3377jndbypwidvhksb5bq' |


**pol-tndat-lzp-sch-audit** — đặt ở compartment `tndat-lz-cmp`, 2 câu. Cho phép Service Connector ghi audit log vào bucket lưu trữ

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow any-user to manage objects in compartment id \<cmp-lzp-security> where all {request.principal.type='serviceconnector', target.bucket.name='bkt-tndat-lzp-audit-archive', request.principal.compartment.id='\<cmp-lzp-security>'} |
| 2 | Allow any-user to read buckets in compartment id \<cmp-lzp-security> where all {request.principal.type='serviceconnector', request.principal.compartment.id='\<cmp-lzp-security>'} |


**pol-tndat-lzp-security-admins** — đặt ở compartment `tndat-lz-cmp`, 6 câu. Security admins

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow group grp-tndat-lzp-security-admins to manage all-resources in compartment id \<cmp-lzp-security> |
| 2 | Allow group grp-tndat-lzp-security-admins to read all-resources in compartment id \<tndat-lz-cmp> |
| 3 | Allow group grp-tndat-lzp-security-admins to manage cloud-guard-family in compartment id \<tndat-lz-cmp> |
| 4 | Allow group grp-tndat-lzp-security-admins to manage vss-family in compartment id \<tndat-lz-cmp> |
| 5 | Allow group grp-tndat-lzp-security-admins to manage cloudevents-rules in compartment id \<tndat-lz-cmp> |
| 6 | Allow group grp-tndat-lzp-security-admins to read audit-events in compartment id \<tndat-lz-cmp> |


**pol-tndat-lzp-vss-service** — đặt ở compartment `tndat-lz-cmp`, 4 câu. Quyền cho Vulnerability Scanning Service quét compute trong LZ

| # | Câu lệnh |
|---|------------------------------------------------------------|
| 1 | Allow service vulnerability-scanning-service to manage instances in compartment id \<cmp-lzp-aims-prod-project> |
| 2 | Allow service vulnerability-scanning-service to read compartments in compartment id \<cmp-lzp-aims-prod-project> |
| 3 | Allow service vulnerability-scanning-service to read vnics in compartment id \<cmp-lzp-aims-prod-project> |
| 4 | Allow service vulnerability-scanning-service to read vnic-attachments in compartment id \<cmp-lzp-aims-prod-project> |

### Network

![Ảnh 1.16 — Subnet của vcn-lzp-hub](img/bc1/anh-1.16-vcn-hub-subnets.png){width=6.3in}

![Ảnh 1.17 — Route rule của rt-lzp-hub-public-lb](img/bc1/anh-1.17-rt-hub-public-lb.png){width=6.3in}

![Ảnh 1.18 — Security rule của nsg-lzp-hub-public-lb](img/bc1/anh-1.18-nsg-hub-public-lb.png){width=6.3in}

![Ảnh 1.19 — vcn-lzp-hub-default-sl-locked không có rule](img/bc1/anh-1.19-sl-hub-default-locked.png){width=6.3in}

![Ảnh 1.20a — DRG attachment của spoke vcn-lzp-aims-prod (drgrt-lzp-spoke)](img/bc1/anh-1.20a-drg-attach-spoke.png){width=6.3in}

![Ảnh 1.20b — DRG attachment của vcn-lzp-hub (drgrt-lzp-hub)](img/bc1/anh-1.20b-drg-attach-hub.png){width=6.3in}

![Ảnh 1.21a — Subnet của vcn-lzp-aims-prod](img/bc1/anh-1.21a-vcn-aims-prod-subnets.png){width=6.3in}

![Ảnh 1.21b — NSG của vcn-lzp-aims-prod](img/bc1/anh-1.21b-vcn-aims-prod-nsg.png){width=6.3in}

![Ảnh 1.21c — 4 subnet của vcn-lzp-platform](img/bc1/anh-1.21c.png){width=6.3in}

#### Subnet

Bảng dưới liệt kê **mọi subnet** đang có, kèm route table và security list gắn vào subnet (NSG gắn ở cấp VNIC, xem bảng NSG).

| VCN | Subnet | CIDR | Loại | Route table | Security list | Compartment |
|-----------------|-----------------------------|---------------|-------|------------------------|---------------------|-------------------------|
| vcn-lzp-hub | sn-lzp-hub-fw-dmz | 10.157.0.0/27 | Public | rt-lzp-hub-fw-dmz | sl-lzp-hub-fw-dmz | cmp-lzp-network |
| vcn-lzp-hub | sn-lzp-hub-public-lb | 10.157.0.32/27 | Public | rt-lzp-hub-public-lb | sl-lzp-hub-base | cmp-lzp-network |
| vcn-lzp-hub | sn-lzp-hub-fw-int | 10.157.0.64/28 | Private | rt-lzp-hub-fw-int | sl-lzp-hub-fw-int | cmp-lzp-network |
| vcn-lzp-hub | sn-lzp-hub-dns | 10.157.0.80/28 | Private | rt-lzp-hub-mgmt | sl-lzp-hub-dns | cmp-lzp-network |
| vcn-lzp-hub | sn-lzp-hub-mgmt | 10.157.0.96/27 | Private | rt-lzp-hub-mgmt | sl-lzp-hub-mgmt | cmp-lzp-network |
| vcn-lzp-hub | sn-lzp-hub-monitoring | 10.157.0.128/27 | Private | rt-lzp-hub-mgmt | sl-lzp-hub-monitoring | cmp-lzp-network |
| vcn-lzp-platform | sn-lzp-platform-mgmt | 10.157.1.0/27 | Private | rt-lzp-platform | sl-lzp-platform-base | cmp-lzp-platform |
| vcn-lzp-platform | sn-lzp-platform-shared-svc | 10.157.1.32/27 | Private | rt-lzp-platform | sl-lzp-platform-base | cmp-lzp-platform |
| vcn-lzp-platform | sn-lzp-platform-cicd | 10.157.1.64/27 | Private | rt-lzp-platform | sl-lzp-platform-base | cmp-lzp-platform |
| vcn-lzp-platform | sn-lzp-platform-observability | 10.157.1.96/27 | Private | rt-lzp-platform | sl-lzp-platform-base | cmp-lzp-platform |
| vcn-lzp-aims-prod | sn-lzp-aims-prod-workers-db | 10.157.4.0/23 | Private | rt-lzp-aims-prod-private | sl-lzp-aims-prod-base | cmp-lzp-aims-prod-network |
| vcn-lzp-aims-prod | sn-lzp-aims-prod-app-lb | 10.157.6.0/26 | Private | rt-lzp-aims-prod-private | sl-lzp-aims-prod-base | cmp-lzp-aims-prod-network |
| vcn-lzp-aims-prod | sn-lzp-aims-prod-oke-api | 10.157.6.64/28 | Private | rt-lzp-aims-prod-private | sl-lzp-aims-prod-base | cmp-lzp-aims-prod-network |
| vcn-lzp-aims-prod | sn-lzp-aims-prod-data-svc | 10.157.6.128/26 | Private | rt-lzp-aims-prod-private | sl-lzp-aims-prod-base | cmp-lzp-aims-prod-network |

#### DRG: attachment và DRG route table

DRG route table quyết định traffic **đi ra khỏi** một attachment được chuyển tới đâu. Spoke và platform chỉ có một đường là về hub, nên không nói chuyện trực tiếp được với nhau; hub thấy mọi VCN.

| DRG attachment | VCN | DRG route table (định tuyến khi traffic RA khỏi attachment này) | VCN ingress route table |
|--------------------------------|-----------------|-------------------------------|----------------------|
| vcn-lzp-aims-prod-drg-attachment | vcn-lzp-aims-prod | drgrt-lzp-spoke | — |
| vcn-lzp-hub-drg-attachment | vcn-lzp-hub | drgrt-lzp-hub | rt-lzp-hub-drg-ingress |
| vcn-lzp-platform-drg-attachment | vcn-lzp-platform | drgrt-lzp-platform | — |


Ngoài 3 bảng của lab, DRG còn 2 bảng OCI tự tạo (Autogenerated Drg Route Table for VCN attachments; Autogenerated Drg Route Table for RPC, VC, and IPSec attachments) dùng import động; lab **không gắn** chúng vào attachment nào nên không ảnh hưởng định tuyến.


**drgrt-lzp-hub** — import động: Không (chỉ route tĩnh)

| # | Đích | Next hop (attachment) | Loại |
|---|--------------------------------|--------------------------------|------|
| 1 | 10.157.1.0/24 (vcn-lzp-platform) | vcn-lzp-platform-drg-attachment | STATIC |
| 2 | 10.157.4.0/22 (vcn-lzp-aims-prod) | vcn-lzp-aims-prod-drg-attachment | STATIC |


**drgrt-lzp-platform** — import động: Không (chỉ route tĩnh)

| # | Đích | Next hop (attachment) | Loại |
|---|-------------------|--------------------------|------|
| 1 | 0.0.0.0/0 (mọi nơi) | vcn-lzp-hub-drg-attachment | STATIC |


**drgrt-lzp-spoke** — import động: Không (chỉ route tĩnh)

| # | Đích | Next hop (attachment) | Loại |
|---|-------------------|--------------------------|------|
| 1 | 0.0.0.0/0 (mọi nơi) | vcn-lzp-hub-drg-attachment | STATIC |

#### Security list (cấp subnet)

| VCN | Security list | Số rule vào | Số rule ra | Gắn vào subnet |
|-----------------|-----------------------------------|-----|-----|------------------------------|
| vcn-lzp-hub | sl-lzp-hub-base | 2 | 0 | sn-lzp-hub-public-lb |
| vcn-lzp-hub | sl-lzp-hub-dns | 8 | 2 | sn-lzp-hub-dns |
| vcn-lzp-hub | sl-lzp-hub-fw-dmz | 5 | 1 | sn-lzp-hub-fw-dmz |
| vcn-lzp-hub | sl-lzp-hub-fw-int | 5 | 1 | sn-lzp-hub-fw-int |
| vcn-lzp-hub | sl-lzp-hub-mgmt | 2 | 2 | sn-lzp-hub-mgmt |
| vcn-lzp-hub | sl-lzp-hub-monitoring | 2 | 2 | sn-lzp-hub-monitoring |
| vcn-lzp-hub | vcn-lzp-hub-default-sl-locked | 0 | 0 | — |
| vcn-lzp-platform | sl-lzp-platform-base | 3 | 2 | sn-lzp-platform-observability, sn-lzp-platform-shared-svc, sn-lzp-platform-cicd, sn-lzp-platform-mgmt |
| vcn-lzp-platform | vcn-lzp-platform-default-sl-locked | 0 | 0 | — |
| vcn-lzp-aims-prod | sl-lzp-aims-prod-base | 2 | 0 | sn-lzp-aims-prod-app-lb, sn-lzp-aims-prod-workers-db, sn-lzp-aims-prod-oke-api, sn-lzp-aims-prod-data-svc |
| vcn-lzp-aims-prod | vcn-lzp-aims-prod-default-sl-locked | 0 | 0 | — |


**sl-lzp-hub-base** — VCN `vcn-lzp-hub`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|----------|----|------|--------|------------------|
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |


**sl-lzp-hub-dns** — VCN `vcn-lzp-hub`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|---------------------------------|----|------|--------|--------------------------------|
| Vào | 10.157.4.0/22 (vcn-lzp-aims-prod) | TCP | 53 | Stateful | DNS query (TCP) từ aims-prod |
| Vào | 10.157.4.0/22 (vcn-lzp-aims-prod) | UDP | 53 | Stateful | DNS query từ aims-prod |
| Vào | 10.157.0.0/24 (vcn-lzp-hub) | UDP | 53 | Stateful | DNS query từ hub |
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.157.0.0/24 (vcn-lzp-hub) | TCP | 53 | Stateful | DNS query (TCP) từ hub |
| Vào | 10.157.1.0/24 (vcn-lzp-platform) | UDP | 53 | Stateful | DNS query từ platform |
| Vào | 10.157.1.0/24 (vcn-lzp-platform) | TCP | 53 | Stateful | DNS query (TCP) từ platform |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |
| Ra | 10.0.0.0/8 | UDP | 53 | Stateful | Forward DNS nội bộ / on-prem |
| Ra | 10.0.0.0/8 | TCP | 53 | Stateful | Forward DNS nội bộ / on-prem (TCP) |


**sl-lzp-hub-fw-dmz** — VCN `vcn-lzp-hub`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|----------------------|------|------|--------|---------------------------------|
| Vào | 0.0.0.0/0 (mọi nơi) | TCP | 80 | Stateful | Internet -> LB (HTTP) qua FW-DMZ |
| Vào | 10.157.0.32/27 (sn-lzp-hub-public-lb) | Tất cả | Tất cả | Stateful | LB -> Internet (return) qua FW-DMZ |
| Vào | 0.0.0.0/0 (mọi nơi) | TCP | 443 | Stateful | Internet -> LB (HTTPS) qua FW-DMZ |
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |
| Ra | 0.0.0.0/0 (mọi nơi) | Tất cả | Tất cả | Stateful | FW-DMZ chuyển tiếp |


**sl-lzp-hub-fw-int** — VCN `vcn-lzp-hub`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|--------------------------------|------|------|--------|-------------------|
| Vào | 10.157.0.0/24 (vcn-lzp-hub) | Tất cả | Tất cả | Stateful | Hub -> FW-INT |
| Vào | 10.157.4.0/22 (vcn-lzp-aims-prod) | Tất cả | Tất cả | Stateful | aims-prod -> FW-INT |
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.157.1.0/24 (vcn-lzp-platform) | Tất cả | Tất cả | Stateful | platform -> FW-INT |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |
| Ra | 0.0.0.0/0 (mọi nơi) | Tất cả | Tất cả | Stateful | FW-INT chuyển tiếp |


**sl-lzp-hub-mgmt** — VCN `vcn-lzp-hub`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|-----------------------------------------|----|------|--------|--------------------------------|
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |
| Ra | 10.157.4.0/23 (sn-lzp-aims-prod-workers-db) | TCP | 22 | Stateful | Bastion -> SSH worker node |
| Ra | 10.157.6.64/28 (sn-lzp-aims-prod-oke-api) | TCP | 6443 | Stateful | Bastion -> Kubernetes API (kubectl) |


**sl-lzp-hub-monitoring** — VCN `vcn-lzp-hub`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|-------------------|----|------|--------|------------------------------------|
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |
| Ra | Oracle Services Network (mọi dịch vụ OCI) | TCP | Tất cả | Stateful | Monitoring/Logging Analytics qua SGW |
| Ra | 0.0.0.0/0 (mọi nơi) | TCP | 443 | Stateful | HTTPS ra ngoài (qua FW-INT khi Hub A) |


**vcn-lzp-hub-default-sl-locked** — VCN `vcn-lzp-hub`

Không có rule nào: chặn toàn bộ (default security list bị khóa trống theo CIS 2.5; subnet dùng SL riêng hoặc NSG).


**sl-lzp-platform-base** — VCN `vcn-lzp-platform`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|--------------------------------|----|------|--------|--------------------------------|
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.157.0.96/27 (sn-lzp-hub-mgmt) | TCP | 22 | Stateful | SSH qua Bastion |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |
| Ra | 0.0.0.0/0 (mọi nơi) | TCP | 443 | Stateful | HTTPS ra ngoài (qua FW-INT khi Hub A) |
| Ra | Oracle Services Network (mọi dịch vụ OCI) | TCP | Tất cả | Stateful | Oracle Services Network |


**vcn-lzp-platform-default-sl-locked** — VCN `vcn-lzp-platform`

Không có rule nào: chặn toàn bộ (default security list bị khóa trống theo CIS 2.5; subnet dùng SL riêng hoặc NSG).


**sl-lzp-aims-prod-base** — VCN `vcn-lzp-aims-prod`

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Kiểu | Mục đích |
|-----|----------|----|------|--------|------------------|
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Stateful | Path MTU discovery |
| Vào | 10.0.0.0/8 | ICMP | type 3 | Stateful | Destination unreachable (nội bộ) |


**vcn-lzp-aims-prod-default-sl-locked** — VCN `vcn-lzp-aims-prod`

Không có rule nào: chặn toàn bộ (default security list bị khóa trống theo CIS 2.5; subnet dùng SL riêng hoặc NSG).

#### Network Security Group (cấp VNIC)

**nsg-lzp-hub-public-lb** — VCN `vcn-lzp-hub`, 3 rule

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Mục đích |
|-----|-------------------------|----|----|-----------------|
| Vào | 0.0.0.0/0 (mọi nơi) | TCP | 80 | HTTP từ Internet |
| Vào | 0.0.0.0/0 (mọi nơi) | TCP | 443 | HTTPS từ Internet |
| Ra | 10.157.6.0/26 (sn-lzp-aims-prod-app-lb) | TCP | 80 | Public LB -> Private LB aims-prod |


**nsg-lzp-aims-prod-app-lb** — VCN `vcn-lzp-aims-prod`, 3 rule

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Mục đích |
|-----|-------------------------------------------|----|-----------|-----------------------|
| Vào | 10.157.0.32/27 (sn-lzp-hub-public-lb) | TCP | 80 | Public LB (hub) -> Private LB |
| Ra | 10.157.4.0/23 (sn-lzp-aims-prod-workers-db) | TCP | 10256 | Health check kube-proxy |
| Ra | 10.157.4.0/23 (sn-lzp-aims-prod-workers-db) | TCP | 30000–32767 | Private LB -> NodePort |


**nsg-lzp-aims-prod-data** — VCN `vcn-lzp-aims-prod`, 1 rule

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Mục đích |
|-----|-----------------------------|----|----|----------------------|
| Vào | NSG nsg-lzp-aims-prod-workers | TCP | 5432 | Chỉ worker được vào DB |


**nsg-lzp-aims-prod-oke-api** — VCN `vcn-lzp-aims-prod`, 7 rule

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Mục đích |
|-----|--------------------------------|----|-------------|------------------------------------|
| Vào | 10.157.0.96/27 (sn-lzp-hub-mgmt) | TCP | 6443 | Bastion (hub mgmt) -> Kubernetes API |
| Vào | NSG nsg-lzp-aims-prod-workers | ICMP | type 3 code 4 | Path MTU discovery |
| Vào | NSG nsg-lzp-aims-prod-workers | TCP | 6443 | Worker -> Kubernetes API |
| Vào | NSG nsg-lzp-aims-prod-workers | TCP | 12250 | Worker -> control plane (12250) |
| Ra | Oracle Services Network (mọi dịch vụ OCI) | TCP | Tất cả | Control plane -> dịch vụ OKE (OSN) |
| Ra | NSG nsg-lzp-aims-prod-workers | TCP | Tất cả | Control plane -> worker (kubelet...) |
| Ra | NSG nsg-lzp-aims-prod-workers | ICMP | type 3 code 4 | Path MTU discovery |


**nsg-lzp-aims-prod-workers** — VCN `vcn-lzp-aims-prod`, 15 rule

| Chiều | Nguồn / Đích | Giao thức | Cổng đích | Mục đích |
|-----|---------------------------------------|------|-----------|--------------------------------------|
| Vào | NSG nsg-lzp-aims-prod-oke-api | TCP | Tất cả | Control plane -> worker |
| Vào | NSG nsg-lzp-aims-prod-workers | Tất cả | Tất cả | Node \<-> node, pod \<-> pod (flannel VXLAN) |
| Vào | 0.0.0.0/0 (mọi nơi) | ICMP | type 3 code 4 | Path MTU discovery |
| Vào | 10.157.6.0/26 (sn-lzp-aims-prod-app-lb) | TCP | 30000–32767 | Private LB -> NodePort |
| Vào | 10.157.6.0/26 (sn-lzp-aims-prod-app-lb) | TCP | 10256 | Private LB health check (kube-proxy) |
| Vào | 10.157.0.96/27 (sn-lzp-hub-mgmt) | TCP | 22 | SSH qua Bastion |
| Ra | 0.0.0.0/0 (mọi nơi) | TCP | 80 | HTTP (package mirror) |
| Ra | 169.254.0.0/16 | Tất cả | Tất cả | Metadata, DNS, NTP, iSCSI block volume |
| Ra | NSG nsg-lzp-aims-prod-workers | Tất cả | Tất cả | Node \<-> node, pod \<-> pod |
| Ra | Oracle Services Network (mọi dịch vụ OCI) | TCP | Tất cả | OCIR, Object Storage, OKE (OSN) |
| Ra | NSG nsg-lzp-aims-prod-oke-api | ICMP | type 3 code 4 | Path MTU discovery |
| Ra | 0.0.0.0/0 (mọi nơi) | TCP | 443 | Pull image HTTPS (qua FW-INT khi Hub A) |
| Ra | NSG nsg-lzp-aims-prod-data | TCP | 5432 | Worker -> DB managed (data-svc) |
| Ra | NSG nsg-lzp-aims-prod-oke-api | TCP | 6443 | Worker -> Kubernetes API |
| Ra | NSG nsg-lzp-aims-prod-oke-api | TCP | 12250 | Worker -> control plane (12250) |

### Security (chi tiết ở Báo cáo 2)

![Ảnh 1.22 — Master key key-tndat-lzp-mek (HSM) trong vault-tndat-lzp](img/bc1/anh-1.22-vault-key-mek.png){width=6.3in}

![Ảnh 1.23 — Cloud Guard target cg-target-tndat-lzp](img/bc1/anh-1.23.png){width=6.3in}

| Loại | Tên | Cấu hình chính | Compartment / vault |
|-------------------|------------------------------------|----------------------------------------------|-------------------------|
| Vault | vault-tndat-lzp | DEFAULT, ACTIVE | cmp-lzp-security |
| Master encryption key | key-tndat-lzp-mek | AES, HSM, ENABLED | vault-tndat-lzp |
| Secret | aims-prod-django-secret-key | ACTIVE (giá trị do Vault tự sinh, không in ra) | cmp-lzp-security |
| Secret | aims-prod-db-password | ACTIVE (giá trị do Vault tự sinh, không in ra) | cmp-lzp-security |
| Cloud Guard target | cg-target-tndat-lzp | phạm vi tndat-lz-cmp, 4 recipe | tndat-lz-cmp |
| Cloud Guard target | sz-tndat-lzp-security | OCI tự tạo khi bật Security Zone trên compartment này | cmp-lzp-security |
| Security Zone | sz-tndat-lzp-security | recipe szr-tndat-lzp-security | cmp-lzp-security |
| VSS host scan target | vss-target-tndat-lzp-aims-prod | ACTIVE | cmp-lzp-security |
| VSS host scan recipe | vss-recipe-tndat-lzp | ACTIVE | cmp-lzp-security |
| Bastion | bastiontndatlzp | STANDARD, subnet sn-lzp-hub-mgmt, CIDR client được phép \<admin-ip>/32, DNS proxy ENABLED | cmp-lzp-security |
| Service Connector | sch-tndat-lzp-audit-to-os | ACTIVE | cmp-lzp-security |
| Events rule | evt-tndat-lzp-vault-key-changes | bật | tndat-lz-cmp |
| Events rule | evt-tndat-lzp-iam-changes | bật | tndat-lz-cmp |
| Events rule | evt-tndat-lzp-network-changes | bật | tndat-lz-cmp |
| Events rule | evt-tndat-lzp-cloudguard-problems | bật | tndat-lz-cmp |
| Notifications topic | topic-tndat-lzp-security | ACTIVE | cmp-lzp-security |
| Alarm | alarm-aims-prod-oke-node-not-ready | oci_oke, CRITICAL | cmp-lzp-aims-prod-project |
| Alarm | alarm-aims-prod-lb-unhealthy-backend | oci_lbaas, CRITICAL | cmp-lzp-aims-prod-project |
| Budget | budget-tndat-lzp | 100.0 MONTHLY, 2 alert rule | tenancy |
| Bucket | tndat-lz-tfstate | — | tndat-lz-cmp |
| Bucket | bkt-tndat-lzp-audit-archive | — | cmp-lzp-security |


**Recipe szr-tndat-lzp-security** — 7 security zone policy (thao tác vi phạm bị **từ chối ngay**):

| # | Policy |
|---|------------------------------------------------------------|
| 1 | deny bucket_in_security_zone_move_to_compartment_not_in_security_zone |
| 2 | deny buckets_without_vault_key |
| 3 | deny db_instance_public_access |
| 4 | deny internet_gateway |
| 5 | deny public_buckets |
| 6 | deny public_load_balancer |
| 7 | deny public_subnets |


**Events rule** (gửi tới topic khi có thay đổi nhạy cảm):

| Rule | Điều kiện (loại sự kiện) |
|---------------------------------|------------------------------------------------------------|
| evt-tndat-lzp-vault-key-changes | com.oraclecloud.kms.disablekey, com.oraclecloud.kms.schedulekeydeletion, com.oraclecloud.kms.schedulevaultdeletion |
| evt-tndat-lzp-iam-changes | com.oraclecloud.identitycontrolplane.createpolicy, com.oraclecloud.identitycontrolplane.updatepolicy, com.oraclecloud.identitycontrolplane.deletepolicy, com.oraclecloud.identitycontrolplane.createcompartment, com.oraclecloud.identitycontrolplane.updatecompartment, com.oraclecloud.identitycontrolplane.deletecompartment |
| evt-tndat-lzp-network-changes | com.oraclecloud.virtualnetwork.createinternetgateway, com.oraclecloud.virtualnetwork.deleteinternetgateway, com.oraclecloud.virtualnetwork.updateroutetable, com.oraclecloud.virtualnetwork.updatesecuritylist, com.oraclecloud.virtualnetwork.updatenetworksecuritygroupsecurityrules, com.oraclecloud.virtualnetwork.addnetworksecuritygroupsecurityrules, com.oraclecloud.virtualnetwork.removenetworksecuritygroupsecurityrules, com.oraclecloud.virtualnetwork.createdrgattachment, com.oraclecloud.virtualnetwork.deletedrgattachment |
| evt-tndat-lzp-cloudguard-problems | com.oraclecloud.cloudguard.problemdetected, com.oraclecloud.cloudguard.problemthresholdreached, com.oraclecloud.cloudguard.problemremediated |


**Log** (log group `lg-tndat-lzp-security`):

| Log | Loại | Dịch vụ / loại log | Tài nguyên nguồn | Lưu |
|-----------------------------------|-------|------------------------------|-----------------------------|-------|
| flowlog-aims-prod-app-lb | SERVICE | flowlogs / all | sn-lzp-aims-prod-app-lb | 30 ngày |
| flowlog-aims-prod-data-svc | SERVICE | flowlogs / all | sn-lzp-aims-prod-data-svc | 30 ngày |
| flowlog-aims-prod-oke-api | SERVICE | flowlogs / all | sn-lzp-aims-prod-oke-api | 30 ngày |
| flowlog-aims-prod-workers-db | SERVICE | flowlogs / all | sn-lzp-aims-prod-workers-db | 30 ngày |
| flowlog-hub-dns | SERVICE | flowlogs / all | sn-lzp-hub-dns | 30 ngày |
| flowlog-hub-fw-dmz | SERVICE | flowlogs / all | sn-lzp-hub-fw-dmz | 30 ngày |
| flowlog-hub-fw-int | SERVICE | flowlogs / all | sn-lzp-hub-fw-int | 30 ngày |
| flowlog-hub-mgmt | SERVICE | flowlogs / all | sn-lzp-hub-mgmt | 30 ngày |
| flowlog-hub-monitoring | SERVICE | flowlogs / all | sn-lzp-hub-monitoring | 30 ngày |
| flowlog-hub-public-lb | SERVICE | flowlogs / all | sn-lzp-hub-public-lb | 30 ngày |
| flowlog-platform-cicd | SERVICE | flowlogs / all | sn-lzp-platform-cicd | 30 ngày |
| flowlog-platform-mgmt | SERVICE | flowlogs / all | sn-lzp-platform-mgmt | 30 ngày |
| flowlog-platform-observability | SERVICE | flowlogs / all | sn-lzp-platform-observability | 30 ngày |
| flowlog-platform-shared-svc | SERVICE | flowlogs / all | sn-lzp-platform-shared-svc | 30 ngày |
| lb-access-aims-prod | SERVICE | loadbalancer / access | lb-aims-prod | 30 ngày |
| lb-error-aims-prod | SERVICE | loadbalancer / error | lb-aims-prod | 30 ngày |
| oslog-tndat-lzp-audit-archive-write | SERVICE | objectstorage / write | — | 30 ngày |
| threatlog-nfw-lzp-hub-dmz | SERVICE | ocinetworkfirewall / threatlog | nfw-lzp-hub-dmz | 30 ngày |
| threatlog-nfw-lzp-hub-int | SERVICE | ocinetworkfirewall / threatlog | nfw-lzp-hub-int | 30 ngày |
| trafficlog-nfw-lzp-hub-dmz | SERVICE | ocinetworkfirewall / trafficlog | nfw-lzp-hub-dmz | 30 ngày |
| trafficlog-nfw-lzp-hub-int | SERVICE | ocinetworkfirewall / trafficlog | nfw-lzp-hub-int | 30 ngày |
| waf-aims-prod | SERVICE | waf / all | waf-aims-prod | 30 ngày |


**sch-tndat-lzp-audit-to-os**: nguồn `logging` (tndat-lz-cmp/_Audit_Include_Subcompartment) → đích `objectStorage` bucket `bkt-tndat-lzp-audit-archive`.

## 6.6. Bước 5 — Triển khai ứng dụng AIMS trên OKE

| Pha | Việc làm | Kết quả |
|---|---|---|
| 1. Hạ tầng (Terraform CLI) | Cụm OKE (API private, CMK) + node pool 3 node + Public LB/WAF | Cluster ACTIVE, 3 node Ready ở 3 fault domain |
| 2. Kubernetes (qua Bastion) | StorageClass CMK, operator CloudNativePG, PostgreSQL HA, AIMS, ingress-nginx (Private LB), nạp dữ liệu mẫu | Pod Running; Private LB 10.157.6.30 |
| 3. Gắn backend (Terraform CLI) | Đưa IP Private LB vào backend set của Public LB | HTTP/HTTPS 200 qua 141.147.178.109 |

![Ảnh 1.25 — State app-aims/terraform.tfstate trong bucket tndat-lz-tfstate](img/bc1/anh-1.25.png){width=6.3in}

![Ảnh 1.26 — Cụm OKE oke-aims-prod (endpoint private, node pool)](img/bc1/anh-1.26a.png){width=6.3in}

![Ảnh 1.26 (tiếp)](img/bc1/anh-1.26b.png){width=6.3in}

![Ảnh 1.27 — 2 load balancer: lb-aims-prod (public, hub) và LB private do OKE tạo](img/bc1/anh-1.27a.png){width=6.3in}

![Ảnh 1.27 (tiếp)](img/bc1/anh-1.27b.png){width=6.3in}

![Ảnh 1.27 (tiếp)](img/bc1/anh-1.27c.png){width=6.3in}

**Cấu hình thực tế của cụm OKE, load balancer và WAF:**

| Thuộc tính cụm OKE | Giá trị |
|------------------------|------------------------------------------|
| Tên | oke-aims-prod |
| Kubernetes | v1.36.4 |
| Loại | BASIC_CLUSTER |
| API endpoint | private 10.157.6.78:6443, public IP: không |
| Subnet API / NSG | sn-lzp-aims-prod-oke-api / nsg-lzp-aims-prod-oke-api |
| Mã hóa Kubernetes secret | key-tndat-lzp-mek |
| CNI | FLANNEL_OVERLAY |
| Subnet cho Service LoadBalancer | sn-lzp-aims-prod-app-lb |


| Thuộc tính node pool | Giá trị |
|---------------|-------------------------------------------------------|
| Tên | np-aims-prod |
| Shape | VM.Standard.E4.Flex 2.0 OCPU / 16.0 GB |
| Số node | 3 — 10.157.5.66 (FAULT-DOMAIN-1, ACTIVE), 10.157.5.73 (FAULT-DOMAIN-2, ACTIVE), 10.157.4.34 (FAULT-DOMAIN-3, ACTIVE) |
| Subnet / NSG | sn-lzp-aims-prod-workers-db / nsg-lzp-aims-prod-workers |
| Boot volume CMK | key-tndat-lzp-mek |
| Mã hóa in-transit PV | có |
| IMDSv1 | tắt |


**Load balancer 36e87eaa-111a-48fb-8441-630de1e7ad91 (Private LB do OKE tự tạo cho Service ingress-nginx, tên là UID của Service)** — 10.157.6.30 (private); subnet sn-lzp-aims-prod-app-lb; NSG nsg-lzp-aims-prod-app-lb

| Listener | Giao thức / cổng | Backend set | TLS |
|--------|--------|-------|---|
| TCP-443 | TCP 443 | TCP-443 | — |
| TCP-80 | TCP 80 | TCP-80 | — |


| Backend set | Cân bằng | Backend | Health check |
|-------|-----------|-------------------------------------------------------|-------------------|
| TCP-443 | ROUND_ROBIN | 10.157.5.73:32443, 10.157.4.34:32443, 10.157.5.66:32443 | HTTP 10256 /healthz |
| TCP-80 | ROUND_ROBIN | 10.157.5.73:32080, 10.157.5.66:32080, 10.157.4.34:32080 | HTTP 10256 /healthz |


**Load balancer lb-aims-prod** — 141.147.178.109 (public); subnet sn-lzp-hub-public-lb; NSG nsg-lzp-hub-public-lb

| Listener | Giao thức / cổng | Backend set | TLS |
|--------|--------|-------|------------------------------|
| http | HTTP 80 | bs-app | — |
| https | HTTP 443 | bs-app | TLSv1.2 oci-modern-ssl-cipher-suite-v1 |


| Backend set | Cân bằng | Backend | Health check |
|-------|-----------|--------------|--------------------|
| bs-app | ROUND_ROBIN | 10.157.6.30:80 | HTTP 80 /api/health/ |


**WAF waf-aims-prod** — gắn vào lb-aims-prod, policy wafp-aims-prod

| Loại | Rule | Điều kiện | Hành động |
|--------------|---------------------|------------------------------------------------------------|---------|
| Access control | admin-admin-allowlist | i_starts_with(http.request.url.path, '/admin') && !address_in(connection.source.address, ['\<admin-ip>/32']) | block-403 |
| Rate limit | per-ip-limit | > 300 request / 60 s mỗi IP | rate-429 |
| Protection (OWASP) | owasp-core | capability 9420000 SQL injection (collaborative); 9410000 XSS (collaborative); 9300000 Local file inclusion (collaborative); 9320000 Unix RCE (collaborative); 942100 SQLi libinjection; 942130 SQLi tautology; 932100 Unix command injection; 932105 Unix command injection; 913100 User-Agent của công cụ quét; 202555182 React/Next RSC (CVE-2025-55182) | block-403 |

## 6.7. Bước 6 — Truy cập quản trị qua Bastion

Mở phiên **SOCKS5** (dynamic port forwarding) trên OCI Bastion; kubectl/helm đi qua proxy này tới Kubernetes API private, SSH tới worker đi qua cùng tunnel. Không cần IP public, VPN hay mở cổng trên Internet; phiên tự hết hạn.

![Ảnh 1.29 — Bastion bastiontndatlzp và phiên SOCKS (Dynamic port forwarding)](img/bc1/anh-1.29a.png){width=6.3in}

![Ảnh 1.29 (tiếp)](img/bc1/anh-1.29b.png){width=6.3in}

![Ảnh 1.30 — kubectl qua Bastion: 3 node Ready, pod Running](img/bc1/anh-1.30.png){width=6.3in}

## 6.8. Bước 7 — Hub A (2 OCI Network Firewall)

**Kết quả bật firewall** (06/12/2026, ORM, Terraform 1.5.x):

| Job | Biến | Kết quả | Thời gian |
|---|---|---|---|
| Bước 1 | bật firewall, chưa chuyển routing | 28 tài nguyên được tạo | 35 phút (gần hết là thời gian tạo firewall) |
| Bước 2 (lần đầu, gộp gỡ NAT) | chuyển routing | **FAILED** *409-Conflict … The Route Table references the NAT_GATEWAY* (sự cố 11) | 3 phút |
| Bước 2 (sau khi sửa) | chuyển routing, giữ NAT spoke | 7 tạo, 7 sửa | 38 giây |
| Bước 3 | xóa NAT spoke | 1 xóa | 47 giây |

Sau khi bật, plan chạy lại cho kết quả **No changes**. Khi đổi rule (thêm `deny-all-log`, rule cho OKE), policy được xoay vòng: policy mới tạo trước, firewall chuyển sang, policy cũ bị xóa — ứng dụng không gián đoạn.

![Ảnh 1.31 — 2 Network Firewall nfw-lzp-hub-dmz và nfw-lzp-hub-int](img/bc1/anh-1.31a.png){width=6.3in}

![Ảnh 1.31 (tiếp)](img/bc1/anh-1.31b.png){width=6.3in}

![Ảnh 1.31 (tiếp)](img/bc1/anh-1.31c.png){width=6.3in}

![Ảnh 1.32 — Security rules của policy firewall INT (rule cuối deny-all-log)](img/bc1/anh-1.32.png){width=6.3in}

![Ảnh 1.33 — Security rules của policy firewall DMZ](img/bc1/anh-1.33.png){width=6.3in}

**Policy firewall thực tế:**

| Firewall | IP | Subnet | Policy đang gắn | Trạng thái |
|---------------|-----------|-----------------|------------------------|------|
| nfw-lzp-hub-dmz | 10.157.0.10 | sn-lzp-hub-fw-dmz | nfwp-lzp-hub-dmz-ae1ca4e | ACTIVE |
| nfw-lzp-hub-int | 10.157.0.74 | sn-lzp-hub-fw-int | nfwp-lzp-hub-int-645015b | ACTIVE |


**Policy nfwp-lzp-hub-dmz-ae1ca4e**

*Address list*

| Tên | Địa chỉ |
|---------|-------------------------------------|
| public-lb | 10.157.0.32/27 (sn-lzp-hub-public-lb) |


*Service và service list*

| Service | Giao thức | Cổng |
|-------|----|----|
| https | TCP | 443 |
| http | TCP | 80 |

| Service list | Gồm service |
|-------|-----------|
| web | http, https |


*Security rule (theo thứ tự đánh giá; khớp rule đầu tiên thì dừng)*

| # | Rule | Nguồn | Đích | Service | Hành động | Mục đích |
|---|---------------------------|-----|---------|-------|----------|--------------------------------------------|
| 1 | allow-internet-to-public-lb | Any | public-lb | web | INSPECT (IPS) | Only HTTP/HTTPS to Public LB, IPS inspection |
| 2 | deny-all-log | Any | Any | Any | DROP + log | Explicit deny at the end, logged in traffic log |


**Policy nfwp-lzp-hub-int-645015b**

*Address list*

| Tên | Địa chỉ |
|-------------|------------------------------------------------------------|
| internal-src | 10.157.0.80/28 (sn-lzp-hub-dns), 10.157.0.96/27 (sn-lzp-hub-mgmt), 10.157.0.128/27 (sn-lzp-hub-monitoring), 10.157.4.0/22 (vcn-lzp-aims-prod), 10.157.1.0/24 (vcn-lzp-platform) |
| spoke-workers | 10.157.4.0/23 (sn-lzp-aims-prod-workers-db) |
| spoke-api | 10.157.6.64/28 (sn-lzp-aims-prod-oke-api) |
| internet | 0.0.0.0/5, 8.0.0.0/7, 11.0.0.0/8, 12.0.0.0/6, 16.0.0.0/4, 32.0.0.0/3, 64.0.0.0/2, 128.0.0.0/1 (= 0.0.0.0/0 trừ 10.0.0.0/8: chỉ Internet, không gồm mạng nội bộ) |
| mgmt | 10.157.0.96/27 (sn-lzp-hub-mgmt) |
| public-lb | 10.157.0.32/27 (sn-lzp-hub-public-lb) |
| spoke-apps | 10.157.6.0/26 (sn-lzp-aims-prod-app-lb) |


*Service và service list*

| Service | Giao thức | Cổng |
|-------|----|----|
| ssh | TCP | 22 |
| https | TCP | 443 |
| k8s-api | TCP | 6443 |
| http | TCP | 80 |
| app-80 | TCP | 80 |

| Service list | Gồm service |
|-------|-------|
| k8s-api | k8s-api |
| ssh | ssh |
| web | http, https |
| app | app-80 |


*Security rule (theo thứ tự đánh giá; khớp rule đầu tiên thì dừng)*

| # | Rule | Nguồn | Đích | Service | Hành động | Mục đích |
|---|---------------------|------------|-------------|-------|-------------|-----------------------------------------------|
| 1 | allow-bastion-ssh | mgmt | spoke-workers | ssh | ALLOW | Bastion (mgmt subnet) to SSH on worker nodes |
| 2 | allow-egress-web | internal-src | internet | web | INSPECT (IPS) | Hub internal, platform, spokes to Internet 80/443, IPS |
| 3 | allow-lb-to-app | public-lb | spoke-apps | app | INSPECT (IPS) | Public LB to Private LB (OKE ingress), IPS |
| 4 | allow-bastion-k8s-api | mgmt | spoke-api | k8s-api | ALLOW | Bastion (mgmt subnet) to private Kubernetes API |
| 5 | deny-all-log | Any | Any | Any | DROP + log | Explicit deny at the end, logged in traffic log |

### Route table

![Ảnh 1.34 — Route table của vcn-lzp-hub](img/bc1/anh-1.34-hub-route-tables.png){width=6.3in}

Console chỉ hiện danh sách route table và số rule. Bảng dưới liệt kê **từng route rule** của mọi route table trong 3 VCN:

**Tổng hợp route table** (cột *Gắn vào*: subnet dùng bảng này, hoặc gateway/attachment dùng nó làm *ingress route table* — điểm mấu chốt của Hub A: traffic vào gateway bị lái sang firewall trước).

| VCN | Route table | Số rule | Gắn vào |
|-----------------|-----------------------------------|----|------------------------------------------------------|
| vcn-lzp-hub | Default Route Table for vcn-lzp-hub | 0 | Không gắn (mặc định, để trống) |
| vcn-lzp-hub | rt-lzp-hub-drg-ingress | 7 | DRG attachment vcn-lzp-hub-drg-attachment (ingress) |
| vcn-lzp-hub | rt-lzp-hub-fw-dmz | 1 | sn-lzp-hub-fw-dmz |
| vcn-lzp-hub | rt-lzp-hub-fw-int | 3 | sn-lzp-hub-fw-int |
| vcn-lzp-hub | rt-lzp-hub-igw-ingress | 1 | Internet Gateway (ingress) igw-vcn-lzp-hub |
| vcn-lzp-hub | rt-lzp-hub-mgmt | 2 | sn-lzp-hub-monitoring; sn-lzp-hub-dns; sn-lzp-hub-mgmt |
| vcn-lzp-hub | rt-lzp-hub-natgw-ingress | 5 | NAT Gateway (ingress) natgw-vcn-lzp-hub |
| vcn-lzp-hub | rt-lzp-hub-public-lb | 3 | sn-lzp-hub-public-lb |
| vcn-lzp-platform | Default Route Table for vcn-lzp-platform | 0 | Không gắn (mặc định, để trống) |
| vcn-lzp-platform | rt-lzp-platform | 2 | sn-lzp-platform-observability; sn-lzp-platform-shared-svc; sn-lzp-platform-cicd; sn-lzp-platform-mgmt |
| vcn-lzp-aims-prod | Default Route Table for vcn-lzp-aims-prod | 0 | Không gắn (mặc định, để trống) |
| vcn-lzp-aims-prod | rt-lzp-aims-prod-private | 2 | sn-lzp-aims-prod-app-lb; sn-lzp-aims-prod-workers-db; sn-lzp-aims-prod-oke-api; sn-lzp-aims-prod-data-svc |


**rt-lzp-hub-drg-ingress** — VCN `vcn-lzp-hub`; gắn vào: DRG attachment vcn-lzp-hub-drg-attachment (ingress)

| # | Đích | Next hop (target) | Mục đích |
|---|-------------------------------------|-----------------------------|--------------------------------|
| 1 | 10.157.0.96/27 (sn-lzp-hub-mgmt) | nfw-lzp-hub-int (10.157.0.74) | -> mgmt qua FW-INT |
| 2 | 10.157.0.128/27 (sn-lzp-hub-monitoring) | nfw-lzp-hub-int (10.157.0.74) | -> monitoring qua FW-INT |
| 3 | 10.157.0.80/28 (sn-lzp-hub-dns) | nfw-lzp-hub-int (10.157.0.74) | -> dns qua FW-INT |
| 4 | 10.157.4.0/22 (vcn-lzp-aims-prod) | nfw-lzp-hub-int (10.157.0.74) | -> aims-prod qua FW-INT |
| 5 | 10.157.0.32/27 (sn-lzp-hub-public-lb) | nfw-lzp-hub-int (10.157.0.74) | -> Public LB (return) qua FW-INT |
| 6 | 0.0.0.0/0 (mọi nơi) | nfw-lzp-hub-int (10.157.0.74) | Platform/spoke -> Internet qua FW-INT |
| 7 | 10.157.1.0/24 (vcn-lzp-platform) | nfw-lzp-hub-int (10.157.0.74) | -> platform qua FW-INT |


**rt-lzp-hub-fw-dmz** — VCN `vcn-lzp-hub`; gắn vào: sn-lzp-hub-fw-dmz

| # | Đích | Next hop (target) | Mục đích |
|---|-------------------|--------------------------------|------------------|
| 1 | 0.0.0.0/0 (mọi nơi) | Internet Gateway igw-vcn-lzp-hub | FW-DMZ -> Internet |


**rt-lzp-hub-fw-int** — VCN `vcn-lzp-hub`; gắn vào: sn-lzp-hub-fw-int

| # | Đích | Next hop (target) | Mục đích |
|---|--------------------------------|-----------------|-------------------|
| 1 | 10.157.4.0/22 (vcn-lzp-aims-prod) | DRG drg-lzp-hub | FW-INT -> aims-prod |
| 2 | 10.157.1.0/24 (vcn-lzp-platform) | DRG drg-lzp-hub | FW-INT -> platform |
| 3 | 0.0.0.0/0 (mọi nơi) | NAT Gateway natgw-vcn-lzp-hub | FW-INT -> NAT -> Internet |


**rt-lzp-hub-igw-ingress** — VCN `vcn-lzp-hub`; gắn vào: Internet Gateway (ingress) igw-vcn-lzp-hub

| # | Đích | Next hop (target) | Mục đích |
|---|-------------------------------------|-----------------------------|--------------------------------|
| 1 | 10.157.0.32/27 (sn-lzp-hub-public-lb) | nfw-lzp-hub-dmz (10.157.0.10) | Internet -> Public LB qua FW-DMZ |


**rt-lzp-hub-mgmt** — VCN `vcn-lzp-hub`; gắn vào: sn-lzp-hub-monitoring; sn-lzp-hub-dns; sn-lzp-hub-mgmt

| # | Đích | Next hop (target) | Mục đích |
|---|-------------------|-----------------------------|-----------------------|
| 1 | Oracle Services Network (mọi dịch vụ OCI) | Service Gateway sgw-vcn-lzp-hub | Oracle Services Network |
| 2 | 0.0.0.0/0 (mọi nơi) | nfw-lzp-hub-int (10.157.0.74) | Internet + platform + spoke qua FW-INT |


**rt-lzp-hub-natgw-ingress** — VCN `vcn-lzp-hub`; gắn vào: NAT Gateway (ingress) natgw-vcn-lzp-hub

| # | Đích | Next hop (target) | Mục đích |
|---|---------------------------------|-----------------------------|------------------------------|
| 1 | 10.157.0.80/28 (sn-lzp-hub-dns) | nfw-lzp-hub-int (10.157.0.74) | Return -> dns qua FW-INT |
| 2 | 10.157.0.96/27 (sn-lzp-hub-mgmt) | nfw-lzp-hub-int (10.157.0.74) | Return -> mgmt qua FW-INT |
| 3 | 10.157.1.0/24 (vcn-lzp-platform) | nfw-lzp-hub-int (10.157.0.74) | Return -> platform qua FW-INT |
| 4 | 10.157.0.128/27 (sn-lzp-hub-monitoring) | nfw-lzp-hub-int (10.157.0.74) | Return -> monitoring qua FW-INT |
| 5 | 10.157.4.0/22 (vcn-lzp-aims-prod) | nfw-lzp-hub-int (10.157.0.74) | Return -> aims-prod qua FW-INT |


**rt-lzp-hub-public-lb** — VCN `vcn-lzp-hub`; gắn vào: sn-lzp-hub-public-lb

| # | Đích | Next hop (target) | Mục đích |
|---|--------------------------------|-----------------------------|-------------------|
| 1 | 10.157.4.0/22 (vcn-lzp-aims-prod) | nfw-lzp-hub-int (10.157.0.74) | aims-prod qua FW-INT |
| 2 | 10.157.1.0/24 (vcn-lzp-platform) | nfw-lzp-hub-int (10.157.0.74) | platform qua FW-INT |
| 3 | 0.0.0.0/0 (mọi nơi) | nfw-lzp-hub-dmz (10.157.0.10) | Internet qua FW-DMZ |


**rt-lzp-platform** — VCN `vcn-lzp-platform`; gắn vào: sn-lzp-platform-observability; sn-lzp-platform-shared-svc; sn-lzp-platform-cicd; sn-lzp-platform-mgmt

| # | Đích | Next hop (target) | Mục đích |
|---|-------------------|--------------------|-----------------------|
| 1 | 0.0.0.0/0 (mọi nơi) | DRG drg-lzp-hub | Mọi traffic -> DRG -> hub (FW-INT) |
| 2 | Oracle Services Network (mọi dịch vụ OCI) | Service Gateway sgw-vcn-lzp-platform | Oracle Services Network |


**rt-lzp-aims-prod-private** — VCN `vcn-lzp-aims-prod`; gắn vào: sn-lzp-aims-prod-app-lb; sn-lzp-aims-prod-workers-db; sn-lzp-aims-prod-oke-api; sn-lzp-aims-prod-data-svc

| # | Đích | Next hop (target) | Mục đích |
|---|-------------------|---------------------|-----------------------|
| 1 | 0.0.0.0/0 (mọi nơi) | DRG drg-lzp-hub | Mọi traffic -> DRG -> hub (FW-INT) |
| 2 | Oracle Services Network (mọi dịch vụ OCI) | Service Gateway sgw-vcn-lzp-aims-prod | Oracle Services Network |

![Ảnh 1.35 — Route table gắn vào Internet Gateway và NAT Gateway của hub](img/bc1/anh-1.35.png){width=6.3in}

![Ảnh 1.36 — DRG attachment của hub dùng rt-lzp-hub-drg-ingress](img/bc1/anh-1.36.png){width=6.3in}

![Ảnh 1.37 — Network Visualizer: hub và 2 firewall](img/bc1/anh-1.37-network-visualizer.png){width=6.3in}

![Ảnh 1.39 — Traffic log firewall INT: bản ghi deny-all-log](img/bc1/anh-1.39.png){width=6.3in}

---

# 7. Đóng gói và tái sử dụng

| Cách tái sử dụng | Thực hiện |
|---|---|
| LZ khác cùng mô hình | Sao chép file biến mẫu multi-OE, đổi nhãn dịch vụ, môi trường LZ, CIDR, danh sách `workloads`. **Không sửa module.** |
| Thêm môi trường/OE | Thêm phần tử vào `workloads` ⇒ tự sinh compartment, spoke VCN, NSG, DRG route, group, policy, VSS target, flow log, address list firewall. |
| Bật/tắt dịch vụ | Các cờ bật/tắt Cloud Guard, Security Zone, lưu audit, budget… |
| Triển khai bằng Console | Upload file zip của stack vào ORM; form biến sinh từ `schema.yaml`. |
| Bật/tắt firewall hub | Chế độ `fw-on` / `fw-off` của script ORM. Plan multi-OE kèm firewall: **187 tài nguyên** (3 spoke, 2 firewall), address list tự gom CIDR của mọi spoke. |
| Ứng dụng khác | Dùng lại module `oke-cluster`, `public-ingress` và output `workload_landing`; workload dạng VM dùng `workload-vm`. |

Kiểm chứng: plan với file mẫu multi-OE (2 OE, 3 môi trường) cho **147 tài nguyên** mà không chỉnh mã.

---

# 8. Sự cố gặp phải và cách xử lý

| # | Hiện tượng | Nguyên nhân | Cách xử lý (đã đưa vào mã) |
|---|---|---|---|
| 1 | *Invalid for_each argument* ở VSS target | `for_each` trên tập chứa OCID chưa biết lúc plan | Đổi input thành map có khóa tĩnh |
| 2 | ORM apply lỗi không phân giải được tên miền quản trị của KMS | DNS endpoint của vault mới chưa lan truyền | Chờ 90 giây sau khi tạo vault |
| 3 | Plan luôn báo thay đổi budget | API budget mã hóa HTML ký tự tiếng Việt | Mô tả budget bằng ASCII |
| 4 | WAF báo hàm không tồn tại | Sai tên hàm điều kiện | Dùng `address_in` theo tài liệu OCI WAF |
| 5 | Payload SQLi đơn giản lọt WAF | Nhóm *collaborative* chấm điểm theo ngưỡng | Thêm rule đơn 942100, 942130, 932100, 932105 |
| 6 | Bastion báo target không cùng VCN | Phiên port-forwarding/managed SSH chỉ tới target cùng VCN | Bật DNS proxy, dùng **phiên SOCKS5** |
| 7 | IAM/KMS chưa có hiệu lực ngay | Độ trễ lan truyền policy | Chờ 45 giây; script thử lại |
| 8 | ORM lỗi mô tả policy firewall | Mô tả chỉ được chứa chữ, số, khoảng trắng và `- _ , . / ( )` | Module tự lọc ký tự không hợp lệ |
| 9 | Vòng phụ thuộc khi route table trỏ vào firewall | Firewall nằm trong subnet của cùng VCN với IGW/NAT | Bật nhiều bước, lấy OCID private IP bằng data source |
| 10 | *Invalid for_each* với log firewall khi dựng LZ mới | Khóa phụ thuộc giá trị chưa biết lúc plan | Đổi điều kiện sang biến bool tĩnh |
| 11 | ORM lỗi *409-Conflict … The Route Table references the NAT_GATEWAY* khi gỡ NAT spoke | Terraform xóa NAT **trước** khi sửa route table đang trỏ vào nó | Tách bước: đổi routing nhưng giữ NAT, lần sau mới xóa |
| 12 | Log firewall bị tạo lại ở mỗi lần apply | OCI đặt compartment của log theo log group, khác giá trị trong mã | Truyền đúng compartment của log group |
| 13 | Không sửa được policy firewall đang dùng (*IncorrectState*) | OCI khóa policy khi đã gắn vào firewall | **Xoay vòng policy** (§4.6) |
| 14 | Thay policy không kích hoạt ở lần đầu | Tài nguyên giữ hash vừa được tạo không tính là thay đổi | Chạy 2 pha; không bao giờ đổi tên policy tại chỗ |
| 15 | Thay subnet spoke lỗi trùng CIDR | Cờ create_before_destroy lan sang mọi subnet | Tách biến subnet khỏi nội dung policy firewall |
| 16 | Tạo cụm OKE lỗi *Cluster resource principal does not have permission to use KMS key* | Khi bật mã hóa secret bằng CMK, chính **cluster** phải được dùng key | Thêm quyền dùng key cho principal loại cluster trong compartment project |
| 17 | PVC PostgreSQL treo: *node has in transit encryption enabled, but attachment type is not paravirtualized*; sau đó *404 NotAuthorizedOrNotFound* khi tạo volume có CMK | Node bật mã hóa in-transit; StorageClass mặc định gắn iSCSI; CSI driver (principal cluster) chưa được ủy quyền dùng key | StorageClass riêng kiểu paravirtualized có CMK; thêm quyền *use key-delegate* cho principal cluster. StorageClass giữ volume nên khi làm lại phải xóa cả PV và block volume |

---

# 9. Gỡ bỏ (destroy)

| Thứ tự | Việc làm | Ghi chú |
|---|---|---|
| 1 | Tắt Hub A (`fw-off`) | Trả routing về Hub E rồi mới xóa firewall |
| 2 | Gỡ stack ứng dụng | Phụ thuộc subnet, key của LZ nên gỡ trước |
| 3 | Xóa PV và block volume còn giữ lại | StorageClass có chế độ giữ volume |
| 4 | Gỡ LZ bằng ORM destroy job | Vault/key/secret chỉ được *lên lịch xóa* (tối thiểu 7 ngày) — cơ chế an toàn của OCI |
| 5 | Xóa compartment `tndat-lz-cmp` | Sau khi bucket state rỗng |

---

# 10. Tài liệu tham khảo

1. Oracle. *OCI Operating Entities Landing Zone* — <https://github.com/oci-landing-zones/oci-landing-zone-operating-entities>.
2. Oracle. *OCI Network Hub Models (add-on)* — Hub A (A Hub with Two OCI Network Firewalls), Hub E (A Hub without Network Firewalls).
3. Oracle. *OCI Bastion access (add-on)*.
4. Oracle. *One-OE / Multi-OE Blueprints — design* (Security View, Network View).
5. Oracle. *Resource naming conventions* (OE LZ).
6. Oracle Docs. *Overview of Resource Manager* — <https://docs.oracle.com/en-us/iaas/Content/ResourceManager/Concepts/resourcemanager.htm>.
7. Oracle Docs. *Supported Terraform Versions (Resource Manager)* — <https://docs.oracle.com/en-us/iaas/Content/ResourceManager/Reference/terraformversions.htm>.
8. Oracle Docs. *Understanding Schema Documents (schema.yaml)* — <https://docs.oracle.com/en-us/iaas/Content/ResourceManager/Concepts/terraformconfigresourcemanager_topic-schema.htm>.
9. Oracle Docs. *OCI CLI Command Reference* — <https://docs.oracle.com/en-us/iaas/tools/oci-cli/latest/oci_cli_docs/>.
10. Oracle. *Terraform Provider for OCI* — <https://registry.terraform.io/providers/oracle/oci/latest/docs> (phiên bản 9.15.0).
11. HashiCorp. *Terraform Language Documentation* — <https://developer.hashicorp.com/terraform/language>.
12. HashiCorp. *Backend type: oci* — <https://developer.hashicorp.com/terraform/language/backend/oci>.
13. Oracle Docs. *Managing Compartments* — <https://docs.oracle.com/en-us/iaas/Content/Identity/compartments/managingcompartments.htm>.
14. Oracle Docs. *Policy Syntax* — <https://docs.oracle.com/en-us/iaas/Content/Identity/policysyntax/policysyntax.htm>.
15. Oracle Docs. *Calling Services from an Instance (Instance Principals)* — <https://docs.oracle.com/en-us/iaas/Content/Identity/Tasks/callingservicesfrominstances.htm>.
16. Oracle Docs. *Dynamic Routing Gateways (DRG)* — <https://docs.oracle.com/en-us/iaas/Content/Network/Tasks/managingDRGs.htm>.
17. Oracle Docs. *Network Security Groups* — <https://docs.oracle.com/en-us/iaas/Content/Network/Concepts/networksecuritygroups.htm>.
18. Oracle Docs. *VCN Route Tables (kể cả ingress routing)* — <https://docs.oracle.com/en-us/iaas/Content/Network/Tasks/managingroutetables.htm>.
19. Oracle Docs. *Transit Routing inside a hub VCN* — <https://docs.oracle.com/en-us/iaas/Content/Network/Tasks/transitroutingoracleservices.htm>.
20. Oracle Docs. *Network Firewall* — <https://docs.oracle.com/en-us/iaas/Content/network-firewall/home.htm>; *Network Firewall policies* — <https://docs.oracle.com/en-us/iaas/Content/network-firewall/policies.htm>.
21. Oracle Docs. *OCI WAF — Understanding Conditions* — <https://docs.oracle.com/en-us/iaas/Content/WAF/Concepts/understanding_conditions.htm>.
22. Oracle Docs. *Network Resource Configuration for Cluster Creation (OKE)* — <https://docs.oracle.com/en-us/iaas/Content/ContEng/Concepts/contengnetworkconfig.htm>.
23. Oracle. *Network Firewall Pricing* — <https://www.oracle.com/cloud/networking/network-firewall/pricing> (Network Firewall Instance 2.75 USD/giờ).
24. Thiết kế đầu vào: HLD và LLD Landing Zone OCI LPBank (PROD).
25. Ứng dụng thử nghiệm: AIMS — <https://github.com/tndat-dev/An-Internet-Media-Store>.
