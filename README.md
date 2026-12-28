# Spoke Deployment — `spoke` (Agent-based, ArgoCD-managed)

Agent-based (baremetal-as-a-service) single-node spoke deployment for the
`sno` hub cluster (`sno.frntdeu1.pop.starlinkisp.net`, 192.168.1.133).

The ArgoCD application `spoke` (see `argocd/application.yaml`) lives on the
hub in namespace `openshift-gitops` and continuously syncs
`spoke-deployment/` from this repository (automated, self-heal, no prune).

| file | purpose | sync-wave |
|------|---------|-----------|
| `00_namespace.yaml` | namespace `spoke` | 0 |
| `01_nmstateconfig.yaml` | `NMStateConfig` (live CRD casing) — static node IP **192.168.1.134** | 1 |
| `02_extra_manifests.yaml` | `extra-manifests` ConfigMap (day-2 manifests) | 1 |
| `03_agentclusterinstall.yaml` | `AgentClusterInstall` (networking, image set) | 2 |
| `04_clusterdeployment.yaml` | `ClusterDeployment` | 4 |
| `05_infraenv.yaml` | `InfraEnv` (ISO build, SSH key, registry CA) | 4 |
| `06_bmh.yaml` | `BareMetalHost` (BMC + boot config) | 6 |

## Target node (real environment — collected via iDRAC Redfish)

| property | value |
|----------|-------|
| hardware | Dell PowerEdge R630, serial `CN747517460249` |
| CPU / RAM | 2× Intel Xeon E5-2680 v3 / 32 GiB |
| BMC (iDRAC8 fw 2.83.83.83) | `https://192.168.1.229` (Redfish on **443**) |
| BMC URL | `redfish-virtualmedia://192.168.1.229/redfish/v1/Systems/System.Embedded.1` |
| BMC user / pass | out-of-band secret `spoke/spoke-bmc-credentials` (see **Secrets**) |
| boot (provisioning) NIC | `NIC.Integrated.1-1-1`, MAC `14:23:F2:02:6D:1C` |
| node IP (static) | `192.168.1.134/24`, gw `192.168.1.1`, dns `192.168.1.22` (lab dnsmasq), `192.168.1.1` fallback |
| API/ingress VIPs | **none** — SNO user-managed networking. Live deploy-window adjudication (2026-12-28): the assisted-service controller rejected VIP pinning twice (`SpecSynced` InputError: same IP in `apiVIPs`+`ingressVIPs`; then unequal `apiVIPs`/`ingressVIPs` counts) — controller-side validation invisible to dry-runs. With `spec.networking.userManagedNetworking: true` (SNO default, authored explicitly) api and ingress both terminate on the static node IP **192.168.1.134**, exactly where the lab dnsmasq records and the hub `99-ztp-etc-hosts-spoke` MachineConfig point (INV-010); a second VIP would break that DNS contract |
| OS disk | PERC H330 Mini (HBA passthrough), `Disk.Bay.0` = 240GB WDC SSD → `/dev/sda` |
| BIOS boot mode | `Uefi` (switched from `Bios` via Redfish BIOS config job `JID_981333252987`, verified) |
| OpenShift version | **5.0.0-ec.6** via hub `ClusterImageSet` `openshift-v5.0.0-ec.6` — same release as the hub, zero skew (INV-011; the accepted 8/8 `hub_ready` contract; quay payload verified live, digest `sha256:1498822a…`). CONFIRMED against the LIVE hub 2026-12-28: `oc get clusterimageset` serves `openshift-v5.0.0-ec.6` with releaseImage `quay.io/openshift-release-dev/ocp-release:5.0.0-ec.6-x86_64` == hub `clusterversion` 5.0.0-ec.6 |
| NTP | `192.168.1.21` |
| disconnected registry | `192.168.1.21:5000` (self-signed `Registry CA`, trusted via `InfraEnv.spec.additionalTrustBundle`; OLM catalog `prega/prega-operator-index:v5.0-20260928T100604`) — **live finding (carried precondition)**: the registry cert carries no IP SAN (`CN=rock5b.offline.oxtechnix.lan`, DNS-SAN only), so the by-IP CatalogSource reference fails x509 hostname verification at pull time; day-2 OLM impact only, lab-infra remediation (cert reissue with IP SAN) escalated to the gatekeepers |
| cluster FQDN | `spoke.frntdeu1.pop.starlinkisp.net` (`api.spoke…` → `192.168.1.134` via /etc/hosts; the hub node ships the `99-ztp-etc-hosts-spoke` MachineConfig from the hub repo) |

MACs of all four onboard NICs (from
`/redfish/v1/Systems/System.Embedded.1/EthernetInterfaces`):

