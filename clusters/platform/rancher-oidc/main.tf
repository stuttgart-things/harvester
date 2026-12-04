# Personal login via ZITADEL OIDC on the platform Rancher
# (rancher.platform.sthings.lab, harvester#878 phase 6, as LabUL
# stuttgart-things#5089): Rancher's genericoidc auth provider plus one global
# role binding per ZITADEL role. The ZITADEL side is module.rancher of
# ../zitadel-config (app rancher-platform, list claim rancher_groups from the
# action rancherGroups, grants in its users.auto.tfvars).
#
# The local admin stays as emergency access (#574): enabling an external
# provider does not disable local login. ZITADEL runs on this same cluster --
# when it is down, only the local admin gets in.

# RANCHER_TOKEN_KEY from the environment: a short-lived API key of the local
# admin that run.sh creates (and deletes) for the run. Not a variable: a token
# in tfvars is a token in the state.
provider "rancher2" {
  api_url = var.rancher_url
  # Rancher's certificate (*.platform.sthings.lab) comes from the sthings.lab
  # root (OpenBao PKI, sha256 4E:3F:AD:...:6D:3D:51:9E, until 2036-08-30).
  ca_certs = file("${path.module}/../openbao/sthings-lab-root-ca.pem")
}

# Rancher itself trusts ZITADEL already: the sthings.lab root is in its
# SSL_CERT_DIR (/etc/rancher/ssl; checked 2026-12-04: discovery 200 from
# inside the pod), so no `certificate` here.
resource "rancher2_auth_config_generic_oidc" "zitadel" {
  enabled = true

  issuer        = var.zitadel_issuer
  client_id     = var.oidc_client_id
  client_secret = var.oidc_client_secret
  rancher_url   = "${trimsuffix(var.rancher_url, "/")}/verify-auth"
  scopes        = "openid profile email"

  # The list claim of the action rancherGroups (ZITADEL's own roles claim is
  # a map, which Rancher cannot read as groups).
  groups_field = var.groups_claim
  name_claim   = "name"
  email_claim  = "email"

  # Who may log in is decided by ZITADEL: the project has "check for project
  # role on authentication", so only users with a rancher role get a token.
  access_mode          = "unrestricted"
  group_search_enabled = false
}

# ZITADEL role (a group in rancher_groups) -> Rancher global role.
resource "rancher2_global_role_binding" "group" {
  for_each = var.group_global_roles

  name               = "zitadel-${each.key}"
  global_role_id     = each.value
  group_principal_id = "genericoidc_group://${each.key}"

  depends_on = [rancher2_auth_config_generic_oidc.zitadel]
}
