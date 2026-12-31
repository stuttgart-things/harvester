#!/usr/bin/env python3
"""Tests for hack/claim-deletion.py and hack/claim-change.py, in throwaway git
repositories. No cluster.

    python3 hack/test_claim_workflows.py
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HACK = Path(__file__).resolve().parent
ORDERS = "clusters/machinery-hv/orders-xrs"


def claim(name="dev-test", kind="XVirtualMachine", path=None, spec="  size: small\n  os: ubuntu24\n", order="ord-1",
          cluster="machinery-hv"):
    path = path or f"{ORDERS}/{name}-{kind.lower()}.yaml"
    return path, f"""---
apiVersion: resources.stuttgart-things.com/v1alpha1
kind: {kind}
metadata:
  annotations:
    stuttgart-things.com/management-cluster: {cluster}
    stuttgart-things.com/source-path: {path}
  labels:
    stuttgart-things.com/order-id: {order}
  name: {name}
  namespace: default
spec:
{spec}"""


class Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.repo = Path(self._tmp.name)
        self.git("init", "-q")
        self.write("README.md", "x\n")

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", *args],
                       cwd=self.repo, check=True, capture_output=True)

    def write(self, path, text):
        f = self.repo / path
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "c")

    def script(self, name, cmd, stdin=None):
        r = subprocess.run([sys.executable, str(HACK / name), cmd, "--base", "HEAD^", "--head", "HEAD"],
                           env={**os.environ, "CLAIM_REPO": str(self.repo)}, input=stdin, capture_output=True, text=True)
        return r.returncode, r.stdout + r.stderr

    def refused(self, result, text):
        self.assertEqual(result[0], 1, result[1])
        self.assertIn(text, result[1])


class Deletion(Base):
    def delete(self, path, text, extra=None):
        self.write(path, text)
        self.commit()
        (self.repo / path).unlink()
        if extra:
            extra()
        self.commit()

    def both_refuse(self, text):
        for cmd in ("verify-pr", "describe-removed"):
            self.refused(self.script("claim-deletion.py", cmd), text)

    def test_one_order(self):
        self.delete(*claim())
        self.assertEqual(self.script("claim-deletion.py", "verify-pr")[0], 0)
        rc, out = self.script("claim-deletion.py", "describe-removed")
        self.assertEqual(rc, 0, out)
        self.assertEqual(dict(l.split("=", 1) for l in out.splitlines()), {
            "kind": "XVirtualMachine", "resource": "xvirtualmachines.resources.stuttgart-things.com",
            "name": "dev-test", "namespace": "default", "source_path": f"{ORDERS}/dev-test-xvirtualmachine.yaml",
            "kubeconfig": "secrets/machinery-hv.yaml", "kustomization": "machinery-hv-orders-xrs"})

    def test_ollama_gpu_in_orders(self):
        self.delete(*claim("ollama-gpu"))
        self.both_refuse("is protected")

    def test_ollama_gpu_other_file_name(self):
        self.delete(*claim("ollama-gpu", path=f"{ORDERS}/dev-harmless.yaml"))
        self.both_refuse("is protected")

    def test_ollama_gpu_other_kind(self):
        self.delete(*claim("ollama-gpu", kind="AnsibleRun"))
        self.both_refuse("is protected")

    def test_hand_written_xrs(self):
        self.delete(*claim("ollama-gpu", path="clusters/machinery-hv/xrs/ollama-gpu.yaml"))
        self.both_refuse("not in an orders directory")

    def test_real_ollama_gpu_file(self):
        real = "clusters/machinery-hv/xrs/ollama-gpu.yaml"
        self.delete(real, (HACK.parent / real).read_text())
        self.both_refuse("not in an orders directory")

    def test_namespace_of_the_vms(self):
        self.delete(*claim("dev-ns", kind="ManagedNamespace", spec="  name: vms\n  providerConfigRef: harvester\n"))
        self.both_refuse("protected namespace vms")

    def test_dev_namespace(self):
        self.delete(*claim("dev-ns", kind="ManagedNamespace", spec="  name: dev-ns\n  providerConfigRef: in-cluster\n"))
        self.assertEqual(self.script("claim-deletion.py", "verify-pr")[0], 0)

    MICRO_VM = "  size: S\n  clusterName: demo\n  owner: user:default/jdoe\n  environmentConfig: harvester\n"

    def test_micro_vm(self):
        self.delete(*claim("dev-micro", kind="MicroVM", spec=self.MICRO_VM))
        self.assertEqual(self.script("claim-deletion.py", "verify-pr")[0], 0)
        rc, out = self.script("claim-deletion.py", "describe-removed")
        self.assertEqual(rc, 0, out)
        self.assertIn("resource=microvms.resources.stuttgart-things.com\n", out)
        run = lambda obj: self.script("claim-deletion.py", "verify-live", obj)
        self.assertEqual(run(self.live("dev-micro", kind="MicroVM", spec=self.MICRO_VM))[0], 0)
        self.refused(run(self.live("dev-micro")), "the file held")

    def test_ollama_gpu_as_micro_vm(self):
        self.delete(*claim("ollama-gpu", kind="MicroVM", spec=self.MICRO_VM))
        self.both_refuse("is protected")

    def test_clusterstack(self):
        self.delete(*claim("dev-stack", kind="ClusterStack"))
        self.both_refuse("is not handled here")

    def test_something_else_changes(self):
        self.delete(*claim(), extra=lambda: self.write("README.md", "y\n"))
        self.both_refuse("changes nothing else")

    def test_two_orders(self):
        path, text = claim("dev-two")
        self.write(path, text)
        self.delete(*claim(), extra=lambda: (self.repo / path).unlink())
        self.both_refuse("exactly one order file")

    def test_rename_is_no_deletion(self):
        path, text = claim()
        self.delete(path, text, extra=lambda: self.write(f"{ORDERS}/dev-new.yaml", text))
        self.both_refuse("changes nothing else")

    def test_two_documents(self):
        path, text = claim()
        self.delete(path, text + claim("ollama-gpu")[1])
        self.both_refuse("holds 2 documents")

    def test_foreign_source_path(self):
        self.delete(f"{ORDERS}/dev-a.yaml", claim()[1])
        self.both_refuse("not the file's own path")

    def test_other_cluster(self):
        self.delete(*claim(cluster="crossplane-mgmt"))
        self.both_refuse("not machinery-hv")

    def test_duplicate_key(self):
        path, text = claim()
        self.delete(path, text + "kind: XVirtualMachine\n")
        self.both_refuse("duplicate key")

    def live(self, name="dev-test", **kw):
        import yaml
        return json.dumps(yaml.safe_load(claim(name, **kw)[1]))

    def test_live(self):
        self.delete(*claim())
        run = lambda obj: self.script("claim-deletion.py", "verify-live", obj)
        self.assertEqual(run(self.live())[0], 0)
        self.refused(run(self.live("ollama-gpu")), "the file held")
        self.refused(run(self.live(order="ord-2")), "belongs to order ord-2")
        self.refused(run(self.live(path="clusters/machinery-hv/xrs/x.yaml")), "comes from")

    def test_live_namespace_moved(self):
        self.delete(*claim("dev-ns", kind="ManagedNamespace", spec="  name: dev-ns\n"))
        self.refused(self.script("claim-deletion.py", "verify-live",
                                 self.live("dev-ns", kind="ManagedNamespace", spec="  name: vms\n")), "protected namespace")


class Change(Base):
    def change(self, old, new, path=None):
        path = path or claim()[0]
        self.write(path, old)
        self.commit()
        self.write(path, new)
        self.commit()
        return self.script("claim-change.py", "verify-pr")

    def test_bigger(self):
        t = claim()[1]
        rc, out = self.change(t, t.replace("small", "medium"))
        self.assertEqual(rc, 0, out)
        self.assertIn("spec.size: small -> medium", out)

    def test_smaller(self):
        t = claim()[1]
        self.refused(self.change(t.replace("small", "large"), t), "cannot shrink")

    def test_unknown_size(self):
        t = claim()[1]
        self.refused(self.change(t, t.replace("small", "huge")), "not one of")

    def test_size_removed(self):
        t = claim()[1]
        self.refused(self.change(t, t.replace("  size: small\n", "")), "not one of")

    def test_other_field(self):
        t = claim()[1]
        self.refused(self.change(t, t.replace("small", "medium").replace("ubuntu24", "sthings-u26")), "spec.os")

    def test_new_field(self):
        t = claim()[1]
        self.refused(self.change(t, t.replace("small", "medium") + "  hostDevices: null\n"), "spec.hostDevices")

    def test_comment_only(self):
        t = claim()[1]
        self.refused(self.change(t, t + "# hi\n"), "does not change")

    def test_ollama_gpu(self):
        path, t = claim("ollama-gpu")
        self.refused(self.change(t, t.replace("small", "medium"), path), "is protected")

    def test_hand_written(self):
        path, t = claim(path="clusters/machinery-hv/xrs/dev-test.yaml")
        self.refused(self.change(t, t.replace("small", "medium"), path), "not in an orders directory")

    def test_kind_without_changes(self):
        path, t = claim("dev-ns", kind="ManagedNamespace", spec="  name: dev-ns\n")
        self.refused(self.change(t, t + "  labels: {a: b}\n", path), "cannot be changed this way")

    def test_micro_vm(self):
        path, t = claim("dev-micro", kind="MicroVM", spec=Deletion.MICRO_VM)
        self.refused(self.change(t, t + "  allowedHosts: [github.com]\n", path), "cannot be changed this way")

    def test_second_file(self):
        path, t = claim()
        self.write(path, t)
        self.commit()
        self.write(path, t.replace("small", "medium"))
        self.write("README.md", "y\n")
        self.commit()
        self.refused(self.script("claim-change.py", "verify-pr"), "nothing else")


if __name__ == "__main__":
    unittest.main()
