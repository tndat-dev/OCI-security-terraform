---
title: "BÁO CÁO 2 — DỊCH VỤ BẢO MẬT TRÊN ORACLE CLOUD INFRASTRUCTURE"
subtitle: "Kiến thức nền · Cấu hình trong Landing Zone tndat-lz-cmp · Kiểm chứng · Mapping CIS OCI Benchmark, PCI DSS v4.0.1, ISO/IEC 27001:2022"
author: "tndat"
date: "07/12/2026"
lang: vi
---

# Tóm tắt

Báo cáo trình bày các dịch vụ bảo mật của OCI được triển khai trong Landing Zone `tndat-lz-cmp` (xem Báo cáo 1). Mỗi dịch vụ gồm: **dùng để làm gì**, **cấu hình trong lab** (bảng sinh từ cấu hình thật), **bằng chứng kiểm thử** kèm ảnh chụp Console. Cuối báo cáo là mapping với ba bộ tiêu chuẩn và danh sách điểm còn thiếu (gap).

| Nhóm | Dịch vụ đã triển khai | Bằng chứng chính (kiểm chứng ngày 07/12/2026) |
|---|---|---|
| Danh tính & phân quyền | Compartment, IAM group/dynamic group/policy, instance principal, cluster principal | 5 group, 1 dynamic group, 9 policy; worker đọc secret không cần API key |
| Mạng | Hub-spoke, DRG route table tĩnh, NSG, Security List, default SL khóa trống | Spoke cô lập; chỉ Public LB có IP public |
| Tường lửa | **2 OCI Network Firewall** (Hub A), IPS, rule DROP tường minh có log | 7/7 payload khai thác bị IPS reset; 216 kết nối bị `deny-all-log` chặn và ghi log |
| Ứng dụng web | Load Balancer TLS 1.2 + **OCI WAF** (OWASP, rate limit, access control) | Tấn công qua HTTPS bị WAF trả **403**; vượt ngưỡng tần suất trả **429** |
| Bảo vệ dữ liệu | **Vault** (key HSM AES-256), secret tự sinh, CMK cho boot volume, PV, Kubernetes secret, bucket | Secret không nằm trong Terraform state; 3 PV PostgreSQL mã hóa CMK |
| Phòng ngừa | **Security Zone** (7 policy), tắt IMDSv1, Pod Security Admission *restricted* | Tạo bucket public bị từ chối (*Security Zone Violation*); IMDSv1 trả 404 |
| Phát hiện | **Cloud Guard**, **Vulnerability Scanning**, Flow Logs, log LB/WAF/firewall | Cloud Guard: 16 problem; VSS: 51 CVE Critical, 186 High trên VM kiểm thử; 22 log ACTIVE |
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

**Kiểm chứng** (07/12/2026): cây compartment có 7 compartment con; 5 group, 1 dynamic group, 9 policy với số câu lệnh khớp bảng trên.

![Ảnh 2.1 — Cây compartment của lab](img/bc2/anh-2.1.png){width=6.3in}

![Ảnh 2.2 — Policy pol-tndat-lzp-aims-prod với điều kiện target.secret.name và principal cluster](img/bc2/anh-2.2a.png){width=6.3in}

![Ảnh 2.2 (tiếp)](img/bc2/anh-2.2b.png){width=6.3in}

![Ảnh 2.3 — Dynamic group dg-tndat-lzp-aims-prod-instances (matching rule)](img/bc2/anh-2.3.png){width=6.3in}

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

**Security list — toàn bộ rule:**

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

**DRG attachment và DRG route table:**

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

![Ảnh 2.4 — 4 NSG của vcn-lzp-aims-prod](img/bc2/anh-2.4.png){width=6.3in}

![Ảnh 2.5 — Default security list của hub bị khóa (không có rule)](img/bc2/anh-2.5.png){width=6.3in}

