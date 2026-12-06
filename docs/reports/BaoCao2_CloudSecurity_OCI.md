---
title: "BÁO CÁO 2 — DỊCH VỤ BẢO MẬT TRÊN ORACLE CLOUD INFRASTRUCTURE"
subtitle: "Kiến thức nền · Cấu hình trong Landing Zone tndat-lz-cmp · Kiểm chứng · Mapping CIS OCI Benchmark, PCI DSS v4.0.1, ISO/IEC 27001:2022"
author: "tndat"
date: "07/12/2026"
lang: vi
---

# Tóm tắt

Báo cáo trình bày các dịch vụ bảo mật của OCI được triển khai trong Landing Zone `tndat-lz-cmp` (xem Báo cáo 1). Mỗi dịch vụ gồm: **dùng để làm gì**, **cấu hình trong lab** (bảng sinh từ cấu hình thật), **bằng chứng kiểm thử** và **hướng dẫn chụp ảnh Console**. Cuối báo cáo là mapping với ba bộ tiêu chuẩn và danh sách điểm còn thiếu (gap).

| Nhóm | Dịch vụ đã triển khai | Bằng chứng chính (kiểm chứng ngày 07/12/2026) |
|---|---|---|
| Danh tính & phân quyền | Compartment, IAM group/dynamic group/policy, instance principal, cluster principal | 5 group, 1 dynamic group, 9 policy; worker đọc secret không cần API key |
| Mạng | Hub-spoke, DRG route table tĩnh, NSG, Security List, default SL khóa trống | Spoke cô lập; chỉ Public LB có IP public |
| Tường lửa | **2 OCI Network Firewall** (Hub A), IPS, rule DROP tường minh có log | 7/7 payload khai thác bị IPS reset; 216 kết nối bị `deny-all-log` chặn và ghi log |
| Ứng dụng web | Load Balancer TLS 1.2 + **OCI WAF** (OWASP, rate limit, access control) | Tấn công qua HTTPS bị WAF trả **403**; vượt ngưỡng tần suất trả **429** |
| Bảo vệ dữ liệu | **Vault** (key HSM AES-256), secret tự sinh, CMK cho boot volume, PV, Kubernetes secret, bucket | Secret không nằm trong Terraform state; 3 PV PostgreSQL mã hóa CMK |
| Phòng ngừa | **Security Zone** (7 policy), tắt IMDSv1, Pod Security Admission *restricted* | Tạo bucket public bị từ chối (*Security Zone Violation*); IMDSv1 trả 404 |
| Phát hiện | **Cloud Guard**, **Vulnerability Scanning**, Flow Logs, log LB/WAF/firewall | Target ACTIVE, 16 problem đã phát hiện; 22 log ACTIVE |
| Kiểm toán & phản ứng | Audit → **Service Connector** → bucket CMK; Events → Notifications; Alarm; Budget | Object audit `.log.gz` trong bucket; 4 Events rule |
| Mức tuân thủ (tự đánh giá) | CIS OCI v3.0.0: **20 Đạt / 10 Một phần / 11 Chưa / 13 N/A** trên 54 khuyến nghị | Xem §5 |

---

# 1. Kiến thức nền

## 1.1. Mô hình trách nhiệm chung (Shared Responsibility Model)

| Tầng | Oracle chịu trách nhiệm | Khách hàng (lab) chịu trách nhiệm |
|---|---|---|
| Vật lý: datacenter, phần cứng, mạng lõi | ✔ (chứng nhận PCI DSS AoC, ISO 27001, SOC…) | — |
| Hypervisor, cách ly tenant, dịch vụ quản lý (control plane OKE, firewall, WAF) | ✔ | — |
| Danh tính, quyền truy cập | Cung cấp IAM, MFA, Identity Domain | Thiết kế group/policy, bật MFA, rà soát quyền |
| Mạng ảo | Cung cấp VCN, NSG, WAF, Network Firewall | Phân đoạn, rule, định tuyến |
| Hệ điều hành, Kubernetes, ứng dụng, dữ liệu | Cung cấp image, Vault, VSS, Cloud Guard | Vá lỗi, hardening, mã hóa, quản lý secret, giám sát |

Hệ quả: dù OCI đạt các chứng nhận, **workload của khách hàng không tự động tuân thủ**. Landing Zone là nền móng giúp phần của khách hàng được làm đúng và làm nhất quán.

## 1.2. Các nguyên tắc thiết kế áp dụng

- **Defense in depth** (phòng thủ nhiều lớp): Internet → FW-DMZ (IPS) → WAF/Public LB → FW-INT (IPS) → Private LB → NSG worker → NSG data. Mỗi lớp độc lập, một lớp sai cấu hình không làm hở toàn bộ.
- **Least privilege và separation of duties**: mỗi nhóm admin chỉ có quyền trên compartment của mình; admin workload chỉ được *dùng* mạng, không được *sửa*; máy chỉ được đọc đúng secret có tiền tố của workload.
- **Zero trust ở tầng mạng**: không máy nào có IP public. Quản trị đi qua Bastion, mỗi phiên có thời hạn và chỉ mở cho IP được phép; firewall chỉ cho các luồng khai báo, còn lại bị DROP và ghi log.
- **Preventive + Detective + Responsive**: Security Zone, IAM, firewall ngăn trước; Cloud Guard, VSS và log phát hiện; Events, Notifications và Cloud Guard responder phản ứng.
- **Secure by default trong IaC**: cấu hình an toàn là giá trị mặc định của module (IMDSv1 tắt, default SL khóa, bucket private kèm versioning, mã hóa CMK).

## 1.3. Danh mục dịch vụ bảo mật OCI và vai trò trong lab

| Dịch vụ | Loại | Dùng để làm gì | Trong lab | Chi phí (tham khảo) |
|---|---|---|---|---|
| IAM / Identity Domains | Phòng ngừa | Xác thực, phân quyền theo group/policy, MFA, SSO | 5 group, 1 dynamic group, 9 policy | Free |
| Compartments | Quản trị | Ranh giới cô lập, phân quyền, chi phí | 8 compartment theo OE | Free |
| Security List / NSG | Phòng ngừa | Tường lửa stateful L3–L4 cấp subnet / cấp VNIC | 11 SL (3 default khóa trống), 5 NSG | Free |
| DRG route table | Phòng ngừa | Phân đoạn định tuyến hub-spoke | Spoke/platform chỉ đi tới hub | Free |
| OCI Network Firewall | Phòng ngừa/Phát hiện | NGFW (công nghệ Palo Alto): lọc L3–L7, **IDS/IPS**, lọc URL, giải mã TLS, log traffic/threat | FW-DMZ (chiều vào), FW-INT (egress, đông–tây) | 2.75 USD/giờ/firewall |
| Web Application Firewall | Phòng ngừa | Lọc HTTP theo OWASP, rate limit, access control | Gắn vào Public LB | Có hạn mức miễn phí |
| Bastion | Truy cập | Phiên SSH/SOCKS có thời hạn tới tài nguyên private, không cần IP public/VPN | kubectl/helm, SSH worker | Free |
| Vault (KMS) | Bảo vệ dữ liệu | Quản lý khóa trong HSM (FIPS 140-2 Level 3) và secret | Key AES-256 HSM; 2 secret tự sinh | Vault DEFAULT free |
| Security Zones | Phòng ngừa | **Chặn ngay** thao tác vi phạm chính sách | 7 policy trên `cmp-lzp-security` | Free |
| Cloud Guard | Phát hiện/Phản ứng | Phát hiện cấu hình sai, hoạt động rủi ro, mối đe dọa; responder tự khắc phục | Target toàn LZ | Free |
| Vulnerability Scanning | Phát hiện | Quét CVE, cổng mở, CIS benchmark của OS | Quét các worker OKE trong project | Free |
| Audit | Kiểm toán | Ghi mọi lời gọi API, giữ 365 ngày | Mặc định | Free |
| Logging / Flow Logs | Phát hiện | Log luồng mạng, log LB, WAF, firewall, bucket | 22 log | 10 GB/tháng free |
| Service Connector Hub | Kiểm toán | Chuyển log sang Object Storage/SIEM | Audit → bucket CMK | Free |
| Events / Notifications / Monitoring | Phản ứng | Rule sự kiện, gửi thông báo, alarm theo metric | 4 rule, 1 topic, 2 alarm | Có hạn mức free |
| Budgets | Quản trị | Cảnh báo chi phí | 100 USD/tháng | Free |
| Certificates | Bảo vệ dữ liệu | Quản lý CA và chứng chỉ TLS | ✘ (dùng self-signed) | Free |
| Data Safe | Bảo vệ dữ liệu | Đánh giá bảo mật DB, masking, audit DB | ✘ (PostgreSQL chạy trong cluster) | Free cho DB trên OCI |

## 1.4. Kiến trúc bảo mật của lab

![Sơ đồ IAM của lab (theo trang "3. SEC - IAM" của HLD)](../architecture/png/hld-lab-2.png){width=6.5in}

![Mạng project AIMS trên OKE (theo trang "7. NET - PROJECT" của HLD)](../architecture/png/hld-lab-4.png){width=6.5in}

## 1.5. Mô hình firewall của lab

OE LZ định nghĩa năm **Hub model**:

| Model | Firewall trong hub | Ghi chú |
|---|---|---|
| **Hub A** | Hai OCI Network Firewall: **DMZ** (bắc–nam, Internet) và **Internal** (egress, đông–tây, giữa các spoke và với on-prem) | HLD LPBank và One-OE blueprint dùng model này. **Lab đang chạy Hub A** |
| Hub B | Một OCI Network Firewall dùng chung cho bắc–nam và đông–tây | |
| Hub C | Firewall bên thứ ba trên VM, cặp **active–active** sau Network Load Balancer | |
| Hub D | Firewall bên thứ ba, cặp **active–passive** | |
| Hub E | **Không có firewall**; dựa vào DRG route table, NSG/SL và WAF; mỗi spoke có NAT riêng | Lab chuyển về được (`fw-off`) để tiết kiệm chi phí |

**Hub A trong lab:** thêm 2 subnet firewall và 2 firewall, routing theo 9 route table của HLD "8. Routing (PROD)". Spoke **không có NAT riêng** và gửi mọi traffic `0.0.0.0/0 → DRG`. Mọi luồng đi và về đều qua cùng một firewall (firewall stateful, luồng phải đối xứng):

