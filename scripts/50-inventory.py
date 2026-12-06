#!/usr/bin/env python3
"""Thống kê (chỉ ĐỌC) toàn bộ tài nguyên của LZ bằng OCI CLI -> scripts/out/inventory.json.

    ./scripts/50-inventory.py            # cần scripts/lz.env (00-bootstrap.sh) và scripts/out/lz-core-outputs.json

Dữ liệu này dùng để sinh các bảng thống kê trong báo cáo (docs/reports/gen_inventory_md.py):
compartment, VCN/subnet, route table (kể cả ingress), DRG route table, security list, NSG,
Network Firewall policy, IAM, Vault, Cloud Guard, Security Zone, VSS, Bastion, Logging, SCH,
Events, Notifications, Alarm, Budget, LB, WAF, OKE, bucket.
Không gọi API ghi; không in secret (chỉ tên và metadata).
"""
import json
import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from typing import Any

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "out", "inventory.json")


def load_env():
    env = dict(os.environ)
    with open(os.path.join(ROOT, "lz.env"), encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k] = v.strip().strip('"')
    return env


ENV = load_env()


def oci(*args):
    """Chạy `oci ...`, trả về data (list/dict) hoặc {"_error": ...}."""
    cmd = ["oci", *args, "--region", ENV["REGION"]]
    p = subprocess.run(cmd, capture_output=True, text=True, env=ENV, timeout=300)
    if p.returncode != 0:
        return {"_error": (p.stderr or "").strip()[-400:]}
    if not p.stdout.strip():
        return []
    d = json.loads(p.stdout)
    return d.get("data", d) if isinstance(d, dict) else d


def items(x):
    if isinstance(x, dict) and "items" in x:
        return x["items"]
    return x if isinstance(x, list) else []


def par(fn, xs):
    with ThreadPoolExecutor(8) as ex:
        return list(ex.map(fn, xs))