![Ảnh 2.6 — 3 DRG route table drgrt-lzp-hub, drgrt-lzp-spoke, drgrt-lzp-platform](img/bc2/anh-2.6.png){width=6.3in}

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

![Ảnh 2.8 — WAF policy wafp-aims-prod](img/bc2/anh-2.8.png){width=6.3in}

![Ảnh 2.9 — WAF waf-aims-prod gắn vào lb-aims-prod](img/bc2/anh-2.9.png){width=6.3in}

![Ảnh 2.10 — Gửi payload tấn công: mã 200/403/502](img/bc2/anh-2.10.png){width=6.3in}

![Ảnh 2.11 — WAF log: bản ghi action = block](img/bc2/anh-2.11.png){width=6.3in}

## 2.4. TLS trên Load Balancer

**Cấu hình.** Listener `https` cổng 443, TLS 1.2, cipher suite `oci-modern-ssl-cipher-suite-v1`. Chứng chỉ self-signed (lab). Listener `http` cổng 80 vẫn mở để demo. Đoạn Public LB → Private LB → pod là HTTP trong mạng riêng, đi qua IPS của FW-INT.

**Hạn chế và khuyến nghị.** Production cần chứng chỉ do CA tin cậy cấp và quản lý vòng đời bằng **OCI Certificates**; chuyển hướng HTTP sang HTTPS; private key của chứng chỉ self-signed hiện nằm trong Terraform state (chấp nhận được cho lab, không chấp nhận cho production).

![Ảnh 2.13 — Listener HTTPS 443 của lb-aims-prod](img/bc2/anh-2.13.png){width=6.3in}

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

![Ảnh 2.14 — Master key key-tndat-lzp-mek (HSM, AES-256)](img/bc2/anh-2.14.png){width=6.3in}

![Ảnh 2.15 — Secret aims-prod-db-password (sinh tự động, không xem nội dung)](img/bc2/anh-2.15.png){width=6.3in}

![Ảnh 2.16 — 3 block volume của PVC mã hóa bằng key-tndat-lzp-mek](img/bc2/anh-2.16a.png){width=6.3in}

![Ảnh 2.16 (tiếp)](img/bc2/anh-2.16b.png){width=6.3in}

## 2.6. Security Zones

**Dùng để làm gì.** Security Zone gắn một **recipe** (tập policy) vào compartment; mọi thao tác API vi phạm bị **từ chối ngay** (phòng ngừa), khác Cloud Guard là phát hiện sau khi đã xảy ra.

**Cấu hình lab.** Zone `sz-tndat-lzp-security` gắn vào `cmp-lzp-security` với recipe tùy biến `szr-tndat-lzp-security` (7 policy, xem bảng ở §2.11). Zone chỉ gắn vào compartment security vì compartment network của hub chứa IGW và LB public — bắt buộc phải nằm ngoài zone.

**Kiểm chứng** (07/12/2026): thử tạo bucket **public** trong `cmp-lzp-security` → bị từ chối: *Forbidden — Security Zone Violation: Object Storage buckets in a security zone can't be public.*

![Ảnh 2.17 — Security Zone sz-tndat-lzp-security](img/bc2/anh-2.17.png){width=6.3in}

![Ảnh 2.18 — Recipe szr-tndat-lzp-security (7 policy)](img/bc2/anh-2.18.png){width=6.3in}

![Ảnh 2.19 — Tạo bucket public trong cmp-lzp-security bị Security Zone từ chối](img/bc2/anh-2.19.png){width=6.3in}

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

![Ảnh 2.21 — Cloud Guard target cg-target-tndat-lzp](img/bc2/anh-2.21.png){width=6.3in}

![Ảnh 2.22 — Cloud Guard Problems](img/bc2/anh-2.22.png){width=6.3in}

![Ảnh 2.23 — Detector recipe cấu hình của Cloud Guard](img/bc2/anh-2.23.png){width=6.3in}

