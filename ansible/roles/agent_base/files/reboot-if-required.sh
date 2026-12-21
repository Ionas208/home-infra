#!/bin/bash
# Reboot the agent VM after unattended upgrades when a reboot is required,
# unless the weekly agent run is currently active.
set -euo pipefail

[[ -e /var/run/reboot-required ]] || exit 0

if systemctl is-active --quiet agent-weekly.service; then
  logger -t agent-reboot "weekly agent run active; deferring reboot"
  exit 0
fi

logger -t agent-reboot "rebooting for required package updates"
systemctl reboot
