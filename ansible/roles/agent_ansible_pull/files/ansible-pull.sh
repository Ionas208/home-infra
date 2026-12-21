#!/bin/bash
# Pull home-infra main and apply the agent playbook locally as root.
set -euo pipefail
export HOME=/root
REPO_DIR=/var/lib/agent-ansible/home-infra
export ANSIBLE_CONFIG="$REPO_DIR/ansible/ansible.cfg"
export ANSIBLE_ROLES_PATH="$REPO_DIR/ansible/roles"
exec /usr/bin/ansible-pull \
  -U https://github.com/Ionas208/home-infra.git \
  -C main \
  -d "$REPO_DIR" \
  -i ansible/inventory/local.yml \
  ansible/playbooks/agent.yml
