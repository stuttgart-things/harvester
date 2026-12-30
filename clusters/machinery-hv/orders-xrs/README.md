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
  `kubectl delete <kind> <name>`. machinery-order-service's teardown opens the
  pull request; after the merge
  [`delete-claim-xr.yaml`](../../../.github/workflows/delete-claim-xr.yaml)
  deletes the XR, from the `kvm` runner.

## Pull requests of the order service

| Branch | Check | Allowed |
|---|---|---|
| `change-claim/<name>` | `Verify-Claim-Change` | one order file, only the fields in `CHANGEABLE` of [`hack/claim-change.py`](../../../hack/claim-change.py): the size of an `XVirtualMachine`, upwards |
| `delete-claim/<name>` | `Verify-Claim-Deletion` | delete one order file, kinds and protected names in [`hack/claim-deletion.py`](../../../hack/claim-deletion.py) |

- **`ollama-gpu` is protected**, and so is everything in `../xrs/`: neither
  workflow accepts it. The same goes for a `ManagedNamespace` of `vms`.
- **A bigger VM needs a restart** to get its CPU and memory. There is no resize
  run here, unlike in stuttgart-things.
- **A failed deletion** (runner off, Flux behind): run *Delete Claim XR* by hand
  with the number of the merged pull request.

Which kinds this cluster takes: `allowedKinds` of the ManagementCluster in
[`../machinery-order-service-config/managementcluster-machinery-hv.yaml`](../machinery-order-service-config/managementcluster-machinery-hv.yaml).
Testzeile
