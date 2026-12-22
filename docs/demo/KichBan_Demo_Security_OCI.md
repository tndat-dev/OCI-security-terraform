---
title: "Kịch bản demo — Bảo mật OCI theo luồng hoạt động (lab tndat-lz-cmp)"
---

# Kịch bản demo — Bảo mật OCI theo luồng hoạt động

**Hình thức:** demo bằng ảnh chụp console và terminal đã có trong BC1/BC2 (lab dựng 06–08/12/2026, đã xóa), cộng thêm ảnh từ các lab nhỏ ở mục 9.
**Thời lượng:** khoảng 41 phút, cộng 10 phút hỏi đáp. Nếu chỉ có 20 phút: làm mục 1, Luồng 2 và Luồng 6.
**Ý tưởng chính:** 6 luồng. Luồng 1 là nền tảng phân quyền; Luồng 2–5 đi theo **đường chạy thật** của hệ thống (người dùng vào ứng dụng, quản trị viên vào hệ thống, workload gọi ra ngoài, dữ liệu được lưu); Luồng 6 là **vòng phát hiện – phản ứng**. Ở mỗi chặng, chỉ ra dịch vụ bảo mật nào đứng ở đó, nó làm gì, và bằng chứng nó đã chặn hoặc ghi lại.

## Chuẩn bị

- Mở sẵn thư mục ảnh [docs/reports/img/](../reports/img/) và sơ đồ [docs/architecture/png/](../architecture/png/), xếp theo thứ tự trong bảng của từng luồng.
- Slide "Use Cases / Security Services" của Oracle (5 nhóm) dùng ở phần mở đầu và phần kết.
- Ứng dụng trong ảnh: **AIMS** chạy trên OKE, Public LB `141.147.178.109`. **Không mở hay gửi request tới IP này khi demo**: lab đã xóa, OCI có thể đã cấp IP cho khách hàng khác.
- Phóng to sẵn `hld-lab-5.png` vào khung *Luồng traffic lab* và các bảng route; để nguyên cả hình thì chữ quá nhỏ.
- Quy ước trong bảng: **Ảnh** là đường dẫn tới ảnh cần mở; **Nói** là lời dẫn gợi ý; **Nhấn mạnh** là điểm khán giả cần nhớ.

---

# 1. Mở đầu: 5 nhóm dịch vụ và lab (3 phút)

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 1 | Slide 5 nhóm của Oracle | OCI chia dịch vụ bảo mật thành 5 nhóm: phát hiện – khắc phục, bảo vệ dữ liệu, bảo vệ OS/workload, bảo vệ hạ tầng, quản lý danh tính – truy cập. Hôm nay không đi từng dịch vụ mà đi theo đường dữ liệu chạy trong hệ thống. | Bảo mật là nhiều lớp nối tiếp nhau trên cùng một luồng |
| 2 | [hld-lab-3.png](../architecture/png/hld-lab-3.png) | Lab là một Landing Zone hub-spoke. (1) Hub chứa 2 firewall, Public LB và các gateway; (2) spoke `platform` dùng chung; (3) spoke `aims-prod` chạy OKE và PostgreSQL. Không máy nào trong spoke có IP public. | Chỉ có **một** cửa vào từ Internet |
| 3 | [hld-lab-5.png](../architecture/png/hld-lab-5.png) | Hai firewall: **FW-DMZ** cho chiều vào từ Internet, **FW-INT** cho egress và đông–tây. Route table lái traffic vào, ra Internet và giữa các VCN qua firewall. | Hub A theo mẫu của Oracle |

**Bảng đối chiếu slide ↔ lab** (đưa lên cuối phần mở đầu hoặc cuối buổi):

