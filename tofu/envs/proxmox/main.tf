module "vm" {
  source   = "../../modules/proxmox-vm"
  for_each = var.vms

  name         = each.key
  vm_id        = each.value.vm_id
  role         = each.value.role
  ip           = each.value.ip
  cores        = each.value.cores
  memory       = each.value.memory
  disk_size    = each.value.disk_size
  node_name    = var.node_name
  datastore_id = var.datastore_id
  iso_file     = var.iso_file
  bridge       = var.bridge
}

module "agent" {
  source = "../../modules/proxmox-cloudinit-vm"

  name            = "agent"
  description     = "Debian 13 opencode agent"
  vm_id           = var.agent.vm_id
  ip              = var.agent.ip
  gateway         = var.agent.gateway
  dns_servers     = var.agent.dns_servers
  cores           = var.agent.cores
  memory          = var.agent.memory
  cpu_units       = var.agent.cpu_units
  disk_size       = var.agent.disk_size
  ssh_username    = var.agent.ssh_username
  ssh_public_keys = var.agent.ssh_public_keys

  node_name                = var.node_name
  datastore_id             = var.datastore_id
  bridge                   = var.bridge
  image_datastore_id       = var.debian_cloud_image.datastore_id
  image_url                = var.debian_cloud_image.url
  image_file_name          = var.debian_cloud_image.file_name
  image_checksum           = var.debian_cloud_image.checksum
  image_checksum_algorithm = var.debian_cloud_image.checksum_algorithm
}
