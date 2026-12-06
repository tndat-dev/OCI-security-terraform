#!/usr/bin/env bash
# Cài AIMS lên cụm OKE của stack app-aims (API private, đi qua OCI Bastion SOCKS).
# Thứ tự (theo Programming/k8s/oci/README.md của repo AIMS, đã chỉnh cho LZ):
#   kubeconfig -> namespace/storageclass -> operator CloudNativePG
#   -> secret từ OCI Vault -> PostgreSQL HA -> AIMS (helm) -> ingress-nginx (Private LB)
#   Lab KHÔNG chạy Kafka/Strimzi (giảm chi phí, đơn giản hóa): các service tự tắt Kafka khi
#   không có chứng chỉ TLS; luồng sự kiện order -> inventory -> payment không hoạt động.
#   -> Ingress -> seed dữ liệu demo -> ghi IP Private LB cho Public LB (30-app-deploy.sh apply)
#   ./31-aims-k8s.sh            # toàn bộ (chạy lại được, idempotent)
#   ./31-aims-k8s.sh kubeconfig # chỉ tạo kubeconfig (out/kubeconfig-aims-prod)
set -euo pipefail
cd "$(dirname "$0")"
source ./lz.env
export PATH="$PATH:/snap/bin"

WL="${WL:-aims-prod}"
AIMS_REPO="${AIMS_REPO:-$HOME/An-Internet-Media-Store}"
M="$AIMS_REPO/Programming/k8s/oci"        # manifest OCI gốc của AIMS
CHART="$AIMS_REPO/Programming/k8s/aims-chart"
K="$(cd ../k8s/aims-oke && pwd)"          # phần bổ sung riêng cho LZ
OUT="$(pwd)/out"; SOCKS="${SOCKS:-1080}"
APP_DIR="$(cd ../terraform/stacks/app-aims && pwd)"
export KUBECONFIG="$OUT/kubeconfig-$WL"
O() { oci --profile "$OCI_CLI_PROFILE" --region "$REGION" "$@"; }
L() { jq -r --arg w "$WL" ".workload_landing[\$w].$1" "$OUT/lz-core-outputs.json"; }
tfo() { (cd "$APP_DIR" && terraform output -raw "$1"); }
log() { echo ">> $*" >&2; }

kubeconfig() {
  ./43-bastion-socks.sh up
  O ce cluster create-kubeconfig --cluster-id "$(tfo oke_cluster_id)" --file "$KUBECONFIG" \
    --token-version 2.0.0 --kube-endpoint PRIVATE_ENDPOINT --overwrite >/dev/null
  # kubectl/helm tới API private qua tunnel SOCKS của Bastion
  kubectl config set-cluster "$(kubectl config view -o jsonpath='{.clusters[0].name}')" \
    --proxy-url="socks5://127.0.0.1:$SOCKS" >/dev/null
  chmod 600 "$KUBECONFIG"
  log "kubeconfig: $KUBECONFIG"; kubectl get nodes -o wide
}

vault_secret() { # $1 = tên secret trong OCI Vault
  O secrets secret-bundle get-secret-bundle-by-name --vault-id "$(L vault_id)" --secret-name "$1" \
    --query 'data."secret-bundle-content".content' --raw-output | base64 -d
}