| Luồng | Đường đi (Hub A) |
|---|---|
| Internet → ứng dụng | IGW → *IGW ingress RT* → **FW-DMZ** (IPS) → WAF/Public LB → *LB RT* → **FW-INT** (IPS) → DRG → spoke → **Private LB** → ingress-nginx (NodePort trên worker) → pod AIMS |
| Ứng dụng → Internet | Worker/pod → DRG → *DRG ingress RT* → **FW-INT** (chỉ 80/443, IPS) → NAT của hub; chiều về: *NAT ingress RT* → FW-INT → DRG → worker |
| Quản trị | Bastion (mgmt) → *mgmt RT* → **FW-INT** (tcp/6443 tới API, tcp/22 tới worker) → DRG → spoke |
| Spoke ↔ spoke, spoke ↔ platform | DRG → hub → **FW-INT**: không có rule cho phép → `deny-all-log` **DROP** và ghi log |
| Worker → Vault, OCIR, Object Storage, OKE control plane | Service Gateway của spoke (không qua firewall, không ra Internet) |

**Khi chạy Hub E** (không firewall) lab bù bằng: WAF trên Public LB (L7), NSG theo vai trò (L3–L4), DRG route table tĩnh (spoke không định tuyến được sang spoke khác) và Security Zone. Hạn chế: egress của spoke không được kiểm tra tập trung (gap PCI 1.3.2, 11.5.1).

![Routing Hub A của lab (theo trang "8. Routing (PROD)" của HLD)](../architecture/png/hld-lab-5.png){width=6.5in}

---

# 2. Chi tiết từng dịch vụ

## 2.1. Compartment và IAM

**Dùng để làm gì.** Compartment là ranh giới cô lập; IAM policy quyết định ai được làm gì ở đâu. Policy OCI theo mô hình *deny by default*: không có câu cho phép nào thì không có quyền. Policy gắn ở compartment cha có hiệu lực cho mọi compartment con. **Dynamic group** biến máy (instance) thành chủ thể có quyền mà không cần lưu key; điều kiện *where* giới hạn quyền tới từng secret, từng key.

**Cấu hình lab.** 5 group theo vai trò, 1 dynamic group cho worker, 9 policy gắn ở `tndat-lz-cmp`. Policy cho dịch vụ (Service Connector, VSS, OKE, Object/Block Storage) đều có điều kiện giới hạn đúng tài nguyên. Cụm OKE dùng **cluster principal** (danh tính của chính cluster) để dùng key mã hóa, cũng được giới hạn theo compartment và đúng key.

<!-- INV:IAM -->

**Kiểm chứng** (07/12/2026): cây compartment có 7 compartment con; 5 group, 1 dynamic group, 9 policy với số câu lệnh khớp bảng trên.

> **📸 Ảnh 2.1** — *Identity & Security → Compartments* → `tndat-lz-cmp`: cây compartment (mở rộng `cmp-lzp-aims`).
>
> **📸 Ảnh 2.2** — *Identity & Security → Policies* → `pol-tndat-lzp-aims-prod`: các câu có điều kiện `target.secret.name` và `request.principal.type = 'cluster'`.
>
> **📸 Ảnh 2.3** — *Domains → Default → Dynamic groups* → `dg-tndat-lzp-aims-prod-instances`: matching rule.

## 2.2. Phân đoạn mạng: NSG, Security List, DRG

**Dùng để làm gì.** Security List áp cho mọi VNIC trong subnet; NSG áp cho từng VNIC và có thể dùng một NSG khác làm nguồn/đích (phân đoạn theo vai trò). Cả hai đều *stateful*. Gói tin được chấp nhận nếu **ít nhất một** SL hoặc NSG liên quan cho phép — vì vậy default SL phải khóa trống. DRG route table quyết định một VCN "nhìn thấy" những mạng nào.

**Ma trận luồng cho phép** (mọi luồng khác bị chặn; giữa hub ↔ platform/spoke và ra Internet còn phải khớp rule của Network Firewall ở §2.14):

| Nguồn | Đích | Cổng | Thành phần cho phép |
|---|---|---|---|
| Internet | Public LB (`sn-lzp-hub-public-lb`) | 80, 443 | `nsg-lzp-hub-public-lb` + FW-DMZ |
| Public LB | Private LB (`sn-lzp-aims-prod-app-lb`) | 80 | NSG public-lb (ra) + `nsg-lzp-aims-prod-app-lb` (vào) + FW-INT |
| Private LB | Worker (`sn-lzp-aims-prod-workers-db`) | NodePort 30000–32767, 10256 | NSG app-lb (ra) + `nsg-lzp-aims-prod-workers` (vào) |
| Worker ↔ worker (pod ↔ pod) | — | mọi giao thức | NSG workers ↔ NSG workers |
| Worker | Kubernetes API (`sn-lzp-aims-prod-oke-api`) | 6443, 12250 | NSG workers → NSG oke-api |
| Kubernetes API | Worker | tcp | NSG oke-api → NSG workers |
| Bastion (`sn-lzp-hub-mgmt`) | Kubernetes API / worker | 6443 / 22 | `sl-lzp-hub-mgmt` (ra) + NSG oke-api/workers (vào) + FW-INT |
| Worker | Internet | 80, 443 | NSG workers (ra) → DRG → FW-INT (IPS) → NAT hub |
| Worker | Oracle Services Network | tcp | Service Gateway của spoke |
| Worker | DB managed (`sn-lzp-aims-prod-data-svc`) | 5432 | NSG workers → NSG data (dự phòng) |
| Spoke ↔ spoke, spoke ↔ platform | — | — | **Bị chặn**: FW-INT `deny-all-log` (có log); Hub E: DRG route table không có đường |

**NSG — toàn bộ rule:**

<!-- INV:NSGS -->

**Security list — toàn bộ rule:**

<!-- INV:SECLISTS -->

**DRG attachment và DRG route table:**

<!-- INV:DRG -->

> **📸 Ảnh 2.4** — `vcn-lzp-aims-prod` → *Network security groups*: 4 NSG `nsg-lzp-aims-prod-{workers, app-lb, oke-api, data}`.
>
> **📸 Ảnh 2.5** — `vcn-lzp-hub` → *Security lists* → `vcn-lzp-hub-default-sl-locked`: *Ingress rules* và *Egress rules* đều trống.
>
> **📸 Ảnh 2.6** — `drg-lzp-hub` → *DRG route tables*: 3 bảng `drgrt-lzp-hub`, `drgrt-lzp-spoke`, `drgrt-lzp-platform`.
>
> **📸 Ảnh 2.7** — (Tùy chọn) *Network Command Center → Network path analyzer*: nguồn một worker (10.157.5.66), đích 10.157.1.10 (platform) TCP 22 → bị firewall chặn.

## 2.3. OCI Web Application Firewall (WAF)

**Dùng để làm gì.** WAF đứng trước ứng dụng web, chặn các kiểu tấn công HTTP phổ biến (SQL injection, XSS, đọc file, thực thi lệnh), giới hạn tần suất request và giới hạn ai được vào đường dẫn quản trị. OCI WAF gắn trực tiếp vào Load Balancer. Một **WAF policy** gồm:

- **Actions**: cho qua, chỉ ghi log, hoặc chặn với mã trả về tùy chọn.
- **Access control**: điều kiện theo đường dẫn, IP nguồn, header…
- **Rate limiting**: giới hạn số request trên mỗi IP trong một khoảng thời gian.
- **Protection rules**: các *capability* đánh số theo OWASP ModSecurity Core Rule Set (942xxx SQLi, 941xxx XSS, 930xxx LFI, 932xxx RCE, 913xxx scanner). Nhóm *collaborative* chấm điểm, chỉ chặn khi tổng điểm vượt ngưỡng.

**Cấu hình lab:**

| Thành phần | Giá trị |
|---|---|
| Chế độ | BLOCK, trả 403 |
| Access control | Chặn `/admin*` nếu IP nguồn không thuộc danh sách IP quản trị |
| Rate limit | 300 request / 60 giây / IP, trả 429 |
| Protection capabilities | 9420000 (SQLi collaborative), 9410000 (XSS), 9300000 (LFI), 9320000 (RCE), 942100 (SQLi libinjection), 942130 (SQLi tautology), 932100/932105 (Unix command injection), 913100 (User-Agent công cụ quét), 202555182 (React/Next RSC, CVE-2025-55182) |
| Log | `waf-aims-prod` trong log group `lg-tndat-lzp-security` |

**Kiểm chứng.** Qua **HTTPS** (FW-DMZ không giải mã TLS nên WAF là lớp lọc chính), ngày 07/12/2026:

| Payload | Ví dụ | Kết quả | Lớp chặn |
|---|---|---|---|
| Request hợp lệ | `/api/health/` | **200** | — |
| SQLi tautology | `?q=1' OR '1'='1'--` | **403** | WAF |
| XSS | `?q=<script>alert(1)</script>` | **403** | WAF |
| LFI | `?file=../../../../etc/passwd` | **403** | WAF |
| RCE | `?cmd=;cat /etc/passwd` | **403** | WAF |
| Log4Shell (header) | `X-Api-Version: ${jndi:ldap://…}` | **502** | Lọt WAF; **IPS của FW-INT** reset kết nối LB → Private LB |
| Scanner | `User-Agent: sqlmap`, `nikto` | **403** | WAF rule 913100 |
| Flood (06/12/2026) | 340 request liên tiếp | 300 × 200, 40 × **429** | Rate limit `per-ip-limit` |

Bài học: chỉ bật các nhóm *collaborative* thì payload đơn giản vẫn lọt (điểm chưa đủ ngưỡng), phải thêm các rule đơn 942100, 942130, 932100, 932105. Nên chạy chế độ chỉ ghi log một thời gian để tinh chỉnh false-positive, rồi mới chuyển sang chặn.

> **📸 Ảnh 2.8** — *Identity & Security → Web Application Firewall → Policies* → `wafp-aims-prod`: các tab *Actions*, *Access control*, *Rate limiting*, *Protections*.
>
> **📸 Ảnh 2.9** — *Web Application Firewall → Firewalls* → `waf-aims-prod`: enforcement point là `lb-aims-prod`.
>
> **📸 Ảnh 2.10** — Terminal gửi các payload ở bảng trên, thấy mã 200/403/502.
>
> **📸 Ảnh 2.11** — *Logging → Logs* → `waf-aims-prod` → *Explore log*: bản ghi có `action = block`, mở chi tiết thấy rule khớp.
>
> **📸 Ảnh 2.12** — (Tùy chọn) Mở `https://141.147.178.109/admin/` từ mạng 4G (IP ngoài danh sách) → 403.

## 2.4. TLS trên Load Balancer

**Cấu hình.** Listener `https` cổng 443, TLS 1.2, cipher suite `oci-modern-ssl-cipher-suite-v1`. Chứng chỉ self-signed (lab). Listener `http` cổng 80 vẫn mở để demo. Đoạn Public LB → Private LB → pod là HTTP trong mạng riêng, đi qua IPS của FW-INT.

