output "vms" {
  description = "Provisioned VMs with their planned addresses."

  value = merge(
    {
      for name, vm in module.vm : name => {
        vm_id = vm.vm_id
        ip    = var.vms[name].ip
        role  = var.vms[name].role
      }
    },
    {
      agent = {
        vm_id = module.agent.vm_id
        ip    = var.agent.ip
        role  = "agent"
      }
    }
  )
}
