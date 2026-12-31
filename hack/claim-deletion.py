#!/usr/bin/env python3
"""Which claim a delete-claim/<name> pull request deletes -- one script for the
two workflows, so they cannot disagree (harvester#1007).

  pr-claim-delete.yaml   `verify-pr`         the PR deletes exactly one order
                                             file and nothing else
  delete-claim-xr.yaml   `describe-removed`  after the merge: which object to
                                             kubectl delete
                         `verify-live`       right before the delete: the object
                                             on the cluster is the one that file
                                             held

Adapted from stuttgart-things hack/claim-deletion.py + hack/planes.py. Narrower:
  * one directory, clusters/machinery-hv/orders-xrs. The hand-written XRs in
    ../xrs (ollama-gpu, app-dev-hv, the buckets) are never deleted this way.
  * only the kinds in KINDS, and never what PROTECTED names.
  * a file with exactly one document: no runs, companions or ScrapeConfigs here.
  * no `remove`: machinery-order-service opens the pull request.

    claim-deletion.py verify-pr        --base <sha> [--head HEAD]
    claim-deletion.py describe-removed --base <sha> --head <sha>   (GITHUB_OUTPUT lines)
    claim-deletion.py verify-live      --base <sha> --head <sha>   (object as JSON on stdin)
"""
import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath

import yaml

SOURCE_PATH = "stuttgart-things.com/source-path"
MANAGEMENT_CLUSTER = "stuttgart-things.com/management-cluster"
ORDER_ID = "stuttgart-things.com/order-id"

# The orders directory of each management cluster: the SOPS admin kubeconfig in
# this repo and the Flux Kustomization that applies it. A directory missing here
# is refused, no guessing which cluster to delete on.
PLANES = {
    "clusters/machinery-hv/orders-xrs": {
        "cluster": "machinery-hv",
        "kubeconfig": "secrets/machinery-hv.yaml",
        "kustomization": "machinery-hv-orders-xrs",
    },
}
# Deletable kinds -> kubectl resource: allowedKinds of the ManagementCluster
# without ClusterStack, whose teardown takes two steps (xrs/README.md). MicroVM
# (crossplane-configurations#616) is listed ahead of being orderable here: the
# cluster has no such kind and no allowedKinds entry yet.
API_VERSION = "resources.stuttgart-things.com/v1alpha1"
KINDS = {
    "XVirtualMachine": "xvirtualmachines.resources.stuttgart-things.com",
    "ManagedNamespace": "managednamespaces.resources.stuttgart-things.com",
    "AnsibleRun": "ansibleruns.resources.stuttgart-things.com",
    "MicroVM": "microvms.resources.stuttgart-things.com",
}
# Never deleted or changed through a pull request, whatever the kind.
# ollama-gpu: deleting its XR deletes the GPU VM and its disk. An order of that
# name in orders-xrs would take over the XR of ../xrs/ollama-gpu.yaml.
PROTECTED = {"ollama-gpu"}
# A ManagedNamespace deletes its Namespace with everything in it. `vms` on
# Harvester holds the ordered VMs and ollama-gpu.
PROTECTED_NAMESPACES = re.compile(r"^(vms|default|kube-.*|.*-system)$")

NAME = re.compile(r"^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$")
# CLAIM_REPO: the checkout to read, for the tests.
REPO = Path(os.environ.get("CLAIM_REPO") or Path(__file__).resolve().parent.parent)


class Refused(Exception):
    pass


class UniqueKeyLoader(yaml.SafeLoader):
    """safe_load keeps the last of two equal keys; refuse them, so what is
    checked here is what Flux applies."""

    def construct_mapping(self, node, deep=False):
        keys = [self.construct_object(k, deep=True) for k, _ in node.value]
        if len(keys) != len(set(map(str, keys))):
            raise Refused(f"duplicate key in the YAML, line {node.start_mark.line + 1}")
        return super().construct_mapping(node, deep)


def git(*args):
    return subprocess.run(["git", *args], cwd=REPO, check=True, capture_output=True, text=True).stdout


def changes(base, head):
    """[(status, path)] of base..head."""
    out = git("diff", "--name-status", "--no-renames", "-z", base, head).split("\0")[:-1]
    return list(zip(out[::2], out[1::2]))


def check_path(path):
    p = PurePosixPath(path)
    if str(p.parent) not in PLANES:
        raise Refused(f"{path} is not in an orders directory ({', '.join(PLANES)})")
    if not re.fullmatch(r"[a-z0-9][-a-z0-9.]*\.yaml", p.name) or p.name == "kustomization.yaml":
        raise Refused(f"{path} is not an order file")
    return p


