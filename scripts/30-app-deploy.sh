#!/usr/bin/env bash
# Triển khai stack ứng dụng (app-aims) bằng Terraform CLI, state ở Object Storage.
# Đầu vào: scripts/out/lz-core-outputs.json (do 20-orm-deploy.sh outputs sinh ra).
#   ./30-app-deploy.sh plan | apply | destroy | output
set -euo pipefail
cd "$(dirname "$0")"
source ./lz.env

APP="${APP:-app-aims}"
STACK_DIR="$(cd ../terraform/stacks/$APP && pwd)"
OUT="$(pwd)/out"
SSH_PUB="${SSH_PUB:-$HOME/.ssh/id_ed25519.pub}"
ADMIN_CIDR="${ADMIN_CIDR:-$(curl -s -m 5 https://checkip.amazonaws.com)/32}"

[ -f "$OUT/lz-core-outputs.json" ] || ./20-orm-deploy.sh outputs

cat > "$STACK_DIR/backend.hcl" <<EOF
bucket              = "$STATE_BUCKET"
namespace           = "$OS_NAMESPACE"
key                 = "$APP/terraform.tfstate"
region              = "$REGION"
config_file_profile = "$OCI_CLI_PROFILE"
EOF

jq -n --arg r "$REGION" --arg ssh "$(cat "$SSH_PUB")" --arg cidr "$ADMIN_CIDR" \
      --slurpfile o "$OUT/lz-core-outputs.json" \
  '{region:$r, ssh_public_key:$ssh, admin_cidrs:[$cidr], workload_landing:$o[0].workload_landing}' \
  > "$STACK_DIR/generated.auto.tfvars.json"

cd "$STACK_DIR"
terraform init -input=false -reconfigure -backend-config=backend.hcl >/dev/null
case "${1:-plan}" in
  plan)    terraform plan -input=false ;;
  apply)   terraform apply -input=false -auto-approve ;;
  destroy) terraform destroy -input=false -auto-approve ;;
  output)  terraform output ;;
  *) echo "usage: $0 plan|apply|destroy|output"; exit 2 ;;
esac
