"""Bộ công cụ sửa trang draw.io lấy từ MẪU (HLD LPBank / OE generic_v1).

Nguyên tắc: không tự vẽ. Mỗi trang của sơ đồ lab là BẢN SAO một trang mẫu; chỉ được
  - đổi chữ (tên, CIDR, IP) cho khớp tài nguyên thật,
  - xóa phần lab không có (on-prem, FastConnect/IPSec, nonprod...), xóa dòng bảng,
  - làm mờ phần "có trong mẫu nhưng lab chưa triển khai",
  - nhân bản (clone) / di chuyển hình có sẵn trong chính mẫu (icon, ô chữ, dòng bảng).

Phần tử của draw.io: <mxCell> (chữ ở `value`) hoặc <UserObject>/<object> (chữ ở `label`,
còn parent/style/geometry nằm trong <mxCell> con). Lớp này xử lý cả hai.
File mẫu là file nội bộ của repo (tin cậy) nên dùng xml.etree.
"""
import copy
import html
import re
import xml.etree.ElementTree as ET

Elem = ET.Element


def plain(v):
    v = re.sub(r"<[^>]+>", " ", html.unescape(v or ""))
    return re.sub(r"\s+", " ", v).strip()


def _mx(c: Elem) -> Elem:
    if c.tag == "mxCell":
        return c
    m = c.find("mxCell")
    return m if m is not None else c


def _vk(c: Elem) -> str:
    return "value" if c.tag == "mxCell" else "label"


def _f(x, default=0.0) -> float:
    try:
        return float(x)
    except (TypeError, ValueError):
        return default


