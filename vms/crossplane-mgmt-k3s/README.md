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
`zitadel:k8s-admin|edit|view`. k3s support: sthings-rke 26.1207.1602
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
so the role re-runs the k3s install script, which restarts k3s. Single node: the
API is gone for about a minute, workloads keep running (the Argo CD sync from
platform retries).

SSH as on platform (`../../clusters/platform/README.md`): `SSH_USER`,
`SSH_PASSWORD` of the node's user.

```bash
cd vms/crossplane-mgmt-k3s
dagger call -m github.com/stuttgart-things/blueprints/vm@v3.12.4 execute-ansible \
  --src "." \
  --playbooks ./plays.yaml \
  --inventory ./inv \
  --ssh-user env:SSH_USER \
  --ssh-password env:SSH_PASSWORD \
  --requirements-data requirements-data.yaml \
  --parameters-file vars.yaml \
  --progress plain -vv
```

**Later runs that change only the file** restart nothing: the apiserver
reloads it and keeps the old one if it rejects it.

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

After this works, add crossplane-mgmt to `../../hack/gen-oidc-clusters.yaml`
(`--import crossplane-mgmt=~/.kube/crossplane-mgmt`), regenerate, and add the
"kubeconfig (OIDC)" link to `../../catalog/clusters/crossplane-mgmt/catalog-info.yaml`
(snippet in `../../catalog/clusters/README.md`). Then:

```bash
kubectl --kubeconfig ~/.kube/harvester-oidc --context crossplane-mgmt auth whoami
# Username zitadel:<email>, Groups [zitadel:k8s-admin system:authenticated]
```

## If the apiserver does not come back

k3s runs the apiserver in-process: a rejected authentication config stops
`k3s.service` (`journalctl -u k3s`). Way back -- remove the arg and restart:

```bash
ssh sthings@192.168.10.108 'set -e; cd /etc/rancher/k3s
sudo cp --update=none k3s-config.yaml k3s-config.yaml.bak-841
sudo sed -i "/^kube-apiserver-arg:/,+1d" k3s-config.yaml
sudo systemctl restart k3s'
```
