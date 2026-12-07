# kubectl login via ZITADEL (OIDC)

How to use `kubectl` against the lab's Kubernetes clusters with your own
ZITADEL user instead of the admin kubeconfig: what the clusters accept, which
role gives you what, the one-time setup on your workstation, the login, and
what to do when it fails. Background and the rollout: [#842](https://github.com/stuttgart-things/harvester/issues/842) (apiserver side),
[#841](https://github.com/stuttgart-things/harvester/issues/841) (this page), [#878](https://github.com/stuttgart-things/harvester/issues/878) (ZITADEL on every OIDC-capable service).

## How it works

- **ZITADEL** runs on the platform cluster: issuer
  `https://zitadel.platform.sthings.lab`, project **`kubernetes`**.
- **kubelogin** ([int128/kubelogin](https://github.com/int128/kubelogin), the
  kubectl plugin `oidc-login`) fetches an ID token from ZITADEL with the
  **device code flow**: it prints a URL and a code, you log in in any browser,
  kubectl gets the token. No local callback port, so it works over SSH too.
- The client is the native app **`kubernetes`** in that project, client ID
  `402191486910857312`. It is public by design: no client secret.
- The **kube-apiserver** trusts ZITADEL through its authentication config
  ([`vms/homerun2-dev-rke2/authentication-config.yaml`](https://github.com/stuttgart-things/harvester/blob/main/vms/homerun2-dev-rke2/authentication-config.yaml)).
  It maps the token to:
    - username `zitadel:<email>`,
    - groups `zitadel:<role>` for every role of project `kubernetes` you hold.
- **RBAC** for those groups comes from the flux component `oidc-rbac`
  (`infra-platform.yaml` of the cluster).

```mermaid
sequenceDiagram
    participant U as You (kubectl)
    participant K as kubelogin
    participant Z as ZITADEL (platform)
    participant A as kube-apiserver
    U->>K: kubectl get pods (exec credential plugin)
    K->>Z: device authorization (client 402191486910857312)
    Z-->>K: URL + code
    K-->>U: "open https://zitadel.platform.sthings.lab/device"
    U->>Z: log in in the browser, enter the code
    K->>Z: poll, get ID token (cached)
    K-->>U: token
    U->>A: request with the ID token
    A->>A: user zitadel:EMAIL, groups zitadel:k8s-*
```

## Status per cluster

| Cluster | Distribution | OIDC login | Headlamp via ZITADEL | Docs |
|---|---|---|---|---|
| **homerun2-dev** | RKE2 | ✅ since 2026-12-02 ([#842](https://github.com/stuttgart-things/harvester/issues/842), [#882](https://github.com/stuttgart-things/harvester/issues/882)) | ✅ `https://headlamp.homerun2-dev.sthings.lab` ([#888](https://github.com/stuttgart-things/harvester/issues/888)) | [cluster README](https://github.com/stuttgart-things/harvester/blob/main/clusters/homerun2-dev/README.md#kubectl-login-via-zitadel-842) · [VM README](https://github.com/stuttgart-things/harvester/blob/main/vms/homerun2-dev-rke2/README.md) |
| **machinery-hv** | RKE2 | ✅ since 2026-12-02 ([#842](https://github.com/stuttgart-things/harvester/issues/842), [#884](https://github.com/stuttgart-things/harvester/issues/884)) | ✅ `https://headlamp.machinery-hv.sthings.lab` ([#889](https://github.com/stuttgart-things/harvester/issues/889)) | [cluster README](https://github.com/stuttgart-things/harvester/blob/main/clusters/machinery-hv/README.md#kubectl-login-via-zitadel-842) · [VM README](https://github.com/stuttgart-things/harvester/blob/main/vms/machinery-hv-rke2/README.md) |
| platform | k3s | ❌ not yet | – | [cluster README](https://github.com/stuttgart-things/harvester/blob/main/clusters/platform/README.md) |
| crossplane-mgmt | k3s | ❌ not yet | – | [cluster README](https://github.com/stuttgart-things/harvester/blob/main/clusters/crossplane-mgmt/README.md) |
| app-dev-hv | k3s | ❌ not yet | – | – |

The k3s clusters wait for the apiserver authentication config in the k3s role
([stuttgart-things/deploy-configure-rke#59](https://github.com/stuttgart-things/deploy-configure-rke/issues/59)). Until then they take the admin
kubeconfig only. A context set up below for one of them fails with
`Unauthorized`.

## Roles

Roles are grants on project `kubernetes` in ZITADEL. They are managed as code
in
[`clusters/platform/zitadel-config/users.auto.tfvars`](https://github.com/stuttgart-things/harvester/blob/main/clusters/platform/zitadel-config/users.auto.tfvars)
(`kubernetes_roles`), not in the ZITADEL UI. To get or change a role, open a PR
there.

| ZITADEL role | apiserver group | Bound to (`oidc-rbac`) | Means |
|---|---|---|---|
| `k8s-admin` | `zitadel:k8s-admin` | `cluster-admin` | everything |
| `k8s-edit` | `zitadel:k8s-edit` | `edit` + `oidc-cluster-reader` | change workloads in every namespace, read cluster-scoped objects (nodes, namespaces, CRDs, storage classes, …) |
| `k8s-view` | `zitadel:k8s-view` | `view` + `oidc-cluster-reader` | read only, **no Secrets** |
| none | – | – | logged in, but allowed nothing |

Today `sthings`, `indy` and `tommy` hold `k8s-admin`; every other lab user
holds `k8s-view`.

## One-time setup

### 1. Install kubelogin

kubectl finds the plugin as `kubectl-oidc_login` in `PATH`. Tested with
v1.36.4.

The release binary (Linux, amd64), checked against the release's checksum
file:

```bash
KUBELOGIN_VERSION=1.36.4
cd "$(mktemp -d)"
for f in kubelogin_linux_amd64.zip kubelogin_linux_amd64.zip.sha256; do
  curl -fsSLO "https://github.com/int128/kubelogin/releases/download/v${KUBELOGIN_VERSION}/${f}"
done
sha256sum -c kubelogin_linux_amd64.zip.sha256      # kubelogin_linux_amd64.zip: OK
unzip -o kubelogin_linux_amd64.zip kubelogin

# without sudo (~/.local/bin is in PATH on the workstation) ...
install -D -m 0755 kubelogin ~/.local/bin/kubectl-oidc_login
# ... or system-wide
# sudo install -m 0755 kubelogin /usr/local/bin/kubectl-oidc_login

kubectl oidc-login --help | head -1     # Log in to the OpenID Connect provider.
```

Or with [krew](https://krew.sigs.k8s.io/), if you have it (the workstation
does not):

```bash
kubectl krew install oidc-login
```

### 2. Trust the sthings.lab root CA

ZITADEL is served under the platform Gateway's wildcard certificate, signed by
the **sthings.lab root CA** (OpenBao PKI, `CN=sthings.lab`). kubelogin gets the
CA as a file. The CA is committed in
[`clusters/platform/openbao/sthings-lab-root-ca.pem`](https://github.com/stuttgart-things/harvester/blob/main/clusters/platform/openbao/sthings-lab-root-ca.pem)
(the same certificate as `clusters/platform/openbao-pki-ca.yaml`). The path
below is the one the rest of the repo uses:

```bash
mkdir -p ~/.config/zitadel
curl -fsSLo ~/.config/zitadel/ca-harvester.pem \
  https://raw.githubusercontent.com/stuttgart-things/harvester/main/clusters/platform/openbao/sthings-lab-root-ca.pem
openssl x509 -in ~/.config/zitadel/ca-harvester.pem -noout -subject      # ... CN=sthings.lab
```

Check that ZITADEL hands out a device code for the kubelogin client. This needs
no password:

```bash
curl -s --cacert ~/.config/zitadel/ca-harvester.pem -d client_id=402191486910857312 \
  --data-urlencode "scope=openid email urn:zitadel:iam:org:project:roles offline_access" \
  https://zitadel.platform.sthings.lab/oauth/v2/device_authorization | jq '{verification_uri, expires_in}'
# "verification_uri": "https://zitadel.platform.sthings.lab/device"
```

### 3. Add a ZITADEL user and a context to the kubeconfig

The user entry is the same for every cluster. The context puts it next to the
cluster entry that is already in your kubeconfig (server address and cluster
CA). Both RKE2 kubeconfigs name their cluster `default`. So the user entry has
to go into **each** kubeconfig file, and every command names its file with
`--kubeconfig`:

```bash
for K in ~/.kube/homerun2-dev ~/.kube/machinery-hv; do
  kubectl --kubeconfig "$K" config set-credentials zitadel-harvester --exec-api-version=client.authentication.k8s.io/v1 \
    --exec-interactive-mode=IfAvailable --exec-command=kubectl --exec-arg=oidc-login --exec-arg=get-token \
    --exec-arg=--oidc-issuer-url=https://zitadel.platform.sthings.lab \
    --exec-arg=--oidc-client-id=402191486910857312 --exec-arg=--grant-type=device-code \
    --exec-arg=--skip-open-browser \
    --exec-arg=--certificate-authority=$HOME/.config/zitadel/ca-harvester.pem \
    --exec-arg=--oidc-extra-scope=email --exec-arg=--oidc-extra-scope=urn:zitadel:iam:org:project:roles \
    --exec-arg=--oidc-extra-scope=offline_access
  kubectl --kubeconfig "$K" config set-context "$(basename "$K")-zitadel" --cluster=default --user=zitadel-harvester
done
# contexts: homerun2-dev-zitadel in ~/.kube/homerun2-dev, machinery-hv-zitadel in ~/.kube/machinery-hv
```

!!! warning "Do not rely on `export KUBECONFIG`"
    Without `--kubeconfig`, kubectl writes to `$KUBECONFIG`. A `KUBECONFIG`
    exported in your shell profile (`~/.bashrc`) then silently sends
    `set-credentials` to another file. The context ends up pointing at a user
    that is not in its file, and kubectl asks for a username and password
    ([troubleshooting](#troubleshooting)).

The extra scopes matter:

- `email` gives the username.
- `urn:zitadel:iam:org:project:roles` puts your `k8s-*` roles into the token.
  Without it you have no groups and no rights.
- `--skip-open-browser`: without it kubelogin opens a browser by itself, even
  with the device code flow (the `[authcode]` label in `--help` is
  misleading). On the workstation that is a Chromium-based browser that does
  not trust the sthings.lab CA, and the login hangs. With the flag kubelogin
  only prints the URL.
- `offline_access` gives a refresh token, so you log in again only when it
  expires.

!!! note "Shared kubeconfig"
    [#841](https://github.com/stuttgart-things/harvester/issues/841) adds a ready-made OIDC kubeconfig for every cluster (server, cluster
    CA, issuer, client ID; no secrets). Until it is there, the cluster entry
    comes from the admin kubeconfig you already have.

## Log in

```bash
kubectl --kubeconfig ~/.kube/homerun2-dev --context homerun2-dev-zitadel auth whoami
# machinery-hv: kubectl --kubeconfig ~/.kube/machinery-hv --context machinery-hv-zitadel auth whoami
```

The first call prints a URL (`https://zitadel.platform.sthings.lab/device`) and
a code. kubelogin does not open a browser (`--skip-open-browser`). Open the
URL yourself in your usual browser, the one that trusts the sthings.lab CA,
enter the code, and log in with your ZITADEL user. kubectl then answers:

```text
ATTRIBUTE   VALUE
Username    zitadel:<email>
Groups      [zitadel:k8s-admin system:authenticated]
```

The token is cached in `~/.kube/cache/oidc-login`. Later calls use it, or the
refresh token, without asking again. Check what your role allows:

```bash
kubectl --kubeconfig ~/.kube/homerun2-dev --context homerun2-dev-zitadel get pods -A
kubectl --kubeconfig ~/.kube/homerun2-dev --context homerun2-dev-zitadel auth can-i get secrets -A    # k8s-view: no
```

Log out (drop the cached tokens):

```bash
kubectl oidc-login clean
```

## Headlamp

Headlamp on homerun2-dev and machinery-hv logs in through ZITADEL too
(`https://headlamp.<cluster>.sthings.lab`, flux component `headlamp-oidc`,
[#878](https://github.com/stuttgart-things/harvester/issues/878) phase 3). It passes your ID token on to the apiserver. So in Headlamp you
have exactly the rights of your `k8s-*` role, as with kubectl. There is no
token login any more.

## Break-glass: the admin kubeconfig

OIDC is an **additional** way in. The admin kubeconfig (certificate based)
keeps working and stays the break-glass path ([#574](https://github.com/stuttgart-things/harvester/issues/574)). ZITADEL runs on the
platform cluster. When platform or ZITADEL is down, OIDC logins (kubectl and
Headlamp) fail on every cluster. Use the admin kubeconfig then. Where the admin
kubeconfigs live: [SOPS + age](../sops.md) and
[`secrets/README.md`](https://github.com/stuttgart-things/harvester/blob/main/secrets/README.md).

With the admin kubeconfig you can check a role's rights without a ZITADEL
login, by impersonation:

```bash
kubectl --kubeconfig ~/.kube/homerun2-dev auth can-i get pods -A --as=zitadel:test@example.com --as-group=zitadel:k8s-view      # yes
kubectl --kubeconfig ~/.kube/homerun2-dev auth can-i get secrets -A --as=zitadel:test@example.com --as-group=zitadel:k8s-view   # no
```

The apiserver-side checks (config hash, JWKS fetch) are in step 7 of the VM
READMEs:
[homerun2-dev](https://github.com/stuttgart-things/harvester/blob/main/vms/homerun2-dev-rke2/README.md#7-verify-without-a-user-login),
[machinery-hv](https://github.com/stuttgart-things/harvester/blob/main/vms/machinery-hv-rke2/README.md#7-verify-without-a-user-login).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `unknown command "oidc-login" for "kubectl"` | kubelogin not in `PATH` as `kubectl-oidc_login` | [install it](#1-install-kubelogin) |
| `Please enter Username:` / `Please enter Password:` | the context's user `zitadel-harvester` is not in **this** kubeconfig file: `set-credentials` went to another file (for example a `KUBECONFIG` from the shell profile) | re-run [step 3](#3-add-a-zitadel-user-and-a-context-to-the-kubeconfig) with `--kubeconfig`; drop the stray entry with `kubectl --kubeconfig <file> config delete-user zitadel-harvester` |
| `error: the selfsubjectreviews API is not enabled in the cluster or you do not have permission to call it` | follow-up of a login that never happened (the empty username/password above), not a cluster problem | see the row above |
| terminal fills with Chromium output (`vaInitialize failed`, `ozone-platform=wayland`, `handshake failed ... net_error -202`), login hangs | kubelogin opened a browser by itself, one without the sthings.lab CA (`-202` = `ERR_CERT_AUTHORITY_INVALID`) | add `--exec-arg=--skip-open-browser` to the user entry (re-run [step 3](#3-add-a-zitadel-user-and-a-context-to-the-kubeconfig)), then open the printed URL in your usual browser |
| `x509: certificate signed by unknown authority` from kubelogin | the CA file is missing or wrong | [step 2](#2-trust-the-sthingslab-root-ca); check the path in `--certificate-authority` |
| `invalid_client` | wrong client ID (for example the Headlamp client) | client ID `402191486910857312` |
| `error: You must be logged in to the server (Unauthorized)` | the cluster has no OIDC yet (k3s, see the [status](#status-per-cluster)), or the token is expired or broken | use the admin kubeconfig there; otherwise `kubectl oidc-login clean` and log in again |
| logged in, `Groups` shows only `system:authenticated`, everything `Forbidden` | no role on project `kubernetes`, or the roles scope is missing | ask for a grant in `users.auto.tfvars`; check `--oidc-extra-scope=urn:zitadel:iam:org:project:roles` |
| `forbidden: ... cannot get resource "secrets"` | you hold `k8s-view` | as intended |
| device code page never comes up, timeouts | ZITADEL or platform down | admin kubeconfig ([break-glass](#break-glass-the-admin-kubeconfig)) |
