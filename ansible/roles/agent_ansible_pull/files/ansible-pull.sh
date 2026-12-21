#!/bin/bash
# Pull home-infra main and apply the agent playbook locally as root.
set -euo pipefail
export HOME=/root
exec /usr/bin/ansible-pull \
  -U https://github.com/Ionas208/home-infra.git \
  -C main \
  -d /var/lib/agent-ansible/home-infra \
  -i ansible/inventory/local.yml \
  ansible/playbooks/agent.yml
