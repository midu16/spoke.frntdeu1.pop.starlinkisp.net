# Spoke Deployment — SNO Spoke (Agent-based, "sno-seed")

Agent-based (baremetal-as-a-service) single-node spoke deployment. The
kustomization in `sno-spoke-deployment/` applies the full lifecycle:

| file | purpose | sync-wave |
|------|---------|-----------|
| `00_namespace.yaml` | namespace `sno-seed` | 0 |
| `01_pullsecret.yaml` | pull secret (see **Secrets** below) | 1 |
| `02_extra_manifests.yaml` | `extra-manifests` ConfigMap (node tuning, disconnected catalog, etc.) | 1 |
| `03_agentclusterinstall.yaml` | `AgentClusterInstall` (cluster networking) | 2 |
| `04_clusterdeployment.yaml` | `ClusterDeployment` | 4 |
| `05_infraenv.yaml` | `InfraEnv` (image + SSH key) | 4 |
| `06_bmh.yaml` | BMC Secret + `BareMetalHost` | 5/6 |

All `oc` calls use `--kubeconfig`.

## Target node (this environment)

| property | value |
|----------|-------|
| provisioned IP | `192.168.1.134` (network `192.168.1.0/24`) |
| BMC (iDRAC) host | `192.168.1.229` (same `/24`, reachable) |
| BMC URL | `redfish-virtualmedia://192.168.1.229:9000/redfish/v1/Systems/System.Embedded.1` |
| BMC user / pass |  |
| Hardware | Dell PowerEdge R630, serial `CN747517460249` |
| Boot (provisioning) MAC | `7c:d3:aa:48:c6:4e` — from Redfish `Managers/iDRAC.Embedded.1/EthernetInterfaces/1` |

The boot MAC was collected live from the BMC via Redfish (`curl` with Basic
auth); the BMC works even while the host is powered off.

## Prerequisites (on the seed/hub cluster)

The kustomization applies bare manifests — it assumes these already exist:

* `hive.openshift.io` + `agent-install.openshift.io` CRDs installed (Hive/ARO
  Operator + agent-install-operator).
* An imageSetRef `openshift-v4.21.8-disconnected` exists (referenced by
  `03_agentclusterinstall.yaml`).
* A `ConfigMap` named **`extra-manifests`** in namespace `sno-seed` — this is
  the `manifestsConfigMapRef` of the `AgentClusterInstall` and is **not** part
  of the kustomization (it is applied separately).

## Secrets handling (never commit secrets)

Two secrets are required by this deployment and must **not** be committed:

1. **Pull secret** — disconnected-registry `.dockerconfigjson` used by
   `InfraEnv`/`ClusterDeployment` to pull images.
2. **BMC credentials** — `root`/`redhat` used by the `BareMetalHost` to talk to
   the iDRAC (base64-encoded in a Secret).

The manifests shipped in the repo contain **placeholder / empty values only**:

* `01_pullsecret.yaml` ships `{"auths":{}}` (will fail image pull until
  replaced).
* `06_bmh.yaml` ships an empty BMC Secret (`username: ""`, `password: ""`).

### Runtime injection (recommended)

`scripts/deploy.sh` reads the **gitignored** `.secrets` file, base64-encodes the
values, and injects them at apply time. Nothing secret is ever written to git.

```bash
cp .secrets.example .secrets          # then edit .secrets
chmod 600 .secrets                    # keep it local

export KUBECONFIG=/path/to/kubeconfig
./scripts/deploy.sh                   # apply + inject + verify
./scripts/deploy.sh --dry-run         # preview the injected values, no apply
./scripts/deploy.sh --prune           # delete all spoke resources
```

`.secrets` is listed in `.gitignore`; `.secrets.example` is the committed
template.

### Why not just commit the secret?

* If the repo is (or becomes) public, credentials are irrecoverably leaked.
* Base64 is **encoding**, not encryption — trivially reversible.

Prefer a real secret manager for production (Kubernetes External Secrets Operator,
HashiCorp Vault, SOPS+age, ArgoCD Sealed Secrets, or cluster-side secrets synced
from the hub via `cluster-secrets`).

## Notes / caveats

* `02_extra_manifests.yaml` is a single `ConfigMap` whose `data:` keys are
  filenames of embedded manifests (MachineConfigs, ConfigMaps, etc.).
* `bootMACAddress` must match the NIC that does the provisioning boot; verify
  against your BMC if provisioning fails.
* To enable cold inspection, set the BMH annotation
  `inspect.metal3.io: enabled`.
