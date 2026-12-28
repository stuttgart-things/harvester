#!/usr/bin/env bash
# UNTESTED DRAFT (stuttgart-things#5872): never run against Kasten, Harvester or
# machinery-hv. See README.md in this directory.
#
# Pauses and releases the Crossplane resources of exactly ONE Harvester VM, so
# that a Kasten restore and Crossplane never write to the VM at the same time.
# Used by the Kasten Blueprint (blueprint.yaml) and by the `kasten:vm-*` tasks.
#
#   vm-pause.sh pause  [VM]   pause, and wait until Crossplane confirms it
#   vm-pause.sh resume [VM]   release what `pause` paused, wait for Synced
#   vm-pause.sh status  VM    show the seven resources
#   vm-pause.sh failed        report a failed restore; changes nothing on machinery-hv
#
# Without VM the name comes from the restore that is running right now:
# RestoreAction -> RestorePoint -> its labels. No name, or more than one
# candidate: abort before anything is written.
set -euo pipefail
shopt -s inherit_errexit # a failed kubectl inside $( ) must stop the script

MACHINERY_KUBECONFIG="${MACHINERY_KUBECONFIG:?kubeconfig of machinery-hv, where the XRs are}"
# Empty inside the hook pod: kubectl then uses the pod's ServiceAccount.
HARVESTER_KUBECONFIG="${HARVESTER_KUBECONFIG:-}"
VM_NAMESPACE="${VM_NAMESPACE:-vms}"         # on Harvester
XR_NAMESPACE="${XR_NAMESPACE:-default}"     # on machinery-hv
# Never touched, whatever name comes in.
PROTECTED_VMS="${PROTECTED_VMS:-ollama-gpu}"
TIMEOUT="${TIMEOUT:-120}"                   # seconds; K10 gives a hook 20 minutes

PAUSED=crossplane.io/paused
# Says that the pause is ours. A pause somebody set by hand is never released.
MARKER=kasten.stuttgart-things.com/paused-for-restore
# Flux undoes kubectl's edits on objects it applies, here the XVirtualMachine,
# except those of this field manager (fluxcd.io/flux/faq).
FIELD_MANAGER=flux-client-side-apply

XRG=resources.stuttgart-things.com
OBJ=objects.kubernetes.m.crossplane.io

log() { echo "$(date -u +%H:%M:%S) $*" >&2; }
die() { log "ABORT: $*"; exit 1; }

mhv() { kubectl --kubeconfig "$MACHINERY_KUBECONFIG" -n "$XR_NAMESPACE" "$@"; }
hv() {
  if [ -n "$HARVESTER_KUBECONFIG" ]; then
    kubectl --kubeconfig "$HARVESTER_KUBECONFIG" -n "$VM_NAMESPACE" "$@"
  else
    kubectl -n "$VM_NAMESPACE" "$@"
  fi
}

