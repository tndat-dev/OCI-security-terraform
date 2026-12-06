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
| `scripts/` | Script triển khai và kiểm chứng: bootstrap (OCI CLI), đẩy stack lên ORM và bật/tắt firewall, triển khai stack ứng dụng, cài phần Kubernetes, kiểm chứng bảo mật, kiểm chứng Hub A, mở tunnel Bastion, thống kê tài nguyên |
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

> **📸 Ảnh 1.6** — Job Apply **mới nhất** → *Outputs*. **Chụp**: `compartment_ids`, `workload_landing` và `hub_firewall` (`enabled = true`, `routing_active = true`, IP 10.157.0.10 / 10.157.0.74).

![Ảnh 1.7 — Variables sinh từ schema.yaml](img/bc1/anh-1.07-orm-variables.png){width=6.3in}

![Ảnh 1.8 — Detect drift](img/bc1/anh-1.08-orm-drift.png){width=6.3in}

## 6.5. Bước 4 — Kiểm tra từng thành phần

Các bảng trong mục này được **sinh tự động từ cấu hình thật** (đọc bằng OCI CLI ngày 07/12/2026), bổ sung cho ảnh chụp Console (Console chỉ hiện danh sách, muốn xem rule phải mở từng mục).

### Compartment

![Ảnh 1.9a — Compartment con của tndat-lz-cmp](img/bc1/anh-1.09a-child-compartments.png){width=6.3in}

![Ảnh 1.9b — cmp-lzp-aims-prod và 2 compartment con](img/bc1/anh-1.09b-cmp-lzp-aims-prod.png){width=6.3in}

<!-- INV:COMPARTMENTS -->

### IAM

Domain *Default* và mọi group/dynamic group nằm ở **root compartment** của tenancy, còn policy của lab nằm ở `tndat-lz-cmp`. Trang Group **không hiển thị quyền**: quyền nằm ở Policy, và policy tham chiếu group bằng tên. Terraform chỉ tạo group (vai trò) và policy (quyền); việc gán người vào group do quản trị danh tính làm, nên group mới tạo sẽ rỗng.

![Ảnh 1.10 — 5 group grp-tndat-lzp-*](img/bc1/anh-1.10-groups.png){width=6.3in}

![Ảnh 1.11 — Thành viên của grp-tndat-lzp-admins](img/bc1/anh-1.11-group-users.png){width=6.3in}

> **📸 Ảnh 1.12** — *Identity & Security → Policies*, **Compartment** = `tndat-lz-cmp`. **Chụp**: danh sách 9 policy `pol-tndat-lzp-*`.

![Ảnh 1.13d — Statement của pol-tndat-lzp-auditors](img/bc1/anh-1.13d-pol-auditors.png){width=6.3in}

![Ảnh 1.14 — Statement của pol-tndat-lzp-aims-prod](img/bc1/anh-1.14-pol-aims-prod.png){width=6.3in}

![Ảnh 1.15 — Matching rule của dynamic group](img/bc1/anh-1.15-dynamic-group.png){width=6.3in}

**Group, dynamic group và toàn bộ câu lệnh policy** (tên compartment/key thay cho OCID):

<!-- INV:IAM -->

### Network

![Ảnh 1.16 — Subnet của vcn-lzp-hub](img/bc1/anh-1.16-vcn-hub-subnets.png){width=6.3in}

![Ảnh 1.17 — Route rule của rt-lzp-hub-public-lb](img/bc1/anh-1.17-rt-hub-public-lb.png){width=6.3in}

![Ảnh 1.18 — Security rule của nsg-lzp-hub-public-lb](img/bc1/anh-1.18-nsg-hub-public-lb.png){width=6.3in}

![Ảnh 1.19 — vcn-lzp-hub-default-sl-locked không có rule](img/bc1/anh-1.19-sl-hub-default-locked.png){width=6.3in}

![Ảnh 1.20a — DRG attachment của spoke vcn-lzp-aims-prod (drgrt-lzp-spoke)](img/bc1/anh-1.20a-drg-attach-spoke.png){width=6.3in}

![Ảnh 1.20b — DRG attachment của vcn-lzp-hub (drgrt-lzp-hub)](img/bc1/anh-1.20b-drg-attach-hub.png){width=6.3in}

![Ảnh 1.21a — Subnet của vcn-lzp-aims-prod](img/bc1/anh-1.21a-vcn-aims-prod-subnets.png){width=6.3in}

