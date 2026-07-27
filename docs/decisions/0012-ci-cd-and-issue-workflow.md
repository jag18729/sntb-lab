# ADR-0012: CI validates everything; CD to the Auth Server stays human-gated

Date: 2026-07-26
Status: Accepted

## Context

The lab is becoming dependent on FreeIPA as its **go-to Auth Server**: once pi0, pi3, and
rv2 are enrolled, a bad identity manifest does not break one service, it breaks *login to
the fleet*. Until now the only thing standing between a typo and dc1 was the operator's
attention, and work was tracked in prose (`docs/MASTER_PLAN.md`, WORKLOG "next session"
lists) rather than as discrete, assignable units.

Two forces:

- **Manifests are the source of truth** and the cluster is disposable — so manifest errors
  should be caught mechanically, before they reach a live host, every time.
- **dc1 is the production root of trust** — so the usual "merge to main deploys" reflex is
  actively dangerous here. A homelab does not have a staging fleet to absorb a bad rollout.

A further wrinkle: GitHub-hosted runners cannot reach the lab at all (Tailscale mesh,
private LAN), so any real deploy job must run on a self-hosted runner.

## Decision

**1. CI validates aggressively and offline** (`.github/workflows/validate.yml`, on PR and
push to main). Five jobs, none of which touch a cluster:

- `manifests` — a matrix that `kustomize build`s all six overlays/bases and runs
  `kubeconform -strict -ignore-missing-schemas`. An empty render is a failure, not a pass.
- `identity-invariants` — greps the rendered homelab overlay for the FreeIPA invariants
  that each cost a debugging session: `publishNotReadyAddresses` (Bug 6), the
  `PrivateTmp=false` drop-in (Bug 4), memory-backed `/dev/shm` (Bug 2), probes on 443
  (Bug 3), and **no `livenessProbe` on a DC**. Bugs we have already paid for must not
  regress silently.
- `secret-hygiene` — no tracked `.env`, placeholders still placeholders in `.env.example`,
  no literal password values in manifests (`secretKeyRef` is the only accepted pattern).
- `lint` — shellcheck, actionlint, YAML parse.
- `docs` — every relative markdown link resolves (a dead link in a runbook is an
  outage-time cost). This job found a real dead link on its first run.

`make validate` runs the manifest + secret checks locally, so CI and the workstation agree.

**2. CD is opt-in, gated, and diff-first** (`.github/workflows/deploy-identity.yml`):
`workflow_dispatch` only — never on push, PR, or schedule; defaults to `diff`; `apply`
requires typing the tier name into a `confirm` input; runs behind the `homelab-prod`
GitHub Environment (add a required reviewer for a second pair of eyes); refuses to apply
when dc1 is not Ready; and finishes with a real Kerberos round-trip (`kinit` +
`ipa server-find`), not a TCP check. `ipa-restore`, `hl-redeploy`, and anything that
destroys a PVC are explicitly **out of scope for automation** and stay human-gated
(ADR-0010, backup-restore runbook).

**3. Work becomes tickets, not prose.** GitHub issue *forms* encode the house procedures:
`auth-server-enrollment` (per-host, with the preflight/verify/rollback checklists from the
runbook), `bug` (symptom → diagnostic → root cause → lesson), `scaling-task` (asserts the
capacity/NVMe/riscv64 placement rules), and `adr`. `scripts/seed-issues.sh` creates the
label taxonomy and seeds the Auth Server rollout backlog from `docs/SCALING.md`;
it is idempotent and dry-run by default.

## Consequences

- A broken overlay, a regressed FreeIPA invariant, a leaked secret, or a dead runbook link
  now fails on a PR instead of on pi2.
- The deploy workflow is **inert until setup is done**: a `[self-hosted, sntb]` runner, the
  `KUBECONFIG_HOMELAB` secret, and the `homelab-prod` environment. That is deliberate —
  the pipeline exists and is reviewable before it has any power. Tracked as a `ci` issue.
- The invariant checks are greps against rendered YAML, not policy-engine rules. Cheap and
  readable, but they assert *presence*, not full semantics; treat them as regression
  tripwires rather than proof of correctness. If they grow, Kyverno/conftest is the upgrade.
- Enrollment tickets carry the break-glass and rollback steps into the workflow itself, so
  the safety procedure travels with the task instead of living only in a runbook nobody
  opens mid-change.
- Self-hosted runners execute repo code on a fleet host. The repo is private and
  single-maintainer, so this is acceptable; it would not be on a public fork-able repo.