check_name() {
  local vm="$1" p
  [ -n "$vm" ] || die "no VM name"
  [[ "$vm" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || die "not a VM name: '$vm'"
  for p in $PROTECTED_VMS; do
    [ "$vm" != "$p" ] || die "$vm is protected"
  done
}

# The VM of the one restore in progress. Two restores at once are ambiguous,
# also when one of them only waits: abort.
vm_from_restore() {
  local actions count rp_name rp_ns rp vm
  actions="$(hv get restoreactions.actions.kio.kasten.io -o json |
    jq -c '[.items[] | select((.status.state // "Pending") | IN("Pending", "Running", "AttemptFailed"))]')"
  count="$(jq length <<<"$actions")"
  [ "$count" = 1 ] || die "$count restores in progress in $VM_NAMESPACE, need exactly 1"
  rp_name="$(jq -r '.[0].spec.subject.name // ""' <<<"$actions")"
  rp_ns="$(jq -r '.[0].spec.subject.namespace // ""' <<<"$actions")"
  [ -n "$rp_name" ] || die "the RestoreAction names no RestorePoint"
  [ "$rp_ns" = "$VM_NAMESPACE" ] || die "RestorePoint is in '$rp_ns', not in $VM_NAMESPACE"
  rp="$(hv get restorepoints.apps.kio.kasten.io "$rp_name" -o json)"
  # A namespace restore point holds every VM of the namespace, ollama-gpu too.
  [ "$(jq -r '.metadata.labels["k10.kasten.io/appType"] // ""' <<<"$rp")" = virtualMachine ] ||
    die "RestorePoint $rp_name is not the restore point of a single VM"
  [ "$(jq -r '.metadata.labels["k10.kasten.io/appNamespace"] // ""' <<<"$rp")" = "$VM_NAMESPACE" ] ||
    die "RestorePoint $rp_name is not from $VM_NAMESPACE"
  vm="$(jq -r '.metadata.labels["k10.kasten.io/appName"] // ""' <<<"$rp")"
  [ -n "$vm" ] || die "RestorePoint $rp_name carries no VM name"
  echo "$vm"
}

get() { mhv get "$1" "$2" -o json; }

# refs <parent json> <child kind>: names of the parent's composed resources.
refs() { jq -r --arg k "$2" '.spec.crossplane.resourceRefs[]? | select(.kind == $k) | .name' <<<"$1"; }

one() {
  local names="$1" what="$2"
  [ "$(grep -c . <<<"$names")" = 1 ] || die "need exactly one $what, got: '${names//$'\n'/ }'"
  echo "$names"
}

owned_by() {
  [ "$(jq -r '.metadata.ownerReferences[]? | select(.controller) | .uid' <<<"$1")" = \
    "$(jq -r .metadata.uid <<<"$2")" ] || die "$3 does not belong to its parent"
}

# Prints "resource name" for the seven resources, parents first. Follows the
# resourceRefs instead of guessing names: two of the three Objects have a
# generated one. Skipped: Objects that only observe (the VMI) or only create
# what is missing (the Namespace), Usages and the AnsibleRun; none of them
# writes to an existing VM.
tree() {
  local vm="$1" xvm hvm vc ci name parent obj policies kind target out="" kinds=""
  xvm="$(get "xvirtualmachines.$XRG" "$vm")" || die "no XVirtualMachine $XR_NAMESPACE/$vm"
  name="$(one "$(refs "$xvm" HarvesterVM)" "HarvesterVM of $vm")"
  hvm="$(get "harvestervms.$XRG" "$name")"
  owned_by "$hvm" "$xvm" "HarvesterVM $name"
  out="xvirtualmachines.$XRG $vm"$'\n'"harvestervms.$XRG $name"
  name="$(one "$(refs "$hvm" VolumeClaim)" "VolumeClaim of $vm")"
  vc="$(get "volumeclaims.$XRG" "$name")"
  owned_by "$vc" "$hvm" "VolumeClaim $name"
  out+=$'\n'"volumeclaims.$XRG $name"
  name="$(one "$(refs "$hvm" CloudInit)" "CloudInit of $vm")"
  ci="$(get "cloudinits.$XRG" "$name")"
  owned_by "$ci" "$hvm" "CloudInit $name"
  out+=$'\n'"cloudinits.$XRG $name"
  for parent in "$hvm" "$vc" "$ci"; do
    for name in $(refs "$parent" Object); do
      obj="$(get "$OBJ" "$name")"
      owned_by "$obj" "$parent" "Object $name"
      policies="$(jq -r '(.spec.managementPolicies // ["*"]) | any(. == "*" or . == "Update" or . == "Delete")' <<<"$obj")"
      [ "$policies" = true ] || continue
      kind="$(jq -r '.spec.forProvider.manifest.kind' <<<"$obj")"
      target="$(jq -r '.spec.forProvider.manifest.metadata | "\(.namespace)/\(.name)"' <<<"$obj")"
      [ "${target%%/*}" = "$VM_NAMESPACE" ] || die "Object $name writes to $target, not to $VM_NAMESPACE"
      [ "$kind" != VirtualMachine ] || [ "$target" = "$VM_NAMESPACE/$vm" ] ||
        die "Object $name writes VM $target, not $VM_NAMESPACE/$vm"
      kinds+="$kind"$'\n'
      out+=$'\n'"$OBJ $name"
    done
  done
  kinds="$(sort <<<"${kinds%$'\n'}" | paste -sd, -)"
  # A second disk that Crossplane creates stops here on purpose. `extraDisks`
  # (crossplane-configurations#618) only attaches PVCs and adds no Object.
  [ "$kinds" = PersistentVolumeClaim,Secret,VirtualMachine ] ||
    die "writing Objects of $vm: '$kinds', expected one PersistentVolumeClaim, one Secret, one VirtualMachine"
  echo "$out"
}

# free | ours | foreign
pause_state() {
  jq -r --arg p "$PAUSED" --arg m "$MARKER" --arg vm "$2" '(.metadata.annotations // {}) as $a
    | if $a[$m] == $vm then "ours" elif $a[$m] != null or $a[$p] == "true" then "foreign" else "free" end' <<<"$1"
}

synced() { jq -r '[.status.conditions[]? | select(.type == "Synced")][0] | "\(.status)/\(.reason)"' <<<"$1"; }

# wait_for <list> <jq condition on the object> <text>
wait_for() {
  local list="$1" cond="$2" what="$3" end res name
  end=$((SECONDS + TIMEOUT))
  while read -r res name; do
    until get "$res" "$name" | jq -e --arg p "$PAUSED" "$cond" >/dev/null; do
      [ "$SECONDS" -lt "$end" ] || die "$res/$name not $what after ${TIMEOUT}s"
      sleep 3
    done
    log "$what: $res/$name"
  done <<<"$list"
}

pause() {
  local vm="$1" list res name obj
  list="$(tree "$vm")"
  # Look at all seven first, then write.
  while read -r res name; do
    obj="$(get "$res" "$name")"
    [ "$(jq -r '.metadata.deletionTimestamp // ""' <<<"$obj")" = "" ] || die "$res/$name is being deleted"
    [ "$(pause_state "$obj" "$vm")" != foreign ] ||
      die "$res/$name is already paused by somebody else; look into it first"
  done <<<"$list"
  while read -r res name; do
    mhv annotate "$res" "$name" "$PAUSED=true" "$MARKER=$vm" --overwrite --field-manager="$FIELD_MANAGER" >&2
  done <<<"$list"
  # The annotation alone is not enough: a reconcile may still be running.
  # shellcheck disable=SC2016
  wait_for "$list" '.metadata.annotations[$p] == "true" and
    ([.status.conditions[]? | select(.type == "Synced")][0].reason == "ReconcilePaused")' paused
  log "OK: 7 resources of $vm are paused"
}

resume() {
  local vm="$1" list res name obj
  list="$(tree "$vm")"
  while read -r res name; do
    obj="$(get "$res" "$name")"
    [ "$(pause_state "$obj" "$vm")" != foreign ] || die "$res/$name is paused, but not by us; nothing released"
  done <<<"$list"
  # Children first, the XVirtualMachine last.
  while read -r res name; do
    obj="$(get "$res" "$name")"
    [ "$(pause_state "$obj" "$vm")" = ours ] || { log "not paused: $res/$name"; continue; }
    mhv annotate "$res" "$name" "$PAUSED-" "$MARKER-" --field-manager="$FIELD_MANAGER" >&2
  done <<<"$(tac <<<"$list")"
  # Not Ready: a VM with runStrategy RerunOnFailure may stay off after a restore.
  # shellcheck disable=SC2016
  wait_for "$list" '.metadata.annotations[$p] == null and
    ([.status.conditions[]? | select(.type == "Synced")][0].status == "True")' synced
  log "OK: Crossplane manages $vm again"
}

status() {
  local vm="$1" list res name obj
  list="$(tree "$vm")"
  while read -r res name; do
    obj="$(get "$res" "$name")"
    printf '%-52s %-32s pause=%-8s synced=%s\n' "$res" "$name" "$(pause_state "$obj" "$vm")" "$(synced "$obj")"
  done <<<"$list"
}

# Reports and leaves the pause alone: Crossplane must not write into half a
# restore. Works without a VM name too, a report must not fail on that.
failed() {
  local vm="" text
  vm="$(vm_from_restore)" || true
  text="Kasten restore of ${vm:-an unknown VM} in $VM_NAMESPACE FAILED. Crossplane resources that are paused on machinery-hv stay paused."
  text+=" Check the VM, then: task kasten:vm-status VM=${vm:-<vm>} / task kasten:vm-resume VM=${vm:-<vm>}"
  log "$text"
  if [ -n "$vm" ]; then bash "$0" status "$vm" >&2 || true; fi
  jq -n --arg ns "$VM_NAMESPACE" --arg vm "$vm" --arg text "$text" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{
    apiVersion: "v1", kind: "Event", type: "Warning", reason: "KastenRestoreFailed", message: $text,
    metadata: {generateName: "kasten-restore-failed-", namespace: $ns},
    involvedObject: (if $vm == "" then {apiVersion: "v1", kind: "Namespace", name: $ns, namespace: $ns}
      else {apiVersion: "kubevirt.io/v1", kind: "VirtualMachine", name: $vm, namespace: $ns} end),
    source: {component: "kasten-vm-pauser"}, firstTimestamp: $now, lastTimestamp: $now, count: 1}' |
    hv create -f - >&2
}

action="${1:-}"
vm="${2:-}"
case "$action" in
  pause | resume)
    if [ -z "$vm" ]; then vm="$(vm_from_restore)"; fi
    check_name "$vm"
    "$action" "$vm"
    ;;
  status)
    check_name "$vm"
    status "$vm"
    ;;
  failed) failed ;;
  *) die "usage: vm-pause.sh pause|resume [VM] | status VM | failed" ;;
esac
