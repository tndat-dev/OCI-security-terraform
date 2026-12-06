#!/usr/bin/env bash
# Xuất 2 báo cáo .docx bằng pandoc (miễn phí):
#   ./scripts/50-inventory.py            # (khi hạ tầng thay đổi) đọc lại cấu hình thật -> scripts/out/inventory.json
#   ./docs/reports/build_reports.sh
# - Bảng thống kê (route, security list, NSG, firewall, IAM, dịch vụ bảo mật, OKE/LB/WAF) được sinh từ
#   inventory.json (gen_inventory_md.py) và chèn vào chỗ đánh dấu <!-- INV:<KHỐI> --> trong báo cáo.
# - Ảnh chụp Console nằm ở docs/reports/img/ và được chèn bằng markdown => build lại không mất ảnh.
# Kết quả: docs/reports/build/*.full.md và docs/reports/build/*.docx
set -euo pipefail
cd "$(dirname "$0")"
OUT=build; mkdir -p "$OUT"
PANDOC=${PANDOC:-$(command -v pandoc || echo "$HOME/.local/bin/pandoc")}

python3 gen_inventory_md.py

build() { # $1 = file md nguồn
  local base; base=$(basename "$1" .md)
  # Báo cáo không chứa code: chặn nếu còn khối ``` trong nguồn
  if grep -q '^```' "$1"; then echo "!! $1 còn khối code" >&2; exit 1; fi
  # Không bao giờ ghi đè mất bản .docx người dùng đã sửa (chèn ảnh...) — sao lưu trước.
  local docx="$OUT/$base.docx" sum="$OUT/.$base.docx.sha256"
  if [ -f "$docx" ] && { ! sha256sum -c --status "$sum" 2>/dev/null || [ -e "$OUT/.~lock.$base.docx#" ]; }; then
    mkdir -p "$OUT/backup"; cp -p "$docx" "$OUT/backup/$base.$(date +%Y%m%d-%H%M%S).docx"
    echo ">> CẢNH BÁO: $docx đã bị sửa/đang mở -> đã sao lưu vào $OUT/backup/" >&2
  fi
  # Chèn các khối thống kê
  awk -v dir="$OUT/inv" '
    match($0, /<!-- INV:[A-Z]+ -->/) {
      f = dir "/" substr($0, RSTART + 9, RLENGTH - 13) ".md"
      while ((getline l < f) > 0) print l
      close(f); next
    }
    { print }' "$1" > "$OUT/$base.full.md"
  if grep -q '<!-- INV:' "$OUT/$base.full.md"; then echo "!! còn chỗ đánh dấu chưa thay" >&2; exit 1; fi
  "$PANDOC" "$OUT/$base.full.md" -o "$OUT/$base.docx" \
    --from markdown+pipe_tables --toc --toc-depth=2 -M toc-title="Mục lục" \
    --resource-path=".:$OUT"
  sha256sum "$docx" > "$sum"   # dấu vân tay bản vừa build, để lần sau biết người dùng có sửa không
  echo ">> $OUT/$base.docx ($(du -h "$OUT/$base.docx" | cut -f1))"
}
build BaoCao1_Terraform_LZ_OCI.md
build BaoCao2_CloudSecurity_OCI.md
