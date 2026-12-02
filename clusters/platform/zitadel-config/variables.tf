# Identical in both lab roots (#4612). Lab values are in lab.auto.tfvars and
# users.auto.tfvars; the lab-specific variables have no default on purpose,
# so a run without lab.auto.tfvars fails instead of planning to delete apps.

variable "zitadel_domain" {
  type        = string
  description = "ZITADEL FQDN (ZITADEL_DOMAIN of the apps-platform zitadel component). lab.auto.tfvars."
}

variable "zitadel_jwt_profile_file" {
  type        = string
  description = "Path to the JSON key of the bootstrap machine user `terraform` (Secret `terraform`, key `terraform.json`, namespace zitadel). Pass via TF_VAR_zitadel_jwt_profile_file on the dev VM. Exactly one of this and zitadel_jwt_profile_json."
  default     = null

  validation {
    condition     = (var.zitadel_jwt_profile_file == null) != (var.zitadel_jwt_profile_json == null)
    error_message = "Set exactly one of zitadel_jwt_profile_file (dev VM: TF_VAR_zitadel_jwt_profile_file) and zitadel_jwt_profile_json (pipeline: zitadel-key.sops.json)."
  }
}

variable "zitadel_jwt_profile_json" {
  type        = string
  sensitive   = true
  description = "The same key as zitadel_jwt_profile_file, as its JSON content: the pipeline's way (#5047), from zitadel-key.sops.json. Exactly one of the two."
  default     = null
}

variable "org_id" {
  type        = string
  description = "Organization ID. null (default): look up the default org `ZITADEL` by name."
  default     = null
}

# --- users (users.auto.tfvars) ---------------------------------------------

variable "users" {
  type = map(object({
    email      = string
    first_name = string
    last_name  = string
    roles      = list(string)
  }))
  description = "Human users, user_name => profile + sthings-portal roles (portal-admin, portal-user). users.auto.tfvars -- a run without it deletes every user."
}

variable "user_initial_passwords" {
  type        = map(string)
  description = "Optional initial passwords, user_name => password; write-only (never in the state), changed at the first login. Pass via TF_VAR_user_initial_passwords."
  default     = {}
  sensitive   = true
}

# --- sthings-portal project ------------------------------------------------

variable "portal_project_roles" {
  type        = map(string)
  description = "sthings-portal project roles, role_key => display name. The portal matches AUTH_OIDC_ALLOWED_GROUPS against the keys."
  default = {
    "portal-admin" = "Portal Admin"
    "portal-user"  = "Portal User"
  }
}