**Hạn chế và khuyến nghị.** Production cần chứng chỉ do CA tin cậy cấp và quản lý vòng đời bằng **OCI Certificates**; chuyển hướng HTTP sang HTTPS; private key của chứng chỉ self-signed hiện nằm trong Terraform state (chấp nhận được cho lab, không chấp nhận cho production).

> **📸 Ảnh 2.13** — `lb-aims-prod` → *Listeners* → `https`: giao thức, cổng 443, cipher suite; *Certificates*.

## 2.5. Vault, khóa mã hóa và secret

**Dùng để làm gì.** Vault giữ **khóa mã hóa của khách hàng** (Master Encryption Key – MEK) trong HSM đạt FIPS 140-2 Level 3, nên dữ liệu được mã hóa bằng khóa do mình kiểm soát (có thể vô hiệu, xoay vòng, xóa) thay vì khóa của Oracle. Cơ chế *envelope encryption*: MEK mã hóa khóa dữ liệu, khóa dữ liệu mã hóa dữ liệu. Vault còn lưu **secret** (mật khẩu, khóa bí mật) có phiên bản, có thể do Vault **tự sinh** để không ai phải nhìn thấy.

**Cấu hình lab:**

| Tài nguyên | Thuộc tính |
|---|---|
| `vault-tndat-lzp` | DEFAULT |
| `key-tndat-lzp-mek` | AES-256, HSM, ENABLED |
| `aims-prod-db-password` | Vault tự sinh, passphrase 24 ký tự |
| `aims-prod-django-secret-key` | Vault tự sinh, 512 byte |
| Dữ liệu mã hóa bằng MEK | Kubernetes secret của cụm OKE (etcd), boot volume 3 worker, 3 PV PostgreSQL (50 GiB), bucket `bkt-tndat-lzp-audit-archive` |

**Luồng secret (không secret nào nằm trong mã hay state):** Vault tự sinh → bước cài Kubernetes đọc secret bằng quyền admin workload → tạo Kubernetes Secret (mã hóa CMK trong etcd) → pod đọc khi chạy.

**Kiểm chứng** (07/12/2026): key HSM/AES/32 byte ENABLED, 2 secret ACTIVE; trường nội dung secret trong state của stack ứng dụng **rỗng** cho cả 2 secret; 3 block volume của PV có khóa CMK.

> **📸 Ảnh 2.14** — *Vault* → `vault-tndat-lzp` → *Master encryption keys* → `key-tndat-lzp-mek`: Protection mode HSM, AES 256 bit.
>
> **📸 Ảnh 2.15** — *Vault → Secrets* → `aims-prod-db-password` → *Versions*: *Secret generation* tự động. **Không bấm** *Show secret contents*.
>
> **📸 Ảnh 2.16** — *Storage → Block volumes* (compartment `cmp-lzp-aims-prod-project`): 3 volume `csi-…` 50 GB, *Encryption key* = `key-tndat-lzp-mek`.

## 2.6. Security Zones

**Dùng để làm gì.** Security Zone gắn một **recipe** (tập policy) vào compartment; mọi thao tác API vi phạm bị **từ chối ngay** (phòng ngừa), khác Cloud Guard là phát hiện sau khi đã xảy ra.

**Cấu hình lab.** Zone `sz-tndat-lzp-security` gắn vào `cmp-lzp-security` với recipe tùy biến `szr-tndat-lzp-security` (7 policy, xem bảng ở §2.11). Zone chỉ gắn vào compartment security vì compartment network của hub chứa IGW và LB public — bắt buộc phải nằm ngoài zone.

**Kiểm chứng** (07/12/2026): thử tạo bucket **public** trong `cmp-lzp-security` → bị từ chối: *Forbidden — Security Zone Violation: Object Storage buckets in a security zone can't be public.*

> **📸 Ảnh 2.17** — *Identity & Security → Security Zones → Overview* → `sz-tndat-lzp-security`.
>
> **📸 Ảnh 2.18** — *Security Zones → Recipes* → `szr-tndat-lzp-security`: 7 policy.
>
> **📸 Ảnh 2.19** — *Storage → Buckets* (compartment `cmp-lzp-security`) → *Create bucket*, rồi *Edit visibility → Public* → thông báo *Security Zone Violation*.

## 2.7. Cloud Guard

**Dùng để làm gì.** Cloud Guard liên tục theo dõi **target** (compartment và cây con) bằng **detector recipe**: *Configuration* (cấu hình sai như bucket public, cổng mở rộng), *Activity* (hành vi rủi ro như sửa policy, xóa subnet), *Threat* (hành vi bất thường theo MITRE ATT&CK). Khi phát hiện, Cloud Guard tạo **Problem** có mức rủi ro; **responder** có thể tự khắc phục hoặc chỉ thông báo.

**Cấu hình lab.** Target `cg-target-tndat-lzp` trên `tndat-lz-cmp` dùng 3 detector recipe của Oracle (Configuration, Activity, Threat) và *OCI Responder Recipe*. Tenancy dùng chung đã bật Cloud Guard nên lab chỉ tạo target cho phạm vi của mình. Events rule `evt-tndat-lzp-cloudguard-problems` đẩy problem vào topic `topic-tndat-lzp-security`.

**Kiểm chứng** (07/12/2026): target ACTIVE, 3 detector, 1 responder; **16 problem** đã phát hiện trong LZ (tên người thao tác đã được che):

| Mức | Problem | Tài nguyên | Đánh giá |
|---|---|---|---|
| HIGH | LB_HAS_PUBLIC_IP | `lb-aims-prod` | Chủ đích (Public LB duy nhất, có WAF + FW-DMZ) |
| HIGH | VCN_NSG_INGRESS_RULE_PORTS_CHECK | `nsg-lzp-hub-public-lb` | Chủ đích (80/443 từ Internet) |
| HIGH | VCN_NSG_INGRESS_RULE_PORTS_CHECK | `nsg-lzp-aims-prod-app` (NSG cũ, đã xóa) | Lịch sử, đóng lại |
| HIGH | INSTANCE_TERMINATED | VM cũ | Lịch sử (chuyển VM → OKE) |
| MEDIUM | VCN_NSG_EGRESS_RULE_PORTS_CHECK | `nsg-lzp-hub-public-lb`, NSG cũ | Chủ đích / lịch sử |
| MEDIUM | ROUTE_TABLE_CHANGED, NSG_EGRESS_RULE_CHANGED, VCN_SECURITY_LIST_*_RULES_CHANGED | — | Thay đổi khi bật Hub A và chuyển sang OKE |
| LOW | VCN_HAS_INTERNET_GATEWAY_ATTACHED | `vcn-lzp-hub` | Chủ đích (chỉ hub có IGW) |
| LOW | SECURITY_POLICY_MODIFIED, SUBNET_DELETED, VCN_CREATE, VCN_SECURITY_LIST_CREATED | — | Thay đổi theo kế hoạch |
| MINOR | SECURITY_LISTS_OPEN_PORTS | `sl-lzp-hub-fw-dmz` | Chủ đích (subnet firewall DMZ) |

Mỗi problem chủ đích cần được *Dismiss* kèm lý do hoặc đưa vào danh sách ngoại lệ (*conditional group*) của detector — đây là quy trình vận hành của SOC.

> **📸 Ảnh 2.20** — *Cloud Guard → Overview*: risk score, security score, problem gần đây.
>
> **📸 Ảnh 2.21** — *Cloud Guard → Configuration → Targets* → `cg-target-tndat-lzp`: 3 detector recipe, 1 responder recipe.
>
> **📸 Ảnh 2.22** — *Cloud Guard → Problems*: danh sách problem; mở `LB_HAS_PUBLIC_IP` để chụp *Recommendation*.
>
> **📸 Ảnh 2.23** — *Cloud Guard → Recipes → Detector recipes* → *OCI Configuration Detector Recipe*: danh sách detector và mức rủi ro.

## 2.8. Vulnerability Scanning Service (VSS)

**Dùng để làm gì.** VSS quét **máy** (qua plugin của Oracle Cloud Agent): CVE trong gói hệ điều hành, cổng mở, đối chiếu **CIS benchmark của OS**; cũng quét container image trong OCIR.

**Cấu hình lab.** Recipe `vss-recipe-tndat-lzp` (port scan và agent scan mức STANDARD, CIS benchmark mức MEDIUM, chạy hằng ngày). Target `vss-target-tndat-lzp-aims-prod` trỏ vào `cmp-lzp-aims-prod-project`, nơi chứa 3 worker OKE. Policy `pol-tndat-lzp-vss-service` cấp quyền cho dịch vụ VSS.

**Kiểm chứng.** Target ACTIVE. Worker mới tạo lại ngày 06/12/2026 nên kết quả quét có sau chu kỳ đầu (tối đa 24 giờ).

> **📸 Ảnh 2.24** — *Scanning → Scan recipes* → `vss-recipe-tndat-lzp`.
>
> **📸 Ảnh 2.25** — *Scanning → Targets* → `vss-target-tndat-lzp-aims-prod`.
>
> **📸 Ảnh 2.26** — Sau 24 giờ: *Scanning → Host vulnerability reports*: 3 worker (số CVE theo mức Critical, High, Medium).

## 2.9. Bastion

**Dùng để làm gì.** OCI Bastion cho phép quản trị vào tài nguyên private mà không cần IP public hay VPN. Mỗi **phiên** có thời hạn (tối đa 3 giờ), gắn với user OCI, ghi trong Audit; chỉ IP trong danh sách được phép mới kết nối được. Ba loại phiên: *Managed SSH*, *Port forwarding* (target cùng VCN), *Dynamic port forwarding (SOCKS5)* (mọi IP mà bastion định tuyến tới được, cần bật DNS proxy).

**Cấu hình lab.** `bastiontndatlzp` ở `sn-lzp-hub-mgmt`, chỉ cho IP quản trị /32, TTL tối đa 3 giờ, DNS proxy bật. API và worker OKE nằm ở spoke (khác VCN với Bastion) nên dùng **phiên SOCKS5**; kubectl/helm và SSH dùng chung một tunnel, đi qua FW-INT (rule `allow-bastion-k8s-api`, `allow-bastion-ssh`). Không có đường nào khác tới API hay worker.

**Kiểm chứng** (07/12/2026): kubectl qua Bastion thấy 3 node Ready; SSH qua Bastion vào worker 10.157.5.66 thành công; FW-INT ghi 366 kết nối `allow-bastion-k8s-api` tcp/6443. Một phiên đã hết hạn thì tunnel không dùng được nữa (kubectl bị từ chối) cho tới khi tạo phiên mới — đúng thiết kế phiên có thời hạn.