| Nhóm (slide) | Dịch vụ | Trong lab | Demo ở |
|---|---|---|---|
| Detection and Remediation | Cloud Guard | ✅ target toàn LZ, 16 problem | Luồng 6 |
| | Security Zones | ✅ 7 policy | Luồng 6 (ảnh từ chối: lab A) |
| | Threat Intelligence | ✘ | Lab C (tra cứu trên console) |
| | Vulnerability Scanning | ✅ 51 Critical, 186 High | Luồng 6 |
| Data Protection | Vault Key Management | ✅ key HSM, 2 secret tự sinh | Luồng 5 |
| | Dedicated/External KMS | ✘ (trả phí) | Chỉ giới thiệu |
| | Data Safe | ✘ (DB là PostgreSQL trong cluster) | Chỉ giới thiệu |
| | Certificates | ✘ (TLS dùng chứng chỉ self-signed) | Chỉ giới thiệu |
| OS and Workload Protection | Shielded Instances | ✘ | Lab B |
| | Autonomous Linux / OS Management Hub | ✘ | Lab B |
| | Bastion | ✅ phiên SOCKS5 | Luồng 3 |
| Infrastructure Protection | OCI ZPR | ✘ (cần cấu hình cấp tenancy) | Chỉ giới thiệu |
| | Web Application Firewall | ✅ | Luồng 2 |
| | Security Lists / NSG | ✅ 11 SL, 5 NSG | Luồng 2, 4 |
| | Network Firewall | ✅ 2 firewall, IPS | Luồng 2, 4 |
| Identity and Access Management | IAM | ✅ 5 group, 9 policy | Luồng 1 |
| | MFA | ✘ (cấp tenancy) | Chỉ giới thiệu |
| | Access Governance | ✘ (trả phí) | Chỉ giới thiệu |
| | Audit | ✅ + lưu sang bucket CMK | Luồng 3, 6 |

---

# 2. Luồng 1 — Nền tảng: ai được làm gì, ở đâu (4 phút)

**Đường đi:** người dùng → group → policy gắn ở compartment → tài nguyên trong compartment.

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 1 | [hld-lab-1.png](../architecture/png/hld-lab-1.png), [anh-2.1.png](../reports/img/bc2/anh-2.1.png) | Mọi tài nguyên nằm dưới `tndat-lz-cmp`, chia theo chức năng: network, security, platform, từng project. Compartment là ranh giới phân quyền và chi phí. | Cô lập trước, phân quyền sau |
| 2 | [anh-1.10-groups.png](../reports/img/bc1/anh-1.10-groups.png) | 5 group theo vai trò: admin LZ, admin workload, network, security, auditor. | Phân tách nhiệm vụ |
| 3 | [anh-2.2a.png](../reports/img/bc2/anh-2.2a.png) | 9 policy, mỗi policy cho một vai trò hoặc một dịch vụ. OCI là *deny by default*: không có câu cho phép thì không có quyền. | Least privilege |
| 4 | [anh-2.2b.png](../reports/img/bc2/anh-2.2b.png) | Mở policy của workload, chỉ vào dòng cuối: admin `aims-prod` chỉ quản lý được secret có tên khớp `aims-prod-*`. Policy có 23 câu; các câu sau (không có trong ảnh) giới hạn cụm OKE chỉ dùng đúng một key. | Quyền có điều kiện, không cấp rộng |
| 5 | [anh-1.13d-pol-auditors.png](../reports/img/bc1/anh-1.13d-pol-auditors.png) | Auditor chỉ đọc và xem audit. | Kiểm toán độc lập |
| 6 | [anh-2.3.png](../reports/img/bc2/anh-2.3.png) | Máy cũng có danh tính: dynamic group gom các worker theo compartment và được cấp quyền đọc secret `aims-prod-*`, nên không cần lưu credential OCI trên máy. | Không có credential tĩnh |

**Hỏi đáp có thể gặp:** *MFA ở đâu?* MFA và password policy là thiết lập cấp tenancy, do quản trị tenancy quản lý; lab là tenancy dùng chung nên nằm ngoài phạm vi (BC2 §9 đã ghi là gap).

---

# 3. Luồng 2 — Người dùng truy cập ứng dụng (chiều vào) (10 phút)

**Câu chuyển:** Đã rõ ai có quyền gì. Giờ xem một người dùng ngoài Internet vào ứng dụng thì đi qua những đâu.

**Đường đi:**

```
Internet → IGW → FW-DMZ (IPS) → Public LB + WAF (TLS) → FW-INT (IPS) → DRG → Private LB → OKE ingress → pod AIMS
```

