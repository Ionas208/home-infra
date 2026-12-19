variable "name" {
  description = "VM name, also used as the guest hostname."
  type        = string
}

variable "description" {
  description = "Short VM description prefix."
  type        = string
}

variable "vm_id" {
  description = "Proxmox VM ID."
  type        = number
}

variable "ip" {
  description = "Static LAN address configured through cloud-init."
  type        = string
}

variable "gateway" {
  description = "Default IPv4 gateway."
  type        = string
}

variable "dns_servers" {
  description = "DNS resolvers for the guest."
  type        = list(string)
}

variable "cores" {
  description = "Number of vCPU cores."
  type        = number
}

variable "memory" {
  description = "Dedicated memory in MiB."
  type        = number
}

variable "cpu_units" {
  description = "Proxmox CPU weight (default is 1024)."
  type        = number
}

variable "disk_size" {
  description = "Boot disk size in GiB."
  type        = number
}

variable "ssh_username" {
  description = "Cloud-init user created in the guest."
  type        = string
}

variable "ssh_public_keys" {
  description = "SSH public keys authorized for the cloud-init user."
  type        = list(string)
}

variable "node_name" {
  description = "Proxmox node that hosts the VM."
  type        = string
}

variable "datastore_id" {
  description = "Proxmox storage for the VM disk and cloud-init drive."
  type        = string
}

variable "image_datastore_id" {
  description = "Proxmox storage for the downloaded cloud image (needs import content)."
  type        = string
}

variable "image_url" {
  description = "Pinned cloud image URL."
  type        = string
}

variable "image_file_name" {
  description = "File name stored in the image datastore."
  type        = string
}

variable "image_checksum" {
  description = "Expected checksum of the cloud image."
  type        = string
}

variable "image_checksum_algorithm" {
  description = "Checksum algorithm for the cloud image."
  type        = string
}

variable "bridge" {
  description = "Proxmox bridge for the VM NIC."
  type        = string
}
