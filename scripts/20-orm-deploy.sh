#!/usr/bin/env bash
# Triển khai stack lz-core qua OCI Resource Manager bằng OCI CLI.
#   ./20-orm-deploy.sh package   # đóng gói zip (modules + stacks/lz-core)
#   ./20-orm-deploy.sh up        # package + tạo/cập nhật stack + plan + apply + xuất outputs
#   ./20-orm-deploy.sh plan      # chỉ plan
#   ./20-orm-deploy.sh outputs   # ghi outputs ra scripts/out/lz-core-outputs.json
#   ./20-orm-deploy.sh destroy   # destroy job
#   ./20-orm-deploy.sh fw-on     # bật Hub A (2 OCI Network Firewall): 1 tạo FW, 2 chuyển routing, 3 xóa NAT spoke
#   ./20-orm-deploy.sh fw-off    # tắt Hub A: bước 1 trả routing về Hub E, bước 2 xóa FW
# Trạng thái firewall lưu ở out/hub-fw.env để lần "up" sau không vô tình tắt firewall.
set -euo pipefail
cd "$(dirname "$0")"
source ./lz.env

STACK_NAME="${STACK_NAME:-orm-${LZ_CMP_NAME%-cmp}-core}"
WORKDIR="stacks/lz-core"
ROOT="$(cd .. && pwd)"
DIST="$ROOT/dist"; OUT="$(pwd)/out"; mkdir -p "$DIST" "$OUT"
ZIP="$DIST/lz-core-stack.zip"
BASTION_CIDRS="${BASTION_CIDRS:-[\"$(curl -s -m 5 https://checkip.amazonaws.com)/32\"]}"
BUDGET="${BUDGET:-100}"
[[ -f "$OUT/hub-fw.env" ]] && source "$OUT/hub-fw.env"
HUB_FW="${HUB_FW:-false}"; HUB_FW_ROUTING="${HUB_FW_ROUTING:-false}"; KEEP_SPOKE_NAT="${KEEP_SPOKE_NAT:-false}"

oci_() { oci --profile "$OCI_CLI_PROFILE" --region "$REGION" "$@"; }

package() {
  rm -f "$ZIP"
  (cd "$ROOT/terraform" && zip -qr "$ZIP" modules "$WORKDIR" \
     -x '*/.terraform/*' '*.tfstate*' '*/terraform.tfvars' '*.tfplan' '*/.terraform.lock.hcl')
  echo ">> Đóng gói: $ZIP ($(du -h "$ZIP" | cut -f1))"; unzip -l "$ZIP" | tail -1
}

stack_id() {
  oci_ resource-manager stack list --compartment-id "$LZ_CMP_ID" --display-name "$STACK_NAME" \
    --lifecycle-state ACTIVE --query 'data[0].id' --raw-output 2>/dev/null | grep -v '^null$' || true
}

variables_json() {
  # tenancy_ocid/region ORM tự truyền, nhưng khai báo rõ để stack chạy độc lập
  jq -n --arg t "$TENANCY_OCID" --arg r "$REGION" --arg lz "$LZ_CMP_ID" \
        --arg b "$BASTION_CIDRS" --arg bud "$BUDGET" --arg fw "$HUB_FW" --arg fwr "$HUB_FW_ROUTING" --arg kn "$KEEP_SPOKE_NAT" \
    '{tenancy_ocid:$t, region:$r, lz_compartment_id:$lz, bastion_client_cidrs:$b, budget_monthly_amount:$bud,
      enable_hub_firewall:$fw, hub_firewall_routing:$fwr, keep_spoke_natgw:$kn}'
}

set_fw() { # $1 = enable, $2 = routing, $3 = giữ NAT spoke (bước chuyển tiếp)
  HUB_FW=$1; HUB_FW_ROUTING=$2; KEEP_SPOKE_NAT=${3:-false}
  printf 'HUB_FW=%s\nHUB_FW_ROUTING=%s\nKEEP_SPOKE_NAT=%s\n' "$1" "$2" "$KEEP_SPOKE_NAT" > "$OUT/hub-fw.env"
  echo ">> Hub firewall: enable=$1 routing=$2"
}

