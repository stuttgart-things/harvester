#!/usr/bin/env python3
"""Write the per-cluster OIDC kubeconfigs and their part of the docs page.

harvester#841, adapted from stuttgart-things hack/gen-oidc-docs-pages.py
(stuttgart-things#4981). From docs/kubernetes-oidc/harvester.yaml (written by
hack/gen-oidc-kubeconfig.py) this writes

  docs/kubernetes-oidc/harvester/<cluster>.yaml   one context, same users
  docs/kubernetes-oidc/index.md                   ONLY the block between the
                                                  BEGIN/END generated markers:
                                                  downloads, table, one
                                                  section per cluster (anchor
                                                  = cluster name, the catalog
                                                  links point there)

The rest of index.md is written by hand and stays as it is. The lab file is
the source; run this after every change of it (gen-oidc-kubeconfig.py calls
it). --check exits 1 when a cluster file or the block is not up to date (CI).

Usage: hack/gen-oidc-docs-pages.py [--check]
"""

import argparse
import pathlib
import re
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs/kubernetes-oidc"
LAB = "harvester"
PAGE = DOCS / "index.md"
BEGIN = "<!-- BEGIN generated: hack/gen-oidc-docs-pages.py -->"
END = "<!-- END generated: hack/gen-oidc-docs-pages.py -->"
RAW = f"https://raw.githubusercontent.com/stuttgart-things/harvester/main/docs/kubernetes-oidc/{LAB}.yaml"


# The CA certificates in base64 read as a "Base64 High Entropy String" to
# detect-secrets (pre-commit). They are public; mark them for the scanner.
PRAGMA = "  # pragma: allowlist secret"


def mark_ca(text):
    return re.sub(r"^(.*certificate-authority-data[:=].*)$", lambda m: m.group(1) + PRAGMA, text, flags=re.M)


def header(cluster):
    return (
        f"# OIDC kubeconfig of {cluster} ({LAB} lab, harvester#841): login through\n"
        "# ZITADEL with kubelogin (`kubectl oidc-login`), no credentials inside.\n"
        f"# Derived from {LAB}.yaml by hack/gen-oidc-docs-pages.py -- do not edit.\n"
    )


def cluster_file(cfg, name):
    cluster = next(c for c in cfg["clusters"] if c["name"] == name)
    context = next(c for c in cfg["contexts"] if c["name"] == name)
    return {
        "apiVersion": "v1",
        "kind": "Config",
        "clusters": [cluster],
        "contexts": [context],
        "current-context": name,
        "users": cfg["users"],
        "preferences": {},
    }


def dl(label, path):
    """A link the TechDocs reader downloads instead of opening (stuttgart-things#5017)."""
    return f"[{label}]({path}){{: download='{pathlib.PurePath(path).name}' }}"


def block(cfg):
    default = cfg["contexts"][0]["context"]["user"]
    others = [u["name"] for u in cfg["users"] if u["name"] != default]
    names = [c["name"] for c in cfg["clusters"]]
    servers = {c["name"]: c["cluster"]["server"] for c in cfg["clusters"]}
    lab_file = f"{LAB}.yaml"
    out = [
        BEGIN,
        "<!-- Do not edit this block: hack/gen-oidc-kubeconfig.py writes it from hack/gen-oidc-clusters.yaml. -->",
        "",
        "## Kubeconfig downloads",
        "",
        "Ready-made kubeconfig files for the clusters that take ZITADEL logins.",
        "They hold no credentials: API server, cluster CA, issuer, the issuer's CA",
        "and the public client ID. Generated from",
        "[`hack/gen-oidc-clusters.yaml`](https://github.com/stuttgart-things/harvester/blob/main/hack/gen-oidc-clusters.yaml)",
        "by `hack/gen-oidc-kubeconfig.py`.",
        "",
        f"**All clusters in one file:** {dl(lab_file, lab_file)}, one context per",
        "cluster, one login for all of them. Without a Backstage login (`curl`):",
        "",
        "```bash",
        f"curl -fsSLo ~/.kube/{LAB}-oidc {RAW}",
        "```",
        "",
        "| Cluster | Context | API server | Only this cluster |",
        "|---|---|---|---|",
    ]
    for n in names:
        out.append(f"| [{n}](#{n}) | `{n}` | `{servers[n]}` | {dl(n + '.yaml', f'{LAB}/{n}.yaml')} |")
    out += [
        "",
        f"Every context uses the user `{default}` (device code flow, see",
        "[Log in](#log-in)).",
    ]
    for o in others:
        out += [
            f"`{o}` is in the files too: a browser login with a callback on",
            "`localhost:8000`, for a desktop whose default browser trusts the",
            f"sthings.lab CA (`kubectl config set-context --current --user {o}`).",
        ]
    out.append("")
    for n in names:
        out += [
            f"### {n}",
            "",
            f"API server `{servers[n]}`. Download: {dl(n + '.yaml', f'{LAB}/{n}.yaml')}",
            f"(only this cluster) or {dl(lab_file, lab_file)} (context `{n}`).",
            "",
            "```bash",
            f"kubectl --kubeconfig ~/.kube/{LAB}-oidc --context {n} auth whoami",
            "```",
            "",
        ]
    out.append(END)
    return "\n".join(out)


def expected():
    cfg = yaml.safe_load((DOCS / f"{LAB}.yaml").read_text())
    files = {}
    for c in cfg["clusters"]:
        body = yaml.safe_dump(cluster_file(cfg, c["name"]), sort_keys=False, width=1000)
        files[DOCS / LAB / f"{c['name']}.yaml"] = header(c["name"]) + mark_ca(body)
    page = PAGE.read_text()
    pattern = re.compile(re.escape(BEGIN) + r".*?" + re.escape(END), re.S)
    if len(pattern.findall(page)) != 1:
        sys.exit(f"{PAGE.relative_to(ROOT)}: needs exactly one {BEGIN} ... {END} block")
    files[PAGE] = pattern.sub(lambda _: block(cfg), page)
    return files


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--check", action="store_true", help="exit 1 if a generated file differs")
    a = p.parse_args()

    files = expected()
    # Cluster files of clusters that left the lab file.
    stale = [f for f in (DOCS / LAB).glob("*.yaml") if f not in files]
    if a.check:
        bad = [str(f.relative_to(ROOT)) for f, body in files.items() if not f.exists() or f.read_text() != body]
        bad += [str(f.relative_to(ROOT)) for f in stale]
        if bad:
            print("not up to date (run hack/gen-oidc-kubeconfig.py):\n  " + "\n  ".join(bad))
            sys.exit(1)
        print(f"ok: {len(files)} generated files up to date")
        return
    for f in stale:
        f.unlink()
    for f, body in files.items():
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(body)
    print(f"wrote {len(files)} files, removed {len(stale)}")


if __name__ == "__main__":
    main()
