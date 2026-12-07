# catalog/clusters

Backstage `Resource` entities (`spec.type: kubernetes-cluster`), one per
Kubernetes cluster of the lab, named `<cluster>-cluster` (harvester#841). Same
shape as the hand-written ones in stuttgart-things/stuttgart-things
`catalog/clusters/`: links to the cluster's UIs and its GitOps directory,
`owner: team-infrastructure`, `system: harvester`, `dependsOn` the node VM where
the sthings-vms provider has a stable `<vm>-harvester-vm` entity for it.

| Cluster | Entity | kubeconfig (OIDC) |
|---|---|---|
| homerun2-dev | `homerun2-dev-cluster` | yes |
| machinery-hv | `machinery-hv-cluster` | yes |
| crossplane-mgmt | `crossplane-mgmt-cluster` | no (k3s, deploy-configure-rke#59) |
| app-dev-hv | `app-dev-hv-cluster` | no (k3s, deploy-configure-rke#59) |
| platform | `platform-cluster` | no (k3s, deploy-configure-rke#59) |
| harvester | `harvester-cluster` | no |

## Why not in clusters/

Flux applies every YAML in a cluster directory. A `backstage.io/v1alpha1`
Resource is no Kubernetes kind, so its dry-run fails the cluster's root
Kustomization and nothing deploys any more.

## How they get into Backstage

Each file is a `catalog-info.yaml`, so `.backstage/catalog-index.sh index`
lists it in `.backstage/catalog-locations.yaml` (CI does that after every merge
that touches a `catalog-info.yaml`). Backstage on platform reads that Location
(`clusters/platform/apps/backstage.yaml`, rule allows `Resource`) and picks the
entities up on its next catalog refresh. A new cluster: add
`catalog/clusters/<cluster>/catalog-info.yaml`, nothing else to register. A
cluster torn down: delete its directory in the same PR.

## Adding the OIDC link

Once a cluster's apiserver takes ZITADEL logins and the cluster is in
`hack/gen-oidc-clusters.yaml` (which makes `hack/gen-oidc-docs-pages.py` write
the `#<cluster>` anchor and `docs/kubernetes-oidc/harvester/<cluster>.yaml`),
add to its entity:

```yaml
    - url: https://backstage.platform.sthings.lab/docs/default/system/harvester/kubernetes-oidc/#<cluster>
      title: kubeconfig (OIDC)
      icon: docs
    - url: https://stuttgart-things.github.io/harvester/docs/kubernetes-oidc/harvester/<cluster>.yaml
      title: kubeconfig (OIDC) download
      icon: docs
```

Link URLs must be absolute; Backstage rejects relative ones.
