# ollama-gpu

A local LLM endpoint for Backstage RAG-AI ("Ask AI"), instead of the
OpenRouter free keys (20 requests/minute, models that come and go, catalog and
TechDocs sent to third parties). The Harvester host's **RTX 5060 Ti (16 GB)**
is passed through to one VM, which runs **Ollama** with a chat and an
embedding model behind its OpenAI-compatible `/v1` API. Tracking:
[harvester#526](https://github.com/stuttgart-things/harvester/issues/526).

| | |
|---|---|
| VM | `XVirtualMachine` [`ollama-gpu`](../../clusters/crossplane-mgmt/xrs/infra/ollama-gpu/xr-virtualmachine-harvester.yaml) on crossplane-mgmt: `xlarge` (16 vCPU / 16 GiB / 256 GiB; 8 GiB was too little to swap models, see the XR), `sthings-u26`, GPU as `hostDevices` |
| Software | [`sthings.container.ollama_gpu`](https://github.com/stuttgart-things/ansible/blob/main/collections/container/ollama_gpu.yaml): NVIDIA driver (open modules), Ollama as a systemd service, models. Since step 7: [`sthings.container.llama_server_gpu`](https://github.com/stuttgart-things/ansible/blob/main/collections/container/llama_server_gpu.yaml), llama-server from the PrismML llama.cpp fork |
| Models | until step 7: `gemma3:12b` (chat, ~8 GB) + `bge-m3` (embeddings, ~1.2 GB) in Ollama. From step 7: `bonsai-27b` (Ternary Bonsai 2.5 27B, chat, ~6 GB) in llama-server, `bge-m3` stays in Ollama |
| Endpoint | Ollama `http://<vm-ip>:11434/v1` (`/v1/embeddings`, until step 7 also chat); llama-server `http://<vm-ip>:8080/v1` (`/v1/chat/completions`, `/v1/models`) |
| Run | Dagger, [`stuttgart-things/dagger/ansible`](https://github.com/stuttgart-things/dagger/tree/main/ansible) `execute`, like [`hosts/matrix`](../matrix/README.md) |

Prerequisites from other repos:

- [crossplane-configurations#550](https://github.com/stuttgart-things/crossplane-configurations/pull/550):
  `hostDevices` in `harvester-vm` v0.1.14 / `virtual-machine` v0.1.16, merged and pushed.
- [ansible#1414](https://github.com/stuttgart-things/ansible/pull/1414):
  the `ollama_gpu` play, merged and released; its version goes into
  [`requirements.yml`](./requirements.yml).
- [ansible#1498](https://github.com/stuttgart-things/ansible/pull/1498)
  (step 7): the `llama_server_gpu` play and embeddings-only `ollama_gpu`.

## 1. Harvester: pass the GPU through

Once per host. Nothing here is GitOps.

1. **IOMMU on in the BIOS** (Intel VT-d / AMD-Vi, often "SVM"/"IOMMU" on AMD
   boards). Check on the Harvester node:

   ```bash
   ssh rancher@192.168.10.110 'sudo dmesg | grep -iE "DMAR|AMD-Vi|IOMMU" | head'
   ```

2. **Enable the `pcidevices-controller` add-on**: Harvester UI → Advanced →
   Add-ons → `pcidevices-controller` → Enable, or
   `kubectl -n harvester-system patch addons.harvesterhci.io pcidevices-controller --type=merge -p '{"spec":{"enabled":true}}'`.
3. **Enable passthrough for the whole IOMMU group.** VFIO only starts a VM
   when *every* endpoint in the group is bound to `vfio-pci`. On this host
   (AMD Granite Ridge, board DRFXI, BIOS 1.12) group 0 holds the GPU
   `01:00.0`, its audio function `01:00.1` **and the second NVMe `02:00.0`**
   (WD SN850X 1 TB, behind the neighbouring root port). Harvester does not use
   that disk (BlockDevice `Unprovisioned`, system and Longhorn are on the
   Samsung 990 EVO), so it is claimed too and stays unattached; its data
   (factory Windows + "Data") is untouched while it sits on `vfio-pci`.

   ```bash
   ssh rancher@192.168.10.110 'g=$(basename $(readlink /sys/bus/pci/devices/0000:01:00.0/iommu_group)); for d in /sys/kernel/iommu_groups/$g/devices/*; do lspci -nnks ${d##*/}; done'
   ```

   UI: Advanced → PCI Devices → select all three → *Enable Passthrough*. With
   kubectl, a claim per device; the controller ignores a claim without the
   `ownerReference` to its PCIDevice ("Cannot find PCIDevice that owns …"):

   ```bash
   export KUBECONFIG=~/.kube/harvester
   for n in harvester-000001000 harvester-000001001 harvester-000002000; do
     uid=$(kubectl get pcidevice $n -o jsonpath='{.metadata.uid}')
     addr=$(kubectl get pcidevice $n -o jsonpath='{.status.address}')
     kubectl apply -f - <<EOF
   apiVersion: devices.harvesterhci.io/v1beta1
   kind: PCIDeviceClaim
   metadata:
     name: $n
     ownerReferences:
       - {apiVersion: devices.harvesterhci.io/v1beta1, kind: PCIDevice, name: $n, uid: $uid}
   spec: {address: "$addr", nodeName: harvester, userName: admin}
   EOF
   done
   ```

   The first bind attempt may log `device or resource busy`; the controller
   retries and gets there within a minute or two.
4. **Read the resource name** the VM has to ask for:

   ```bash
   kubectl get pcidevices -o custom-columns=NAME:.metadata.name,RESOURCE:.status.resourceName,ADDR:.status.address,DRIVER:.status.kernelDriverInUse | grep -E "0000:0[12]:00"
   kubectl get pcideviceclaims -o custom-columns=NAME:.metadata.name,ENABLED:.status.passthroughEnabled
   kubectl get node harvester -o json | jq '.status.allocatable | with_entries(select(.key|test("nvidia|sandisk")))'
   ```

   Verified 2026-10-26: the VGA function advertises **`nvidia.com/2d04`**.
   The host's pci.ids does not know the RTX 5060 Ti yet, so the controller
   falls back to the device ID instead of a `GB206_…` name. That is the XR's
   `deviceName`; an unknown name leaves the VMI `Pending` (unschedulable).

## 2. Crossplane: roll virtual-machine v0.1.16

After crossplane-configurations#550 is merged and both packages are pushed
(`BUMP=current task push` on `main`, harvester-vm first).

This PR raises the pin in
[`configuration-virtual-machine.yaml`](../../clusters/crossplane-mgmt/platform/virtual-machine/configuration-virtual-machine.yaml)
to v0.1.16. The package manager does **not** raise the already-installed
`harvester-vm` on its own, so patch it in place, then check for Lock duplicates.
The comment in that file and crossplane-configurations' `CLAUDE.md` have the
background.

```bash
export KUBECONFIG=~/.kube/crossplane-mgmt
kubectl patch configuration.pkg stuttgart-things-crossplane-configurations-harvester-vm --type=merge \
  -p '{"spec":{"package":"ghcr.io/stuttgart-things/crossplane-configurations/harvester-vm:v0.1.14"}}'
sleep 30
kubectl get configuration.pkg
kubectl get lock lock -o json | jq -r '.packages[].source' | sort | uniq -d    # must be empty
kubectl get xrd harvestervms.resources.stuttgart-things.com -o json | jq '.spec.versions[0].schema.openAPIV3Schema.properties.spec.properties.vm.properties | has("hostDevices")'   # true
```

## 3. The VM

The XR is under `clusters/crossplane-mgmt/xrs/infra/ollama-gpu/`. Argo CD
(`showcase-crossplane-xrs`, recurse + prune) applies it as soon as it is on
`main`. The base OS comes from the AnsibleRun (`sthings.baseos.setup`), as for
every `ansible: true` VM.

```bash
export KUBECONFIG=~/.kube/crossplane-mgmt
kubectl -n default get xvirtualmachine ollama-gpu -o jsonpath='{.status.share.ip}{"\n"}'
crossplane resource trace -n default xvirtualmachine ollama-gpu

# on Harvester: the VMI got the device
KUBECONFIG=~/.kube/harvester kubectl -n vms get vmi ollama-gpu -o jsonpath='{.spec.domain.devices.hostDevices}{"\n"}'

# in the guest
ssh sthings@<ip> 'lspci -nn -d 10de:'
```

Put the IP into [`inventory.ini`](./inventory.ini), and into the system
inventory once it is final (a static DHCP lease on the DD-WRT is the simplest
way to keep it).

`memory.maxGuest` (4× guest, from harvester-vm) together with the VFIO device
works: verified 2026-10-26, the VMI runs with `maxGuest: 32Gi` and the guest
sees `GB206 [GeForce RTX 5060 Ti] [10de:2d04]`.

**Check the VMI, not just the VM.** On 2026-10-26 Argo CD applied the XR in
the same sync that raised `virtual-machine` to v0.1.16, so the first VM
generation came without `hostDevices`; the second added it and the VM sat on
`RestartRequired` with a GPU-less VMI. `spec.runStrategy` is `RerunOnFailure`,
so deleting the VMI *stops* the VM; start it through the subresource instead
(the run strategy belongs to Crossplane):

```bash
export KUBECONFIG=~/.kube/harvester
kubectl -n vms get vm ollama-gpu -o json | jq -c '[.status.conditions[]|select(.type=="RestartRequired")]'
kubectl -n vms get vmi ollama-gpu -o jsonpath='{.spec.domain.devices.hostDevices}{"\n"}'   # must not be empty
virtctl -n vms restart ollama-gpu    # or, without virtctl, stop + start:
echo '{}' > /tmp/empty.json
kubectl replace --raw /apis/subresources.kubevirt.io/v1/namespaces/vms/virtualmachines/ollama-gpu/stop  -f /tmp/empty.json
kubectl replace --raw /apis/subresources.kubevirt.io/v1/namespaces/vms/virtualmachines/ollama-gpu/start -f /tmp/empty.json
```

The restart also moved the DHCP lease (192.168.10.133 → .147). MAC
`c6:a7:6d:4b:78:1a` wants a static lease on the DD-WRT before Backstage points
at the IP.

## 4. Ollama, through Dagger

```bash
cd hosts/ollama-gpu
export SSH_USER=sthings SSH_PASSWORD='…'     # the golden image's credentials (ansible-credentials)

dagger -m github.com/stuttgart-things/dagger/ansible@v1.0.0 call execute \
  --src . \
  --requirements requirements.yml \
  --inventory inventory.ini \
  --playbooks sthings.container.ollama_gpu \
  --ssh-user env://SSH_USER \
  --ssh-password env://SSH_PASSWORD \
  --parameters "run_id=$(date +%s%N)" \
  --progress plain
```

The first run installs the driver, **reboots the VM** and pulls ~10 GB of
models. Give it 15–20 minutes. Success is the last assert of the play:

```
Ollama 0.40.10 on 0.0.0.0:11434 -- chat "ok", embedding dims 1024; NAME ... PROCESSOR 100% GPU ...
```

| Parameter | |
|---|---|
| `run_id` | **must change on every call**. Dagger caches the `ansible-playbook` step, so without it a second call replays the first result and never reaches the VM |
| `ollama_models` | e.g. `'{"ollama_models": ["qwen3:14b", "bge-m3"]}'`. Chat model first, embedding model last |
| `ollama_version` | Ollama release (default `0.40.10`) |
| `nvidia_driver_version` | Ubuntu driver branch (default `580`, ≥ 570 for the RTX 50xx) |
| `ollama_context_length` | default 16384. Too small and the RAG prompts are cut off silently |

## 5. Smoke test

```bash
IP=<vm-ip>
curl -s http://$IP:11434/v1/models | jq -r '.data[].id'
curl -s http://$IP:11434/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"gemma3:12b","messages":[{"role":"user","content":"Was ist Harvester? Ein Satz."}]}' | jq -r '.choices[0].message.content'
curl -s http://$IP:11434/v1/embeddings -H 'Content-Type: application/json' \
  -d '{"model":"bge-m3","input":"stuttgart-things"}' | jq '.data[0].embedding | length'   # 1024
ssh sthings@$IP 'nvidia-smi; ollama ps'
```

## 6. Switch Backstage over

A separate PR against
[`clusters/platform/apps/backstage.yaml`](../../clusters/platform/apps/backstage.yaml),
under `postBuild.substitute`:

```yaml
BACKSTAGE_LLM_BASE_URL: http://<vm-ip>:11434/v1
BACKSTAGE_LLM_MODEL: gemma3:12b
BACKSTAGE_LLM_EMBEDDINGS_MODEL: bge-m3
```

`BACKSTAGE_LLM_API_KEY` in `backstage-secrets-subst` stays as it is. Ollama
ignores the key, but the plugin needs a non-empty one.

The embedding model changes the vector size, so **empty the embeddings and
re-index**:

```bash
export KUBECONFIG=~/.kube/platform
kubectl -n backstage exec -it rag-postgres-1 -- psql -d backstage_rag -c '\dt'     # find the embeddings table
kubectl -n backstage exec -it rag-postgres-1 -- psql -d backstage_rag -c 'TRUNCATE <table>;'
kubectl -n backstage rollout restart deploy/backstage-deployment
# then the two index calls from flux apps/backstage/README.md, "RAG-AI" step 5
```

With no rate limit any more, `embeddings.concurrencyLimit` (2 today, set for
the free models' 20 requests/minute) can go up later. That is a change in
flux `apps/backstage/pre-release.yaml`.

## 7. Chat on Ternary Bonsai 2.5 27B (llama-server)

[Ternary Bonsai 2.5 27B](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF)
is Qwen3.8-27B with ternary weights: ~6 GB on the GPU instead of ~17 GB at
4 bit, so a 27B chat model fits next to `bge-m3` on the 16 GB card. The files
load **only in PrismML's llama.cpp fork**, not in stock llama.cpp and not in
Ollama, so the chat model moves to a second service on the same VM and Ollama
keeps the embeddings. `bge-m3` stays, so **no re-index** this time.

| | Ollama `:11434` | llama-server `:8080` |
|---|---|---|
| Model | `bge-m3` (embeddings) | `bonsai-27b` (`*-PTQ1_0-mtp.gguf`, chat) |
| VRAM | ~1.2 GB | ~6.2 GB + KV (~2 GB at 32k) |

Needs ansible#1498 released and its version in [`requirements.yml`](./requirements.yml),
and the flux change that gives Backstage a separate embeddings URL
(`BACKSTAGE_LLM_EMBEDDINGS_BASE_URL`, [flux#1119](https://github.com/stuttgart-things/flux/pull/1119)),
released and pinned in [`git-repos.yaml`](../../clusters/platform/git-repos.yaml).
`backstage.yaml` already sets that variable to `:11434`.

**1. Free the VRAM.** `OLLAMA_KEEP_ALIVE=-1` keeps gemma3 loaded, and the play
does not remove models dropped from the list:

```bash
ssh sthings@<vm-ip> 'ollama stop gemma3:12b; ollama rm gemma3:12b; nvidia-smi'
```

**2. Ollama embeddings-only, then llama-server.** One model in `ollama_models`
skips the chat check. The Dagger module runs comma-separated playbooks in order
and passes `--parameters` as one `--extra-vars`, so JSON works:

```bash
cd hosts/ollama-gpu
export SSH_USER=sthings SSH_PASSWORD='…'

dagger -m github.com/stuttgart-things/dagger/ansible@v1.0.0 call execute \
  --src . \
  --requirements requirements.yml \
  --inventory inventory.ini \
  --playbooks sthings.container.ollama_gpu,sthings.container.llama_server_gpu \
  --ssh-user env://SSH_USER \
  --ssh-password env://SSH_PASSWORD \
  --parameters "{\"run_id\": \"$(date +%s%N)\", \"ollama_models\": [\"bge-m3\"]}" \
  --progress plain
```

The first llama-server run downloads the fork's CUDA release and ~6 GB of
model. Success is the last assert:

```
llama-server prism-b12220-41c86f7 on 0.0.0.0:8080 -- model bonsai-27b (...-PTQ1_0-mtp.gguf), chat "ok"; GPU: ...llama-server, ... MiB
```

| Parameter | |
|---|---|
| `llama_server_thinking` | default `false`: RAG-AI waits for the full answer, thinking costs seconds before the first token |
| `llama_server_model_suffix` | default `-PTQ1_0-mtp.gguf`; `-PQ2_0-mtp.gguf` is the larger band (~7.2 GB) |
| `llama_server_context` | default 32768 (20 chunks x 1000 chars fit easily) |
| `llama_server_release` / `llama_server_cuda` | fork release / CUDA build (12.8 for driver 580) |

**3. Smoke test**

```bash
IP=<vm-ip>
curl -s http://$IP:8080/v1/models | jq -r '.data[].id'     # bonsai-27b
curl -s http://$IP:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"bonsai-27b","messages":[{"role":"user","content":"Was ist Harvester? Ein Satz."}]}' | jq -r '.choices[0].message.content'
curl -s http://$IP:11434/v1/embeddings -H 'Content-Type: application/json' \
  -d '{"model":"bge-m3","input":"stuttgart-things"}' | jq '.data[0].embedding | length'   # 1024
ssh sthings@$IP 'nvidia-smi; ollama ps; systemctl status llama-server --no-pager'
```

**4. Backstage** ([`backstage.yaml`](../../clusters/platform/apps/backstage.yaml)):
`BACKSTAGE_LLM_BASE_URL` to `http://ollama-gpu.sthings.lab:8080/v1`,
`BACKSTAGE_LLM_MODEL` to `bonsai-27b`; embeddings stay on `:11434`. Only with
flux >= the release of flux#1119 pinned, otherwise the embeddings follow the
chat URL to a server without `bge-m3`.

**Back to gemma3:** set the Backstage chat URL/model back, `systemctl disable --now llama-server`
on the VM, run step 4 with the default `ollama_models`.

## Troubleshooting: Ask AI slow, LLM on the CPU

**Symptom:** Ask AI takes minutes; the Backstage log stops at
`Starting to prompt LLM.`; llama-server's `/slots` shows the task with
`n_prompt_tokens_processed` stuck; `/health` still says `ok`.

**Check:**

```bash
ssh sthings@192.168.10.147 'nvidia-smi; curl -s localhost:11434/api/ps'
```

`Failed to initialize NVML: Driver/library version mismatch` and `size_vram: 0`
mean the NVIDIA packages were updated under the loaded kernel module
(2026-12-09: unattended-upgrades, 580.178 -> 580.196). The services start
again with the new libraries, get no CUDA and run on the CPU without an error
(~7 tok/s instead of ~70).

**Fix without reboot** (Ask AI is gone for 1-2 min):

```bash
ssh sthings@192.168.10.147 'sudo systemctl stop llama-server ollama \
  && sudo rmmod nvidia_uvm nvidia_drm nvidia_modeset nvidia \
  && sudo modprobe nvidia && sudo modprobe nvidia_uvm \
  && sudo systemctl start ollama llama-server && sleep 20 && nvidia-smi'
```

Healthy: llama-server ~8.9 GB and Ollama ~0.8 GB in `nvidia-smi`. If a module
does not unload, reboot the VM.

**Prevention:** since `sthings-container-26.1209.1604` (ansible#1528) step 4
writes `/etc/apt/apt.conf.d/51nvidia-no-unattended-upgrades`, which keeps the
driver out of unattended-upgrades. Only a run of the playbook puts it on the VM
(`--tags driver` is enough; no reboot when the driver is already installed).
Driver updates are then a planned step: `sudo apt upgrade` by hand, then the
module reload above or a reboot.
