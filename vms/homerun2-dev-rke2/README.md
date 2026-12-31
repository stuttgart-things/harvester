# homerun2-dev-rke2

Re-runs of `sthings.rke.rke2_cluster` on homerun2-dev (single RKE2 server)
after the build, for kube-apiserver changes. The build itself is
`../homerun2-dev.rke2.ansible-vars.yaml` (`bake-harvester`); `vars.yaml` here
names the same build. Modelled on LabUL's
`ansible/exec/labul/machinery-labul-rke2` (stuttgart-things#4879).

Today this carries one thing: the kube-apiserver's `AuthenticationConfiguration`
for ZITADEL logins (harvester#842, phase 1 of #878),
[`authentication-config.yaml`](./authentication-config.yaml). Issuer
`https://zitadel.platform.sthings.lab`, audiences = the lab-wide client IDs
`kubernetes` (kubelogin) and `kubernetes-headlamp` (Headlamp) from
`clusters/platform/zitadel-config` (#879). Users become `zitadel:<email>`,
their roles in project `kubernetes` the groups `zitadel:k8s-admin|edit|view`.
RBAC: flux component `oidc-rbac` in `../../clusters/homerun2-dev/infra-platform.yaml`.

**The admin kubeconfig stays the break-glass path** (#574): certificates and
ServiceAccount tokens are untouched, ZITADEL down only breaks OIDC logins.

## Run

### 1. Node IP (DHCP)

```bash
export KUBECONFIG=~/.kube/homerun2-dev
kubectl get node -o wide        # INTERNAL-IP -- must equal ./inv
```

### 2. config.yaml on the node vs. vars.yaml

The role re-renders `/etc/rancher/rke2/config.yaml` from the vars and restarts
on any change. Everything except the two new keys must stay as it is:

```bash
export ANSIBLE_USER=$(sops -d --extract '["cloudInitUsername"]' ../homerun2-dev.params.enc.yaml)
export ANSIBLE_PASSWORD=$(sops -d --extract '["cloudInitPassword"]' ../homerun2-dev.params.enc.yaml)
ssh $ANSIBLE_USER@192.168.10.117 'sudo grep -v "^token:" /etc/rancher/rke2/config.yaml'
```

Expected today (no OIDC yet): `write-kubeconfig-mode: 644`, `cni: none`, the
`disable:` list of `vars.yaml`, `disable-kube-proxy: true`. After the run,
plus `kube-apiserver-arg` and `kube-apiserver-extra-mount`.

### 3. RBAC first

```bash
kubectl -n flux-system get ks oidc-rbac          # Ready
kubectl get clusterrolebinding | grep oidc-k8s   # admin, edit, view, cluster-reader
```

### 4. etcd snapshot (the way back if etcd breaks)

```bash
ssh $ANSIBLE_USER@192.168.10.117 'sudo rke2 etcd-snapshot save --name pre-oidc-842'
```

### 5. The run

**First run: with a restart** (`rke2_restart_on_config_change=true`): the
build had no authentication config, so `config.yaml` gains the flag and the
mount, and only an rke2-server restart picks them up. Single node: the API is
gone for 1-2 minutes, workloads keep running.

```bash
cd vms/homerun2-dev-rke2
dagger call -m github.com/stuttgart-things/blueprints/vm@v4.0.0 execute-ansible \
  --src "." \
  --playbooks ./plays.yaml \
  --inventory ./inv \
  --ssh-user env://ANSIBLE_USER \
  --ssh-password env://ANSIBLE_PASSWORD \
  --requirements-data requirements-data.yaml \
  --parameters-file vars.yaml \
  --parameters "restart_rke2_already_running=false,rke2_restart_on_config_change=true" \
  --progress plain -vv
```

**Later runs that change only the file**: `rke2_restart_on_config_change=false`.
The apiserver reloads it (`reloaded authentication config`) and keeps the
old one if it rejects it.

**Exception: the `anonymous` section** (#910). The apiserver does not reload
a file whose `anonymous` differs from the one it started with: it logs
`anonymous: Forbidden: changed from initial configuration file` and keeps the
old file -- JWT settings included, so later ZITADEL changes are blocked too.
After a run that changes it, restart the apiserver container. An rke2-server
restart would not do it: the static pod manifest is unchanged, so the kubelet
keeps the running container. The kubelet starts a new one by itself.
`--timeout 90s` is crictl's request deadline: with its 2 s default, `stop`
reports `DeadlineExceeded` while the apiserver is still shutting down
(machinery-hv 2026-12-07; the container was replaced anyway):

```bash
ssh $ANSIBLE_USER@192.168.10.117 'sudo sh -c "export CRI_CONFIG_FILE=/var/lib/rancher/rke2/agent/etc/crictl.yaml; /var/lib/rancher/rke2/bin/crictl --timeout 90s stop --timeout 60 \$(/var/lib/rancher/rke2/bin/crictl ps -q --name kube-apiserver)"'
curl -sk -o /dev/null -w "%{http_code}\n" https://192.168.10.117:6443/version   # 401 with anonymous off (403/200 before)
```

`vars.yaml` values win over `--parameters` (extra vars file appended after
them): `install_cilium`, `update_packages` & co. are `false` there for that
reason.

### 6. Check

```bash
ssh $ANSIBLE_USER@192.168.10.117 'sudo grep -A2 kube-apiserver /etc/rancher/rke2/config.yaml'
kubectl get --raw=/readyz; kubectl get node     # Ready, still v1.35.9+rke2r1
kubectl get pods -A | grep -vE "Running|Completed"
```

### 7. Verify without a user login

These need no ZITADEL password and prove every link except the user's own
login. Admin kubeconfig:

```bash
# a) The apiserver runs exactly the file from git (hash = sha256 of the file)
kubectl get --raw /metrics | grep ^apiserver_authentication_config_controller_last_config_info
sha256sum authentication-config.yaml

# b) A token with the right issuer/audience but a foreign signature: 401, and
#    the apiserver fetched ZITADEL's keys from the node itself (network, DNS
#    and the CA in the file all work). jwt_issuer_hash = sha256 of the issuer URL.
#    (Forge one with any RSA key: header {"alg":"RS256","kid":"x"}, payload
#    iss/aud/email/exp; then curl -H "Authorization: Bearer <jwt>" <api>/api/v1/namespaces)
kubectl get --raw /metrics | grep '^apiserver_authentication_jwt_authenticator_jwks_fetch_last_timestamp_seconds'
#    ... result="success"

# c) ZITADEL hands out a device code for the kubelogin client with the scopes
#    kubelogin asks for (a Headlamp/unknown client gets invalid_client)
curl -s --cacert ~/.config/zitadel/ca-harvester.pem -d client_id=402191486910857312 \
  --data-urlencode "scope=openid email urn:zitadel:iam:org:project:roles offline_access" \
  https://zitadel.platform.sthings.lab/oauth/v2/device_authorization | jq '{verification_uri, expires_in}'
```

### 8. Login with a ZITADEL user

kubelogin ([int128/kubelogin](https://github.com/int128/kubelogin) v1.36.4,
`kubelogin_linux_amd64.zip`) must be in `PATH` as `kubectl-oidc_login`
(installing it on the workstation is part of #842). A user entry next to the
admin one -- #841 brings the shared kubeconfig for every cluster:

```bash
kubectl config set-credentials zitadel-harvester --exec-api-version=client.authentication.k8s.io/v1 \
  --exec-interactive-mode=IfAvailable --exec-command=kubectl --exec-arg=oidc-login --exec-arg=get-token \
  --exec-arg=--oidc-issuer-url=https://zitadel.platform.sthings.lab \
  --exec-arg=--oidc-client-id=402191486910857312 --exec-arg=--grant-type=device-code \
  --exec-arg=--certificate-authority=$HOME/.config/zitadel/ca-harvester.pem \
  --exec-arg=--oidc-extra-scope=email --exec-arg=--oidc-extra-scope=urn:zitadel:iam:org:project:roles \
  --exec-arg=--oidc-extra-scope=offline_access
kubectl config set-context homerun2-dev-zitadel --cluster=default --user=zitadel-harvester   # cluster name in ~/.kube/homerun2-dev
kubectl --context homerun2-dev-zitadel auth whoami
# Username zitadel:<email>, Groups [zitadel:k8s-admin system:authenticated]
```

Open the printed URL, enter the code, log in. A `k8s-view` user lists pods
but no Secrets (`kubectl auth can-i get secrets -A` -> no).

## Last run

**2026-12-02** (#882, phase 1 of #878): the first run, with the restart.

- Before: `oidc-rbac` Ready; node `config.yaml` equal to what `vars.yaml`
  renders (no `token:`); etcd snapshot `pre-oidc-842-homerun2-dev-1796222846`.
- Run: `ok=91 changed=10 unreachable=0 failed=0 skipped=83`, rke2-server
  back after **50 s** (`/readyz`), sthings-rke 26.1124.1555.
- After: node Ready on `v1.35.9+rke2r1` (unchanged), apiserver arg
  `--authentication-config=/etc/rancher/rke2/authn/authentication-config.yaml`,
  Cilium 1.19.5, Flux 49/49 Kustomizations and 12/12 HelmReleases Ready.
- Step 7: (a) config hash `8eb0dd37…` = the file; (b) forged token 401,
  `jwks_fetch … result="success"`; (c) device code issued, verification URI
  `https://zitadel.platform.sthings.lab/device`.
- RBAC by impersonation (`--as-group=zitadel:<role>`): k8s-admin/edit all
  yes; k8s-view pods yes, Secrets no, create Deployment no; no role, nothing.
- ZITADEL side (`terraform plan` no drift): project `kubernetes` with role
  assertion, kubelogin client native/device code, grants sthings, indy,
  tommy k8s-admin, the other five k8s-view.
- **Not yet done:** a login by a real user (step 8) -- needs a ZITADEL
  password in the browser.

## If the apiserver does not come back

Look at why first:

```bash
ssh $ANSIBLE_USER@192.168.10.117 'sudo sh -c "ls -t /var/log/pods/kube-system_kube-apiserver-*/kube-apiserver/*.log | head -1 | xargs tail -5"'
```

A rejected authentication config (`failed to load authentication configuration`):
put a good file in place -- the kubelet restarts the apiserver container by
itself (up to ~5 min crash backoff), no rke2 restart. Or back to no OIDC at
all -- remove flag and mount from `config.yaml` and restart:

```bash
ssh $ANSIBLE_USER@192.168.10.117 'set -e; cd /etc/rancher/rke2
sudo cp --update=none config.yaml config.yaml.bak-842
sudo sed -i "/^kube-apiserver-arg:/,+1d; /^kube-apiserver-extra-mount:/,+1d" config.yaml
sudo systemctl restart rke2-server'
```