**Phần A — Đường đi bình thường**

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 1 | [hld-lab-4.png](../architecture/png/hld-lab-4.png) | Đây là đường một request đi từ trình duyệt tới pod. | Qua 2 firewall và 1 WAF trước khi tới pod |
| 2 | [anh-1.35.png](../reports/img/bc1/anh-1.35.png), [anh-1.17-rt-hub-public-lb.png](../reports/img/bc1/anh-1.17-rt-hub-public-lb.png) | Internet Gateway được gắn route table riêng `rt-lzp-hub-igw-ingress`: gói tin vừa vào hub đã bị lái sang FW-DMZ. Chiều về cũng vậy: subnet của LB trả về Internet qua 10.157.0.10 (FW-DMZ), vào spoke qua 10.157.0.74 (FW-INT). | Hai chiều đều qua firewall |
| 3 | [anh-2.41.png](../reports/img/bc2/anh-2.41.png) | FW-DMZ chỉ cho 80/443 tới Public LB, kèm IPS; mọi thứ khác rơi vào `deny-all-log`. | Cổng khác (ví dụ 22) bị drop |
| 4 | [anh-1.27a.png](../reports/img/bc1/anh-1.27a.png) | Hai load balancer: `lb-aims-prod` có IP public 141.147.178.109; LB còn lại do OKE tạo, chỉ có IP private 10.157.6.30. | Điểm vào duy nhất từ Internet |
| 5 | [anh-2.13.png](../reports/img/bc2/anh-2.13.png) | Listener HTTPS 443, TLS 1.2, cipher suite hiện đại. | Mã hóa khi truyền |
| 6 | [anh-1.27b.png](../reports/img/bc1/anh-1.27b.png), [anh-2.8.png](../reports/img/bc2/anh-2.8.png) | Trang LB có dòng *Web application firewall: waf-aims-prod*, nghĩa là WAF gắn thẳng vào LB. Policy có 2 cách chặn: `block-403` (luật OWASP và `/admin`) và `rate-429` (quá 300 request/phút/IP). | Lọc ở tầng HTTP |
| 7 | [anh-2.40.png](../reports/img/bc2/anh-2.40.png) | Sau LB, request vào spoke lại qua FW-INT: chỉ rule `allow-lb-to-app` cổng 80, có IPS. | Lớp thứ hai sau WAF |
| 8 | [anh-1.27c.png](../reports/img/bc1/anh-1.27c.png), [anh-2.30b.png](../reports/img/bc2/anh-2.30b.png) | Private LB do OKE tạo, rồi tới cụm OKE. Chỉ vào *Kubernetes API private endpoint 10.157.6.78:6443* và *public endpoint: Not assigned*. | Workload không lộ ra Internet |

**Phần B — Tấn công thử và xem ai chặn**

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 9 | [anh-2.10.png](../reports/img/bc2/anh-2.10.png) | Gửi 8 request qua HTTPS: request hợp lệ trả **200**; SQLi, XSS, LFI, RCE, scanner trả **403** (WAF chặn); **Log4Shell trả 502**. | Một payload lọt WAF |
| 10 | [anh-2.11.png](../reports/img/bc2/anh-2.11.png) | WAF log: các dòng `action: block`; dòng Log4Shell là `allow` nhưng backend trả `502, 502`. WAF cho qua, nhưng **IPS của FW-INT** đã reset kết nối phía sau LB. Threat log FW-INT lúc 14:44:48 UTC ngày 06/12 (lần thử trước, cùng rule) ghi `reset-both`, rule `allow-lb-to-app`, *Apache Log4j Remote Code Execution Vulnerability*. | Phòng thủ nhiều lớp: lớp sau bắt cái lớp trước bỏ sót |
| 11 | [anh-2.43.png](../reports/img/bc2/anh-2.43.png) | Nếu tấn công qua HTTP (không mã hóa), FW-DMZ đọc được nội dung và chặn ngay ở hub: threat log ghi `reset-both`. Tên từng kiểu tấn công nằm ở phần bị cắt của dòng log, xem bảng ở BC2 §2.12 b. | Qua HTTPS thì FW-DMZ không giải mã, WAF là lớp chính |

