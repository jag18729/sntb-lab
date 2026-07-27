#!/usr/bin/env bash
# Seed the SNTB labels and the Auth Server rollout tickets from the plan of
# record (docs/SCALING.md). Idempotent: existing labels/issues are left alone,
# matched by exact title.
#
#   scripts/seed-issues.sh            # DRY RUN — prints what it would create
#   scripts/seed-issues.sh --apply    # actually create labels + issues
#
# Requires: gh (authenticated). Creates nothing on the fleet — GitHub only.
set -euo pipefail

APPLY=0
[[ "${1:-}" == "--apply" ]] && APPLY=1
run() { if [[ $APPLY -eq 1 ]]; then "$@"; else printf '  [dry-run]'; printf ' %q' "$@"; printf '\n'; fi; }

command -v gh >/dev/null || { echo "gh not found"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "gh not authenticated"; exit 1; }

echo "== labels =="
# label|color|description
LABELS=(
  "identity|5319e7|FreeIPA — the lab's Auth Server"
  "auth-server|5319e7|Making FreeIPA the go-to auth server"
  "enrollment|1d76db|Moving a host off local auth"
  "messaging|0e8a16|Artemis broker"
  "ddi|fbca04|SpatiumDDI (DNS/DHCP/IPAM, shadow)"
  "network-lab|c5def5|containerlab / SR Linux"
  "scaling|d93f0b|Spreading subsystems across nodes"
  "decision|bfd4f2|Needs or records an ADR"
  "ci|ededed|Pipeline and automation"
  "blocked|b60205|Waiting on hardware, access, or a gate"
  "live-host|e99695|Touches a production host — extra care"
)
for entry in "${LABELS[@]}"; do
  IFS='|' read -r name color desc <<<"$entry"
  if gh label list --limit 100 --json name --jq '.[].name' | grep -qx "$name"; then
    echo "  exists  $name"
  else
    echo "  create  $name"
    run gh label create "$name" --color "$color" --description "$desc"
  fi
done

echo
echo "== Auth Server rollout tickets =="
# title|labels|body
ISSUES=(
"scale: acquire a >=8GB NVMe node for dc2|scaling,blocked|The single biggest unblocker for identity HA. The homelab overlay already ships dc2 at replicas: 0 — only a second node is missing.

Rules: ~2.5Gi per DC + ~2.5Gi control plane means one DC per 8GB node; identity nodes need NVMe (SD corrupts under DB load); rv2 is riscv64 and can never host a DC.

Buy: one Pi 5 (8/16GB) + NVMe HAT + SSD. Unblocks dc2, real failover, and clears the 12 benign IPADNSSystemRecordsCheck warnings.

Plan: docs/SCALING.md"

"scale: stand up dc2 and prove failover|scaling,identity,auth-server|Blocked on the dc2 node. Once it exists:

- [ ] Scale the dc2 replica up on the new node (homelab overlay)
- [ ] **Force the DNA range claim immediately** after the replica joins (throwaway user-add via dc2) — a fresh replica owns no UID range and cannot allocate during failover
- [ ] Verify \`ipa-replica-manage dnarange-show\`
- [ ] \`ipa topologysegment-find domain\` shows the agreement both ways
- [ ] Failover drill: scale dc1 to 0, kinit + user-add via dc2, scale back, confirm convergence
- [ ] Confirm the 12 IPADNSSystemRecordsCheck warnings clear

Never destroy a replica's PVC without \`ipa server-del\` from the survivor first — topology metadata rots."

"auth: enroll pi3 into ipa.sntb.lab|identity,auth-server,enrollment,live-host|First real host onto the Auth Server. pi3 is the Site-B monitoring agent — lowest blast radius, so it goes first.

Runbook: docs/runbooks/client-enrollment.md. Keep the break-glass local account. Zone: Site-B, over the mesh — check PA-220 rules for 88/389/636/443/464/53."

"auth: enroll rv2 as an IPA client|identity,auth-server,enrollment,live-host|rv2 is riscv64: it can never be a DC, but sssd/krb5 are ported so it CAN be a client. Enroll after pi3 succeeds.

Runbook: docs/runbooks/client-enrollment.md."

"auth: enroll pi0 into ipa.sntb.lab (do last)|identity,auth-server,enrollment,live-host|pi0 runs AdGuard = LAN DNS primary, so it is the highest blast radius and goes LAST, only after pi3 and rv2 are proven.

Enrollment does not itself disrupt DNS, but a mistake here takes name resolution down for the whole lab. Take a backup first (\`make hl-backup-run\`) and verify the break-glass account BEFORE logging out."

"messaging: add a backup CronJob for Artemis|messaging|Identity has nightly backup + restore drill + healthcheck; the broker has none. The base ships backup-cronjob.yaml for the homelab tier — deploy and verify it, then rehearse a restore.

Note the dev tier (overlays/local) deliberately drops it."

"scale: design Artemis HA on a second node|messaging,scaling,blocked|Single broker on pi2 today. Shared-store or replication pair once a second node is free — needs RWX storage or a replication topology. Keep NodePort exposure (MetalLB's one pool IP belongs to dc1, ADR-0007)."

"ci: enable the gated deploy pipeline|ci,blocked|.github/workflows/deploy-identity.yml exists but cannot run until:

- [ ] a self-hosted runner labelled [self-hosted, sntb] exists on a fleet host (pi0 already runs a GH Actions runner)
- [ ] repo secret KUBECONFIG_HOMELAB (base64, context sntb-homelab)
- [ ] Environment \`homelab-prod\` created with a required reviewer

It is workflow_dispatch-only, defaults to diff, and requires typing the tier name to apply. See ADR-0012."

"udm: DHCP reservations and search domain|blocked|Blocked: the UDM (192.168.50.1) is currently unreachable. When it is back:

- [ ] DHCP exclusion/reservation for 192.168.50.60 (dc1) so the pool can never hand it out
- [ ] Static lease for pi2 eth2 = 192.168.50.52
- [ ] ipa.sntb.lab search domain on the matrix DHCP scope

The UDM is the LAN DNS/DHCP authority of record; SpatiumDDI stays shadow."

"pi1: SD to SSD migration, return to service|blocked|pi1 has been out of service since its SD card went emergency-read-only 2026-07-15 (ext4 journal abort). It is excluded from all live work, including enrollment, until migrated to SSD.

This is the 'SD cards are a corruption hazard' rule proving itself — identity/data nodes need NVMe."
)

for entry in "${ISSUES[@]}"; do
  title="${entry%%|*}"; rest="${entry#*|}"
  labels="${rest%%|*}"; body="${rest#*|}"
  if gh issue list --state all --limit 200 --json title --jq '.[].title' | grep -Fxq "$title"; then
    echo "  exists  $title"
  else
    echo "  create  $title  [$labels]"
    run gh issue create --title "$title" --body "$body" --label "$labels"
  fi
done

echo
if [[ $APPLY -eq 0 ]]; then
  echo "Dry run. Re-run with --apply to create these."
else
  echo "Done. Track them: gh issue list --label auth-server"
fi
