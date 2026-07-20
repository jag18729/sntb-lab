# Runbook: FreeIPA backup, restore, and health monitoring (dc1, homelab)

Goal: back dc1 up on a schedule, restore it when needed, and read the health
reports. Covers the normal roll-back case, the disaster case where a PVC is
lost, and the single-DC health warnings that are safe to ignore. See
[ADR-0010](../decisions/0010-backup-restore-healthcheck.md) for why it is built
this way.

All commands use the `sntb-homelab` kubectl context and namespace `identity`.

## Read this before any restore

**Use `ipa-restore --data`, NOT `ipa-restore --data --online`.**

The `--online` data restore reports "The ipa-restore command was successful"
and exits 0 but does **not** actually roll the directory back (proven in the
2026-07-20 drill: a marker user created after the backup survived the "online"
restore). Plain `ipa-restore --data` restarts Directory Server mid-restore and
disables replication (both expected and fine on a single DC) and rolls back
correctly. The canonical command is:

```sh
ipa-restore --data --password='<DM>' --unattended <ipa-data-NAME>
```

The disruptive restore exec is human-gated on purpose: the automation
permission classifier blocks it for unattended agents. Run it as a human
operator, or under a deliberate one-off permission grant. Never schedule it.

## What runs on a schedule

Deployed by `make hl-backup-deploy` (PVC, RBAC, both CronJobs). Manifests in
`identity/freeipa/backup/`.

| CronJob | Schedule | Does |
|---------|----------|------|
| `freeipa-backup` | `30 3 * * *` | execs `ipa-backup --data --online` in dc1, copies the newest `ipa-data-*` onto the `freeipa-backups` PVC, prunes to newest 7 on the PVC and newest 3 in-pod |
| `freeipa-healthcheck` | `15 */6 * * *` | execs `ipa-healthcheck --output-type json --all` in dc1, writes the report to `/backups/health/` (newest 30), fails only on ERROR/CRITICAL |

Backups need no password (`ipa-backup` 4.13.1 binds over ldapi with root
autobind). The DM password is only needed for restore.

## Operator commands (Makefile)

```sh
make hl-backup-deploy    # apply PVC + RBAC + both CronJobs
make hl-backup-run       # run one backup now, poll to done, print logs
make hl-backup-list      # list backups on the freeipa-backups PVC
make hl-backup-pull      # copy the newest backup to ~/sntb-backups/ as a .tar
make hl-health-run       # run one healthcheck now, poll, print logs
make hl-health-status    # summarize the newest health report
make hl-show-password    # print the Directory Manager / admin password
```

## Off-PVC copy, and its limit

The `freeipa-backups` PVC is separate from the dc1 data PVC, and
`make hl-backup-pull` lands a tarball on the workstation. That protects against
a bad restore, an accidental `delete pvc`, or database corruption. It does
**not** protect against physical loss of the pi2 NVMe: both PVCs are
`local-path` volumes on that same disk. The workstation pull is the only copy
on separate media today, and it is manual. Real off-site backup (a scheduled
push to remote storage) is still to build; do not treat the current setup as
off-site.

## Normal restore (dc1 data PVC intact, roll back to a backup)

Use this to undo a bad change or recover a corrupted directory when the pod and
its PVCs are otherwise healthy.

1. Pick the backup. List what is on the PVC:

   ```sh
   make hl-backup-list
   ```

   Backups are named `ipa-data-YYYY-MM-DD-HH-MM-SS`. Choose one taken before
   the change you are undoing.

2. Record pre-state so you can confirm the roll-back afterward:

   ```sh
   kubectl --context sntb-homelab -n identity exec freeipa-dc1-0 -- \
     bash -c 'echo "$PASSWORD" | kinit admin && ipa user-find --sizelimit=0 | grep -c "User login"'
   kubectl --context sntb-homelab -n identity exec freeipa-dc1-0 -- \
     bash -c 'ipa hbacrule-find | grep -c "Rule name"'
   ```

3. Restore in-pod (human operator, DM password from `make hl-show-password`).
   The chosen backup must exist under `/var/lib/ipa/backup/` in the pod; if it
   is only on the backups PVC or the workstation, put it back first (see the
   disaster case for the untar step).

   ```sh
   DM=$(make -s hl-show-password)
   kubectl --context sntb-homelab -n identity exec freeipa-dc1-0 -- \
     ipa-restore --data --password="$DM" --unattended /var/lib/ipa/backup/ipa-data-YYYY-MM-DD-HH-MM-SS
   ```

   Do NOT add `--online`. Expect the restore to restart Directory Server and to
   print that replication is disabled; both are normal on a single DC.