upsert_stack() {
  package
  local id; id=$(stack_id)
  variables_json > "$OUT/orm-vars.json"
  if [[ -z "$id" ]]; then
    echo ">> Tạo ORM stack $STACK_NAME"
    id=$(oci_ resource-manager stack create --compartment-id "$LZ_CMP_ID" --display-name "$STACK_NAME" \
      --description "LZ core (compartment, IAM, network, security) - Terraform module tự viết" \
      --config-source "$ZIP" --working-directory "$WORKDIR" --terraform-version "1.5.x" \
      --variables "file://$OUT/orm-vars.json" --freeform-tags '{"owner":"tndat"}' \
      --wait-for-state ACTIVE --query 'data.id' --raw-output)
  else
    echo ">> Cập nhật ORM stack $STACK_NAME"
    oci_ resource-manager stack update --stack-id "$id" --config-source "$ZIP" --working-directory "$WORKDIR" \
      --variables "file://$OUT/orm-vars.json" --force >/dev/null
  fi
  echo "$id" > "$OUT/stack-id"
  echo ">> Stack: $id"
}

run_job() { # $1 = plan|apply|destroy
  local id; id=$(cat "$OUT/stack-id" 2>/dev/null || stack_id)
  local job
  case "$1" in
    plan)    job=$(oci_ resource-manager job create-plan-job --stack-id "$id" --display-name "plan-$(date +%Y%m%d-%H%M%S)" --query 'data.id' --raw-output) ;;
    apply)   job=$(oci_ resource-manager job create-apply-job --stack-id "$id" --execution-plan-strategy AUTO_APPROVED --display-name "apply-$(date +%Y%m%d-%H%M%S)" --query 'data.id' --raw-output) ;;
    destroy) job=$(oci_ resource-manager job create-destroy-job --stack-id "$id" --execution-plan-strategy AUTO_APPROVED --display-name "destroy-$(date +%Y%m%d-%H%M%S)" --query 'data.id' --raw-output) ;;
  esac
  echo ">> Job $1: $job"
  local st
  while :; do
    st=$(oci_ resource-manager job get --job-id "$job" --query 'data."lifecycle-state"' --raw-output)
    [[ "$st" == SUCCEEDED || "$st" == FAILED || "$st" == CANCELED ]] && break
    printf '.'; sleep 15
  done; echo
  oci_ resource-manager job get-job-logs-content --job-id "$job" --query data --raw-output > "$OUT/job-$1.log" || true
  echo ">> Job $1 => $st (log: $OUT/job-$1.log)"
  grep -E "^(Plan|Apply complete|Destroy complete)|Error" "$OUT/job-$1.log" | tail -15 || true
  [[ "$st" == SUCCEEDED ]]
}

outputs() {
  local id; id=$(cat "$OUT/stack-id" 2>/dev/null || stack_id)
  oci_ resource-manager stack get-stack-tf-state --stack-id "$id" --file "$OUT/lz-core.tfstate" >/dev/null
  jq '.outputs | with_entries(.value = .value.value)' "$OUT/lz-core.tfstate" > "$OUT/lz-core-outputs.json"
  echo ">> Outputs: $OUT/lz-core-outputs.json"
}

case "${1:-up}" in
  package) package ;;
  plan)    upsert_stack; run_job plan ;;
  up)      upsert_stack; run_job plan && run_job apply && outputs ;;
  apply)   run_job apply && outputs ;;
  outputs) outputs ;;
  destroy) run_job destroy ;;
  fw-on)   set_fw true false;     upsert_stack; run_job apply || exit 1; outputs
           set_fw true true true; upsert_stack; run_job apply || exit 1; outputs
           set_fw true true;      upsert_stack; run_job apply || exit 1; outputs ;;
  fw-off)  set_fw true false;  upsert_stack; run_job apply || exit 1; outputs
           set_fw false false; upsert_stack; run_job apply || exit 1; outputs ;;
  *) echo "usage: $0 package|plan|up|apply|outputs|destroy|fw-on|fw-off"; exit 2 ;;
esac