> **📸 Ảnh 2.27** — *Identity & Security → Bastion* → `bastiontndatlzp`: target subnet `sn-lzp-hub-mgmt`, CIDR allowlist (che IP), *DNS proxy: Enabled*.
>
> **📸 Ảnh 2.28** — *Sessions*: phiên *Dynamic port forwarding*, Active, TTL.
>
> **📸 Ảnh 2.29** — Terminal: danh sách node qua Bastion và kết quả kiểm tra IMDS trên worker (§2.10).

## 2.10. Hardening OKE (compute + Kubernetes)

| Kiểm soát | Cấu hình | Bằng chứng (07/12/2026) |
|---|---|---|
| Kubernetes API không ra Internet | Endpoint private ở subnet oke-api, NSG chỉ mở 6443 cho worker và Bastion | Endpoint 10.157.6.78:6443, không có public endpoint |
| Worker không có IP public | Subnet private | 3 node, IP public = không |
| Tắt IMDSv1 trên worker | Node pool tắt legacy IMDS | Trên worker: `/opc/v1/` → **404**, `/opc/v2/` → 200 |
| Kubernetes secret mã hóa CMK | Cluster dùng `key-tndat-lzp-mek` | Cluster có kms key |
| Boot volume worker CMK + in-transit | Node pool dùng MEK, bật mã hóa in-transit | Có |
| PV dữ liệu (PostgreSQL) CMK | StorageClass `oci-bv-retain` (paravirtualized + MEK) | 3 PVC Bound, 3 block volume có CMK |
| Chịu lỗi | 3 node rải 3 fault domain; PostgreSQL 3 instance | FAULT-DOMAIN-1/2/3 |
| Pod Security Admission | Namespace `aims`, `data`, `ingress-system`, `cnpg-system` ở mức **restricted** | Nhãn `enforce = restricted` trên cả 4 namespace |
| Image | Pin theo digest (bản CI đã ký) | — |
| Secret ứng dụng | Từ Vault → Kubernetes Secret, không qua Git/state | State: nội dung secret rỗng |
| Luật mạng LB do LZ quản lý | Tắt chế độ OKE tự sửa security list; dùng NSG `nsg-lzp-aims-prod-app-lb` | Private LB gắn đúng NSG |

**Cấu hình thực tế của cụm, node pool, load balancer và WAF:**

<!-- INV:APP -->

> **📸 Ảnh 2.30** — *Developer Services → Kubernetes Clusters (OKE)* → `oke-aims-prod`: endpoint private, *Encryption: Customer-managed key*; *Node pools* → `np-aims-prod` → *Nodes*: 3 node, 3 fault domain, không có public IP.

## 2.11. Logging, Audit, Events, Alarm, Budget

**Dùng để làm gì.**

- **Logging**: *Audit* (tự động, mọi lời gọi API), *Service log* (flow log, LB, WAF, firewall, bucket — phải bật cho từng tài nguyên), *Custom log* (log ứng dụng qua agent). Flow log cho biết luồng nào được chấp nhận/từ chối ở VCN.
- **Service Connector Hub**: chuyển audit sang Object Storage để lưu lâu dài (lâu hơn 365 ngày) hoặc đưa vào SIEM.
- **Events + Notifications**: bắt sự kiện thay đổi nhạy cảm và gửi thông báo.
- **Monitoring alarm**: cảnh báo theo metric. **Budget**: cảnh báo chi phí.

**Cấu hình lab** (vault, Cloud Guard, Security Zone, VSS, Bastion, Service Connector, Events, topic, alarm, budget, bucket và **22 log**):

<!-- INV:SECSVC -->

Log lưu 30 ngày trong Logging; audit lưu dài hạn trong bucket `bkt-tndat-lzp-audit-archive` (private, versioning, CMK, có write log). Topic chưa có subscription email (thêm qua biến `notification_emails`).

**Kiểm chứng** (07/12/2026): 22 log ACTIVE; bucket audit có các object `.log.gz` mới (16:44–17:08 UTC); 4 Events rule ACTIVE; budget 100 USD/tháng.

> **📸 Ảnh 2.31** — *Logging → Log groups* → `lg-tndat-lzp-security`: 22 log.
>
> **📸 Ảnh 2.32** — *Logging → Search*, log `flowlog-aims-prod-workers-db`, lọc `action = REJECT`.
>
> **📸 Ảnh 2.33** — *Service Connector Hub* → `sch-tndat-lzp-audit-to-os`: nguồn Logging (_Audit), đích Object Storage, Active.
>
> **📸 Ảnh 2.34** — *Storage → Buckets* → `bkt-tndat-lzp-audit-archive`: Encryption key = `key-tndat-lzp-mek`, Versioning Enabled, thư mục `audit/`.
>
> **📸 Ảnh 2.35** — *Identity & Security → Audit* (compartment `tndat-lz-cmp`): một bản ghi chi tiết (che tên người dùng).
>
> **📸 Ảnh 2.36** — *Events Service → Rules* (compartment `tndat-lz-cmp`): 4 rule; mở `evt-tndat-lzp-network-changes` chụp điều kiện và action → topic.
>
> **📸 Ảnh 2.37** — *Monitoring → Alarm definitions*: `alarm-aims-prod-oke-node-not-ready`, `alarm-aims-prod-lb-unhealthy-backend`.
>
> **📸 Ảnh 2.38** — *Billing & Cost Management → Budgets* → `budget-tndat-lzp`.

## 2.12. OCI Network Firewall (Hub A)

**Dùng để làm gì.** OCI Network Firewall là tường lửa thế hệ mới (NGFW) do Oracle quản lý, xây trên công nghệ Palo Alto Networks. Firewall là **một private IP trong subnet**; traffic được đưa qua firewall bằng route table. Khả năng: lọc stateful L3–L4, nhận diện ứng dụng L7, **IDS/IPS** (phát hiện và chặn khai thác theo signature), lọc URL, giải mã TLS, log **traffic** (cho phép/chặn theo rule) và log **threat** (IPS phát hiện).

Policy gồm address list, service/service list, application list, URL list và security rule. Hành động của rule:

| Hành động | Ý nghĩa |
|---|---|
| ALLOW | Cho qua |
| DROP | Bỏ gói tin |
| REJECT | Từ chối, gửi RST |
| INSPECT | Cho qua kèm kiểm tra IDS (chỉ báo) hoặc IPS (chặn) |

So với WAF: WAF chỉ bảo vệ HTTP/HTTPS ở Load Balancer; Network Firewall kiểm soát mọi giao thức và mọi hướng (vào, ra, đông–tây). Hai dịch vụ bổ sung cho nhau.

**Rule DROP tường minh ở cuối.** Kết nối rơi vào *implicit deny* của firewall **không được ghi** traffic log; rule `deny-all-log` (DROP, mọi điều kiện = Any) ở cuối cả 2 policy thì ghi đủ nguồn, đích, cổng ⇒ đáp ứng PCI DSS 10.2.1 và hỗ trợ điều tra.

**Cấu hình thực tế** (2 firewall, address list, service, rule theo thứ tự đánh giá):

<!-- INV:NFW -->

**Route table đưa traffic qua firewall** (đích *nfw-…* là private IP của firewall):

<!-- INV:ROUTES -->

**Kiểm chứng** (07/12/2026, khoảng 00:20 giờ Việt Nam).

*a) Hai lớp chặn tấn công vào LB qua HTTP:*

| Payload | Kết quả | Giải thích |
|---|---|---|
| LFI, RCE, SQLi UNION, SQLi tautology, XSS, Log4Shell, Shellshock | **000** (7/7) | IPS của FW-DMZ reset kết nối ngay ở hub, không tới được LB |
| Scanner UA sqlmap, nikto | **403** | Không khớp signature IPS, đi tiếp và bị WAF (rule 913100) chặn |
| Cổng 22 tới LB | timeout | FW-DMZ chỉ cho 80/443 |
| `/`, `/api/health/` (HTTP và HTTPS) | **200** | Ứng dụng chạy bình thường trước và sau tấn công |

*b) Log firewall trong 90 phút gần nhất:*

| Log | Số bản ghi | Nội dung chính |
|---|---|---|
| threatlog FW-DMZ | 8 | `reset-both`: HTTP SQL Injection Attempt, /etc/passwd Access Attempt, Cross Site Scripting, Bash RCE, Apache Log4j RCE; `alert`: SQL Injection (mức thấp, WAF chặn phía sau) |
| trafficlog FW-DMZ | 164 | `allow-internet-to-public-lb` tcp/443 (114), tcp/80 (50) → 10.157.0.37 (private IP của Public LB) |
| threatlog FW-INT | 2 | `alert` ENV File Scanning Attempt trên `allow-lb-to-app` |
| trafficlog FW-INT | 1000+ | `allow-bastion-k8s-api` tcp/6443 (366), `allow-egress-web` tcp/443 tới GitHub/GHCR… (~400), **`deny-all-log` DROP tcp/443 → 10.96.0.1 (216)** |

Phát hiện từ `deny-all-log`: 216 kết nối bị chặn đều từ 3 worker (72 mỗi node) tới 10.96.0.1:443 — ClusterIP của Kubernetes API — trong 29 giây (23:06:02–23:06:31), khoảng 20 giây sau khi node đăng ký vào cluster. Khi node vừa khởi động, kube-proxy chưa cài quy tắc chuyển ClusterIP sang endpoint thật, nên gói tin đi theo default route → DRG → FW-INT và bị chặn. Từ đó không còn bản ghi nào. Đây là hiện tượng tạm thời vô hại, đồng thời là **bằng chứng rule DROP tường minh ghi log đúng** (trước khi có rule này, các kết nối bị chặn không để lại dấu vết).

*c) Egress tập trung và chặn cổng lạ* (chạy trên worker qua Bastion):

| Kiểm tra | Kết quả | Ý nghĩa |
|---|---|---|
| IP ra Internet | 129.203.130.249 = **NAT của hub** | Spoke không có NAT riêng (0 NAT gateway trong compartment spoke) |
| HTTPS ghcr.io, HTTP example.com | 401 / 200 (tới được) | Egress web cho phép qua `allow-egress-web` (IPS) |
| TCP 8080 portquiz.net | 000 (bị chặn) | Không thuộc service web → `deny-all-log` |
| TCP 22 github.com | bị chặn | Như trên — khó mở kênh C2 hay đẩy dữ liệu ra qua cổng lạ |
| Spoke → platform 10.157.1.10:22 | bị chặn | Đông–tây không có rule → `deny-all-log` |
| Object Storage | 404 (tới được) | Đi thẳng qua Service Gateway, không qua firewall — đúng thiết kế |

