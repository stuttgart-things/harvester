#!/usr/bin/env bash
# UNTESTED DRAFT (stuttgart-things#5872), see README.md in this directory.
#
# The reserve for the Blueprint: the same restore from a workstation, with
# admin kubeconfigs and without hooks.
#
#   vm-restore.sh VM RESTORE_POINT
#
# pause -> RestoreAction -> wait -> resume. If anything fails, the resources
# stay paused.
set -euo pipefail
shopt -s inherit_errexit

vm="${1:?VM name}"
rp="${2:?name of the RestorePoint in the namespace vms}"
export MACHINERY_KUBECONFIG="${MACHINERY_KUBECONFIG:-$HOME/.kube/machinery-hv}"
export HARVESTER_KUBECONFIG="${HARVESTER_KUBECONFIG:-$HOME/.kube/harvester}"
export VM_NAMESPACE="${VM_NAMESPACE:-vms}"
RESTORE_TIMEOUT="${RESTORE_TIMEOUT:-1800}"
here="$(cd "$(dirname "$0")" && pwd)"

hv() { kubectl --kubeconfig "$HARVESTER_KUBECONFIG" -n "$VM_NAMESPACE" "$@"; }

labels="$(hv get restorepoints.apps.kio.kasten.io "$rp" -o json | jq -c '.metadata.labels // {}')"
jq -e --arg vm "$vm" --arg ns "$VM_NAMESPACE" '.["k10.kasten.io/appType"] == "virtualMachine"
  and .["k10.kasten.io/appName"] == $vm and .["k10.kasten.io/appNamespace"] == $ns' <<<"$labels" >/dev/null ||
  { echo "ABORT: $rp is not a restore point of the single VM $VM_NAMESPACE/$vm: $labels" >&2; exit 1; }

finished=""
on_exit() {
  [ -n "$finished" ] ||
    echo "NOT FINISHED: $vm may still be paused. Check it, then: task kasten:vm-status VM=$vm / task kasten:vm-resume VM=$vm" >&2
}
trap on_exit EXIT
trap 'exit 130' INT TERM

"$here/vm-pause.sh" pause "$vm"

# Keep in step with examples/restoreaction.yaml (there with hooks).
action="$(jq -n --arg vm "$vm" --arg rp "$rp" --arg ns "$VM_NAMESPACE" '{
  apiVersion: "actions.kio.kasten.io/v1alpha1", kind: "RestoreAction",
  metadata: {generateName: "restore-\($vm)-", namespace: $ns},
  spec: {
    subject: {apiVersion: "apps.kio.kasten.io/v1alpha1", kind: "RestorePoint", name: $rp, namespace: $ns},
    targetNamespace: $ns, preserveVMMacAddresses: true}}' | hv create -f - -o json | jq -r .metadata.name)"
echo "RestoreAction $action"

end=$((SECONDS + RESTORE_TIMEOUT))
while :; do
  state="$(hv get restoreactions.actions.kio.kasten.io "$action" -o json | jq -r '.status.state // "Pending"')"
  echo "$(date +%H:%M:%S) $state"
  case "$state" in
    Complete) break ;;
    Failed | Skipped | Deleting) echo "restore ended as $state" >&2; exit 1 ;;
  esac
  [ "$SECONDS" -lt "$end" ] || { echo "no result after ${RESTORE_TIMEOUT}s" >&2; exit 1; }
  sleep 5
done

"$here/vm-pause.sh" resume "$vm"
finished=1
echo "Done. If the VM is off, start it: virtctl --kubeconfig $HARVESTER_KUBECONFIG -n $VM_NAMESPACE start $vm"
