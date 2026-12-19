resource "proxmox_download_file" "image" {
  node_name    = var.node_name
  datastore_id = var.image_datastore_id
  content_type = "import"

  url                = var.image_url
  file_name          = var.image_file_name
  checksum           = var.image_checksum
  checksum_algorithm = var.image_checksum_algorithm

  # The image is pinned to an immutable upstream build.
  overwrite = false
}

resource "proxmox_virtual_environment_vm" "this" {
  name        = var.name
  description = "${var.description} ${var.ip} - managed by OpenTofu"
  tags        = ["agent", "debian", "managed-by-opentofu"]
  node_name   = var.node_name
  vm_id       = var.vm_id

  machine         = "q35"
  bios            = "seabios"
  scsi_hardware   = "virtio-scsi-single"
  on_boot         = true
  started         = true
  reboot          = false
  stop_on_destroy = true

  cpu {
    cores = var.cores
    type  = "host"
    # Half the default CPU weight (1024) so Talos/etcd win CPU contention.
    units = var.cpu_units
  }

  memory {
    dedicated = var.memory
  }

  disk {
    datastore_id = var.datastore_id
    import_from  = proxmox_download_file.image.id
    interface    = "scsi0"
    size         = var.disk_size
    iothread     = true
    discard      = "on"
  }

  agent {
    enabled = true
    trim    = true

    # Do not block apply if the guest agent is still starting.
    wait_for_ip {
      disabled = true
    }
  }

  initialization {
    datastore_id = var.datastore_id
    interface    = "ide2"

    ip_config {
      ipv4 {
        address = "${var.ip}/24"
        gateway = var.gateway
      }
    }

    dns {
      servers = var.dns_servers
    }

    user_account {
      username = var.ssh_username
      keys     = var.ssh_public_keys
    }
  }

  network_device {
    bridge = var.bridge
    model  = "virtio"
  }

  operating_system {
    type = "l26"
  }

  boot_order = ["scsi0"]

  lifecycle {
    ignore_changes = [
      # Proxmox rewrites the imported disk's file_id.
      disk[0].file_id,
    ]
  }
}
