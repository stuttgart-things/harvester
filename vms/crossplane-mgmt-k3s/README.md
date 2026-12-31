# crossplane-mgmt-k3s

Re-runs of `sthings.rke.k3s_cluster` on crossplane-mgmt (single k3s server,
192.168.10.108) for kube-apiserver changes. The cluster was not built from this
repo (`../../clusters/crossplane-mgmt/README.md`); `vars.yaml` names the build
as the node runs it (read 2026-12-07).

Today this carries one thing: the kube-apiserver's `AuthenticationConfiguration`
for ZITADEL logins (harvester#841, #878),
[`authentication-config.yaml`](./authentication-config.yaml). It is the same
file as on the RKE2 clusters (`../homerun2-dev-rke2/`): issuer
`https://zitadel.platform.sthings.lab`, audiences = the lab-wide client IDs
`kubernetes` (kubelogin) and `kubernetes-headlamp`. Users become
`zitadel:<email>`, their roles in project `kubernetes` the groups
`zitadel:k8s-admin|edit|view`. k3s support: sthings-rke 26.1207.1603
(deploy-configure-rke#59).

RBAC: Argo CD Application `oidc-rbac-crossplane-mgmt` on platform
([`../../clusters/platform/clusters/crossplane-mgmt-oidc-rbac.yaml`](../../clusters/platform/clusters/crossplane-mgmt-oidc-rbac.yaml)).

**The admin kubeconfig stays the break-glass path** (#574): certificates and
ServiceAccount tokens are untouched, ZITADEL down only breaks OIDC logins.

## Run

### 1. Node and version

```bash
export KUBECONFIG=~/.kube/crossplane-mgmt
kubectl get node -o wide        # INTERNAL-IP 192.168.10.108 (= ./inv), VERSION v1.36.1+k3s1 (= vars.yaml)
```

A different version in `vars.yaml` than on the node is an **upgrade** (the
install script runs and restarts k3s). Fix `vars.yaml` first.

### 2. The node vs. vars.yaml

The role re-renders `/etc/rancher/k3s/k3s-config.yaml` from the role default
`k3s_config`. Everything except the new `kube-apiserver-arg` must stay:

```bash
ssh sthings@192.168.10.108 'sudo cat /etc/rancher/k3s/k3s-config.yaml; sudo sed -n "/^ExecStart=/,\$p" /etc/systemd/system/k3s.service'
```

Expected today (no OIDC yet):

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
`registries.yaml` (Harbor mirror) is not touched: `k3s_registry_mirrors` is unset.

### 3. RBAC first

```bash
kubectl get clusterrolebinding | grep oidc-k8s   # admin, edit, view, cluster-reader
```

### 4. etcd snapshot (the way back if etcd breaks)

```bash
ssh sthings@192.168.10.108 'sudo k3s etcd-snapshot save --name pre-oidc-841'
```

### 5. The run

**First run: with a restart.** `k3s-config.yaml` gains
`kube-apiserver-arg: ["authentication-config=/etc/rancher/k3s/authn/authentication-config.yaml"]`,
so the role re-runs the k3s install script and then restarts k3s itself (the
script skips the restart for a config-only change). Single node: the
API is gone for about a minute, workloads keep running (the Argo CD sync from
platform retries).

SSH as on platform (`../../clusters/platform/README.md`): `SSH_USER`,
`SSH_PASSWORD` of the node's user.

```bash
cd vms/crossplane-mgmt-k3s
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

**Check that k3s really restarted.** The install script skips the start
when only `k3s-config.yaml` changed ("No change detected so skipping service
start"). Since sthings-rke 26.1207.1603 (role 2026.12.07-1,
deploy-configure-rke#63) the role restarts k3s itself (`Restart k3s to load
the changed config`) and waits for `/readyz`; the first run here, with
26.1207.1602, needed a manual restart. If `ActiveEnterTimestamp` is still
older than the run, restart by hand:

```bash
ssh sthings@192.168.10.108 'systemctl show k3s -p ActiveEnterTimestamp; sudo journalctl -u k3s --since "-15min" | grep -c authentication-config'
ssh sthings@192.168.10.108 'sudo systemctl restart k3s'   # only if the timestamp is old
```

**Later runs that change only the file** restart nothing: the apiserver
reloads it and keeps the old one if it rejects it.

**Exception: the `anonymous` section** (#910). The apiserver does not reload
a file whose `anonymous` differs from the one it started with: it logs
`anonymous: Forbidden: changed from initial configuration file` and keeps the
old file -- JWT settings included, so later ZITADEL changes are blocked too.
The role does not restart k3s for a file-only change, so restart by hand right
after such a run:

```bash
ssh sthings@192.168.10.108 'sudo systemctl restart k3s'
curl -sk -o /dev/null -w "%{http_code}\n" https://192.168.10.108:6443/version   # 401 with anonymous off (403/200 before)
```

`vars.yaml` values win over `--parameters`: `install_cilium`,
`prepare_rancher_ha_nodes` & co. are `false` there for that reason.

### 6. Check

```bash
ssh sthings@192.168.10.108 'sudo cat /etc/rancher/k3s/k3s-config.yaml; sudo ls -l /etc/rancher/k3s/authn/'
kubectl get --raw=/readyz; kubectl get node     # Ready, still v1.36.1+k3s1
kubectl get pods -A | grep -vE "Running|Completed"
kubectl -n kube-system exec ds/cilium -- cilium status --brief   # OK
```

### 7. Verify without a user login

As `../homerun2-dev-rke2/README.md` step 7: a forged token with the right
issuer/audience gets 401 and the apiserver log shows the JWKS fetch from the
node; a device code is issued for the kubelogin client.

### 8. Login with a ZITADEL user

crossplane-mgmt is in the generated kubeconfig
(`../../hack/gen-oidc-clusters.yaml`, context `crossplane-mgmt`):

```bash
kubectl --kubeconfig ~/.kube/harvester-oidc --context crossplane-mgmt auth whoami
# Username zitadel:<email>, Groups [zitadel:k8s-admin system:authenticated]
```

## Last run

**2026-12-07** (#841, phase 1 of #878 on k3s): the first run.

- Before: RBAC `oidc-rbac-crossplane-mgmt` Synced/Healthy (#907, #908); node
  `k3s-config.yaml` and unit equal to what `vars.yaml` renders; etcd snapshot
  `pre-oidc-841-crossplane-mgmt-1796638906`; 0 pods not Running/Completed.
- Run (sthings-rke 26.1207.1602): `ok=28 changed=6 failed=0` -- authn dir +
  file, k3s config, install script, kubeconfig. **k3s was not restarted**
  (deploy-configure-rke#63); `sudo systemctl restart k3s` by hand at 10:27 UTC,
  `/readyz` ok within seconds.
- After: node Ready on `v1.36.1+k3s1` (unchanged), apiserver
  `--authentication-config=/etc/rancher/k3s/authn/authentication-config.yaml`,
  loaded config hash `d4602231…` = the file, 0 pods not Running/Completed,
  Cilium OK.
- Step 7: forged token 401 (JWT authenticator ran), device code issued for
  the kubelogin client. RBAC by impersonation: k8s-admin/edit all yes;
  k8s-view pods + nodes yes, Secrets and create no; no role nothing.
- Side effect: k3s no longer sets `anonymous-auth=false` with an
  authentication config -- anonymous requests get 403 instead of 401,
  `/version` is public (as on the RKE2 clusters): #910.
- **OIDC logins first failed** (`Unauthorized`): the apiserver could not
  resolve the issuer (`oidc authenticator: initializing plugin: … no such
  host`, every 10 s), see below. Fixed on the router with
  `host-record=zitadel.platform.sthings.lab,192.168.10.160` (11:48 UTC); the
  authenticator fetched ZITADEL's keys within seconds, no restart.
- Step 8: `auth whoami` as sthings → `zitadel:sthings@sthings-edge.com`,
  groups `[zitadel:k8s-admin system:authenticated]`; `get nodes` works.

## If OIDC logins fail (Unauthorized)

Look at the authenticator first:

```bash
ssh sthings@192.168.10.108 'sudo journalctl -u k3s --since "-5min" | grep oidc.go | tail -3'
```

`lookup zitadel.platform.sthings.lab: no such host` while `dig`/`getent` on
the node resolve the name: the static k3s binary resolves with musl, and the
router's dnsmasq answers AAAA for wildcard names with NXDOMAIN. Test with the
k3s binary (a dummy kubeconfig, any token):

```bash
ssh sthings@192.168.10.108 'printf "apiVersion: v1\nkind: Config\nclusters: [{name: z, cluster: {server: \"https://zitadel.platform.sthings.lab\", insecure-skip-tls-verify: true}}]\nusers: [{name: u, user: {token: x}}]\ncontexts: [{name: c, context: {cluster: z, user: u}}]\ncurrent-context: c\n" > /tmp/kc
sudo k3s kubectl --kubeconfig /tmp/kc get --raw /debug/healthz; rm /tmp/kc'   # ok
```

Fix: a `host-record` for the name on the router (`../../docs/install.md`,
dnsmasq). The authenticator retries every 10 s; no restart needed.

## If the apiserver does not come back

k3s runs the apiserver in-process: a rejected authentication config stops
`k3s.service` (`journalctl -u k3s`). Way back -- remove the arg and restart:

```bash
ssh sthings@192.168.10.108 'set -e; cd /etc/rancher/k3s
sudo cp --update=none k3s-config.yaml k3s-config.yaml.bak-841
sudo sed -i "/^kube-apiserver-arg:/,+1d" k3s-config.yaml
sudo systemctl restart k3s'
```
