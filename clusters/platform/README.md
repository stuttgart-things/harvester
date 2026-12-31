# PLATFORM.STHINGS.LAB

## OpenBao — the PKI this environment is moving to

The `sthings.lab` PKI is moving off the Vault on the `infra` cluster (which is
being switched off to free the hardware) onto an **OpenBao** on this cluster,
with cert-manager ordering certificates through **Kubernetes auth** instead of a
long-lived token.

**The steps that a human has to run — `bao operator init`, Terraform, revoking
the root token — are in [`openbao/README.md`](openbao/README.md).** Flux does
not and cannot do them.

| | |
|---|---|
| Deployment | `apps-platform.yaml` — the `apps/platform` bundle, component `../components/openbao` |
| Seal | `static`, key in `apps/openbao-static-seal.enc.yaml` |
| PKI / auth config | `openbao/` — Terraform via `vault-base-setup` |
| Runbook | [`openbao/README.md`](openbao/README.md) |
| Rehearsed on | `cicd-test3` — `stuttgart-things/clusters/labda/vsphere/cicd-test3/OPENBAO.md` |

> The new root CA is trusted by **nothing** until it is distributed — Ansible for
> VMs, Flux/Argo for clusters, across the whole harvester environment. Until
> that lands, certificates signed by it are valid and rejected everywhere. Only
> then does the `infra` Vault come down.

## ZITADEL — the lab IdP for sthings-portal

