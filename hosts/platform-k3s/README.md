# platform-k3s

Re-runs of `sthings.rke.k3s_cluster` on **platform** (single k3s server, bare
metal, 192.168.10.134) for kube-apiserver changes. The cluster was built and is
upgraded with the same playbook (`../../clusters/platform/README.md`); `vars.yaml`
names the build as the node runs it (read 2026-12-07). The files live here and
not under `clusters/platform/`: Flux applies every YAML there as a manifest.

Today this carries one thing: the kube-apiserver's `AuthenticationConfiguration`
for ZITADEL logins (harvester#841, #878),
[`authentication-config.yaml`](./authentication-config.yaml). Same body as on
crossplane-mgmt, app-dev-hv and the RKE2 clusters: issuer
`https://zitadel.platform.sthings.lab`, audiences = the lab-wide client IDs
`kubernetes` (kubelogin) and `kubernetes-headlamp`. Users become
`zitadel:<email>`, their roles in project `kubernetes` the groups
`zitadel:k8s-admin|edit|view`. Needs sthings-rke **26.1207.1603** (k3s restart
after a config change, deploy-configure-rke#63).

RBAC: Flux Kustomization `oidc-rbac`
([`../../clusters/platform/oidc-rbac.yaml`](../../clusters/platform/oidc-rbac.yaml)).

**The admin kubeconfig stays the break-glass path** (#574): certificates and
ServiceAccount tokens are untouched, ZITADEL down only breaks OIDC logins.

**ZITADEL runs on this cluster.** The apiserver does not wait for the issuer:
the JWT authenticator initialises in the background and retries every 10 s, so
k3s comes up while ZITADEL is still starting, and OIDC logins work once it is
back. Nothing else (Rancher, Argo CD, the downstream clusters' apiservers) needs
this apiserver to trust ZITADEL.

## What the run costs

The first run restarts k3s. **Everything on the lab's hub is unreachable for
about a minute or two:** Rancher, OpenBao, Argo CD, Harbor, Backstage, ZITADEL,
MinIO, Grafana/Loki. Workloads keep running (k3s restarts only its own
process); OpenBao unseals itself (static seal). Downstream clusters keep running;
ZITADEL logins everywhere pause until ZITADEL answers again. Pick a time slot.

## Run

### 1. Node and version

```bash
export KUBECONFIG=~/.kube/platform.sthings.lab
kubectl get node -o wide        # INTERNAL-IP 192.168.10.134 (= ./inv), VERSION v1.35.9+k3s1 (= vars.yaml)
```

A different version in `vars.yaml` than on the node is an **upgrade** (the
install script runs and restarts k3s with a new binary). Fix `vars.yaml` first.

### 2. The node vs. vars.yaml

The role re-renders `/etc/rancher/k3s/k3s-config.yaml` from the role default
`k3s_config`. Everything except the new `kube-apiserver-arg` must stay:

```bash
ssh sthings@192.168.10.134 'sudo cat /etc/rancher/k3s/k3s-config.yaml; sudo sed -n "/^ExecStart=/,\$p" /etc/systemd/system/k3s.service'
```

Expected today (no OIDC yet; sha256 `a7542ea1…`, byte-identical to
crossplane-mgmt's before its run):

```yaml
flannel-backend: none
disable-kube-proxy: True
disable-network-policy: True
cluster-init: True
disable:
- servicelb
- traefik
```

and `ExecStart=/usr/local/bin/k3s server '--config=/etc/rancher/k3s/k3s-config.yaml'`.
`registries.yaml` (Harbor mirror) and `cilium.yaml` are not touched.

### 3. RBAC and DNS first

```bash
kubectl get clusterrolebinding | grep oidc-k8s   # admin, edit, view, cluster-reader
```

The k3s binary must resolve the issuer (musl vs. the router's wildcard AAAA
answer, see "If OIDC logins fail"): the router carries
`host-record=zitadel.platform.sthings.lab,192.168.10.160` since 2026-12-07.

### 4. etcd snapshot (the way back if etcd breaks)

```bash
ssh sthings@192.168.10.134 'sudo k3s etcd-snapshot save --name pre-oidc-841-platform'
```

### 5. The run

**First run: with a restart.** `k3s-config.yaml` gains
`kube-apiserver-arg: ["authentication-config=/etc/rancher/k3s/authn/authentication-config.yaml"]`.
The install script skips the restart for that ("No change detected"); the role
restarts k3s itself and waits for `/readyz` (`k3s_restart_on_config_change`,
default true since 2026.12.07-1). This is the first real run of that path.

SSH: `SSH_USER`, `SSH_PASSWORD` of the node's user.

```bash
cd hosts/platform-k3s
dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 execute-ansible \
  --src "." \
  --playbooks ./plays.yaml \
  --inventory ./inv \
  --ssh-user env://SSH_USER \
  --ssh-password env://SSH_PASSWORD \
  --requirements-data requirements-data.yaml \
  --parameters-file vars.yaml \
  --progress plain -vv
```

Expect `Restart k3s to load the changed config` to run and the wait task to
pass. **Still check that k3s really restarted:**

```bash
ssh sthings@192.168.10.134 'systemctl show k3s -p ActiveEnterTimestamp; sudo journalctl -u k3s --since "-15min" | grep -c authentication-config'
```

If the timestamp is older than the run, the role did not restart it
(report it on deploy-configure-rke) -- restart by hand:
`ssh sthings@192.168.10.134 'sudo systemctl restart k3s'`.

**Later runs that change only the file** restart nothing: the apiserver
reloads it and keeps the old one if it rejects it.

**Exception: the `anonymous` section** (#910). The apiserver does not reload
a file whose `anonymous` differs from the one it started with: it logs
`anonymous: Forbidden: changed from initial configuration file` and keeps the
old file -- JWT settings included, so later ZITADEL changes are blocked too.
The role does not restart k3s for a file-only change, so restart by hand right
after such a run:

```bash
ssh sthings@192.168.10.134 'sudo systemctl restart k3s'
curl -sk -o /dev/null -w "%{http_code}\n" https://192.168.10.134:6443/version   # 401 with anonymous off (403/200 before)
```

`vars.yaml` values win over `--parameters`: `install_cilium`,
`prepare_rancher_ha_nodes` & co. are `false` there for that reason.

### 6. Check (the hub)

```bash
ssh sthings@192.168.10.134 'sudo cat /etc/rancher/k3s/k3s-config.yaml; sudo ls -l /etc/rancher/k3s/authn/'
kubectl get --raw=/readyz; kubectl get node     # Ready, still v1.35.9+k3s1
kubectl get pods -A | grep -vE "Running|Completed"
kubectl -n kube-system exec ds/cilium -- cilium status --brief   # OK
flux get kustomizations -A | grep -v True; flux get helmreleases -A | grep -v True
```

As after every k3s restart here (`../../clusters/platform/README.md`):

- **cilium-operator Gateway API controller started?** If it came up while the
  apiserver was unreachable it logs `Required GatewayAPI resources are not
  found`, and new HTTPRoutes stay without status:
  `kubectl -n kube-system rollout restart deploy/cilium-operator`.
- OpenBao unsealed (`kubectl -n openbao exec openbao-0 -- bao status`).
- ZITADEL answers (`curl -s https://zitadel.platform.sthings.lab/debug/ready`),
  Rancher shows harvester and app-dev-hv Active.

### 7. Verify without a user login

A forged token with the right issuer/audience gets 401 through the JWT
authenticator (`apiserver_authentication_jwt_authenticator_latency_seconds_count`
with `result="failure"`), and no `oidc.go` errors in `journalctl -u k3s` once
ZITADEL is up.

### 8. Login with a ZITADEL user

platform is in the generated kubeconfig (`../../hack/gen-oidc-clusters.yaml`,
context `platform`):

```bash
kubectl --kubeconfig ~/.kube/harvester-oidc --context platform auth whoami
# Username zitadel:<email>, Groups [zitadel:k8s-admin system:authenticated]
```

## Last run

**2026-12-07** (#841): the first run, sthings-rke 26.1207.1603.

- Before: node v1.35.9+k3s1, `k3s-config.yaml` `a7542ea1…` as expected, 0 pods
  not Running/Completed, Flux all Ready, 14/14 HTTPRoutes resolved, Rancher
  clusters ready; RBAC `oidc-rbac` Ready (#916), checked by impersonation
  (admin/edit all, view no Secrets/create, no role nothing). etcd snapshot
  `pre-oidc-841-platform-platform-1796659158`.
- Run 15:59:26-16:04:57 UTC: `ok=31 changed=7 failed=0`. **The role
  restarted k3s itself** (`Restart k3s to load the changed config`, 16:04:52)
  and its wait task passed after two retries -- the first real run of
  deploy-configure-rke#63's fix.
- After: flag in `k3s-config.yaml`, file 0600 with git's hash (`38ddc491…`),
  the apiserver's loaded config the same; node Ready, version unchanged. Three
  pods (capi, turtles, cilium-operator) in `Error` right after the restart,
  all Running 16 s later. cilium-operator started its Gateway API controller
  (no `Required GatewayAPI resources are not found`), 14/14 HTTPRoutes
  resolved, Flux all Ready, OpenBao unsealed, ZITADEL / Rancher / Argo CD /
  Backstage / OpenBao / Harbor 200, Rancher clusters ready, Cilium OK.
- Step 7: 0 `oidc.go` errors -- ZITADEL's keys were fetched at 16:05:51,
  ~1 min after the restart, although ZITADEL runs here. Forged token 401
  through the JWT authenticator. Anonymous requests 403 instead of 401
  (#910, as on the other clusters).

## If OIDC logins fail (Unauthorized)

Look at the authenticator first:

```bash
ssh sthings@192.168.10.134 'sudo journalctl -u k3s --since "-5min" | grep oidc.go | tail -3'
```

- Right after a k3s restart: ZITADEL itself may still be starting (it runs
  here). The errors stop once it answers.
- `lookup zitadel.platform.sthings.lab: no such host` while `dig`/`getent`
  resolve the name: the static k3s binary resolves with musl, and the router's
  dnsmasq answers AAAA for wildcard names with NXDOMAIN. Test with the k3s
  binary (a dummy kubeconfig, any token):

```bash
ssh sthings@192.168.10.134 'printf "apiVersion: v1\nkind: Config\nclusters: [{name: z, cluster: {server: \"https://zitadel.platform.sthings.lab\", insecure-skip-tls-verify: true}}]\nusers: [{name: u, user: {token: x}}]\ncontexts: [{name: c, context: {cluster: z, user: u}}]\ncurrent-context: c\n" > /tmp/kc
sudo k3s kubectl --kubeconfig /tmp/kc get --raw /debug/healthz; rm /tmp/kc'   # ok
```

Fix: a `host-record` for the name on the router (`../../docs/install.md`,
dnsmasq). The authenticator retries every 10 s; no restart needed.

## If the apiserver does not come back

k3s runs the apiserver in-process: a rejected authentication config stops
`k3s.service` (`journalctl -u k3s`). Way back -- remove the arg and restart:

```bash
ssh sthings@192.168.10.134 'set -e; cd /etc/rancher/k3s
sudo cp --update=none k3s-config.yaml k3s-config.yaml.bak-841
sudo sed -i "/^kube-apiserver-arg:/,+1d" k3s-config.yaml
sudo systemctl restart k3s'
```

If etcd itself is broken: restore the snapshot from step 4
(`k3s server --cluster-reset --cluster-reset-restore-path=…`, k3s docs).
