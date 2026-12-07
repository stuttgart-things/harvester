#!/usr/bin/env python3
"""Write the OIDC kubeconfig of the harvester lab: one context per cluster, no credentials.

harvester#841, adapted from stuttgart-things hack/gen-oidc-kubeconfig.py
(stuttgart-things#4879). The RKE2 clusters of the lab trust the ZITADEL app
`kubernetes` on the platform cluster through their apiserver authentication
config (#842). This kubeconfig logs in through it with kubelogin
(`kubectl oidc-login`); RBAC (flux component oidc-rbac) decides what a user
may do. It holds the clusters' public CA certificates, the issuer, the
issuer's CA and the public client ID -- nothing secret -- so it can be
handed out as it is.

  issuer, client ID, ZITADEL CA   from the apiserver authentication config
                                  (--authn-config; the first audience is the
                                  app `kubernetes`, the second Headlamp's)
  server, cluster CA              from hack/gen-oidc-clusters.yaml (committed;
                                  --import refreshes an entry from an admin
                                  kubeconfig, reading only its clusters[])

All contexts share one user per grant type, so one login covers every
cluster of the lab (kubelogin caches the token per issuer + client + scopes):

  zitadel-harvester          device code, the default: prints a URL + a
                             code, you log in in any browser. Works over
                             SSH; --skip-open-browser, because kubelogin
                             would otherwise start a browser that does not
                             trust the sthings.lab CA.
  zitadel-harvester-browser  browser login (auth code + PKCE, callback on
                             http://localhost:8000 or :18000), for a
                             desktop whose default browser trusts the CA.

The ZITADEL CA goes into the users as --certificate-authority-data, so the
file works without a CA file on disk.

Writes docs/kubernetes-oidc/harvester.yaml, then runs
hack/gen-oidc-docs-pages.py (per-cluster files + the generated part of
docs/kubernetes-oidc/index.md).

Usage:
  hack/gen-oidc-kubeconfig.py                       # regenerate
  hack/gen-oidc-kubeconfig.py --check               # CI: exit 1 if stale
  hack/gen-oidc-kubeconfig.py --import machinery-hv=~/.kube/machinery-hv
"""

import argparse
import base64
import pathlib
import re
import subprocess
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
LAB = "harvester"
CLUSTERS_FILE = ROOT / "hack/gen-oidc-clusters.yaml"
AUTHN_CONFIG = ROOT / "vms/homerun2-dev-rke2/authentication-config.yaml"
OUTPUT = ROOT / f"docs/kubernetes-oidc/{LAB}.yaml"
USER = f"zitadel-{LAB}"
BROWSER_USER = f"{USER}-browser"
# email is the username (zitadel:<email>); the roles scope puts
# urn:zitadel:iam:org:project:roles into the ID token, the apiserver's groups
# (zitadel:k8s-*); offline_access asks for a refresh token, so kubelogin
# renews the short ID token without a new login.
SCOPES = ["email", "urn:zitadel:iam:org:project:roles", "offline_access"]


# The CA certificates in base64 read as a "Base64 High Entropy String" to
# detect-secrets (pre-commit). They are public; mark them for the scanner.
PRAGMA = "  # pragma: allowlist secret"


def mark_ca(text):
    return re.sub(r"^(.*certificate-authority-data[:=].*)$", lambda m: m.group(1) + PRAGMA, text, flags=re.M)


def rel(path):
    path = pathlib.Path(path).resolve()
    return path.relative_to(ROOT) if path.is_relative_to(ROOT) else path


def authn_settings(path):
    """Issuer URL, kubelogin client ID (first audience) and issuer CA (PEM).

    Also takes a ConfigMap whose data `authentication-config.yaml` holds the
    config -- app-dev-hv's, which Rancher writes to the node
    (clusters/platform/clusters/app-dev-hv-oidc-authn.yaml).
    """
    cfg = yaml.safe_load(pathlib.Path(path).read_text())
    if cfg.get("kind") == "ConfigMap":
        cfg = yaml.safe_load((cfg.get("data") or {}).get("authentication-config.yaml") or "{}") or {}
    if cfg.get("kind") != "AuthenticationConfiguration":
        sys.exit(f"{path}: not an AuthenticationConfiguration")
    issuer = cfg["jwt"][0]["issuer"]
    return issuer["url"], str(issuer["audiences"][0]), issuer["certificateAuthority"]


def load_clusters():
    return yaml.safe_load(CLUSTERS_FILE.read_text())["clusters"] or {}


