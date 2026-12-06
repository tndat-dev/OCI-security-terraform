#!/usr/bin/env bash
# Bootstrap bằng OCI CLI (chạy 1 lần, idempotent):
#   1. Compartment gốc của Landing Zone (vd tndat-lz-cmp) dưới parent (vd mb-home-cmp)
#   2. Bucket Object Storage chứa Terraform state cho các stack chạy bằng Terraform CLI
# Kết quả ghi ra scripts/lz.env để các script sau dùng lại.
set -euo pipefail
cd "$(dirname "$0")"

PROFILE="${OCI_CLI_PROFILE:-DEFAULT}"
REGION="${REGION:-ap-tokyo-1}"
PARENT_CMP_NAME="${PARENT_CMP_NAME:-mb-home-cmp}"
LZ_CMP_NAME="${LZ_CMP_NAME:-tndat-lz-cmp}"
STATE_BUCKET="${STATE_BUCKET:-${LZ_CMP_NAME%-cmp}-tfstate}"

oci_() { oci --profile "$PROFILE" --region "$REGION" "$@"; }

TENANCY=$(awk -F= -v p="[$PROFILE]" '$0==p{f=1;next} /^\[/{f=0} f&&$1=="tenancy"{print $2}' ~/.oci/config)

# Parent: lấy compartment ACTIVE trực tiếp dưới root có tên PARENT_CMP_NAME
PARENT_ID=$(oci_ iam compartment list --compartment-id "$TENANCY" --name "$PARENT_CMP_NAME" \
  --lifecycle-state ACTIVE --query 'data[0].id' --raw-output)
[[ -n "$PARENT_ID" && "$PARENT_ID" != "null" ]] || { echo "Không thấy $PARENT_CMP_NAME dưới root"; exit 1; }

LZ_ID=$(oci_ iam compartment list --compartment-id "$PARENT_ID" --name "$LZ_CMP_NAME" \
  --lifecycle-state ACTIVE --query 'data[0].id' --raw-output 2>/dev/null || true)
if [[ -z "$LZ_ID" || "$LZ_ID" == "null" ]]; then
  echo ">> Tạo compartment $LZ_CMP_NAME dưới $PARENT_CMP_NAME"
  LZ_ID=$(oci_ iam compartment create --compartment-id "$PARENT_ID" --name "$LZ_CMP_NAME" \
    --description "Landing Zone lab (Terraform + ORM) - owner tndat" \
    --freeform-tags '{"owner":"tndat","managed-by":"oci-cli-bootstrap"}' \
    --wait-for-state ACTIVE --query 'data.id' --raw-output)
else
  echo ">> $LZ_CMP_NAME đã tồn tại"
fi

NS=$(oci_ os ns get --query data --raw-output)
if ! oci_ os bucket get --bucket-name "$STATE_BUCKET" >/dev/null 2>&1; then
  echo ">> Tạo bucket $STATE_BUCKET (private, versioning)"
  oci_ os bucket create --compartment-id "$LZ_ID" --name "$STATE_BUCKET" \
    --public-access-type NoPublicAccess --versioning Enabled \
    --freeform-tags '{"owner":"tndat","purpose":"terraform-state"}' >/dev/null
else
  echo ">> Bucket $STATE_BUCKET đã tồn tại"
fi

cat > lz.env <<EOF
# Sinh bởi scripts/00-bootstrap.sh — $(date -Is)
OCI_CLI_PROFILE=$PROFILE
REGION=$REGION
TENANCY_OCID=$TENANCY
PARENT_CMP_ID=$PARENT_ID
LZ_CMP_NAME=$LZ_CMP_NAME
LZ_CMP_ID=$LZ_ID
OS_NAMESPACE=$NS
STATE_BUCKET=$STATE_BUCKET
EOF
echo ">> Đã ghi $(pwd)/lz.env"; cat lz.env