> **📸 Ảnh 2.39** — *Network Firewall → Firewalls* (compartment `cmp-lzp-network`): 2 firewall Active, IP, policy.
>
> **📸 Ảnh 2.40** — *Network firewall policies* → `nfwp-lzp-hub-int-…` → *Security rules*: 5 rule, rule cuối `deny-all-log` (Drop).
>
> **📸 Ảnh 2.41** — `nfwp-lzp-hub-dmz-…` → *Security rules*: `allow-internet-to-public-lb` (Inspect, Intrusion prevention), `deny-all-log`.
>
> **📸 Ảnh 2.42** — *Logging → Logs* → `trafficlog-nfw-lzp-hub-int` → *Explore log*, lọc `rule = deny-all-log`: bản ghi DROP (src worker, dst 10.96.0.1:443).
>
> **📸 Ảnh 2.43** — Log `threatlog-nfw-lzp-hub-dmz`: bản ghi `reset-both` với threat *Apache Log4j Remote Code Execution Vulnerability*, severity critical, `device_name` PA-VM.
>
> **📸 Ảnh 2.44** — Terminal trên worker qua Bastion: IP ra = NAT hub; cổng 8080 bị chặn.

---

# 3. Tổng hợp kiểm thử bảo mật

Kiểm chứng ngày 07/12/2026 (trừ T3: 06/12/2026, cấu hình WAF không đổi).

| # | Kiểm thử | Kỳ vọng | Kết quả | Bằng chứng |
|---|---|---|---|---|
| T1 | Truy cập ứng dụng qua Internet → FW-DMZ → WAF/LB → FW-INT → Private LB → OKE | 200 | ✅ 200 (HTTP, HTTPS) | §2.12 a |
| T2 | SQLi, XSS, LFI, RCE, scanner qua HTTPS | 403 | ✅ 403 | §2.3 |
| T3 | Flood 340 request | 429 sau 300 request | ✅ 300 × 200 + 40 × 429 | §2.3 |
| T4 | Tạo bucket public trong Security Zone | Bị từ chối | ✅ *Security Zone Violation* | §2.6 |
| T5 | IMDSv1 trên worker | 404 | ✅ 404 (IMDSv2 = 200) | §2.10 |
| T6 | Pod Security Admission | restricted | ✅ 4 namespace | §2.10 |
| T7 | Secret trong Terraform state | Không có | ✅ nội dung rỗng | §2.5 |
| T8 | PV dữ liệu mã hóa CMK | Có | ✅ 3/3 volume | §2.5 |
| T9 | Truy cập trực tiếp API/worker từ Internet | Không thể | ✅ không có endpoint/IP public | §2.10 |
| T10 | kubectl và SSH qua Bastion | Thành công | ✅ 3 node Ready; SSH worker OK | §2.9 |
| T11 | Audit lưu sang bucket | Có object `.log.gz` | ✅ | §2.11 |
| T12 | Flow log mọi subnet | 14/14 | ✅ | §2.11 |
| T13 | Drift hạ tầng | No changes | ✅ | ORM plan job |
| T14 | Cloud Guard phát hiện problem | Có | ✅ 16 problem | §2.7 |
| T15 | VSS finding | Có báo cáo sau ≤ 24 giờ | ⏳ chờ chu kỳ quét | §2.8 |
| T16 | 2 firewall hoạt động, routing qua firewall | 2 ACTIVE; route trỏ private IP firewall | ✅ | §2.12 |
| T17 | IPS chặn khai thác qua HTTP | Bị reset ở FW-DMZ | ✅ 7/7 | §2.12 a |
| T18 | Khai thác lọt WAF qua HTTPS | Bị IPS của FW-INT chặn | ✅ Log4Shell → 502 | §2.3 |
| T19 | Spoke không có NAT, egress qua NAT hub | 0 NAT; IP ra = NAT hub | ✅ | §2.12 c |
| T20 | Egress chỉ cho web | 80/443 được; cổng khác bị chặn | ✅ | §2.12 c |
| T21 | Đông–tây spoke → platform | Bị chặn | ✅ | §2.12 c |
| T22 | Kết nối bị chặn có log | Có bản ghi `deny-all-log` | ✅ 216 bản ghi | §2.12 b |

---

# 4. Phương pháp mapping tiêu chuẩn

- **Trạng thái**:
  - **Đạt**: lab có kiểm soát và có bằng chứng.
  - **Một phần**: có kiểm soát nhưng phạm vi hẹp hơn yêu cầu, ví dụ chỉ trong `tndat-lz-cmp` thay vì toàn tenancy.
  - **Chưa**: chưa có kiểm soát.
  - **N/A**: không áp dụng hoặc thuộc trách nhiệm của Oracle hay của quản trị tenancy.
- **Giới hạn của lab**: tenancy dùng chung của tổ chức. Các thiết lập cấp tenancy (password policy, MFA, Cloud Guard root, event rule ở root, tag default) do quản trị tenancy kiểm soát, nằm ngoài phạm vi `tndat-lz-cmp`.
- Mapping là **tự đánh giá kỹ thuật**, không thay thế đánh giá của QSA (PCI) hay chứng nhận ISO. Theo hướng dẫn PCI DSS của OE LZ, LZ chỉ là “PCI DSS-enabling architecture baseline”.
- Số hiệu CIS theo **CIS Oracle Cloud Infrastructure Foundations Benchmark v3.0.0** — phiên bản mà công cụ kiểm tra CIS của Oracle được chứng nhận.

---

# 5. Mapping CIS OCI Foundations Benchmark v3.0.0

## 5.1. Mục 1 — Identity and Access Management

| CIS | Khuyến nghị | Trạng thái | Cách đáp ứng trong lab / ghi chú |
|---|---|---|---|
| 1.1 | Có admin theo từng dịch vụ (service-level admins) | **Đạt** | `grp-…-security-admins`, `-network-admins`, `-aims-prod-admins`, `-auditors` |
| 1.2 | Quyền trên mọi tài nguyên chỉ cấp cho nhóm Administrators của tenancy | **Đạt** (phạm vi LZ) | Không có policy `manage all-resources in tenancy`; `lz-admins` chỉ trên `tndat-lz-cmp` |
| 1.3 | IAM admin không sửa được group Administrators | N/A | Cấp tenancy |
| 1.4 | Password tối thiểu 14 ký tự | N/A | Password policy của Identity Domain (quản trị tenancy) |
| 1.5 | Password hết hạn ≤ 365 ngày | N/A | Như trên |
| 1.6 | Chặn dùng lại password | N/A | Như trên |
| 1.7 | MFA cho mọi user có console password | **Chưa** (ngoài phạm vi) | Khuyến nghị: Sign-on policy bắt buộc MFA cho các group `grp-tndat-*` |
| 1.8 | API key xoay vòng ≤ 90 ngày | **Chưa** | Quy trình vận hành; script CIS phát hiện được |
| 1.9 | Customer secret key xoay ≤ 90 ngày | N/A | Không dùng |
| 1.10 | Auth token xoay ≤ 90 ngày | N/A | Không dùng |
| 1.11 | IAM DB password xoay ≤ 90 ngày | N/A | Không dùng |
| 1.12 | Không tạo API key cho tenancy admin | N/A | Cấp tenancy |
| 1.13 | User có email hợp lệ | N/A | Cấp tenancy |
| 1.14 | Dùng Instance Principal cho instance, DB, Functions | **Đạt** | `dg-tndat-lzp-aims-prod-instances`; worker không có API key; cluster dùng cluster principal |
| 1.15 | Storage admin không xóa được tài nguyên mình quản lý | **Chưa** | Có thể thêm điều kiện loại trừ quyền xóa bucket/volume |
| 1.16 | Vô hiệu credential không dùng ≥ 45 ngày | **Chưa** | Quy trình vận hành |
| 1.17 | Mỗi user chỉ có một API key active | **Chưa** | Quy trình vận hành |

## 5.2. Mục 2 — Networking

| CIS | Khuyến nghị | Trạng thái | Cách đáp ứng |
|---|---|---|---|
| 2.1 | Security List không cho 0.0.0.0/0 → 22 | **Đạt** | SL chỉ có ICMP; SSH chỉ trong NSG từ `10.157.0.96/27` |
| 2.2 | Security List không cho 0.0.0.0/0 → 3389 | **Đạt** | Không có rule 3389 |
| 2.3 | NSG không cho 0.0.0.0/0 → 22 | **Đạt** | NSG workers: 22 chỉ từ subnet mgmt |
| 2.4 | NSG không cho 0.0.0.0/0 → 3389 | **Đạt** | |
| 2.5 | Default SL chỉ cho ICMP trong VCN | **Đạt** (chặt hơn yêu cầu) | Default SL của cả 3 VCN không có rule (ảnh 2.5) |
| 2.6 | Giới hạn truy cập Oracle Integration Cloud | N/A | Không dùng |
| 2.7 | Giới hạn truy cập Oracle Analytics Cloud | N/A | Không dùng |
| 2.8 | Giới hạn truy cập Autonomous DB | N/A | Không dùng |

## 5.3. Mục 3 — Compute

| CIS | Khuyến nghị | Trạng thái | Cách đáp ứng |
|---|---|---|---|
| 3.1 | Tắt legacy IMDS (v1) | **Đạt** | Node pool tắt legacy IMDS; test trên worker trả 404 |
| 3.2 | Bật Secure Boot | **Chưa** | Node pool OKE chưa bật Shielded instance / Secure Boot |
| 3.3 | Bật in-transit encryption | **Đạt** | Node pool bật mã hóa in-transit cho boot volume và PV |

## 5.4. Mục 4 — Logging and Monitoring

