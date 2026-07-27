# What and why

<!-- One paragraph. Link the issue: Closes #N -->

## Subsystem / tier

<!-- identity (Auth Server) | messaging | ddi | network lab | cluster | docs/CI
     and: dev k3d | staging rke2-local | prod pi2 K3s | ThinkStation -->

## Verification

<!-- Name the command and paste the real output. "It should work" is not verification.
     Identity: `make hl-kinit-test` (a Kerberos round-trip, not a TCP check)
     Messaging: `make ms-validate` / produce+consume across a pod delete
     Manifests: `make validate` (CI runs the same) -->

## Checklist

- [ ] Change is in **git**, not hand-applied to a live cluster
- [ ] `make validate` passes locally (CI runs the same checks)
- [ ] No secret material added (secrets stay out-of-band: `freeipa-passwords`, `artemis-admin`, `ddi/compose/.env`)
- [ ] Status synced if state changed: README `## Status`, `docs/MASTER_PLAN.md`, `docs/WORKLOG.md`
- [ ] Diagrams updated if placement changed (`docs/architecture/topology.md`)
- [ ] ADR added/updated if this is a decision, not just a task

## Live-host impact

- [ ] **No live host touched by this PR**, or:
- [ ] Touches a live host — reachability verified, dry-run done, per-host confirmed, backup taken first

> `dc1` is the production identity root of trust. `ipa-restore` and PVC-destroying
> targets are human-gated and never belong in automation.
