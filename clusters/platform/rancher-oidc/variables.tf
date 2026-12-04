variable "rancher_url" {
  type        = string
  description = "Public base URL of this Rancher, as registered in ZITADEL (../zitadel-config ranchers)."
  default     = "https://rancher.platform.sthings.lab"
}

variable "zitadel_issuer" {
  type        = string
  description = "ZITADEL issuer (../zitadel-config output issuer)."
  default     = "https://zitadel.platform.sthings.lab"
}

variable "oidc_client_id" {
  type        = string
  sensitive   = true
  description = "ZITADEL client ID of the app rancher-platform (../zitadel-config output rancher_client_ids)."
}

variable "oidc_client_secret" {
  type        = string
  sensitive   = true
  description = "ZITADEL client secret of the app rancher-platform (../zitadel-config output rancher_client_secrets)."
}

variable "groups_claim" {
  type        = string
  description = "List claim with the user's rancher roles (../zitadel-config output rancher_groups_claim)."
  default     = "rancher_groups"
}

variable "group_global_roles" {
  type        = map(string)
  description = "ZITADEL rancher role (a group in groups_claim) => Rancher global role. admin: everything, every downstream cluster (Harvester included). user-base: log in, nothing else until granted in Rancher."
  default = {
    "rancher-admin" = "admin"
    "rancher-user"  = "user-base"
  }
}
