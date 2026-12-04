# Harvester values of the shared ZITADEL root (stuttgart-things#4612,
# harvester#680). main.tf / variables.tf / outputs.tf are LabUL's and LabDA's
# (modules from stuttgart-things/zitadel-base-setup, tag pinned, #840); the lab differences live here, in
# users.auto.tfvars and backend.tf -- plus the Harvester-only
# harvester-extras.tf / apps.auto.tfvars (README).

zitadel_domain = "zitadel.platform.sthings.lab"

# sthings-portal project: one client per portal.
portals = {
  # sthings-portal on homerun2-dev (#560) -- the client from before #680,
  # kept by moved.tf (same client ID and secret).
  "homerun2-dev" = "https://portal.homerun2-dev.sthings.lab"
  # #681: the machinery-portal on platform (/clusterbook, /orders), as LabUL's
  # "machinery-portal" on infra-sthings. Not deployed yet; host assumed.
  "machinery-portal" = "https://machinery-portal.platform.sthings.lab"
}

# sthings-portal project: clients that are not portals.
oidc_apps = {}

# sthings-backstage project (#675): Backstage on platform.
backstages = {
  "backstage" = "https://backstage.platform.sthings.lab"
}

claim_machinery_machine_users = {
  # machinery-order-service on platform (#681, stuttgart-things#4297):
  # renders Orders through claim-machinery-api with its own token (client
  # credentials) in the name of the Order's requestedBy, so it needs the
  # admin role (AUTH_ADMIN_ROLES) for identity: owner templates -- as on
  # LabUL/LabDA.
  "machinery-order-service" = {
    description = "machinery-order-service (Order CRs -> render through claim-machinery-api -> git PR)"
    roles       = ["backstage-platform"]
  }
}

claim_machinery_portals = {
  # #681: the machinery-portal on machinery-hv in front of claim-machinery-api
  # (/machinery, /claims), a client of sthings-backstage as on LabDA. Not
  # deployed yet; host assumed.
  "machinery-portal-machinery-hv" = "https://machinery-portal.machinery-hv.sthings.lab"
}

# vault project (#719 step 1): OpenBao on platform. The OpenBao side (OIDC
# auth method, roles admin/reader) is ../openbao/oidc.tf.
vaults = {
  "openbao-platform" = "https://openbao.platform.sthings.lab"
}

# argocd project (#677): Argo CD on platform. The key is the client name;
# `argocd` keeps the client of the former harvester-extras.tf app (moved.tf),
# so its client ID/secret in apps/argocd-oidc-zitadel.enc.yaml stay valid.
# RBAC on the claim argocd_roles (action argocdRoles, main.tf) in
# ../apps/argocd-platform.yaml.
argocds = {
  "argocd" = "https://argocd.platform.sthings.lab"
}

# grafana / harbor / minio projects of the shared root: empty here. Harvester's
# Grafana, Harbor and MinIO clients predate the shared root and live in
# apps.auto.tfvars (one project per client, harvester-extras.tf). Moving them
# into these variables would recreate the projects and clients (new client
# IDs and secrets, every wired login breaks), so they stay where they are
# (#840).
grafanas = {}

# kubernetes project (#840, LabUL #4879): created in every lab by main.tf --
# the native kubelogin client `kubernetes` (k8s-admin/-edit/-view, claim
# kubernetes_groups) plus ONE Headlamp web client for the lab with a redirect
# per cluster below. Both client IDs become audiences of the apiserver
# authentication config (#842, phase 1 of #878); Headlamp only logs in once
# its cluster's apiserver trusts them. Roles: kubernetes_roles in
# users.auto.tfvars.
kubernetes_headlamps = {
  "homerun2-dev" = "https://headlamp.homerun2-dev.sthings.lab"
  "machinery-hv" = "https://headlamp.machinery-hv.sthings.lab"
}

# kubernetes project: oauth2-proxy (#878 phase 5, LabUL #5023). ONE
# confidential client oauth2-proxy-<cluster> per cluster, a redirect
# <url>/oauth2/callback per protected app (flux infra/oauth2-proxy). Who may
# log in: users with a kubernetes role (k8s-admin/-edit/-view; project role
# check). For UIs WITHOUT a login of their own and WITHOUT machine clients on
# the hostname -- clusterbook is not here: its UI and the API the operator,
# Argo CD and fleet-state call share one host (#878).
kubernetes_oauth2_proxies = {
  "machinery-hv" = [
    "https://tekton.machinery-hv.sthings.lab",
    "https://machinery.machinery-hv.sthings.lab",
  ]
  "platform" = [
    "https://clusterscope.platform.sthings.lab",
  ]
  "crossplane-mgmt" = [
    "https://tekton.crossplane-mgmt.sthings.lab",
    "https://machinery.crossplane-mgmt.sthings.lab",
  ]
}

# rancher project (#878 phase 6, LabUL stuttgart-things#5089): Rancher on
# platform. The Rancher side is ../rancher-oidc (rancher2 provider):
# genericoidc + group -> global role bindings. Local admin stays.
ranchers = {
  "rancher-platform" = "https://rancher.platform.sthings.lab"
}