4. Wait for dc1 to come back and verify the roll-back:

   ```sh
   kubectl --context sntb-homelab -n identity wait --for=condition=Ready pod/freeipa-dc1-0 --timeout=300s
   kubectl --context sntb-homelab -n identity exec freeipa-dc1-0 -- \
     bash -c 'echo "$PASSWORD" | kinit admin && ipa user-find --sizelimit=0 | grep -c "User login"'
   ```

   User count and HBAC rule count should match the state at the time of the
   backup, not the pre-restore state.

5. Take a clean post-restore backup so the newest copy reflects reality:

   ```sh
   make hl-backup-run
   ```

## Disaster case: a PVC is lost

If the `freeipa-backups` PVC or the dc1 data PVC is gone (disk swap, accidental
delete, node rebuild), the recovery path is: get a fresh dc1 running, put a
pulled backup back into the pod, and restore.

1. Make sure you have a backup tarball on the workstation. If not, and any copy
   survives, pull it now:

   ```sh
   make hl-backup-pull        # newest from the backups PVC, if that PVC survives
   ls -1 ~/sntb-backups/
   ```

   The tarball unpacks to an `ipa-data-*` directory (a header file plus
   `ipa-data.tar`). Confirm it is intact: `tar tf ~/sntb-backups/ipa-backup-*.tar`.

2. Bring dc1 back if its data PVC was lost. This is a fresh install from the
   overlay (the StatefulSet recreates the PVC), producing an empty directory
   that the restore will overwrite:

   ```sh
   make hl-deploy
   kubectl --context sntb-homelab -n identity wait --for=condition=Ready pod/freeipa-dc1-0 --timeout=1200s
   ```

3. If the `freeipa-backups` PVC was the one lost, re-apply it and copy the
   workstation tarball back onto it (or straight into the pod in the next
   step). Re-deploy the subsystem to recreate the PVC and CronJobs:

   ```sh
   make hl-backup-deploy
   ```

4. Put the backup back inside the pod under `/var/lib/ipa/backup/`. Unpack the
   workstation tarball locally, then copy the resulting `ipa-data-*` directory
   in with `kubectl cp`:

   ```sh
   mkdir -p /tmp/restore && tar xf ~/sntb-backups/ipa-backup-YYYYMMDD-HHMMSS.tar -C /tmp/restore
   NAME=$(ls -1 /tmp/restore)
   kubectl --context sntb-homelab -n identity cp /tmp/restore/$NAME freeipa-dc1-0:/var/lib/ipa/backup/$NAME
   ```

5. Restore and verify exactly as in the normal case (step 3 onward), using
   `ipa-restore --data --password="$DM" --unattended /var/lib/ipa/backup/$NAME`.

## Health monitoring

Read the newest report:

```sh
make hl-health-status
```

It prints the report name, result totals, and every non-SUCCESS check.

**Single-DC warnings that are expected and safe.** On this one-DC topology the
report is 286 SUCCESS / 13 WARNING / 0 ERROR / 0 CRITICAL. The 13 WARNINGs are
benign and must not be chased:

- 12x `ipahealthcheck.ipa.idns` IPADNSSystemRecordsCheck: missing SRV / URI /
  ipa-ca DNS records that a second DC would add. There is no second DC.
- 1x `ipahealthcheck.meta.core` MetaCheck.

The severity gate treats WARNING as a pass. Only ERROR or CRITICAL fails the
healthcheck job, and those are the ones to act on. When dc2 is added, the 12
IPADNSSystemRecordsCheck warnings should clear.

## Drill transcript essentials (2026-07-20)

The restore drill that proved roll-back, kept for reference:

1. Pre-state: `kinit admin` OK; 4 users (admin, labops, labuser, labadmin);
   4 HBAC rules (allow_all, allow_systemd-user, sntb-admins-all,
   sntb-operators-ops). Fresh backup `ipa-data-2026-07-20-03-58-01` on the PVC
   and pulled to the workstation as the abort path.
2. Created marker user `drilluser1` (user count 4 to 5). This user did not
   exist when the backup was taken, so a correct restore must remove it.
3. First attempt `ipa-restore --data --online ...`: exited 0, "successful", but
   `drilluser1` was **still present** and the count was still 5. The online
   data restore did not roll back. This is the gotcha at the top of this
   runbook.
4. Second attempt `ipa-restore --data ...` (no `--online`): exit 0,
   "successful", replication disabled as expected on a single DC.
5. Post-checks: dc1 1/1 Ready, RESTARTS 0; `kinit admin` OK;
   `ipa user-show drilluser1` returns not-found; user count back to 4; HBAC
   rules still 4; `ipa user-show admin` OK (directory serving). Rollback proven.
6. Ran `make hl-backup-run` to leave a clean post-drill backup
   (`ipa-data-2026-07-20-04-36-10`).