class Page:
    _n = 0

    def __init__(self, src_file, src_prefix, new_name):
        root = ET.parse(src_file).getroot()
        src = [d for d in root.findall("diagram") if (d.get("name") or "").startswith(src_prefix)]
        assert len(src) == 1, (src_file, src_prefix, [d.get("name") for d in src])
        self.d = copy.deepcopy(src[0])
        self.d.set("name", new_name)
        self.d.set("id", "lab-" + re.sub(r"[^A-Za-z0-9]+", "-", new_name)[:40])
        r = self.d.find("mxGraphModel/root")
        assert r is not None, "trang mẫu phải là XML không nén"
        self.root: Elem = r

    # ---------- thuộc tính ----------
    @staticmethod
    def a(c: Elem, k: str):
        """Thuộc tính cấu trúc (parent, style, edge, vertex, source, target)."""
        return _mx(c).get(k)

    @staticmethod
    def text(c: Elem) -> str:
        return c.get(_vk(c)) or ""

    @staticmethod
    def geom(c: Elem):
        return _mx(c).find("mxGeometry")

    # ---------- truy vấn ----------
    def cells(self):
        return list(self.root)

    def get(self, cid) -> Elem:
        for c in self.root:
            if c.get("id") == cid:
                return c
        raise KeyError(cid)

    def children(self, cid):
        return [c for c in self.root if self.a(c, "parent") == cid]

    def descendants(self, cid):
        out, todo = [], [cid]
        while todo:
            x = todo.pop()
            for k in self.children(x):
                out.append(k)
                todo.append(k.get("id"))
        return out

    def find(self, text, exact=False):
        return [c for c in self.root
                if ((plain(self.text(c)) == text) if exact else (text in plain(self.text(c))))]

    def geo(self, c):
        g = self.geom(c)
        if g is None:
            return None
        return _f(g.get("x")), _f(g.get("y")), _f(g.get("width")), _f(g.get("height"))

    def layers(self):
        roots = {c.get("id") for c in self.root if not self.a(c, "parent")}
        return {c.get("id") for c in self.root if self.a(c, "parent") in roots}

    def top(self):
        """Cell nằm trực tiếp trong một layer (tọa độ tuyệt đối)."""
        ly = self.layers()
        return [c for c in self.root if self.a(c, "parent") in ly]

    def in_box(self, x0, y0, x1, y1, vertices_only=False):
        """Cell cấp cao nhất nằm TRỌN trong khung (edge: mọi điểm mxPoint trong khung)."""
        res = []
        for c in self.top():
            if self.a(c, "edge"):
                if vertices_only:
                    continue
                pts = [(_f(p.get("x")), _f(p.get("y"))) for p in c.iter("mxPoint")]
                if pts and all(x0 <= x <= x1 and y0 <= y <= y1 for x, y in pts):
                    res.append(c)
                continue
            g = self.geo(c)
            if g and x0 <= g[0] and y0 <= g[1] and g[0] + g[2] <= x1 and g[1] + g[3] <= y1:
                res.append(c)
        return res

    def in_band(self, x0, x1, y0, y1):
        """Vertex cấp cao nhất có TÂM nằm trong khung (dùng cho ô chữ tràn ra ngoài hàng)."""
        res = []
        for c in self.top():
            g = self.geo(c)
            if g and not self.a(c, "edge"):
                cx, cy = g[0] + g[2] / 2, g[1] + g[3] / 2
                if x0 <= cx <= x1 and y0 <= cy <= y1:
                    res.append(c)
        return res

    def edges_with_point(self, pred):
        return [c for c in self.top() if self.a(c, "edge")
                and any(pred(_f(p.get("x"), 1e9), _f(p.get("y"), 1e9)) for p in c.iter("mxPoint"))]

    # ---------- sửa ----------
    def _ids(self, items):
        ids = {i if isinstance(i, str) else i.get("id") for i in items}
        for i in list(ids):
            ids |= {k.get("id") for k in self.descendants(i)}
        return ids

    def delete(self, items):
        ids = self._ids(items)
        changed = True
        while changed:  # edge nối vào cell đã xóa cũng xóa
            changed = False
            for c in self.root:
                if c.get("id") not in ids and self.a(c, "edge") and \
                        (self.a(c, "source") in ids or self.a(c, "target") in ids):
                    ids.add(c.get("id"))
                    changed = True
        for c in [c for c in self.root if c.get("id") in ids]:
            self.root.remove(c)
        return len(ids)

    def set(self, cid, value):
        c = self.get(cid)
        c.set(_vk(c), value)

    def relabel(self, cid, text):
        """Đổi chữ nhưng giữ định dạng HTML của mẫu: chữ mới vào text node đầu tiên,
        các text node sau bị xóa. `text` có thể chứa <br>."""
        c = self.get(cid)
        v = self.text(c)
        if "<" not in v:
            c.set(_vk(c), text)
            return
        state = {"done": False}

        def sub(m):
            if not m.group(1).strip():
                return m.group(0)
            if state["done"]:
                return "><"
            state["done"] = True
            return ">" + text + "<"

        nv = re.sub(r">([^<]*)<", sub, v)
        c.set(_vk(c), nv if state["done"] else text)

    def style(self, cid, **kv):
        m = _mx(self.get(cid))
        st = m.get("style") or ""
        for k, v in kv.items():
            st = re.sub(rf"(^|;){k}=[^;]*", r"\1", st).replace(";;", ";")
            st = st.rstrip(";") + f";{k}={v};"
        m.set("style", st.lstrip(";"))

    def fade(self, items, opacity=25):
        for i in self._ids(items):
            self.style(i, opacity=opacity, textOpacity=opacity)

    def replace(self, pairs, ids=None):
        """Thay chuỗi trong chữ (HTML thô) của mọi cell (hoặc tập ids)."""
        n = 0
        for c in self.root:
            if ids is not None and c.get("id") not in ids:
                continue
            v = self.text(c)
            if not v:
                continue
            nv = v
            for a, b in pairs:
                nv = nv.replace(a, b)
            if nv != v:
                c.set(_vk(c), nv)
                n += 1
        return n

    def move(self, items, dx, dy):
        for i in items:
            c = self.get(i) if isinstance(i, str) else i
            g = self.geom(c)
            if g is None:
                continue
            if self.a(c, "edge"):
                for p in g.iter("mxPoint"):
                    p.set("x", str(_f(p.get("x")) + dx))
                    p.set("y", str(_f(p.get("y")) + dy))
            else:
                g.set("x", str(_f(g.get("x")) + dx))
                g.set("y", str(_f(g.get("y")) + dy))

    def place(self, cid, x=None, y=None, w=None, h=None):
        g = self.geom(self.get(cid))
        assert g is not None, cid
        for k, v in (("x", x), ("y", y), ("width", w), ("height", h)):
            if v is not None:
                g.set(k, str(v))

    def resize(self, cid, w=None, h=None):
        self.place(cid, w=w, h=h)

    def clone(self, cid, dx=0, dy=0, value=None):
        """Nhân bản 1 cell (kèm con) có sẵn trong mẫu; trả về id mới."""
        src = self.get(cid)
        group = [src] + self.descendants(cid)
        idmap = {}
        for c in group:
            Page._n += 1
            idmap[c.get("id")] = f"lab-c{Page._n}"
        first = None
        for c in group:
            n = copy.deepcopy(c)
            n.set("id", idmap[c.get("id")])
            m = _mx(n)
            if c is src:
                first = n
                g = m.find("mxGeometry")
                if g is not None:
                    g.set("x", str(_f(g.get("x")) + dx))
                    g.set("y", str(_f(g.get("y")) + dy))
                if value is not None:
                    n.set(_vk(n), value)
            else:
                m.set("parent", idmap.get(m.get("parent"), m.get("parent") or ""))
            for k in ("source", "target"):
                if m.get(k) in idmap:
                    m.set(k, idmap[m.get(k)])
            self.root.append(n)
        assert first is not None
        return first.get("id")

    # ---------- bảng (shape=table) ----------
    def rows(self, table_id):
        return [r for r in self.children(table_id) if "tableRow" in (self.a(r, "style") or "")]

    def row_text(self, row):
        return [plain(self.text(c)) for c in self.children(row.get("id"))]

    def set_rows(self, table_id, data):
        """Ghi lại phần thân bảng = data (list các list chuỗi); clone dòng dữ liệu đầu của mẫu."""
        rows = self.rows(table_id)
        head, body = rows[0], rows[1:]
        tmpl = body[0] if body else head
        hg, tg0 = self.geom(head), self.geom(tmpl)
        assert hg is not None and tg0 is not None
        rh, y0 = _f(tg0.get("height")), _f(hg.get("height"))
        tmpl_copy = copy.deepcopy(tmpl)
        tmpl_cells = [copy.deepcopy(c) for c in self.children(tmpl.get("id"))]
        self.delete(body)
        for i, vals in enumerate(data):
            Page._n += 1
            rid = f"lab-r{Page._n}"
            r = copy.deepcopy(tmpl_copy)
            r.set("id", rid)
            g = self.geom(r)
            assert g is not None
            g.set("y", str(y0 + i * rh))
            self.root.append(r)
            for j, c0 in enumerate(tmpl_cells):
                Page._n += 1
                c = copy.deepcopy(c0)
                c.set("id", f"lab-r{Page._n}")
                _mx(c).set("parent", rid)
                c.set(_vk(c), vals[j] if j < len(vals) else "")
                self.root.append(c)
        self.place(table_id, h=y0 + len(data) * rh)


def write(pages, out):
    mx = ET.Element("mxfile", host="Electron", agent="hld_kit.py", pages=str(len(pages)))
    for p in pages:
        mx.append(p.d)
    ET.ElementTree(mx).write(out, encoding="utf-8", xml_declaration=False)
