# Inventory

> Status: single-node Phase 1. The new host is installed; the old host is retired.

## Proxmox host (current)

| Item | Value |
|---|---|
| CPU | Intel Core i5-9400T, 6C/6T, 35 W |
| RAM | 16 GB |
| OS disk | 256 GB NVMe SSD (`nvme0n1`, 238.5 GiB) |
| VM storage | `local-lvm` LVM-thin, 140.9 GiB; ~120 GiB provisioned |
| ISO storage | `local` directory on `pve-root`, ~60 GiB free |
| GPU | integrated (console only) |
| Bulk storage | QNAP over NFS (`k8s`, `k8s-backups`) |
| Hypervisor | Proxmox VE 9.2.2 (kernel 7.0.2-6-pve) |
| Hostname | `proxmox.fujitsu` |
| NIC / bridge | `nic0` / `vmbr0` |
| Address | `192.168.178.249` |
| Purpose | single-node lab; control plane and all workloads |

## Retired host

| Item | Value |
|---|---|
| CPU | Intel Xeon E3-1231v3, 4C/8T |
| RAM | 24 GB DDR3 |
| OS disk | 256 GB SATA SSD |
| GPU | passive GT 710 (console only) |
| Status | powered off; kept for extra capacity |
| Note | it used `.249`; change its address before powering it on again |

Do not run both hosts on `.249` at the same time.

## QNAP

| Item | Value |
|---|---|
| Model | TS-433-4G |
| CPU | ARM Cortex-A55, 4-core, 2.0 GHz |
| RAM | 4 GB, non-expandable |
| Firmware | QTS 5.2.9.3410 |
| Bays | 4 |
| Disks | 4x Seagate IronWolf ST4000VN006, 4 TB |
| RAID | RAID 5 |
| Usable | ~10.9 TiB before snapshots/QTS overhead |
| Network | 1x 2.5GbE, 1x 1GbE |
| Address | `192.168.178.254` |
| Status | configured: NFSv4.1 exports, thick volumes |
| Snapshots | enabled on the `k8s` volume only |
| UPS | none |

Keep the TS-433 as a pure NAS. Do not run Container Station or VMs on it.

## VMs

The single-node layout provisions one Talos VM and one independent Debian VM
for the opencode agent. The worker rows are not provisioned; `.240` is reserved
for the retired host's control plane and `.241`/`.242` for its workers. The new
control plane uses `.239`, below the MetalLB pool (`.243`-`.248`); the agent
uses `.250`, above the pool and below the QNAP at `.254`.

| Name | Role | vCPU | RAM | Disk | Address | OS |
|---|---|---|---|---|---|---|
| `talos-cp-1` | control plane + workloads | 6 | 9 GB | 100 GB | `192.168.178.239` | Talos v1.14.4 |
| `agent` | opencode agent | 2 | 3 GB | 20 GB | `192.168.178.250` | Debian 13 |
| `talos-worker-1` | optional future worker | 2 | 6 GB | 40 GB | `192.168.178.241` | Talos v1.14.4 |
| `talos-worker-2` | optional future worker | 2 | 6 GB | 40 GB | `192.168.178.242` | Talos v1.14.4 |

The Talos nodes boot an Image Factory build, not the upstream release ISO. The
schematic in `talos/schematic.yaml` adds `siderolabs/nfs-utils` for the NFS
StorageClass; `talos/generate.sh` pins the matching installer image, and
[`proxmox-host.md`](proxmox-host.md) §4 records the schematic ID and ISO name.

The agent runs Debian 13 "trixie" genericcloud (pinned build
`20261217-2695`), with 3 GiB RAM and half the default CPU weight so Talos/etcd
win CPU contention. Its 20 GiB disk is thin-provisioned; the Talos VM keeps its
100 GiB disk. The agent is separate from Kubernetes so it can still operate on
the cluster during an app-level incident.

Provisioned totals: 8 vCPU (8 vCPU on 6 host threads, 1.33x overcommit), 12 GB
RAM, 120 GB disk. That leaves ~3.4 GiB of the host's 15.4 GiB usable RAM for
Proxmox, LVM metadata, and headroom. `local-lvm` has ~20.9 GiB (~15%) of
unprovisioned thin-pool headroom. Guest RAM is a ceiling; it is allocated on
demand, not reserved up front.

The control-plane VM uses one etcd member. Quorum is 1/1, so there is no split
brain, but the host is a single point of failure. etcd snapshots and Proxmox VM
backups run from this host to the QNAP; see
[`proxmox-host.md`](proxmox-host.md) §7. There is no UPS, so a power loss shuts
the VM down uncleanly.

## QNAP shares

| Volume | Share | Size | Purpose |
|---|---|---|---|
| `k8s` | `/k8s` | 256 GB thick, ~20% snapshot reserve | dynamic PVCs, shared data |
| `k8s-backups` | `/k8s-backups` | 512 GB thick, no snapshots | Proxmox, etcd, restic, Postgres dumps |

Media and ISOs are not created yet; add them as further volumes when needed.
Leave 10-20% of the pool free for snapshots and growth.

## Domain

- Public: `jonasseidl.com`
- Internal: `home.jonasseidl.com`
- Public DNS: explicit Cloudflare records, no wildcard
- Internal DNS: `lan-dns` CoreDNS in Kubernetes
- Internal TLS: Let's Encrypt wildcard via Cloudflare DNS-01

## Versions to pin

- Proxmox VE
- Talos
- Kubernetes
- Argo CD chart
- Traefik chart
- cert-manager chart
- External Secrets Operator chart
- MetalLB chart
- Tailscale operator chart
- csi-driver-nfs chart
- local-path-provisioner chart
- metrics-server chart
- cloudflared image
- app images