| CIS | Khuyến nghị | Trạng thái | Cách đáp ứng / gap |
|---|---|---|---|
| 4.1 | Dùng default tags | **Một phần** | Mọi tài nguyên có freeform tag `lz`, `managed-by`; chưa có tag namespace và tag default (cấp tenancy) |
| 4.2 | Có topic và subscription nhận cảnh báo | **Một phần** | Có topic; chưa có subscription email |
| 4.3 | Thông báo thay đổi Identity Provider | **Chưa** | Event IdP phát ở root, nằm ngoài phạm vi LZ |
| 4.4 | Thông báo thay đổi IdP group mapping | **Chưa** | Như trên |
| 4.5 | Thông báo thay đổi IAM group | **Một phần** | Group là đối tượng root; rule `iam-changes` chưa có `creategroup/updategroup/deletegroup` |
| 4.6 | Thông báo thay đổi IAM policy | **Đạt** | `evt-…-iam-changes` (policy nằm trong `tndat-lz-cmp`) |
| 4.7 | Thông báo thay đổi user | **Chưa** | Cấp root |
| 4.8 | Thông báo thay đổi VCN | **Một phần** | Chưa có `createvcn/deletevcn/updatevcn` |
| 4.9 | Thông báo thay đổi route table | **Một phần** | Có `updateroutetable`; thiếu create/delete |
| 4.10 | Thông báo thay đổi security list | **Một phần** | Có `updatesecuritylist`; thiếu create/delete |
| 4.11 | Thông báo thay đổi NSG | **Đạt** | add/update/remove rule NSG |
| 4.12 | Thông báo thay đổi network gateway | **Một phần** | Có IGW, DRG attachment; thiếu NAT, SGW, DRG, LPG |
| 4.13 | VCN flow logs cho mọi subnet | **Đạt** | 14/14 subnet |
| 4.14 | Bật Cloud Guard ở root compartment | **Một phần** | Cloud Guard đã bật ở tenancy; lab tạo target cho `tndat-lz-cmp` |
| 4.15 | Thông báo khi Cloud Guard phát hiện problem | **Đạt** | `evt-…-cloudguard-problems` → topic |
| 4.16 | CMK xoay vòng ít nhất hằng năm | **Chưa** | Chưa có lịch xoay key; khuyến nghị bật tự động xoay key |
| 4.17 | Write-level logging cho mọi bucket | **Một phần** | Có cho bucket audit; bucket `tndat-lz-tfstate` (tạo bằng CLI) chưa có |
| 4.18 | Thông báo khi user OCI local xác thực | **Chưa** | Cấp root/domain |

## 5.5. Mục 5 — Storage

| CIS | Khuyến nghị | Trạng thái | Cách đáp ứng |
|---|---|---|---|
| 5.1.1 | Không có bucket public | **Đạt** | Cả 2 bucket đều `NoPublicAccess`; Security Zone chặn |
| 5.1.2 | Bucket mã hóa bằng CMK | **Một phần** | Bucket audit: CMK; bucket tfstate: Oracle-managed key |
| 5.1.3 | Bật versioning | **Đạt** | Cả 2 bucket |
| 5.2.1 | Block volume mã hóa CMK | **Đạt** | 3 PV PostgreSQL mã hóa bằng MEK |
| 5.2.2 | Boot volume mã hóa CMK | **Đạt** | Boot volume 3 worker dùng MEK |
| 5.3.1 | File Storage mã hóa CMK | N/A | Không dùng |

## 5.6. Mục 6 — Asset Management

| CIS | Khuyến nghị | Trạng thái | Cách đáp ứng |
|---|---|---|---|
| 6.1 | Có ít nhất một compartment chứa tài nguyên | **Đạt** | 8 compartment |
| 6.2 | Không tạo tài nguyên ở root compartment | **Đạt** | Chỉ group, dynamic group (bản chất là đối tượng của tenancy) và budget (bắt buộc ở root) |

## 5.7. Tổng hợp CIS

| Mục | Đạt | Một phần | Chưa | N/A | Tổng |
|---|---|---|---|---|---|
| 1. IAM | 3 | 0 | 5 | 9 | 17 |
| 2. Networking | 5 | 0 | 0 | 3 | 8 |
| 3. Compute | 2 | 0 | 1 | 0 | 3 |
| 4. Logging & Monitoring | 4 | 9 | 5 | 0 | 18 |
| 5. Storage | 4 | 1 | 0 | 1 | 6 |
| 6. Asset | 2 | 0 | 0 | 0 | 2 |
| **Tổng** | **20** | **10** | **11** | **13** | **54** |

> Các khoảng trống chủ yếu nằm ở **cấp tenancy** (MFA, password policy, event ở root) hoặc **quy trình vận hành** (xoay vòng key/credential). Đánh giá chính thức nên chạy công cụ kiểm tra CIS miễn phí của Oracle (*OCI CIS Landing Zone Quick Start*), chỉ cần quyền đọc, xuất báo cáo HTML/CSV.

> **📸 Ảnh 2.45** — (Tùy chọn) Chạy công cụ kiểm tra CIS trong **Cloud Shell**, chụp trang tổng hợp HTML lọc theo `tndat-lz-cmp`. Cần quyền đọc toàn tenancy.

---

# 6. Mapping PCI DSS v4.0.1

Phạm vi giả định: AIMS là ứng dụng thương mại điện tử. Nếu ứng dụng xử lý thẻ, **CDE** (Cardholder Data Environment) gồm `cmp-lzp-aims-prod-*` (cụm OKE, PostgreSQL), còn các thành phần *connected-to* là hub (firewall, LB, WAF, Bastion) và `cmp-lzp-security` (Vault, log). Bảng dưới liệt kê các yêu cầu con có liên quan trực tiếp đến hạ tầng.

## Yêu cầu 1 — Network Security Controls (NSC)

| PCI DSS v4.0.1 | Nội dung (tóm tắt) | Kiểm soát trong lab | Trạng thái |
|---|---|---|---|
| 1.2.1 | Có chuẩn cấu hình NSC, được phê duyệt | Rule NSG/SL và **policy Network Firewall** khai báo bằng Terraform, review qua Git | **Đạt** |
| 1.2.2 | Thay đổi NSC theo quy trình change control | Mọi thay đổi qua Terraform/ORM plan → apply; event `network-changes` | **Một phần** (chưa có bước phê duyệt PR) |
| 1.2.3 | Sơ đồ mạng chính xác | Sơ đồ mạng và routing theo mẫu HLD (§1.4, §1.5); bảng route/rule sinh từ cấu hình thật | **Đạt** |
| 1.2.4 | Sơ đồ luồng dữ liệu | Bảng luồng §1.5, ma trận §2.2 | **Đạt** |
| 1.2.5 | Mọi dịch vụ, cổng được phép đều được xác định và phê duyệt | Mỗi rule có `description` | **Đạt** |
| 1.2.7 | Rà soát NSC 6 tháng/lần | Drift detection của ORM; chưa có lịch | **Một phần** |
| 1.3.1 | Giới hạn inbound vào CDE | Private LB chỉ nhận 80 từ Public LB; worker chỉ nhận NodePort từ Private LB, 22 từ Bastion; NSG data chỉ nhận từ worker; FW-INT chỉ cho các luồng khai báo | **Đạt** |
| 1.3.2 | Giới hạn outbound từ CDE | Egress tập trung qua FW-INT (IPS), chỉ 80/443 tới địa chỉ ngoài 10/8; kết nối khác bị DROP và ghi log | **Đạt** (Hub A) |
| 1.3.3 | NSC giữa mạng không dây và CDE | N/A | N/A |
| 1.4.1 | NSC giữa mạng tin cậy và không tin cậy | Hub DMZ (LB + WAF) tách khỏi spoke private | **Đạt** |
| 1.4.2 | Giới hạn inbound từ mạng không tin cậy | Chỉ 80/443 tới LB | **Đạt** |
| 1.4.3 | Chống giả mạo IP nguồn | Kiểm soát chống spoofing của VCN (mặc định của OCI) | **Đạt** (kế thừa) |
| 1.4.4 | Thành phần lưu CHD không truy cập trực tiếp từ mạng không tin cậy | DB ở subnet private, không IP public | **Đạt** |
| 1.4.5 | Hạn chế lộ địa chỉ IP nội bộ | NAT, LB che IP nội bộ | **Đạt** |

## Yêu cầu 2 — Cấu hình an toàn

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 2.2.1 | Chuẩn cấu hình cho mọi thành phần | Module Terraform là chuẩn (secure defaults); Security Zone | **Đạt** |
| 2.2.2 | Đổi hoặc vô hiệu tài khoản mặc định của nhà cung cấp | Mật khẩu PostgreSQL do Vault tự sinh; worker chỉ đăng nhập bằng SSH key | **Đạt** |
| 2.2.4 | Chỉ bật dịch vụ cần thiết | NSG chỉ mở cổng cần cho OKE; Kafka không triển khai | **Đạt** |
| 2.2.5 | Dịch vụ không an toàn được biện minh | HTTP:80 trên LB mở để demo | **Một phần** |
| 2.2.6 | Tham số bảo mật hệ thống | IMDSv2, Pod Security Admission restricted (không chạy root, bỏ mọi capability) | **Đạt** |
| 2.2.7 | Truy cập quản trị non-console được mã hóa | kubectl (TLS) và SSH qua tunnel SSH của Bastion | **Đạt** |

## Yêu cầu 3 — Bảo vệ dữ liệu lưu trữ

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 3.5.1 | PAN không đọc được khi lưu | Ứng dụng không lưu PAN; ổ đĩa được mã hóa bằng CMK | N/A / trách nhiệm ứng dụng |
| 3.6.1 | Quy trình bảo vệ khóa mã hóa | Vault HSM; quyền `use keys` chỉ cấp cho service và group cần thiết | **Đạt** |
| 3.6.1.1 | (Nhà cung cấp dịch vụ) mô tả kiến trúc crypto | §2.5 | **Đạt** |
| 3.6.1.2 | Khóa bí mật lưu trong HSM hoặc dưới dạng mã hóa | Key ở chế độ bảo vệ HSM | **Đạt** |
| 3.6.1.3 | Hạn chế người có thể truy cập khóa | Policy theo compartment `security` | **Đạt** |
| 3.7.1–3.7.3 | Sinh, phân phối, lưu trữ khóa an toàn | Vault sinh khóa trong HSM; không xuất khóa | **Đạt** |
| 3.7.4 | Đổi khóa hết cryptoperiod | Chưa có lịch xoay | **Chưa** |
| 3.7.5 | Thu hồi, hủy khóa | Event `vault-key-changes`; xóa theo lịch tối thiểu 7 ngày | **Một phần** |

## Yêu cầu 4 — Mã hóa khi truyền qua mạng công cộng

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 4.2.1 | Mã hóa mạnh khi truyền dữ liệu thẻ qua mạng công cộng | Listener HTTPS TLS 1.2, `oci-modern-ssl-cipher-suite-v1` | **Một phần** (chứng chỉ self-signed; HTTP:80 chưa chuyển hướng) |
| 4.2.1.1 | Kiểm kê khóa và chứng chỉ tin cậy | Chưa dùng OCI Certificates | **Chưa** |

## Yêu cầu 5 — Chống mã độc

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 5.2.1–5.2.3 | Có giải pháp anti-malware hoặc đánh giá định kỳ hệ thống “không thường bị nhiễm” | VSS + Cloud Guard (gián tiếp); chưa có EDR | **Một phần** |
| 5.3.x | Anti-malware luôn hoạt động và được cập nhật | Chưa có agent anti-malware | **Chưa** |

