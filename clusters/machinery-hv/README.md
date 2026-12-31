# clusters/machinery-hv

The Crossplane management cluster for this lab, built **fresh, beside
crossplane-mgmt**, to run the same package set as the LabDA machinery cluster:
flux's `machinery` Crossplane profile, and with it the `ClusterStack` API that
[`app-dev.yaml`](https://github.com/stuttgart-things/stuttgart-things/blob/main/clusters/labda/vsphere/machinery-xrs/app-dev.yaml)
is written against.

**Status: scaffold.** Nothing here has been built. The VM, the Flux bootstrap
and the OpenBao mount follow the `homerun2-dev` runbook; the Crossplane half
has open points listed at the end.

| | |
|---|---|
| Cluster / VM name | `machinery-hv` |
| LB address | `192.168.10.178`, reserved in Clusterbook (`178:ASSIGNED:DNS:machinery-hv`) -- the Cilium VIP, not the node address |
| Domain | `machinery-hv.sthings.lab` |
| Kubernetes | RKE2 `v1.35.9+rke2r1`, Cilium 1.19.5 (pinned: `cilium_chart_version`), no kube-proxy |
| Harvester image | `sthings-u26-26.924.1008`, 8 vCPU / 16Gi / 80Gi |
| GitOps | Flux, syncing `clusters/machinery-hv`; flux bundles pinned to `v1.233.0` |
| Crossplane | profile `machinery` (catalog 0.10.0) |

## kubectl login via ZITADEL (#842)

The kube-apiserver also accepts ZITADEL logins
(`https://zitadel.platform.sthings.lab`, project `kubernetes`): users become
`zitadel:<email>`, roles `zitadel:k8s-admin|edit|view` (cluster-admin / edit /
view without Secrets, flux component `oidc-rbac` in
[`infra-platform.yaml`](./infra-platform.yaml)). The admin kubeconfig stays
the break-glass path. The apiserver part, its checks and the kubelogin setup:
[`vms/machinery-hv-rke2`](../../vms/machinery-hv-rke2/README.md).

**Headlamp** (`https://headlamp.machinery-hv.sthings.lab`) logs in through ZITADEL
since 2026-12-02 (#888, #878 phase 3): flux component `headlamp-oidc`
instead of `headlamp`, the lab-wide client `kubernetes-headlamp`
(`HEADLAMP_OIDC_*` in [`infra-platform.yaml`](./infra-platform.yaml)), CA
[`headlamp-oidc-trust-bundle.yaml`](./headlamp-oidc-trust-bundle.yaml), client
secret [`headlamp-oidc.enc.yaml`](./headlamp-oidc.enc.yaml) (terraform output
`kubernetes_headlamp_client_secret`). Headlamp passes the user's ID token to
the apiserver, so what a user sees is their `zitadel:k8s-*` role. Token login
is gone; the admin kubeconfig stays the break-glass path. Checks:
`curl -sk https://headlamp.machinery-hv.sthings.lab/config` → `auth_type: oidc`;
`/oidc?cluster=main` → 302 to ZITADEL with client `402191486910922848`.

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

Until then (#878; admin kubeconfig `~/.kube/machinery-hv`):

| App | URL | Way in without ZITADEL |
|---|---|---|
| Tekton Dashboard (oauth2-proxy, [`oauth2-proxy.yaml`](./oauth2-proxy.yaml)) | `https://tekton.machinery-hv.sthings.lab` | `kubectl -n tekton-pipelines port-forward svc/tekton-dashboard 9097` → `http://localhost:9097` |
| machinery-order-service (in the machinery-portal since #927) | `https://machinery-portal.machinery-hv.sthings.lab/orders/` | the portal's emergency user, or `kubectl -n machinery-order-service port-forward svc/machinery-order-service 8080` → `http://localhost:8080/orders/` |
| machinery (in the machinery-portal since #927) | `https://machinery-portal.machinery-hv.sthings.lab/machinery/` | the portal's emergency user, or `kubectl -n machinery port-forward svc/machinery 8080` → `http://localhost:8080/machinery/` |
| Headlamp | `https://headlamp.machinery-hv.sthings.lab` | OIDC only since #888 -- use kubectl |
| Flux web UI | `https://flux.machinery-hv.sthings.lab` | no local login -- kubectl and the flux CLI |
| machinery-portal ([`machinery-portal.yaml`](./machinery-portal.yaml), #681) | `https://machinery-portal.machinery-hv.sthings.lab` | local emergency user, key `users` of `machinery-portal-auth.enc.yaml` (below, "machinery-portal") |
| Grafana | `https://grafana.machinery-hv.sthings.lab` | local `admin`, login form stays on ([`kube-prometheus-stack.yaml`](./kube-prometheus-stack.yaml)) |
| kubectl | -- | the admin kubeconfig always works; OIDC is additional (#842) |

## Kernel pinned to 7.0.0-38-generic (#697)

The node boots **7.0.0-38-generic** on purpose. On 7.0.0-42, the containerd AppArmor
profile `cri-containerd.apparmor.d` denies signals between Postgres processes,
and CNPG databases hang (logins stuck in `authentication`, "too many clients").
The node never booted -42. The pin keeps it from doing so. The same pin is set on the node of **app-dev-hv** (192.168.10.176), which machinery-hv orders as a ClusterStack and which was rolled back from -42 with a reboot.

- `/etc/default/grub`: `GRUB_DEFAULT` points at the -38 entry (original: `/etc/default/grub.bak-697`).
- `apt-mark hold linux-virtual linux-image-virtual linux-headers-virtual linux-headers-generic`: no new kernels, and no kernel security updates.
- Remove the pin only after #697 is fixed: restore the backup, run `update-grub` and `apt-mark unhold` on the same packages, then reboot. Kured (#674) waits for this.

## Why not upgrade crossplane-mgmt

crossplane-mgmt runs Crossplane v2.4.1, so the core is not the problem. Its
packages are: the older family (`rancher-cluster` v0.7.4, `virtual-machine`,
…), `namespace` / `volume-claim` and the Functions under **short** CR names,
Functions from both registries. The flux profile applies the same sources under
derived names, and one source under two CR names is a duplicate lock node --
every package goes `Healthy=False`. The profile README forbids exactly that
layering; `cluster` also needs `rancher-cluster >=v0.8.1`, and `tabletennis`
runs on the 0.7.4 one. stuttgart-things/flux#506 has the full history.

`tabletennis` on crossplane-mgmt was retired on 2026-11-19 in favour of
`app-dev-hv` (harvester#601); there is no successor order for it.

## Layout

```
clusters/machinery-hv/              flux-system syncs this -- only what kustomization.yaml lists
  kustomization.yaml                the Flux objects below, NOT the subdirectories
  git-repos.yaml                    flux-infra / flux-apps @ v1.266.1, flux-machinery @ v1.284.0 (#982)
  infra-platform.yaml               cilium, cert-manager + OpenBao issuer, openebs, UIs
  cicd-platform.yaml                crossplane (profile machinery) + tekton
  fleet-state.yaml                  -> ./fleet-state   prune: true
  xrs.yaml                          -> ./xrs           prune: FALSE
  claim-machinery-api.yaml          claim-machinery-api v0.49.0 (claims.machinery-hv.sthings.lab),
                                    BASE_PATH /claims behind the machinery-portal, own host API only
                                    + -> ./claim-machinery-order (order auth, trust bundle)
  machinery-order-service*.yaml     machinery-order-service (#927): namespace, environment,
                                    CA, 3 SOPS Secrets, CNP, the app
  machinery-order-service-config/   its ManagementCluster machinery-hv (#927 phase 3)
  orders.yaml, orders-xrs/          the orders it writes, one file each, prune: false
  machinery-portal*.yaml            sthings-portal in front of claim-machinery-api (#681):
                                    namespace, auth Secret (SOPS), ZITADEL CA, portal + route
  pki.yaml                          -> ./pki  (the OpenBao CA, after cert-manager)
  openbao/                          the cert-manager auth mount, as homerun2-dev
  fleet-state/                      provider configs, EnvironmentConfigs, secrets
  xrs/                              the ClusterStacks this cluster owns
  pki/                              openbao-pki-ca, in cert-manager's namespace
  claim-machinery-order/            ZITADEL order auth, forwarded user, sthings.lab CA and the
                                    CiliumNetworkPolicy for claim-machinery-api
vms/machinery-hv.*                  the VM shape and the RKE2 vars
```

The content directories sit **in** this one, and `kustomization.yaml` is what
makes that safe. Without it flux-system applies every YAML under
`clusters/machinery-hv` recursively, and a subdirectory would be applied twice,
once without the `dependsOn` gates. With it flux-system applies only the files
listed there. **A new Flux object in this directory has to be added to
`kustomization.yaml`**, or it is never applied. Until 2026-09-27 the three
content directories sat beside this one as `machinery-hv-fleet-state`,
`machinery-hv-xrs` and `machinery-hv-pki`. The Kustomization objects kept those
names; only their `path` moved.

`config.yaml` and `secrets.yaml` do not exist yet -- the Flux bootstrap commits
them (step 4).

## Build, in order

Steps 1-6 are the [`homerun2-dev` runbook](../homerun2-dev/README.md) with the
name swapped; read its warnings there, they all apply.

1. **Reserve the LB address** -- done 2026-09-24, see
   [Log: 1](#1-lb-address-from-clusterbook-2026-09-24).
2. **Encrypted params, dry-run render, bake** -- see
   [Log: 2](#2-vm-parameters-dry-run-render-bake-2026-09-24).
3. **Fetch the kubeconfig** -- done 2026-09-24, see
   [Log: 3](#3-kubeconfig-off-the-node-2026-09-24), including the static DHCP
   lease `be:64:f3:26:1a:60` -> `192.168.10.105` (set on the router by hand,
   2026-09-24 -- `homerun2-dev` lost its etcd peer URL to a lease change,
   harvester#238).
4. **Bootstrap Flux** with `--destination-path clusters/machinery-hv` and a
   `--branch-name`; add the two `detect-secrets` pragmas to the committed
   `config.yaml`.
5. **`kubectl apply -f clusters/machinery-hv/git-repos.yaml`.**
6. **`terraform apply` in `openbao/`**, then let `infra-platform` reconcile.
7. **Watch `cicd-platform`.** `kubectl get pkg` should show the catalog's set,
   all `Healthy`, with long CR names and no duplicates. Then read
   [the provider-kubeconfig note](./fleet-state/README.md#provider-kubeconfig-watch-this-first).
8. **Fleet state**, steps A-D in
   [`./fleet-state/README.md`](./fleet-state/README.md).
9. **First order**: list `app-dev-hv.yaml` in
   [`./xrs`](./xrs/README.md) once the open points
   below are answered.

## machinery-portal (#681)

[sthings-portal](https://github.com/stuttgart-things/flux/tree/main/apps/sthings-portal)
at `https://machinery-portal.machinery-hv.sthings.lab`, in front of
claim-machinery-api (`/claims/ui/`), machinery (`/machinery/`) and
machinery-order-service (`/orders/`, #927). Configured in
[`machinery-portal.yaml`](./machinery-portal.yaml), a written-out copy of the
flux component like homerun2-dev's portal; the settings follow LabDA's
machinery-portal.

- **Login:** ZITADEL on platform, client `machinery-portal-machinery-hv` of the
  **sthings-backstage** project (`../platform/zitadel-config`,
  `claim_machinery_portals`). Only users with a Backstage role get in
  (`backstage-platform` / `backstage-developer`, `users.auto.tfvars`). Their
  roles are forwarded to claim-machinery-api as `X-Forwarded-User` /
  `X-Forwarded-Groups`, and the UI's **Order** accepts them
  (`AUTH_TRUST_FORWARDED_USER`, step 2 of #681). That is safe only because
  nothing else reaches `/ui` with these headers:
  - the portal strips whatever the client sent under these names;
  - the own host `claims.machinery-hv.sthings.lab` serves the API only
    (`/api`, `/health`, `/version`, `/openapi*`; flux `route-api` component in
    [`claim-machinery-api.yaml`](./claim-machinery-api.yaml)) -- the UI is
    only in the portal;
  - [`claim-machinery-order/networkpolicy.yaml`](./claim-machinery-order/networkpolicy.yaml)
    lets in only the gateway, the kubelet, the portal pod and
    machinery-order-service (#927). A new in-cluster caller (Prometheus, ...)
    needs an entry there, or its traffic is dropped.

  `POST /api/v1/claim-templates/{name}/order` never reads the headers: API
  orders always need a ZITADEL bearer token.
- **Emergency access:** the local user `emergency` from the key `users` of
  `machinery-portal-auth.enc.yaml` (#574). Test it after every change of the
  Secret.
- **No Reloader here:** after a change of the Secret or the CA,
  `kubectl -n machinery-portal rollout restart deploy/sthings-portal`.

The Secret `machinery-portal-auth` needs the client secret from ZITADEL. To
(re)create it -- the password is asked twice on the terminal, nothing lands
outside `/dev/shm` and the encrypted file:

```bash
cd ~/projects/harvester
umask 077
python3 -c 'import bcrypt, getpass; p = getpass.getpass("Password: ").encode(); assert p == getpass.getpass("Retype: ").encode(), "passwords differ"; print("emergency:" + bcrypt.hashpw(p, bcrypt.gensalt()).decode())' \
  > /dev/shm/mp-users && test -s /dev/shm/mp-users || echo "bcrypt FAILED"
KUBECONFIG=~/.kube/platform.sthings.lab terraform -chdir=clusters/platform/zitadel-config \
  output -json claim_machinery_portal_client_secrets | jq -j '."machinery-portal-machinery-hv"' > /dev/shm/mp-client-secret
openssl rand -base64 48 | tr -d '\n' > /dev/shm/mp-session-key

kubectl create secret generic machinery-portal-auth -n machinery-portal \
    --from-file=users=/dev/shm/mp-users \
    --from-file=session-key=/dev/shm/mp-session-key \
    --from-file=oidc-client-secret=/dev/shm/mp-client-secret \
    --dry-run=client -o yaml \
  | sops --encrypt --age age19vgzvmpt9tdlcsu8rzaacj397yz8gguz38nsmuy6eeelt5vjsyms542xtm \
      --encrypted-regex '^(data|stringData)$' --input-type yaml --output-type yaml /dev/stdin \
  > clusters/machinery-hv/machinery-portal-auth.enc.yaml
rm -f /dev/shm/mp-users /dev/shm/mp-client-secret /dev/shm/mp-session-key
```

Check after the rollout:

```bash
curl -sk -o /dev/null -w '%{http_code}\n' https://machinery-portal.machinery-hv.sthings.lab/claims/ui/   # 302 to the login
```

## machinery-order-service (#927)

[machinery-order-service](https://github.com/stuttgart-things/machinery-order-service)
(MOS) takes orders, renders them through claim-machinery-api, opens the pull
request in `stuttgart-things/harvester` and follows each order through Flux
and machinery to Ready. It never applies anything itself. Configured in
[`machinery-order-service.yaml`](./machinery-order-service.yaml) (a copy of
the flux component) and
[`machinery-order-service-cluster.yaml`](./machinery-order-service-cluster.yaml)
(the environment, LabDA's keys).

- **Here, not on platform:** the machinery-portal serves it under `/orders/`
  and forwards the user, which MOS may only trust in-cluster behind
  [`machinery-order-service-networkpolicy.yaml`](./machinery-order-service-networkpolicy.yaml).
  The own host `orders.machinery-hv.sthings.lab` serves `/api`, `/health`,
  `/ready`, `/version` only; `/` redirects to the portal.
- **Secrets (SOPS):**
  - `machinery-order-service-github-app.enc.yaml`: the key of the GitHub App
    `machinery-order-bot`, a **byte-identical copy of LabDA's** (same age
    recipient). Rotating it is a change in all three labs.
  - `machinery-order-service-claim-api.enc.yaml`: client credentials of the
    ZITADEL machine user `machinery-order-service` (Terraform outputs
    `claim_machinery_client_ids` / `_client_secrets` of
    `../platform/zitadel-config`), for orders created with kubectl.
  - `machinery-order-service-machinery-grpc.enc.yaml`: Secret `machinery-grpc`,
    machinery's gRPC token (= `MACHINERY_AUTH_TOKEN` of
    `machinery-auth-sops-secrets.enc.yaml`), named by the ManagementCluster.
- **No Reloader:** after a change of the ConfigMap or a Secret,
  `kubectl -n machinery-order-service rollout restart deploy/machinery-order-service`.
- **In the portal** under `/orders/` (#927 phase 4): the portal forwards the
  user; the service renders an order with the orderer's token.
- **claim-machinery-api** (`claim-machinery-order/claim-machinery-order.yaml`):
  `AUTH_SERVICE_CALLERS` = the machine user's id (for Orders created with
  kubectl) and `AUTH_ADMIN_ROLES: backstage-platform`. A non-admin order through
  the service is refused (400: `order_id` / `management_cluster` are not
  parameters of the harvester templates) until the templates declare them.
- **Target cluster:** the ManagementCluster `machinery-hv`
  ([`machinery-order-service-config/managementcluster-machinery-hv.yaml`](./machinery-order-service-config/managementcluster-machinery-hv.yaml),
  `kubectl get mc`): `allowedKinds` ManagedNamespace, AnsibleRun, ClusterStack;
  orders as one file each in [`orders-xrs/`](./orders-xrs/README.md), applied
  by `machinery-hv-orders-xrs` ([`orders.yaml`](./orders.yaml), `prune: false`);
  machinery in-cluster on :50051. No adopt: the XRs in `xrs/` stay
  hand-written.

## Open points

- **`ClusterStack` with `provider: harvester` is not proven.** The XRD accepts
  it and names an EnvironmentConfig as a precondition
  (crossplane-configurations#258 Block B), but no golden test covers a
  ClusterStack on Harvester. Settle with `crossplane render` against the
  fleet-state EnvironmentConfigs before the first order -- in particular which
  `environmentConfig` value reaches the HarvesterVM child.
- **flux `crossplane-capabilities` is not selected**: it depends on the
  `sops-git` Kustomization, which this cluster does not run. The
  `harvester-demo` set can be configured for this lab since flux v1.80.3
  (stuttgart-things/flux#514 -- the `CROSSPLANE_CAPABILITY_HARVESTER_*`
  variables are now passed through, and `CROSSPLANE_CAPABILITY_ANSIBLE_SSH_BACKEND=none`
  lets the cluster supply `ansible-credentials` itself), but sops-git stays a
  hard dependency: it also owns the `stuttgart-things-charts` HelmRepository.
  Worked around in the fleet state until this cluster carries sops-git.
- **Argo CD registration.** The ClusterStack registers built clusters in Argo
  CD through the `argocd-cluster` Configuration; its preconditions on this lab
  (the Argo CD on platform, its provider config) are not in the fleet state yet.
- **Observability on platform's Argo CD** comes from
  `../platform/apps/argocd-platform-observability.yaml` (harvester#753).
  `app-dev-hv.yaml` carries the `observability` profile and store; the
  Alertmanager token is the shared entry `observability/_omni-pitcher`
  (`../platform/openbao/machinery-fleet/shared.tf`), which has to be applied
  first. Logs: `observability-platform/fluent-bit` as a plain label.

## Log -- the commands as they were run

Every command that touched something, in order, with what it returned.
Secrets are never inline: they come from `vms/machinery-hv.params.enc.yaml`
and from `SOPS_AGE_KEY`, which is exported by `~/.bashrc` on the workstation.

### 1. LB address from Clusterbook (2026-09-24)

The homerun2-dev runbook says to pass an explicit `ip`, because `.173`
(`ferdinand`) and `.178` (`martinwolf`) carried stale DNS records. Checked
first -- both are gone, so Clusterbook's auto-assignment is safe:

```bash
# the ledger: 5 of 8 free (.172 .173 .176 .178 .179)
curl -sk https://clusterbook.platform.sthings.lab/api/v1/networks/192.168.10/ips

# the method works (live clusters resolve) ...
dig +short headlamp.homerun2-dev.sthings.lab @192.168.10.1     # 192.168.10.171
# ... and the stale names do not, not even under a wildcard; no PTRs either
dig +short x.ferdinand.sthings.lab  @192.168.10.1              # (empty)
dig +short x.martinwolf.sthings.lab @192.168.10.1              # (empty)
for ip in 172 173 176 178 179; do dig +short -x 192.168.10.$ip @192.168.10.1; done   # (empty)
```

The router's dnsmasq options themselves could not be read: `ssh root@192.168.10.1`
refuses the workstation key (`Permission denied`). The check above is from the
outside only.

```bash
# reserve WITHOUT ip -- Clusterbook picks
curl -sk -X POST https://clusterbook.platform.sthings.lab/api/v1/networks/192.168.10/reserve \
  -H 'Content-Type: application/json' \
  -d '{"cluster":"machinery-hv","status":"ASSIGNED","create_dns":true}'
# {"cluster":"machinery-hv","digit":"178","dns":"ok","ip":"192.168.10.178",...}   HTTP 200

# both halves, not just the API answer
KUBECONFIG=~/.kube/platform.sthings.lab kubectl get networkconfig networks-labul -n clusterbook \
  -o jsonpath='{.spec.networks}' | tr ',' '\n' | grep 178      # "178:ASSIGNED:DNS:machinery-hv"
dig +short headlamp.machinery-hv.sthings.lab @192.168.10.1     # 192.168.10.178
```

Written into `CILIUM_LB_IP_START` / `_STOP` in [`infra-platform.yaml`](./infra-platform.yaml).

### 2. VM parameters, dry-run render, bake (2026-09-24)

The encrypted parameters were written by hand from a plaintext template kept
**outside** the repo, then shredded. SSH key: `~/.ssh/id_ed25519.pub`, the key
crossplane-mgmt's Harvester VMs already trust (`id_ed0815` is the matrix Pi's).

```bash
sops --encrypt --age age19vgzvmpt9tdlcsu8rzaacj397yz8gguz38nsmuy6eeelt5vjsyms542xtm \
  ~/machinery-hv.params-with-credentials.yaml \
  > vms/machinery-hv.params.enc.yaml
sops -d --extract '["vmName"]' vms/machinery-hv.params.enc.yaml   # machinery-hv
shred -u ~/machinery-hv.params-with-credentials.yaml
```

Dry run -- renders, touches no cluster. The first attempt died on a network
blip fetching the module (`Failed to connect to github.com:443`); the retry was
clean:

```bash
dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
  render-harvester-vm \
  --kcl-parameters-file ./vms/machinery-hv.params.yaml \
  contents
# PersistentVolumeClaim machinery-hv-disk-0   80Gi, default/sthings-u26-26.924.1008,
#                                             lh-fdd94630-26a5-4a13-8eed-d905fb9ddfdd
# Secret machinery-hv-cloud-init
# VirtualMachine machinery-hv                 8 cores, 16Gi, default/vms
```

Nothing named `machinery-hv` existed on Harvester beforehand
(`kubectl get vm,pvc,secret -n default` -> NotFound). The bake:

```bash
cd ~/harvester-machinery-hv
export KUBECONFIG=~/.kube/harvester
export ANSIBLE_USER=$(sops -d --extract '["cloudInitUsername"]' ./vms/machinery-hv.params.enc.yaml)
export ANSIBLE_PASSWORD=$(sops -d --extract '["cloudInitPassword"]' ./vms/machinery-hv.params.enc.yaml)

dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
  bake-harvester \
  --kube-config file://$HOME/.kube/harvester \
  --vm-name machinery-hv \
  --namespace default \
  --encrypted-file ./vms/machinery-hv.params.enc.yaml \
  --sops-key env://SOPS_AGE_KEY \
  --ansible-playbooks "sthings.baseos.setup,sthings.rke.rke2_cluster" \
  --ansible-parameters "manage_filesystem=false rke_state=present rke2_k8s_version=1.35.9 rke2_release_kind=rke2r1 cluster_setup=singlenode cluster_name=machinery-hv rke2_cni=none install_cilium=true cilium_chart_version=1.19.5 disableKubeProxy=true rke2_airgapped_installation=true prepare_rancher_ha_nodes=true install_helm_diff=false registry_mirror_url=https://registry-1.docker.io fetched_kubeconfig_path=/tmp/kubeconfig" \
  --inventory-type cluster \
  --ansible-user env://ANSIBLE_USER \
  --ansible-password env://ANSIBLE_PASSWORD \
  --progress plain -vv \
  export --path /tmp/machinery-hv
```

(Run from the Claude Code session with the export path in its scratchpad
instead of `/tmp/machinery-hv`; nothing else differed.)

Result: `Vm.bakeHarvester DONE [11m2s]`, exit 0, and -- the part that counts --
a real `PLAY RECAP` from each playbook, in two separate dagger spans:

```
998 : sthings.baseos.setup      192.168.10.105 : ok=23   changed=5   unreachable=0  failed=0  skipped=27
1001: sthings.rke.rke2_cluster  192.168.10.105 : ok=124  changed=40  unreachable=0  failed=0  skipped=74
```

`ok=124 changed=40` is the recap homerun2-dev produced with the same playbook
set. The VM took `192.168.10.105` from DHCP. This log is also what
stuttgart-things/harvester#251 tests the workflow's per-playbook recap check
against.

### 3. Kubeconfig off the node (2026-09-24)

```bash
export KUBECONFIG=~/.kube/harvester
NODE_IP=$(kubectl get vmi machinery-hv -n default -o jsonpath='{.status.interfaces[0].ipAddress}')
MAC=$(kubectl get vmi machinery-hv -n default -o jsonpath='{.status.interfaces[0].mac}')
echo "$NODE_IP $MAC"            # 192.168.10.105 be:64:f3:26:1a:60

ssh-keygen -f ~/.ssh/known_hosts -R "$NODE_IP"
USER_=$(sops -d --extract '["cloudInitUsername"]' vms/machinery-hv.params.enc.yaml)
ssh -o StrictHostKeyChecking=accept-new -i ~/.ssh/id_ed25519 "$USER_@$NODE_IP" \
  'sudo cat /etc/rancher/rke2/rke2.yaml' \
  | sed "s/127.0.0.1/$NODE_IP/" > ~/.kube/machinery-hv
chmod 600 ~/.kube/machinery-hv
```

Checked on the node, not taken from the recap:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl get nodes -o wide
# machinery-hv   Ready   control-plane,etcd   v1.35.3+rke2r1   192.168.10.105   Ubuntu 26.04.1 LTS
kubectl -n kube-system get ds
# cilium         1/1
# cilium-envoy   1/1          -- and NO kube-proxy, NO canal
```

Encrypted the way every other kubeconfig here is stored (same age recipient as
`dagger … sops encrypt`), and proven to decrypt into a working one:

```bash
sops --encrypt --age age19vgzvmpt9tdlcsu8rzaacj397yz8gguz38nsmuy6eeelt5vjsyms542xtm \
  --input-type yaml --output-type yaml ~/.kube/machinery-hv > secrets/machinery-hv.yaml
sops -d secrets/machinery-hv.yaml | kubectl --kubeconfig /dev/stdin get nodes   # Ready
```

Static lease on the router, set by hand in the DD-WRT UI on 2026-09-24 (the
workstation key is not accepted for ssh there, so this is the one step not
done from a shell): `BE:64:F3:26:1A:60` -> `192.168.10.105`, hostname
`machinery-hv`. Recorded in the lease table in `docs/install.md`.

### 4. Flux bootstrap (2026-09-24)

Synced to the PR branch, not `main` -- `--git-ref` is the bridge the
homerun2-dev runbook describes; `config.yaml` says how to take it back.

```bash
cd ~/harvester-machinery-hv
# GITHUB_USER, GITHUB_TOKEN, AGE_PUB, SOPS_AGE_KEY exported by ~/.bashrc
dagger call -m github.com/stuttgart-things/blueprints/flux@v4.0.0 \
  bootstrap \
  --kube-config file:///home/sthings/.kube/machinery-hv \
  --deploy-operator=true \
  --commit-to-git=true \
  --repository stuttgart-things/harvester \
  --branch-name feat/machinery-hv-scaffold \
  --git-ref refs/heads/feat/machinery-hv-scaffold \
  --destination-path "clusters/machinery-hv" \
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
  --operator-version "0.47.0" \
  --wait-for-reconciliation=true \
  --progress plain
# exit 0, Phase 0-8 all passed; the bot committed config.yaml + secrets.yaml
# (b36b1f1). The one `ERROR:` in the log is `helm plugin install helm-unittest`
# inside the helmfile container -- harmless, nothing depends on it.

git pull --rebase    # then the two detect-secrets pragmas into config.yaml, by hand
```

The log above is the original build with operator `0.47.0`. A new bootstrap
pins `--operator-version "0.64.0"`; the cluster has run it since #866
(2026-12-02), as Flux 2.9.6 needs ≥ 0.61.

Two failures on the first reconcile, both visible only in the cluster:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl get kustomizations,gitrepositories -A
# kustomization/flux-system  False  Secret/cert-manager/openbao-pki-ca not found: namespaces "cert-manager" not found
# gitrepository/flux-system  False  lookup github.com on 10.43.0.10:53: server misbehaving
```

- **The CA deadlock -- a bug in this scaffold.** `openbao-pki-ca.yaml` sat in
  this directory, in a namespace only infra-platform creates, and flux-system
  applies this directory as one unit. Moved to `../machinery-hv-pki` (today `./pki`), applied by
  [`pki.yaml`](./pki.yaml) with `dependsOn: cert-manager-install`.
- **DNS from the pod network is flaky, on both clusters.** CoreDNS forwards to
  the router and gets `read udp 10.42.0.x -> 192.168.10.1:53: i/o timeout`;
  the node itself resolves fine, and a test pod did too a minute later.
  homerun2-dev shows the same: 182 timeouts in its last 200 CoreDNS log lines.
  Not caused by this cluster; a forced reconcile got the source Ready:

```bash
kubectl -n kube-system logs -l k8s-app=kube-dns --tail=15          # the timeouts
kubectl run dnstest --rm -i --restart=Never --image=busybox:1.36 -- nslookup github.com 192.168.10.1
kubectl -n flux-system annotate gitrepository flux-system \
  reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite
```

The DNS flakiness is tracked in stuttgart-things/harvester#252.

#### Upgrading flux-operator

The operator is the bootstrap Helm release `flux-system/flux-operator`, **not
managed from git**, so Renovate never bumps it (it bumps only the
`flux-operator-monitoring` tag). A Flux version in `config.yaml` that is newer
than the operator supports leaves the FluxInstance **Stalled** while the old
Flux keeps running. Flux 2.9.6 needs operator ≥ 0.61; with 0.42.1/0.47.0 it
failed with `BuildFailed … eventSources/items/properties/kind/enum/-` for
three weeks (#866). `FluxResourceNotReady` now covers the FluxInstance.

```bash
helm --kubeconfig ~/.kube/machinery-hv upgrade flux-operator \
  oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator \
  -n flux-system --version 0.64.0 \
  --set web.rbac.createRoles=false --wait
kubectl --kubeconfig ~/.kube/machinery-hv -n flux-system annotate fluxinstance flux \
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

### 5. OpenBao auth mount for cert-manager (2026-09-24)

```bash
cd clusters/machinery-hv/openbao
export VAULT_TOKEN=$(tr -d '[:space:]' < ~/.vaulttoken)

KUBECONFIG_PATH=/home/sthings/.kube/machinery-hv ../../platform/openbao/preflight.sh
# cluster reachable ok / reviewer (exists=false, create=true) ok / openbao ok / VAULT_TOKEN accepted ok

# preflight does not check the policy the role binds -- and a missing one fails silently
curl -sk -H "X-Vault-Token: $VAULT_TOKEN" \
  https://openbao.platform.sthings.lab/v1/sys/policies/acl/pki-issue       # 200, pki/issue/* + pki/sign/*

terraform init
terraform plan -out=tfplan        # Plan: 8 to add, 0 to change, 0 to destroy
terraform apply tfplan            # Apply complete! Resources: 8 added
```

Checked rather than taken from the apply:

```bash
kubectl -n kube-system get sa vault-auth-reviewer                # exists
kubectl get clusterrolebinding kube-system-vault-auth-reviewer-auth-delegator \
  -o jsonpath='{.subjects[0].name}'                              # vault-auth-reviewer, NOT cert-manager
curl -sk -H "X-Vault-Token: $VAULT_TOKEN" \
  https://openbao.platform.sthings.lab/v1/auth/machinery-hv-certmanager/role/certmanager
# bound cert-manager/cert-manager, token_policies [pki-issue], ttl 3600
```

The ClusterIssuer had tried before the mount existed and sat on `403 permission
denied`; cert-manager backs off, so it was nudged:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl annotate clusterissuer openbao-pki resync="$(date +%s)" --overwrite
kubectl get clusterissuer openbao-pki                            # True, "Vault verified"
kubectl -n default get certificate wildcard-tls                  # True -- the proof, not the issuer
kubectl -n default get secret wildcard-tls -o jsonpath='{.data.tls\.crt}' | base64 -d \
  | openssl x509 -noout -subject -issuer
# subject=CN=*.machinery-hv.sthings.lab   issuer=C=DE, O=sva, CN=sthings.lab
curl -sk -o /dev/null -w '%{http_code} %{remote_ip}\n' https://headlamp.machinery-hv.sthings.lab/
# 200 192.168.10.178
```

One line, the whole chain: Clusterbook's wildcard, Cilium announcing `.178`, the
Gateway terminating with a certificate the OpenBao PKI signed.

### 6. Crossplane (2026-09-24)

All 19 Kustomizations Ready, including `cicd-platform`, `machinery-hv-fleet-state`
and `machinery-hv-xrs`:

```bash
kubectl get kustomizations -n flux-system
kubectl get pkg                                                  # 51 packages
kubectl get providers.pkg,configurations.pkg,functions.pkg \
  -o jsonpath='{range .items[*]}{.spec.package}{"\n"}{end}' | sed 's/:[^:]*$//' | sort | uniq -d
# (empty) -- no source under two CR names, the #506 failure mode
kubectl get xrd | wc -l                                          # 32 (+ header)
```

49 of 51 packages Healthy. The two that are not, and why:

```bash
kubectl get providerrevisions -l pkg.crossplane.io/package=stuttgart-things-provider-kubeconfig-xpkg \
  -o jsonpath='{.items[*].status.conditions[?(@.type=="RuntimeHealthy")].message}'
# cannot get referenced deployment runtime config: DeploymentRuntimeConfig "provider-kubeconfig" not found
# vshn-provider-minio: the same, for "provider-minio"
```

The profile points both providers at a runtime config it does not ship; on
LabDA the fleet state brings them (`provider-kubeconfig-vault` chart,
`provider-minio-runtime.yaml`). It does **not** block anything --
`crossplane-configs`' health check reads Configurations only -- but until the
two DRCs exist, provider-kubeconfig (every RemoteCluster, so every
ClusterStack) and provider-minio do not run. See
[the fleet-state README](./fleet-state/README.md#provider-kubeconfig-watch-this-first).

### 7. Fleet state A-D (2026-09-24)

OpenBao side -- a Terraform root of its own, with every AppRole tested by a real
login; details and the permission table in
[`../platform/openbao/machinery-fleet/README.md`](../platform/openbao/machinery-fleet/README.md):

```bash
cd clusters/platform/openbao/machinery-fleet
export VAULT_TOKEN=$(tr -d '[:space:]' < ~/.vaulttoken)
terraform init -plugin-dir=../../../machinery-hv/openbao/.terraform/providers   # registry unreachable
terraform plan -out=tfplan        # 19 to add, 0 to change, 0 to destroy
terraform apply tfplan
./render-fleet-secrets.sh         # 10 Secrets, encrypted into machinery-hv/fleet-state/secrets
```

Cluster side, after the push:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl -n flux-system get kustomization machinery-hv-fleet-state      # True @ 69e2837
kubectl get appsecretprofiles                                          # 4 Ready
kubectl get clusterproviderconfigs.vault.m.upbound.io                  # vault, vault-cluster-secrets, vault-kubeconfig-writer
kubectl get environmentconfigs                                         # + cluster-vault-sthings-lab
```

The fleet-state Kustomization needed an explicit `spec.decryption` -- the
FluxInstance's patch reaches `flux-system` only (`kubectl get kustomization
<name> -o jsonpath='{.spec.decryption}'` was empty on every child).

The two provider-kubernetes configs, proven against the RIGHT cluster rather
than just "Ready": an Observe-only Object per config, reading `kube-system`,
compared by UID, then deleted (Observe never touches the target):

```bash
# Object probe-<pc>, managementPolicies [Observe], forProvider.manifest: Namespace kube-system
kubectl get objects.kubernetes.m.crossplane.io -n default probe-harvester \
  -o jsonpath='{.status.atProvider.manifest.metadata.uid}'    # 6cd45ed0-… = harvester's kube-system
# probe-rancher-mgmt                                          # 8acdc777-… = platform's kube-system
kubectl delete objects.kubernetes.m.crossplane.io -n default probe-harvester probe-rancher-mgmt
```

Since 2026-09-28 `rancher-mgmt` is the scoped ServiceAccount
`crossplane-machinery` (`clusters/platform/crossplane-machinery-access.yaml`),
which may NOT read `kube-system`: probe it with an Observe Object on a
provisioning Cluster in `fleet-default` instead (e.g. `app-dev-hv`).

Open: `homerun2/_git-pat` is not seeded.

### 8. provider-kubeconfig and provider-minio (2026-09-24)

The two packages still unhealthy after step 6 both wait on a runtime config the
profile names and does not ship. First attempt: the `provider-kubeconfig-vault`
chart as on LabDA, against OpenBao, with a reader AppRole:

```bash
cd clusters/platform/openbao/machinery-fleet
./render-fleet-secrets.sh K       # crossplane-system/vault-approle (secret-id) + the roleIds values Secret
helm template pkv oci://ghcr.io/stuttgart-things/charts/provider-kubeconfig-vault --version 0.2.0 -f <values>
# 1 ClusterProviderConfig vault-kubeconfigs -> openbao, 1 CA, 1 DeploymentRuntimeConfig
```

It could not install -- on ANY fresh cluster, and so on LabDA's next rebuild too:

```
kubectl -n crossplane-system get helmrelease provider-kubeconfig-vault
# Helm install failed ... resource mapping not found for name: "vault-kubeconfigs" ...
# no matches for kind "ClusterProviderConfig" -- ensure CRDs are installed first
```

The release carries both the runtime config the provider needs to START and a
ClusterProviderConfig whose CRD the RUNNING provider registers. Split
(`./fleet-state/provider-runtime.yaml`): the CA Secret and both
runtime configs as plain manifests; the chart keeps the ClusterProviderConfig
and RBAC, drops its copy of the config with a post-renderer (tested locally with
`helm template | kustomize build`), and retries install without limit.

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl get providers.pkg.crossplane.io stuttgart-things-provider-kubeconfig-xpkg vshn-provider-minio   # both Healthy
# the release had exhausted its old retry budget before the fix landed -- forced once:
kubectl -n crossplane-system annotate helmrelease provider-kubeconfig-vault \
  reconcile.fluxcd.io/requestedAt="$(date +%s)" reconcile.fluxcd.io/forceAt="$(date +%s)" --overwrite
kubectl -n crossplane-system get helmrelease provider-kubeconfig-vault                  # Ready, install succeeded
kubectl get clusterproviderconfigs.kubeconfig.stuttgart-things.com                     # vault-kubeconfigs -> openbao
kubectl get pkg --no-headers | awk '$3!="True"' | wc -l                                # 0 -- 51/51 Healthy
```

Proven end to end, not by the config existing: a kubeconfig written with the
kubeconfig-WRITER AppRole, read back by a RemoteCluster through
`vault-kubeconfigs` (reader AppRole, OpenBao CA), then both removed:

```bash
# POST kubeconfigs/data/zz-probe {"kubeconfig": <machinery-hv's own kubeconfig>}   -> 200 (writer token)
# RemoteCluster zz-probe: providerConfigRef vault-kubeconfigs, source {type: vault, path: zz-probe, key: kubeconfig}
kubectl get remoteclusters.kubeconfig.stuttgart-things.com zz-probe
# Ready=True Available / Synced=True -- atProvider: rke2 v1.35.3+rke2r1, 1 node, apiEndpoint https://192.168.10.105:6443
kubectl delete remoteclusters.kubeconfig.stuttgart-things.com zz-probe
# DELETE kubeconfigs/metadata/zz-probe -> 204
```

### 9. flux v1.80.1 and coredns-lab-zone (2026-09-24)

flux#515 (`serve_stale` in both CoreDNS server blocks, default `24h`) merged as
v1.80.1, which differs from v1.80.0 only in that component. This cluster was
the first to take it: `git-repos.yaml` to `v1.80.1`, and `coredns-lab-zone`
selected in `infra-platform.yaml` with `COREDNS_ZONE: sthings.lab`,
`COREDNS_ZONE_SERVER: "192.168.10.1"`.

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl -n kube-system rollout status deploy/rke2-coredns-rke2-coredns
# 0 of 1 updated replicas are available ... successfully rolled out -- ~47 s from Ready to rolled
kubectl -n kube-system get cm rke2-coredns-rke2-coredns -o jsonpath='{.data.Corefile}'
# sthings.lab.:53 { errors; cache 30 { serve_stale 24h }; forward . 192.168.10.1 }
# .:53 { ... forward . /etc/resolv.conf; cache 30 { serve_stale 24h } ... }

kubectl run dnsprobe2 --rm -i --restart=Never --image=busybox:1.36 -- sh -c 'nslookup <name>'
# github.com                             140.82.121.3
# ghcr.io                                140.82.121.33
# headlamp.machinery-hv.sthings.lab      192.168.10.178
# headlamp.homerun2-dev.sthings.lab      192.168.10.171
# kubernetes.default.svc.cluster.local   10.43.0.1

kubectl -n flux-system get kustomizations        # 20/20 Ready once the new tag had rippled through
kubectl get pkg                                  # 51/51 Healthy -- the profile did not change
```

### 10. `homerun2/_git-pat`, and `crossplane render` of app-dev-hv (2026-09-24)

The shared GitHub token, written straight to OpenBao rather than through
Terraform, so it does not also sit in a state file. Key `githubToken` -- the
property the homerun2 chart reads from that entry (`vaultProperty: githubToken`
in stuttgart-things/argocd `apps/homerun2/install/templates/secrets.yaml`):

```bash
export VAULT_TOKEN=$(tr -d '[:space:]' < ~/.vaulttoken)
python3 -c 'import json,os; print(json.dumps({"data":{"githubToken":open(os.path.expanduser("~/.githubtoken")).read().strip()}}))' \
  | curl -sk -H "X-Vault-Token: $VAULT_TOKEN" -X POST --data @- \
      https://openbao.platform.sthings.lab/v1/homerun2/data/_git-pat      # 200, version 1
# checked: key githubToken, 40 chars ghp_…, and api.github.com/user answers 200 with it
```

Render, against what is INSTALLED on this cluster -- the live Compositions,
the live Function packages, the live EnvironmentConfigs and AppSecretProfiles
as extra resources -- not against a checkout:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl get composition cluster -o yaml          > composition.yaml   # xplane-cluster 0.20.0
kubectl get functions.pkg.crossplane.io -o yaml  # -> functions.yaml, annotated
#   render.crossplane.io/runtime-docker-pull-policy: IfNotPresent, images pre-pulled:
#   crossplane render's own pull ran into its deadline on this uplink
kubectl get environmentconfigs,appsecretprofiles -o yaml > extra.yaml
crossplane render clusters/machinery-hv/xrs/app-dev-hv.yaml composition.yaml functions.yaml \
  --extra-resources extra.yaml --include-function-results
```

Four findings, in the order the render hit them:

1. **The order does not render as the mapping stands.** The `tabletennis`
   profile pulls schmetterpause, whose `-backup` entry reads the shared
   `object-store-backup`:
   `shared object-store-backup has no vault.shared entry in the EnvironmentConfig for environment 'sthings-lab'`.
   It needs a `vault.shared.object-store-backup` entry in
   `cluster-vault-sthings-lab` AND a seeded `schmetterpause/_backup` (S3
   credentials for CloudNativePG backups -- the MinIO on platform is the
   candidate). Added for the render only below, not on the cluster.
2. **The environment reaches the VM** -- the question this render was for. The
   VM is emitted once the RancherCluster publishes `status.nodeCommandSecret`
   (given as an observed resource), and
   `HarvesterVM.spec.environmentConfig: sthings-lab` -- straight from
   `ClusterStack.spec.environmentConfig` (xplane-cluster `logic.k`, `vmChild`).
   Rendered one level further through the live `harvester-vm` Composition:
   namespace `vms`, providerConfig `harvester`, image
   `default/sthings-u26-26.924.1008`, class `lh-fdd94630-…`, network
   `default/vms` -- all from `harvestervm-sthings-lab`.
3. **BLOCKER -- ansible cannot log in.** Rendered one level further again,
   through the `cloud-init` Composition, the VM boots with

   ```
   #cloud-config
   hostname: app-dev-hv
   ssh_pwauth: false
   disable_root: true
   ```

   -- no users, no `chpasswd`, password SSH OFF. The ansible stages log in with
   `tekton-ci/ansible-credentials`, a user and a PASSWORD. The ClusterStack
   passes only `vmName`/`hostname` into `HarvesterVM.spec.cloudInit`, the
   HarvesterVM XRD defaults `sshPasswordAuth: false`, and neither the order
   nor the EnvironmentConfig can set users or password auth. The bake path
   works because blueprints' `harvester-vm` module sets the cloud-init login
   itself. An upstream change in xplane-cluster / harvester-vm.
4. **`manage_filesystem+-true`** is hardcoded into the base-OS stage. On a
   single-root-disk VM that is the `'lvm_disk' is undefined` failure
   homerun2-dev and machinery-hv hit. `spec.ansible.extraVars` is appended
   AFTER it, so `manage_filesystem+-false` there is the likely override --
   unverified which one AnsibleRun lets win.

### 11. Back on main (2026-09-24)

#249 merged as f219d7a; `main` and `feat/machinery-hv-scaffold` were checked
identical for every machinery-hv path first
(`git diff --stat origin/main origin/feat/machinery-hv-scaffold -- clusters/machinery-hv* …` -> empty).
`config.yaml`'s `sync.ref` to `refs/heads/main` in its own PR, merged, THEN the
live instance -- the other order is undone by the next reconcile, because this
file is inside the synced path:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl -n flux-system patch fluxinstance flux --type=merge \
  -p '{"spec":{"sync":{"ref":"refs/heads/main"}}}'
kubectl -n flux-system get gitrepository flux-system -o jsonpath='{.spec.ref}{"  "}{.status.artifact.revision}'
```

### 12. flux v1.80.3 → v1.94.3 → v1.95.0 (2026-09-28)

Three tags in one day, each taken through `git-repos.yaml`, never patched in
place (the bundles own what they apply, so an in-place patch is reverted).

- **v1.80.3** (#257, verified in #258 / harvester#267 step 1): both
  GitRepositories on `v1.80.3`, 20/20 Kustomizations Ready, 51/51 packages
  Healthy, and **no** `harvester-vm-defaults` EnvironmentConfig, so
  `crossplane-capabilities` was not selected by accident.
- **v1.94.3** (#272): the machinery profile's `crossplane-configs` moves
  `cluster:v0.11.10` → `cluster:v0.12.3` (the machine-pool path, harvester#265).
  Rendered at both tags first: every other path byte-identical. `rancher-cluster`
  is a dependency, not in the catalog, so it was patched in place to v0.11.0
  (#265 step 4); Flux does not revert it.
- **v1.95.0** (#276): `COREDNS_ZONE_NODATA_TYPE: AAAA` (stuttgart-things/flux#567),
  so CoreDNS answers AAAA in `sthings.lab` itself and musl in the Ansible pod
  resolves `openbao.platform.sthings.lab` again. About 1 min without cluster DNS.

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl -n flux-system get gitrepository flux-infra flux-apps -o custom-columns=NAME:.metadata.name,REF:.spec.ref.tag
kubectl -n flux-system get kustomizations        # 20/20 Ready
kubectl get pkg                                  # 51/51 Healthy
kubectl get configuration.pkg | grep -E 'cluster' # cluster v0.12.3, rancher-cluster v0.11.0, both Healthy
kubectl get lock lock -o json | jq -r '.packages[].source' | sort | uniq -d   # empty
kubectl get environmentconfigs | grep harvester-vm-defaults                   # nothing
```

### 13. RKE2 v1.35.3 → v1.35.9 in place (2026-10-23)

#491, same procedure as homerun2-dev (its README, "Upgrading Kubernetes in
place"): `execute-ansible` with only `sthings.rke.rke2_cluster` and the
parameters of `vms/machinery-hv.rke2.ansible-vars.yaml`. The role re-runs the
RKE2 install script and restarts `rke2-server`. That is the upgrade. Read the
node IP from the VMI first; the run aborts if it is not `.105`.

```bash
NODE_IP=$(kubectl --kubeconfig ~/.kube/harvester get vmi machinery-hv -n default \
  -o jsonpath='{.status.interfaces[0].ipAddress}')       # 192.168.10.105
export ANSIBLE_USER=$(sops -d --extract '["cloudInitUsername"]' ./vms/machinery-hv.params.enc.yaml)
export ANSIBLE_PASSWORD=$(sops -d --extract '["cloudInitPassword"]' ./vms/machinery-hv.params.enc.yaml)

dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 \
  execute-ansible \
  --playbooks "sthings.rke.rke2_cluster" \
  --hosts "$NODE_IP" \
  --inventory-type cluster \
  --parameters "manage_filesystem=false rke_state=present rke2_k8s_version=1.35.9 rke2_release_kind=rke2r1 cluster_setup=singlenode cluster_name=machinery-hv rke2_cni=none install_cilium=true cilium_chart_version=1.19.5 disableKubeProxy=true rke2_airgapped_installation=true prepare_rancher_ha_nodes=true install_helm_diff=false registry_mirror_url=https://registry-1.docker.io fetched_kubeconfig_path=/tmp/kubeconfig" \
  --ssh-user env://ANSIBLE_USER \
  --ssh-password env://ANSIBLE_PASSWORD \
  --cache-buster "upgrade-$(date +%s)" \
  --progress plain
# PLAY RECAP  192.168.10.105 : ok=135 changed=21 unreachable=0 failed=0 skipped=85   [8m3s]
```

Cilium moved along, 1.19.3 → 1.19.5: without `cilium_chart_version` the role
installs its cilium-cli default (0.19.7). Since #679 both calls above pin
`cilium_chart_version=1.19.5` (the running version, live 2026-11-17), so a
rebuild or k8s upgrade keeps it; raise the pin only for a planned Cilium
upgrade. Needs `sthings.rke` >= 26.1003.1399, older collections ignore it
silently. Gateway API CRDs stay v1.4.1. The
restart is a few minutes without Crossplane reconciling. app-dev-hv runs on its
own VMs and stayed `Ready` in Rancher throughout.

The experimental **TLSRoute CRD v1.4.1** was applied by hand on 2026-11-17
(#671), it is not in git and the rke2 role does not bring it. Without it the
cilium-operator logs `no kind is registered for the type v1alpha2.TLSRouteList`
and never re-resolves HTTPRoutes: a route created before its Service stays at
`BackendNotFound` (cilium/cilium#47819). Raise it with every Gateway API upgrade:

```bash
kubectl apply -f https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/v1.4.1/config/crd/experimental/gateway.networking.k8s.io_tlsroutes.yaml
kubectl -n kube-system rollout restart deploy/cilium-operator
```

Before: 48 errors/h, after: 0; 4/4 HTTPRoutes `ResolvedRefs=True`, all 200.

Before and after, identical except the versions:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl get nodes                       # Ready, v1.35.9+rke2r1, 192.168.10.105, containerd 2.2.7
kubectl -n kube-system get ds           # cilium (v1.19.5), cilium-envoy -- no kube-proxy
kubectl -n kube-system get jobs         # helm-install-rke2-{coredns,metrics-server,runtimeclasses} Complete
kubectl get pkg                         # 51/51 Installed + Healthy
kubectl get clusterstack app-dev-hv     # Synced True, Ready True
kubectl -n flux-system get kustomizations   # all Ready
# machinery / headlamp / flux / tekton .machinery-hv.sthings.lab -> 200
```

### 14. flux v1.95.0 → v1.233.0 (#673, #698, 2026-11-17)

One tag, 138 releases on (#495's v1.179.0 is superseded). Rendered at both
tags, every Kustomization recursively, then `crossplane composition render`
of the live app-dev-hv XRs with old and new Compositions (diff table in the
PR). rancher-cluster, platform and cni compose identically for app-dev-hv,
but **`cluster` v0.16.4 (xplane-cluster 0.27.4) appends `local-storage` to
app-dev-hv's `machineGlobalConfig.disable`**: on the running cluster Rancher
re-plans the node, restarts k3s and k3s deletes the local-path provisioner.
That is a live change of a Rancher cluster; it was taken with an explicit OK
(2026-11-17), after the teams-webhook entry (#702/#703) had made the
ClusterStack `Synced=True` again -- so the new Composition composes on merge.

Before the merge: Harvester snapshot `pre-698-app-dev-hv-20261117` (VirtualMachineBackup
type snapshot, readyToUse), no PVCs on
`local-path` on app-dev-hv, then:

```bash
export KUBECONFIG=~/.kube/machinery-hv
kubectl -n flux-system get gitrepository flux-infra flux-apps -o custom-columns=NAME:.metadata.name,REF:.spec.ref.tag
flux get all -A --status-selector ready=false                               # empty
kubectl get pkg                                                             # all Installed + Healthy
kubectl get lock lock -o json | jq -r '.packages[].source' | sort | uniq -d # empty
kubectl get clusterstack app-dev-hv                                         # Synced True, Ready True
```

Result (merged 10:29Z, sources on v1.233.0 at 10:30Z): 22/22 Kustomizations
Ready, 51/51 packages Healthy (cluster v0.16.4, rancher-cluster v0.12.0, platform
v0.9.0, cni v0.1.5), Crossplane v2.4.2, no lock duplicates, ClusterStack
Synced/Ready. Rancher cluster `app-dev-hv` gen 3 → 4 at 10:31:51Z with
`local-storage` in `machineGlobalConfig.disable`, plan applied 10:32:12Z, no
failures. The node stayed `Ready` and **was not replaced** (same machine and
VM, VMI created 07:30:41Z). On app-dev-hv `local-path-provisioner` and the
`local-path` StorageClass are gone, and `openebs-hostpath` is the only
default; no pod restarted, all Argo apps unchanged. On machinery-hv the
tekton-operator v0.81.2 also rolls out pipelines-as-code (3 new pods,
Running). machinery/headlamp/flux/tekton → 200.