Số liệu để nói (BC2 §2.3, §2.12, đo 06–07/12/2026): flood 340 request → 300 × 200 và 40 × **429**; qua HTTP 7/7 payload bị FW-DMZ reset; ứng dụng vẫn trả 200 sau tấn công.

**Hỏi đáp có thể gặp:** *Vì sao cần cả WAF lẫn Network Firewall?* WAF chỉ hiểu HTTP và chỉ đứng ở LB; Network Firewall kiểm soát mọi giao thức, mọi hướng (vào, ra, đông–tây) và có IPS theo signature. Ví dụ ở bước 10 cho thấy hai lớp bù nhau.

*Chứng chỉ và cổng 80?* Lab dùng chứng chỉ self-signed và vẫn mở cổng 80 để so sánh hai lớp chặn. Production cần chứng chỉ của CA tin cậy (quản lý bằng OCI Certificates) và chuyển hướng HTTP sang HTTPS (BC2 §2.4).

---

# 4. Luồng 3 — Quản trị viên vào hệ thống (5 phút)

**Câu chuyển:** Người dùng đi cửa trước. Quản trị viên cần vào máy không có IP public thì đi đường nào?

**Đường đi:**

```
Máy quản trị (IP trong allowlist) → Bastion (phiên có thời hạn) → FW-INT → API OKE / SSH worker
```

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 1 | [anh-2.27.png](../reports/img/bc2/anh-2.27.png) | Bastion `bastiontndatlzp` nằm ở subnet mgmt của hub, chỉ nhận kết nối từ một IP quản trị /32. | Không VPN, không IP public trên máy đích |
| 2 | [anh-1.29b.png](../reports/img/bc1/anh-1.29b.png) | Mỗi phiên gắn với một user OCI, tối đa 3 giờ; hết hạn là tunnel chết. | Truy cập có thời hạn |
| 3 | [anh-2.40.png](../reports/img/bc2/anh-2.40.png) | Từ Bastion vào spoke vẫn phải qua FW-INT: chỉ `allow-bastion-k8s-api` (6443) và `allow-bastion-ssh` (22). | Bastion không phải "cửa sau" |
| 4 | [anh-1.30.png](../reports/img/bc1/anh-1.30.png) | Kết quả: kubectl thấy 3 node Ready, pod Running. FW-INT ghi 366 kết nối 6443 từ Bastion. | Mọi thao tác quản trị đều có dấu vết |
| 5 | [anh-A5.png](img/anh-A5.png) (lab A) | Mọi lời gọi API, kể cả tạo phiên Bastion, đều vào Audit: ai, lúc nào, từ IP nào, kết quả ra sao. Ví dụ ở ảnh: người dùng đổi bucket sang public, sau đó `cloudguard` đổi về private. | Truy vết được từng người, giữ 365 ngày |

---

# 5. Luồng 4 — Workload gọi ra ngoài và sang spoke khác (6 phút)

**Câu chuyển:** Hai luồng trên là chiều vào. Nếu một pod bị chiếm, nó gọi ra ngoài được tới đâu?

**Đường đi:**

