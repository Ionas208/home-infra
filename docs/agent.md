# Agent VM

The `agent` VM (Proxmox VM 102, Debian 13, `192.168.178.250`) is a standalone
Ansible-managed machine that operates the home-lab cluster. It runs outside Talos
so it can still work when the cluster is unhealthy.

## What runs on it

- **OpenCode server** (`opencode.service`, loopback `127.0.0.1:4096`), published
  only to the tailnet via `tailscale serve` at
  `https://agent.tamandua-regulus.ts.net`. Use it from the desktop/terminal
  client or mobile; SSH over Tailscale remains the fallback. The weekly runner
  injects `MEMORY.md` and recent journal entries from the private
  `Ionas208/home-agent-memory` repo (cloned at
  `/home/agent/work/home-agent-memory`) as prior memory. The agent updates that
  repo in autonomous mode when there are durable facts to record. Operational
  instructions live as the `homelab-operator` OpenCode skill at
  `/etc/opencode/skills/homelab-operator/SKILL.md`.
- **Discord bridge** (`agent-discord-bridge.service`, loopback `127.0.0.1:4097`)
  — Discord bot that creates one thread per weekly run, posts reports, and
  forwards your thread replies to the linked OpenCode session.
- **Weekly runner** (`agent-weekly.timer`, Sunday 03:00 Europe/Berlin,
  `Persistent=true`) — creates the thread before any model call, preflights
  DeepSeek/OpenCode, runs one OpenCode session, and posts the report. Any
  pre-model failure is still posted into the thread by the runner.
- **`ansible-pull`** (`agent-ansible-pull.timer`, hourly) — applies
  `home-infra` `main` to the VM as root from the public repo.
- **Unattended-upgrades** for Debian security/stable updates and the Tailscale
  repo; reboots only when required, daily at 04:00, and skipped while the weekly
  run is active.
- Pinned tools from Ansible vars: OpenCode, `bws`, `kubectl`, `talosctl`,
  `argocd` (tracked by Renovate custom managers in `renovate.json`).

The VM has no Proxmox API token and no NAS credentials. Tailscale ACLs grant
`tag:agent` no outbound access to the cluster/LAN via tailnet.

## Secrets (Bitwarden Secrets Manager, project `home`)

Project ID: `0c92ea26-3d60-43a2-a4e4-b4ef00b583a3`.

| Key | Purpose |
|---|---|
| `BWS_ESO_AGENT_TOKEN` | Read-only machine-account token for the agent; only credential persisted on the VM (`/etc/agent/bws-token`, root `0600`, passed via systemd `LoadCredential`) |
| `AGENT_GITHUB_APP_PRIVATE_KEY` | Private key of GitHub App `Ionas208-Agent` (App ID `6328407`, installation `195661611`) |
| `DEEPSEEK_AGENT_API_KEY` | DeepSeek API key, mapped to `DEEPSEEK_API_KEY` in services |
| `DISCORD_BOT_SECRET` | Discord bot token, mapped to `DISCORD_BOT_TOKEN` |
| `OPENCODE_SERVER_PASSWORD` | Shared password for the OpenCode server API/remote clients (`opencode` basic-auth user); used by the runner/bridge too |
| `TAILSCALE_AGENT_KEY` | Reusable, non-ephemeral Tailscale auth key tagged `tag:agent` |
| `TALOS_CA`, `TALOS_AGENT_CRT`, `TALOS_AGENT_KEY` | Agent Talos client cert (10y) |
| `TALOS_ADMIN_CRT`, `TALOS_ADMIN_KEY` | Break-glass/local admin cert (10y) |
| `TALOS_SECRETS_BUNDLE` | Talos secrets bundle for recovery |
| `KUBECONFIG_AGENT` | Read-only ServiceAccount kubeconfig (direct LAN API server) |

Services start through `/opt/agent/bin/agent-with-secrets`, which fetches these
from Bitwarden, renders private files into the service's runtime directory, and
unsets `BWS_ACCESS_TOKEN` before exec. Interactive OpenCode sessions and the
weekly runner share the same config and model (`deepseek/deepseek-flash`).

The agent's local admin Talos access also comes from Bitwarden:

```bash
alias talosctl=/path/to/home-infra/scripts/talosctl-bw
```

`scripts/talosctl-bw` renders `TALOS_ADMIN_*` to a `0600` cache and falls back to
that cache, then `~/.talos/config`, then `talos/generated/talosconfig` when
Bitwarden is unreachable.

## One-time setup already performed outside the repos

- **GitHub App `Ionas208-Agent`** installed on `home-gitops` and `home-infra`:
  contents/pull requests/issues read-write; checks/actions/commit statuses
  read-only; metadata read-only.
- **Discord bot** in `#agent` (`1584584917755633674`), allowlisted user
  `388405386186850318`; Message Content Intent enabled; channel permissions:
  View Channel, Send Messages, Send Messages in Threads, Create Public Threads,
  Read Message History, Embed Links, Attach Files.