## 2.8. Vulnerability Scanning Service (VSS)

**Dùng để làm gì.** VSS quét **máy** (qua plugin của Oracle Cloud Agent): CVE trong gói hệ điều hành, cổng mở, đối chiếu **CIS benchmark của OS**; cũng quét container image trong OCIR.

**Cấu hình lab.** Recipe `vss-recipe-tndat-lzp` (port scan và agent scan mức STANDARD, CIS benchmark mức MEDIUM, chạy hằng ngày). Target `vss-target-tndat-lzp-aims-prod` trỏ vào `cmp-lzp-aims-prod-project`, nơi chứa 3 worker OKE. Policy `pol-tndat-lzp-vss-service` cấp quyền cho dịch vụ VSS.

**Kiểm chứng.** Recipe và target ở trạng thái ACTIVE. Kết quả quét được kiểm chứng trên một mô hình tối thiểu trong `tndat-lz-cmp` (ngày 08/12/2026): 1 VM `vm-tndat-vss-test` (Oracle Linux 8.10, image ngày 18/09/2026, không public IP, chỉ ra Oracle Services Network qua Service Gateway), recipe `vss-recipe-tndat-vss-test` (agent scan STANDARD, CIS MEDIUM, hằng ngày) và target `vss-target-tndat-vss-test`. Lượt quét agent đầu tiên chạy khoảng 1 phút sau khi tạo target (11:49:54–11:50:02).

| Mức độ (CVSS v3) | Số lỗ hổng |
|---|---|
| Critical | 51 |
| High | 186 |
| Medium | 98 |
| Low | 6 |
| None (thông tin) | 659 |
| **Tổng** | **1.000** (giới hạn số problem của một lượt quét) |

| Thành phần có lỗ hổng Critical | Số CVE | Ví dụ |
|---|---|---|
| Linux kernel | 38 | CVE-2026-53176, CVE-2026-63924, CVE-2024-58240 |
| Unbound (DNS resolver) | 4 | CVE-2026-82717 — tràn bộ nhớ heap, có thể thực thi mã từ xa |
| curl / libcurl | 4 | CVE-2026-8927, CVE-2026-18924 |
| Perl, Brotli, Java SE, libxml2, thành phần khác | 5 | CVE-2026-13221, CVE-2026-6653 |

Kiểm tra **CIS benchmark** của hệ điều hành: **đạt 8 / 18**. 10 mục không đạt chủ yếu là cấu hình SSH: chưa có banner cảnh báo (5.2.19), còn cho phép thuật toán MAC và trao đổi khóa yếu (5.2.14, 5.2.15), chưa đặt idle timeout và LoginGraceTime (5.2.16, 5.2.17), chưa tắt đăng nhập root (5.2.10), chưa tắt AllowTcpForwarding (5.2.21), MaxSessions lớn hơn 4 (5.2.23).

Agent cũng liệt kê **5 cổng đang mở** trên VM: 22/tcp (ssh), 111/tcp và 111/udp (rpcbind), 68/udp (DHCP client) và 53962/udp. Cổng 111 (rpcbind) không cần thiết cho máy này và nên tắt; các cổng này không truy cập được từ ngoài vì VM không có public IP và security list không có ingress.

**Nhận xét.** Lỗ hổng chủ yếu đến từ các gói chưa vá trong image (đa số ở kernel). Cách xử lý: cập nhật gói và khởi động lại (hoặc dùng OS Management Hub để vá theo lịch), dùng image mới nhất khi tạo node, và đặt ngưỡng xử lý theo mức độ (Critical/High trong thời hạn quy định — PCI DSS 6.3.3, 11.3.1). VSS chỉ **phát hiện**; việc vá thuộc quy trình vận hành.

![Ảnh 2.26a — Báo cáo quét của vm-tndat-vss-test: mức Critical, 1.000 vấn đề, 5 cổng mở, CIS đạt 8/18](img/bc2/anh-2.26a.png){width=6.3in}