```
Pod/worker ở spoke → route 0.0.0.0/0 → DRG → FW-INT (IPS) → NAT Gateway của hub → Internet
                                            └─ sang spoke khác: không có rule → deny-all-log
Gọi dịch vụ OCI (Object Storage…) → Service Gateway, không qua Internet
```

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 1 | [anh-2.6.png](../reports/img/bc2/anh-2.6.png), [anh-1.20a-drg-attach-spoke.png](../reports/img/bc1/anh-1.20a-drg-attach-spoke.png) | Spoke không có NAT hay IGW riêng; route table của DRG chỉ cho spoke đi tới hub. | Egress tập trung |
| 2 | [anh-1.34-hub-route-tables.png](../reports/img/bc1/anh-1.34-hub-route-tables.png), [anh-1.36.png](../reports/img/bc1/anh-1.36.png) | Traffic từ DRG vào hub bị lái tới FW-INT bằng `rt-lzp-hub-drg-ingress`. | |
| 3 | [anh-2.44.png](../reports/img/bc2/anh-2.44.png) | Chạy trên worker qua Bastion: IP ra Internet là **129.203.130.249**, chính là NAT của hub; HTTPS tới ghcr.io đi được (401); TCP 8080 bị chặn (timeout). | Chỉ web được ra; cổng lạ (kênh C2, đẩy dữ liệu) bị chặn |
| 4 | [anh-2.40.png](../reports/img/bc2/anh-2.40.png) | Chỉ vào rule cuối của FW-INT: `deny-all-log`. Số liệu đo (BC2 §2.12 b): 216 kết nối bị chặn có ghi log, đều do worker vừa khởi động gọi 10.96.0.1:443, vô hại. | Rule DROP tường minh mới có log; implicit deny thì không |
| 5 | [anh-2.32b.png](../reports/img/bc2/anh-2.32b.png) | Flow log của subnet worker, lọc `REJECT`: thấy từng gói bị VCN từ chối. Các dòng trong ảnh là gói từ cổng 443 bên ngoài về worker, nhiều khả năng là gói trả lời đến muộn sau khi kết nối đã đóng, không phải tấn công. | Hai nguồn log độc lập: firewall và VCN |
| 6 | [anh-2.4.png](../reports/img/bc2/anh-2.4.png), [anh-2.5.png](../reports/img/bc2/anh-2.5.png) | NSG cho từng lớp (LB, worker, API, DB); security list mặc định bị khóa trống. | Phân đoạn tới mức VNIC |

Số liệu để nói (BC2 §2.12 c): spoke → platform 10.157.1.10:22 bị chặn; TCP 22 tới github.com bị chặn; Object Storage tới được qua Service Gateway.

---

# 6. Luồng 5 — Dữ liệu được lưu và bảo vệ (4 phút)

**Câu chuyển:** Mạng đã chặn các đường. Giả sử ai đó lấy được ổ đĩa hay state thì đọc được gì?

**Đường đi của secret:** Vault tự sinh mật khẩu → bước cài đặt đọc secret → Kubernetes Secret (mã hóa bằng key của mình trong etcd) → pod đọc khi chạy. Mật khẩu DB và khóa của ứng dụng không nằm trong code, Git hay Terraform state.

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 1 | [anh-2.14.png](../reports/img/bc2/anh-2.14.png) | Master key `key-tndat-lzp-mek`: AES-256, nằm trong HSM (FIPS 140-2 Level 3). Khách hàng có thể vô hiệu, xoay vòng, xóa key. | Khóa do mình kiểm soát |
| 2 | [anh-2.15.png](../reports/img/bc2/anh-2.15.png) | Secret `aims-prod-db-password` do Vault sinh, không ai phải nhìn thấy giá trị. Trường nội dung secret trong state: rỗng. | Không lộ mật khẩu |
| 3 | [anh-2.16a.png](../reports/img/bc2/anh-2.16a.png), [anh-2.16b.png](../reports/img/bc2/anh-2.16b.png) | 3 ổ dữ liệu PostgreSQL đều mã hóa bằng key của mình. | Dữ liệu lưu trữ |
| 4 | [anh-2.30a.png](../reports/img/bc2/anh-2.30a.png), [anh-2.30c.png](../reports/img/bc2/anh-2.30c.png) | Cụm OKE mã hóa Kubernetes secret bằng key của mình (*Secrets encryption key*); node pool mã hóa boot volume bằng cùng key và bật mã hóa in-transit. | |
| 5 | [anh-2.34b.png](../reports/img/bc2/anh-2.34b.png) | Bucket lưu audit: *Private*, mã hóa bằng `key-tndat-lzp-mek`, bật versioning. | Log cũng là dữ liệu cần bảo vệ |

**Hỏi đáp có thể gặp:** *Data Safe?* Data Safe dành cho Oracle Database; DB của lab là PostgreSQL trong cluster nên không áp dụng. Khuyến nghị production: OCI Database with PostgreSQL (BC2 §9).