## Yêu cầu 6 — Phát triển an toàn

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 6.3.1 | Xác định và xếp hạng lỗ hổng | VSS (CVE, CIS), Cloud Guard | **Đạt** |
| 6.3.3 | Vá bản vá critical trong 1 tháng | Image pin digest; cập nhật bằng Terraform | **Một phần** (chưa có quy trình) |
| 6.4.1 | Bảo vệ ứng dụng web public trước tấn công đã biết | WAF chế độ BLOCK | **Đạt** |
| **6.4.2** | **Giải pháp kỹ thuật tự động** phát hiện và chặn tấn công web cho ứng dụng public; bật, cập nhật, ghi log, cảnh báo | **OCI WAF** gắn trên LB; protection rules do Oracle cập nhật; log WAF | **Đạt** (chưa có alarm dựa trên log WAF) |
| 6.4.3 | Quản lý script trên trang thanh toán | Ứng dụng | N/A |
| 6.5.1 | Change management cho mọi thay đổi | IaC + ORM job log + Audit | **Một phần** |
| 6.5.3 | Tách biệt môi trường prod và pre-prod | Biến `lz_env` (`lzp`/`lznp`), compartment `-prod` riêng | **Đạt** (thiết kế) |

## Yêu cầu 7 — Giới hạn truy cập theo nhu cầu

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 7.2.1 | Mô hình kiểm soát truy cập | Compartment + group theo vai trò | **Đạt** |
| 7.2.2 | Quyền theo chức năng công việc, least privilege | 5 group, quyền theo compartment | **Đạt** |
| 7.2.4 | Rà soát quyền user 6 tháng/lần | Group `auditors` đọc được; chưa có quy trình | **Chưa** |
| 7.2.5 | Tài khoản ứng dụng và hệ thống theo least privilege | Dynamic group chỉ `read secret-bundles` với `aims-prod-*` | **Đạt** |
| 7.2.6 | Hạn chế truy cập kho dữ liệu CHD | PostgreSQL trong namespace `data`; NSG data chỉ nhận từ worker | **Một phần** (chưa có NetworkPolicy giữa namespace) |
| 7.3.1 | Hệ thống kiểm soát truy cập | OCI IAM (deny by default) | **Đạt** |

## Yêu cầu 8 — Định danh và xác thực

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 8.2.1 | ID duy nhất cho mỗi người | User OCI cá nhân; phiên Bastion gắn với user | **Đạt** |
| 8.2.2 | Không dùng tài khoản chung | Không tạo tài khoản dùng chung trên OCI; user `opc` trên worker là tài khoản chung | **Một phần** |
| 8.3.6 / 8.3.9 | Độ mạnh và vòng đời mật khẩu | Password policy của domain | N/A (tenancy) |
| 8.4.1 / 8.4.2 | MFA cho truy cập quản trị và mọi truy cập vào CDE | MFA cho Console nằm ngoài phạm vi; Bastion yêu cầu user OCI + SSH key | **Chưa** |
| 8.4.3 | MFA cho truy cập từ xa | Như trên | **Chưa** |
| 8.6.1 | Tài khoản hệ thống không dùng tương tác | Dynamic group (không có credential) | **Đạt** |
| **8.6.2** | **Không hard-code mật khẩu** trong script hoặc file cấu hình | Secret trong Vault, tự sinh, đưa vào Kubernetes Secret lúc triển khai; không có trong code hay state | **Đạt** |
| 8.6.3 | Bảo vệ mật khẩu tài khoản hệ thống, đổi định kỳ | Có thể xoay vòng secret trong Vault; chưa có lịch | **Một phần** |

## Yêu cầu 9 — Truy cập vật lý

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 9.x | Kiểm soát vật lý datacenter | Oracle chịu trách nhiệm (PCI DSS AoC của OCI) | N/A (kế thừa) |

## Yêu cầu 10 — Ghi log và giám sát

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 10.2.1 | Bật audit log cho mọi thành phần | OCI Audit (API), LB/WAF log, flow logs | **Một phần** (log OS/ứng dụng chưa thu bằng agent) |
| 10.2.1.2 | Ghi hành động của tài khoản admin | OCI Audit ghi mọi thao tác API | **Đạt** |
| 10.2.1.5 | Ghi thay đổi credential | Audit (IAM API) | **Đạt** |
| 10.2.1.7 | Ghi tạo, xóa đối tượng hệ thống | Audit | **Đạt** |
| 10.2.2 | Log có user, loại sự kiện, thời gian, kết quả, nguồn | Schema của OCI Audit | **Đạt** |
| 10.3.1 | Giới hạn quyền đọc log | Log group ở `cmp-lzp-security`; group `auditors` chỉ đọc | **Đạt** |
| 10.3.2 | Chống sửa log | Audit không sửa được; bucket audit có versioning và write log | **Một phần** (thêm retention rule khóa) |
| 10.3.3 | Sao lưu log về nơi tập trung, khó sửa | SCH → bucket CMK | **Đạt** |
| 10.3.4 | Phát hiện thay đổi log (FIM) | Write log của bucket audit | **Một phần** |
| 10.4.1 / 10.4.1.1 | Rà soát log hằng ngày, bằng cơ chế tự động | Cloud Guard (Activity, Threat), Events | **Một phần** (chưa có SIEM) |
| 10.5.1 | Giữ log ≥ 12 tháng, 3 tháng sẵn sàng | Audit 365 ngày + bucket lưu vô thời hạn | **Đạt** |
| 10.6.1–10.6.3 | Đồng bộ thời gian | NTP của OCI (169.254.169.254) | **Đạt** (kế thừa) |
| 10.7.2 | Phát hiện và cảnh báo khi kiểm soát bảo mật hỏng | Event `vault-key-changes`, alarm LB; chưa có cảnh báo khi tắt log, tắt Cloud Guard | **Một phần** |

## Yêu cầu 11 — Kiểm thử bảo mật định kỳ

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 11.3.1 | Quét lỗ hổng nội bộ 3 tháng/lần, xử lý High/Critical | VSS quét hằng ngày | **Đạt** (công cụ); quy trình xử lý: **Chưa** |
| 11.3.2 | Quét bên ngoài bởi ASV mỗi quý | Cần ASV được PCI SSC công nhận | **Chưa** |
| 11.4.1–11.4.4 | Kiểm thử xâm nhập | Lab mới chỉ thử WAF | **Một phần** |
| 11.4.5 | Kiểm thử hiệu quả phân đoạn | Thử spoke → platform bị chặn, có log `deny-all-log` (§2.12) | **Đạt** |
| 11.5.1 | IDS/IPS tại biên CDE | IPS trên FW-DMZ (vào) và FW-INT (LB → backend, egress); threat log | **Đạt** (Hub A; signature do Oracle cập nhật) |
| 11.5.2 | Cơ chế phát hiện thay đổi (change detection) | Cloud Guard Configuration detector; ORM drift | **Một phần** |

## Yêu cầu 12 — Chính sách và chương trình

| PCI | Nội dung | Kiểm soát | Trạng thái |
|---|---|---|---|
| 12.5.1 | Kiểm kê thành phần hệ thống | Terraform state, tag; bảng thống kê sinh tự động từ cấu hình thật | **Đạt** |
| 12.5.2 | Xác định phạm vi PCI DSS | Compartment `cmp-lzp-aims-prod-*` là ranh giới CDE | **Đạt** (thiết kế) |
| 12.8.x | Quản lý nhà cung cấp dịch vụ (TPSP) | Oracle là TPSP; tham chiếu AoC của Oracle | **Một phần** |
| 12.10.1 | Kế hoạch ứng phó sự cố | Topic, Events, Cloud Guard responder; chưa có playbook | **Một phần** |

---

# 7. Mapping ISO/IEC 27001:2022 — Annex A

| Control | Tên | Kiểm soát trong lab | Trạng thái |
|---|---|---|---|
| 5.9 | Inventory of information and other associated assets | Terraform state, compartment, tag | **Đạt** |
| 5.15 | Access control | IAM policy theo compartment, deny by default | **Đạt** |
| 5.16 | Identity management | Group, dynamic group | **Đạt** |
| 5.17 | Authentication information | Secret trong Vault; SSH key; khóa phiên Bastion riêng | **Đạt** |
| 5.18 | Access rights | Least privilege; chưa rà soát định kỳ | **Một phần** |
| 5.23 | Information security for use of cloud services | Landing Zone theo OE LZ, shared responsibility (§1.1) | **Đạt** |
| 5.24–5.26 | Incident management planning, assessment, response | Cloud Guard problem → Events → ONS; responder | **Một phần** |
| 5.28 | Collection of evidence | Audit lưu dài hạn trong bucket CMK | **Đạt** |
| 5.30 | ICT readiness for business continuity | IaC dựng lại được; chưa có DR | **Một phần** |
| 5.37 | Documented operating procedures | Script triển khai/kiểm chứng, Báo cáo 1 | **Đạt** |
| 8.2 | Privileged access rights | Admin tách theo dịch vụ; Bastion có TTL | **Đạt** |
| 8.3 | Information access restriction | Điều kiện `target.secret.name` | **Đạt** |
| 8.5 | Secure authentication | SSH key + Bastion; MFA ngoài phạm vi | **Một phần** |
| 8.7 | Protection against malware | VSS, Cloud Guard; không có anti-malware | **Một phần** |
| 8.8 | Management of technical vulnerabilities | VSS hằng ngày (CVE + CIS) | **Đạt** |
| 8.9 | Configuration management | Terraform, ORM drift, Security Zone | **Đạt** |
| 8.12 | Data leakage prevention | Security Zone (cấm bucket public); không có IP public | **Một phần** |
| 8.13 | Information backup | Bucket versioning; chưa có backup DB | **Một phần** |
| 8.15 | Logging | Audit, flow, LB, WAF, Object Storage log | **Đạt** |
| 8.16 | Monitoring activities | Cloud Guard, alarm, events | **Đạt** |
| 8.17 | Clock synchronization | NTP của OCI | **Đạt** |
| 8.20 | Networks security | NSG, SL, WAF | **Đạt** |
| 8.21 | Security of network services | LB TLS, SGW tới dịch vụ Oracle | **Đạt** |
| 8.22 | Segregation of networks | Hub-spoke, DRG route table tĩnh, đông–tây qua FW-INT (DROP có log) | **Đạt** |
| 8.23 | Web filtering | Egress qua FW-INT (IPS); chưa có URL list | **Một phần** |
| 8.24 | Use of cryptography | Vault HSM, CMK, TLS | **Đạt** |
| 8.25 | Secure development life cycle | IaC review, pin image theo digest | **Một phần** |
| 8.26 | Application security requirements | WAF OWASP | **Đạt** |
| 8.32 | Change management | Plan → Apply qua ORM; job log; Events | **Một phần** |
| 8.34 | Protection of information systems during audit testing | Group `auditors` chỉ đọc | **Đạt** |