![Ảnh 1.21b — NSG của vcn-lzp-aims-prod](img/bc1/anh-1.21b-vcn-aims-prod-nsg.png){width=6.3in}

> **📸 Ảnh 1.21c** — Compartment `cmp-lzp-platform` → `vcn-lzp-platform` → *Subnets*: 4 subnet `sn-lzp-platform-{mgmt, shared-svc, cicd, observability}`.

#### Subnet

<!-- INV:SUBNETS -->

#### DRG: attachment và DRG route table

DRG route table quyết định traffic **đi ra khỏi** một attachment được chuyển tới đâu. Spoke và platform chỉ có một đường là về hub, nên không nói chuyện trực tiếp được với nhau; hub thấy mọi VCN.

<!-- INV:DRG -->

#### Security list (cấp subnet)

<!-- INV:SECLISTS -->

#### Network Security Group (cấp VNIC)

<!-- INV:NSGS -->

### Security (chi tiết ở Báo cáo 2)

![Ảnh 1.22 — Master key key-tndat-lzp-mek (HSM) trong vault-tndat-lzp](img/bc1/anh-1.22-vault-key-mek.png){width=6.3in}

> **📸 Ảnh 1.23** — *Identity & Security → Cloud Guard → Configuration → Targets* → `cg-target-tndat-lzp`.

<!-- INV:SECSVC -->

## 6.6. Bước 5 — Triển khai ứng dụng AIMS trên OKE

| Pha | Việc làm | Kết quả |
|---|---|---|
| 1. Hạ tầng (Terraform CLI) | Cụm OKE (API private, CMK) + node pool 3 node + Public LB/WAF | Cluster ACTIVE, 3 node Ready ở 3 fault domain |
| 2. Kubernetes (qua Bastion) | StorageClass CMK, operator CloudNativePG, PostgreSQL HA, AIMS, ingress-nginx (Private LB), nạp dữ liệu mẫu | Pod Running; Private LB 10.157.6.30 |
| 3. Gắn backend (Terraform CLI) | Đưa IP Private LB vào backend set của Public LB | HTTP/HTTPS 200 qua 141.147.178.109 |

> **📸 Ảnh 1.24** — Terminal: kết quả `terraform apply` (dòng `Apply complete!` và các output `oke_cluster_id`, `oke_private_endpoint`, `lb_public_ip`, `private_lb_ip`).
>
> **📸 Ảnh 1.25** — *Storage → Buckets* → `tndat-lz-tfstate` → *Objects*: `app-aims/terraform.tfstate` (state lưu trên OCI).
>
> **📸 Ảnh 1.26** — *Developer Services → Kubernetes Clusters (OKE)* (compartment `cmp-lzp-aims-prod-project`) → `oke-aims-prod`: endpoint private trong 10.157.6.64/28, không có public endpoint. Tab *Node pools* → `np-aims-prod` → *Nodes*: 3 node Active ở 3 fault domain.
>
> **📸 Ảnh 1.27** — *Networking → Load balancers*: 2 LB (`lb-aims-prod` public ở hub; LB private do OKE tạo ở `sn-lzp-aims-prod-app-lb`), cột *Overall health* = OK.
>
> **📸 Ảnh 1.28** — Trình duyệt mở `https://141.147.178.109/`: trang chủ AIMS.

**Cấu hình thực tế của cụm OKE, load balancer và WAF:**

<!-- INV:APP -->

## 6.7. Bước 6 — Truy cập quản trị qua Bastion

Mở phiên **SOCKS5** (dynamic port forwarding) trên OCI Bastion; kubectl/helm đi qua proxy này tới Kubernetes API private, SSH tới worker đi qua cùng tunnel. Không cần IP public, VPN hay mở cổng trên Internet; phiên tự hết hạn.

> **📸 Ảnh 1.29** — *Identity & Security → Bastion* → `bastiontndatlzp` → *Sessions*: phiên `socks-…` (Dynamic port forwarding, Active).
>
> **📸 Ảnh 1.30** — Terminal: danh sách node (3 node Ready) và danh sách pod (aims, data, ingress-system Running).

## 6.8. Bước 7 — Hub A (2 OCI Network Firewall)

**Kết quả bật firewall** (06/12/2026, ORM, Terraform 1.5.x):

