# Restore one VM with Kasten while Crossplane is paused

> **UNTESTED DRAFT.** Nothing here has run against Kasten, Harvester or
> machinery-hv. The scripts ran only against a simulated `kubectl`. Do the
> [test steps](#test-steps-for-the-first-harvester-day) with a throwaway VM
> before anything else. Flux applies nothing from this directory.

Variant A of
[stuttgart-things#5872](https://github.com/stuttgart-things/stuttgart-things/issues/5872).
The restore by hand worked on 2026-12-22
([#980](https://github.com/stuttgart-things/harvester/issues/980)), then through
crossplane-mgmt. Here Kasten does the pausing, and the XRs are on machinery-hv.

| Hook | Action | Does |
|---|---|---|
| `preHook` | `pause` | finds the VM of the running restore, pauses its seven Crossplane resources, waits for `ReconcilePaused` |
| `onSuccess` | `resume` | releases them, waits for `Synced=True` |
| `onFailure` | `failed` | log plus a Warning Event in `vms`; everything stays paused |

The seven: XVirtualMachine, HarvesterVM, VolumeClaim, CloudInit, and the three
Objects that write the VM, its disk and its cloud-init Secret.

| File | Cluster |
|---|---|
| `blueprint.yaml`, `harvester-rbac.yaml`, `vm-pause.sh` (as a ConfigMap) | Harvester |
| `machinery-hv/access.yaml`, `machinery-hv/admission-policy.yaml` | machinery-hv |
| `examples/restoreaction.yaml` | Harvester, one per restore |
| `vm-restore.sh`, tasks `kasten:vm-*` | the reserve, from a workstation |

## Only the one VM

Kasten gives a restore hook the target namespace, not the VM, and `ollama-gpu`
is in `vms` too. The hook therefore reads RestoreAction -> RestorePoint ->
label `k10.kasten.io/appName`. It aborts before the first write when

- not exactly one restore is in progress in `vms` (a waiting one counts),
- the restore point is not of type `virtualMachine`,
- the name is missing or is `ollama-gpu`,
- the resources found are not exactly the seven, or one writes to another VM,
- one of them was already paused by somebody else.

On machinery-hv the admission policy allows one VM name only, so a bug in the
script cannot reach `ollama-gpu` either.

## Access from Harvester to machinery-hv (proposal)

A ServiceAccount `kasten-vm-pauser` on machinery-hv, its token as a kubeconfig
Secret in `kasten-io` on Harvester.

- **RBAC:** `get` and `patch` on the VM's four XRs by name, and on Objects in
  `default`. No `list`, `create` or `delete`, no Secrets.
- **Admission policy:** only the two pause annotations may change. It is not
  optional: `patch` on an Object would otherwise allow writing anything to
  Harvester with Crossplane's credential.
- **What remains:** the account can read an Object whose name it knows,
  cloud-init user data included. K10 is cluster-admin on Harvester and can read
  the token.
- **Token:** 24 hours, made on the day. For permanent use decide between
  rotation and the long-lived token Secret the other accounts here have.

## Setup

Replace `talk-vm` in `machinery-hv/access.yaml` and
`machinery-hv/admission-policy.yaml`. The policy comes first.

```bash
cd clusters/harvester/kasten/vm-restore
M="kubectl --kubeconfig $HOME/.kube/machinery-hv"
H="kubectl --kubeconfig $HOME/.kube/harvester"

$M apply -f machinery-hv/admission-policy.yaml
$M apply -f machinery-hv/access.yaml
$H apply -k .

# The kubeconfig for the hook. Never commit it.
umask 077; K=$(mktemp)
$M config view --raw --minify --flatten -o json | jq \
  --arg t "$($M -n kasten-vm-pauser create token kasten-vm-pauser --duration=24h)" '
  {apiVersion: "v1", kind: "Config", "current-context": "hook",
   clusters: [{name: "machinery-hv", cluster: .clusters[0].cluster}],
   users: [{name: "hook", user: {token: $t}}],
   contexts: [{name: "hook", context: {cluster: "machinery-hv", user: "hook"}}]}' > "$K"
$H -n kasten-io create secret generic machinery-hv-vm-pauser --from-file=kubeconfig="$K"
rm "$K"
```

## Test steps for the first Harvester day

Use a throwaway VM ordered through machinery-hv, with a backup and an export.
**Never start a restore of `ollama-gpu` as a test.** Stop at the first surprise.

**1. Look, change nothing**

- [ ] `$H explain restoreactions.spec --api-version=actions.kio.kasten.io/v1alpha1`: are `hooks` and `preserveVMMacAddresses` there?
- [ ] `$H -n vms get restorepoints.apps.kio.kasten.io --show-labels`: `appType=virtualMachine` and `appName=<vm>` on the exported one too? Does only that one carry `exportProfile`?
- [ ] `task kasten:vm-status VM=<vm>` shows seven resources, `pause=free`

**2. Rights** (`--dry-run=server` goes through RBAC and the policy)

```bash
AS="--as=system:serviceaccount:kasten-vm-pauser:kasten-vm-pauser --dry-run=server"
$M -n default annotate harvestervm talk-vm crossplane.io/paused=true $AS       # allowed
$M -n default annotate harvestervm talk-vm foo=bar $AS                         # denied: annotations
$M -n default annotate harvestervm ollama-gpu crossplane.io/paused=true $AS    # denied: RBAC
$M -n default annotate objects.kubernetes.m.crossplane.io ollama-gpu-vm crossplane.io/paused=true $AS  # denied: policy
$M -n default patch objects.kubernetes.m.crossplane.io talk-vm-vm --type=merge \
  -p '{"spec":{"managementPolicies":["Observe"]}}' $AS                         # denied: spec
```

- [ ] one allowed, four denied

**3. Pause without a restore**

- [ ] `task kasten:vm-pause VM=<vm>`: seven resources `ReconcilePaused`
- [ ] **Does the pause survive Flux?** `flux --kubeconfig ~/.kube/machinery-hv reconcile kustomization machinery-hv-orders-xrs --with-source`, then `kasten:vm-status` again. Flux removes kubectl's annotations unless the field manager is `flux-client-side-apply`; the script sets it
- [ ] `task kasten:vm-resume VM=<vm>`: all `Synced=True`, VM not restarted

**4. The reserve first** (fewer unknowns than the hooks)

- [ ] Write a marker file after the backup, delete another one
- [ ] `task kasten:vm-restore VM=<vm> RESTORE_POINT=<name>`, with a stopwatch
- [ ] Data as in the backup? If VM or disk were not replaced, `overwriteExisting: true` is needed; first check that the restore point holds only this VM
- [ ] **Is the VM running?** Our VMs have `runStrategy: RerunOnFailure`, and the current docs say such a VM stays off after a restore. If so: `virtctl start`
- [ ] MAC and IP unchanged, all seven `Synced` and `Ready`, UID of the VM unchanged after the release, `ollama-gpu` untouched

**5. The hooks**

- [ ] Start the restore; `envsubst` fills in the two variables:

```bash
export VM=<vm> RESTORE_POINT=<name>
envsubst < examples/restoreaction.yaml | $H create -f -
$H -n vms get restoreactions.actions.kio.kasten.io -w      # -> Complete
```

- [ ] Hook pod runs as `kasten-vm-pauser`, starts with both volumes (the docs show no volumes in a Blueprint's `podOverride`), and reaches machinery-hv
- [ ] `pause` finds the VM: is the restore `Pending` or `Running` at that moment, in `onSuccess` too?
- [ ] Same checks as in 4

**6. Failure**

- [ ] Delete the Secret `machinery-hv-vm-pauser`, start a restore: the `preHook` must fail **and the restore must not touch the VM**. The docs do not promise that in so many words
- [ ] Does `onFailure` run then, and write its Event? It works without the Secret
- [ ] Break a restore after the pause (cancel it): the resources stay paused. The docs say hooks may or may not run after a cancel
- [ ] Event visible: `$H -n vms get events --field-selector reason=KastenRestoreFailed`

**7. Dashboard:** see below. Then clean up: delete the Secret, `$H delete -k .`, `$M delete -k machinery-hv`.

## Hooks in the dashboard

**Per the docs yes, for our case unconfirmed.** The
[hooks page](https://docs.kasten.io/8.5.7/kanister/hooks) says that for a
restore the resource a hook works on "can be selected on the dashboard", and the
namespace is used when none is selected. The pages on
[restoring](https://docs.kasten.io/8.5.7/usage/restore) and on
[VMs](https://docs.kasten.io/latest/usage/vm_protection/) do not mention hooks.

- [ ] Restore Points -> type Virtual Machine -> Restore: can all three hooks be chosen?
- [ ] Leave the hook's resource unselected, and turn on **Preserve VM MAC Addresses**

If not, `examples/restoreaction.yaml` is the way, and the dashboard shows its progress.

## Compared with the tested Blueprints

`postgres-blueprint` and `vault-raft-blueprint` in
[platform-engineering-showcase/kasten](https://github.com/stuttgart-things/platform-engineering-showcase/tree/main/kasten)
ran on K10 9.0.12. They back up and restore data; none of them is a hook, so they
do not prove that hooks work.

| | There | Here |
|---|---|---|
| Layout | numbered files, one cluster | no numbers: two clusters, two directories |
| Name | `<what>-bp` in `kasten-io`, camelCase phases | same |
| Selected by | annotation on the workload | `hooks` in the RestoreAction |
| Function | `MultiContainerRun`, `KubeTask` for `delete` | `KubeTask`: no data to stream |
| Image | `.Options.kanisterImage`, else `kanister-tools` | `alpine/k8s`: `kanister-tools` has no `kubectl` and no `jq` |
| ServiceAccount | none set | `kasten-vm-pauser`, so the pod is not cluster-admin |
| `podOverride` | none | needed for the ServiceAccount, the script and the kubeconfig. Kanister 0.120.0 merges it into the pod by container name (read in its source, not tested) |
| Errors | `bash -o errexit -o pipefail -c`, `until` loops without a limit | same flags, but every wait ends after `TIMEOUT`; plus `onFailure` |
| RestoreAction | `${RESTORE_POINT}` through `envsubst` | same, plus `${VM}` |

## Known limits

- **machinery-hv cannot be restored this way.** It is itself a VM on Harvester.
- **A second VolumeClaim aborts.** The `extraDisks` of
  crossplane-configurations#618 (open) are existing PVCs that Crossplane only
  attaches, so such a VM still has its seven resources. Untested; the restore
  may bring back those PVCs too.
- **Restoring several VMs at once aborts.** One after the other.
- `onFailure` writes an Event and a log, no message to homerun2.
- **Alternative since K10 9.0.10:** a BlueprintBinding with `restorePrehook` and
  `restorePosthook` runs per restored resource and would know the VM's name.
  It has no `onFailure`, and `restorePrehook` does not run when the VM is gone.
- The field and label names come from the docs of 8.5.7 and 9.0.x; installed is
  9.0.12.
