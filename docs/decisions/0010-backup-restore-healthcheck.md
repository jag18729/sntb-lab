# ADR-0010: FreeIPA backup, restore, and healthcheck run as in-cluster CronJobs

Date: 2026-07-20
Status: Accepted

## Context

The master plan gates real host enrollments behind a working backup story
(ADR-0005, phase 5): while identity is a single DC there is no replica to
recover from, so a scheduled backup plus a rehearsed restore is mandatory
before anything of value depends on dc1. The same phase asks for scheduled
`ipa-healthcheck` monitoring.

Requirements:

- Backup dc1 on a schedule, keep the copy off the live data PVC, and be able
  to pull a copy to a second machine.
- Prove restore actually rolls the directory back, not just that the command
  exits 0.
- Health monitoring on a schedule that fails loudly on real problems and stays
  quiet on the benign single-DC warnings.
- Fit the repo's subsystem pattern: tracked manifests, pinned image, least
  privilege, Makefile targets, no secrets in git.

FreeIPA facts that shaped the design (verified in-pod, ipa-server 4.13.1):

- `ipa-backup` has no `--password` option; the online LDAP backup binds over
  ldapi with root autobind, so a scheduled backup needs no secret.
- `ipa-restore` does need the Directory Manager password.
- PVC snapshots are not a supported IPA backup; `ipa-backup` is.

## Decision

1. **Two in-cluster Kubernetes CronJobs that exec into dc1 via `pods/exec`**
   (`freeipa-backup`, `freeipa-healthcheck`), both under a single scoped
   ServiceAccount (`freeipa-backup`) with a Role granting only pods get/list
   and pods/exec create in namespace `identity`. The CronJob pods run the
   `alpine/k8s:1.34.4` image (multi-arch, ships bash + tar + jq, matches the
   cluster kubectl minor) and `kubectl exec` the real work inside
   `freeipa-dc1-0`.

   Alternatives rejected:
   - **Sidecar in the dc1 pod.** Couples the backup lifecycle to the DC pod,
     shares its blast radius and resource envelope, and the DC is already a
     fragile privileged systemd-in-container pod (see the phase-4 bugs). A
     restart of the DC should not restart the backup machinery and vice versa.
   - **External / host cron on pi2.** Needs a kubeconfig with exec rights
     sitting on the shared pi2 host, drifts out of the repo, and is invisible
     to the cluster (no job history, no `concurrencyPolicy`, no RBAC scoping).
   In-cluster CronJobs keep the whole thing declarative, tracked, least
   privilege, and observable through normal `kubectl get jobs`.

2. **Backup**: `ipa-backup --data --online` in-pod (no secret, per the autobind
   finding above), schedule `30 3 * * *`, `concurrencyPolicy: Forbid`. The pod
   streams the newest `/var/lib/ipa/backup/ipa-data-*` off dc1 onto the backups
   PVC, then prunes to the newest 7 on the PVC and the newest 3 in-pod (the dc1
   PVC is only 10Gi and also holds the live databases).

3. **"Off-PVC" and its limit.** The backup lands on a dedicated
   `freeipa-backups` PVC (5Gi, `local-path`) that is separate from the dc1 data
   PVC `data-freeipa-dc1-0`, and `make hl-backup-pull` copies the newest backup
   to `~/sntb-backups/` on the workstation. This protects against PVC-level and
   pod-level accidents: a bad restore, an accidental `delete pvc`, database
   corruption. It does **not** protect against physical loss of the pi2 NVMe,
   because both PVCs are `local-path` volumes on that same NVMe. The only copy
   on separate media today is the manual workstation pull. True off-site (a
   scheduled push to remote storage) is deliberately follow-up work, not built
   here; it is called out in the runbook and the master plan so nobody mistakes
   the current state for real off-site backup.

4. **Directory Manager password handling.** The backup needs none. `ipa-restore`
   needs the DM password, which equals the value of Secret `freeipa-passwords`
   in namespace `identity` (surfaced by `make hl-show-password`). It is not
   embedded in any manifest and is supplied by the operator at restore time.
   Restore is intentionally not automated in a CronJob: it is disruptive and
   human-gated (see Consequences).

5. **Healthcheck**: `ipa-healthcheck --output-type json --all` in-pod, schedule
   `15 */6 * * *`, reports written to `/backups/health/` on the same PVC (newest
   30 kept). Severity gate: WARNING is logged and passes; ERROR or CRITICAL
   fails the job. On this single-DC topology the healthcheck reports 286 SUCCESS
   / 13 WARNING / 0 ERROR / 0 CRITICAL; the 13 WARNINGs are expected and benign
   (12x `ipahealthcheck.ipa.idns` IPADNSSystemRecordsCheck for the missing
   SRV/URI/ipa-ca records that a second DC would add, and 1x
   `ipahealthcheck.meta.core` MetaCheck). They are documented as acceptable in
   the runbook so nobody chases them.

## Consequences

- **Restore gotcha (load-bearing, proven in the drill).**
  `ipa-restore --data --online` reported "The ipa-restore command was
  successful" and exited 0 but did **not** roll the directory back: the marker
  user `drilluser1`, created after the backup was taken, survived the restore.
  Plain `ipa-restore --data` (which restarts Directory Server mid-restore and
  disables replication, both expected on a single DC) rolled back correctly.
  The canonical restore command is therefore
  `ipa-restore --data --password=<DM> --unattended <backup>` with **no**
  `--online`. The runbook leads with this.

- **Restore drill, 2026-07-20 (rollback proven).** Restored
  `ipa-data-2026-07-20-03-58-01` (taken before the marker existed). After the
  offline-style restore: `drilluser1` gone (`ipa user-show drilluser1` returns
  not-found), user count back to 4, HBAC rules intact (4), dc1 1/1 Ready and
  serving. Rollback demonstrated end to end.

- **The disruptive `ipa-restore` exec is human-gated by design.** The
  automation permission classifier blocks the destructive in-pod restore for
  unattended agents, and that is the right posture: restore against the live DC
  is run by a human operator (or under an explicit, deliberate permission
  grant), never on a schedule. The runbook records this.

- **Single physical medium is the standing limit.** Until a real off-site push
  exists, treat the pi2 NVMe as a single point of failure for both the live
  data and the in-cluster backups; the workstation pull is the mitigation and
  it is manual.

- Two Makefile helper bugs were found and fixed while building this: the pull
  target corrupted the binary tar over the kubectl attach (fixed by
  base64-encoding the stream, commit efce960), and the health-status target
  raced a stdin-fed helper pod (fixed by moving jq to the workstation, commit
  dd0354c). The subsystem itself is commits b7bbff8 (backup) and b8ca347
  (healthcheck).

- **This clears the phase-5 backup gate.** ADR-0005 and the master plan made a
  rehearsed backup mandatory before real host enrollments on a single DC. With
  scheduled backup, a proven restore, and scheduled health monitoring in place,
  host enrollment is unblocked.
