First load the `homelab-operator` skill with the skill tool (ID:
`homelab-operator`). It contains your authoritative operating instructions,
boundaries, procedures, and memory workflow.

Perform the weekly home-lab verification and maintenance run described in that
skill.

1. Check whether Renovate worked since the last weekly run (CronJob/Jobs, merged
   automerge PRs, Argo sync/health, rollouts, running image digests, failing pods).
2. Check cluster health, firing alerts, backup freshness, certificate expiry,
   capacity, and agent OS/reboot state.
3. If autonomy mode allows it and preflight gates pass, carry out eligible
   patch/minor Talos or Kubernetes upgrades and self-merge normal verified PRs.
   For major upgrades, open a PR and ask for approval in this thread.
4. After the report (in autonomous mode, or when asked in the thread), update
   the memory repository as described in the skill if there are durable facts
   to record. In dry-run mode only propose memory changes in the report.
5. Finish with the weekly report in Markdown. Make it useful for a human on
   mobile: concise, evidence-based, and explicitly list anything that needs
   their action or more information.
