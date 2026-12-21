# Bootstrap

> Status: single-node runbook. One Proxmox host, one Talos VM, and one Debian
> VM for the opencode agent. The host setup is covered in
> [`proxmox-host.md`](proxmox-host.md); this document starts after the API
> token and Talos ISO exist.

End-to-end day-0 sequence. This repository creates the host and the Talos cluster;
Argo CD then reconciles `home-gitops`.

## 0. Prerequisites

- Proxmox VE 9.2.2 installed and running; see [`proxmox-host.md`](proxmox-host.md)
- `tofu@pve!tofu` API token with the `TofuProvisioner` role (including
  `Datastore.AllocateTemplate` and `Sys.Modify` for cloud image downloads),
  exported as `PROXMOX_VE_API_TOKEN`
- Talos Image Factory ISO present in Proxmox `local` ISO storage
  (`talos-v1.14.8-nfs-amd64.iso`; see [`proxmox-host.md`](proxmox-host.md) §4)
- QNAP at `192.168.178.254` with the `k8s` and `k8s-backups` NFS exports (see
  [`proxmox-host.md`](proxmox-host.md) §7; needed for backups and the Kubernetes
  NFS storage class)
- Cloudflare zone for `jonasseidl.com`
- Bitwarden Secrets Manager machine-account token
- `talosctl`, `kubectl`, `helm`, `tofu`, `ansible` installed locally
- `home-gitops` checked out next to this repository

## 1. Proxmox host

The host is already installed: Proxmox VE 9.2.2, node `proxmox`, FQDN
`proxmox.fujitsu`, NIC `nic0`, bridge `vmbr0`, IP `192.168.178.249`. Follow
[`proxmox-host.md`](proxmox-host.md) for the remaining host work:

1. Storage is confirmed: `local-lvm` LVM-thin (140.9 GiB) and `local`
   directory (~60 GiB free). Enable `import` content on `local` for cloud
   images: `pvesm set local --content iso,vztmpl,backup,import`.
2. Switch to the no-subscription repository and run a full upgrade.
3. Download the Talos ISO on the host with `curl`; see
   [`proxmox-host.md`](proxmox-host.md) section 4.
4. Create the `TofuProvisioner` role, `tofu@pve` user, and `tofu@pve!tofu`
   token, then export:
   ```bash
   export PROXMOX_VE_API_TOKEN='tofu@pve!tofu=<secret>'
   ```
   Existing hosts: update the role in place with the command in
   [`proxmox-host.md`](proxmox-host.md) §5 so it has
   `Datastore.AllocateTemplate`, `Sys.Modify`, and `VM.Config.Cloudinit`.

## 2. VMs with OpenTofu

```bash
cd tofu/envs/proxmox
tofu init
tofu plan
tofu apply
```

`terraform.tfvars` is committed and holds the VM inventory. Layout: one Talos
VM running the control plane and all workloads, plus one independent Debian VM
for the opencode agent.

Expected VMs:

| Name | Role | vCPU | RAM | Disk | Address | OS |
|---|---|---|---|---|---|---|
| `talos-cp-1` | control plane + workloads | 6 | 9 GB | 100 GB | `192.168.178.239` | Talos v1.14.8 |
| `agent` | opencode agent | 2 | 3 GB | 20 GB | `192.168.178.250` | Debian 13 |

On a fresh state, `tofu plan` shows the Debian image download, the agent VM
create, and the Talos VM create. If it shows the retired three-node cluster, the
local state still belongs to the old host. Archive it first:

```bash
cd tofu/envs/proxmox
mkdir -p state-archive
mv terraform.tfstate terraform.tfstate.backup state-archive/ 2>/dev/null || true
```

The Talos VM boots the Talos ISO. OpenTofu only creates its shell; Talos
configuration is applied with `talosctl`. The agent VM imports the pinned
Debian 13 genericcloud image and gets its user, SSH key, IP, and gateway from
Proxmox cloud-init.

### Existing host: add the agent and trim Talos RAM

On the running host, `tofu plan` should show:

- an in-place update of `talos-cp-1` memory to 9216 MiB (9 GiB)
- an in-place update of `agent` memory to 3072 MiB (3 GiB), if it already exists
- the Debian cloud image download to `local` and `agent` VM create on first run