*Còn gì nhạy cảm trong state không?* Có: private key của chứng chỉ self-signed. Chấp nhận được cho lab, không chấp nhận cho production (BC2 §2.4).

---

# 7. Luồng 6 — Vòng phát hiện và phản ứng (7 phút)

**Câu chuyển:** Mọi lớp trên đều do con người cấu hình. Khi con người cấu hình sai thì sao?

**Đường đi:**

```
Thao tác sai cấu hình ─┬─ trong Security Zone → bị từ chối ngay (phòng ngừa)
                        └─ ngoài zone → Cloud Guard phát hiện → Problem → Responder khắc phục / Events → Notification
Máy chạy → VSS quét CVE, CIS, cổng mở
Mọi lời gọi API → Audit → Service Connector → bucket lưu dài hạn
```

| # | Ảnh | Nói | Nhấn mạnh |
|---|---|---|---|
| 1 | [anh-2.17.png](../reports/img/bc2/anh-2.17.png), [anh-2.18.png](../reports/img/bc2/anh-2.18.png) | Security Zone gắn vào compartment security, recipe 7 policy: cấm bucket public, cấm IGW, cấm LB public, cấm subnet public, bucket phải dùng key của Vault. | Chặn **trước** khi sai |
| 2 | Ảnh A1 (lab A) | Thử đổi bucket trong zone sang public → bị từ chối với lỗi *Security Zone Violation*. | Không cần chờ phát hiện |
| 3 | [anh-2.21.png](../reports/img/bc2/anh-2.21.png) | Target Cloud Guard của toàn LZ gắn 3 detector (Configuration, Activity, Threat) và 1 responder recipe. | Phát hiện **sau** khi xảy ra |
| 4 | [anh-2.22.png](../reports/img/bc2/anh-2.22.png) | Một problem thật: *Load Balancer has public IP address*, mức High. Đây là chủ đích nên cần *Dismiss* kèm lý do. Tổng cộng có 16 problem (bảng ở BC2 §2.7). | Quy trình SOC: xử lý từng problem |
| 5 | [anh-A2.png](img/anh-A2.png) → [anh-A3.png](img/anh-A3.png) → [anh-A4.png](img/anh-A4.png) → [anh-A5.png](img/anh-A5.png) (lab A) | Cùng thao tác nhưng ở ngoài Security Zone: bucket đổi sang public thành công. Ngày 22/12/2026, Cloud Guard phát hiện sau khoảng 107 phút, rồi responder tự đưa bucket về private trong khoảng 10 giây. | Phát hiện và tự khắc phục có hoạt động, nhưng trễ; dữ liệu nhạy cảm vẫn phải đặt trong Security Zone để chặn từ đầu |
| 6 | [anh-2.36a.png](../reports/img/bc2/anh-2.36a.png), [anh-2.37a.png](../reports/img/bc2/anh-2.37a.png) | 4 Events rule (đổi key, đổi IAM, đổi mạng, problem Cloud Guard) và alarm (node OKE không sẵn sàng, backend LB lỗi) gửi vào topic bảo mật. Topic của lab chưa có người đăng ký nhận; production cần gắn email hoặc hệ thống trực ca. | Sự kiện nhạy cảm được gom về một chỗ |
| 7 | [anh-2.26a.png](../reports/img/bc2/anh-2.26a.png), [anh-2.26b.png](../reports/img/bc2/anh-2.26b.png) | VSS quét một VM Oracle Linux 8.10: 51 Critical, 186 High (đa số ở kernel), 1 phút sau khi tạo target. | Biết máy nào cần vá |
| 8 | [anh-2.26c.png](../reports/img/bc2/anh-2.26c.png), [anh-2.26d.png](../reports/img/bc2/anh-2.26d.png) | CIS benchmark của OS đạt 8/18 (chủ yếu cấu hình SSH); 5 cổng đang mở, trong đó rpcbind 111 không cần thiết. | Hardening OS |
| 9 | Ảnh B1 → B2 (lab B) | Từ phát hiện sang phòng ngừa ở tầng máy: VM Shielded chỉ khởi động bằng phần mềm có chữ ký (Secure Boot), chạy Autonomous Linux; khi đăng ký OS Management Hub, Oracle tự tạo lịch cập nhật chạy hằng ngày. Đây là VM khác với VM ở bước 7. | VSS chỉ ra lỗ hổng, OS Management Hub vá theo lịch |
| 10 | [anh-2.31.png](../reports/img/bc2/anh-2.31.png), [anh-2.33.png](../reports/img/bc2/anh-2.33.png), [anh-2.34a.png](../reports/img/bc2/anh-2.34a.png) | 22 log trong một log group; audit được Service Connector đẩy sang bucket để giữ lâu hơn 365 ngày. | Bằng chứng cho kiểm toán |