| NIC | MAC |
|-----|-----|
| `NIC.Integrated.1-1-1` (boot/provisioning) | `14:23:F2:02:6D:1C` |
| `NIC.Integrated.1-2-1` | `14:23:F2:02:6D:1D` |
| `NIC.Integrated.1-3-1` | `14:23:F2:02:6D:1A` |
| `NIC.Integrated.1-4-1` | `14:23:F2:02:6D:1B` |

## Deploy (bootstrap order)

1. **Secrets** (one-time, out-of-band):

   ```bash
   # .secrets is gitignored and has NO committed template — create it by
   # hand (INV-004: zero secrets in git, not even placeholder defaults).
   cat > .secrets <<'EOF'
   BMH_USERNAME=<iDRAC user>
   BMH_PASSWORD=<iDRAC password>
   # PULL_SECRET_JSON='{"auths":{…}}'   # optional; else falls back to
   #                                     ~/.docker/config.json (needs auths
   #                                     for quay.io, registry.redhat.io
   #                                     and 192.168.1.21:5000)
   EOF
   chmod 600 .secrets
   export KUBECONFIG=/path/to/hub-kubeconfig
   ./scripts/secrets.sh
   ```

2. **ArgoCD application** (one-time):

   ```bash
   kubectl apply -f argocd/application.yaml
   ```

   ArgoCD syncs `spoke-deployment/` automatically from then on
   (`automated: {selfHeal: true, prune: false}`).

3. **Watch**:

   ```bash
   ./scripts/status.sh
   ```

   Flow: InfraEnv builds the full ISO → BMH registers + inspects (boots the
   discovery ISO via iDRAC virtual media) → agent binds to the cluster →
   install of OpenShift 5.0.0-ec.6 runs → `ClusterDeployment` becomes
   `Installed=true` → spoke kubeconfig secret appears in namespace `spoke`.

   Approve the agent if it stays pending:
   `kubectl -n spoke patch agent <name> -p '{"spec":{"approved":true}}' --type=merge`

## Secrets handling (never commit secrets)

Two secrets are required and must **not** be committed:

1. **Pull secret** — `spoke/pullsecret` (`kubernetes.io/dockerconfigjson`),
   used by `InfraEnv`/`ClusterDeployment`. Needs auths for `quay.io`,
   `registry.redhat.io` and `192.168.1.21:5000`.
2. **BMC credentials** — `spoke/spoke-bmc-credentials` (Opaque
   `username`/`password`) for the iDRAC at 192.168.1.229.

Both are created out-of-band by `scripts/secrets.sh` from the **gitignored**
`.secrets` file. The manifests in git only *reference* the secrets by name —
there are no placeholder Secret manifests in the kustomization (a placeholder
would be continuously self-healed over the real values by ArgoCD).

Git credentials: the ArgoCD application syncs over SSH
(`git@github.com:midu16/spoke.frntdeu1.pop.starlinkisp.net.git`) and
authenticates with the hub-side repository secret
`openshift-gitops/repo-spoke-frntdeu1-github`
(`argocd.argoproj.io/secret-type: repository`) — the same pattern as the
hub repo secret `repo-sno-frntdeu1-github`. **Rotation caveat:** the
deploy window provisioned it with the operator GitHub account key
because no spoke-scoped deploy key could be registered (rock5b's
`~/.ssh/id_ed25519` is the *sno* repo's deploy key and is rejected by
GitHub for this repo); rotate to a dedicated read-only deploy key for
this repository as soon as one can be registered. Never commit any
private key to git.

`.secrets` is listed in `.gitignore` (so is any `.secrets.example`), and
there is **no** committed template: operators create the file by hand with
the keys shown above, so no credential material — not even placeholder
defaults — ever lands in git.

## Prerequisites (on the hub)

* `hive.openshift.io`, `agent-install.openshift.io` and `metal3.io` CRDs —
  present (MCE + Hive + baremetal operators on the sno hub).