---

# 8. Mapping NIST Cybersecurity Framework 2.0 (tóm tắt)

| Chức năng | Ý nghĩa | Dịch vụ OCI trong lab |
|---|---|---|
| **GV** Govern | Chiến lược, vai trò, chính sách | Compartment, IAM group theo vai trò, Budget, tag |
| **ID** Identify | Kiểm kê, đánh giá rủi ro | Terraform state, VSS, Cloud Guard configuration detector |
| **PR** Protect | Bảo vệ | IAM least privilege, NSG/SL/DRG, Network Firewall, WAF, Vault, Security Zone, Bastion, PSA |
| **DE** Detect | Phát hiện | Cloud Guard, IPS + threat log, flow log, log WAF, alarm |
| **RS** Respond | Phản ứng | Events → Notifications, Cloud Guard responder |
| **RC** Recover | Phục hồi | IaC dựng lại (ORM), bucket versioning |

---

# 9. Gap và lộ trình khuyến nghị

| Ưu tiên | Gap | Liên quan | Khuyến nghị | Chi phí |
|---|---|---|---|---|
| Cao | Không có MFA (ngoài phạm vi lab) | CIS 1.7; PCI 8.4.x; ISO 8.5 | Sign-on policy của Identity Domain bắt buộc MFA cho group admin | Free |
| Cao | Chứng chỉ self-signed, HTTP chưa chuyển hướng | PCI 4.2.1 | OCI Certificates hoặc chứng chỉ public; chuyển HTTP → HTTPS | Free |
| Cao | FW-DMZ không đọc được payload trong HTTPS | PCI 11.5.1 | Bật *SSL inbound inspection* trên FW-DMZ với chứng chỉ của LB (chứng chỉ trong Vault) | Free (đã trả phí firewall) |
| Trung bình | Chưa có Kubernetes NetworkPolicy giữa namespace (CNI flannel không hỗ trợ) | PCI 1.3.1, 7.2.6; ISO 8.22 | VCN-Native Pod Networking (NSG theo pod) hoặc Calico | Free |
| Trung bình | Node pool chưa bật Secure Boot | CIS 3.2 | Node pool dùng Shielded instance | Free |
| Trung bình | Không xoay vòng key và secret | CIS 4.16; PCI 3.7.4, 8.6.3 | Bật tự động xoay key; lịch xoay secret | Free |
| Trung bình | Event rule chưa đủ | CIS 4.3–4.12, 4.18 | Bổ sung create/delete VCN, route table, security list, NAT, SGW, DRG; với tenancy riêng, đặt rule ở root | Free |
| Trung bình | Không có alarm theo log WAF/firewall | PCI 6.4.2, 10.4.1.1 | Chuyển log qua Service Connector sang Monitoring metric hoặc Logging Analytics | Free/thấp |
| Trung bình | Bucket tfstate chưa dùng CMK, chưa có write log | CIS 5.1.2, 4.17 | Gắn CMK và write log cho `tndat-lz-tfstate` | Free |
| Trung bình | Chưa có retention lock cho bucket audit | PCI 10.3.2 | Retention rule khóa trên bucket audit | Free |
| Trung bình | Problem Cloud Guard chủ đích chưa được xử lý | PCI 10.4.1 | Dismiss kèm lý do hoặc tạo ngoại lệ cho Public LB/NSG 80-443 | Free |
| Thấp | Egress chưa lọc theo URL | ISO 8.23 | URL list trên FW-INT (chỉ registry, kho gói cần thiết) | Free |
| Thấp | Tag default | CIS 4.1 | Tag namespace + tag default `CreatedBy` | Free |
| Thấp | Chưa có SIEM, chưa thu log OS/Kubernetes | PCI 10.2.1, 10.4.1 | Logging Analytics hoặc SIEM nguồn mở qua Service Connector | Free/thấp |
| Thấp | PostgreSQL chạy trong cluster | PCI 3.x; ISO 8.13 | OCI Database with PostgreSQL + Data Safe ở subnet `data-svc`; backup tự động | Trả phí |
| Đã xử lý | Firewall không ghi log kết nối bị chặn (implicit deny) | PCI 10.2.1 | Rule `deny-all-log` ở cuối cả 2 policy — đã có bản ghi (§2.12 b) | Free |
| Đã xử lý | Egress không kiểm tra tập trung (Hub E) | PCI 1.3.2, 11.5.1 | Chạy Hub A: egress qua FW-INT (IPS) | ~5.5 USD/giờ cho 2 firewall |

---

# 10. Danh mục ảnh cần chụp (checklist)

| Ảnh | Nội dung | Thời điểm | Đã chụp |
|---|---|---|---|
| 2.1–2.3 | Compartment, policy, dynamic group | Bất kỳ | ☐ |
| 2.4–2.7 | NSG, default SL, DRG route table, path analyzer | Bất kỳ | ☐ |
| 2.8–2.12 | WAF policy, firewall, test, log WAF | Sau khi chạy test | ☐ |
| 2.13 | Listener HTTPS | Bất kỳ | ☐ |
| 2.14–2.16 | Vault key, secret, block volume CMK | Bất kỳ | ☐ |
| 2.17–2.19 | Security Zone, recipe, test vi phạm | Bất kỳ | ☐ |
| 2.20–2.23 | Cloud Guard overview, target, problem, recipe | Bất kỳ | ☐ |
| 2.24–2.26 | VSS recipe, target, báo cáo | Báo cáo: sau 24 giờ | ☐ |
| 2.27–2.29 | Bastion, phiên SOCKS, kubectl qua Bastion | Bất kỳ | ☐ |
| 2.30 | Cụm OKE: API private, CMK, node pool 3 FD | Bất kỳ | ☐ |
| 2.31–2.38 | Log group, flow log, SCH, bucket audit, Audit, Events, Alarm, Budget | Bất kỳ | ☐ |
| 2.39–2.44 | Network Firewall: firewall, policy, log drop, log threat, egress | Khi firewall đang bật | ☐ |
| 2.45 | Công cụ kiểm tra CIS (tùy chọn) | Bất kỳ | ☐ |

Không cần chụp chi tiết từng rule — các bảng rule đầy đủ đã có trong báo cáo. Khi chụp: chọn đúng compartment; che OCID tenancy/user, IP quản trị, email, tên người; không chụp nội dung secret.

---

# 11. Tài liệu tham khảo

**Tiêu chuẩn**

1. Center for Internet Security. *CIS Oracle Cloud Infrastructure Foundations Benchmark v3.0.0* — <https://www.cisecurity.org/benchmark/oracle_cloud>.
2. PCI Security Standards Council. *PCI DSS v4.0.1* (6/2024) — <https://www.pcisecuritystandards.org/document_library/?category=pcidss>.
3. ISO/IEC 27001:2022, Annex A; ISO/IEC 27002:2022 — <https://www.iso.org/standard/27001>.
4. NIST. *Cybersecurity Framework (CSF) 2.0*, 2/2024 — <https://www.nist.gov/cyberframework>.
5. OWASP. *Top 10 (2021)* — <https://owasp.org/Top10/>; *ModSecurity Core Rule Set* — <https://coreruleset.org/>.

**OCI Operating Entities Landing Zone**

6. Oracle. *OCI Operating Entities Landing Zone* — <https://github.com/oci-landing-zones/oci-landing-zone-operating-entities> (CIS mapping, PCI DSS guidance, Security Zones add-on, Hub models A–E, Bastion add-on).
7. Oracle. *OCI CIS Landing Zone Quick Start (công cụ kiểm tra CIS)* — <https://github.com/oci-landing-zones/oci-cis-landingzone-quickstart>.
8. Oracle. *Core Landing Zone — CIS architecture mapping* — <https://github.com/oci-landing-zones/terraform-oci-core-landingzone/blob/main/ARCH-MAPPING-CIS.md>.

**Tài liệu dịch vụ OCI**

9. *Security Guide / Shared Security Model* — <https://docs.oracle.com/en-us/iaas/Content/Security/Concepts/security_guide.htm>.
10. *Cloud Guard* — <https://docs.oracle.com/en-us/iaas/cloud-guard/home.htm>.
11. *Security Zones* — <https://docs.oracle.com/en-us/iaas/security-zone/home.htm>; *Security Zone Policies* — <https://docs.oracle.com/en-us/iaas/security-zone/using/security-zone-policies.htm>.
12. *Vault (Key Management)* — <https://docs.oracle.com/en-us/iaas/Content/KeyManagement/home.htm>; *Secret generation* — <https://docs.oracle.com/en-us/iaas/Content/KeyManagement/Tasks/managingsecrets_topic-secret-generation.htm>.
13. *Vulnerability Scanning* — <https://docs.oracle.com/en-us/iaas/scanning/home.htm>.
14. *Bastion* — <https://docs.oracle.com/en-us/iaas/Content/Bastion/home.htm>.
15. *Web Application Firewall* — <https://docs.oracle.com/en-us/iaas/Content/WAF/home.htm>; *Protection capabilities* — <https://docs.oracle.com/en-us/iaas/Content/WAF/Reference/protectioncapabilities.htm>.
16. *Network Firewall* — <https://docs.oracle.com/en-us/iaas/Content/network-firewall/home.htm>; *Policies* — <https://docs.oracle.com/en-us/iaas/Content/network-firewall/policies.htm>; *Logs* — <https://docs.oracle.com/en-us/iaas/Content/network-firewall/logs.htm>; *Pricing* — <https://www.oracle.com/cloud/networking/network-firewall/pricing>.
17. *Container Engine for Kubernetes — Encrypting Kubernetes Secrets at rest; Network Resource Configuration* — <https://docs.oracle.com/en-us/iaas/Content/ContEng/home.htm>.
18. *Kubernetes — Pod Security Admission* — <https://kubernetes.io/docs/concepts/security/pod-security-admission/>.
19. *Logging* và *VCN Flow Logs* — <https://docs.oracle.com/en-us/iaas/Content/Logging/home.htm>.
20. *Audit* — <https://docs.oracle.com/en-us/iaas/Content/Audit/home.htm>.
21. *Connector Hub* — <https://docs.oracle.com/en-us/iaas/Content/connector-hub/home.htm>.
22. *Events* — <https://docs.oracle.com/en-us/iaas/Content/Events/home.htm>; *Notifications* — <https://docs.oracle.com/en-us/iaas/Content/Notification/home.htm>.
23. *Getting Instance Metadata (IMDSv2)* — <https://docs.oracle.com/en-us/iaas/Content/Compute/Tasks/gettingmetadata.htm>.
24. *Oracle Cloud Compliance (PCI DSS AoC, ISO 27001…)* — <https://www.oracle.com/corporate/cloud-compliance/>.
