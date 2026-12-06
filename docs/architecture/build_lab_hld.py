"""Sinh HLD_LZ_OCI_tndat_LAB.drawio TỪ MẪU HLD_LZ_OCI_LPBank_PROD.drawio (không tự vẽ).

Mỗi trang lab = bản sao trang mẫu LPBank cùng số, chỉ sửa theo hld_kit (đổi chữ, xóa phần
lab không có, làm mờ phần chưa triển khai, clone hình có sẵn). Giá trị (CIDR, IP, route)
lấy từ tài nguyên thật (scripts/out/lz-core-outputs.json, OCI CLI ngày 2026-12-06).

  python3 docs/architecture/build_lab_hld.py
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from hld_kit import Page, plain, write  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
TPL = os.path.join(ROOT, "HLD_LZ_OCI_LPBank_PROD.drawio")
OUT = os.path.join(ROOT, "HLD_LZ_OCI_tndat_LAB.drawio")

tf = os.path.join(ROOT, "terraform", "stacks", "app-aims", "private-lb.auto.tfvars.json")
PLB = json.load(open(tf))["private_lb_ip"] if os.path.exists(tf) else "<private LB>"
FW_DMZ, FW_INT, PUB_LB = "10.157.0.10", "10.157.0.74", "141.147.178.109"

# Đổi tên chung (mẫu LPBank -> lab). Thứ tự: chuỗi dài trước.
NAMES = [
    ("cmp-lzp-nhub-prod-network", "cmp-lzp-aims-prod-network"),
    ("cmp-lzp-nhub-prod-project", "cmp-lzp-aims-prod-project"),
    ("cmp-lzp-nhub-prod", "cmp-lzp-aims-prod"),
    ("cmp-lzp-nhub", "cmp-lzp-aims"),
    ("vcn-lzp-nhub-spoke-01", "vcn-lzp-aims-prod"),
    ("VCN-NHUB-ATTACHMENT", "VCN-AIMS-PROD-ATTACHMENT"),
    ("sn-lzp-app-workers-db", "sn-lzp-aims-prod-workers-db"),
    ("sn-lzp-app-lb", "sn-lzp-aims-prod-app-lb"),
    ("sn-lzp-app-oke-api", "sn-lzp-aims-prod-oke-api"),
    ("sn-lzp-app-data-svc", "sn-lzp-aims-prod-data-svc"),
    ("cmp-landingzone-prod", "tndat-lz-cmp"),
    ("IP FW-INT", f"FW-INT {FW_INT}"),
    ("IP FW-DMZ", f"FW-DMZ {FW_DMZ}"),
]


def routing():
    p = Page(TPL, "8.", "8. Routing (PROD)")
    # 1) Bỏ phần on-prem / FastConnect / IPSec (lab không có kết nối on-prem)
    gone = p.in_box(-500, 380, 895, 1250)
    gone += [p.get(i) for i in ("prod-295", "prod-296", "prod-313", "prod-314",  # DRG_RT_FC_VC, import distribution
                                "LSYIeSMeb5tLriwDwGL_-453", "prod-27")]  # DRG_RT_IPSEC
    p.delete(gone)
    # đường FastConnect/IPSec (edge tự do, có điểm nằm bên trái vùng OCI) + chú thích IPSec
    p.delete(p.edges_with_point(lambda x, y: x < 300)
             + [p.get("prod-336"), p.get("prod-343")])
    # 2) Bỏ các dòng route tới on-prem trong mọi bảng
    for t in [c.get("id") for c in p.cells() if "shape=table" in (p.a(c, "style") or "")]:
        rows = p.rows(t)
        if len(rows) < 2:
            continue
        keep = [p.row_text(r) for r in rows[1:] if not any(x.startswith(("10.16x", "10.18x")) for x in p.row_text(r))]
        if len(keep) != len(rows) - 1:
            p.set_rows(t, keep)
    # 3) Tên + giá trị thật
    p.replace(NAMES)
    p.replace([("DRG-P", "DRG-P (drg-lzp-hub)")], ids={"fO15edHLzRKZmTSz3eK7-76"})
    title_map = {
        "LSYIeSMeb5tLriwDwGL_-385": "DRG_RT_HUB = drgrt-lzp-hub",
        "LSYIeSMeb5tLriwDwGL_-72": "DRG_RT_SPOKE = drgrt-lzp-spoke",
        "prod-283": "DRG_RT_PLATFORM = drgrt-lzp-platform",
        "LSYIeSMeb5tLriwDwGL_-350": "VCN_RT_HUB_INGRESS = rt-lzp-hub-drg-ingress",
        "LSYIeSMeb5tLriwDwGL_-161": "VCN_RT_HUB_DMZ = rt-lzp-hub-fw-dmz",
        "LSYIeSMeb5tLriwDwGL_-174": "VCN_RT_HUB_LB = rt-lzp-hub-public-lb",
        "LSYIeSMeb5tLriwDwGL_-222": "VCN_RT_HUB_INTERNAL = rt-lzp-hub-fw-int",
        "LSYIeSMeb5tLriwDwGL_-257": "VCN_RT_HUB_MGMT = rt-lzp-hub-mgmt",
        "LSYIeSMeb5tLriwDwGL_-299": "VCN_RT_HUB_IGW = rt-lzp-hub-igw-ingress",
        "LSYIeSMeb5tLriwDwGL_-312": "VCN_RT_HUB_NATGW = rt-lzp-hub-natgw-ingress",
        "LSYIeSMeb5tLriwDwGL_-52": "VCN_RT_AIMS_PROD = rt-lzp-aims-prod-private",
        "LSYIeSMeb5tLriwDwGL_-124": "VCN_RT_PLATFORM = rt-lzp-platform",
    }
    for cid, name in title_map.items():
        v = p.get(cid).get("value") or ""
        sub = v[v.find("<span"):] if "<span" in v else ""
        sub = sub.replace("vcn-lzp-nhub-spoke-01", "vcn-lzp-aims-prod").replace("4 IPSec", "")
        p.set(cid, f"<b>{name}</b> {sub}")
    p.set("prod-346", "<b>OCI LZ tndat LAB (theo HLD LPBank) – PRODUCTION – ROUTING (Hub A)</b><br>"
          f"<span style=\"font-size:13px\">OCI: 10.157.0.0/16 | ap-tokyo-1 | FW-DMZ {FW_DMZ}, FW-INT {FW_INT} | "
          "Không có on-prem (FastConnect/IPSec của HLD bỏ khỏi lab) | Route đối chiếu OCI CLI 2026-12-06</span>")
    p.set("prod-347", "<b style=\"font-size:14px\">LUỒNG TRAFFIC LAB (Hub A)</b><ul>"
          f"<li><b>Internet → AIMS</b>: IGW → OCI-FW-DMZ (IPS) → WAF + Public LB {PUB_LB} → OCI-FW-Internal → DRG → "
          f"Private LB {PLB} (sn-lzp-aims-prod-app-lb) → ingress-nginx → pod trên worker OKE</li>"
          "<li><b>Spoke / Platform / Hub → Internet</b>: qua OCI-FW-Internal → NAT Gateway của hub (spoke không có NAT riêng); FW chỉ cho 80/443</li>"
          "<li><b>Quản trị</b>: OCI Bastion (sn-lzp-hub-mgmt, phiên SOCKS5) → OCI-FW-Internal → API OKE :6443 / worker :22</li>"
          "<li><b>Spoke ↔ Platform, Spoke ↔ Spoke (East-West)</b>: qua OCI-FW-Internal, không có rule cho phép → <b>deny-all-log</b> (DROP + log)</li>"
          "<li><b>Workload → Oracle Services (OSN)</b>: Service Gateway của từng VCN (Vault, OCIR, Object Storage, OKE)</li></ul>"
          "<b style=\"font-size:14px\">KHÁC VỚI HLD LPBANK</b><ul>"
          "<li>Không có On-prem DC1/DC2, FastConnect, IPSec, DRG_RT_IPSEC, DRG_RT_FC_VC, import route distribution</li>"
          "<li>Spoke là vcn-lzp-aims-prod (OE aims) thay cho vcn-lzp-nhub-spoke-01; 4 subnet giữ đúng dải của HLD</li></ul>")
    return p


HUB_SN = {  # id nhãn subnet hub (trang 5 & 7 dùng chung id) -> nhãn lab
    "33CbLR2CNnvrvoLBtuRr-1": "sn-lzp-hub-fw-dmz .0/27",
    "33CbLR2CNnvrvoLBtuRr-11": "sn-lzp-hub-public-lb .32/27",
    "33CbLR2CNnvrvoLBtuRr-22": "sn-lzp-hub-fw-int .64/28",
    "33CbLR2CNnvrvoLBtuRr-34": "sn-lzp-hub-mgmt .96/27",
    "33CbLR2CNnvrvoLBtuRr-42": "sn-lzp-hub-monitoring .128/27",
    "33CbLR2CNnvrvoLBtuRr-43": "sn-lzp-hub-dns .80/28",
}


def net_common(p, spoke_ids, title=None):
    """Phần chung trang 5/7: hub, platform, spoke theo tên lab."""
    for cid, t in HUB_SN.items():
        p.relabel(cid, t)
    p.relabel("fZTtGvxyc0FovGh_gqTy-162", "vcn-lzp-hub 10.157.0.0/24")
    p.relabel("fZTtGvxyc0FovGh_gqTy-147", "vcn-lzp-platform 10.157.1.0/24")
    p.relabel("fZTtGvxyc0FovGh_gqTy-199", "drg-lzp-hub")
    p.relabel("fZTtGvxyc0FovGh_gqTy-55", "cmp-lzp-security")
    p.relabel("fZTtGvxyc0FovGh_gqTy-56", "cmp-lzp-platform")
    p.relabel("33CbLR2CNnvrvoLBtuRr-10", "FW-DMZ " + FW_DMZ)
    p.relabel("33CbLR2CNnvrvoLBtuRr-31", "FW-INT " + FW_INT)
    p.relabel("33CbLR2CNnvrvoLBtuRr-17", "LB+WAF " + PUB_LB)
    vcn, lb, app, db, infra = spoke_ids
    p.relabel(vcn, "vcn-lzp-aims-prod 10.157.4.0/22")
    p.relabel(lb, "sn-lzp-aims-prod-app-lb 10.157.6.0/26")
    p.relabel(app, "sn-lzp-aims-prod-workers-db 10.157.4.0/23")
    p.relabel(db, "sn-lzp-aims-prod-data-svc 10.157.6.128/26")
    p.relabel(infra, "sn-lzp-aims-prod-oke-api 10.157.6.64/28")
    p.replace(NAMES)


def net_overview():
    p = Page(TPL, "5.", "5. NET - OVERVIEW")
    # Bỏ on-prem + đối tác kết nối, bỏ LZ nonprod (lab chỉ có môi trường prod)
    p.delete(p.in_box(600, 400, 1225, 1200) + p.in_box(1380, 1100, 2400, 2070))
    p.delete(p.edges_with_point(lambda x, y: x < 1225))
    p.resize("fZTtGvxyc0FovGh_gqTy-17", h=930)   # OCI Region
    p.resize("fZTtGvxyc0FovGh_gqTy-18", h=870)   # Tenancy
    net_common(p, ("fZTtGvxyc0FovGh_gqTy-90", "fZTtGvxyc0FovGh_gqTy-103", "fZTtGvxyc0FovGh_gqTy-104",
                   "fZTtGvxyc0FovGh_gqTy-105", "fZTtGvxyc0FovGh_gqTy-106"))
    p.relabel("fZTtGvxyc0FovGh_gqTy-17", "OCI Region ap-tokyo-1")
    p.relabel("fZTtGvxyc0FovGh_gqTy-18", "OCI Tenancy (dùng chung) – compartment gốc mb-home-cmp")
    # Mẫu có nhưng lab chưa triển khai: làm mờ
    p.fade(["fZTtGvxyc0FovGh_gqTy-45", "fZTtGvxyc0FovGh_gqTy-51", "fZTtGvxyc0FovGh_gqTy-63"]
           + [f"fZTtGvxyc0FovGh_gqTy-{i}" for i in range(91, 103)])
    p.relabel("fZTtGvxyc0FovGh_gqTy-51", "OTHER ENVIRONMENTS FOLLOW THE SAME STRUCTURE (lab: chưa triển khai)")
    return p


J = "6JcRtfwF9sJUAw3A9fIT-"  # tiền tố id trang 7 của mẫu
NODES = [("10.157.5.66", "FD-1"), ("10.157.5.73", "FD-2"), ("10.157.4.34", "FD-3")]  # kubectl 2026-12-06


def net_project():
    p = Page(TPL, "7.", "7. NET - PROJECT (AIMS on OKE)")
    # Mẫu: nửa trên = prod (trùng trang 5), nửa dưới = chi tiết project. Lab giữ nửa dưới,
    # đổi thành prod của lab; bỏ on-prem.
    p.delete(p.in_box(1380, 290, 2400, 1105) + p.in_box(600, 400, 1225, 1200))
    p.delete(p.edges_with_point(lambda x, y: x < 1225))
    dy = -810
    p.move(p.in_box(1225, 1105, 2400, 2100), 0, dy)
    p.resize(J + "12", h=1070)  # OCI Region
    p.resize(J + "13", h=1010)  # Tenancy
    p.replace([("Notification Hub Project", "AIMS on OKE – tndat LAB")], ids={"WpPDHuljpaXyheuFIfrL-277"})
    # đổi tên khối (nonprod của mẫu -> prod của lab)
    for cid, t in {"23": "tndat-lz-cmp", "24": "cmp-lzp-network", "106": "cmp-lzp-aims",
                   "258": "cmp-lzp-aims-prod", "259": "cmp-lzp-aims-prod-network",
                   "260": "cmp-lzp-aims-prod-project",
                   "261": "oke-aims-prod (OKE BASIC v1.36.4, flannel, secret etcd mã hóa CMK)",
                   "39": "vcn-lzp-hub 10.157.0.0/24", "38": "drg-lzp-hub", "169": "vcn-lzp-platform 10.157.1.0/24",
                   "167": "cmp-lzp-security", "168": "cmp-lzp-platform",
                   "170": "sn-lzp-hub-fw-dmz .0/27", "180": "sn-lzp-hub-public-lb .32/27", "189": "sn-lzp-hub-fw-int .64/28",
                   "201": "sn-lzp-hub-mgmt .96/27", "209": "sn-lzp-hub-monitoring .128/27", "210": "sn-lzp-hub-dns .80/28",
                   "179": "FW-DMZ " + FW_DMZ, "190": "FW-INT " + FW_INT, "188": "LB+WAF " + PUB_LB,
                   "262": "vcn-lzp-aims-prod 10.157.4.0/22",
                   "263": "sn-lzp-aims-prod-app-lb 10.157.6.0/26 · Private LB " + PLB + " (ingress-nginx)", "264": "sn-lzp-aims-prod-workers-db 10.157.4.0/23",
                   "265": "sn-lzp-aims-prod-data-svc 10.157.6.128/26", "266": "sn-lzp-aims-prod-oke-api 10.157.6.64/28",
                   "326": "Private LB",
                   "341": "OKE API endpoint private :6443",
                   "521": "WAF"}.items():
        p.relabel(J + cid, t)
    # worker node: nhãn = IP + fault domain thật
    for wid, (ip, fd) in zip(("342", "385", "425"), NODES):
        lbl = [k for k in p.descendants(J + wid) if plain(p.text(k)) == "Worker Node"][0]
        p.relabel(lbl.get("id"), f"{ip} {fd}")
    p.move([J + "321", J + "326"], 0, 30)  # icon LB tránh đè nhãn subnet
    # OKE (Container Engine) chuyển sang hàng oke-api
    p.move([J + "329", J + "341"], -10, 220)
    # Hàng dịch vụ dữ liệu của mẫu (Redis, Streaming, MongoDB/ADB) + OpenSearch: lab không dùng
    p.delete([J + i for i in ("465", "481", "482", "486", "487", "492", "536", "567", "568", "573")])
    p.place(J + "493", x=1960, y=1585 + dy, w=280, h=30)
    p.relabel(J + "493", "dự phòng: OCI Database PostgreSQL / Cache (chưa dùng)")
    p.style(J + "493", fontSize=9, fontStyle=2)
    # Pod chạy trên worker: dùng lại ô chữ của mẫu
    t = p.clone(J + "493", value="<b>Pod</b>: AIMS 11 service ×2 · PostgreSQL CNPG ×3 (PV CMK) · ingress-nginx ×2")
    p.place(t, x=2165, y=1475 + dy, w=120, h=60)
    p.style(t, fontSize=8, fontStyle=0, align="left")
    # Có trong mẫu nhưng lab không dùng: API Gateway, OCIR (image kéo từ GHCR, pin digest)
    p.fade([J + "522", J + "535", J + "494", J + "505"])
    p.replace(NAMES)
    return p


R = "rUB773LGMIGhwOCPRL0t-"  # tiền tố id trang 2 của mẫu


def compartments():
    p = Page(TPL, "2.", "2. COMPARTMENT (L5)")
    # Bỏ LZ nonprod và các ô CSPs/On-Prem (lab chỉ có 1 LZ prod, không có on-prem)
    p.delete(p.in_box(200, 985, 1090, 1290) + [p.get(R + "201"), p.get(R + "54")])
    p.resize(R + "0", h=830)   # OCI Region
    p.resize(R + "1", h=770)   # Tenancy
    for cid, t in {R + "1": "OCI Tenancy (dùng chung) – compartment gốc mb-home-cmp",
                   R + "0": "OCI Region ap-tokyo-1"}.items():
        p.relabel(cid, t)
    p.replace(NAMES)
    # Mẫu có nhưng lab chưa tạo: làm mờ (giữ để thấy chỗ mở rộng)
    p.fade([R + "18", "xCtOGqctIWbm5SrDwNmN-0", R + "47", R + "48", R + "6", R + "7", R + "200",
            "TniiFxQZ0mEp-pyHGBmq-19", "TniiFxQZ0mEp-pyHGBmq-20"] + p.in_box(387, 779, 1062, 892))
    # Ghi tài nguyên chính trong từng compartment: dùng lại ô chữ "SAME OE STRUCTURE" của mẫu
    notes = {
        (228, 432, 120, 110): "vcn-lzp-hub · drg-lzp-hub · nfw-lzp-hub-dmz/int · NFW policy",
        (228, 585, 120, 90): "Vault + MEK (HSM) · Cloud Guard · Security Zone · Bastion · Log group · VSS · SCH",
        (228, 715, 120, 60): "vcn-lzp-platform (dự phòng)",
        (418, 500, 280, 100): "vcn-lzp-aims-prod · 4 subnet (workers-db, app-lb, oke-api, data-svc) · 4 NSG · SGW",
        (758, 668, 215, 80): "oke-aims-prod + node pool 3 × E4.Flex · lb-aims-prod (public, WAF) · Private LB (OKE tạo) · alarm",
    }
    for (x, y, w, h), t in notes.items():
        c = p.clone("TniiFxQZ0mEp-pyHGBmq-20", value=t)
        p.place(c, x=x, y=y, w=w, h=h)
        p.style(c, fontSize=9, fontStyle=0, align="left", verticalAlign="top", whiteSpace="wrap", opacity=100, textOpacity=100)
    return p


Z = "ZPmxoQpL2wV8TIZpWj_D-"


def sec_iam():
    p = Page(TPL, "3.", "3. SEC - IAM")
    p.replace([("MULTI-OE BLUEPRINT", "tndat LAB (theo HLD LPBank)")])
    p.delete(p.find("BACK TO INDEX"))
    # Hàng group lab KHÔNG tạo (y của hàng trong mẫu) -> làm mờ cả hàng + đường nối
    fade_rows = [(205, 300), (300, 388), (388, 472), (556, 642), (642, 735), (1012, 1102), (1102, 1192),
                 (1282, 1372), (1372, 1462), (1462, 1570), (1570, 1660), (1660, 1750), (1750, 1840)]
    gone = []
    for y0, y1 in fade_rows:
        gone += p.in_box(900, y0, 1535, y1) + p.in_band(900, 1535, y0, y1)
        gone += p.edges_with_point(lambda x, y, y0=y0, y1=y1: 1500 <= x <= 1600 and y0 < y < y1)
    gone_ids = {c.get("id") for c in gone}
    gone += [c for c in p.top() if p.a(c, "edge") and (p.a(c, "source") in gone_ids or p.a(c, "target") in gone_ids)]
    gone += p.in_box(1930, 1320, 2090, 1440) + p.in_box(2130, 980, 2300, 1100)  # OE Identity Domain, IdP/Directory
    for cid in ("ZPmxoQpL2wV8TIZpWj_D-184", "ZPmxoQpL2wV8TIZpWj_D-164", "ZPmxoQpL2wV8TIZpWj_D-8"):
        gone.append(p.get(cid))  # WE SECURITY, LAYER, cột Identity Provider
    gone += p.find("WE PLATFORMS") + p.find("PLATFORM (N)", exact=True)
    p.fade(gone)
    # 5 group của lab (tên thật + phạm vi policy thật)
    groups = {
        "8C5lFMTyV_pT6cFzoyiL-29": ("grp-tndat-lzp-auditors", "8C5lFMTyV_pT6cFzoyiL-80",
            "Lab: read all-resources + read audit-events trong tndat-lz-cmp (pol-tndat-lzp-auditors)"),
        Z + "147": ("grp-tndat-lzp-admins", Z + "134",
            "Lab: manage all-resources trong tndat-lz-cmp (pol-tndat-lzp-admins) – không có quyền tenancy"),
        Z + "38": ("grp-tndat-lzp-network-admins", Z + "39",
            "Lab: manage virtual-network-family, load-balancers, network-firewall-family ở cmp-lzp-network; "
            "virtual-network-family ở cmp-lzp-platform, cmp-lzp-aims-prod-network"),
        Z + "53": ("grp-tndat-lzp-security-admins", Z + "54",
            "Lab: manage all-resources ở cmp-lzp-security; cloud-guard, vss, events, read audit-events trong LZ"),
        Z + "83": ("grp-tndat-lzp-aims-prod-admins", Z + "84",
            "Lab: quản trị cmp-lzp-aims-prod-project (OKE, LB, volume), use subnets; secret aims-prod-*. "
            "Dynamic group dg-tndat-lzp-aims-prod-instances + cluster/nodepool principal (KMS)"),
    }
    for name_id, (name, desc_id, desc) in groups.items():
        p.relabel(name_id, name)
        p.resize(name_id, w=90)
        p.set(desc_id, f"<ul><li>{desc}</li></ul>")
        p.style(desc_id, align="left", whiteSpace="wrap", html=1)
        g = p.geo(p.get(desc_id))
        p.place(desc_id, w=1525 - g[0])
    for cid, t in {Z + "10": "root compartment → mb-home-cmp", Z + "149": "tndat-lz-cmp (L1)",
                   Z + "165": "cmp-lzp-network", Z + "166": "cmp-lzp-security", Z + "167": "cmp-lzp-platform",
                   "CYLsz-DSob8Z-31yEl5F-1": "cmp-lzp-aims (OE)", Z + "159": "cmp-lzp-aims-prod (WE)",
                   Z + "160": "cmp-lzp-aims-prod-network", "CYLsz-DSob8Z-31yEl5F-2": "PROJECTS",
                   Z + "161": "cmp-lzp-aims-prod-project", Z + "123": "Default Identity Domain (lab dùng)"}.items():
        p.relabel(cid, t)
    return p


def main():
    pages = [compartments(), sec_iam(), net_overview(), net_project(), routing()]
    write(pages, OUT)
    print("Wrote", OUT, [p.d.get("name") for p in pages])


if __name__ == "__main__":
    main()
