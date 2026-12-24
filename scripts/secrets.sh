#!/usr/bin/env bash
# Create the two out-of-band secrets the ArgoCD application references.
#
# ArgoCD manages everything EXCEPT secrets (a placeholder in git would be
# continuously self-healed over the real values, and secrets must never be
# committed). This script reads the local gitignored .secrets file and
# creates:
#
#   spoke/pullsecret             kubernetes.io/dockerconfigjson
#   spoke/spoke-bmc-credentials  Opaque (username/password for the iDRAC)
#
# Usage:
#   cp .secrets.example .secrets && edit  # (defaults: root/redhat)
#   chmod 600 .secrets
#   export KUBECONFIG=/path/to/hub-kubeconfig
#   ./scripts/secrets.sh
#   ./scripts/secrets.sh --delete         # remove both secrets
set -euo pipefail

KUBECONFIG="${KUBECONFIG:-${KUBECONFIG_PATH:-}}"
: "${KUBECONFIG:?Set KUBECONFIG or KUBECONFIG_PATH}"
export KUBECONFIG

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECRETS_FILE="${ROOT}/.secrets"
NS="spoke"

if [[ "${1:-}" == "--delete" ]]; then
  kubectl delete secret -n "$NS" pullsecret spoke-bmc-credentials --ignore-not-found
  exit 0
fi

[[ -f "$SECRETS_FILE" ]] || {
  echo "Missing $SECRETS_FILE. Copy .secrets.example to .secrets and fill in." >&2
  exit 1
}
# shellcheck disable=SC1090
source "$SECRETS_FILE"

: "${BMH_USERNAME:?BMH_USERNAME not set in .secrets}"
: "${BMH_PASSWORD:?BMH_PASSWORD not set in .secrets}"

# Pull secret: explicit value from .secrets, else fall back to the local
# docker config (~/.docker/config.json) which carries auths for quay.io,
# registry.redhat.io and the disconnected registry 192.168.1.21:5000.
PULLSECRET_JSON="${PULLSECRET_JSON:-}"
if [[ -z "$PULLSECRET_JSON" && -f "$HOME/.docker/config.json" ]]; then
  PULLSECRET_JSON="$(cat "$HOME/.docker/config.json")"
fi
[[ -n "$PULLSECRET_JSON" ]] || { echo "No pull secret: set PULLSECRET_JSON in .secrets" >&2; exit 1; }

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# idempotent create-or-update
kubectl create secret generic pullsecret \
  -n "$NS" \
  --from-literal=".dockerconfigjson=${PULLSECRET_JSON}" \
  --type=kubernetes.io/dockerconfigjson \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic spoke-bmc-credentials \
  -n "$NS" \
  --from-literal="username=${BMH_USERNAME}" \
  --from-literal="password=${BMH_PASSWORD}" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Secrets in namespace ${NS}:"
kubectl get secret -n "$NS" pullsecret spoke-bmc-credentials
echo
echo "NOTE: ArgoCD does not manage these secrets; deleting them here stops"
echo "the deployment from working but git stays secret-free."
