#!/usr/bin/env bash
# SSH vào worker node OKE (private) qua tunnel SOCKS của OCI Bastion (43-bastion-socks.sh).
#   TARGET_IP=10.157.4.x ./41-bastion-ssh.sh             # mở shell
#   ./41-bastion-ssh.sh 'sudo crictl ps'                  # mặc định: worker đầu tiên
set -euo pipefail
cd "$(dirname "$0")"
source ./lz.env
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
SOCKS="${SOCKS:-1080}"
TARGET_USER="${TARGET_USER:-opc}"
if [ -z "${TARGET_IP:-}" ]; then
  NP=$(cd ../terraform/stacks/app-aims && terraform output -raw oke_cluster_id)
  TARGET_IP=$(oci --profile "$OCI_CLI_PROFILE" --region "$REGION" ce node-pool list \
    --compartment-id "$(jq -r '.workload_landing["aims-prod"].project_compartment_id' out/lz-core-outputs.json)" \
    --cluster-id "$NP" --query 'data[0].id' --raw-output | xargs -I{} oci --profile "$OCI_CLI_PROFILE" --region "$REGION" \
    ce node-pool get --node-pool-id {} --query 'data.nodes[0]."private-ip"' --raw-output)
fi
./43-bastion-socks.sh up
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    -o ProxyCommand="nc -X 5 -x 127.0.0.1:$SOCKS %h %p" "$TARGET_USER@$TARGET_IP" "$@"
