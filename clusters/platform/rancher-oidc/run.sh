#!/usr/bin/env bash
# Run this root with a short-lived Rancher API key made in code -- no API key
# clicked together in the UI, so it works on a fresh Rancher too (harvester#878, as LabUL stuttgart-things#5023).
#
#   ./run.sh check   # create the key, check it against /v3, delete it
#   ./run.sh plan
#   ./run.sh apply   # terraform apply: shows the plan and asks
#
# How: with the admin kubeconfig of platform (the cluster Rancher runs
# on) it creates a management.cattle.io/v3 Token for the local admin, with a
# random value and a 1h TTL, and hands `<name>:<value>` to the rancher2
# provider as RANCHER_TOKEN_KEY. The Token is deleted when the script exits,
# whatever happens. Works because token hashing is off on this Rancher
# (feature token-hashing: default false, not set; checked 2026-12-04); with hashing on, Rancher
# would store only a hash and the script stops at the check.
#
# The value never reaches the command line, a file or the output: it lives in
# this shell and goes to the API on stdin.
#
# Needs TF_VAR_oidc_client_id / TF_VAR_oidc_client_secret for plan and apply
# (README, "Apply").
set -euo pipefail
cd "$(dirname "$0")"

OP=${1:-plan}
case "$OP" in check|plan|apply) ;; *) echo "usage: $0 check|plan|apply" >&2; exit 2 ;; esac
if [ "$OP" != check ]; then
  : "${TF_VAR_oidc_client_id:?export TF_VAR_oidc_client_id (README)}"
  : "${TF_VAR_oidc_client_secret:?export TF_VAR_oidc_client_secret (README)}"
fi

# The admin kubeconfig: Rancher's own cluster, also this root's state backend.
export KUBECONFIG=${KUBECONFIG:-$HOME/.kube/platform.sthings.lab}
URL=$(sed -n 's|^ *default *= *"\(https://rancher[^"]*\)".*|\1|p' variables.tf)
[ -n "$URL" ] || { echo "no rancher_url default in variables.tf" >&2; exit 1; }

USER_ID=$(kubectl get users.management.cattle.io \
  -o jsonpath='{range .items[?(@.username=="admin")]}{.metadata.name}{end}')
[ -n "$USER_ID" ] || { echo "no Rancher user 'admin'" >&2; exit 1; }

NAME="tf-rancher-oidc-$(date +%s)"
VALUE=$(LC_ALL=C tr -dc 'a-z0-9' < /dev/urandom | head -c 54 || true)
[ "${#VALUE}" -eq 54 ] || { echo "could not generate a token value" >&2; exit 1; }

cleanup() {
  kubectl delete tokens.management.cattle.io "$NAME" --ignore-not-found > /dev/null || \
    echo "WARNING: could not delete Token $NAME -- delete it by hand" >&2
}
trap cleanup EXIT

kubectl create -f - > /dev/null <<EOF
apiVersion: management.cattle.io/v3
kind: Token
metadata:
  name: ${NAME}
  labels:
    authn.management.cattle.io/token-userId: ${USER_ID}
authProvider: local
description: "terraform rancher-oidc (harvester#878), deleted after the run"
isDerived: true
ttl: 3600000
token: ${VALUE}
userId: ${USER_ID}
userPrincipal:
  metadata:
    name: local://${USER_ID}
  displayName: Default Admin
  loginName: admin
  principalType: user
  provider: local
EOF

export RANCHER_TOKEN_KEY="${NAME}:${VALUE}"
unset VALUE

# Does Rancher accept it? CA: the same root the provider uses.
me=$(curl -s --cacert ../openbao/sthings-lab-root-ca.pem -H "Authorization: Bearer ${RANCHER_TOKEN_KEY}" \
  "${URL}/v3/users?me=true" | jq -r '.data[0].username // empty')
if [ "$me" != admin ]; then
  echo "Rancher did not accept the Token $NAME (got '${me:-nothing}')" >&2
  exit 1
fi
echo "Token $NAME accepted as ${me} (${USER_ID}); it is deleted on exit"

case "$OP" in
  check) ;;
  plan)  terraform init -input=false > /dev/null && terraform plan ;;
  apply) terraform init -input=false > /dev/null && terraform apply ;;
esac
