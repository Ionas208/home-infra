#!/usr/bin/env bash
# Seed/rotate the agent-specific secrets in Bitwarden Secrets Manager.
#
# Run from the home-infra repo root on your workstation with BWS_ACCESS_TOKEN
# exported (admin/CLI machine account with read-write access to the project).
# Requires: bws, kubectl (cluster access), talosctl, talos/generated/talosconfig,
# talos/secrets/secrets.yaml, python3 + PyYAML.
#
# Note: bws takes secret values as CLI arguments, so values are briefly visible
# in this machine's process list. Do not run with shell tracing enabled.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_ID="${BWS_PROJECT_ID:-0c92ea26-3d60-43a2-a4e4-b4ef00b583a3}"
TALOS_ENDPOINT="${TALOS_ENDPOINT:-192.168.178.239}"
K8S_API_SERVER="${K8S_API_SERVER:-https://192.168.178.239:6443}"
TALOSCONFIG_SOURCE="${TALOSCONFIG_SOURCE:-$ROOT/talos/generated/talosconfig}"
SECRETS_BUNDLE="${SECRETS_BUNDLE:-$ROOT/talos/secrets/secrets.yaml}"

: "${BWS_ACCESS_TOKEN:?export BWS_ACCESS_TOKEN first (see docs/agent.md)}"
for cmd in bws kubectl talosctl jq python3; do
  command -v "$cmd" >/dev/null || { echo "missing command: $cmd" >&2; exit 1; }
done
[[ -f "$TALOSCONFIG_SOURCE" ]] || { echo "missing $TALOSCONFIG_SOURCE" >&2; exit 1; }
[[ -f "$SECRETS_BUNDLE" ]] || { echo "missing $SECRETS_BUNDLE" >&2; exit 1; }

tmp="$(mktemp -d)"
chmod 700 "$tmp"
trap 'rm -rf "$tmp"' EXIT

echo "Reading Bitwarden project $PROJECT_ID..."
bws secret list "$PROJECT_ID" --output json > "$tmp/secrets.json"

declare -A secret_ids
while IFS=$'\t' read -r key id; do
  secret_ids["$key"]="$id"
done < <(jq -r '.[] | [.key, .id] | @tsv' "$tmp/secrets.json")

required=(AGENT_GITHUB_APP_PRIVATE_KEY DISCORD_BOT_SECRET DEEPSEEK_AGENT_API_KEY TAILSCALE_AGENT_KEY BWS_ESO_AGENT_TOKEN)
missing=()
for key in "${required[@]}"; do
  [[ -n "${secret_ids[$key]:-}" ]] || missing+=("$key")
done
if ((${#missing[@]})); then
  echo "Missing required Bitwarden keys: ${missing[*]}" >&2
  exit 1
fi

if [[ -z "${secret_ids[OPENCODE_SERVER_PASSWORD]:-}" ]]; then
  generated="$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=')"
  id="$(bws secret create OPENCODE_SERVER_PASSWORD "$generated" "$PROJECT_ID" --output json | jq -r '.id')"
  unset generated
  secret_ids[OPENCODE_SERVER_PASSWORD]="$id"
  echo "created OPENCODE_SERVER_PASSWORD"
fi

bws_put() { # key file
  local key="$1" file="$2" value id
  value="$(cat "$file")"
  if [[ -n "${secret_ids[$key]:-}" ]]; then
    bws secret edit --value "$value" "${secret_ids[$key]}" >/dev/null
    echo "updated $key"
  else
    id="$(bws secret create "$key" "$value" "$PROJECT_ID" --output json | jq -r '.id')"
    secret_ids["$key"]="$id"
    echo "created $key"
  fi
}

echo "Generating 10-year Talos client certificates..."
TALOSCONFIG="$TALOSCONFIG_SOURCE" talosctl -n "$TALOS_ENDPOINT" config new \
  "$tmp/agent.talosconfig" --roles os:admin --crt-ttl 87600h
TALOSCONFIG="$TALOSCONFIG_SOURCE" talosctl -n "$TALOS_ENDPOINT" config new \
  "$tmp/admin.talosconfig" --roles os:admin --crt-ttl 87600h

python3 - "$tmp/agent.talosconfig" "$tmp/admin.talosconfig" "$tmp" <<'PY'
import pathlib, sys, yaml

agent = yaml.safe_load(open(sys.argv[1]))
admin = yaml.safe_load(open(sys.argv[2]))
out = pathlib.Path(sys.argv[3])

def fields(cfg):
    ctx_name = cfg["context"]
    ctx = cfg["contexts"][ctx_name]
    return ctx["ca"], ctx["crt"], ctx["key"]

agent_ca, agent_crt, agent_key = fields(agent)
admin_ca, admin_crt, admin_key = fields(admin)
if agent_ca != admin_ca:
    raise SystemExit("generated Talos configs use different CAs")
(out / "TALOS_CA").write_text(agent_ca)
(out / "TALOS_AGENT_CRT").write_text(agent_crt)
(out / "TALOS_AGENT_KEY").write_text(agent_key)
(out / "TALOS_ADMIN_CRT").write_text(admin_crt)
(out / "TALOS_ADMIN_KEY").write_text(admin_key)
PY
cp "$SECRETS_BUNDLE" "$tmp/TALOS_SECRETS_BUNDLE"

echo "Building read-only kubeconfig from ServiceAccount token..."
kubectl -n agent get secret homelab-agent-token -o json > "$tmp/sa-token.json"
python3 - "$tmp/sa-token.json" "$tmp/KUBECONFIG_AGENT" "$K8S_API_SERVER" <<'PY'
import base64, json, sys, yaml

secret = json.load(open(sys.argv[1]))
data = secret.get("data", {})
token = base64.b64decode(data.get("token", "")).decode().strip()
ca = data.get("ca.crt", "")
if not token or not ca:
    raise SystemExit("ServiceAccount token Secret is not populated yet; wait for Argo sync and retry")
kubeconfig = {
    "apiVersion": "v1",
    "kind": "Config",
    "clusters": [
        {
            "name": "home",
            "cluster": {
                "server": sys.argv[3],
                "certificate-authority-data": ca,
            },
        }
    ],
    "contexts": [
        {
            "name": "home",
            "context": {"cluster": "home", "user": "homelab-agent"},
        }
    ],
    "current-context": "home",
    "users": [
        {
            "name": "homelab-agent",
            "user": {"token": token},
        }
    ],
}
open(sys.argv[2], "w").write(yaml.safe_dump(kubeconfig, sort_keys=False))
PY

for key in TALOS_CA TALOS_AGENT_CRT TALOS_AGENT_KEY TALOS_ADMIN_CRT TALOS_ADMIN_KEY TALOS_SECRETS_BUNDLE KUBECONFIG_AGENT; do
  bws_put "$key" "$tmp/$key"
done

echo "Done. Seeded/updated: TALOS_CA, TALOS_AGENT_CRT, TALOS_AGENT_KEY, TALOS_ADMIN_CRT, TALOS_ADMIN_KEY, TALOS_SECRETS_BUNDLE, KUBECONFIG_AGENT"
echo "Local Talos wrapper: scripts/talosctl-bw (fetches these from Bitwarden, caches for offline fallback)."
