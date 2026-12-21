SHELL := /usr/bin/env bash

TOFU_DIR := tofu/envs/proxmox
TOFU     := tofu -chdir=$(TOFU_DIR)
KUBECONFIG ?= $(HOME)/.kube/config

.PHONY: help init fmt validate plan apply output secrets kubeconfig bootstrap workers \
	agent-recreate agent-ansible agent-seed

help:
	@echo "init       - download providers and write the lock file"
	@echo "fmt        - format all OpenTofu files"
	@echo "validate   - init without backend and validate"
	@echo "plan       - show pending changes"
	@echo "apply      - apply pending changes"
	@echo "output     - show environment outputs"
	@echo "secrets    - generate Talos secrets/configs (WORKERS='...' for workers)"
	@echo "kubeconfig - write kubeconfig to KUBECONFIG (default ~/.kube/config)"
	@echo "bootstrap  - apply control-plane config (needs MAINTENANCE_IP=<DHCP lease>)"
	@echo "workers    - join optional worker VMs (needs WORKER1/2_MAINTENANCE_IP)"
	@echo "agent-recreate - replace agent VM 102 with a fresh Debian VM"
	@echo "agent-seed     - seed/rotate agent secrets in Bitwarden (run after Argo sync)"
	@echo "agent-ansible  - configure the agent VM from this workstation"

init:
	$(TOFU) init

fmt:
	tofu fmt -recursive tofu

validate:
	$(TOFU) init -backend=false -input=false
	$(TOFU) validate

plan:
	$(TOFU) plan

apply:
	$(TOFU) apply

output:
	$(TOFU) output

secrets:
	./talos/generate.sh

kubeconfig:
	KUBECONFIG="$(KUBECONFIG)" ./bootstrap/04-kubeconfig.sh

bootstrap:
	@test -n "$(MAINTENANCE_IP)" || { \
		echo "set MAINTENANCE_IP to the Talos maintenance-mode DHCP lease" >&2; \
		echo "e.g. make bootstrap MAINTENANCE_IP=192.168.178.90" >&2; \
		exit 1; \
	}
	MAINTENANCE_IP="$(MAINTENANCE_IP)" KUBECONFIG="$(KUBECONFIG)" ./bootstrap/02-talos.sh

workers:
	./bootstrap/03-workers.sh

agent-recreate:
	$(TOFU) apply -replace=module.agent.proxmox_virtual_environment_vm.this

agent-ansible:
	cd ansible && ansible-playbook -i inventory/prod.yml playbooks/agent.yml

agent-seed:
	./scripts/seed-agent-secrets.sh
