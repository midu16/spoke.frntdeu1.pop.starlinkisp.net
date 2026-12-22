#!/usr/bin/env bash
# Deploy the SNO spoke (agent-based, "sno-seed") for this environment.
#
# Secrets (BMC root/redhat + OpenShift pull secret) are base64-encoded and
# injected at RUNTIME from the local, gitignored .secrets file. They are
# never committed to the repo.
#
# Usage:
#   cp .secrets.example .secrets   # then edit .secrets
#   chmod 600 .secrets
#   export KUBECONFIG=/path/to/kubeconfig
#   ./scripts/deploy.sh             # apply + inject + wait
#   ./scripts/deploy.sh --prune     # apply + inject + wait, then prune
#   ./scripts/deploy.sh --dry-run   # show the injected secrets, do not apply
#
# Prerequisites (see README):
#   * hive + agent-install CRDs installed on the seed cluster
#   * an imageSetRef named openshift-v4.21.8-disconnected exists (AgentClusterInstall)
#   * a ConfigMap named "extra-manifests" exists in namespace "sno-seed"
set -euo pipefail

KUBECONFIG="${KUBECONFIG:-${KUBECONFIG_PATH:-}}"
: "${KUBECONFIG:?Set KUBECONFIG or KUBECONFIG_PATH}"
if [[ ! -s "$KUBECONFIG" ]]; then
  echo "Kubeconfig not found or empty: $KUBECONFIG" >&2
  exit 1
fi
export KUBECONFIG
if ! oc --kubeconfig="$KUBECONFIG" config view --minify >/dev/null 2>&1; then
  echo "Kubeconfig is incomplete/unusable: $KUBECONFIG" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEPLOY_DIR="${ROOT}/sno-spoke-deployment"
SECRETS_FILE="${ROOT}/.secrets"
DRY_RUN=false
PRUNE=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --prune)   PRUNE=true ;;
    *) echo "Unknown arg: $arg" >&2; exit 2 ;;
  esac
done

[[ -f "$SECRETS_FILE" ]] || {
  echo "Missing $SECRETS_FILE. Copy .secrets.example to .secrets and fill it in." >&2
  exit 1
}
# shellcheck disable=SC1090
source "$SECRETS_FILE"

# --- base64 encode secrets (kubectl/base64) ---
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
BMH_USERNAME_B64="$(b64 "${BMH_USERNAME:-}")"
BMH_PASSWORD_B64="$(b64 "${BMH_PASSWORD:-}")"
PULLSECRET_JSON_B64="$(printf '%s' "${PULLSECRET_JSON:-}" | base64 | tr -d '\n')"

if [[ -z "$BMH_USERNAME_B64" || -z "$BMH_PASSWORD_B64" ]]; then
  echo "Error: BMH_USERNAME/BMH_PASSWORD not set in .secrets" >&2
  exit 1
fi
# Warn (but continue) if the pull secret is still an empty placeholder.
if [[ "$PULLSECRET_JSON" == "{}" ]]; then
  echo "Warning: pull secret is still the placeholder '{}'. Image pull may fail." >&2
fi

echo "=== Applying spoke manifests ==="
oc --kubeconfig="$KUBECONFIG" apply -k "$DEPLOY_DIR"

echo "=== Injecting the real pull secret ==="
# 01_pullsecret.yaml ships an empty placeholder; overwrite its .dockerconfigjson
# field with the base64 value from .secrets at runtime.
if [[ "$DRY_RUN" == "true" ]]; then
  echo "[dry-run] would patch pullsecret .dockerconfigjson from .secrets"
else
  cat <<EOF | oc --kubeconfig="$KUBECONFIG" apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: pullsecret
  namespace: sno-seed
type: kubernetes.io/dockerconfigjson
stringData:
  .dockerconfigjson: ${PULLSECRET_JSON}
EOF
fi

echo "=== Injecting BMC credentials into the baremetalhost secret ==="
# The BMH reads its BMC credentials from a Secret (credentialsName). The
# 06_bmh.yaml ships an EMPTY secret; re-apply with real base64 values.
{
  echo "---"
  echo "apiVersion: v1"
  echo "kind: Secret"
  echo "metadata:"
  echo "  name: sno-seed"
  echo "  namespace: sno-seed"
  echo "data:"
  echo "  username: ${BMH_USERNAME_B64}"
  echo "  password: ${BMH_PASSWORD_B64}"
  echo "type: Opaque"
} | oc --kubeconfig="$KUBECONFIG" apply -f -

if [[ "$DRY_RUN" == "true" ]]; then
  echo "=== [dry-run] values ==="
  echo "BMC address : redfish-virtualmedia://192.168.1.229:9000/redfish/v1/Systems/System.Embedded.1"
  echo "bootMACAddr : 7c:d3:aa:48:c6:4e (iDRAC.Embedded.1/EthernetInterfaces/1, Dell PowerEdge R630, serial CN747517460249)"
  echo "username    : ${BMH_USERNAME}  (base64=${BMH_USERNAME_B64})"
  echo "password    : ${BMH_PASSWORD}  (base64=${BMH_PASSWORD_B64})"
  echo "pullsecret  : ${PULLSECRET_JSON}"
  exit 0
fi

if [[ "$PRUNE" == "true" ]]; then
  echo "=== Pruning spoke resources ==="
  oc --kubeconfig="$KUBECONFIG" delete -k "$DEPLOY_DIR" --ignore-not-found
  oc --kubeconfig="$KUBECONFIG" delete secret -n sno-seed pullsecret --ignore-not-found
  oc --kubeconfig="$KUBECONFIG" delete secret -n sno-seed sno-seed --ignore-not-found
  exit 0
fi

echo "=== Verifying BareMetalHost provision state ==="
oc --kubeconfig="$KUBECONFIG" -n sno-seed get baremetalhost -o wide
oc --kubeconfig="$KUBECONFIG" -n sno-seed get baremetalhost -o \
  jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.provisioning.state}{" "}{.state}{"\n"}{end}'

echo "Done."