variable "portals" {
  type        = map(string)
  description = "sthings-portal deployments that get a client in the sthings-portal project: name => https base URL. Redirect <url>/auth/callback, post-logout <url>/auth/login. lab.auto.tfvars."

  validation {
    condition     = alltrue([for url in values(var.portals) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each portal URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "oidc_apps" {
  type = map(object({
    redirect_uris             = list(string)
    post_logout_redirect_uris = optional(list(string), [])
  }))
  description = "Clients in the sthings-portal project that are not portals (e.g. Headlamp): name => explicit redirect URIs. Names must not collide with var.portals. lab.auto.tfvars."

  validation {
    condition     = alltrue([for app in values(var.oidc_apps) : length(app.redirect_uris) > 0 && alltrue([for uri in concat(app.redirect_uris, app.post_logout_redirect_uris) : can(regex("^https://[^/]+(/.*)?$", uri))])])
    error_message = "Each oidc_apps entry needs at least one redirect URI, and every URI must be https:// (ZITADEL rejects http redirects outside dev_mode)."
  }
}

# --- sthings-backstage project (Backstage + claim-machinery-api) -----------

variable "backstages" {
  type        = map(string)
  description = "Backstage instances that get a client in the sthings-backstage project: name => https base URL. Redirect <url>/api/auth/oidc/handler/frame. lab.auto.tfvars."

  validation {
    condition     = alltrue([for url in values(var.backstages) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Backstage URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "backstage_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => sthings-backstage roles. Users left out cannot sign in to Backstage (nor order through claim-machinery-api). users.auto.tfvars."
  default     = {}
}

variable "backstage_project_roles" {
  type        = map(string)
  description = <<-EOT
    Backstage project roles, role_key => display name. Besides the two base
    roles, sthings-backstage maps by prefix: backstage-team-<team> ->
    group:default/<team> (a team that can own orders), order-<what> ->
    group:default/order-<what> (an unlock role for templates with that
    order-role, never an owner, #5069). The backstage-beta-<track> prefix is
    retired (#5069).
  EOT
  default = {
    "backstage-platform"  = "Backstage Platform"
    "backstage-developer" = "Backstage Developer"
  }
}

variable "claim_machinery_cli_app_name" {
  type        = string
  description = "Name of the native app `claims login` uses (sthings-backstage project)."
  default     = "claims-cli"
}

variable "claim_machinery_machine_users" {
  type = map(object({
    description = string
    roles       = list(string)
  }))
  description = "Machine users for claim-machinery-api orders (client credentials, JWT): user_name => description + sthings-backstage roles. A role in the API's AUTH_ADMIN_ROLES lets the user name any owner. lab.auto.tfvars."
}

variable "claim_machinery_portals" {
  type        = map(string)
  description = "sthings-portals in front of claim-machinery-api that forward the Backstage roles (#4380): app name => https base URL. Clients of the sthings-backstage project; login needs a Backstage role. lab.auto.tfvars."

  validation {
    condition     = alltrue([for url in values(var.claim_machinery_portals) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each portal URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

# --- vault project ---------------------------------------------------------

variable "vaults" {
  type        = map(string)
  description = "Vaults that get a client in the vault project (#4605): name => https base URL incl. port. Empty: no vault project in this lab. lab.auto.tfvars."

  validation {
    condition     = alltrue([for url in values(var.vaults) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Vault URL must be https://<host>[:port] (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "vault_project_roles" {
  type        = map(string)
  description = "vault project roles, role_key => display name. Each key needs a matching Vault OIDC role (vault-vsphere terraform: oidc_roles)."
  default = {
    "vault-admin"  = "Vault Admin"
    "vault-reader" = "Vault Reader"
  }
}

variable "vault_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => vault roles: vault-admin (policy superuser) or vault-reader. Users left out cannot sign in to Vault via OIDC. users.auto.tfvars."
  default     = {}
}

# --- argocd project --------------------------------------------------------

variable "argocds" {
  type        = map(string)
  description = "Argo CD instances that get a client in the argocd project (#4595, #4596): name => https base URL. Redirect <url>/auth/callback. Empty: no argocd project in this lab. lab.auto.tfvars."

  validation {
    condition     = alltrue([for url in values(var.argocds) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Argo CD URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "kargos" {
  type        = map(string)
  description = "Kargo instances that get a client in the argocd project (#4859): name => https base URL. Public user agent client (PKCE, no secret), redirect <url>/login. Names must not collide with var.argocds (both are argocd_client_ids keys). lab.auto.tfvars."
  default     = {}

  validation {
    condition     = alltrue([for url in values(var.kargos) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Kargo URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "kargo_cli_callback_port" {
  type        = number
  description = "Loopback port of `kargo login --sso --port <port>` (#5240): the redirect of every <kargo>-cli client is http://localhost:<port>/auth/callback."
  default     = 18080
}

variable "argo_workflows" {
  type        = map(string)
  description = "Argo Workflows servers that get a client in the argocd project (#5023): name => https base URL. Confidential web client, redirect <url>/oauth2/callback. Names must not collide with var.argocds / var.kargos (all are argocd_client_ids keys). lab.auto.tfvars."
  default     = {}

  validation {
    condition     = alltrue([for url in values(var.argo_workflows) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Argo Workflows URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "argocd_project_roles" {
  type        = map(string)
  description = "argocd project roles, role_key => display name. The argo-cd-oidc component maps argocd-admin -> role:admin and argocd-reader -> role:readonly (argocd-rbac-cm)."
  default = {
    "argocd-admin"  = "Argo CD Admin"
    "argocd-reader" = "Argo CD Reader"
  }
}

variable "argocd_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => argocd roles: argocd-admin or argocd-reader. Users left out cannot sign in to Argo CD via OIDC. users.auto.tfvars."
  default     = {}
}

# --- grafana project -------------------------------------------------------

variable "grafanas" {
  type        = map(string)
  description = "Grafana instances that get a client in the grafana project (#4697): name => https base URL. Redirect <url>/login/generic_oauth, post-logout <url>/login. Empty: no grafana project in this lab. lab.auto.tfvars."

  validation {
    condition     = alltrue([for url in values(var.grafanas) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Grafana URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "grafana_project_roles" {
  type        = map(string)
  description = "grafana project roles, role_key => display name. Grafana's role_attribute_path maps grafana-admin -> Admin, grafana-editor -> Editor, grafana-viewer -> Viewer."
  default = {
    "grafana-admin"  = "Grafana Admin"
    "grafana-editor" = "Grafana Editor"
    "grafana-viewer" = "Grafana Viewer"
  }
}

variable "grafana_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => grafana roles: grafana-admin, grafana-editor or grafana-viewer. Users left out cannot sign in to Grafana via OIDC. users.auto.tfvars."
  default     = {}
}

# --- minio project ---------------------------------------------------------

variable "minios" {
  type        = map(string)
  description = "MinIO consoles that get a client in the minio project (#5023): name => https base URL of the console. Redirect <url>/oauth_callback, post-logout <url>/login. Empty: no minio project in this lab. lab.auto.tfvars."
  default     = {}

  validation {
    condition     = alltrue([for url in values(var.minios) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each MinIO console URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "minio_project_roles" {
  type        = map(string)
  description = "minio project roles, role_key => display name. The action minioPolicy maps them to MinIO's built-in policies: minio-admin -> consoleAdmin, minio-readwrite -> readwrite, minio-readonly -> readonly (local.minio_role_policies)."
  default = {
    "minio-admin"     = "MinIO Admin"
    "minio-readwrite" = "MinIO Read/Write"
    "minio-readonly"  = "MinIO Read-only"
  }
}

variable "minio_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => minio roles: minio-admin, minio-readwrite or minio-readonly. Users left out cannot sign in to the MinIO console via OIDC. users.auto.tfvars."
  default     = {}
}

# --- harbor project --------------------------------------------------------

variable "harbors" {
  type        = map(string)
  description = "Harbors that get a client in the harbor project (#5023): name => https base URL. Redirect <url>/c/oidc/callback, post-logout <url>/. Code flow plus refresh token (Harbor keeps CLI secrets valid with it, scope offline_access). Empty: no harbor project in this lab. lab.auto.tfvars."
  default     = {}

  validation {
    condition     = alltrue([for url in values(var.harbors) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Harbor URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "harbor_project_roles" {
  type        = map(string)
  description = "harbor project roles, role_key => display name. The action harborGroups puts them into the list claim harbor_groups; Harbor's oidc_admin_group harbor-admin makes a system admin, harbor-user may only log in (projects through membership)."
  default = {
    "harbor-admin" = "Harbor Admin"
    "harbor-user"  = "Harbor User"
  }
}

variable "harbor_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => harbor roles: harbor-admin or harbor-user. Users left out cannot sign in to Harbor via OIDC. users.auto.tfvars."
  default     = {}
}

variable "ranchers" {
  type        = map(string)
  description = "Ranchers that get a client in the rancher project (#5023): name => https base URL. Redirect <url>/verify-auth (genericoidc), post-logout <url>/. Empty: no rancher project in this lab. lab.auto.tfvars."
  default     = {}

  validation {
    condition     = alltrue([for url in values(var.ranchers) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Rancher URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "rancher_project_roles" {
  type        = map(string)
  description = "rancher project roles, role_key => display name. The action rancherGroups puts them into the list claim rancher_groups; the rancher-oidc root binds rancher-admin to the global role admin and rancher-user to user-base (log in, nothing else until granted)."
  default = {
    "rancher-admin" = "Rancher Admin"
    "rancher-user"  = "Rancher User"
  }
}

variable "rancher_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => rancher roles: rancher-admin or rancher-user. Users left out cannot sign in to Rancher via OIDC. users.auto.tfvars."
  default     = {}
}

# --- kubernetes project ----------------------------------------------------

variable "kubernetes_app_name" {
  type        = string
  description = "Name of the native app kubelogin and every kube-apiserver of the lab use (#4879)."
  default     = "kubernetes"
}

variable "kubernetes_project_roles" {
  type        = map(string)
  description = "kubernetes project roles, role_key => display name. The apiserver maps them to groups zitadel:<role_key>; ClusterRoleBindings in git give them meaning (k8s-admin -> cluster-admin, k8s-edit -> edit, k8s-view -> view)."
  default = {
    "k8s-admin" = "Kubernetes Admin"
    "k8s-edit"  = "Kubernetes Edit"
    "k8s-view"  = "Kubernetes View"
  }
}

variable "kubernetes_roles" {
  type        = map(list(string))
  description = "User name (of var.users) => kubernetes roles, lab-wide (every cluster of the lab). Users left out cannot get a Kubernetes token. users.auto.tfvars."
  default     = {}
}

variable "kubernetes_headlamp_app_name" {
  type        = string
  description = "Name of the lab-wide Headlamp web app in the kubernetes project (#4879). Must differ from kubernetes_app_name."
  default     = "kubernetes-headlamp"
}

variable "kubernetes_headlamps" {
  type        = map(string)
  description = "Headlamp instances with OIDC login on the lab's clusters: cluster name => https base URL. All share ONE web client (redirect <url>/oidc-callback each). Empty: no Headlamp app in this lab. lab.auto.tfvars."
  default     = {}

  validation {
    condition     = alltrue([for url in values(var.kubernetes_headlamps) : can(regex("^https://[^/]+/?$", url))])
    error_message = "Each Headlamp URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

variable "kubernetes_oauth2_proxies" {
  type        = map(list(string))
  description = "oauth2-proxy instances in front of apps without a login (#5023): cluster name => https base URLs of its protected apps. ONE confidential web app per cluster (oauth2-proxy-<cluster>) in the kubernetes project, redirect <url>/oauth2/callback per app; the project's role check lets in every user with a k8s-* role. Empty: none. lab.auto.tfvars."
  default     = {}

  validation {
    condition     = alltrue(flatten([for urls in values(var.kubernetes_oauth2_proxies) : [for url in urls : can(regex("^https://[^/]+/?$", url))]]))
    error_message = "Each oauth2-proxy URL must be https://<host> (no path): ZITADEL rejects http redirects outside dev_mode."
  }
}

# Instance-wide token lifetimes (#4981), see zitadel_default_oidc_settings in
# main.tf. Same in both labs, hence defaults here and not in lab.auto.tfvars.
# Go duration strings in the form the API returns ("8h0m0s").
variable "oidc_id_token_lifetime" {
  type        = string
  description = "Lifetime of ID tokens. A kube-apiserver accepts an ID token until it expires, so this is how long a revoked role keeps working at most."
  default     = "8h0m0s"
}

variable "oidc_access_token_lifetime" {
  type        = string
  description = "Lifetime of access tokens."
  default     = "8h0m0s"
}

variable "oidc_refresh_token_idle_expiration" {
  type        = string
  description = "A refresh token not used for this long expires (ZITADEL default 30 days)."
  default     = "720h0m0s"
}

variable "oidc_refresh_token_expiration" {
  type        = string
  description = "A refresh token expires this long after the login, used or not (ZITADEL default 90 days)."
  default     = "2160h0m0s"
}
