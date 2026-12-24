#!/usr/bin/env bash
# Show the live deployment status of the spoke (hub side).
#
#   export KUBECONFIG=/path/to/hub-kubeconfig
#   ./scripts/status.sh
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-${KUBECONFIG_PATH:-}}"
: "${KUBECONFIG:?Set KUBECONFIG or KUBECONFIG_PATH}"
NS="spoke"

echo "=== ClusterDeployment / AgentClusterInstall ==="
kubectl get clusterdeployment,agentclusterinstall -n "$NS" 2>/dev/null
echo
echo "=== InfraEnv (ISO) ==="
kubectl get infraenv -n "$NS" -o wide 2>/dev/null
echo
echo "=== BareMetalHost ==="
kubectl get baremetalhost -n "$NS" -o wide 2>/dev/null
echo
echo "=== Agents ==="
kubectl get agents -n "$NS" -o wide 2>/dev/null
echo
echo "=== Install progress ==="
kubectl get agentclusterinstall -n "$NS" -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Completed")].message}{"\n"}{end}' 2>/dev/null
echo
echo "=== Spoke kubeconfig (after install) ==="
kubectl get secret -n "$NS" | grep -E "kubeconfig|admin" || true
