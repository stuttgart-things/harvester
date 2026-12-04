# State on platform next to the Rancher it configures (cattle-system). It
# holds the OIDC client secret in cleartext, so it stays on this cluster.
terraform {
  required_version = ">= 1.5"
  backend "kubernetes" {
    secret_suffix = "rancher-oidc" # pragma: allowlist secret
    namespace     = "cattle-system"
    config_path   = "/home/sthings/.kube/platform.sthings.lab"
  }
  required_providers {
    rancher2 = {
      source = "rancher/rancher2"
      # The provider's major follows Rancher's minor: 14.x for Rancher 2.14
      # (platform runs v2.14.3). 14.x has no pkce_method -- not needed, the
      # ZITADEL client is confidential (client secret, auth method BASIC).
      # LabUL runs Rancher 2.15 with 15.x (stuttgart-things#5089).
      version = "~> 14.7"
    }
  }
}
