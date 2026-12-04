# rancher-oidc (platform Rancher) -- login via ZITADEL

The Rancher side of the ZITADEL login on `https://rancher.platform.sthings.lab`
(harvester#878 phase 6, ported from LabUL stuttgart-things#5089), through the
`rancher2` provider: Rancher's **genericoidc** auth provider and one global role
binding per ZITADEL role.

| | |
|---|---|
| Auth provider | `genericoidc` (`rancher2_auth_config_generic_oidc`), code flow, callback `<url>/verify-auth` |
| Client | `rancher-platform` in ZITADEL project `rancher` of [`../zitadel-config`](../zitadel-config) -- confidential (client secret), so no PKCE (provider 14.x has no `pkce_method`) |
| Groups | list claim `rancher_groups` (ZITADEL action `rancherGroups`; ZITADEL's own roles claim is a map) |
| Roles | `rancher-admin` → global role **admin** (every downstream cluster, Harvester included), `rancher-user` → **user-base** (log in, nothing else until granted in Rancher) |
| Who may log in | decided by ZITADEL (project role check is on): `access_mode = unrestricted` here. Grants: `rancher_roles` in `../zitadel-config/users.auto.tfvars` |
| Provider | `rancher/rancher2` **~> 14.7** -- the major follows Rancher's minor, platform runs Rancher v2.14.3. Bump it together with Rancher |

**The local admin stays** as emergency access (#574): enabling an external
provider does not turn off local login. ZITADEL runs on this same cluster, so
when platform's ZITADEL is down, only `admin` with the local password gets in.
It is the key `BOOTSTRAP_PASSWORD` of `../apps/rancher-secrets.enc.yaml`
(tested 2026-12-04).

Rancher trusts ZITADEL's certificate already: the sthings.lab root is in its
`SSL_CERT_DIR` (`/etc/rancher/ssl`; discovery 200 from inside the pod,
2026-12-04). The provider talks to the Rancher API with
`../openbao/sthings-lab-root-ca.pem`.

## Apply

The ZITADEL app must exist first (`ranchers` in `../zitadel-config/lab.auto.tfvars`,
applied there).

`run.sh` makes the Rancher API key itself: with the platform admin kubeconfig
it creates a `management.cattle.io/v3` Token for the local admin (random value,
1h TTL), checks it against `/v3/users?me=true`, runs terraform with it as
`RANCHER_TOKEN_KEY` and **deletes it on exit**. The value never shows up on the
command line, in a file or in the output. It relies on token hashing being off
(feature `token-hashing`, default false, not set here); with hashing on, the
check fails and nothing runs.

```bash
cd clusters/platform/rancher-oidc
Z=../zitadel-config   # initialized, with KUBECONFIG/key/CA as in its README
export TF_VAR_oidc_client_id=$(terraform -chdir=$Z output -json rancher_client_ids | jq -r '."rancher-platform"')
export TF_VAR_oidc_client_secret=$(terraform -chdir=$Z output -json rancher_client_secrets | jq -r '."rancher-platform"')
export KUBECONFIG=$HOME/.kube/platform.sthings.lab   # Rancher's cluster: the Token + the state backend
./run.sh check    # optional: create, check and delete a key, nothing else
./run.sh plan     # 3 to add: the auth config, 2 global role bindings
./run.sh apply    # shows the plan again and asks
```

**Try it**: log out, the login page shows *Log in with Generic OIDC* next to the
local login. A user with `rancher-admin` lands as administrator. *Users &
Authentication → Groups*: `rancher-admin` is bound to *Administrator*.

## Turning it off

`terraform destroy` (through `run.sh`, with `destroy` added to its case list,
or with your own API key) removes the role bindings and disables the provider;
users who logged in through it stay as (unusable) Rancher users. The local
admin is untouched either way.