- **Tailscale**: `tag:agent` owned by `autogroup:admin`; grants allow only your
  login to `tag:agent` on tcp 22/443, in-cluster API proxy `tag:k8s:443`, and
  LAN CIDR via the connector; `tag:agent` has no outbound grants. MagicDNS and
  HTTPS Certificates enabled.

## Deploy / rebuild order

1. Commit and push `home-gitops` (agent ServiceAccount, read-only RBAC, token
   Secret, Argo Application). Let Argo sync `agent-access`.
2. Make sure the new Bitwarden CLI token is loaded (`source ~/.zshrc`) and run:

   ```bash
   make agent-seed
   ```

   This generates the two 10-year Talos certs, stores the break-glass admin
   config/secrets bundle, builds the read-only kubeconfig from the
   `agent/homelab-agent-token` Secret, and updates the Bitwarden keys above.
   The kubeconfig step requires Argo to have synced the `agent-access` app.
3. Recreate the VM to its initial state:

   ```bash
   make agent-recreate
   ```

   Wait for it to boot and for SSH on `192.168.178.250` to answer.
4. Configure it from the workstation:

   ```bash
   make agent-ansible
   ```

   It installs everything, joins Tailscale as `tag:agent`, installs pinned
   tools, clones the two repos into `/home/agent/work`, installs the OpenCode
   config/service, bridge, runner, timers, and `ansible-pull`.
   Re-run `make agent-ansible` to confirm idempotence (no changes on second run).
5. Verify:
   - Tailscale admin: `agent` has `tag:agent`, no routes/exit node, no key
     expiry; `ssh debian@agent.tamandua-regulus.ts.net` works.
   - OpenCode reachable from another device at
     `https://agent.tamandua-regulus.ts.net` (desktop app or terminal client).
   - On the VM: `bws run -- kubectl get nodes` is read-only;
     `scripts/talosctl-bw`/`talosctl` reads node info.
   - Trigger a test weekly run:
     `sudo systemctl start agent-weekly.service && journalctl -u agent-weekly -f`
     then reply in the new `#agent` thread and confirm the answer lands in the
     same session.
6. Keep `agent_autonomy_mode: "dry-run"` for two Sundays, review the reports,
   then set it to `"autonomous"` in `ansible/group_vars/agents.yml`, push, and
   let `ansible-pull` apply it (or re-run `make agent-ansible`).
7. Failure-path check: temporarily store an invalid DeepSeek key in Bitwarden,
   trigger the weekly service, confirm the runner still creates a thread and
   posts the failure via the bridge, then restore the key.

## Weekly behavior and guardrails

The agent's operating instructions live as the `homelab-operator` OpenCode skill
in `ansible/roles/agent_opencode/files/skills/homelab-operator/SKILL.md";
`INSTRUCTIONS.md` is only the bootstrap telling the agent to load it. Summary:

- Checks Renovate job/PR/Argo/rollout/image-digest outcomes, cluster health,
  firing alerts, backup freshness metrics, cert expiry, capacity, and agent
  reboot state.
- Patch/minor Talos and Kubernetes upgrades are autonomous only in
  `autonomous` mode after preflight gates (fresh backup/etcd snapshot, Argo
  healthy, no critical alerts, no running Renovate job, capacity). Talos uses
  the Image Factory schematic installer; Kubernetes upgrades via
  `talosctl upgrade-k8s`.
- Major upgrades: open PR and ask in the Discord thread; only merge/apply after
  explicit approval in that thread.
- Normal verified PRs can be self-merged; changes to its own Ansible/systemd/
  OpenCode config, credentials/Secrets wiring, Talos machine config/CA, Argo,
  or cluster RBAC require human approval. Both repos have `.github/CODEOWNERS`
  marking these paths; enable a GitHub ruleset/branch protection on `main`
  requiring pull requests and code-owner review so it is enforced server-side.
  Files that Renovate routinely updates (tool pins in
  `ansible/vars/tool_versions.yml`, `talos/generate.sh`,
  `tofu/envs/proxmox/versions.tf`, the Renovate image tag, and Helm chart
  version fields) are deliberately left unowned so Renovate native auto-merge
  keeps working without needing a ruleset bypass.
- Never touches Proxmox, the NAS, or VM lifecycle. No secrets in reports.
- Every run creates a Discord thread; reports separate actions taken, needs
  human action, and info needed. Replies continue the same OpenCode session.
- The runner appends a **Run cost** line (USD, tokens, duration) to each report.
  Tailscale node/key expiry is read locally via `tailscale status --json`.

Manual trigger and logs:

```bash
sudo systemctl start agent-weekly.service
journalctl -u agent-weekly -f
journalctl -u opencode -f
journalctl -u agent-discord-bridge -f
journalctl -u agent-ansible-pull -f
```

## Notes

- `BWS_ACCESS_TOKEN` in the CLI keyring is for admin/seeding only; the agent's
  machine account stays read-only.
- Talos client certs are 1 year by default; the certs created here use 10 years
  to match the 10-year Talos CA lifetime. The weekly report still checks expiry.
- The agent VM holds no unique state; rebuilding is always `make agent-recreate`
  followed by `make agent-ansible`.