---

# 8. Kết (2 phút)

- Quay lại slide 5 nhóm, chỉ từng dịch vụ đã xuất hiện trong luồng nào (bảng đối chiếu ở mục 1).
- Ba ý chốt:
  1. **Một cửa vào; mọi đường ra vào Internet và giữa các VCN đều qua firewall**: route table bắt buộc, không ai tự chọn đường khác. Ngoại lệ có chủ đích: dịch vụ OCI đi thẳng qua Service Gateway, không ra Internet.
  2. **Nhiều lớp bù nhau**: WAF bỏ sót Log4Shell thì IPS của FW-INT chặn.
  3. **Chặn trước, phát hiện sau, luôn có log**: Security Zone → Cloud Guard/VSS → Audit/log lưu dài hạn.
- Giới hạn của lab (nói thẳng): MFA, ZPR là cấp tenancy; Dedicated KMS, Access Governance trả phí; Data Safe không áp dụng cho PostgreSQL.

---

# 9. Các lab nhỏ bổ sung và hướng dẫn chụp ảnh

Mã Terraform: [terraform/stacks/demo-labs/](../../terraform/stacks/demo-labs/main.tf). Mọi thứ nằm trong compartment `tndat-lz-cmp`, region Tokyo. Lưu ảnh vào `docs/demo/img/` theo tên ở cột cuối.

| Lab | Dựng gì | Chi phí |
|---|---|---|
| **A. Phát hiện – phản ứng** | `cmp-demo-sz` (có Security Zone) và `cmp-demo-cg` (ngoài zone), mỗi nơi một bucket rỗng; Cloud Guard target có responder tự chạy; Events rule → topic | Miễn phí |
| **B. OS và workload** | `cmp-demo-os`: 1 VM Autonomous Linux 8, Shielded, không IP public, đăng ký OS Management Hub | 1 OCPU / 8 GB, tính tiền theo giờ khi còn chạy |
| **C. Threat Intelligence** | Không dựng gì, chỉ tra cứu trên console | Miễn phí |

## Lab A

| Ảnh | Vào đâu trên console | Làm gì | Phải thấy | Tên file |
|---|---|---|---|---|
| **A1** | Storage → Buckets → compartment `cmp-demo-sz` → `bkt-tndat-demo-in-zone` | Đổi visibility sang **Public** rồi lưu | Lỗi *Security Zone Violation: Object Storage buckets in a security zone can't be public* | `anh-A1.png` |
| **A2** | Compartment `cmp-demo-cg` → `bkt-tndat-demo-misconfig` | Đổi visibility sang **Public**, chụp ngay | Visibility: *Public* | `anh-A2.png` |
| **A3** | Identity & Security → Cloud Guard → Problems, compartment `cmp-demo-cg` | Mở problem *Bucket is public* | Risk level *Critical*, đúng tên bucket | `anh-A3.png` |
| **A4** | Trong chính problem đó → tab **Responder activity**; sau đó mở lại bucket | Chụp tab Responder activity | *Make Bucket Private* đã chạy thành công; bucket trở lại *Private* | `anh-A4.png` |
| **A5** | Observability & Management → Logging → Audit, compartment `cmp-demo-cg` | Lọc theo `UpdateBucket` | Người dùng đổi sang public, sau đó `cloudguard` đổi về private (che tên người dùng) | `anh-A5.png` |

Bucket rỗng nên không lộ dữ liệu khi public. Thử bằng dòng lệnh ngày 22/12/2026, A1 trả về HTTP 403 với đúng thông báo trên và bucket vẫn private.

