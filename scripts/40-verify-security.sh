#!/usr/bin/env bash
# Kiểm chứng các dịch vụ bảo mật của LZ bằng OCI CLI (chỉ đọc, trừ test Security Zone
# tạo thử bucket public — sẽ bị từ chối nếu Security Zone hoạt động đúng).
# Kết quả: scripts/out/verify-security.txt
set -uo pipefail
cd "$(dirname "$0")"
source ./lz.env
O=out/lz-core-outputs.json
oci_() { oci --profile "$OCI_CLI_PROFILE" --region "$REGION" "$@" 2>/dev/null; }
j() { jq -r "$1" "$O"; }

SEC=$(j '.compartment_ids.security'); PRJ=$(j '.compartment_ids["aims-prod-project"]')
REPORT=out/verify-security.txt; exec > >(tee "$REPORT") 2>&1
h() { printf '\n===== %s =====\n' "$1"; }

h "1. Compartments (cây tndat-lz-cmp)"
echo "$LZ_CMP_NAME"; j '.compartment_names | to_entries[] | "  \(.value)"' | sort

h "2. IAM: group / dynamic group / policy"
j '.group_names[], .dynamic_group_names[]'
oci_ iam policy list --compartment-id "$LZ_CMP_ID" --all --query 'data[].{n:name,stmts:length(statements)}' --output table

h "3. Cloud Guard target + recipe"
oci_ cloud-guard target get --target-id "$(j '.security.cloud_guard_target_id')" \
  --query 'data.{name:"display-name",state:"lifecycle-state",detectors:"target-detector-recipes"[]."display-name",responders:"target-responder-recipes"[]."display-name"}'
echo "-- Problems đang mở trong LZ:"
CMPS=$(jq -c --arg lz "$LZ_CMP_ID" '[.compartment_ids[]] + [$lz]' "$O")
oci_ cloud-guard problem list --compartment-id "$TENANCY_OCID" --compartment-id-in-subtree true --access-level ACCESSIBLE \
  --lifecycle-detail OPEN --all | jq -r --argjson c "$CMPS" \
  '.data.items[]? | select(."compartment-id" as $x | $c | index($x)) | "\(."risk-level")\t\(."detector-rule-id")\t\(."resource-name")"' | sort | uniq -c | head -30

h "4. Security Zone"
oci_ cloud-guard security-zone get --security-zone-id "$(j '.security.security_zone_ids.security')" \
  --query 'data.{name:"display-name",state:"lifecycle-state",recipe:"security-zone-recipe-id"}'
echo "-- Test: tạo bucket PUBLIC trong compartment security (phải bị chặn):"
oci --profile "$OCI_CLI_PROFILE" --region "$REGION" os bucket create --compartment-id "$SEC" \
  --name "sz-test-public-$(date +%s)" --public-access-type ObjectRead 2>&1 | grep -E '"code"|"message"|"name"' | head -3

h "5. Vault / Key / Secrets"
oci_ kms management vault get --vault-id "$(j '.security.vault_id')" --query 'data.{name:"display-name",type:"vault-type",state:"lifecycle-state"}'
oci_ kms management key get --key-id "$(j '.security.master_key_id')" \
  --endpoint "$(j '.security.vault_management_endpoint')" --query 'data.{name:"display-name",protection:"protection-mode",algo:"key-shape".algorithm,len:"key-shape".length,state:"lifecycle-state"}'
oci_ vault secret list --compartment-id "$SEC" --all --query 'data[].{name:"secret-name",state:"lifecycle-state"}' --output table

h "6. Bastion"
oci_ bastion bastion get --bastion-id "$(j '.security.bastion_id')" \
  --query 'data.{name:name,state:"lifecycle-state",allow:"client-cidr-block-allow-list",ttl:"max-session-ttl-in-seconds"}'

h "7. Vulnerability Scanning"
oci_ vulnerability-scanning host scan target list --compartment-id "$SEC" --all --query 'data.items[].{n:"display-name",s:"lifecycle-state"}' --output table
oci_ vulnerability-scanning host vulnerability list --compartment-id "$PRJ" --all \
  --query 'data.items[].{sev:severity,name:name,hosts:"impacted-hosts"}' --output json | jq -r '.[]? | "\(.sev)\t\(.hosts)\t\(.name)"' | sort | head -20

h "8. Logging (flow logs, LB, WAF)"
oci_ logging log list --log-group-id "$(j '.security.log_group_id')" --all --query 'data[].{n:"display-name",s:"lifecycle-state"}' --output table

h "9. Audit -> Object Storage (Service Connector)"
oci_ sch service-connector list --compartment-id "$SEC" --all --query 'data.items[].{n:"display-name",s:"lifecycle-state"}' --output table
oci_ os object list --bucket-name "$(j '.security.audit_archive_bucket')" --all --query 'data[].name' | jq -r '.[]?' | tail -3

h "10. Events + Notifications + Budget"
oci_ events rule list --compartment-id "$LZ_CMP_ID" --all --query 'data[].{n:"display-name",s:"lifecycle-state"}' --output table
oci_ budgets budget budget list --compartment-id "$TENANCY_OCID" --all --query "data[?\"display-name\"=='budget-tndat-lzp'].{n:\"display-name\",amount:amount,spent:\"actual-spend\"}" --output table

h "11. WAF"
oci_ waf web-app-firewall-policy list --compartment-id "$PRJ" --all --query 'data.items[].{n:"display-name",s:"lifecycle-state"}' --output table
h "12. OKE (cluster private, CMK, node pool)"
CL=$(oci_ ce cluster list --compartment-id "$PRJ" --lifecycle-state ACTIVE --query 'data[0].id' --raw-output)
oci_ ce cluster get --cluster-id "$CL" | jq '.data | {name, "kubernetes-version", type, "lifecycle-state",
  endpoint_public: ."endpoint-config"."is-public-ip-enabled", private_endpoint: .endpoints."private-endpoint",
  kms_key_set: (."kms-key-id" != null), cni: ."cluster-pod-network-options"[0]."cni-type"}'
NP=$(oci_ ce node-pool list --compartment-id "$PRJ" --cluster-id "$CL" --query 'data[0].id' --raw-output)
oci_ ce node-pool get --node-pool-id "$NP" | jq '.data | {name, shape: ."node-shape", cfg: ."node-shape-config",
  image: ."node-source-details"."image-id"[-12:], boot_kms_set: (."node-config-details"."kms-key-id" != null),
  pv_in_transit: ."node-config-details"."is-pv-encryption-in-transit-enabled",
  legacy_imds_disabled: ."node-metadata".areLegacyImdsEndpointsDisabled,
  nodes: [.nodes[] | {ip: ."private-ip", fd: ."fault-domain", state: ."lifecycle-state", public_ip: ."public-ip"}]}'
echo "-- Load balancer trong project (Public LB + Private LB do OKE tạo):"
oci_ lb load-balancer list --compartment-id "$PRJ" --all | jq -r '.data[] | "  \(."display-name")\tprivate=\(."is-private")\t\([."ip-addresses"[]."ip-address"]|join(","))\t\(."lifecycle-state")"'

echo; echo "Xong: $(date -Is)"
