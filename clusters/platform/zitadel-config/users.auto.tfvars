# Portal users -- a copy of the vSphere labs' list
# (stuttgart-things/stuttgart-things clusters/labul/vsphere/infra-sthings/
# zitadel-portal-config/users.auto.tfvars); keep them in step. No passwords
# here: initial ones via TF_VAR_user_initial_passwords (README), changed at
# the first login.
# Removing a user from this list deletes it in ZITADEL.
users = {
  sthings  = { email = "sthings@sthings-edge.com", first_name = "Stuttgart", last_name = "Things", roles = ["portal-admin"] }
  indy     = { email = "indy@sthings-edge.com", first_name = "Henry", last_name = "Jones", roles = ["portal-admin"] }
  tommy    = { email = "tommy@sthings-edge.com", first_name = "Tom", last_name = "O’Meara", roles = ["portal-admin"] }
  mcfly    = { email = "mcfly@sthings-edge.com", first_name = "Marty", last_name = "McFly", roles = ["portal-user"] }
  mcclane  = { email = "mcclane@sthings-edge.com", first_name = "John", last_name = "McClane", roles = ["portal-user"] }
  fmcguire = { email = "fmcguire@sthings-edge.com", first_name = "Frankie", last_name = "McGuire", roles = ["portal-user"] }
  rdevaney = { email = "rdevaney@sthings-edge.com", first_name = "Rory", last_name = "Devaney", roles = ["portal-user"] }
  someara  = { email = "someara@sthings-edge.com", first_name = "Sheila", last_name = "O’Meara", roles = ["portal-user"] }
}

# sthings-backstage roles (#675, #676, #681), as on LabUL/LabDA: portal-admin
# -> backstage-platform, portal-user -> backstage-developer. The team and
# unlock (order-<what>) roles of the vSphere labs (doc, biff) are not used
# here yet.
backstage_roles = {
  sthings  = ["backstage-platform"]
  indy     = ["backstage-platform"]
  tommy    = ["backstage-platform"]
  mcfly    = ["backstage-developer"]
  mcclane  = ["backstage-developer"]
  fmcguire = ["backstage-developer"]
  rdevaney = ["backstage-developer"]
  someara  = ["backstage-developer"]
}

# OpenBao OIDC login (#719), as on LabUL/LabDA: only the admin. vault-admin =
# OpenBao role admin (policy oidc-admin); the root token stays break-glass.
vault_roles = {
  sthings = ["vault-admin"]
}

# Argo CD (#677), as in the portal: portal-admin => argocd-admin
# (role:admin), portal-user => argocd-reader (role:readonly). The local
# admin stays as emergency access.
argocd_roles = {
  sthings  = ["argocd-admin"]
  indy     = ["argocd-admin"]
  tommy    = ["argocd-admin"]
  mcfly    = ["argocd-reader"]
  mcclane  = ["argocd-reader"]
  fmcguire = ["argocd-reader"]
  rdevaney = ["argocd-reader"]
  someara  = ["argocd-reader"]
}

# rancher project (#878 phase 6). Admins only: Rancher's global role admin
# is admin on every downstream cluster, Harvester included. rancher-user
# (user-base) exists for later. The local admin stays as emergency access.
rancher_roles = {
  sthings = ["rancher-admin"]
  indy    = ["rancher-admin"]
  tommy   = ["rancher-admin"]
}

# Kubernetes logins (#840, as LabUL #4879): lab-wide, a role here applies on
# every cluster whose apiserver trusts ZITADEL (ClusterRoleBindings to
# zitadel:<role> from the oidc-rbac component, #842). Mirrors the portal
# roles: portal-admin -> k8s-admin, portal-user -> k8s-view. The admin
# kubeconfigs stay as break-glass (#574).
kubernetes_roles = {
  sthings  = ["k8s-admin"]
  indy     = ["k8s-admin"]
  tommy    = ["k8s-admin"]
  mcfly    = ["k8s-view"]
  mcclane  = ["k8s-view"]
  fmcguire = ["k8s-view"]
  rdevaney = ["k8s-view"]
  someara  = ["k8s-view"]
}