**Kết quả Cloud Guard ngày 22/12/2026: đạt, nhưng chậm.** Bucket public lúc 12:52:46; problem *Bucket is public* xuất hiện lúc 14:39:36 (khoảng 107 phút); `cloudguard` đưa bucket về private lúc 14:39:46. Nếu chạy trực tiếp, không chờ kịp trong buổi demo nên phải dùng ảnh chụp sẵn. Chi tiết ở BC2 §2.7.

## Lab B

| Ảnh | Vào đâu trên console | Phải thấy | Tên file |
|---|---|---|---|
| **B1** | Compute → Instances → compartment `cmp-demo-os` → `vm-tndat-demo-os` → Details | *Shielded instance*: Secure Boot, Measured Boot, TPM đều bật; không có IP public | `anh-B1.png` |
| **B2** | OS Management Hub → Instances → `vm-tndat-demo-os` | Trạng thái của máy, profile Autonomous Linux 8 và job *Restricted Scheduled Job for Autonomous Linux instance* lặp hằng ngày | `anh-B2.png` |

Đã kiểm chứng ngày 22/12/2026: VM xuất hiện trong OS Management Hub khoảng 2 phút sau khi tạo; lịch cập nhật kế tiếp là 04:20 UTC ngày 23/12. Lần kiểm kê đầu tiên: **188 bản cập nhật** (132 bảo mật, 55 sửa lỗi, 1 khác); ngay sau đó máy tự chạy lượt vá đầu tiên, cập nhật 107 gói; kernel lúc khởi động 5.15.0-326 nhưng *effective kernel* đã là 5.15.0-327 nhờ Ksplice, không cần khởi động lại. Ảnh: [anh-B3.png](img/anh-B3.png).

## Lab C

Identity & Security → Threat Intelligence: trang *Threat indicator database* ([anh-C1.png](img/anh-C1.png)). Trang này có thông báo giao diện Console thuộc diện ngừng hỗ trợ từ tháng 12/2025, CLI/SDK/API vẫn dùng được. Lời dẫn: đây là nguồn dữ liệu về IP và domain độc hại mà Cloud Guard dùng để nhận ra truy cập đáng ngờ.

## Không làm

**Certificates**: cần Vault và key HSM, mà Vault phải chờ ít nhất 7 ngày mới xóa được, trong thời gian đó không xóa được compartment. **ZPR** và **MFA**: thiết lập cấp tenancy dùng chung. **Dedicated KMS**, **Access Governance**: trả phí. **Data Safe**: lab không có Oracle Database.

## Trước khi trình chiếu

Xem lại từng ảnh Console và che thông tin cá nhân (tên, email, địa chỉ IP) trước khi chiếu.

---

# Phụ lục — Danh sách ảnh theo luồng

| Luồng | Ảnh |
|---|---|
| Mở đầu | hld-lab-3, hld-lab-5 |
| 1. IAM | hld-lab-1, 2.1, 1.10, 2.2a, 2.2b, 1.13d, 2.3 |
| 2. Chiều vào | hld-lab-4, 1.35, 1.17, 2.41, 1.27a, 2.13, 1.27b, 2.8, 2.40, 1.27c, 2.30b, 2.10, 2.11, 2.43 |
| 3. Quản trị | 2.27, 1.29b, 2.40, 1.30, A5 |
| 4. Egress, đông–tây | 2.6, 1.20a, 1.34, 1.36, 2.44, 2.40, 2.32b, 2.4, 2.5 |
| 5. Dữ liệu | 2.14, 2.15, 2.16a, 2.16b, 2.30a, 2.30c, 2.34b |
| 6. Phát hiện – phản ứng | 2.17, 2.18, A1, 2.21, 2.22, A2, 2.36a, 2.37a, 2.26a–d, B1, B2, 2.31, 2.33, 2.34a |

Không dùng ảnh 1.39 (chỉ là trang cấu hình log, không có bản ghi) và 2.19: chú thích ghi là lỗi Security Zone nhưng ảnh thực chất là trang chi tiết bucket audit. Thay bằng A1.