Run `tofu apply` in a maintenance window, then reboot `talos-cp-1` so the guest
actually shrinks to 9 GiB (`qm reboot 101` on the Proxmox host or the reboot
button in the UI). If Proxmox rejects the live memory reduction, shut the VM
down first with `qm shutdown 101` and apply again; OpenTofu starts it back up
with the new memory size. Reboot `agent` too if its guest memory does not grow
to 3 GiB on its own. The agent VM does not depend on Talos being up.

### Agent VM setup

The Debian genericcloud image uses cloud-init. After first boot:

```bash
ssh debian@192.168.178.250
```

Install the tools the agent needs. Pin kubectl to the cluster minor version
(currently v1.37):

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl git jq qemu-guest-agent gnupg
sudo install -d -m 0755 /etc/apt/keyrings

curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key \
  | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /' \
  | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update
sudo apt-get install -y kubectl

curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
curl -fsSL https://opencode.ai/install | bash
```

Add talosctl or other tools as needed. Copy the kubeconfig to the VM out of
band:

```bash
ssh debian@192.168.178.250 'mkdir -p ~/.kube && chmod 700 ~/.kube'
scp ~/.kube/config debian@192.168.178.250:~/.kube/config
ssh debian@192.168.178.250 'chmod 600 ~/.kube/config && kubectl get nodes'
```

The kubeconfig is a credential and must never enter Git, Terraform, or
cloud-init. It points directly at `192.168.178.239:6443`, so the agent can
reach the Kubernetes API without depending on Argo CD or in-cluster services.
Auth for opencode is separate; run `opencode` interactively on the VM to log in
or configure a provider.

If `qemu-guest-agent` was not already running after installing the package,
start it and make sure it comes back on boot:

```bash
sudo systemctl start qemu-guest-agent
sudo ln -sf /usr/lib/systemd/system/qemu-guest-agent.service \
  /etc/systemd/system/multi-user.target.wants/qemu-guest-agent.service
```

## 3. Talos configuration

From the repository root:

```bash
make secrets
```

Defaults: cluster `home`, control-plane endpoint `https://192.168.178.239:6443`.
Override with `CLUSTER_NAME` or `CP_IP` if needed. No worker configs are
generated by default; use
`WORKERS="talos-worker-1 talos-worker-2" make secrets` only when you add those
nodes back.

This creates:

```text
talos/secrets/secrets.yaml        # gitignored; back this up
talos/generated/talos-cp-1.yaml   # machine config
talos/generated/talosconfig       # client credentials
```

Talos 1.14 emits a multi-document machine config. Fields that moved into their own
documents (`HostnameConfig`, `ResolverConfig`, `UnattendedInstallConfig`,
`KubeNodeConfig`) must be patched in those documents; duplicating them in the
legacy document is rejected at apply time. The specific conflicts and their
workarounds are commented in `talos/patches/`.

Back up `talos/secrets/secrets.yaml` to BSM and the offline recovery kit. Never commit it.

## 4. Bootstrap the cluster

OpenTofu only creates the VM shell; the `ip` value in `terraform.tfvars` is
documentation only. On first boot the Talos ISO runs in **maintenance mode** and
uses **DHCP**, so the VM answers on a lease, not on its final static address.
Find that lease, then pass it:

```bash
make bootstrap MAINTENANCE_IP=<DHCP_LEASE>   # e.g. 192.168.178.90
```

`MAINTENANCE_IP` is required; the Makefile refuses to run without it because the
VM is still on DHCP. After `apply-config` installs Talos to disk and reboots,
the node comes back on the static `.239` address.

The script:

1. applies the control-plane config (installs to `/dev/sda`, then reboots)
2. waits for the node on `CP_IP`
3. retries the etcd bootstrap until etcd is ready (up to 5 minutes)
4. writes kubeconfig to `$KUBECONFIG` (default `~/.kube/config`) and selects
   the context `home`
5. waits for `kubectl get nodes`

To write or refresh only the kubeconfig, without re-running the bootstrap:

```bash
make kubeconfig
# or a different file:
KUBECONFIG=/path/to/config make kubeconfig
```

Verify:

```bash
kubectl get nodes -o wide
```

### Workers (optional, later)

The single-node layout has no workers. If you add the retired host's VMs back:

1. Add matching entries to `vms` in `terraform.tfvars` and apply.
2. Generate their configs with
   `WORKERS="talos-worker-1 talos-worker-2" make secrets`.
3. Each worker starts in maintenance mode on DHCP. Pass both leases:

```bash
export WORKER1_MAINTENANCE_IP=<lease>
export WORKER2_MAINTENANCE_IP=<lease>
make workers
```

The script applies each worker config, waits for its static address, and waits for
the node to become `Ready`. Do not add a second control plane to this host; see
the quorum note in the [README](../README.md).

## 5. Argo CD

From `home-gitops`:

```bash
./bootstrap/argocd/install.sh
```

The script installs the pinned `argo-cd` chart and applies the root Application.
Follow `home-gitops/docs/runbooks/bootstrap.md` for:

- pinning chart versions
- the BSM bootstrap Secret
- DNS cutover
- certificate verification
- public ingress verification

## 6. Storage

The QNAP is configured; [`proxmox-host.md`](proxmox-host.md) §7 records the
exports and the backup jobs.

| Share | Export | Allowed client |
|---|---|---|
| `k8s` | `192.168.178.254:/k8s` | `192.168.178.239` |
| `k8s-backups` | `192.168.178.254:/k8s-backups` | `192.168.178.249`, `192.168.178.239` |

Both use NFSv4.1 with no root squash.

Cluster side, both managed by Argo (`clusters/home/platform/local-path.yaml` and
`clusters/home/platform/csi-driver-nfs.yaml`):

| StorageClass | Default | Backing | Reclaim |
|---|---|---|---|
| `local-path` | yes | node disk, `/var/local-path-provisioner` | Delete |
| `nfs-qnap` | no | `192.168.178.254:/k8s`, NFSv4.1 | Retain |
| `nfs-qnap-backups` | no | `192.168.178.254:/k8s-backups/postgres`, NFSv4.1 (static PV `pg-backups`) | Retain |

`local-path` stays the default on purpose: making NFS the default would tie
every pod to the NAS and hang mounts whenever it is unreachable.

```bash
kubectl get storageclass
kubectl -n local-path-storage get pods
kubectl -n csi-nfs get pods -l app=csi-nfs-node
```

A test PVC on `nfs-qnap` kept its data across pod deletion. Because that class
uses `Retain`, deleting a PVC leaves the PV and its directory on the NAS; delete
the PV deliberately once the data is no longer needed.

The node already runs the `siderolabs/nfs-utils` extension (`talosctl get
extensions`). If it ever loses it, `csi-driver-nfs` fails at mount time; rebuild
from the Image Factory ISO described in [`proxmox-host.md`](proxmox-host.md) §4.

Do not make `nfs-qnap` the default StorageClass. Prometheus and Loki stay on
`local-path`: NFS is not supported for the Prometheus TSDB or Loki's filesystem
store.

## 7. Backups

Host-side backups run from Proxmox to `qnap-backups`
(`192.168.178.254:/k8s-backups`); details are in
[`proxmox-host.md`](proxmox-host.md) §7.

Done:

- nightly `vzdump` of all VMs (101 `talos-cp-1`, 102 `agent`) at `04:00`,
  snapshot mode, zstd, 2 daily / 1 monthly
- etcd snapshot at `02:30`, newest 30 kept

Remaining:

1. Restore test: `qmrestore` to a scratch VM ID, and an etcd snapshot restore.
2. HBS 3 offsite copy to Backblaze B2 or Cloudflare R2, with client-side
   encryption.
3. PVC backups (restic or K8up) once `nfs-qnap` is in place.
4. Postgres logical dumps: cluster CronJob `postgres/pg-backup` writes daily
   `pg_dump -Fc` files to `/k8s-backups/postgres/<app>/` (14-day retention).

## 8. Adding capacity later

The old host is retired but intact. When you need more capacity:

1. Change its management IP so it no longer uses `192.168.178.249`.
2. Power it on and either:
   - add its VMs back as **workers** (re-image them; do not try to move a
     control-plane role in place), or
   - keep it as a separate lab host.
3. Restore workloads from Git and persistent data from the QNAP.

Do not create a two-node Proxmox cluster and do not run a two-member etcd. Both
need an odd number of members for fault tolerance: one node is fine, three is
HA, two is strictly worse than one.
