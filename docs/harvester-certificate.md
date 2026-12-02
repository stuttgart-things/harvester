# Harvester UI certificate

How `https://harvester.sthings.lab` (the Harvester UI and API behind the
Ingress) gets its TLS certificate, how renewal works, and what to check when
the browser complains.

**Short version:** cert-manager on **platform.sthings.lab** issues and renews
the certificate. An External Secrets `PushSecret` on platform copies it into
Harvester **every hour**. You don't need to do anything by hand. Introduced in
[#865](https://github.com/stuttgart-things/harvester/pull/865) after the
certificate expired on 2026-12-01.

## The flow

```mermaid
flowchart LR
  subgraph platform["platform.sthings.lab"]
    bao["OpenBao PKI<br/>pki/sign/sthings-lab"]
    cm["cert-manager<br/>Certificate default/harvester-tls<br/>90 d, renew 15 d before"]
    sec["Secret default/harvester-tls"]
    ps["PushSecret default/harvester-tls<br/>every 1 h"]
    ss["SecretStore default/harvester-cattle-system<br/>kubernetes provider"]
    bao --> cm --> sec --> ps --> ss
  end
  subgraph harvester["Harvester (192.168.10.110)"]
    sa["ServiceAccount cattle-system/platform-tls-pusher<br/>get/update/patch on 2 Secrets"]
    s1["Secret cattle-system/harvester-ingress-tls"]
    s2["Secret cattle-system/tls-rancher"]
    ing["Ingress cattle-system/rancher-expose<br/>harvester.sthings.lab"]
    sa --> s1 & s2
    s1 --> ing
  end
  ss -- "https://192.168.10.110:6443<br/>bearer token" --> sa
```

1. **Issuing:** the cert-manager `Certificate` `default/harvester-tls` on
   platform is signed by the `ClusterIssuer` `openbao-pki`, i.e. by the
   platform OpenBao (`pki/sign/sthings-lab`), with the CA
   `C=DE, O=sva, CN=sthings.lab`. It is valid for 90 days. cert-manager renews
   it 15 days before it expires, each time with a new key
   (`rotationPolicy: Always`).
2. **Copying:** the `PushSecret` `default/harvester-tls` reads that Secret
   every hour. It writes `tls.crt` and `tls.key` into the two Secrets on
   Harvester through the `SecretStore` `default/harvester-cattle-system`. That
   store talks straight to Harvester's Kubernetes API
   (`https://192.168.10.110:6443`, CA = Harvester's `rke2-server-ca`). It
   authenticates with the token of the ServiceAccount `platform-tls-pusher`.
3. **Serving:** ingress-nginx on Harvester serves `harvester-ingress-tls`
   through the Ingress `rancher-expose`. It notices the changed Secret by
   itself, so you don't need to restart anything. `tls-rancher` holds the
   same certificate and is kept in step.

Harvester itself runs neither Flux nor External Secrets. That is why the push
goes out **from platform**, and why the only object on Harvester is a narrowly
scoped ServiceAccount.

Harvester's own setting `ssl-certificates` is **not** used (`{}`). The
certificate comes only from the Ingress Secret.

## The files

| File | Where it runs | How it is applied |
|---|---|---|
| [`clusters/platform/harvester-certificate.yaml`](https://github.com/stuttgart-things/harvester/blob/main/clusters/platform/harvester-certificate.yaml) | platform | Flux (`ks flux-system`) |
| [`clusters/platform/harvester-tls-push.yaml`](https://github.com/stuttgart-things/harvester/blob/main/clusters/platform/harvester-tls-push.yaml): SecretStore + PushSecret | platform | Flux (`ks flux-system`) |
| [`clusters/platform/harvester-tls-pusher-token.enc.yaml`](https://github.com/stuttgart-things/harvester/blob/main/clusters/platform/harvester-tls-pusher-token.enc.yaml): the token, SOPS | platform | Flux (`ks flux-system`), decrypted with `sops-age` |
| [`clusters/harvester/platform-tls-pusher.yaml`](https://github.com/stuttgart-things/harvester/blob/main/clusters/harvester/platform-tls-pusher.yaml): ServiceAccount, Role, RoleBinding, token Secret | Harvester | **by hand**: `kubectl --kubeconfig ~/.kube/harvester apply -f …` |

What the ServiceAccount may do on Harvester:

- `get`, `update` and `patch` on exactly `cattle-system/harvester-ingress-tls`
  and `cattle-system/tls-rancher`.
- No `list` and no `create`. Both Secrets must therefore exist before the push
  can work: a Role cannot grant `create` for a named object.

## Check that it works

```bash
# platform: is the cert current, is the store logged in, did the push run?
export KUBECONFIG=~/.kube/platform.sthings.lab
kubectl get certificate -n default harvester-tls                 # READY True, notAfter
kubectl get secretstore,pushsecret -n default                    # Valid / Synced, LAST SYNC < 1h

# all three copies are the same certificate (same serial)
for c in "platform.sthings.lab default harvester-tls" \
         "harvester cattle-system harvester-ingress-tls" \
         "harvester cattle-system tls-rancher"; do
  set -- $c
  echo "$3: $(kubectl --kubeconfig ~/.kube/$1 get secret -n $2 $3 \
    -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -serial -enddate | tr '\n' ' ')"
done

# what the browser gets
echo | openssl s_client -connect harvester.sthings.lab:443 -servername harvester.sthings.lab 2>/dev/null \
  | openssl x509 -noout -subject -enddate
curl -s -o /dev/null -w 'verify=%{ssl_verify_result}\n' https://harvester.sthings.lab/   # 0
```

`kubectl get certificate … -o jsonpath='{.status.renewalTime}'` shows when the
next renewal is due. After it, the serial on platform changes, and within one
hour the two Harvester Secrets carry the new one.

## Troubleshooting

### Browser: "Peer's Certificate has expired" / HSTS, no exception possible

Harvester sends HSTS, so Firefox doesn't offer "Accept the risk". Check the
certificate's `notAfter` (see above). Then compare the serial on platform with
the serial on Harvester:

- **The platform cert is expired too:** cert-manager isn't renewing.
  `kubectl describe certificate -n default harvester-tls` and
  `kubectl get certificaterequest -n default` show why. Usually OpenBao is
  sealed or unreachable, or the issuer's auth is failing.
- **Platform is current, Harvester is old:** the push isn't working. Continue
  with the next sections.

**Hotfix**, independent of ESO: copy the current platform Secret over by hand.

```bash
T=$(mktemp -d); umask 077
kubectl --kubeconfig ~/.kube/harvester get secret -n cattle-system harvester-ingress-tls tls-rancher -o yaml > ~/harvester-tls-backup.yaml
for k in crt key; do
  kubectl --kubeconfig ~/.kube/platform.sthings.lab get secret -n default harvester-tls \
    -o jsonpath="{.data.tls\.$k}" | base64 -d > $T/tls.$k
done
for n in harvester-ingress-tls tls-rancher; do
  kubectl --kubeconfig ~/.kube/harvester create secret tls $n -n cattle-system \
    --cert=$T/tls.crt --key=$T/tls.key --dry-run=client -o yaml \
  | kubectl --kubeconfig ~/.kube/harvester apply -f -
done
rm -rf $T
```

### SecretStore is not `Valid`

`kubectl get secretstore -n default harvester-cattle-system -o yaml` shows the
reason under `status.conditions`:

- **`401 Unauthorized`:** the token is no longer valid. Most likely
  `platform-tls-pusher-token` on Harvester was deleted, or Harvester was
  reinstalled. Re-create it as described in
  [After a Harvester reinstall](#after-a-harvester-reinstall).
- **`x509: certificate signed by unknown authority`:** Harvester's RKE2 server
  CA changed. That happens after a reinstall; the current one runs until 2036.
  Put the new `certificate-authority-data` from `~/.kube/harvester` into
  `spec.provider.kubernetes.server.caBundle` in `harvester-tls-push.yaml`.
- **Timeout / connection refused:** the ESO pod on platform can't reach
  `192.168.10.110:6443`.

### PushSecret is not `Synced`

`kubectl describe pushsecret -n default harvester-tls`:

- **`forbidden`:** the Role on Harvester doesn't match, or a target Secret is
  missing (the Role can't grant `create`). Create the missing Secret once,
  e.g. with the hotfix above. Then
  `kubectl --kubeconfig ~/.kube/harvester auth can-i update secret/harvester-ingress-tls -n cattle-system --as=system:serviceaccount:cattle-system:platform-tls-pusher`
  should print `yes`.
- **Source Secret not found:** the Certificate on platform has no Secret yet.
  See cert-manager.

The PushSecret runs again after at most one hour (`refreshInterval: 1h`).
If you can't wait, use the hotfix above.

### A change in the repo doesn't arrive

The files under `clusters/platform/` belong to the Kustomization
`flux-system`. Reconcile it with
`flux reconcile ks flux-system --with-source -n flux-system`.

## After a Harvester reinstall

The certificate itself is unaffected, because it lives on platform. What has
to be redone on Harvester:

1. Create the two target Secrets once with the hotfix above. Rancher/Harvester
   may already have created `tls-rancher` themselves.
2. Apply the ServiceAccount:
   `kubectl --kubeconfig ~/.kube/harvester apply -f clusters/harvester/platform-tls-pusher.yaml`
3. Put the new token into git ([SOPS + age](sops.md)):

    ```bash
    T=$(mktemp -d); (umask 077
    kubectl create secret generic harvester-tls-pusher-token -n default \
      --from-literal=token="$(kubectl --kubeconfig ~/.kube/harvester get secret -n cattle-system \
        platform-tls-pusher-token -o jsonpath='{.data.token}' | base64 -d)" \
      --dry-run=client -o yaml > $T/s.yaml)
    sops --encrypt --age "$AGE_PUB" --encrypted-regex '^(data|stringData)$' $T/s.yaml \
      > clusters/platform/harvester-tls-pusher-token.enc.yaml && shred -u $T/s.yaml
    ```

4. Update `caBundle` in `clusters/platform/harvester-tls-push.yaml` with the
   new RKE2 server CA:
   `kubectl --kubeconfig ~/.kube/harvester config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}'`
5. Commit, then reconcile `ks flux-system` on platform and check that
   everything works as described above.

**Revoking access:** delete
`kubectl --kubeconfig ~/.kube/harvester delete secret -n cattle-system platform-tls-pusher-token`.
The token becomes invalid immediately.

## Not the same thing: `additional-ca`

The Harvester setting `additional-ca` is about the opposite direction: whether
**Harvester itself** trusts the sthings.lab CA, e.g. when it downloads VM
images over HTTPS. See [Harvester reinstall, step 3](install.md). It has
nothing to do with the certificate the UI serves.