def main():
    outs = json.load(open(os.path.join(ROOT, "out", "lz-core-outputs.json")))
    cmp_ids = outs["compartment_ids"]
    cmp_ids = cmp_ids.get("value", cmp_ids)
    lz, ten = ENV["LZ_CMP_ID"], ENV["TENANCY_OCID"]
    sec, net = cmp_ids["security"], cmp_ids["network"]
    inv: dict[str, Any] = {"_note": "Sinh bởi scripts/50-inventory.py (chỉ đọc)."}

    # list --compartment-id-in-subtree chỉ dùng được ở tenancy (tenancy dùng chung) => lấy từ output của lz-core
    comps = par(lambda c: oci("iam", "compartment", "get", "--compartment-id", c), list(cmp_ids.values()))
    lzc = oci("iam", "compartment", "get", "--compartment-id", lz)
    inv["compartments"] = [lzc] + comps
    all_c = [lz] + [c["id"] for c in comps]

    # ---------- theo compartment
    per_c = {
        "vcns": ("network", "vcn", "list"),
        "subnets": ("network", "subnet", "list"),
        "route_tables": ("network", "route-table", "list"),
        "security_lists": ("network", "security-list", "list"),
        "nsgs": ("network", "nsg", "list"),
        "igws": ("network", "internet-gateway", "list"),
        "natgws": ("network", "nat-gateway", "list"),
        "sgws": ("network", "service-gateway", "list"),
        "drgs": ("network", "drg", "list"),
        "drg_attachments": ("network", "drg-attachment", "list"),
        "firewalls": ("network-firewall", "network-firewall", "list"),
        "fw_policies": ("network-firewall", "network-firewall-policy", "list"),
        "policies": ("iam", "policy", "list"),
        "vaults": ("kms", "management", "vault", "list"),
        "secrets": ("vault", "secret", "list"),
        "bastions": ("bastion", "bastion", "list"),
        "log_groups": ("logging", "log-group", "list"),
        "connectors": ("sch", "service-connector", "list"),
        "event_rules": ("events", "rule", "list"),
        "topics": ("ons", "topic", "list"),
        "subscriptions": ("ons", "subscription", "list"),
        "alarms": ("monitoring", "alarm", "list"),
        "lbs": ("lb", "load-balancer", "list"),
        "wafs": ("waf", "web-app-firewall", "list"),
        "waf_policies": ("waf", "web-app-firewall-policy", "list"),
        "clusters": ("ce", "cluster", "list"),
        "node_pools": ("ce", "node-pool", "list"),
        "buckets": ("os", "bucket", "list"),
        "cg_targets": ("cloud-guard", "target", "list"),
        "security_zones": ("cloud-guard", "security-zone-collection", "list-security-zones"),
        "sz_recipes": ("cloud-guard", "security-recipe-collection", "list-security-recipes"),
        "vss_targets": ("vulnerability-scanning", "host", "scan", "target", "list"),
        "vss_recipes": ("vulnerability-scanning", "host", "scan", "recipe", "list"),
        "instances": ("compute", "instance", "list"),
        "volumes": ("bv", "volume", "list"),
    }
    jobs = [(k, c) for k in per_c for c in all_c]

    def run(job):
        k, c = job
        extra = ["--all"]
        if k in ("security_zones", "sz_recipes", "cg_targets"):
            extra += ["--lifecycle-state", "ACTIVE"]
        r = items(oci(*per_c[k], "--compartment-id", c, *extra))
        for x in r:
            x["_cmp"] = c
        return k, r

    for k in per_c:
        inv[k] = []
    for k, r in par(run, jobs):
        inv[k] += [x for x in r if x.get("lifecycle-state", "ACTIVE") not in
                   ("TERMINATED", "DELETED", "DELETING", "PENDING_DELETION")]

    # ---------- chi tiết từng tài nguyên
    def nsg_rules(n):
        return n["id"], items(oci("network", "nsg", "rules", "list", "--nsg-id", n["id"], "--all"))
    inv["nsg_rules"] = dict(par(nsg_rules, inv["nsgs"]))

    drg_ids = [d["id"] for d in inv["drgs"]]
    inv["drg_route_tables"] = sum(par(lambda d: items(oci("network", "drg-route-table", "list", "--drg-id", d, "--all")), drg_ids), [])
    inv["drg_route_rules"] = dict(par(lambda t: (t["id"], items(oci("network", "drg-route-rule", "list",
                                   "--drg-route-table-id", t["id"], "--all"))), inv["drg_route_tables"]))

    pip = {}
    for rt in inv["route_tables"]:
        for r in rt.get("route-rules", []):
            e = r.get("network-entity-id", "")
            if ".privateip." in e:
                pip[e] = None
    for e, d in par(lambda e: (e, oci("network", "private-ip", "get", "--private-ip-id", e)), list(pip)):
        pip[e] = d
    inv["private_ips"] = pip

    def pol_detail(p):
        pid = p["id"]
        g = lambda *a: items(oci("network-firewall", *a, "list", "--network-firewall-policy-id", pid, "--all"))
        get = lambda kind, n: oci("network-firewall", kind, "get", "--network-firewall-policy-id", pid,
                                  f"--{kind}-name", n)
        d = {"security_rules": g("security-rule"), "address_lists": g("address-list"),
             "services": g("service"), "service_lists": g("service-list")}
        # bản list không có điều kiện/nội dung => get từng phần tử
        for key, kind in (("security_rules", "security-rule"), ("address_lists", "address-list"),
                          ("services", "service"), ("service_lists", "service-list")):
            d[key] = [{**x, **{k: v for k, v in get(kind, x["name"]).items() if v is not None}} for x in d[key]]
        return pid, d
    inv["fw_policy_detail"] = dict(par(pol_detail, inv["fw_policies"]))

    inv["keys"] = []
    for v in inv["vaults"]:
        ks = items(oci("kms", "management", "key", "list", "--compartment-id", v["compartment-id"],
                       "--endpoint", v["management-endpoint"], "--all"))
        for k in ks:
            k["_vault"] = v["display-name"]
        inv["keys"] += ks

    inv["logs"] = []
    for g in inv["log_groups"]:
        ls = items(oci("logging", "log", "list", "--log-group-id", g["id"], "--all"))
        for x in ls:
            x["_group"] = g["display-name"]
        inv["logs"] += ls

    inv["waf_policy_detail"] = dict(par(lambda p: (p["id"], oci("waf", "web-app-firewall-policy", "get",
                                    "--web-app-firewall-policy-id", p["id"])), inv["waf_policies"]))
    inv["sz_recipe_detail"] = dict(par(lambda r: (r["id"], oci("cloud-guard", "security-recipe", "get",
                                   "--security-recipe-id", r["id"])), inv["sz_recipes"]))
    inv["security_policies"] = {x["id"]: x.get("friendly-name") or x.get("display-name") for x in items(
        oci("cloud-guard", "security-policy-collection", "list-security-policies", "--compartment-id", ten, "--all"))}
    inv["connector_detail"] = dict(par(lambda r: (r["id"], oci("sch", "service-connector", "get",
                                   "--service-connector-id", r["id"])), inv["connectors"]))
    inv["cluster_detail"] = dict(par(lambda r: (r["id"], oci("ce", "cluster", "get", "--cluster-id", r["id"])), inv["clusters"]))
    inv["node_pool_detail"] = dict(par(lambda r: (r["id"], oci("ce", "node-pool", "get", "--node-pool-id", r["id"])), inv["node_pools"]))

    # ---------- cấp tenancy (lọc đúng tài nguyên của lab — tenancy dùng chung)
    inv["groups"] = [g for g in items(oci("iam", "group", "list", "--compartment-id", ten, "--all"))
                     if g["name"].startswith("grp-tndat-")]
    inv["dynamic_groups"] = [g for g in items(oci("iam", "dynamic-group", "list", "--compartment-id", ten, "--all"))
                             if g["name"].startswith("dg-tndat-")]
    # bản list không trả matching-rule / CIDR allowlist => get
    inv["dynamic_groups"] = [oci("iam", "dynamic-group", "get", "--dynamic-group-id", g["id"]) for g in inv["dynamic_groups"]]
    inv["bastions"] = [{**b, **oci("bastion", "bastion", "get", "--bastion-id", b["id"])} for b in inv["bastions"]]
    inv["budgets"] = [b for b in items(oci("budgets", "budget", "budget", "list", "--compartment-id", ten, "--all",
                                           "--target-type", "ALL"))
                      if "tndat" in (b.get("display-name") or "")]
    for b in inv["budgets"]:
        b["_rules"] = items(oci("budgets", "budget", "alert-rule", "list", "--budget-id", b["id"], "--all"))

    # che địa chỉ email của subscription
    for s in inv["subscriptions"]:
        if s.get("protocol") == "EMAIL" and "@" in (s.get("endpoint") or ""):
            u, d = s["endpoint"].split("@", 1)
            s["endpoint"] = u[:2] + "***@" + d
    errs = sorted({k for k, v in inv.items() if isinstance(v, dict) and "_error" in v})
    json.dump(inv, open(OUT, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f">> {OUT}")
    for k, v in inv.items():
        if isinstance(v, (list, dict)) and not k.startswith("_"):
            print(f"   {k:20s} {len(v)}")
    if errs:
        print("!! lỗi:", errs, file=sys.stderr)


if __name__ == "__main__":
    main()
