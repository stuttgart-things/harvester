# clusters/homerun2-dev

A singlenode RKE2 cluster on Harvester, built end to end with `dagger`: one VM,
one Ansible run, one Flux bootstrap, one infra bundle. It replaces
`bootstrap-xplane`, which is being torn down.

The whole procedure is below, in order. Everything it needs is committed in this
repo -- the VM shape and its credentials in [`vms/`](../../vms), the cluster's
own Flux objects here. `SOPS_AGE_KEY` is the only thing that is not.

| | |
|---|---|
| Cluster / VM name | `homerun2-dev` (the name is load-bearing: DNS, `cluster_name`, and the file names in `vms/`) |
| LB address | `192.168.10.171`, reserved in Clusterbook -- the Cilium VIP for Services, **not** the node's address (that is a DHCP lease, see step 3) |
| Domain | `homerun2-dev.sthings.lab` |
| Kubernetes | RKE2 `v1.35.9+rke2r1`, Cilium 1.19.5 (pinned: `cilium_chart_version`), no kube-proxy, no Canal |
| GitOps | Flux, syncing `clusters/homerun2-dev` |
| Harvester image | `sthings-u26`, 12 vCPU / 12Gi / 50Gi root disk |

```bash
export KUBECONFIG=~/.kube/harvester
export SOPS_AGE_KEY=...          # the repo's age key
export GITHUB_USER=... GITHUB_TOKEN=... AGE_PUB=...
```

---

## kubectl login via ZITADEL (#842)

Since 2026-12-02 the kube-apiserver also accepts ZITADEL logins
(`https://zitadel.platform.sthings.lab`, project `kubernetes`): users become
`zitadel:<email>`, roles `zitadel:k8s-admin|edit|view` (cluster-admin / edit /
view without Secrets, flux component `oidc-rbac` in
[`infra-platform.yaml`](./infra-platform.yaml)). The admin kubeconfig stays
the break-glass path. The apiserver part, its checks and the kubelogin setup:
[`vms/homerun2-dev-rke2`](../../vms/homerun2-dev-rke2/README.md).