`https://zitadel.platform.sthings.lab` (#560, as in the vSphere labs since
stuttgart-things/stuttgart-things#4118).

| | |
|---|---|
| Deployment | `apps-platform.yaml`, component `../components/zitadel` (PostgreSQL on `local-path`) |
| Secrets | `apps/zitadel-secrets.enc.yaml` (Secret `zitadel-secrets`): `ZITADEL_MASTERKEY` -- **never changes**, it decrypts the data in PostgreSQL -- DB passwords, initial admin password |
| Admin | `zitadel-admin@zitadel.zitadel.platform.sthings.lab`, password `ZITADEL_ADMIN_PASSWORD` (`sops -d`), changed at the first login |
| Terraform | [`zitadel-config/`](zitadel-config/README.md): project, roles, the homerun2-dev portal's OIDC client, users |
| Backup | [`apps/zitadel-backup.yaml`](apps/zitadel-backup.yaml) (#575/#576): CronJob `zitadel-backup`, nightly 02:30 Europe/Berlin -- `pg_dump -Fc` (checked with `pg_restore --list`) plus the `zitadel-config` Terraform state to bucket `platform-zitadel-backup` on platform's MinIO (14 days) and, off-host, on homerun2-dev's MinIO (30 days, writer cannot delete; #753) -- rclone, one remote per target. **Not** in it: the masterkey (Git, SOPS) -- needed for any restore. Restore: [`zitadel-config/README.md`](zitadel-config/README.md#backup-and-restore) |

## When ZITADEL is down (503 on protected UIs)

**Symptom:** a UI behind oauth2-proxy (namespace `oauth2-proxy`) answers
**503**, the proxy pod is in `CrashLoopBackOff`, and its log says
`ERROR: Failed to initialise OAuth2 Proxy: error initialising provider: could
not create provider data: error building OIDC ProviderVerifier ...`.
**Cause:** oauth2-proxy does OIDC discovery against
`https://zitadel.platform.sthings.lab` at startup and exits when the issuer is
unreachable -- platform (or ZITADEL on it) is down, so every SSO in the lab is
down (2026-12-04 platform host off, 2026-12-07 after the lab boot).
**Nothing to do:** the pod recovers by itself within minutes of ZITADEL
answering again (seen both times). Check whether ZITADEL answers again:
`curl -sk -o /dev/null -w '%{http_code}\n' https://zitadel.platform.sthings.lab/debug/healthz`
→ `200`.

Until then, local logins next to ZITADEL (#574, #878):

| App | URL | Way in without ZITADEL |
|---|---|---|
| clusterscope (oauth2-proxy, [`apps/clusterscope-oauth2-proxy.yaml`](apps/clusterscope-oauth2-proxy.yaml)) | `https://clusterscope.platform.sthings.lab` | `kubectl -n clusterscope port-forward svc/clusterscope 8080` → `http://localhost:8080` (admin kubeconfig) |
| Rancher | `https://rancher.platform.sthings.lab` | local `admin`, key `BOOTSTRAP_PASSWORD` of `apps/rancher-secrets.enc.yaml` ([`rancher-oidc/`](rancher-oidc/README.md)) |
| Argo CD | `https://argocd.platform.sthings.lab` | local `admin` stays ([`apps/argocd-platform.yaml`](apps/argocd-platform.yaml)) |
| Grafana | `https://grafana.platform.sthings.lab` | local `admin`, login form stays on (see Monitoring below) |
| MinIO console | `https://artifacts-console.platform.sthings.lab` | root login, `MINIO_ADMIN_USER` / `MINIO_ADMIN_PASSWORD` of `apps/minio-secrets.enc.yaml` |
| Harbor | `https://harbor.platform.sthings.lab` | local `admin`, Secret `goharbor/goharbor-secrets` key `HARBOR_ADMIN_PASSWORD` ([`harbor-config/`](harbor-config/README.md)) |
| kubectl | -- | the admin kubeconfig always works; OIDC is additional (#842) |

crossplane-mgmt's Tekton/machinery proxies are declared here
([`clusters/crossplane-mgmt-oauth2-proxy.yaml`](clusters/crossplane-mgmt-oauth2-proxy.yaml));
their way in is in [`../crossplane-mgmt/README.md`](../crossplane-mgmt/README.md).

## Monitoring -- kube-prometheus-stack

`https://grafana.platform.sthings.lab` (#490).

| | |
|---|---|
| Deployment | `infra.yaml`, Kustomization `kube-prometheus-stack` (flux `infra/kube-prometheus-stack`, component `alertmanager-webhook-ca`), namespace `monitoring` |
| Storage | Prometheus on `local-path`, 20Gi, 15d; Grafana and Alertmanager ephemeral |
| Alerts | warning/critical → `https://omni-pitcher.homerun2-dev.sthings.lab/pitch/alertmanager` → notification-catcher → Teams; token from its own Secret `monitoring/alertmanager-webhook-token` (`apps/alertmanager-webhook-token.enc.yaml`, mounted, `credentials_file`; same value as omni-pitcher's AUTH_TOKEN -- rotate together with `apps/homerun2-k8s-pitcher-remote-sops-secrets.enc.yaml`) | <!-- pragma: allowlist secret -->
| Alert rules | the chart's defaults plus `apps/flux-alerts.yaml`: `FluxResourceNotReady` (Ready=False 15m), `FluxResourceReconcilingTooLong` (Ready=Unknown 1h), both for Flux objects and the FluxInstance (`flux_instance_info`), `FluxResourceInfoMissing` (no `flux_resource_info` 30m), all `warning` |
| Admin | Grafana local admin `admin`, password generated by the chart: `kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' \| base64 -d` |

### Dashboards and their metrics

Besides the chart's 25 Kubernetes dashboards. Prometheus picks up
ServiceMonitors/PodMonitors from every namespace, Grafana's sidecar dashboard
ConfigMaps (`grafana_dashboard: "1"`) from every namespace.

| Dashboard (folder) | Metrics from | Dashboard from |
|---|---|---|
| Flux Performance, Flux Kubernetes API Performance | `apps/flux-monitoring.yaml`: flux-operator `config/monitoring` (PodMonitor controllers, ServiceMonitor operator → `flux_resource_info`) | same, ConfigMap in `flux-system` |
| Cert-manager-Kubernetes (Lab) | `apps/cert-manager-servicemonitor.yaml` | grafana.com 20842 rev 3, `apps/grafana-dashboards-lab/` |
| ArgoCD (Lab) | `apps/argocd-platform.yaml`: `*.metrics.serviceMonitor` | argo-cd `examples/dashboard.json` @ v3.6.1, `apps/grafana-dashboards-lab/` |
| MinIO Dashboard, MinIO Node Dashboard (Lab) | `apps/minio.yaml`: `metrics.serviceMonitor` | minio `docs/metrics/prometheus/grafana` @ RELEASE.2025-04-22T22-12-26Z, `apps/grafana-dashboards-lab/` |
| Lab Logs (Loki) (Lab) | Loki (#499), fluent-bit labels `cluster`, `kubernetes_namespace_name`, `kubernetes_pod_name`, `kubernetes_container_name` | `apps/grafana-dashboard-lab-logs.yaml` (own) |
| Cilium Metrics, Cilium Operator, Hubble | Cilium Helm values (below) | the cilium chart, ConfigMaps in `monitoring` |

The "(Lab)" ones are vendored JSON in git (#753): ConfigMaps from
`apps/grafana-dashboards-lab/` plus `apps/grafana-dashboard-lab-logs.yaml`,
put into the folder by the annotation `grafana_folder: Lab` (sidecar
`folderAnnotation`, `infra.yaml`). Nothing is downloaded at start, so they
load without internet. Bump the JSON together with the component's version --
sources and the one edit (MinIO's `${DS_PROMETHEUS}`) are in that
directory's `kustomization.yaml`.

**Cilium** is not in Git (cilium-cli/Helm since the 2026-03-16 build, see
"UPGRADE K3S IN PLACE"). The version is pinned by hand: **1.19.5** (Helm
revision 5, upgraded from 1.18.5 on 2026-11-17, #679), and the k3s upgrade runs
with `install_cilium=false`. Change it only as a planned upgrade (#679).

Upgrade with **`--reset-then-reuse-values`**: new chart defaults plus every
value set on this release before (Metrics, ALPN, appProtocol). Plain
`--reuse-values` keeps the *old* chart's defaults: across 1.18.5 -> 1.19.5 it
failed to render (`standaloneDnsProxy` nil pointer), and on a patch upgrade it
silently keeps the old image tags. Cilium's upgrade notes say the same. Compare
first with `--dry-run=server`, and check `helm get values` is identical after:

```bash
helm get values cilium -n kube-system -o yaml > /tmp/cilium-values-before.yaml
helm upgrade cilium cilium --repo https://helm.cilium.io --version 1.19.5 \
  -n kube-system --reset-then-reuse-values
helm get values cilium -n kube-system -o yaml | diff /tmp/cilium-values-before.yaml -
```

Cilium across the lab (live 2026-11-17, #679) -- all on **1.19.5**, except the
edge VM:

| Cluster | Cilium | Pinned where |
|---|---|---|
| platform | 1.19.5 | Helm by hand, this README |
| homerun2-dev | 1.19.5 | `cilium_chart_version=1.19.5` in [`../homerun2-dev/README.md`](../homerun2-dev/README.md) |
| machinery-hv | 1.19.5 | `cilium_chart_version=1.19.5` in [`../machinery-hv/README.md`](../machinery-hv/README.md) |
| crossplane-mgmt | 1.19.5 | not built from this repo -- documented in [`../crossplane-mgmt/README.md`](../crossplane-mgmt/README.md) only |
| edge (Lab-VM) | 1.20.2 | `cilium_chart_version` in [`../edge/k3s/k3s-vars.yaml`](../edge/k3s/k3s-vars.yaml) |

Metrics, ServiceMonitors and dashboards were added on the release (then 1.18.5,
same minor, so `--reuse-values` was fine there):

```bash
helm upgrade cilium cilium --repo https://helm.cilium.io --version 1.18.5 -n kube-system --reuse-values \
  --set prometheus.enabled=true --set prometheus.serviceMonitor.enabled=true \
  --set operator.prometheus.enabled=true --set operator.prometheus.serviceMonitor.enabled=true \
  --set envoy.prometheus.enabled=true --set envoy.prometheus.serviceMonitor.enabled=true \
  --set hubble.metrics.enabled="{dns,drop,tcp,flow,port-distribution,icmp,httpV2}" \
  --set hubble.metrics.serviceMonitor.enabled=true \
  --set dashboards.enabled=true --set dashboards.namespace=monitoring \
  --set operator.dashboards.enabled=true --set operator.dashboards.namespace=monitoring \
  --set hubble.metrics.dashboards.enabled=true --set hubble.metrics.dashboards.namespace=monitoring
```

It rolls the agent, operator and envoy (short traffic gap on the gateway).

**ufw on the node** (configure_rke_node's allow list, `fw_ports_tcp` in
stuttgart-things/configure-rke-node) has 9100 but not Cilium's metrics ports:
the four targets timed out until this rule (2026-10-27), limited to the pod
CIDR Prometheus scrapes from. Re-add it after a node rebuild:

```bash
ssh sthings@platform.sthings.lab 'sudo ufw allow proto tcp from 10.0.0.0/8 to any port 9962:9965 comment "cilium/hubble/envoy metrics for Prometheus"'
```

<details open>
<summary>OS-PREREQUISITES FOR ANSIBLE</summary>

```bash
ssh-copy-id sthings@platform.sthings.lab
ssh sthings@platform.sthings.lab

sudo cat /etc/sudoers
#....
# ...
Defaults env_reset
#Defaults use_pty

sthings ALL=(ALL) NOPASSWD: ALL

@includedir /etc/sudoers.d


sudo apt -y install python3.13-venv
sudo python3 -m venv /opt/k3s-venv
sudo chown -R sthings:sthings /opt/k3s-venv

/opt/k3s-venv/bin/python3 -m ensurepip
/opt/k3s-venv/bin/python3 -m pip install --upgrade pip setuptools wheel packaging

/opt/k3s-venv/bin/pip list
/opt/k3s-venv/bin/python3 -c "import packaging; print(packaging.__version__)"
```

</details>

<details open>
<summary>CREATE K3S CLUSTER + UPLOAD ENCRYPTED KUBECONFIG</summary>

```bash
dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
execute-ansible-encrypt-and-commit \
--playbooks "sthings.rke.k3s_cluster" \
--hosts platform.sthings.lab \
--ssh-user=env://SSH_USER \
--ssh-password=env://SSH_PASSWORD \
--requirements=../../requirements.yaml \
--parameters "cilium_version=0.19.0 k3s_k8s_version=1.35.9 k3s_release_kind=k3s1 cluster_setup=singlenode fetched_kubeconfig_path=/tmp/k3s.yaml install_k3s=true k3s_state=present prepare_rancher_ha_nodes=true" \
--inventory-type cluster \
--age-public-key=env://AGE_PUB \
--export-paths "/tmp/k3s.yaml" \
--progress plain -vv \
--git-repository "stuttgart-things/harvester" \
--git-create-pr=true \
--git-pr-title="add platform cluster" \
--git-branch main \
--git-commit-message "Add encrypted kubeconfig for k3s cluster infra" \
--git-destination-path "secrets" \
--export-target-names=platform.sthings.lab.yaml \
--git-token=env://GITHUB_TOKEN \
--progress plain -vv
```

</details>

<details open>
<summary>UPGRADE K3S IN PLACE</summary>

Use `execute-ansible`, not the create call above. The role only re-runs the k3s
install script (which replaces the binary and restarts k3s) when the version or
the k3s config differs, so a version bump is the upgrade. The rendered
`/etc/rancher/k3s/k3s-config.yaml` matches the live file, and `registries.yaml`
(Harbor mirror, added by hand) is not touched without `k3s_registry_mirrors`.

**`install_cilium=false` is mandatory here.** With it on, the role runs
`cilium upgrade -f <its current template>`. On this cluster that would:

- move the IPAM pool from `10.0.0.0/8` to `10.42.0.0/16` while the node holds
  `10.0.0.0/24`;
- set the image pullPolicy to `Always`.

None of that belongs in a k8s patch. Cilium is upgraded on its own, by Helm
(see above; 1.19.5 since 2026-11-17, #679).

Gateway ALPN and appProtocol are on since 2026-10-27 (ZITADEL needs `h2` on the
TLS listener and h2c to its backend). Only these two values were changed on the
Helm release (then 1.18.5), nothing else:

```bash
helm upgrade cilium cilium --repo https://helm.cilium.io --version 1.18.5 \
  -n kube-system --reuse-values \
  --set gatewayAPI.enableAlpn=true --set gatewayAPI.enableAppProtocol=true
```

All routes answered the same before and after (now over HTTP/2).

**TLSRoute CRD (2026-11-17, #671).** `no kind is registered for the type
v1alpha2.TLSRouteList` in the operator log is **not** harmless: the operator
lists TLSRoutes on every Service event without checking the CRD exists
(cilium/cilium#47819), fails, and never re-resolves HTTPRoutes. A route created
before its Service then stays `ResolvedRefs=False / BackendNotFound` and the
hostname answers 500, with no alert. The experimental TLSRoute CRD v1.4.1 (same
bundle as the standard CRDs) was applied by hand, it is not in git:

```bash
kubectl apply -f https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/v1.4.1/config/crd/experimental/gateway.networking.k8s.io_tlsroutes.yaml
kubectl -n kube-system rollout restart deploy/cilium-operator
kubectl -n kube-system logs deploy/cilium-operator --since=10m | grep -c TLSRouteList   # 0
```

Before: 103 errors/h. After: 0, 14/14 HTTPRoutes `ResolvedRefs=True`. Raise it
together with the Gateway API CRDs.

```bash
dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
  execute-ansible \
  --playbooks "sthings.rke.k3s_cluster" \
  --hosts platform.sthings.lab \
  --inventory-type cluster \
  --parameters "cilium_version=0.19.0 install_cilium=false k3s_k8s_version=1.35.9 k3s_release_kind=k3s1 cluster_setup=singlenode fetched_kubeconfig_path=/tmp/k3s.yaml install_k3s=true k3s_state=present prepare_rancher_ha_nodes=true" \
  --ssh-user env://SSH_USER \
  --ssh-password env://SSH_PASSWORD \
  --cache-buster "upgrade-$(date +%s)" \
  --progress plain
```

Everything on the lab's hub is down while k3s restarts: Rancher, OpenBao,
ArgoCD, Harbor and Backstage. OpenBao unseals itself (static seal). Afterwards,
check that the cilium-operator started its Gateway API controller. If it came
up while the apiserver was unreachable, it logs `Required GatewayAPI resources
are not found`, and new HTTPRoutes stay without status until
`kubectl -n kube-system rollout restart deploy/cilium-operator`.

Last upgrade: `2026-10-23`, `v1.35.1+k3s1` -> `v1.35.9+k3s1` (#491).
`ok=100 changed=14 unreachable=0 failed=0 skipped=64` in 14 min. Afterwards:

- node `Ready` on v1.35.9, Cilium unchanged (1.18.5, pool `10.0.0.0/8`);
- all Kustomizations/HelmReleases Ready after ~10 min (harbor's Helm upgrade
  and a briefly unreachable CNPG webhook took the longest);
- 11/11 HTTPRoutes Accepted, gateway controller started;
- OpenBao unsealed, and harvester, app-dev-hv and tabletennis Ready in Rancher
  (tabletennis was retired on 2026-11-19, harvester#601).

</details>

<details open>
<summary>DECRYPT + TEST KUBECONFIG</summary>

```bash
dagger call -m github.com/stuttgart-things/dagger/sops@v1.0.0 decrypt \
  --age-key env://SOPS_AGE_KEY \
  --encrypted-file ../../secrets/platform.sthings.lab.yaml \
  export --path=/home/sthings/.kube/platform.sthings.lab
```

```bash
export KUBECONFIG=/home/sthings/.kube/platform.sthings.lab
kubectl get nodes
```

</details>

<details open>
<summary>FLUX INIT + CILIUM CONFIG</summary>

```bash
dagger call -m github.com/stuttgart-things/blueprints/flux@v4.0.0 \
bootstrap \
--kube-config file:///home/sthings/.kube/platform.sthings.lab \
--deploy-operator=true \
--commit-to-git=true \
--repository stuttgart-things/harvester \
--destination-path "clusters/platform" \
--git-username env://GITHUB_USER \
--git-password env://GITHUB_TOKEN \
--git-token env://GITHUB_TOKEN \
--sops-age-key env://SOPS_AGE_KEY \
--age-public-key env://AGE_PUB \
--render-secrets=true \
--apply-secrets=true \
--apply-config=true \
--encrypt-secrets=true \
--helmfile-ref "git::https://github.com/stuttgart-things/helm.git@cicd/flux-operator.yaml.gotmpl" \
--operator-version "0.64.0" \
--wait-for-reconciliation=true \
--progress plain
```

`0.64.0` since #866 (2026-12-02); the cluster was bootstrapped with `0.42.1`.

#### Upgrading flux-operator

The operator is the bootstrap Helm release `flux-system/flux-operator`, **not
managed from git**, so Renovate never bumps it (it bumps only the
`flux-operator-monitoring` tag). A Flux version in `config.yaml` that is newer
than the operator supports leaves the FluxInstance **Stalled** while the old
Flux keeps running. Flux 2.9.6 needs operator ≥ 0.61; with 0.42.1/0.47.0 it
failed with `BuildFailed … eventSources/items/properties/kind/enum/-` for
three weeks (#866). `FluxResourceNotReady` now covers the FluxInstance.

```bash
helm --kubeconfig ~/.kube/platform.sthings.lab upgrade flux-operator \
  oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator \
  -n flux-system --version 0.64.0 --wait
kubectl --kubeconfig ~/.kube/platform.sthings.lab -n flux-system annotate fluxinstance flux \
  reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite
```

- **No `--reuse-values`.** It keeps the old chart's defaults and failed with
  `nil pointer … service.ipFamilyPolicy`. Check `helm get values flux-operator
  -n flux-system` first; pass what is there with `--set`.
- Then wait for the FluxInstance to be Ready on the new Flux version, `flux get
  all -A --status-selector ready=false` empty. Expect about a minute of
  "artifact not found" while the new source-controller refetches.
- Flux 2.9 enables `StrictPostBuildSubstitutions` by default: an unset
  `${VAR}` without a default now fails the Kustomization instead of becoming
  `""`. The variables that relied on that are set explicitly (#876), the
  temporary opt-outs (#869, #872) are gone. Before a Flux bump, check with
  `flux build kustomization <name> --path <src>/<path> --strict-substitute`.
- Keep the tag in `flux-monitoring` at the operator's version.

</details>

<details open>
<summary>DNS ENTRY</summary>

```bash
address=/platform.sthings.lab/192.168.10.160
host-record=zitadel.platform.sthings.lab,192.168.10.160
```

The `host-record` is for the k3s apiservers that verify ZITADEL tokens
(#841). The wildcard alone answers AAAA with NXDOMAIN, which k3s (musl)
reads as "no such host". Details: [`docs/install.md`](../../docs/install.md),
dnsmasq section. Needed here too once platform's own apiserver takes OIDC.

</details>

<details open>
<summary>CILIUM CONFIG+CERT-MANAGER+DNS</summary>

```bash
# APPLY GIT REPOS
cat <<EOF | kubectl apply -f -
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: flux-infra
  namespace: flux-system
spec:
  interval: 1m0s
  ref:
    branch: main
  url: https://github.com/stuttgart-things/flux.git
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: flux-apps
  namespace: flux-system
spec:
  interval: 1m0s
  ref:
    branch: main
  url: https://github.com/stuttgart-things/flux.git
EOF
```

</details>

<details open>
<summary>CREATE CILIUM CONFIG</summary>






</details>