![Ảnh 2.26b — Danh sách lỗ hổng Critical (đa số ở Linux kernel), phát hiện lúc 04:50:02 UTC ngày 08/12/2026](img/bc2/anh-2.26b.png){width=6.3in}

![Ảnh 2.26c — Kết quả CIS benchmark: các mục cấu hình SSH đạt / không đạt](img/bc2/anh-2.26c.png){width=6.3in}

![Ảnh 2.26d — Các cổng đang mở trên VM do agent phát hiện](img/bc2/anh-2.26d.png){width=6.3in}

![Ảnh 2.24 — VSS scan recipe vss-recipe-tndat-lzp](img/bc2/anh-2.24.png){width=6.3in}

![Ảnh 2.25 — VSS target vss-target-tndat-lzp-aims-prod](img/bc2/anh-2.25.png){width=6.3in}

## 2.9. Bastion

**Dùng để làm gì.** OCI Bastion cho phép quản trị vào tài nguyên private mà không cần IP public hay VPN. Mỗi **phiên** có thời hạn (tối đa 3 giờ), gắn với user OCI, ghi trong Audit; chỉ IP trong danh sách được phép mới kết nối được. Ba loại phiên: *Managed SSH*, *Port forwarding* (target cùng VCN), *Dynamic port forwarding (SOCKS5)* (mọi IP mà bastion định tuyến tới được, cần bật DNS proxy).

**Cấu hình lab.** `bastiontndatlzp` ở `sn-lzp-hub-mgmt`, chỉ cho IP quản trị /32, TTL tối đa 3 giờ, DNS proxy bật. API và worker OKE nằm ở spoke (khác VCN với Bastion) nên dùng **phiên SOCKS5**; kubectl/helm và SSH dùng chung một tunnel, đi qua FW-INT (rule `allow-bastion-k8s-api`, `allow-bastion-ssh`). Không có đường nào khác tới API hay worker.

**Kiểm chứng** (07/12/2026): kubectl qua Bastion thấy 3 node Ready; SSH qua Bastion vào worker 10.157.5.66 thành công; FW-INT ghi 366 kết nối `allow-bastion-k8s-api` tcp/6443. Một phiên đã hết hạn thì tunnel không dùng được nữa (kubectl bị từ chối) cho tới khi tạo phiên mới — đúng thiết kế phiên có thời hạn.

![Ảnh 2.27 — Bastion bastiontndatlzp (target subnet, allowlist)](img/bc2/anh-2.27.png){width=6.3in}

![Ảnh 2.28 — Phiên Bastion Dynamic port forwarding](img/bc2/anh-2.28.png){width=6.3in}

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

![Ảnh 2.30 — Cụm OKE oke-aims-prod: endpoint private, mã hóa bằng CMK, node pool](img/bc2/anh-2.30a.png){width=6.3in}

![Ảnh 2.30 (tiếp)](img/bc2/anh-2.30b.png){width=6.3in}

![Ảnh 2.30 (tiếp)](img/bc2/anh-2.30c.png){width=6.3in}

## 2.11. Logging, Audit, Events, Alarm, Budget

**Dùng để làm gì.**

- **Logging**: *Audit* (tự động, mọi lời gọi API), *Service log* (flow log, LB, WAF, firewall, bucket — phải bật cho từng tài nguyên), *Custom log* (log ứng dụng qua agent). Flow log cho biết luồng nào được chấp nhận/từ chối ở VCN.
- **Service Connector Hub**: chuyển audit sang Object Storage để lưu lâu dài (lâu hơn 365 ngày) hoặc đưa vào SIEM.
- **Events + Notifications**: bắt sự kiện thay đổi nhạy cảm và gửi thông báo.
- **Monitoring alarm**: cảnh báo theo metric. **Budget**: cảnh báo chi phí.