| Job | Biến | Kết quả | Thời gian |
|---|---|---|---|
| Bước 1 | bật firewall, chưa chuyển routing | 28 tài nguyên được tạo | 35 phút (gần hết là thời gian tạo firewall) |
| Bước 2 (lần đầu, gộp gỡ NAT) | chuyển routing | **FAILED** *409-Conflict … The Route Table references the NAT_GATEWAY* (sự cố 11) | 3 phút |
| Bước 2 (sau khi sửa) | chuyển routing, giữ NAT spoke | 7 tạo, 7 sửa | 38 giây |
| Bước 3 | xóa NAT spoke | 1 xóa | 47 giây |

Sau khi bật, plan chạy lại cho kết quả **No changes**. Khi đổi rule (thêm `deny-all-log`, rule cho OKE), policy được xoay vòng: policy mới tạo trước, firewall chuyển sang, policy cũ bị xóa — ứng dụng không gián đoạn.

> **📸 Ảnh 1.31** — *Identity & Security → Network Firewall → Firewalls* (compartment `cmp-lzp-network`): `nfw-lzp-hub-dmz` và `nfw-lzp-hub-int` Active, IP 10.157.0.10 / 10.157.0.74.
>
> **📸 Ảnh 1.32** — *Network firewall policies* → policy `nfwp-lzp-hub-int-…` → *Security rules*: 5 rule, rule cuối `deny-all-log` (Drop).
>
> **📸 Ảnh 1.33** — Policy `nfwp-lzp-hub-dmz-…` → *Security rules*: `allow-internet-to-public-lb` rồi `deny-all-log`.

**Policy firewall thực tế:**

<!-- INV:NFW -->

### Route table

![Ảnh 1.34 — Route table của vcn-lzp-hub](img/bc1/anh-1.34-hub-route-tables.png){width=6.3in}

Console chỉ hiện danh sách route table và số rule. Bảng dưới liệt kê **từng route rule** của mọi route table trong 3 VCN:

<!-- INV:ROUTES -->

> **📸 Ảnh 1.35** — `vcn-lzp-hub` → *Gateways* → Internet Gateway: trường **Route table** = `rt-lzp-hub-igw-ingress`; NAT Gateway: `rt-lzp-hub-natgw-ingress`.
>
> **📸 Ảnh 1.36** — `drg-lzp-hub` → *VCN attachments* → `vcn-lzp-hub-drg-attachment`: *VCN route table* = `rt-lzp-hub-drg-ingress`.

![Ảnh 1.37 — Network Visualizer: hub và 2 firewall](img/bc1/anh-1.37-network-visualizer.png){width=6.3in}

> **📸 Ảnh 1.38** — Spoke `vcn-lzp-aims-prod` → *Gateways*: không có NAT Gateway, không có Internet Gateway.
>
> **📸 Ảnh 1.39** — *Logging → Logs* → `trafficlog-nfw-lzp-hub-int`: dòng `deny-all-log` khi thử kết nối không được phép (Báo cáo 2 §2.14).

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

# 10. Danh mục ảnh cần chụp (checklist)

| Ảnh | Màn hình | Đã chụp |
|---|---|---|
| 1.1–1.2 | Compartment gốc, bucket tfstate | ☑ |
| 1.3–1.8 | ORM stack, jobs, logs, outputs, variables, drift | ☑ trừ 1.6 |
| 1.9 | Cây compartment | ☑ 1.9a, 1.9b |
| 1.10–1.15 | Group, thành viên, policy, dynamic group | ☑ 1.10, 1.11, 1.13d, 1.14, 1.15 · ☐ 1.12 |
| 1.16–1.21 | Hub subnet, route table, NSG, default SL, DRG, spoke | ☑ · ☐ 1.21c (platform) |
| 1.22–1.23 | Vault, Cloud Guard target | ☑ 1.22 · ☐ 1.23 |
| 1.24–1.28 | Terraform apply, state, OKE, 2 LB, trang web | ☐ |
| 1.29–1.30 | Phiên Bastion, kubectl qua Bastion | ☐ |
| 1.31–1.39 | Hub A: firewall, policy, route table, ingress RT, DRG attachment, Visualizer, spoke không NAT, log Drop | ☑ 1.34, 1.37 · ☐ còn lại |

Mẹo chụp: chọn đúng **compartment** ở bộ lọc trước khi chụp; che OCID tenancy/user nếu báo cáo được chia sẻ ra ngoài. Không cần chụp chi tiết từng rule — các bảng rule đã có trong báo cáo.

---

# 11. Tài liệu tham khảo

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