* `ClusterImageSet` `openshift-v5.0.0-ec.6` — authored by every converged
  `dept/hub-sN` branch and certified by the accepted 8/8 `hub_ready`
  ruling (releaseImage
  `quay.io/openshift-release-dev/ocp-release:5.0.0-ec.6-x86_64`, digest
  `sha256:1498822a…`). CONFIRMED LIVE 2026-12-28 (hub API
  https://192.168.1.133:6443 answers): `oc get clusterimageset` serves
  `openshift-v5.0.0-ec.6` — the name the ACI `imageSetRef` pins; the
  server-side dry-run passes the live admission chain against it.
* metal3 provisioning: the hub Provisioning CR uses
  `provisioningNetwork: Disabled` (single-NIC SNO hub; see hub repo
  `sno-hub-config/02_patch_provisioning.yaml`).
* Node is powered off and set to UEFI before provisioning; metal3 powers it
  on and drives inspection + install via the iDRAC.

## Validation (server-side dry-run, non-mutating)

Re-verify the whole stack against the live hub before any push window
(gate `sme_snapshot_valid hub_ready` must be open; run `oc` under
`./bin/deptctl gate slot`, `--request-timeout=60s`):

```bash
oc apply --dry-run=server -k spoke-deployment/
```

**Fresh-hub caveat:** while namespace `spoke` does not yet exist on the
hub (ArgoCD `CreateNamespace=true` + sync-wave 0 create it on first
sync), the six namespaced resources fail the *namespace admission gate*
(`Error from server (NotFound): namespaces "spoke" not found`) before any
schema/webhook validation — the Namespace object itself still validates.
That failure is a dry-run harness artifact, not a manifest defect. To
server-validate the namespaced resources without any live mutation,
retarget only the namespace in a rendered build:

```bash
oc kustomize spoke-deployment \
  | sed 's/namespace: spoke/namespace: default/g' > /tmp/spoke-dryrun.yaml
oc apply --dry-run=server -f /tmp/spoke-dryrun.yaml
```

All relevant validating webhooks (agentclusterinstall/agent/infraenv
validators, `baremetalhost.metal3.io`, clusterdeployment validators) are
cluster-wide (empty namespaceSelector — verified), so the evidence
carries; only 6× `metadata.namespace` + 1× `spec.clusterRef.namespace`
differ. Verified 2026-12-28 against the live hub (5.0.0-ec.6,
192.168.1.133): all seven resources pass the full admission chain,
including ACI `imageSetRef` resolution against the live ClusterImageSet
`openshift-v5.0.0-ec.6` (`ocp-release:5.0.0-ec.6-x86_64`).

**Dry-run limits (deploy-window lessons, 2026-12-28):** admission-time
dry-runs cannot see *controller-side* validations. Two live rejections
proved this: the `inspect.metal3.io=enabled` BMH annotation (rejected by
the `baremetalhost.metal3.io` admission webhook — this one IS dry-run
visible) and the ACI VIP pair rules (rejected only by the
assisted-service controller in `SpecSynced`, invisible to every dry-run
form). When the ACI shows `SpecSynced=False`, read the condition message
for the authoritative input error.

## Notes / caveats

* `bootMACAddress` must match the NIC that does the provisioning boot —
  verified against the BMC (`NIC.Integrated.1-1-1`).
* `02_extra_manifests.yaml` is a single `ConfigMap` whose `data:` keys are
  filenames of embedded manifests (MachineConfigs, CatalogSource, etc.).
* The `98-var-lib-containers-partitioned` MachineConfig targets `/dev/sda`
  (PERC H330 HBA passthrough). If the storage layout changes, verify via
  Redfish `/Systems/.../Storage` first.
* Disconnected-registry cert watch item (day-2 OLM only, live-re-verified
  2026-12-28 by spoke-s7-argocd-integrator-3 via `openssl s_client` from
  the jump host): the registry cert at `192.168.1.21:5000` is
  `CN=rock5b.offline.oxtechnix.lan`, issuer `Registry CA`, with a DNS-only
  SAN — **no IP SAN** — so the by-IP CatalogSource image
  (`192.168.1.21:5000/prega/...` in `02_extra_manifests.yaml`) fails x509
  hostname verification at pull time on the spoke even with the
  `InfraEnv.spec.additionalTrustBundle` CA trust. The install payload is
  unaffected (it comes from quay.io per the ClusterImageSet, and the tag
  resolves: manifest digest
  `sha256:1498822acf6f8698ad3d4c1e2871b8dba9cbf7cd64517ba242f3cd1a5ac8b558`).
  Lab-infra remediation: reissue the registry cert with an IP SAN.
  Same finding as spoke-s2 (independent openssl probe, gatekeeper-escalated).
* Lab DNS: the lab dnsmasq at 192.168.1.22 serves the specific spoke
  records (`api.spoke`/`api-int.spoke` → `192.168.1.134`, verified live
  2026-12-28); the hub node additionally ships the
  `99-ztp-etc-hosts-spoke` MachineConfig (INV-010: specific records, no
  wildcards). For human access to the spoke add to your workstation's
  hosts file:
  `192.168.1.134 api.spoke.frntdeu1.pop.starlinkisp.net api-int.spoke.frntdeu1.pop.starlinkisp.net`