**Cấu hình lab** (vault, Cloud Guard, Security Zone, VSS, Bastion, Service Connector, Events, topic, alarm, budget, bucket và **22 log**):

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

Log lưu 30 ngày trong Logging; audit lưu dài hạn trong bucket `bkt-tndat-lzp-audit-archive` (private, versioning, CMK, có write log). Topic chưa có subscription email (thêm qua biến `notification_emails`).

**Kiểm chứng** (07/12/2026): 22 log ACTIVE; bucket audit có các object `.log.gz` mới (16:44–17:08 UTC); 4 Events rule ACTIVE; budget 100 USD/tháng.

![Ảnh 2.31 — Log group lg-tndat-lzp-security (22 log)](img/bc2/anh-2.31.png){width=6.3in}

![Ảnh 2.32 — Flow log flowlog-aims-prod-workers-db lọc REJECT](img/bc2/anh-2.32a.png){width=6.3in}

![Ảnh 2.32 (tiếp)](img/bc2/anh-2.32b.png){width=6.3in}

![Ảnh 2.33 — Service Connector sch-tndat-lzp-audit-to-os](img/bc2/anh-2.33.png){width=6.3in}

![Ảnh 2.34 — Bucket bkt-tndat-lzp-audit-archive (CMK, versioning, thư mục audit/)](img/bc2/anh-2.34a.png){width=6.3in}

![Ảnh 2.34 (tiếp)](img/bc2/anh-2.34b.png){width=6.3in}

![Ảnh 2.36 — Event rules và rule evt-tndat-lzp-network-changes](img/bc2/anh-2.36a.png){width=6.3in}

![Ảnh 2.36 (tiếp)](img/bc2/anh-2.36b.png){width=6.3in}

![Ảnh 2.37 — Alarm OKE node not ready và LB unhealthy backend](img/bc2/anh-2.37a.png){width=6.3in}

![Ảnh 2.37 (tiếp)](img/bc2/anh-2.37b.png){width=6.3in}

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

**Route table đưa traffic qua firewall** (đích *nfw-…* là private IP của firewall):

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

![Ảnh 2.39 — 2 Network Firewall đang Active](img/bc2/anh-2.39a.png){width=6.3in}

![Ảnh 2.39 (tiếp)](img/bc2/anh-2.39b.png){width=6.3in}

![Ảnh 2.39 (tiếp)](img/bc2/anh-2.39c.png){width=6.3in}

![Ảnh 2.40 — Security rules của policy firewall INT (rule cuối deny-all-log)](img/bc2/anh-2.40.png){width=6.3in}

![Ảnh 2.41 — Security rules của policy firewall DMZ (Inspect + IPS)](img/bc2/anh-2.41.png){width=6.3in}

![Ảnh 2.43 — Threat log firewall DMZ: chặn Log4Shell (reset-both)](img/bc2/anh-2.43.png){width=6.3in}

![Ảnh 2.44 — Từ worker OKE (qua Bastion): IP ra Internet là NAT của hub 129.203.130.249; HTTPS 443 đi được; cổng 8080 bị firewall chặn](img/bc2/anh-2.44.png){width=6.3in}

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
| T15 | VSS phát hiện lỗ hổng trên máy | Có báo cáo CVE và CIS | ✅ 51 Critical, 186 High; CIS đạt 8/18; 5 cổng mở (08/12/2026) | §2.8 |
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
| 6.3.1 | Xác định và xếp hạng lỗ hổng | VSS (CVE theo CVSS, CIS): lượt quét 08/12/2026 xếp hạng 51 Critical, 186 High; Cloud Guard | **Đạt** |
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
| 8.8 | Management of technical vulnerabilities | VSS hằng ngày (CVE + CIS); đã có báo cáo lỗ hổng (§2.8) | **Đạt** (phát hiện); quy trình vá: **Chưa** |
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

# 10. Tài liệu tham khảo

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