def import_clusters(specs):
    """Update server + cluster CA of NAME=KUBECONFIG entries in the clusters file.

    Reads only the clusters[] entry of the kubeconfig's current context --
    never users[], which hold the admin client key.
    """
    clusters = load_clusters()
    for spec in specs:
        name, _, path = spec.partition("=")
        if not name or not path:
            sys.exit(f"--import {spec!r}: expected NAME=KUBECONFIG")
        cfg = yaml.safe_load(pathlib.Path(path).expanduser().read_text())
        ctx_name = cfg.get("current-context")
        ctx = next((c["context"] for c in cfg["contexts"] if c["name"] == ctx_name), cfg["contexts"][0]["context"])
        cluster = next(c["cluster"] for c in cfg["clusters"] if c["name"] == ctx["cluster"])
        entry = clusters.setdefault(name, {"authnConfig": "TODO: vms/<cluster>/authentication-config.yaml"})
        entry["server"] = cluster["server"]
        entry["certificateAuthority"] = base64.b64decode(cluster["certificate-authority-data"]).decode()
        print(f"{rel(CLUSTERS_FILE)}: {name} <- {cluster['server']}")
    # Keep the comment header above `clusters:`; rewrite the entries.
    head = CLUSTERS_FILE.read_text().split("\nclusters:\n", 1)[0]
    lines = [head, "clusters:"]
    for name, c in clusters.items():
        lines += [
            f"  {name}:",
            f"    server: {c['server']}",
            f"    authnConfig: {c['authnConfig']}",
            "    certificateAuthority: |",
            *[f"      {line}" for line in c["certificateAuthority"].strip().splitlines()],
        ]
    CLUSTERS_FILE.write_text("\n".join(lines) + "\n")


def exec_user(issuer, client_id, ca_pem, device):
    args = [
        "oidc-login",
        "get-token",
        f"--oidc-issuer-url={issuer}",
        f"--oidc-client-id={client_id}",
        *[f"--oidc-extra-scope={s}" for s in SCOPES],
        "--certificate-authority-data=" + base64.b64encode(ca_pem.encode()).decode(),
    ]
    if device:
        args += ["--grant-type=device-code", "--skip-open-browser"]
    return {
        "exec": {
            "apiVersion": "client.authentication.k8s.io/v1",
            "command": "kubectl",
            "args": args,
            "interactiveMode": "IfAvailable",
            "provideClusterInfo": False,
        }
    }


def render(authn_config):
    lab = authn_settings(authn_config)
    issuer, client_id, zitadel_ca = lab
    clusters, contexts = [], []
    for name, c in load_clusters().items():
        # The users are shared: every cluster has to trust the same issuer,
        # client and CA, or the one login would not work there.
        own = authn_settings(ROOT / c["authnConfig"])
        if own != lab:
            sys.exit(f"{name}: {c['authnConfig']} differs from {rel(authn_config)} (issuer, client ID or CA)")
        ca_data = base64.b64encode(c["certificateAuthority"].encode()).decode()
        clusters.append({"name": name, "cluster": {"server": c["server"], "certificate-authority-data": ca_data}})
        contexts.append({"name": name, "context": {"cluster": name, "user": USER}})
    if not clusters:
        sys.exit(f"{rel(CLUSTERS_FILE)}: no clusters")

    out = {
        "apiVersion": "v1",
        "kind": "Config",
        "clusters": clusters,
        "contexts": contexts,
        "current-context": contexts[0]["name"],
        "users": [
            {"name": USER, "user": exec_user(issuer, client_id, zitadel_ca, device=True)},
            {"name": BROWSER_USER, "user": exec_user(issuer, client_id, zitadel_ca, device=False)},
        ],
        "preferences": {},
    }
    header = (
        f"# OIDC kubeconfig of the {LAB} lab (harvester#841): login through ZITADEL\n"
        "# (zitadel.platform.sthings.lab) with kubelogin (`kubectl oidc-login`), no\n"
        "# credentials inside. Generated by hack/gen-oidc-kubeconfig.py from\n"
        "# hack/gen-oidc-clusters.yaml -- regenerate instead of editing. How to use:\n"
        "# docs/kubernetes-oidc/index.md.\n"
    )
    return header + mark_ca(yaml.safe_dump(out, sort_keys=False, width=1000)), issuer, client_id, len(clusters)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument(
        "--authn-config",
        default=AUTHN_CONFIG,
        type=pathlib.Path,
        metavar="PATH",
        help=f"apiserver AuthenticationConfiguration with issuer, client ID and CA (default {rel(AUTHN_CONFIG)})",
    )
    p.add_argument(
        "--import",
        dest="imports",
        action="append",
        default=[],
        metavar="NAME=KUBECONFIG",
        help=f"refresh server + cluster CA of NAME in {rel(CLUSTERS_FILE)} from an (admin) kubeconfig",
    )
    p.add_argument("--check", action="store_true", help="exit 1 if a generated file is not up to date (CI)")
    a = p.parse_args()

    if a.check and a.imports:
        sys.exit("--check and --import exclude each other")
    if a.imports:
        import_clusters(a.imports)

    body, issuer, client_id, n = render(a.authn_config)
    pages = [sys.executable, str(ROOT / "hack/gen-oidc-docs-pages.py")]
    if a.check:
        if not OUTPUT.exists() or OUTPUT.read_text() != body:
            print(f"not up to date (run hack/gen-oidc-kubeconfig.py):\n  {rel(OUTPUT)}")
            sys.exit(1)
        print(f"ok: {rel(OUTPUT)} up to date")
        sys.stdout.flush()
        sys.exit(subprocess.run([*pages, "--check"]).returncode)
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text(body)
    print(f"{rel(OUTPUT)}: {n} clusters, issuer {issuer}, client {client_id}")
    sys.stdout.flush()
    subprocess.run(pages, check=True)


if __name__ == "__main__":
    main()