**Headlamp** (`https://headlamp.homerun2-dev.sthings.lab`) logs in through ZITADEL
since 2026-12-02 (#888, #878 phase 3): flux component `headlamp-oidc`
instead of `headlamp`, the lab-wide client `kubernetes-headlamp`
(`HEADLAMP_OIDC_*` in [`infra-platform.yaml`](./infra-platform.yaml)), CA
[`headlamp-oidc-trust-bundle.yaml`](./headlamp-oidc-trust-bundle.yaml), client
secret [`headlamp-oidc.enc.yaml`](./headlamp-oidc.enc.yaml) (terraform output
`kubernetes_headlamp_client_secret`). Headlamp passes the user's ID token to
the apiserver, so what a user sees is their `zitadel:k8s-*` role. Token login
is gone; the admin kubeconfig stays the break-glass path. Checks:
`curl -sk https://headlamp.homerun2-dev.sthings.lab/config` → `auth_type: oidc`;
`/oidc?cluster=main` → 302 to ZITADEL with client `402191486910922848`.

## When ZITADEL is down

ZITADEL runs on platform (`https://zitadel.platform.sthings.lab`); when
platform is down, every SSO in the lab is down (2026-12-04 platform host off,
2026-12-07 after the lab boot). This cluster has no oauth2-proxy, but the apps
below redirect to ZITADEL and fail. Nothing to do on this cluster: they work
again once ZITADEL does. Check whether ZITADEL answers again:
`curl -sk -o /dev/null -w '%{http_code}\n' https://zitadel.platform.sthings.lab/debug/healthz`
→ `200`.

Until then (#878; admin kubeconfig `~/.kube/homerun2-dev`):

| App | URL | Way in without ZITADEL |
|---|---|---|
| sthings-portal | `https://portal.homerun2-dev.sthings.lab` | local emergency users, key `users` (htpasswd) of `sthings-portal-auth.enc.yaml` ([`sthings-portal.yaml`](./sthings-portal.yaml)) |
| MinIO console | `https://minio-console.homerun2-dev.sthings.lab` | root login, `MINIO_ADMIN_USER` / `MINIO_ADMIN_PASSWORD` of `minio-secrets.enc.yaml` |
| Grafana | `https://grafana.homerun2-dev.sthings.lab` | local `admin`, login form stays on ([`kube-prometheus-stack.yaml`](./kube-prometheus-stack.yaml) shows how to read the password) |
| Headlamp | `https://headlamp.homerun2-dev.sthings.lab` | OIDC only since #888 -- use kubectl |
| Flux web UI | `https://flux.homerun2-dev.sthings.lab` | no local login -- kubectl and the flux CLI |
| kubectl | -- | the admin kubeconfig always works; OIDC is additional (#842) |

## Kernel pinned to 7.0.0-38-generic (#697)

The node boots **7.0.0-38-generic** on purpose. On 7.0.0-42, the containerd AppArmor
profile `cri-containerd.apparmor.d` denies signals between Postgres processes,
and CNPG databases hang (logins stuck in `authentication`, "too many clients").
Rolled back from 7.0.0-42 with a reboot on 2026-11-17.

- `/etc/default/grub`: `GRUB_DEFAULT` points at the -38 entry (original: `/etc/default/grub.bak-697`).
- `apt-mark hold linux-virtual linux-image-virtual linux-headers-virtual linux-headers-generic`: no new kernels, and no kernel security updates.
- Remove the pin only after #697 is fixed: restore the backup, run `update-grub` and `apt-mark unhold` on the same packages, then reboot. Kured (#674) waits for this.

## 1. Reserve the address and the DNS record

**Do this first.** The LB address is written by hand into
[`infra-platform.yaml`](./infra-platform.yaml), so it has to exist before the
infra layer is applied -- and reserving it afterwards risks Clusterbook handing
the same address to something else in between.

```bash
curl -sk -X POST \
  https://clusterbook.platform.sthings.lab/api/v1/networks/192.168.10/reserve \
  -H 'Content-Type: application/json' \
  -d '{"cluster":"homerun2-dev","status":"ASSIGNED","create_dns":true,"ip":"171"}'
```

**Pass `ip` explicitly.** Without it the handler picks with
`for digit := range networkIPs` -- Go map iteration, so the address you get is
neither the lowest free one nor the first in the ledger, but arbitrary. With
`ip` the request is exact and it never overwrites: a taken address answers
`409` naming the current holder, rather than silently taking it (that is
`assign`, which does overwrite by design).

`create_dns: true` writes `*.homerun2-dev.sthings.lab` onto the DD-WRT router's
dnsmasq options over SSH, which is what makes
`headlamp.homerun2-dev.sthings.lab` resolve later. Confirm both halves landed --
the API has answered `{"status":"ok"}` for a DNS write that never happened
(fixed in clusterbook v1.26.0, the instance here is v1.28.2):

```bash
export KUBECONFIG=~/.kube/platform.sthings.lab
kubectl get networkconfig networks-labul -n clusterbook -o jsonpath='{.spec.networks}' | tr ',' '\n'
# expect: "171:ASSIGNED:DNS:homerun2-dev"

dig +short headlamp.homerun2-dev.sthings.lab @192.168.10.1
```

> The ledger CR is the truth, not
> `clusters/platform-seeds/networkconfig-networks-labul.yaml`. That file is the
> seed only and carries `kustomize.toolkit.fluxcd.io/ssa: Ignore` precisely so
> Flux stops deleting live reservations on every reconcile.

`.173` and `.178` are free in the ledger but were `ferdinand` and `martinwolf`,
whose DNS records were left behind by a broken release path. Reusing either
makes two names resolve to one host. `.171` was never assigned.

---

## 2. Build the VM and the cluster

One call: renders the manifests, applies them, waits for the guest agent to
report an IP, then runs both playbooks against it. No OpenTofu, no Crossplane.

```bash
export KUBECONFIG=~/.kube/harvester
export ANSIBLE_USER=$(sops -d --extract '["cloudInitUsername"]' ./vms/homerun2-dev.params.enc.yaml)
export ANSIBLE_PASSWORD=$(sops -d --extract '["cloudInitPassword"]' ./vms/homerun2-dev.params.enc.yaml)

# DRY RUN FIRST -- renders the same manifests, touches no cluster
dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
  render-harvester-vm \
  --kcl-parameters-file ./vms/homerun2-dev.params.yaml \
  contents

# THE REAL RUN
dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
  bake-harvester \
  --kube-config file://$HOME/.kube/harvester \
  --vm-name homerun2-dev \
  --namespace default \
  --encrypted-file ./vms/homerun2-dev.params.enc.yaml \
  --sops-key env://SOPS_AGE_KEY \
  --ansible-playbooks "sthings.baseos.setup,sthings.rke.rke2_cluster" \
  --ansible-parameters "manage_filesystem=false rke_state=present rke2_k8s_version=1.35.9 rke2_release_kind=rke2r1 cluster_setup=singlenode cluster_name=homerun2-dev rke2_cni=none install_cilium=true cilium_chart_version=1.19.5 disableKubeProxy=true rke2_airgapped_installation=true prepare_rancher_ha_nodes=true install_helm_diff=false registry_mirror_url=https://registry-1.docker.io fetched_kubeconfig_path=/tmp/kubeconfig" \
  --inventory-type cluster \
  --ansible-user env://ANSIBLE_USER \
  --ansible-password env://ANSIBLE_PASSWORD \
  --progress plain -vv \
  export --path /tmp/homerun2-dev
```

Four things that are not optional, each of which fails quietly:

- **`--inventory-type cluster`.** `sthings.rke.rke2_cluster` declares
  `hosts: all`, but the role branches on `groups['initial_master_node']` and
  `groups['additional_master_nodes']`. The default type emits `[all]` plus the
  address and the play dies on an undefined group before doing any work.

  Do not check this against the `inventory.ini` in the exported directory: that
  one reads `[all]` + the address even on a successful `cluster` run. The
  inventory Ansible actually used is built inside the run and only visible in
  the log, as `withNewFile inventory.ini (contents: "\n# SINGLENODE-CLUSTER\n
  [initial_master_node]\n...")`. The exported file is not evidence of what ran.
- **The two separators.** `--ansible-playbooks` is **comma**-separated,
  `--ansible-parameters` is **space**-separated -- that string goes through
  verbatim into `--extra-vars`, which splits `k=v` on whitespace. Join the
  parameters with commas and the first key swallows the rest as its value.
- **`rke2_cni=none` *and* `install_cilium=true`.** Cilium is not an RKE2
  built-in; the role installs it via Helm gated on both. Set one without the
  other and you get either no CNI or RKE2's own Canal.
- **`manage_filesystem=false`.** One 50Gi root disk, no data disk -- the role's
  LVM path has nothing to manage and fails on an undefined `lvm_disk`.

> **A green run is not proof the playbook ran.** Dagger caches the Ansible exec
> on the contents of the generated inventory, i.e. the VM's IP. Rebuild onto the
> same address and it is served as `CACHED [0.0s]` with no `PLAY RECAP` while
> `bake-harvester` still exits 0. `--cache-buster` does not reach that exec
> (blueprints#199). Require a `PLAY RECAP` in the output; to genuinely re-run,
> use the module's `execute-ansible` against the host.

---

## 3. Take the kubeconfig off the node

`fetched_kubeconfig_path` fetches it *inside* the run, and `export --path` does
not bring it out -- the exported directory holds `harvester-vm.yaml`,
`inventory.ini` and `outputs.json`, nothing else.

**The node's address is not `192.168.10.171`.** That is the Cilium LB VIP,
announced for Services once the infra layer is up; the node itself takes a DHCP
lease out of `192.168.10.100-.149`. Read it, never assume it:

```bash
export KUBECONFIG=~/.kube/harvester
NODE_IP=$(kubectl get vmi homerun2-dev -n default \
  -o jsonpath='{.status.interfaces[0].ipAddress}')
echo "$NODE_IP"          # 192.168.10.117 on the first build

# The lease has almost certainly been held by another machine before, so the
# key in known_hosts is stale and ssh refuses with REMOTE HOST IDENTIFICATION
# HAS CHANGED -- it also disables password auth in that state, so this is not
# something --ansible-password can paper over. Drop the old entry first.
ssh-keygen -f ~/.ssh/known_hosts -R "$NODE_IP"

ssh -o StrictHostKeyChecking=accept-new sthings@"$NODE_IP" \
  'sudo cat /etc/rancher/rke2/rke2.yaml' \
  | sed "s/127.0.0.1/$NODE_IP/" > ~/.kube/homerun2-dev

kubectl --kubeconfig ~/.kube/homerun2-dev get nodes
```

The cloud-init key from the encrypted parameters is already trusted, so this
needs no password. The `sed` matters: RKE2 writes the file pointing at
`127.0.0.1`, which works only on the node itself.

> **That address is a lease, so the kubeconfig has a shelf life.** This is
> exactly how `bootstrap-xplane` died: it was built on `192.168.10.124`, came
> back from a rebuild on `.125`, and `secrets/xplane.yaml` kept pointing at the
> old address -- the cluster looked gone (`no route to host`) when only its
> address had moved. If this VM is ever rebuilt or reboots onto a new lease,
> redo this step and re-encrypt. Since 2026-09-21 the router has a static lease
> for this VM's MAC (`BA:B3:3E:EA:51:F3` -> `.117`, see `docs/install.md`), added
> after exactly that happened: a reboot onto `.118` left rke2 looping on a
> stale etcd peer URL (harvester#238). A rebuilt VM gets a new MAC -- update the
> lease then.

Then commit it encrypted, the way every other cluster's kubeconfig is stored:

```bash
dagger call -m github.com/stuttgart-things/dagger/sops@v1.0.0 encrypt \
  --age-key env://AGE_PUB \
  --plaintext-file ~/.kube/homerun2-dev \
  --file-extension yaml \
  export --path=/home/sthings/harvester/secrets/homerun2-dev.yaml
```

---

## 4. Bootstrap Flux

```bash
dagger call -m github.com/stuttgart-things/blueprints/flux@v4.0.0 \
  bootstrap \
  --kube-config file:///home/sthings/.kube/homerun2-dev \
  --deploy-operator=true \
  --commit-to-git=true \
  --repository stuttgart-things/harvester \
  --destination-path "clusters/homerun2-dev" \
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

This commits `config.yaml` (the `FluxInstance`, with `sync.path:
clusters/homerun2-dev`) and `secrets.yaml` (SOPS: `git-token-auth` and
`sops-age`) into this directory. Pull them before editing anything here.

> **The module moved.** `clusters/{infra,xplane,platform}/README.md` all call
> `blueprints/kubernetes-deployment@v1.6x flux-bootstrap`. That module still
> exists but no longer carries the Flux functions -- they were extracted into
> `blueprints/flux` (#143), where the entrypoint is `bootstrap`. The flags are
> the same ones. `--operator-version` defaults to `0.47.0` in that module
> version; pin it explicitly. The cluster was bootstrapped with `0.47.0` and
> has run `0.64.0` since #866 (2026-12-02): Flux 2.9.6 needs ≥ 0.61.

`--branch-name` is not optional here either. It defaults to `main`, and this
cluster was built on a branch -- without it the module commits a FluxInstance
and its SOPS secrets straight onto `main`, outside the PR that is reviewing
them.

### The committed `config.yaml` needs two hand-edits, every time

The bot commits it, and as committed it **fails `pre-commit`**. `detect-secrets`
matches two lines on the keyword alone and both need an inline pragma:

```yaml
    - patch: |- # pragma: allowlist secret      # the /spec/decryption patch
    pullSecret: git-token-auth # pragma: allowlist secret
```

Neither is a credential: the first is a JSON-patch literal that merely *names*
`sops-age`, the second names the pull Secret. `clusters/platform/config.yaml`
carries exactly these two pragmas at lines 28 and 54 -- someone hit this before
and fixed it by hand, and the fix cannot be upstreamed into the renderer from
here. Expect to redo it whenever `flux-bootstrap` regenerates the file.

That is also why the CI turned red the moment the bot pushed: the failing check
was `Pre-Commit (Dagger)` on the bot's own commit, not on anything written by a
human.

### The first reconcile cannot work until the cluster is on main

`flux-bootstrap` renders `refs/heads/main`, which is right for every cluster
here -- and it cannot resolve while `clusters/homerun2-dev` exists only on a
branch. Between #218 opening and merging, Flux fetched main, found no such path,
and parked with

```
gitrepository/flux-system   refs/heads/main@sha1:92d9855f   READY=True
kustomization/flux-system   READY=False
  kustomization path not found: stat /tmp/.../clusters/homerun2-dev: no such file or directory
```

Note which object reports the failure. The GitRepository is **Ready** -- it
fetched main perfectly well. Only the Kustomization fails, and its message names
a temp directory rather than the branch, so this reads like a broken path in
this repo rather than a cluster pointed at a revision that does not carry it.

The bridge was to point `spec.sync.ref` at the branch until #218 merged, then
put it back. It is back: this cluster syncs `refs/heads/main`, and
`config.yaml` matches `clusters/platform/config.yaml` line for line apart from the
path and the operator version.

If you ever need that bridge again, the rule that makes it work is this: the
value lives in **two** places -- `spec.sync.ref` in `config.yaml` and the live
FluxInstance -- and they have to move together. `config.yaml` sits *inside* the
synced path, so patching only the cluster is undone by the next reconcile about
a minute later, and editing only the file changes nothing until the cluster is
already syncing the revision that carries it.

Order matters on the way back, too: merge first, then patch the live instance to
`main`, then delete the branch. Deleting the branch while the cluster still
points at it takes the GitOps root away with it.

---

### Upgrading flux-operator

The operator is the bootstrap Helm release `flux-system/flux-operator`, **not
managed from git**, so Renovate never bumps it (it bumps only the
`flux-operator-monitoring` tag). A Flux version in `config.yaml` that is newer
than the operator supports leaves the FluxInstance **Stalled** while the old
Flux keeps running. Flux 2.9.6 needs operator ≥ 0.61; with 0.42.1/0.47.0 it
failed with `BuildFailed … eventSources/items/properties/kind/enum/-` for
three weeks (#866). `FluxResourceNotReady` now covers the FluxInstance.

```bash
helm --kubeconfig ~/.kube/homerun2-dev upgrade flux-operator \
  oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator \
  -n flux-system --version 0.64.0 \
  --set web.rbac.createRoles=false --wait
kubectl --kubeconfig ~/.kube/homerun2-dev -n flux-system annotate fluxinstance flux \
  reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite
```

- **No `--reuse-values`.** It keeps the old chart's defaults and failed with
  `nil pointer … service.ipFamilyPolicy`. Check `helm get values flux-operator
  -n flux-system` first; pass what is there with `--set`.
- **`--set web.rbac.createRoles=false`** on this cluster: the `flux-web`
  release (same chart, server-only) owns `flux-web-admin`/`-user`, and the
  ZITADEL bindings of the Flux web UI point at them. Without the flag the
  upgrade fails on ownership. If an older operator revision still lists those
  roles in its manifest, Helm **deletes** them on the upgrade anyway: run
  `flux reconcile hr flux-web -n flux-system --force` right after, which
  recreates them (machinery-hv, 2026-12-02).
- Then wait for the FluxInstance to be Ready on the new Flux version, `flux get
  all -A --status-selector ready=false` empty. Expect about a minute of
  "artifact not found" while the new source-controller refetches.
- Flux 2.9 enables `StrictPostBuildSubstitutions` by default: an unset
  `${VAR}` without a default now fails the Kustomization instead of becoming
  `""`. The variables that relied on that are set explicitly (#876), the
  temporary opt-outs (#869, #872) are gone. Before a Flux bump, check with
  `flux build kustomization <name> --path <src>/<path> --strict-substitute`.
- Keep the tag in `flux-monitoring` at the operator's version.

## 5. Git sources

`bootstrap` renders the `FluxInstance` and its secrets only. Without these two
`GitRepository` objects every Kustomization sits at "source not found":

```bash
kubectl --kubeconfig ~/.kube/homerun2-dev apply -f clusters/homerun2-dev/git-repos.yaml
```

Committed as [`git-repos.yaml`](./git-repos.yaml) so the FluxInstance keeps them
reconciled from here on.

---

## 6. The infra layer

[`infra-platform.yaml`](./infra-platform.yaml) is one Kustomization selecting
seven components from `stuttgart-things/flux` → `./infra/platform`. Once
committed, the FluxInstance syncing `clusters/homerun2-dev` applies it -- no
`kubectl` needed.

| Component | What it brings |
|---|---|
| `cilium-lb` | `CiliumLoadBalancerIPPool` pinned to `192.168.10.171/32` |
| `cilium-gateway` | the Gateway on that address, `homerun2-dev-sthings-gateway` |
| `cert-manager-install` | cert-manager (component default, currently v1.21.2) |
| `cert-manager-selfsigned` | self-signed CA + the `wildcard-tls` certificate for `*.homerun2-dev.sthings.lab` |
| `openebs` | local storage |
| `headlamp` | `https://headlamp.homerun2-dev.sthings.lab` |
| `flux-web` | `https://flux.homerun2-dev.sthings.lab` |
| `reloader` | stakater Reloader (chart 2.2.18): rolls Deployments annotated `reloader.stakater.com/auto` when their ConfigMap/Secret changes -- sthings-portal picks up a new service list without a manual restart |

The bundle maps one `INFRA_DOMAIN` onto every base that needs a domain, so the
name is written once. Ordering comes from upstream `dependsOn`, not from the
list order -- but every prerequisite must be *selected*: Flux has no optional
dependency, so a missing one parks its dependent on "dependency not ready"
forever rather than erroring.

### Verify

A green Kustomization does not prove a working cluster; check the things that
fail silently:

```bash
export KUBECONFIG=~/.kube/homerun2-dev

kubectl get kustomization -n flux-system            # all Ready
kubectl get gateway -A                              # PROGRAMMED=True, address .171
kubectl get certificate -A                          # wildcard-tls Ready=True
kubectl -n kube-system get ds | grep -i kube-proxy  # expect NOTHING
kubectl -n kube-system get pods | grep -i cilium    # cilium, -envoy, -operator Running
curl -k https://headlamp.homerun2-dev.sthings.lab   # end to end through the Gateway
```

No `kube-proxy` DaemonSet and no Canal are what confirm `disableKubeProxy=true`
and `rke2_cni=none` + `install_cilium=true` actually took. Both fail into a
working-looking cluster with the wrong CNI.

**TLSRoute CRD (2026-11-17, #671).** The rke2 role installs only the standard
Gateway API CRDs (v1.4.1). Without the experimental TLSRoute CRD the
cilium-operator logs `no kind is registered for the type v1alpha2.TLSRouteList`
and never re-resolves HTTPRoutes: a route Flux creates before its Service stays
at `BackendNotFound` (cilium/cilium#47819). Applied by hand, not in git; raise
it with every Gateway API upgrade:

```bash
kubectl apply -f https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/v1.4.1/config/crd/experimental/gateway.networking.k8s.io_tlsroutes.yaml
kubectl -n kube-system rollout restart deploy/cilium-operator
kubectl -n kube-system logs deploy/cilium-operator --since=10m | grep -c TLSRouteList   # 0
```

Before: 125 errors/h, after: 0; 10/10 HTTPRoutes `ResolvedRefs=True`.

### Last verified run

`2026-09-17`, steps 1-3 with the calls above. `Vm.bakeHarvester DONE [21m16s]`,
both plays with a real `PLAY RECAP` -- which is the point, since a cached
Ansible step reports success with no recap at all:

```
sthings.baseos.setup     : ok=23   changed=6   unreachable=0  failed=0  skipped=27
sthings.rke.rke2_cluster : ok=124  changed=40  unreachable=0  failed=0  skipped=74
```

`ok=124 changed=40` is the same recap `bootstrap-xplane` produced on
2026-09-02, against the same playbook set.

Checked on the node rather than taken from the recap:

```
NAME           STATUS   ROLES                VERSION          INTERNAL-IP
homerun2-dev   Ready    control-plane,etcd   v1.35.3+rke2r1   192.168.10.117

NAME           DESIRED   CURRENT   READY
cilium         1         1         1
cilium-envoy   1         1         1
```

Two DaemonSets, both Cilium's; no `kube-proxy`, no Canal. The air-gapped image
archive was again the slow step, roughly half of the 21 minutes.

The node took `192.168.10.117` from DHCP. `192.168.10.171` stays the LB VIP and
is not reachable until `cilium-lb` and `cilium-gateway` have reconciled.

### Upgrading Kubernetes in place

`bake-harvester` is for building. On a running node, use `execute-ansible`
with the same parameters and only the RKE2 play. `sthings.rke.rke2_cluster`
re-runs the RKE2 install script on every run (no "already installed" guard),
which drops in the binaries for `rke2_k8s_version`. It then restarts
`rke2-server` (`restart_rke2_already_running: true`), and that is the upgrade.

```bash
export ANSIBLE_USER=$(sops -d --extract '["cloudInitUsername"]' ./vms/homerun2-dev.params.enc.yaml)
export ANSIBLE_PASSWORD=$(sops -d --extract '["cloudInitPassword"]' ./vms/homerun2-dev.params.enc.yaml)

dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
  execute-ansible \
  --playbooks "sthings.rke.rke2_cluster" \
  --hosts 192.168.10.117 \
  --inventory-type cluster \
  --parameters "manage_filesystem=false rke_state=present rke2_k8s_version=1.35.9 rke2_release_kind=rke2r1 cluster_setup=singlenode cluster_name=homerun2-dev rke2_cni=none install_cilium=true cilium_chart_version=1.19.5 disableKubeProxy=true rke2_airgapped_installation=true prepare_rancher_ha_nodes=true install_helm_diff=false registry_mirror_url=https://registry-1.docker.io fetched_kubeconfig_path=/tmp/kubeconfig" \
  --ssh-user env://ANSIBLE_USER \
  --ssh-password env://ANSIBLE_PASSWORD \
  --cache-buster "upgrade-$(date +%s)" \
  --progress plain
```

- **Read the node IP first** (step 3). `--hosts` must be the node, not the VIP.
- **Cilium is pinned: `cilium_chart_version=1.19.5`** (the running version,
  live 2026-11-17, #679). Without it the role installs the Cilium its
  cilium-cli build defaults to (cli 0.19.7 -> 1.19.5) and moves along with the
  next cli bump. Raise the pin only for a planned Cilium upgrade. Needs
  `sthings.rke` >= 26.1003.1399; older collections ignore it silently, so
  check `kubectl -n kube-system get ds cilium -o wide` afterwards.
- **Single node: the restart is downtime** for everything on the cluster,
  including omni-pitcher, which platform's k8s-pitcher posts to. Expect a few
  minutes.
- RKE2 keeps local etcd snapshots (`kubectl get etcdsnapshotfiles`). Check that
  a recent one exists before the run.

Last upgrade: `2026-10-23`, `v1.35.3+rke2r1` -> `v1.35.9+rke2r1` (#491), Cilium
1.19.3 -> 1.19.5. `Ansible.execute DONE [9m17s]`, recap
`ok=135 changed=21 unreachable=0 failed=0 skipped=85`. Afterwards: node `Ready` on
`v1.35.9+rke2r1`, only `cilium`/`cilium-envoy` as DaemonSets, the
`helm-install-rke2-*` jobs `Complete`, all Flux Kustomizations Ready.

Steps 4-6 followed on the same day. All nine Kustomizations Ready, four Helm
releases installed (cert-manager v1.21.2, headlamp 0.45.0, openebs 4.6.1,
flux-web), and the Gateway holding the reserved address:

```
gateway/homerun2-dev-sthings-gateway   cilium   192.168.10.171   PROGRAMMED=True
certificate/cluster-ca     True
certificate/wildcard-tls   True
```

Proven end to end rather than by resource status, which is the only version
worth recording:

```
$ curl -sk -o /dev/null -w '%{http_code} %{remote_ip}\n' https://headlamp.homerun2-dev.sthings.lab/
200 192.168.10.171
*  subject: CN=*.homerun2-dev.sthings.lab
*  issuer: CN=cluster-ca
```

That is the whole chain in one line: the Clusterbook wildcard resolves, Cilium
announces the VIP, the Gateway terminates TLS with the wildcard its own
`cert-manager-selfsigned` issued, and the HTTPRoute reaches the pod. Both
listeners report `attached=2`.

`ciliumloadbalancerippool/default-pool` shows `IPS AVAILABLE 0`, which is
correct and not a warning: the pool is a `/32` and the Gateway Service holds
its one address.

---

## 7. The homerun2 application stack

[`homerun2.yaml`](./homerun2.yaml) applies `./apps/homerun2/profiles/sops` and,
once it is Ready, `./apps/homerun2/profiles/sops-routes` (flux#543): two Flux
Kustomizations for the whole stack. Until 2026-09-28 it was ten -- `profiles/base`
plus one pair per add-on (see *The four add-on components*); the switch is
harvester#261. Credentials come from
[`homerun2-secrets-subst.enc.yaml`](./homerun2-secrets-subst.enc.yaml), which
Flux decrypts with the same `sops-age` key it uses for everything else here.

### Why the `sops` profiles and not the apps-platform bundle

The bundle component (`apps/platform/components/homerun2`) uses
`profiles/platform`, which selects each component's **`eso/`** variant:
ExternalSecrets against a `ClusterSecretStore`. That needs `external-secrets`
and `external-secrets-vault-store` in the infra bundle, plus a Vault Kubernetes
auth mount that Flux cannot create -- it takes a Vault token and this cluster's
API address, so it comes from
`blueprints/argocd create-vault-kubernetes-auth --auth-name eso`.

`profiles/sops` (like `profiles/base` before it) selects the **`sops/`** variants instead: ordinary Secrets whose
values arrive through `substituteFrom`. The credentials then live in this repo,
encrypted, and the cluster needs no ESO at all. `HOMERUN2_SECRET_STORE` and
`HOMERUN2_SECRET_PATH` do not appear anywhere in the rendered output.

The cost was a different component set. `base` ships **notification-catcher**,
which the platform profile does not, and originally had **no led-catcher**,
**light-catcher** or **demo-pitcher**, all of which the platform profile does.
That gap is closed, and closed upstream: the three `base-*` profile pairs were
added there (flux#479, #481, #482) rather than composed here, so this cluster
still consumes upstream profiles only. See *The four add-on components* below.

### The four values

| Variable | Used by | Generated with |
|---|---|---|
| `HOMERUN2_REDIS_PASSWORD` + `HOMERUN2_REDIS_PASSWORD_B64` | redis-stack and every client; the same secret in two encodings, kept in step | `openssl rand -hex 24` |
| `HOMERUN2_OMNI_PITCHER_AUTH_TOKEN` | the `/pitch` bearer | `openssl rand -hex 32` |
| `HOMERUN2_SCOUT_AUTH_TOKEN` | scout | `openssl rand -hex 32` |
| `TEAMS_WEBHOOK_URL` | notification-catcher | reused from `clusters/platform/apps/argocd-notifications-secret.enc.yaml` |

The two auth tokens carry a `:-changeme` default upstream. A missing value
therefore does **not** fail the build -- it installs the literal string
`changeme` as the bearer token. `substituteFrom` is `optional: false` for the
same class of reason.

### Two traps that are already handled

- **`HOMERUN2_REDIS_STORAGE_CLASS` must be set.** Its default is `standard`,
  which does not exist here; `openebs-hostpath` is the only class on this
  cluster. Unset, the PVC never binds while the HelmRelease reports installed.
- **`profiles/sops-routes` uses the ORIGINAL variable names** -- `DOMAIN`,
  `GATEWAY_NAME`, `GATEWAY_NAMESPACE`, not the `INFRA_*` names the infra bundle
  introduced. They must carry the same values as `infra-platform.yaml`'s
  `INFRA_*`, or the routes attach to nothing.

And one that needs no handling, contrary to appearances: the redis-stack
HelmRelease embeds start scripts full of `${REDIS_PASSWORD}`, `${CMD}`,
`${BASEDIR}` and friends. Flux replaces every undefined `${var}` with an empty
string, so this looks like it would shred the scripts -- but upstream escapes
all eleven of them as `$${var}`, which Flux renders back to a literal `${var}`
for the shell. A grep for `${VAR}` matches inside `$${VAR}` and will tell you
otherwise; count `$${` separately before believing it.

### Redis is held at chart 17.x deliberately

`HOMERUN2_REDIS_VERSION` is `17.1.4` while 22.0.7 exists. That is a pin, not
drift: upstream holds it with `allowedVersions: "<18.0.0"` (flux#454). 22.x
needs `global.security.allowInsecureImages` for the stuttgart-things
redis-stack-server and sentinel images, moves the password to
`REDIS_PASSWORD_FILE` and hardens the pod security context, none of it tested
against these start scripts. Migrating is its own change.

### The four add-on components

`profiles/base` is the core: redis-stack, omni-pitcher, core-catcher, scout and
notification-catcher. Four more run here. Since 2026-09-28 all of them come from
the one profile `profiles/sops` (and `profiles/sops-routes`), which selects the
core plus these four; before that each had its own pair of Kustomizations in
[`homerun2.yaml`](./homerun2.yaml), on the profiles below:

| Component | Profile | Upstream change | Added by |
|---|---|---|---|
| led-catcher | `profiles/base-led-catcher` | flux#479 | #227 |
| light-catcher + wled-mock | `profiles/base-light-catcher` | flux#481 | #228 |
| demo-pitcher | `profiles/base-demo-pitcher` | flux#482 | #229 |
| config-viewer | `profiles/platform-config-viewer` | **none needed** | #233 |

The first three each needed an upstream profile pair, for one reason: every
profile that carried them selected the component's `eso/` variant, so consuming
them here meant a `sops/` counterpart had to exist first.
`components/config-viewer` has **neither an `eso/` nor a `sops/` directory** --
it holds no credentials at all -- so `profiles/platform-config-viewer` is
credential-agnostic despite its name, and it is the one add-on with no
`substituteFrom`. Adding one would imply a secret that does not exist.

Two things to expect when reading the cluster back:

- **Every component appears as a child in namespace `homerun2`.** The profile
  is built from kustomize Components that each render an `OCIRepository` plus a
  child Kustomization (`homerun2-led-catcher`, …) there. In `flux-system` only
  `homerun2` and `homerun2-routes` are ours (source `flux-apps`).
- **The routes profile uses `DOMAIN`, `GATEWAY_NAME` and `GATEWAY_NAMESPACE`,**
  not the `INFRA_*` names. Same values, different spelling; see the trap above.
- **`UI_STREAM_PRESETS` is a variable now**
  (`HOMERUN2_LED_CATCHER_UI_STREAM_PRESETS`), no longer a patch on the
  led-catcher's child Kustomization; see section 9, "The demo".

One operational note on config-viewer: it reads Deployments and ConfigMaps in
its own namespace through the Kubernetes API (`get` and `list`, nothing more --
the RBAC ships with its base) and selects them with
`app.kubernetes.io/part-of=homerun2`. A component without that label is simply
absent from the view, which reads as an empty panel rather than an error.

### Beside the profile: sound-catcher, schedule-pitcher, k8s-pitcher, radio-pitcher

More components, each on Kustomizations of its own in `flux-system`
because `profiles/sops` does not carry them. sound-catcher, schedule-pitcher
and k8s-pitcher mirror their counterparts on platform-sthings
(`stuttgart-things/stuttgart-things`,
`clusters/labul/vsphere/platform-sthings/apps/`); radio-pitcher runs only here:

| Component | File | Source | Portal key |
|---|---|---|---|
| sound-catcher (browser player) | [`homerun2-sound-catcher.yaml`](./homerun2-sound-catcher.yaml) | `profiles/base-sound-catcher` (+ `-routes`) | `/sound` |
| schedule-pitcher | [`homerun2-schedule-pitcher.yaml`](./homerun2-schedule-pitcher.yaml) | released kustomize artifact (OCI) | `/schedule` |
| radio-pitcher (the matrix's radio programme) | [`homerun2-radio-pitcher.yaml`](./homerun2-radio-pitcher.yaml) | released kustomize artifact (OCI) | `/radio` |
| k8s-pitcher (Flux errors → omni-pitcher) | [`homerun2-k8s-pitcher.yaml`](./homerun2-k8s-pitcher.yaml) | released kustomize artifact (OCI) | -- |
| schedule-pitcher agent for Harvester (Longhorn volumes) | [`homerun2-schedule-pitcher-agent.yaml`](./homerun2-schedule-pitcher-agent.yaml) | released agent kustomize artifact (OCI) | -- |

radio-pitcher's UI token (session controls in `/ui/radio`) is
[`homerun2-radio-pitcher-ui.enc.yaml`](./homerun2-radio-pitcher-ui.enc.yaml);
read it with
`sops -d --extract '["stringData"]["ui-token"]' clusters/homerun2-dev/homerun2-radio-pitcher-ui.enc.yaml`.
A new one: `openssl rand -base64 36 | tr -d '\n/+=' | head -c 40` into a
Secret `homerun2-radio-pitcher-ui` (key `ui-token`), encrypted like the others
(`sops --encrypt --age age19vgz… --encrypted-regex '^(data|stringData)$'`).

schedule-pitcher's own API/UI token is
[`homerun2-schedule-pitcher-secrets.enc.yaml`](./homerun2-schedule-pitcher-secrets.enc.yaml),
generated for this cluster; behind the portal it is not asked for (the pitcher
trusts the portal's `X-Forwarded-User`, which its direct route strips). It runs
no checks of its own (none of platform-sthings' token checks has a Secret
here), but receives the findings of the Harvester agent (source
`checks-harvester`): a CronJob in `homerun2-agent` that lists the Longhorn
volumes on Harvester every 6 hours and reports the ones that are not healthy
(#573); to run it now, bump the number in the Job name of
[`homerun2-schedule-pitcher-agent-run.yaml`](./homerun2-schedule-pitcher-agent-run.yaml)
and merge. Harvester has no Flux, so the agent runs here and reads Harvester with
a read-only ServiceAccount
([`../harvester/homerun2-schedule-pitcher-reader.yaml`](../harvester/homerun2-schedule-pitcher-reader.yaml),
kubeconfig in
[`homerun2-schedule-pitcher-agent-harvester.enc.yaml`](./homerun2-schedule-pitcher-agent-harvester.enc.yaml)).
k8s-pitcher's error events reach Teams through the `teams-homerun2-dev` output.

**Every version is pinned in this directory** -- `*_VERSION` substitutes,
OCIRepository `tag` and `newTag`, each annotated `# datasource=docker depName=…`
-- and `renovate.json` at the repo root picks them up. The stack used to follow
flux-apps `main`'s defaults, so a release arrived whenever someone bumped a
default upstream, unannounced.

### The real devices: LED matrix and WLED

Three pieces of hardware hang off this stack (since 2026-09-28; the second WLED since 2026-11-17):

| Device | Address | Fed by |
|---|---|---|
| 64x64 LED matrix, Raspberry Pi ([`hosts/matrix`](../../hosts/matrix/README.md)) | `matrix.sthings.lab` (.120) | its own led-catcher, reading the `messages` and `tabletennis` streams from this cluster's Redis over the LAN; in the portal as `/matrix` |
| WLED, ESP32, 36 LEDs | `wled-matrix.sthings.lab` (.123) | the table tennis demo's light-catcher ([`light-catcher-tabletennis.yaml`](./light-catcher-tabletennis.yaml), profile in [`../homerun2-dev-light`](../homerun2-dev-light/profile.yaml)); the cluster's alerts go to the strip below and the wled-mock |
| WLED, ESP32, 144 LEDs | `wled-strip.sthings.lab` (.148) | this cluster's own light-catcher (stream `messages`: alerts, warning and up; profile [`../homerun2-dev-light/profile-strip.yaml`](../homerun2-dev-light/profile-strip.yaml)), since 2026-11-17; every rule also lists the wled-mock in `endpoints` (light-catcher v1.15.0+), so the TV's `wled` card shows the same alerts |

**Redis on the LAN** is [`redis-lb.yaml`](./redis-lb.yaml): a Service
`redis-stack-lb` on `192.168.10.179:6379`, with a Cilium pool of its own that
only that Service can draw from. `.179` is reserved in Clusterbook as
`homerun2-dev-redis`, deliberately without DNS -- a name under
`*.homerun2-dev.sthings.lab` would resolve to the Gateway on `.171`.

```bash
kubectl -n homerun2 get svc redis-stack-lb        # EXTERNAL-IP 192.168.10.179
redis-cli -h 192.168.10.179 -a "$REDIS_PASSWORD" --no-auth-warning ping
kubectl -n homerun2 exec redis-stack-node-0 -c redis -- sh -c \
  'redis-cli -a "$REDIS_PASSWORD" --no-auth-warning XINFO GROUPS messages'
```

**In the portal** the Pi is the card *LED Matrix (Pi)* under
https://portal.homerun2-dev.sthings.lab/ui/matrix, next to the simulator under
`/led`: `matrix|LED Matrix (Pi)=http://matrix.sthings.lab:8080` in
[`sthings-portal.yaml`](./sthings-portal.yaml). The portal forwards
`/matrix/...` unchanged, so the Pi runs with `BASE_PATH=/matrix`
(`led_base_path`, led-catcher v0.19.0 or later for the card's fragment). It is
plain HTTP on 8080, not Caddy's https: the portal image does not carry the
sthings.lab CA.

The Pi's catcher uses its own consumer group, `homerun2-led-matrix`. **It must
not share `homerun2-led-catcher` with the in-cluster simulator:** consumers in
one group split the stream between them, and each would show only every other
message.

**The WLED profile** replaces the base's, which points every rule at the
wled-mock; `HOMERUN2_LIGHT_CATCHER_PROFILE_CM` in
[`homerun2.yaml`](./homerun2.yaml) makes the component mount it (flux#570).
The catcher re-reads it on every message, so an edit applies once the kubelet
has synced the ConfigMap (up to a minute); no restart. Effect names go through
a fixed table in light-catcher v1.2.0, not the device's own list -- only
Solid, Blink, Breathe and Wipe are right; the file explains.

---

### The portal: sthings-portal with ZITADEL login (#560)

[`sthings-portal.yaml`](./sthings-portal.yaml) runs sthings-portal (the
successor of homerun2-portal) on `portal.homerun2-dev.sthings.lab`. Login:
**ZITADEL** on the platform cluster (`https://zitadel.platform.sthings.lab`,
users and roles in [`../platform/zitadel-config`](../platform/zitadel-config/README.md);
`portal-admin` and `portal-user` get in), the local users as **emergency
access**. The CA that verifies ZITADEL is
[`sthings-portal-oidc-ca.yaml`](./sthings-portal-oidc-ca.yaml) (`CN=sthings.lab`).

The Secret `sthings-portal-auth` (`sthings-portal-auth.enc.yaml`) needs the
client secret from ZITADEL, so it is made after the Terraform apply:

```bash
cd ~/projects/harvester
umask 077
htpasswd -nB emergency > /dev/shm/portal-users && test -s /dev/shm/portal-users || echo "htpasswd FAILED"
KUBECONFIG=~/.kube/platform.sthings.lab terraform -chdir=clusters/platform/zitadel-config \
  output -json client_secrets | jq -j '."homerun2-dev"' > /dev/shm/portal-client-secret
openssl rand -base64 48 | tr -d '\n' > /dev/shm/portal-session-key

kubectl create secret generic sthings-portal-auth -n homerun2 \
    --from-file=users=/dev/shm/portal-users \
    --from-file=session-key=/dev/shm/portal-session-key \
    --from-file=oidc-client-secret=/dev/shm/portal-client-secret \
    --dry-run=client -o yaml \
  | sops --encrypt --age age19vgzvmpt9tdlcsu8rzaacj397yz8gguz38nsmuy6eeelt5vjsyms542xtm \
      --encrypted-regex '^(data|stringData)$' --input-type yaml --output-type yaml /dev/stdin \
  > clusters/homerun2-dev/sthings-portal-auth.enc.yaml
shred -u /dev/shm/portal-users /dev/shm/portal-client-secret /dev/shm/portal-session-key
grep -c 'ENC\[' clusters/homerun2-dev/sthings-portal-auth.enc.yaml   # 4
```

**No `htpasswd` on the workstation** (it comes with `apache2-utils`): Python's
`bcrypt` module writes the same `name:bcrypt-hash` line. Use it in place of the
`htpasswd` line above; it asks for the password twice and writes nothing if
they differ:

```bash
python3 -c 'import bcrypt, getpass; p = getpass.getpass("Password: ").encode(); assert p == getpass.getpass("Retype: ").encode(), "passwords differ"; print("emergency:" + bcrypt.hashpw(p, bcrypt.gensalt()).decode())' \
  > /dev/shm/portal-users && test -s /dev/shm/portal-users || echo "bcrypt FAILED"
```

The hash starts with `$2b$` instead of htpasswd's `$2y$`; the portal checks it
with Go's `golang.org/x/crypto/bcrypt`, which takes both (tested 2026-11-19:
`bcrypt.Cost` and `CompareHashAndPassword` on a hash from this command). No
`bcrypt` module: `pip install --user bcrypt` or `apt install python3-bcrypt`.
Passwords longer than 72 bytes are cut (bcrypt) or refused (`bcrypt` >= 5).

The client ID goes into `AUTH_OIDC_CLIENT_ID` in `sthings-portal.yaml`
(`terraform output -json client_ids | jq -r '."homerun2-dev"'`, not a secret).

## What this cluster does not have yet

- **No NFS.** `nfs-csi` is deliberately not selected. The lab's only NFS server
  was `infra.sthings.lab` (`/data/nfs/sthings`), and that host has been
  switched off (#152) with no successor in this repo. Add
  `- ../components/nfs-csi` plus `NFS_SERVER_FQDN` and `NFS_SHARE_PATH` if that
  changes.
- **No ExternalSecrets.** There is no `external-secrets` and no
  `ClusterSecretStore` on this cluster, and the homerun2 stack does not need
  one: it runs `profiles/sops`, whose credentials come from a SOPS-encrypted
  `substituteFrom` Secret in this repo. Adding ESO later means
  `external-secrets` + `external-secrets-vault-store` in the bundle and a
  second OpenBao auth mount (`eso`, policy `read-homerun2-dev`) beside the
  cert-manager one.

---

## 8. The certificate chain

`*.homerun2-dev.sthings.lab` is issued by the lab's OpenBao PKI, not by a
self-signed CA. Three pieces, and they went in in this order:

| | |
|---|---|
| [`openbao/`](./openbao/) | the Kubernetes auth mount on the OpenBao — Terraform, run by a human |
| [`openbao-pki-ca.yaml`](./openbao-pki-ca.yaml) | the root CA cert-manager verifies OpenBao's TLS with |
| `cert-manager-vault-issuer` in [`infra-platform.yaml`](./infra-platform.yaml) | the `ClusterIssuer`, plus `CERT_MANAGER_SELFSIGNED_ISSUER: openbao-pki` |

The order is not a preference. Flux cannot create the auth mount — configuring
one needs an OpenBao token and this cluster's API address — so an issuer shipped
first is a `ClusterIssuer` that cannot log in. See [`openbao/README.md`](./openbao/README.md)
for the apply.

### ca-bundle here, ca-none on platform

`platform` selects the `ca-none` sub-component because its OpenBao runs in the
same cluster over plain HTTP: there is no certificate to verify, and reaching it
through the Gateway instead would be **circular** — that hostname's certificate
is issued by this very issuer.

Neither half of that applies here. OpenBao is on another cluster and reached at
`https://openbao.platform.sthings.lab`, so the issuer has to verify its TLS, and
there is no loop to avoid. Hence the default `ca-bundle` and
`VAULT_ISSUER_CA_SECRET: openbao-pki-ca`.

That CA is byte-identical to `clusters/platform/openbao-pki-ca.yaml` — same
OpenBao, same root. Verified rather than assumed: `sha256 f829dcf7835e47da53c8c2eb`
both in that file and from `https://openbao.platform.sthings.lab/v1/pki/ca/pem`.
A CA certificate is public, so neither copy is encrypted.

### Ready is not proof

cert-manager sets the issuer `Ready` on a successful Vault **login** and never
re-checks the ability to **sign**. A role bound to a policy that grants nothing
logs in perfectly and issues no certificate — the symptom appears at renewal,
months later. Only an issued Certificate is evidence:

```bash
export KUBECONFIG=~/.kube/homerun2-dev
kubectl get clusterissuer openbao-pki                      # Ready=True — necessary, not sufficient
kubectl -n default get certificate wildcard-tls -o wide    # this is the proof
kubectl -n default get certificate wildcard-tls -o jsonpath='{.status.conditions[*].message}'

curl -sk -v https://headlamp.homerun2-dev.sthings.lab/ 2>&1 | grep -E 'subject:|issuer:'
# issuer: CN=sthings.lab   <- OpenBao root, not CN=cluster-ca
```

- **One profile for the stack.** `profiles/sops` carries redis-stack,
  omni-pitcher, core-catcher, scout, notification-catcher, led-catcher,
  light-catcher + wled-mock, demo-pitcher and config-viewer -- see section 7.

---

## 9. The demo: Pong plays tournaments on the TV, the matrix and the strip

homerun2-dev stands in the office next to a TV, the real LED matrix and the
real WLED strip, and nobody plays at it. Since 2026-10-25 its table tennis is a
demo that plays itself (zaehlwerk ADR-0015/16/17, schmetterpause ADR-0027/28):

- **schmetterpause** with eight bot players and an observer `Pong`, every
  result counted at once ([`tabletennis.yaml`](./tabletennis.yaml), flux
  `apps/tabletennis/profiles/sandbox`, namespace `schmetterpause-demo`);
- **zaehlwerk** taking Pong's matches through `MATCHES_TOKEN` and reporting
  them, the score straight into this cluster's Redis on `tabletennis`
  (namespace `zaehlwerk-demo`);
- **zaehlwerk-pong** in league mode with tournaments on: the open places of a
  tournament first, oldest tournament first, the final once the table decides
  it, a random pair when nothing is open. The court runs three times as fast
  as real time (`PONG_COURT_SPEED`, zaehlwerk v0.34.0+), so a best of three
  takes about five minutes;
- **the matrix** (Pi and simulator) reads `messages` and `tabletennis` at once:
  the score stays up, cluster cards pass over it;
- **the strip** belongs to the table
  ([`light-catcher-tabletennis.yaml`](./light-catcher-tabletennis.yaml),
  profile [`../homerun2-dev-light/profile.yaml`](../homerun2-dev-light/profile.yaml)):
  a point on the scorer's half, set and match point pulsing on the holder's
  half, a won set wiped across, a won match in fireworks, a tournament match
  louder, the final loudest, quiet in the evening and at the weekend. The
  cluster's alerts go to the 144-LED strip (`wled-strip.sthings.lab`) and the
  wled-mock, on the TV in the portal (`wled`).

| What | Where |
|---|---|
| Tournaments, table, ranking | https://schmetterpause.homerun2-dev.sthings.lab |
| The running match (spectator screen) | https://zaehlwerk.homerun2-dev.sthings.lab/ui/watch |
| The game itself | https://zaehlwerk-pong.homerun2-dev.sthings.lab (a running game at `/play/<id>`) |
| The game on the TV, every game one after the other | https://zaehlwerk-pong.homerun2-dev.sthings.lab/live (zaehlwerk v0.35.0+) |
| Stop or play the league (TV, matrix and strip go quiet) | the *Liga* card in the lobby, https://zaehlwerk-pong.homerun2-dev.sthings.lab (zaehlwerk v0.37.0+; a restart plays it again) |
| Matrix, strip, mock, alerts in one page | https://portal.homerun2-dev.sthings.lab (`matrix`, `table`, `wled`, `notify`) |

A tournament is created by a person on schmetterpause's tournament page --
sign in, pick the bots, best of 1 or 3, *mit Finale* for the final. Pong takes
it from there and plays the league again when it is done; close it there too.

### Once, before the switch (2026-10-25)

1. **Dump the office copy.** Until this change, schmetterpause here held a
   database of its own (restored from the office 2026-09-28, recreated
   2026-10-03; at the switch 3 players, 10 matches, PIN hashes), backed up
   nightly into
   `s3://schmetterpause-cnpg/schmetterpause-db-homerun2-dev/` (kept 30 days). A
   last dump stays with whoever takes it -- never in git, never on shared
   storage:

   ```bash
   export KUBECONFIG=~/.kube/homerun2-dev
   kubectl -n schmetterpause exec schmetterpause-db-1 -c postgres -- \
     pg_dump -d schmetterpause --no-owner > schmetterpause-homerun2-dev-$(date +%F).sql
   ```

2. **The matches token** into [`homerun2-secrets-subst.enc.yaml`](./homerun2-secrets-subst.enc.yaml):
   `ZAEHLWERK_MATCHES_TOKEN` (`openssl rand -hex 32`). zaehlwerk opens its
   door for Pong with it, and Pong sends it; `tabletennis` does not render
   without it.

   ```bash
   sops clusters/homerun2-dev/homerun2-secrets-subst.enc.yaml   # add ZAEHLWERK_MATCHES_TOKEN
   ```

### Once, after the merge

3. **Delete the old pair.** The `schmetterpause` namespace and its
   CloudNativePG `Cluster` carried `prune: disabled` (the office copy), so they
   outlive the change; `zaehlwerk` goes with the old Kustomization. After the
   dump:

   ```bash
   kubectl delete namespace schmetterpause
   kubectl get ns zaehlwerk 2>/dev/null && kubectl delete namespace zaehlwerk
   ```

   The bucket path `schmetterpause-db-homerun2-dev/` ages out by its 30-day
   retention; nothing writes to it any more.

4. **Name the bots** after the seed Job has run (`kubectl -n schmetterpause-demo
   get job` shows it `Complete`). The seed's names are Ada .. Hanna; here they
   carry table tennis legends, strongest first, and `ZAEHLWERK_PONG_PLAYER_SKILL`
   in [`tabletennis.yaml`](./tabletennis.yaml) gives the strengths by these
   names. A later seed run changes nothing -- it refuses a database with
   players.

   ```bash
   kubectl -n schmetterpause-demo exec -i schmetterpause-db-1 -c postgres -- psql -d schmetterpause -v ON_ERROR_STOP=1 <<'SQL'
   update players set display_name = v.legend
   from (values ('Ada','Waldner'), ('Bert','Ma Long'), ('Cleo','Boll'), ('Dino','Ovtcharov'),
                ('Emil','Zhang Jike'), ('Frida','Persson'), ('Gero','Samsonov'), ('Hanna','Saive'))
        as v(seed, legend)
   where players.display_name = v.seed;
   SQL
   kubectl -n zaehlwerk-demo logs deploy/zaehlwerk-pong | grep -E 'league mode on|PONG_PLAYER_SKILL'
   ```

   Until the rename, Pong plays the seed's names at `mittel` and logs each
   legend it cannot find, once.

5. **Two segments on the strip**, so a point lights one half: in the WLED UI
   (http://wled-matrix.sthings.lab) under *Segments*, segment 0 = LEDs 0-17
   (the left, side a) and segment 1 = LEDs 18-35 (side b), then *Save* the
   layout into the boot preset. While you are there, give the boot preset a
   calm scene -- the profile restores whatever the strip showed before each
   effect, so that scene is what the strip shows between points.

6. **The matrix Pi** reads both streams: re-run its play with
   `led_redis_stream=messages,tabletennis` and led-catcher v0.22.0
   ([`hosts/matrix/README.md`](../../hosts/matrix/README.md)). Needs the
   `container` collection 26.1025.1511 or later, which `hosts/matrix/requirements.yml`
   pins (stuttgart-things/ansible#1421).

### Versions

schmetterpause and zaehlwerk are pinned in [`tabletennis.yaml`](./tabletennis.yaml).
zaehlwerk v0.34.0 is the first with the panel's stake and tournament tags
(what the strip's match-point and final effects match on) and
`PONG_COURT_SPEED`; on an older one only the plain point, set and match
effects play, and the court runs in real time.

### History

Until 2026-10-25 this section described the office's pair running here from
`profiles/sops`, with the office's data restored into it on 2026-09-28 and
backed up nightly (flux#573, harvester#305). That pair is gone; the demo above
replaced it. The office's own instance is homerun2-test1.

## The predecessor, and why it is gone

`bootstrap-xplane` was the singlenode RKE2 VM this one replaces. It was retired
the same day `homerun2-dev` came up: `VirtualMachine`, `PersistentVolumeClaim`
and cloud-init `Secret` deleted on Harvester, the 50Gi Longhorn volume confirmed
released, and its files dropped from this repo.

It was already only a shell by then -- the VM ran, RKE2 did not answer -- and
the reason is worth keeping, because it is a trap this cluster shares. It was
built on `192.168.10.124`, came back from a rebuild on `.125`, and its committed
kubeconfig kept naming `.124`. The cluster read as gone (`no route to host`)
when only its address had moved. See step 3 above: the same DHCP lease applies
here.
