# `machinery-hv` — stable XRs

The orders this cluster owns: the clusters it builds. Applied by the
`machinery-hv-xrs` Kustomization in [`../xrs.yaml`](../xrs.yaml).
The same four rules as the LabDA machinery cluster
([stuttgart-things `machinery-xrs/README.md`](https://github.com/stuttgart-things/stuttgart-things/blob/main/clusters/labda/vsphere/machinery-xrs/README.md)):

1. **`prune: false` on the Kustomization.** Deleting a file must never be what
   tears down a cluster.
2. **`kustomize.toolkit.fluxcd.io/prune: disabled` on every XR**, in case anyone
   flips rule 1.
3. **`stuttgart-things.com/management-cluster: machinery-hv` on every XR**, so the
   object says which cluster reconciles it. An XR applied to crossplane-mgmt
   instead does nothing there -- that cluster has no `ClusterStack` XRD.
4. **Only `spec` and `metadata` in git**, never what Crossplane writes back.
5. **A NEW order sets `spec.rancher.clusterAnnotations:
   {field.cattle.io/no-creator-rbac: "true"}`.** `rancher-mgmt` is the scoped
   ServiceAccount `crossplane-machinery` since 2026-09-28. Without the
   annotation Rancher stamps it as the cluster's creator and gives it
   cluster-owner on every cluster it builds, which undoes the scoping. It is
   honoured at CREATE only: never add it to an existing order -- the webhook
   refuses it next to a creatorId, and the Object would re-apply it for ever.
   `app-dev-hv` was created with the admin credential and keeps it
   (`creatorId: system:admin`). The machine pool's HarvesterConfig cannot carry
   the annotation yet (rancher-cluster v0.11.0 sets it on the Cluster only), so
   the ServiceAccount becomes that HarvesterConfig's creator -- limited to that
   one object.

## Before an order: two clusterbook addresses

Every `ClusterStack` takes **two** addresses from the clusterbook pool
`192.168.10`: one for the node, and one for the gateway/DNS reservation
the clusterbook-operator makes for the Argo CD registration. Check that two
are free before the order PR goes up:

```bash
curl -sk https://clusterbook.platform.sthings.lab/api/v1/networks   # "Available" for 192.168.10 must be >= 2
```

With only one free, the VM still comes up and the order looks fine at
first, but the reservation fails (`409 no available IPs in network`), and the
Argo CD cluster secret, and with it every platform app, waits for ever.
That error only shows in the clusterbook-operator log on platform, not on
the ClusterStack (harvester#351). demo-hv hit exactly this, see *Stop 2* below.
More addresses go into the pool in the live `networks-labul` CR, see
[`../../platform-seeds/networkconfig-networks-labul.yaml`](../../platform-seeds/networkconfig-networks-labul.yaml).

## Deleting an XR

```bash
# 1. a ClusterStack: turn the platform off and let it settle first --
#    the stack-uses-platform Usage blocks a direct delete
kubectl patch clusterstack <name> --type=merge -p '{"spec":{"platformEnabled":false}}'
kubectl delete clusterstack <name>

# 2. only once the object is really gone:
git rm clusters/machinery-hv/xrs/<name>.yaml   # and drop it from kustomization.yaml
```

## Moving an order here from crossplane-mgmt

`tabletennis` is a `RancherCluster` on crossplane-mgmt, not a `ClusterStack`, so
there is nothing to move: it is rebuilt here as a new order and the old one
retired afterwards. Never run both at once -- the two name the same VM, the same
address, the same OpenBao mounts and the same Argo CD registration.

## What is here

| File | Listed | |
|---|---|---|
| `app-dev-hv.yaml` | yes | the first order (2026-09-28), admin credential as creator; homerun2 + tabletennis; Gateway API CRDs incl. experimental TLSRoute via `platform.cni.gatewayAPI.chart.name: gateway-api-crds-tlsroute` (harvester#671); OIDC logins from ZITADEL via `rancher.machineGlobalConfig.kube-apiserver-arg` + `rancher.clusterSpec.rkeConfig.machineSelectorFiles` (harvester#841) |
| `app-dev-hv-backup.yaml` | yes | app-dev-hv's CNPG backup bucket |

## OIDC on app-dev-hv (2026-12-07, harvester#841)

ZITADEL logins on app-dev-hv's kube-apiserver. Rancher owns its k3s config,
so both pieces come through Rancher:

1. **#913** (no effect on the cluster): ConfigMap
   `fleet-default/app-dev-hv-oidc-authn` on platform with the
   AuthenticationConfiguration (same as crossplane-mgmt) and the annotation
   `rke.cattle.io/object-authorized-for-clusters: app-dev-hv` -- without it
   Rancher skips the file silently and the apiserver would not start. RBAC:
   Argo CD `oidc-rbac-app-dev-hv`, checked by impersonation (admin/edit all,
   view no Secrets/create, no role nothing).
2. **#914** (restarts k3s): `spec.rancher.machineGlobalConfig.kube-apiserver-arg`
   + `spec.rancher.clusterSpec.rkeConfig.machineSelectorFiles` in
   `app-dev-hv.yaml`. Before: both composition stages rendered with crossplane
   v2.4.1 against the live state (only the RancherCluster and the
   provisioning Cluster change, by these two keys; the HarvesterConfig does
   not, so no new machine), Rancher webhook dry run, etcd snapshot
   `pre-oidc-841-app-dev-hv-app-dev-hv-pool1-tnqpd-rzd45-1796657848`.

Run: merged 15:37:40 UTC, `flux reconcile ks machinery-hv-xrs` (1h
interval), provisioning Cluster updated 10 s later, Rancher restarted k3s at
15:38:19, `/readyz` ok within 17 s. File on the node 0600 with the
ConfigMap's hash, flag in `config.yaml.d`, same machine (70d), Rancher
ready, 0 broken pods, 0 `oidc.go` errors, a forged token 401 through the JWT
authenticator.

Rollback: remove the arg first, then the file (an apiserver whose flag
points at a missing file does not start).

### Anonymous requests off (#910)

The ConfigMap carries `anonymous: {enabled: false}` like the four playbook
files. The apiserver does not reload a changed `anonymous` section (it logs
`anonymous: Forbidden: changed from initial configuration file` and keeps the
old file), and Rancher writes the file `dynamic`, i.e. without a restart. So:
after the merge, wait until the file on the node has the new content, then
restart k3s by hand -- a service restart, not a config change, so Rancher
does not re-plan:

```bash
ssh sthings@192.168.10.176 'sudo grep -c "enabled: false" /var/lib/rancher/k3s/server/authn/authentication-config.yaml'   # 1
ssh sthings@192.168.10.176 'sudo systemctl restart k3s'
curl -sk -o /dev/null -w "%{http_code}\n" https://192.168.10.176:6443/version   # 401
```

## Build log: demo-hv (2026-09-30, harvester#309 block 4)

The first order with the scoped identity `crossplane-machinery` and
`no-creator-rbac`. Times are UTC.

```bash
# 07:11:46 -- #311 merged
export KUBECONFIG=~/.kube/machinery-hv
flux reconcile ks machinery-hv-xrs -n flux-system --with-source   # applied 1475260
kubectl get clusterstack demo-hv -o wide                          # node-ip -> kubeconfig at 07:11:59
crossplane resource trace clusterstack demo-hv -n default         # `beta trace` is gone in CLI v2.4.1
```

**Stop 1: the Rancher webhook refused the Cluster** (07:11:59):
`admission webhook "rancher.cattle.io.clusters.provisioning.cattle.io" denied the request: Unauthorized`.
Webhook v0.10.6 `validateCloudCredentialAccess` needs `get` on the cloud
credential Secret, and the scoped identity lacked it:

```bash
export KUBECONFIG=~/.kube/platform.sthings.lab
kubectl auth can-i get secret/cc-cl944 -n cattle-global-data \
  --as=system:serviceaccount:crossplane-machinery:crossplane-machinery   # no
```

Fixed by #325 (Role on that one Secret). After it merged (07:16:09):

```bash
flux reconcile ks flux-system -n flux-system --with-source   # on platform
kubectl auth can-i get secret/cc-cl944 -n cattle-global-data --as=...   # yes, 07:16:20
```

The Object retried by itself. The Rancher Cluster was created at ~07:16:57,
**without a `creatorId`** (`no-creator-rbac=true`), so the identity is not
cluster-owner of what it builds. The VM was Running at 07:17:20 (192.168.10.172).
Stages: `access` at 07:25:24, `platform` at 07:26:55.

**Stop 2: clusterbook had no free IP** for the gateway/DNS reservation (the
pool of 8 was full; the node took the last one): `reserve request returned
status 409: {"error":"no available IPs in network"}`. The Argo CD cluster
secret, and with it every platform app, waits on that. The pool was extended in
the live CR (see `../../platform-seeds/networkconfig-networks-labul.yaml`):

```bash
export KUBECONFIG=~/.kube/platform.sthings.lab
curl -sk https://clusterbook.platform.sthings.lab/api/v1/networks   # Total 8, Available 0
kubectl -n clusterbook patch networkconfig networks-labul --type json -p \
  '[{"op":"add","path":"/spec/networks/192.168.10/-","value":"174"},
    {"op":"add","path":"/spec/networks/192.168.10/-","value":"175"}]'   # 07:59:45
kubectl annotate clusterbookcluster demo-hv \
  reconcile.clusterbook/requested-at="$(date -u +%FT%TZ)" --overwrite   # skip the operator's backoff
kubectl get clusterbookcluster demo-hv   # 08:00:15: 192.168.10.175, *.demo-hv.sthings.lab, cluster-demo-hv
```

(The lab was moved to another room between 07:40 and 07:53. demo-hv survived
it at stage `platform`; Backstage did not come up by itself: it started before
the network and hung on `connect EPERM` to Postgres, so it needed
`kubectl -n backstage rollout restart deploy/backstage-deployment`.)

**Stop 3: no network apps.** After the IP, Argo CD had the security and storage
apps but no cert-manager/cilium/trust-manager, and the `platform` stage waits on
`Endpoints cert-manager/cert-manager-webhook`. stuttgart-things/argocd#566 (the
same morning) gates the network AppSets on
`clusterbook.stuttgart-things.com/cluster-ready=true`, which only
clusterbook-operator v0.21.0 stamps; platform ran v0.20.0, so the network AppSets
matched **no** cluster (app-dev-hv's cert-manager app had silently gone too).
Fixed by #332 (08:23:46):

```bash
export KUBECONFIG=~/.kube/platform.sthings.lab
flux reconcile ks flux-system -n flux-system --with-source
flux reconcile ks argocd-platform -n flux-system --with-source
flux reconcile ks argocd-platform-clusterbook-operator -n flux-system
kubectl -n argocd get secret -l argocd.argoproj.io/secret-type=cluster -o json \
  | jq -r '.items[]|(.data.name|@base64d)+" "+(.metadata.labels["clusterbook.stuttgart-things.com/cluster-ready"]//"-")'
# all four clusters: true; network apps back on every cluster
```

**`ready` at 08:26:14.** Without the three stops, rancher -> ready is roughly
15-20 min (VM at +0.5 min, `access` at +8.5 min, `platform` at +10 min).

**Teardown (2026-09-30, after the demo).** Git first, then the cluster: with
`prune: disabled` a merge does not delete the object, it only stops Flux from
re-applying `platformEnabled: true` or recreating it mid-teardown (#340).

```bash
export KUBECONFIG=~/.kube/machinery-hv
flux reconcile ks machinery-hv-xrs -n flux-system --with-source    # demo-hv still there, now unmanaged
kubectl patch clusterstack demo-hv --type=merge -p '{"spec":{"platformEnabled":false}}'   # 15:17:06
kubectl get platform demo-hv-platform -n default                   # gone at 15:17:51
kubectl delete clusterstack demo-hv --wait=false                    # 15:17:59
# 15:18:45: ClusterStack, Rancher Cluster and Harvester VM gone
curl -sk https://clusterbook.platform.sthings.lab/api/v1/networks   # Assigned 7, Available 3: .172/.175 released
```

Checked afterwards: no ClusterbookCluster, no Argo CD cluster secret, apps or
project, no PVC on Harvester, no managed resource or Secret on machinery-hv.
