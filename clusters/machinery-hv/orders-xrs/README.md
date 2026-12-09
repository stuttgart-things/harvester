# `machinery-hv` — orders

The orders of machinery-order-service on this cluster
([#927](https://github.com/stuttgart-things/harvester/issues/927)): one file
per order, `<name>-<kind>.yaml`, written by the service's pull request
(GitHub App `machinery-order-bot`). Applied by the Kustomization
`machinery-hv-orders-xrs` in [`../orders.yaml`](../orders.yaml).

**This directory has no `kustomization.yaml`, on purpose** (as LabDA's
`machinery-orders-xrs`, stuttgart-things#4276). Flux applies every manifest in
it, so an order is one new file: two open orders never conflict on a shared
`resources:` list. Do not add one.

Rules as in [`../xrs/`](../xrs/README.md):
- **`prune: false`**: a moved or dropped file must not tear down what the XR
  built.
- **Deleting is two steps, FILE FIRST:** `git rm` the file and merge, then
  `kubectl delete <kind> <name>`. machinery-order-service's teardown does both
  through a pull request.

Which kinds this cluster takes: `allowedKinds` of the ManagementCluster in
[`../machinery-order-service-config/managementcluster-machinery-hv.yaml`](../machinery-order-service-config/managementcluster-machinery-hv.yaml).