deploy() {
  kubeconfig
  kubectl wait nodes --all --for=condition=Ready --timeout=20m

  log "Namespace (bỏ kafka, strimzi-system) + StorageClass (paravirtualized + CMK)"
  python3 - "$M/00-namespaces.yaml" <<'PY' | kubectl apply -f -
import sys
docs = open(sys.argv[1]).read().split("\n---\n")
print("\n---\n".join(d for d in docs if not any(f"name: {n}\n" in d for n in ("kafka", "strimzi-system"))))
PY
  sed "s#__KMS_KEY_ID__#$(L master_key_id)#" "$K/storageclass.yaml" | kubectl apply -f -

  log "Operator: CloudNativePG 0.29.0"
  helm repo add cnpg https://cloudnative-pg.github.io/charts --force-update >/dev/null
  helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx --force-update >/dev/null
  helm repo update >/dev/null
  helm upgrade --install cnpg cnpg/cloudnative-pg --version 0.29.0 -n cnpg-system --wait --timeout 10m

  log "Secret từ OCI Vault (không ghi ra đĩa)"
  local db_pass dj
  db_pass=$(vault_secret "${WL}-db-password")
  dj=$(vault_secret "${WL}-django-secret-key" | base64 -w0)
  kubectl -n data create secret generic aims-db-owner --type=kubernetes.io/basic-auth \
    --from-literal=username=aims_admin --from-literal=password="$db_pass" --dry-run=client -o yaml | kubectl apply -f - >/dev/null

  log "PostgreSQL HA (3 instance, CloudNativePG)"
  kubectl apply -f "$K/postgres-cluster.yaml"
  kubectl wait --for=condition=Ready cluster/aims-postgres -n data --timeout=25m
  # Chart AIMS luôn mount 2 secret Kafka => tạo secret RỖNG: không có file chứng chỉ
  # thì service tự tắt Kafka (probe /api/health/ không phụ thuộc Kafka).
  for s in aims-services aims-kafka-cluster-ca-cert; do
    kubectl -n aims create secret generic "$s" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  done

  local lb_ip db_url
  lb_ip=$(tfo lb_public_ip)
  db_url="postgresql://aims_admin:$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1],safe=""))' "$db_pass")@aims-postgres-rw.data.svc.cluster.local:5432/aims_admin"
  kubectl -n aims create secret generic aims-runtime \
    --from-literal=DATABASE_URL="$db_url" --from-literal=DJANGO_SECRET_KEY="$dj" \
    --from-literal=DJANGO_DEBUG=false --from-literal=DJANGO_ALLOWED_HOSTS='*' \
    --from-literal=CORS_ALLOWED_ORIGINS="http://$lb_ip,https://$lb_ip" \
    --from-literal=PAYPAL_SANDBOX=true \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  unset db_pass dj db_url

  log "AIMS (helm, image pin theo digest)"
  helm upgrade --install aims "$CHART" -n aims -f "$M/30-aims-values.yaml" -f "$K/aims-values.yaml" \
    --wait --timeout 15m

  log "ingress-nginx 4.15.1 -> Private LB ở subnet app-lb"
  sed -e "s#__APP_LB_SUBNET_ID__#$(L app_lb_subnet_id)#" -e "s#__APP_LB_NSG_ID__#$(L app_lb_nsg_id)#" \
      -e "s#__WORKLOAD__#$WL#" "$K/ingress-nginx-values.yaml" > "$OUT/ingress-nginx-values.$WL.yaml"
  helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx --version 4.15.1 -n ingress-system \
    -f "$M/31-ingress-nginx-values.yaml" -f "$OUT/ingress-nginx-values.$WL.yaml" --wait --timeout 15m
  kubectl apply -f "$M/32-aims-ingress.yaml"

  local ip=""
  for _ in $(seq 1 60); do
    ip=$(kubectl -n ingress-system get svc ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
    [ -n "$ip" ] && break; sleep 10
  done
  [ -n "$ip" ] || { log "Private LB chưa có IP"; exit 1; }
  log "Private LB: $ip"
  jq -n --arg ip "$ip" '{private_lb_ip: $ip}' > "$APP_DIR/private-lb.auto.tfvars.json"

  seed
  log "Gắn Private LB vào Public LB: ./30-app-deploy.sh apply"
}

seed() {
  log "Seed catalog + inventory (UUID cố định, upsert => chạy lại được)"
  local svc pod
  for svc in catalog inventory; do
    pod=$(kubectl -n aims get pod -l "app.kubernetes.io/name=$svc-service" -o jsonpath='{.items[0].metadata.name}')
    kubectl -n aims exec -i "$pod" -- sh -c 'cat > /tmp/seed_catalog.py' < "$M/seed_catalog.py"
    kubectl -n aims exec "$pod" -- python /tmp/seed_catalog.py "$svc"
  done
}

case "${1:-deploy}" in
  kubeconfig) kubeconfig ;;
  deploy)     deploy ;;
  seed)       kubeconfig >/dev/null; seed ;;
  *) echo "usage: $0 [deploy|kubeconfig|seed]"; exit 2 ;;
esac