def check_claim(text, p):
    """The one claim of the file at p, or Refused."""
    try:
        docs = [d for d in yaml.load_all(text, Loader=UniqueKeyLoader) if d is not None]
    except yaml.YAMLError as e:
        raise Refused(f"{p} is not valid YAML: {e}")
    if len(docs) != 1 or not isinstance(docs[0], dict):
        raise Refused(f"{p} holds {len(docs)} documents, expected exactly one claim")
    xr = docs[0]
    meta = xr.get("metadata") or {}
    name, namespace = meta.get("name"), meta.get("namespace")
    ann = meta.get("annotations") or {}
    kind = xr.get("kind")
    if kind not in KINDS or xr.get("apiVersion") != API_VERSION:
        raise Refused(f"{p}: {xr.get('apiVersion')} {kind} is not handled here, only {sorted(KINDS)}")
    if not (isinstance(name, str) and NAME.match(name) and isinstance(namespace, str) and NAME.match(namespace)):
        raise Refused(f"{p}: {namespace!r}/{name!r} is not a valid namespace and name")
    if ann.get(SOURCE_PATH) != str(p):
        raise Refused(f"{p}: {SOURCE_PATH} is {ann.get(SOURCE_PATH)!r}, not the file's own path")
    cluster = PLANES[str(p.parent)]["cluster"]
    if ann.get(MANAGEMENT_CLUSTER) != cluster:
        raise Refused(f"{p}: {MANAGEMENT_CLUSTER} is {ann.get(MANAGEMENT_CLUSTER)!r}, not {cluster}")
    check_protected(xr)
    return xr


def check_protected(xr):
    name = xr["metadata"]["name"]
    if name in PROTECTED:
        raise Refused(f"{xr['kind']}/{name} is protected (PROTECTED in hack/claim-deletion.py)")
    if xr["kind"] == "ManagedNamespace":
        ns = str((xr.get("spec") or {}).get("name"))
        if ns in PROTECTED or PROTECTED_NAMESPACES.match(ns):
            raise Refused(f"ManagedNamespace/{name} stands for the protected namespace {ns}")


def removed_claim(base, head):
    """(path, claim) of the one order file base..head deletes."""
    ch = changes(base, head)
    if len(ch) != 1 or ch[0][0] != "D":
        raise Refused(f"a claim deletion deletes exactly one order file and changes nothing else, got: {ch or 'no change'}")
    p = check_path(ch[0][1])
    return p, check_claim(git("show", f"{base}:{p}"), p)


def cmd_verify_pr(a):
    p, xr = removed_claim(a.base, a.head)
    meta = xr["metadata"]
    print(f"OK: the change deletes {xr['kind']} {meta['namespace']}/{meta['name']} ({p}) and nothing else")


def cmd_describe_removed(a):
    p, xr = removed_claim(a.base, a.head)
    plane = PLANES[str(p.parent)]
    for k, v in {
        "kind": xr["kind"],
        "resource": KINDS[xr["kind"]],
        "name": xr["metadata"]["name"],
        "namespace": xr["metadata"]["namespace"],
        "source_path": p,
        "kubeconfig": plane["kubeconfig"],
        "kustomization": plane["kustomization"],
    }.items():
        print(f"{k}={v}")


def order_id(obj):
    return ((obj.get("metadata") or {}).get("labels") or {}).get(ORDER_ID)


def cmd_verify_live(a):
    """The live object is what the deleted file held. Not when the name was
    ordered again since (a late retry), or belongs to another file."""
    p, xr = removed_claim(a.base, a.head)
    live = json.load(sys.stdin)
    lmeta = live.get("metadata") or {}

    def ident(o):
        m = o.get("metadata") or {}
        return o.get("kind"), m.get("namespace"), m.get("name")

    if ident(live) != ident(xr):
        raise Refused(f"the cluster returned {ident(live)}, the file held {ident(xr)}")
    check_protected(live)
    got = (lmeta.get("annotations") or {}).get(SOURCE_PATH)
    if got != str(p):
        raise Refused(f"the live object comes from {got!r}, the pull request deleted {p}")
    if order_id(live) != order_id(xr):
        raise Refused(f"the live object belongs to order {order_id(live)}, the deleted file to {order_id(xr)}")
    print(f"OK: the live {xr['kind']} {lmeta['namespace']}/{lmeta['name']} is the one {p} held")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name, fn in (("verify-pr", cmd_verify_pr), ("describe-removed", cmd_describe_removed),
                     ("verify-live", cmd_verify_live)):
        s = sub.add_parser(name)
        s.add_argument("--base", required=True)
        s.add_argument("--head", default="HEAD")
        s.set_defaults(fn=fn)
    a = ap.parse_args()
    try:
        a.fn(a)
    except (Refused, subprocess.CalledProcessError) as e:
        msg = e.stderr.strip() if isinstance(e, subprocess.CalledProcessError) else str(e)
        print(f"::error::{msg}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
