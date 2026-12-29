#!/usr/bin/env python3
"""Check a change-claim/<name> pull request (harvester#1007): it changes one
order file, and in it only the fields CHANGEABLE lists for the kind.
machinery-order-service opens the pull request; Flux applies the merge.

Adapted from stuttgart-things hack/claim-change.py. Not taken over: the resize
run (resize-<name>.yaml). It is written for NativeProxmoxVM / NativeVsphereVM,
and machinery-order-service renders it only for those two kinds. A resized
XVirtualMachine gets its new CPU and memory when the VM is restarted.

    claim-change.py verify-pr --base <sha> [--head HEAD]
"""
import argparse
import importlib.util
import subprocess
import sys
from pathlib import Path

_spec = importlib.util.spec_from_file_location("claim_deletion", Path(__file__).resolve().parent / "claim-deletion.py")
cd = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cd)
Refused = cd.Refused

# The XVirtualMachine XRD's sizes, smallest first. The disk grows with the size
# and a PVC cannot shrink, so a VM only ever gets bigger.
SIZES = ["small", "medium", "large", "xlarge"]


def check_size(old, new):
    if old not in SIZES or new not in SIZES:
        raise Refused(f"spec.size {old!r} -> {new!r}: not one of {SIZES}")
    if SIZES.index(new) < SIZES.index(old):
        raise Refused(f"spec.size {old} -> {new}: a VM's disk cannot shrink")


# Per kind: changeable field -> check(old, new). Every other field is refused:
# name, os or environment would rebuild the VM or do nothing. A new changeable
# kind gets its entry here and, to be deletable, in KINDS of claim-deletion.py.
# MicroVM is deletable only: changing its egress (spec.allowedHosts) needs the
# host name checks of stuttgart-things hack/claim-change.py first.
CHANGEABLE = {
    "XVirtualMachine": {("spec", "size"): check_size},
}


def flatten(node, prefix=()):
    if isinstance(node, dict) and node:
        out = {}
        for k, v in node.items():
            out.update(flatten(v, prefix + (str(k),)))
        return out
    return {prefix: node}


def check_change(old, new):
    kind = old["kind"]
    if kind not in CHANGEABLE:
        raise Refused(f"{kind} cannot be changed this way, only {sorted(CHANGEABLE)}")
    fo, fn = flatten(old), flatten(new)
    missing = object()
    changed = {k for k in fo.keys() | fn.keys()
               if (type(fo.get(k, missing)), fo.get(k, missing)) != (type(fn.get(k, missing)), fn.get(k, missing))}
    if not changed:
        raise Refused("the change does not change the claim")
    outside = sorted(".".join(k) for k in changed - CHANGEABLE[kind].keys())
    if outside:
        raise Refused(f"{kind}: only {sorted('.'.join(k) for k in CHANGEABLE[kind])} may change, also changed: {outside}")
    for k in changed:
        CHANGEABLE[kind][k](fo.get(k), fn.get(k))
    return [f"{'.'.join(k)}: {fo.get(k)} -> {fn.get(k)}" for k in sorted(changed)]


def cmd_verify_pr(a):
    ch = cd.changes(a.base, a.head)
    if len(ch) != 1 or ch[0][0] != "M":
        raise Refused(f"a claim change modifies exactly one order file and nothing else, got: {ch or 'no change'}")
    p = cd.check_path(ch[0][1])
    old = cd.check_claim(cd.git("show", f"{a.base}:{p}"), p)
    new = cd.check_claim(cd.git("show", f"{a.head}:{p}"), p)
    fields = check_change(old, new)
    print(f"OK: {new['kind']} {new['metadata']['namespace']}/{new['metadata']['name']} ({p}) changes only {fields}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("verify-pr")
    s.add_argument("--base", required=True)
    s.add_argument("--head", default="HEAD")
    a = ap.parse_args()
    try:
        cmd_verify_pr(a)
    except (Refused, subprocess.CalledProcessError) as e:
        msg = e.stderr.strip() if isinstance(e, subprocess.CalledProcessError) else str(e)
        print(f"::error::{msg}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
