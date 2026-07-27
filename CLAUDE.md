# CLAUDE.md — agent guide to SNTB

Orientation for an AI agent (or a human) working in this repo. Read this first, then
`docs/OPERATIONS.md` for day-2 and `docs/SCALING.md` for the cross-node roadmap. Diagrams
of the whole system are in `docs/architecture/topology.md`.

## What SNTB is

The **Space Network Test Bed** — a professional-grade home lab built subsystem by
subsystem, as a hands-on Kubernetes / identity / networking learning environment.
Subsystems: **identity** (FreeIPA on k8s), **messaging** (ActiveMQ Artemis),
**network** (containerlab + Nokia SR Linux), **ddi** (SpatiumDDI DNS/DHCP/IPAM, shadow).
Repo layout is in `README.md`; the phased roadmap is `docs/MASTER_PLAN.md`; the reverse-chron
log is `docs/WORKLOG.md`.

## The fleet — what runs where (the thing you must not get wrong)

Two sites on a Tailscale mesh (Site-A = home, Site-B = remote), UDM + PA-220 between them.

| Node | HW / arch | Role today | k8s? |
|------|-----------|-----------|------|
| **pi2** (`sentinel-node`) | Pi 5, 16GB, NVMe, arm64 | **identity dc1 (LIVE `192.168.50.60`)**, Artemis, backup/health CronJobs, + prod apps | K3s v1.34.4, context `sntb-homelab` |
| **pi0** | Pi 4B, 4GB, SD, arm64 | AdGuard (LAN DNS primary), CI runner | no (client candidate) |
| **pi1** | Pi 4B, arm64 | **OUT OF SERVICE** (SD read-only 2026-07-15; needs SD→SSD) | no |
| **pi3** | Pi 4B, 2GB, arm64, **Site-B** | monitoring agent | no (client candidate) |
| **rv2** | Orange Pi RV2, **riscv64**, 8GB, NVMe | Suricata IDS | **no — riscv64 can't run k8s/FreeIPA; IPA client only** |
| **ThinkStation** | Windows, WSL2, amd64 | netlab (containerlab) + **SpatiumDDI (shadow)** | no (Docker/compose) |
| **MacBook Pro** | Apple Silicon | dev tier (k3d `sntb-local`) + staging (RKE2 OrbStack VM) | k3d + RKE2 VM |

**Authority of record:** UDM `192.168.50.1` owns LAN DNS/DHCP (currently unreachable);
AdGuard forwards `ipa.sntb.lab`→dc1; **SpatiumDDI is shadow only**, never LAN authority.

## Deploy tiers & make targets

Three-tier promote path (ADR-0002/0005): dev **k3d** (`make up/deploy`, context
`k3d-sntb-local`) → staging **RKE2** (`make rke2-*`, context `rke2-local`) → prod **pi2 K3s**
(`make hl-*`, context `sntb-homelab`). Per-subsystem: identity `hl-*`, messaging `ms-*`,
ddi `ddi-*` (ThinkStation), netlab `netlab-*` (ThinkStation), backups `hl-backup-*`/`hl-health-*`.
Every kubectl call is context-pinned on purpose (OrbStack's built-in k8s steals the default).

## Conventions (follow these)

- **Docs:** terse engineer-to-engineer prose, decision tables, fenced commands with inline
  `#` comments, "learned <date>" notes. Top-level `docs/*.md` = `SCREAMING_SNAKE`; subfolder
  docs = `kebab-case`; ADRs = `docs/decisions/NNNN-kebab.md` with `## Context/Decision/Consequences`.
- **Status is tri-located and must stay in sync:** `README.md` `## Status`,
  `docs/MASTER_PLAN.md`, `docs/WORKLOG.md`. The Obsidian vault `SNTB Project Log.md` is the
  learning mirror (path in the `obsidian-sntb-notes` memory).
- **Secrets are out-of-band, never in git:** `freeipa-passwords`, `artemis-admin`,
  `ddi/compose/.env`(+`.env.admin`). SOPS+age is a phase-5 future item.
- **Manifests are the source of truth; the cluster is disposable.** Fix in git, not live.

## CI/CD and tickets (ADR-0012)

- **Before pushing:** `make validate` (kustomize builds + secret hygiene). CI runs the same
  plus kubeconform, FreeIPA **invariant regression checks**, shellcheck/actionlint, and a
  relative-link check — `.github/workflows/validate.yml`.
- **Deploys are not automatic.** `.github/workflows/deploy-identity.yml` is
  `workflow_dispatch`-only, defaults to `diff`, needs the tier name typed to `apply`, and
  sits behind the `homelab-prod` environment. Never add `ipa-restore`/`hl-redeploy` to it.
- **Work is tracked as issues**, using the forms in `.github/ISSUE_TEMPLATE/` (enrollment,
  bug, scaling, ADR). Seed the Auth Server backlog with `scripts/seed-issues.sh --apply`.

## Safety guardrails

- **`dc1` is the live production identity root of trust.** No blind changes to any live host
  (pi2/pi0/pi3/rv2). Flow: verify reachability → dry-run → **confirm per host** → apply →
  verify → record. Keep the per-host break-glass local account + an offline DM password.
- **`ipa-restore` and other disruptive execs are human-gated** — never scheduled/unattended.
- **DDI stays shadow** (offset ports) until a deliberate, gated cutover (ADR-0009).
- **pi1 is out of service** — exclude it from all live work.
- Reachability from the Mac to the fleet needs Tailscale + `sntb-homelab` context + the fleet
  ssh key; verify before assuming. Nodes may be unreachable (UDM down, pi1 out).

## The current goal: scale across nodes

pi2 is carrying identity **and** messaging **and** prod apps — a single point. The scaling
work is to **distribute subsystems across the fleet and add HA**: a second DC (`dc2`) on a
new ≥8GB NVMe node, broker HA, DDI promotion (gated), and enrolling the fleet onto FreeIPA.
Full plan + capacity rules + per-subsystem scale path: **`docs/SCALING.md`**. Visual layout
and the scaling target: **`docs/architecture/topology.md`** (Mermaid).

**Capacity rules (hard-won):** ~2.5Gi per FreeIPA DC + ~2.5Gi control plane → **one DC per
8GB node**, spread across nodes. **SD cards are a corruption hazard** — identity/data nodes
need NVMe. **riscv64 (rv2) can't run k8s** — client only. Keep diagrams in
`docs/architecture/topology.md` (and the Obsidian `SNTB Architecture & Diagrams.md`) current
as placement changes.
