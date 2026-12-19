# Non-secret environment configuration. This file is committed on purpose so
# the VM inventory is reviewable in Git.
#
# Never put credentials here. The Proxmox API token is supplied through
# PROXMOX_VE_API_TOKEN.
#
# Single-node layout: one Proxmox host, one Talos VM, and one Debian VM for the
# opencode agent. The `vms` map is still keyed by hostname, so adding a worker
# later only requires another entry with a fresh VM ID and IP.

proxmox_endpoint = "https://192.168.178.249:8006/"
proxmox_insecure = true

# Must match the node name shown in the Proxmox UI (the installer default is
# `pve`; this host is named `proxmox`).
node_name    = "proxmox"
datastore_id = "local-lvm"
iso_file     = "local:iso/talos-v1.14.4-nfs-amd64.iso"
bridge       = "vmbr0"

vms = {
  talos-cp-1 = {
    vm_id = 101
    # Outside the MetalLB pool (.243-.248); .240-.242 stay reserved for the
    # retired host's VMs.
    ip        = "192.168.178.239"
    cores     = 6    # i5-9400T has 6 threads; the control plane gets all of them.
    memory    = 9216 # 9 GiB guest; 3 GiB for the agent VM plus host headroom.
    disk_size = 100  # GiB on the 256 GB SSD.
    role      = "controlplane"
  }
}

# Debian 13 "trixie" genericcloud image, pinned to the 2026-12-17 build.
# The agent VM is independent from Talos so it can operate on Kubernetes
# during a cluster-level incident. SSH keys are public; no secrets belong here.
debian_cloud_image = {
  datastore_id       = "local" # must allow the `import` content type
  url                = "https://cloud.debian.org/images/cloud/trixie/20261217-2695/debian-13-genericcloud-amd64-20261217-2695.qcow2"
  file_name          = "debian-13-genericcloud-amd64-20261217-2695.qcow2"
  checksum           = "95353a3ba8480eb3560ccbb6cff82738d9d0fb066cc30fff9ce8d6978468f8cb82d5b935b8f150d3f481f33dba62be6b2236e7a79111e33569762269867a2e42"
  checksum_algorithm = "sha512"
}

agent = {
  vm_id        = 102
  ip           = "192.168.178.250" # static; outside MetalLB (.243-.248) and reserved .240-.242
  gateway      = "192.168.178.1"
  dns_servers  = ["192.168.178.1"]
  cores        = 2
  memory       = 3072 # 3 GiB
  cpu_units    = 512  # half the default weight; Talos/etcd take priority
  disk_size    = 20   # GiB; 100 + 20 of 140.9 GiB local-lvm
  ssh_username = "debian"
  ssh_public_keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIgaiBJvm+vZDlBsoGB/vhRRsr2+wgtsOVAh30KktqgP 10jonas101@gmail.com",
  ]
}
