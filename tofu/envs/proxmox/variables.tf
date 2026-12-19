variable "proxmox_endpoint" {
  description = "Proxmox VE API endpoint."
  type        = string
}

variable "proxmox_insecure" {
  description = "Skip TLS verification for the self-signed Proxmox certificate."
  type        = bool
}

variable "node_name" {
  description = "Proxmox node that hosts the VMs."
  type        = string
}

variable "datastore_id" {
  description = "Proxmox storage for VM boot disks."
  type        = string
}

variable "iso_file" {
  description = "Talos ISO volume ID on Proxmox."
  type        = string
}

variable "bridge" {
  description = "Proxmox bridge for VM NICs."
  type        = string
}

variable "vms" {
  description = "Talos VMs to create, keyed by hostname."

  type = map(object({
    vm_id     = number
    ip        = string
    cores     = number
    memory    = number
    disk_size = number
    role      = string
  }))

  validation {
    condition     = alltrue([for vm in values(var.vms) : contains(["controlplane", "worker"], vm.role)])
    error_message = "Each VM role must be either controlplane or worker."
  }
}

variable "debian_cloud_image" {
  description = "Pinned Debian genericcloud image used by the agent VM."

  type = object({
    datastore_id       = string
    url                = string
    file_name          = string
    checksum           = string
    checksum_algorithm = string
  })
}

variable "agent" {
  description = "Standalone Debian VM used to run the opencode agent."

  type = object({
    vm_id           = number
    ip              = string
    gateway         = string
    dns_servers     = list(string)
    cores           = number
    memory          = number
    cpu_units       = number
    disk_size       = number
    ssh_username    = string
    ssh_public_keys = list(string)
  })

  validation {
    condition     = length(var.agent.ssh_public_keys) > 0
    error_message = "agent.ssh_public_keys must contain at least one public key."
  }
}
