#!/usr/bin/env python3
"""Sinh các bảng thống kê (markdown) cho báo cáo từ scripts/out/inventory.json.

    ./scripts/50-inventory.py                 # lấy dữ liệu thật (chỉ đọc)
    python3 docs/reports/gen_inventory_md.py  # -> docs/reports/build/inv/<khối>.md

Mỗi khối được build_reports.sh chèn vào chỗ đánh dấu <!-- INV:<khối> --> trong báo cáo.
OCID được thay bằng tên tài nguyên; không in OCID ra báo cáo.
"""
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
INV = json.load(open(os.path.join(REPO, "scripts", "out", "inventory.json"), encoding="utf-8"))
OUT = os.path.join(HERE, "build", "inv")

WAF_CAP = {"9420000": "SQL injection (collaborative)", "9410000": "XSS (collaborative)",
           "9300000": "Local file inclusion (collaborative)", "9320000": "Unix RCE (collaborative)",
           "942100": "SQLi libinjection", "942130": "SQLi tautology", "932100": "Unix command injection",
           "932105": "Unix command injection", "913100": "User-Agent của công cụ quét",
           "202555182": "React/Next RSC (CVE-2025-55182)"}
PROTO = {"all": "Tất cả", "1": "ICMP", "6": "TCP", "17": "UDP", "58": "ICMPv6"}

# ---------------------------------------------------------------- tên theo OCID
NAME = {}
for k in ("compartments", "vcns", "subnets", "route_tables", "security_lists", "nsgs", "igws", "natgws",
          "sgws", "drgs", "drg_attachments", "firewalls", "fw_policies", "vaults", "secrets", "bastions",
          "log_groups", "logs", "connectors", "topics", "alarms", "lbs", "wafs", "waf_policies", "clusters",
          "node_pools", "buckets", "keys", "drg_route_tables", "instances", "volumes", "cg_targets",
          "security_zones", "sz_recipes"):
    for x in INV.get(k, []):
        if isinstance(x, dict) and x.get("id"):
            NAME[x["id"]] = x.get("display-name") or x.get("name") or x["id"]
for t in INV.get("topics", []):
    NAME[t.get("topic-id", "")] = t.get("name")
for e, d in INV.get("private_ips", {}).items():
    if isinstance(d, dict):
        NAME[e] = f"Private IP {d.get('ip-address')}"
FW_BY_IP = {f.get("ipv4-address"): f["display-name"] for f in INV["firewalls"]}
for e, d in INV.get("private_ips", {}).items():
    if isinstance(d, dict) and d.get("ip-address") in FW_BY_IP:
        NAME[e] = f"{FW_BY_IP[d['ip-address']]} ({d['ip-address']})"
SG_KIND = {}
for k, lab in (("igws", "Internet Gateway"), ("natgws", "NAT Gateway"), ("sgws", "Service Gateway"), ("drgs", "DRG")):
    for x in INV[k]:
        SG_KIND[x["id"]] = lab


def n(i):
    return NAME.get(i, "—") if i else "—"


def deocid(s):
    """Thay OCID trong câu policy/điều kiện bằng tên tài nguyên."""
    return re.sub(r"ocid1\.[a-z0-9]+\.oc1\.[a-z0-9-]*\.[a-z0-9]+",
                  lambda m: f"<{NAME.get(m.group(0), 'ocid')}>", s or "")


def esc(s):
    s = re.sub(r"\b171\.241\.\d+\.\d+", "<admin-ip>", str(s)) if s not in (None, "") else s
    return str(s if s not in (None, "") else "—").replace("|", "\\|").replace("\n", " ")


