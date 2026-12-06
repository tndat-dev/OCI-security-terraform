#!/usr/bin/env bash
# Tunnel SOCKS5 127.0.0.1:$SOCKS qua OCI Bastion ở hub (phiên DYNAMIC port forwarding,
# theo add-on oci-bastion của OCI OE LZ). Dùng cho kubectl/helm tới Kubernetes API private
# và SSH tới worker: laptop -> Bastion (sn-lzp-hub-mgmt) -> [FW-INT khi Hub A] -> DRG -> spoke.
#   ./43-bastion-socks.sh up       # mở (tái dùng nếu tunnel còn sống), TTL phiên 3h
#   ./43-bastion-socks.sh down     # đóng tunnel
#   ./43-bastion-socks.sh status
set -euo pipefail
cd "$(dirname "$0")"
source ./lz.env
SOCKS="${SOCKS:-1080}"
KDIR=out/bastion; mkdir -p "$KDIR"; chmod 700 "$KDIR"
alive() { pgrep -f -- "-D 127.0.0.1:$SOCKS" >/dev/null && nc -z 127.0.0.1 "$SOCKS" 2>/dev/null; }

case "${1:-up}" in
  status) alive && echo ">> SOCKS 127.0.0.1:$SOCKS đang mở (session $(cat "$KDIR/socks.sid" 2>/dev/null))" || { echo ">> SOCKS chưa mở"; exit 1; } ;;
  down)   pkill -f -- "-D 127.0.0.1:$SOCKS" || true; echo ">> Đã đóng SOCKS" ;;
  up)
    if alive; then echo ">> Tái dùng SOCKS 127.0.0.1:$SOCKS" >&2; exit 0; fi
    pkill -f -- "-D 127.0.0.1:$SOCKS" || true
    BASTION_ID=$(jq -r '.security.bastion_id' out/lz-core-outputs.json)
    [ -f "$KDIR/session_key" ] || ssh-keygen -q -t rsa -b 4096 -N '' -f "$KDIR/session_key"
    echo ">> Tạo phiên Bastion dynamic port forwarding (SOCKS5, TTL 3h)" >&2
    SID=$(oci --profile "$OCI_CLI_PROFILE" --region "$REGION" bastion session \
      create-session-create-dynamic-port-forwarding-session-target-resource-details \
      --bastion-id "$BASTION_ID" --display-name "socks-$(date +%H%M%S)" \
      --key-details "$(jq -n --arg k "$(cat "$KDIR/session_key.pub")" '{publicKeyContent:$k}')" \
      --session-ttl-in-seconds 10800 \
      --wait-for-state SUCCEEDED --query 'data.resources[0].identifier' --raw-output 2>/dev/null)
    echo "$SID" > "$KDIR/socks.sid"; echo ">> Session: $SID" >&2
    # Phiên vừa SUCCEEDED đôi khi chưa nhận khóa ngay (Permission denied) -> thử lại
    for i in 1 2 3 4 5 6; do
      ssh -i "$KDIR/session_key" -o StrictHostKeyChecking=accept-new -o ExitOnForwardFailure=yes \
          -o ServerAliveInterval=30 -o LogLevel=ERROR \
          -N -f -D "127.0.0.1:$SOCKS" -p 22 "$SID@host.bastion.$REGION.oci.oraclecloud.com" && break
      echo ">> Bastion chưa sẵn sàng, thử lại sau 10s ($i/6)" >&2; sleep 10
    done
    sleep 2; alive && echo ">> SOCKS 127.0.0.1:$SOCKS sẵn sàng" >&2 ;;
  *) echo "usage: $0 up|down|status"; exit 2 ;;
esac