def table(head, rows):
    """Pipe table; số dấu '-' theo độ dài nội dung => pandoc chia độ rộng cột theo tỷ lệ đó."""
    cells = [[esc(c) for c in r] for r in rows]
    w = []
    for j, h in enumerate(head):
        lens = sorted(len(r[j]) for r in cells if j < len(r)) or [0]
        typ = lens[int(len(lens) * 0.9) - 1] if len(lens) > 1 else lens[0]   # phân vị 90%
        tok = max([len(t) for r in cells if j < len(r) for t in r[j].split()] + [len(t) for t in h.split()] + [0])
        w.append(max(3, min(60, max(typ, tok, len(h) // 2))))
    out = ["| " + " | ".join(head) + " |", "|" + "|".join("-" * x for x in w) + "|"]
    out += ["| " + " | ".join(r) + " |" for r in cells]
    return "\n".join(out) + "\n"


def osn(dest, dtype):
    if dtype == "SERVICE_CIDR_BLOCK":
        return "Oracle Services Network (mọi dịch vụ OCI)" if dest and dest.startswith("all-") else dest
    return dest


def subnet_of(cidr):
    for s in INV["subnets"]:
        if s["cidr-block"] == cidr:
            return s["display-name"]
    for v in INV["vcns"]:
        if v["cidr-block"] == cidr:
            return v["display-name"]
    return None


def cidr_label(c, typ=None):
    if typ in ("NETWORK_SECURITY_GROUP",):
        return f"NSG {n(c)}"
    if typ == "SERVICE_CIDR_BLOCK":
        return osn(c, typ)
    if c == "0.0.0.0/0":
        return "0.0.0.0/0 (mọi nơi)"
    s = subnet_of(c)
    return f"{c} ({s})" if s else c


def ports(r):
    for k in ("tcp-options", "udp-options"):
        o = r.get(k)
        if o:
            d = o.get("destination-port-range")
            sp = o.get("source-port-range")
            txt = "Tất cả" if not d else (str(d["min"]) if d["min"] == d["max"] else f"{d['min']}–{d['max']}")
            if sp:
                txt += f" (nguồn {sp['min']}–{sp['max']})"
            return txt
    ic = r.get("icmp-options")
    if ic:
        return f"type {ic.get('type')}" + (f" code {ic['code']}" if ic.get("code") is not None else "")
    return "Tất cả"


def by_vcn(items):
    order = {v["id"]: i for i, v in enumerate(sorted(INV["vcns"], key=lambda v: v["cidr-block"]))}
    return sorted(items, key=lambda x: (order.get(x.get("vcn-id"), 99), x["display-name"]))


# ---------------------------------------------------------------- mạng
def blk_subnets():
    rows = []
    for v in sorted(INV["vcns"], key=lambda v: v["cidr-block"]):
        subs = sorted([s for s in INV["subnets"] if s["vcn-id"] == v["id"]],
                      key=lambda s: tuple(int(p) for p in s["cidr-block"].split("/")[0].split(".")))
        for s in subs:
            rows.append([v["display-name"], s["display-name"], s["cidr-block"],
                         "Private" if s.get("prohibit-public-ip-on-vnic") else "Public",
                         n(s.get("route-table-id")), ", ".join(n(i) for i in s.get("security-list-ids", [])),
                         n(s.get("_cmp"))])
    return ("Bảng dưới liệt kê **mọi subnet** đang có, kèm route table và security list gắn vào subnet "
            "(NSG gắn ở cấp VNIC, xem bảng NSG).\n\n" +
            table(["VCN", "Subnet", "CIDR", "Loại", "Route table", "Security list", "Compartment"], rows))


def gw_attach():
    """route table -> nơi gắn (subnet / IGW / NAT / DRG attachment)."""
    m = {}
    for s in INV["subnets"]:
        m.setdefault(s.get("route-table-id"), []).append(s["display-name"])
    for k, lab in (("igws", "Internet Gateway (ingress)"), ("natgws", "NAT Gateway (ingress)"),
                   ("sgws", "Service Gateway (ingress)")):
        for g in INV[k]:
            if g.get("route-table-id"):
                m.setdefault(g["route-table-id"], []).append(f"{lab} {g['display-name']}")
    for a in INV["drg_attachments"]:
        rt = (a.get("network-details") or {}).get("route-table-id")
        if rt:
            m.setdefault(rt, []).append(f"DRG attachment {a['display-name']} (ingress)")
    return m


def target(e):
    if e in SG_KIND:
        return f"{SG_KIND[e]} {n(e)}"
    return n(e)


def blk_route_tables():
    att = gw_attach()
    out = []
    summary = []
    for rt in by_vcn(INV["route_tables"]):
        where = att.get(rt["id"], [])
        rules = rt.get("route-rules", [])
        summary.append([n(rt["vcn-id"]), rt["display-name"], len(rules), "; ".join(where) or "Không gắn (mặc định, để trống)"])
    out.append("**Tổng hợp route table** (cột *Gắn vào*: subnet dùng bảng này, hoặc gateway/attachment dùng nó làm "
               "*ingress route table* — điểm mấu chốt của Hub A: traffic vào gateway bị lái sang firewall trước).\n")
    out.append(table(["VCN", "Route table", "Số rule", "Gắn vào"], summary))
    for rt in by_vcn(INV["route_tables"]):
        rules = rt.get("route-rules", [])
        if not rules:
            continue
        out.append(f"\n**{rt['display-name']}** — VCN `{n(rt['vcn-id'])}`; gắn vào: "
                   f"{'; '.join(att.get(rt['id'], [])) or '—'}\n")
        rows = [[i + 1, cidr_label(r.get("destination"), r.get("destination-type")), target(r.get("network-entity-id")),
                 r.get("description")] for i, r in enumerate(rules)]
        out.append(table(["#", "Đích", "Next hop (target)", "Mục đích"], rows))
    return "\n".join(out)


def blk_drg():
    out = []
    atts = INV["drg_attachments"]
    rows = []
    for a in sorted(atts, key=lambda a: a["display-name"]):
        nd = a.get("network-details") or {}
        rows.append([a["display-name"], n(nd.get("id")), n(a.get("drg-route-table-id")),
                     n(nd.get("route-table-id")) if nd.get("route-table-id") else "—"])
    out.append(table(["DRG attachment", "VCN", "DRG route table (định tuyến khi traffic RA khỏi attachment này)",
                      "VCN ingress route table"], rows))
    auto = [t["display-name"] for t in INV["drg_route_tables"] if not t["display-name"].startswith("drgrt-")]
    if auto:
        out.append("\nNgoài 3 bảng của lab, DRG còn " + str(len(auto)) + " bảng OCI tự tạo (" + "; ".join(auto) +
                   ") dùng import động; lab **không gắn** chúng vào attachment nào nên không ảnh hưởng định tuyến.\n")
    for t in sorted([t for t in INV["drg_route_tables"] if t["display-name"].startswith("drgrt-")], key=lambda t: t["display-name"]):
        rules = INV["drg_route_rules"].get(t["id"], [])
        imp = "Có (import distribution)" if t.get("import-drg-route-distribution-id") else "Không (chỉ route tĩnh)"
        out.append(f"\n**{t['display-name']}** — import động: {imp}\n")
        if not rules:
            out.append("Không có rule (bảng mặc định của DRG, lab không gắn vào attachment nào).\n")
            continue
        rws = [[i + 1, cidr_label(r.get("destination")), n(r.get("next-hop-drg-attachment-id")),
                r.get("route-type")] for i, r in enumerate(sorted(rules, key=lambda r: r.get("destination") or ""))]
        out.append(table(["#", "Đích", "Next hop (attachment)", "Loại"], rws))
    return "\n".join(out)


def sec_rows(rules, direction):
    rows = []
    for r in rules or []:
        peer = r.get("source") if direction == "INGRESS" else r.get("destination")
        ptype = r.get("source-type") if direction == "INGRESS" else r.get("destination-type")
        rows.append(["Vào" if direction == "INGRESS" else "Ra", cidr_label(peer, ptype),
                     PROTO.get(str(r.get("protocol")), r.get("protocol")), ports(r),
                     "Stateless" if r.get("is-stateless") else "Stateful", r.get("description")])
    return rows


def blk_security_lists():
    out = []
    summary = []
    for sl in by_vcn(INV["security_lists"]):
        subs = [s["display-name"] for s in INV["subnets"] if sl["id"] in s.get("security-list-ids", [])]
        summary.append([n(sl["vcn-id"]), sl["display-name"], len(sl.get("ingress-security-rules") or []),
                        len(sl.get("egress-security-rules") or []), ", ".join(subs) or "—"])
    out.append(table(["VCN", "Security list", "Số rule vào", "Số rule ra", "Gắn vào subnet"], summary))
    for sl in by_vcn(INV["security_lists"]):
        rows = sec_rows(sl.get("ingress-security-rules"), "INGRESS") + sec_rows(sl.get("egress-security-rules"), "EGRESS")
        out.append(f"\n**{sl['display-name']}** — VCN `{n(sl['vcn-id'])}`\n")
        if not rows:
            out.append("Không có rule nào: chặn toàn bộ (default security list bị khóa trống theo CIS 2.5; "
                       "subnet dùng SL riêng hoặc NSG).\n")
            continue
        out.append(table(["Chiều", "Nguồn / Đích", "Giao thức", "Cổng đích", "Kiểu", "Mục đích"], rows))
    return "\n".join(out)


def blk_nsgs():
    out = []
    for g in by_vcn(INV["nsgs"]):
        rules = INV["nsg_rules"].get(g["id"], [])
        out.append(f"\n**{g['display-name']}** — VCN `{n(g['vcn-id'])}`, {len(rules)} rule\n")
        rows = []
        for r in sorted(rules, key=lambda r: (r["direction"] != "INGRESS", r.get("description") or "")):
            d = r["direction"]
            peer = r.get("source") if d == "INGRESS" else r.get("destination")
            ptype = r.get("source-type") if d == "INGRESS" else r.get("destination-type")
            rows.append(["Vào" if d == "INGRESS" else "Ra", cidr_label(peer, ptype),
                         PROTO.get(str(r.get("protocol")), r.get("protocol")), ports(r), r.get("description")])
        out.append(table(["Chiều", "Nguồn / Đích", "Giao thức", "Cổng đích", "Mục đích"], rows))
    return "\n".join(out)


# ---------------------------------------------------------------- Network Firewall
def blk_nfw():
    out = []
    rows = [[f["display-name"], f.get("ipv4-address"), n(f.get("subnet-id")), n(f.get("network-firewall-policy-id")),
             f.get("lifecycle-state")] for f in sorted(INV["firewalls"], key=lambda f: f["display-name"])]
    out.append(table(["Firewall", "IP", "Subnet", "Policy đang gắn", "Trạng thái"], rows))
    for p in sorted(INV["fw_policies"], key=lambda p: p["display-name"]):
        d = INV["fw_policy_detail"].get(p["id"], {})
        out.append(f"\n**Policy {p['display-name']}**\n")
        al = [[a["name"], ", ".join(cidr_label(x) for x in a.get("addresses", [])) +
               (" (= 0.0.0.0/0 trừ 10.0.0.0/8: chỉ Internet, không gồm mạng nội bộ)" if a["name"] == "internet" else "")]
              for a in d.get("address_lists", [])]
        out.append("*Address list*\n\n" + table(["Tên", "Địa chỉ"], al))
        sv = [[s["name"], s.get("type", "").replace("_SERVICE", ""),
               ", ".join(f"{r['minimum-port']}" + (f"–{r['maximum-port']}" if r.get("maximum-port") not in (None, r["minimum-port"]) else "")
                         for r in s.get("port-ranges", []))] for s in d.get("services", [])]
        sl = {x["name"]: ", ".join(x.get("services", [])) for x in d.get("service_lists", [])}
        out.append("\n*Service và service list*\n\n" + table(["Service", "Giao thức", "Cổng"], sv) + "\n" +
                   table(["Service list", "Gồm service"], list(sl.items())))
        rr = []
        for r in sorted(d.get("security_rules", []), key=lambda r: r.get("priority-order") or 99):
            c = r.get("condition") or {}
            any_ = lambda v: ", ".join(v) if v else "Any"
            act = r["action"] + (" (IPS)" if r["action"] == "INSPECT" else "") + (" + log" if r["action"] == "DROP" else "")
            rr.append([r.get("priority-order"), r["name"], any_(c.get("source-address")), any_(c.get("destination-address")),
                       any_(c.get("service")), act, r.get("description")])
        out.append("\n*Security rule (theo thứ tự đánh giá; khớp rule đầu tiên thì dừng)*\n\n" +
                   table(["#", "Rule", "Nguồn", "Đích", "Service", "Hành động", "Mục đích"], rr))
    return "\n".join(out)


# ---------------------------------------------------------------- IAM
def blk_iam():
    out = []
    out.append(table(["Group", "Mô tả"], [[g["name"], g.get("description")] for g in sorted(INV["groups"], key=lambda g: g["name"])]))
    out.append("\n" + table(["Dynamic group", "Matching rule"],
                            [[g["name"], deocid(g.get("matching-rule"))] for g in INV["dynamic_groups"]]))
    for p in sorted(INV["policies"], key=lambda p: p["name"]):
        out.append(f"\n**{p['name']}** — đặt ở compartment `{n(p.get('compartment-id'))}`, {len(p['statements'])} câu. "
                   f"{esc(p.get('description'))}\n")
        out.append(table(["#", "Câu lệnh"], [[i + 1, deocid(s)] for i, s in enumerate(p["statements"])]))
    return "\n".join(out)


# ---------------------------------------------------------------- dịch vụ bảo mật & giám sát
def blk_security_services():
    out = []
    rows = []
    for v in INV["vaults"]:
        rows.append(["Vault", v["display-name"], f"{v.get('vault-type')}, {v.get('lifecycle-state')}", n(v.get("_cmp"))])
    for k in INV["keys"]:
        rows.append(["Master encryption key", k["display-name"], f"{k.get('algorithm')}, {k.get('protection-mode')}, "
                     f"{k.get('lifecycle-state')}", k.get("_vault")])
    for s in INV["secrets"]:
        rows.append(["Secret", s["secret-name"], f"{s.get('lifecycle-state')} (giá trị do Vault tự sinh, không in ra)",
                     n(s.get("_cmp"))])
    for t in INV["cg_targets"]:
        if t["display-name"].startswith("sz-"):
            rows.append(["Cloud Guard target", t["display-name"], "OCI tự tạo khi bật Security Zone trên compartment này",
                         n(t.get("_cmp"))])
            continue
        rows.append(["Cloud Guard target", t["display-name"], f"phạm vi {n(t.get('target-resource-id'))}, "
                     f"{t.get('recipe-count', '')} recipe".replace(", " + " recipe", ""), n(t.get("_cmp"))])
    for z in INV["security_zones"]:
        rows.append(["Security Zone", z["display-name"], f"recipe {n(z.get('security-zone-recipe-id'))}", n(z.get("_cmp"))])
    for t in INV["vss_targets"]:
        rows.append(["VSS host scan target", t["display-name"], t.get("lifecycle-state"), n(t.get("_cmp"))])
    for r in INV["vss_recipes"]:
        rows.append(["VSS host scan recipe", r["display-name"], r.get("lifecycle-state"), n(r.get("_cmp"))])
    for b in INV["bastions"]:
        rows.append(["Bastion", b["name"], f"{b.get('bastion-type')}, subnet {n(b.get('target-subnet-id'))}, "
                     f"CIDR client được phép {', '.join(b.get('client-cidr-block-allow-list') or [])}, DNS proxy {b.get('dns-proxy-status')}", n(b.get("_cmp"))])
    for c in INV["connectors"]:
        rows.append(["Service Connector", c["display-name"], c.get("lifecycle-state"), n(c.get("_cmp"))])
    for r in INV["event_rules"]:
        rows.append(["Events rule", r["display-name"], ("bật" if r.get("is-enabled") else "tắt"), n(r.get("_cmp"))])
    for t in INV["topics"]:
        rows.append(["Notifications topic", t["name"], t.get("lifecycle-state"), n(t.get("_cmp"))])
    for a in INV["alarms"]:
        rows.append(["Alarm", a["display-name"], f"{a.get('namespace')}, {a.get('severity')}", n(a.get("_cmp"))])
    for b in INV["budgets"]:
        rows.append(["Budget", b["display-name"], f"{b.get('amount')} {b.get('reset-period', '')}, "
                     f"{len(b.get('_rules', []))} alert rule", "tenancy"])
    for b in INV["buckets"]:
        rows.append(["Bucket", b["name"], "", n(b.get("_cmp"))])
    out.append(table(["Loại", "Tên", "Cấu hình chính", "Compartment / vault"], rows))

    # Security Zone policy
    for r in INV["sz_recipes"]:
        if r.get("owner") != "CUSTOMER":
            continue
        pols = [INV["security_policies"].get(i, i) for i in (r.get("security-policies") or [])]
        out.append(f"\n**Recipe {r['display-name']}** — {len(pols)} security zone policy (thao tác vi phạm bị **từ chối ngay**):\n")
        out.append(table(["#", "Policy"], [[i + 1, p] for i, p in enumerate(sorted(pols))]))
    # Events
    out.append("\n**Events rule** (gửi tới topic khi có thay đổi nhạy cảm):\n")
    out.append(table(["Rule", "Điều kiện (loại sự kiện)"], [[r["display-name"], ", ".join(
        json.loads(r.get("condition") or "{}").get("eventType", []))] for r in INV["event_rules"]]))
    # Logs
    out.append("\n**Log** (log group `" + ", ".join(g["display-name"] for g in INV["log_groups"]) + "`):\n")
    rows = []
    for l in sorted(INV["logs"], key=lambda l: l["display-name"]):
        src = ((l.get("configuration") or {}).get("source") or {})
        rows.append([l["display-name"], l.get("log-type"), f"{src.get('service', '')} / {src.get('category', '')}",
                     n(src.get("resource")), f"{l.get('retention-duration')} ngày"])
    out.append(table(["Log", "Loại", "Dịch vụ / loại log", "Tài nguyên nguồn", "Lưu"], rows))
    # SCH
    for c in INV["connectors"]:
        d = INV["connector_detail"].get(c["id"], {})
        src = d.get("source") or {}
        tgt = d.get("target") or {}
        lsrc = ", ".join(f"{n(x.get('compartment-id'))}/{x.get('log-group-id')}" for x in src.get("log-sources", []))
        out.append(f"\n**{c['display-name']}**: nguồn `{src.get('kind')}` ({lsrc}) → đích `{tgt.get('kind')}` "
                   f"bucket `{tgt.get('bucket-name') or tgt.get('bucket')}`.\n")
    return "\n".join(out)


# ---------------------------------------------------------------- tầng ứng dụng
def blk_app():
    out = []
    for c in INV["clusters"]:
        d = INV["cluster_detail"].get(c["id"], {})
        ep = d.get("endpoint-config") or {}
        opt = d.get("options") or {}
        out.append(table(["Thuộc tính cụm OKE", "Giá trị"], [
            ["Tên", d.get("name")], ["Kubernetes", d.get("kubernetes-version")], ["Loại", d.get("type")],
            ["API endpoint", f"private {(d.get('endpoints') or {}).get('private-endpoint')}, public IP: "
                             f"{'có' if ep.get('is-public-ip-enabled') else 'không'}"],
            ["Subnet API / NSG", f"{n(ep.get('subnet-id'))} / {', '.join(n(x) for x in ep.get('nsg-ids') or [])}"],
            ["Mã hóa Kubernetes secret", n(d.get("kms-key-id"))],
            ["CNI", ", ".join(x.get("cni-type", "") for x in d.get("cluster-pod-network-options") or [])],
            ["Subnet cho Service LoadBalancer", ", ".join(n(x) for x in opt.get("service-lb-subnet-ids") or [])],
        ]))
    for p in INV["node_pools"]:
        d = INV["node_pool_detail"].get(p["id"], {})
        nc = d.get("node-config-details") or {}
        pl = (nc.get("placement-configs") or [{}])[0]
        sh = d.get("node-shape-config") or {}
        nodes = d.get("nodes") or []
        out.append("\n" + table(["Thuộc tính node pool", "Giá trị"], [
            ["Tên", d.get("name")], ["Shape", f"{d.get('node-shape')} {sh.get('ocpus')} OCPU / {sh.get('memory-in-gbs')} GB"],
            ["Số node", f"{nc.get('size')} — " + ", ".join(f"{x.get('private-ip')} ({x.get('fault-domain')}, {x.get('lifecycle-state')})" for x in nodes)],
            ["Subnet / NSG", f"{n(pl.get('subnet-id'))} / {', '.join(n(x) for x in nc.get('nsg-ids') or [])}"],
            ["Boot volume CMK", n(nc.get("kms-key-id"))],
            ["Mã hóa in-transit PV", "có" if nc.get("is-pv-encryption-in-transit-enabled") else "không"],
            ["IMDSv1", "tắt" if (d.get("node-metadata") or {}).get("areLegacyImdsEndpointsDisabled") == "true" else "bật"],
        ]))
    for lb in sorted(INV["lbs"], key=lambda l: l["display-name"]):
        ips = ", ".join(f"{i['ip-address']} ({'public' if i.get('is-public') else 'private'})" for i in lb.get("ip-addresses", []))
        nm = lb["display-name"]
        if re.fullmatch(r"[0-9a-f-]{36}", nm):
            nm += " (Private LB do OKE tự tạo cho Service ingress-nginx, tên là UID của Service)"
        out.append(f"\n**Load balancer {nm}** — {ips}; subnet "
                   f"{', '.join(n(s) for s in lb.get('subnet-ids', []))}; NSG {', '.join(n(s) for s in lb.get('network-security-group-ids') or []) or '—'}\n")
        rows = []
        for ln in (lb.get("listeners") or {}).values():
            ssl = ln.get("ssl-configuration") or {}
            rows.append([ln["name"], f"{ln.get('protocol')} {ln.get('port')}", ln.get("default-backend-set-name"),
                         (", ".join(ssl.get("protocols") or []) + " " + (ssl.get("cipher-suite-name") or "")).strip() or "—"])
        out.append(table(["Listener", "Giao thức / cổng", "Backend set", "TLS"], rows))
        rows = []
        for bs in (lb.get("backend-sets") or {}).values():
            hc = bs.get("health-checker") or {}
            rows.append([bs["name"], bs.get("policy"), ", ".join(f"{b['ip-address']}:{b['port']}" for b in bs.get("backends") or []) or "—",
                         f"{hc.get('protocol')} {hc.get('port')} {hc.get('url-path') or ''}".strip()])
        out.append("\n" + table(["Backend set", "Cân bằng", "Backend", "Health check"], rows))
    for w in INV["wafs"]:
        out.append(f"\n**WAF {w['display-name']}** — gắn vào {n(w.get('load-balancer-id'))}, policy {n(w.get('web-app-firewall-policy-id'))}\n")
    for p in INV["waf_policy_detail"].values():
        rows = []
        for r in (p.get("request-access-control") or {}).get("rules") or []:
            rows.append(["Access control", r["name"], deocid(r.get("condition")), r.get("action-name")])
        for r in (p.get("request-rate-limiting") or {}).get("rules") or []:
            cf = (r.get("configurations") or [{}])[0]
            rows.append(["Rate limit", r["name"], f"> {cf.get('requests-limit')} request / {cf.get('period-in-seconds')} s mỗi IP",
                         r.get("action-name")])
        for r in (p.get("request-protection") or {}).get("rules") or []:
            caps = "; ".join(f"{c['key']} {WAF_CAP.get(c['key'], '')}".strip() for c in r.get("protection-capabilities") or [])
            rows.append(["Protection (OWASP)", r["name"], f"capability {caps}", r.get("action-name")])
        out.append(table(["Loại", "Rule", "Điều kiện", "Hành động"], rows))
    return "\n".join(out)


def blk_compartments():
    rows = []
    for c in INV["compartments"]:
        rows.append([c["name"], n(c.get("compartment-id")) if c.get("compartment-id") in NAME else "mb-home-cmp",
                     c.get("description")])
    return table(["Compartment", "Compartment cha", "Mô tả"], rows)


def main():
    os.makedirs(OUT, exist_ok=True)
    for name, fn in (("COMPARTMENTS", blk_compartments), ("SUBNETS", blk_subnets), ("ROUTES", blk_route_tables),
                     ("DRG", blk_drg), ("SECLISTS", blk_security_lists), ("NSGS", blk_nsgs), ("NFW", blk_nfw),
                     ("IAM", blk_iam), ("SECSVC", blk_security_services), ("APP", blk_app)):
        txt = fn()
        open(os.path.join(OUT, f"{name}.md"), "w", encoding="utf-8").write(txt.strip() + "\n")
        assert "ocid1." not in txt, name
        print(f">> {OUT}/{name}.md ({txt.count(chr(10))} dòng)")


if __name__ == "__main__":
    main()
