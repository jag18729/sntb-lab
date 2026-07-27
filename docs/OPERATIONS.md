# SNTB Operations Manual

The operator/admin view of the Space Network Test Bed: what runs where, the day-2
commands per subsystem, who is authoritative for what, and how to act when something
breaks. Design rationale lives in the ADRs and `docs/architecture/`; the operational
source of truth is `docs/WORKLOG.md`. This file is the single page you keep open while
running the lab.

> [!warning] Read the guardrails before touching a live host
> `dc1` is the production identity root of trust. Every change to a live host follows:
> verify reachability → dry-run → **confirm this host** → apply → verify → record. Keep
> the per-host break-glass local account and an offline copy of the Directory Manager
> password. Never schedule or unattend `ipa-restore` (the permission classifier blocks
> it on purpose).

---

## What runs where (placement map)

| Subsystem | Host | Runtime | Namespace / stack | Reach |
|-----------|------|---------|-------------------|-------|
| **FreeIPA `dc1`** (identity) | **pi2** (sentinel-node) | K3s v1.34.4 | `identity` | `192.168.50.60` (MetalLB) |
| FreeIPA `dc2` (replica) | — | — | `identity`, `replicas: 0` | waits for a 2nd ≥8GB NVMe node |
| **Artemis** (messaging) | **pi2** | K3s | `messaging` | NodePorts on `192.168.50.52` |
| FreeIPA backup + healthcheck | **pi2** | K3s CronJobs | `identity` | `freeipa-backups` PVC |
| **netlab** (containerlab, SR Linux) | **ThinkStation** | WSL2 / `sudo docker` | `clab-netlab-*` | gNMI `:57400` |
| **SpatiumDDI** (DNS/DHCP/IPAM) | **ThinkStation** | Docker Compose | `spatiumddi` (shadow) | UI `:8077`, DNS `:1053`, DHCP `:6767` |
| **AdGuard** (LAN DNS) | **pi0** (primary) / **pi1** (secondary) | — | — | LAN resolvers |
| Dev / staging identity tiers | **this Mac** | OrbStack (k3d, RKE2 VM) | `identity` | local only |

Deploy/verify each tier: [`runbooks/deploy-and-verify.md`](runbooks/deploy-and-verify.md).

### Host status (2026-07-26)

- **pi1 is OUT of service** — excluded from all live work until it is back and its
  SD→SSD migration is done (its card went emergency-read-only 2026-07-15). AdGuard
  secondary is degraded while pi1 is down; pi0 primary still resolves.
- **UDM (`192.168.50.1`) is currently not reachable** — the UDM-side to-dos below are
  blocked-pending-access, not forgotten.

---

## Authority of record (who owns DNS/DHCP)

Do not confuse the three DNS layers. Getting this wrong is how a "shadow" experiment
becomes a LAN outage.

| Concern | Authority | Notes |
|---------|-----------|-------|
| **LAN DNS + DHCP** | **UDM `192.168.50.1`** | The real authority for `192.168.50.0/24` (matrix). Currently unreachable. |
| LAN DNS resolver / filtering | **AdGuard** (pi0 primary, pi1 secondary) | Conditional upstream `[/ipa.sntb.lab/]192.168.50.60` forwards the IPA subzone to dc1. |
| `ipa.sntb.lab` subzone | **FreeIPA dc1** | Delegated subzone only (ADR-0004). Parent `sntb.lab` stays external to IPA. |
| Address plan / IPAM (shadow) | **SpatiumDDI** | Holds the lab address plan on **offset ports 1053/6767**. It is **never** the LAN authority. |

> [!warning] SpatiumDDI is shadow-only by construction
> On ports 1053 (DNS) and 6767 (DHCP) it physically cannot capture real LAN traffic.
> `ddi.sntb.lab` is **not** delegated from AdGuard. Making it authoritative (real 53/67,
> AdGuard delegation, UDM reservation) is a deliberate, gated cutover — see
> [ADR-0009](decisions/0009-ddi-spatiumddi-shadow.md), not a default.

**UDM to-dos (blocked until the UDM is reachable):**
- DHCP exclusion / reservation for `192.168.50.60` (dc1) so the pool can never hand it out.
- Static lease for pi2 `eth2` = `192.168.50.52`.
- `ipa.sntb.lab` search domain on the matrix DHCP scope.

---

## Day-2 commands

All homelab commands use the `sntb-homelab` kubectl context (pi2 K3s API at
`https://192.168.50.52:6749`; Tailscale fallback `100.64.0.10` is not in the API cert
SANs — use the LAN IP). Run everything from the repo root.

### Identity — FreeIPA dc1 (pi2, ns `identity`)

```sh
make hl-status            # pods, pvc, svc
make hl-logs-dc1          # follow dc1 (install is ~15-25 min unattended)
make hl-shell-dc1         # shell into dc1
make hl-kinit-test        # smoke: kinit admin -> klist -> ipa server-find
make hl-show-password     # print Directory Manager / admin password (keep offline)
```

Inside dc1 (`make hl-shell-dc1`, then `kinit admin`):

```sh
ipa server-find                        # which DCs exist
ipa topologysegment-find domain        # replication agreements (single-DC: none yet)
ipa-healthcheck --failures-only        # full sweep; see monitoring below
ipa user-find --sizelimit=0            # directory contents
ipa hbactest --user=<u> --host=<fqdn> --service=sshd   # test access control
getcert list                           # cert renewals (certmonger)
```

Directory model (built by `scripts/phase3-identity.sh`): `labadmin`/`labuser` = personal
admins (`sntb-admins`), `labops` = operator (`sntb-operators`), `admin` = **break-glass
only** (HBAC-denied for ssh). `allow_all` is DISABLED; sudo is centralized via SSSD.

### Backup, restore, health (pi2, ns `identity`)

Full procedures: [`runbooks/backup-restore.md`](runbooks/backup-restore.md). Common ops:

```sh
make hl-backup-deploy     # apply PVC + RBAC + both CronJobs (once)
make hl-backup-run        # run one backup now, poll, print logs
make hl-backup-list       # list backups on the freeipa-backups PVC
make hl-backup-pull       # copy newest backup to ~/sntb-backups/ as a .tar (only off-media copy)
make hl-health-run        # run one ipa-healthcheck now
make hl-health-status     # summarize newest report (result counts + non-SUCCESS)
```

- CronJobs: `freeipa-backup` nightly `30 3 * * *`; `freeipa-healthcheck` `15 */6 * * *`.
- Single-DC baseline health is **286 SUCCESS / 13 WARNING / 0 ERROR / 0 CRITICAL**. The
  13 WARNINGs (12× IPADNSSystemRecordsCheck + 1 MetaCheck) are benign — a second DC
  clears them. Only ERROR/CRITICAL fails the gate.
- **Restore uses `ipa-restore --data` (NOT `--online`)** — the online data restore
  reports success but does not roll back (proven 2026-07-20). Human-gated only.

### Messaging — Artemis (pi2, ns `messaging`)

```sh
make ms-status            # pods, pvc, svc
make ms-logs              # follow artemis-0
make ms-shell             # shell into artemis-0
make ms-validate          # smoke: ports reachable + PVC survives a reschedule
```

- NodePorts on `192.168.50.52`: core **30616**, console **30161**, AMQP **30672**,
  MQTT **30883**. Secret `artemis-admin` is created out-of-band (see
  `messaging/artemis/base/kustomization.yaml`); `ms-deploy` refuses to run without it.
- MQTT topic `/` maps to the core address delimiter `.` — core consumers subscribe to
  `topic://network.telemetry.r1`, and MQTT is multicast (start the consumer BEFORE the
  bridge or messages drop). See [`architecture/messaging.md`](architecture/messaging.md).

### DDI — SpatiumDDI (ThinkStation, `spatiumddi` compose)

Usage guide: [`runbooks/ddi-operations.md`](runbooks/ddi-operations.md). From the repo
root **on the ThinkStation** (`sudo`, because the user isn't in the docker group):

```sh
make ddi-up               # start core + dns + dhcp profiles (needs ddi/compose/.env)
make ddi-status           # compose ps -a (all Up healthy, migrate Exited 0)
make ddi-logs             # follow
make ddi-down             # stop (named volumes survive)
```

Verify shadow posture: `dig @127.0.0.1 -p 1053 test.ddi.sntb.lab +short` → `192.168.50.52`,
and `sudo ss -ulnp | grep -w :67` → **nothing** (real DHCP untouched).

### Network lab — containerlab (ThinkStation)

```sh
make netlab-deploy        # sudo containerlab deploy (Nokia SR Linux r1/r2)
make netlab-status        # inspect
make netlab-telemetry     # stream SR Linux gNMI -> Artemis MQTT :30883 (Ctrl+C to stop)
make netlab-destroy       # tear down
```

### Dev / staging tiers (this Mac, OrbStack)

```sh
make up && make deploy    # local k3d dev tier (context k3d-sntb-local)
make status ; make kinit-test
make rke2-deploy          # RKE2 staging tier in the OrbStack VM (context rke2-local)
make rke2-status ; make rke2-kinit-test
```

---

## Incident triage

Ordered by how often it is the actual cause.

1. **Check the node before the configs.** When *unrelated* services fail probes at the
   same time with **timeout** (not refused/reset) signatures — CoreDNS crashlooping, Go
   binaries timing out while raw TCP works — the cause is usually load/memory, not DNS.
   `uptime` and `kubectl top nodes` beat an hour of DNS archaeology. Sizing rule: RKE2/K3s
   control plane ≈2.5Gi + ≈2.5Gi per FreeIPA DC; one DC per 8GB node.
2. **`kubectl logs` empty + container exit code?** Read the **persisted systemd journal on
   the PVC** (`journalctl --directory`). The real error is often three layers under the
   visible one (this is how Bug 7, the 16K-page jemalloc crash, was found on the Pi 5).
3. **"Another instance may already exist" on a fresh volume** = an earlier install attempt
   died mid-create. Go find *that* failure, don't chase the symptom.
4. **SSO ssh gives a bare "Permission denied"** after enrollment → sshd was installed
   *after* `ipa-client-install`, so it lacks `GSSAPIAuthentication yes`. Fix:
   `printf 'GSSAPIAuthentication yes\n' > /etc/ssh/sshd_config.d/04-ipa.conf && systemctl restart sshd`.
5. **`pam_sss(sshd:account): Access denied` with a valid ticket** = HBAC working as
   designed (authentication ≠ authorization). Check `ipa hbactest`.
6. **dc1 down entirely** → console in with the break-glass local account; from another
   enrolled host `kinit admin` still works if the pod is merely rescheduling (PVC-backed,
   no reinstall). Only restore from backup if the directory is actually corrupted.

Deeper root-cause narratives for every historical bug: `docs/WORKLOG.md` bug ledger.

---

## Break-glass & secrets

- **Directory Manager / admin password**: `make hl-show-password`. Keep an offline copy
  in the vault — if the DCs are gone and it's only in the cluster secret, recovery is hard.
- **Per-host local break-glass account**: every enrolled host keeps one sudo-capable local
  account with a vaulted password. The enrollment runbook mandates it; never skip it on
  infrastructure hosts.
- **Out-of-band secrets** (not in git): `freeipa-passwords` (identity), `artemis-admin`
  (messaging), `ddi/compose/.env` + `.env.admin` (DDI). SOPS+age for GitOps is a Phase-5
  future item — until then, created by hand and only referenced by manifests.

---

## Keeping status honest

Phase/status is tracked in **three places that must stay in sync** — this is a load-bearing
convention, not decoration:

1. `README.md` `## Status` table
2. `docs/MASTER_PLAN.md` phase checkboxes
3. `docs/WORKLOG.md` session entries

The learning mirror lives in the Obsidian vault (`SNTB Project Log.md`); update it when a
bug is found/fixed or a phase completes.

---

## Related

- Deploy & verify every tier: [`runbooks/deploy-and-verify.md`](runbooks/deploy-and-verify.md)
- DDI operations: [`runbooks/ddi-operations.md`](runbooks/ddi-operations.md)
- Backup / restore / health: [`runbooks/backup-restore.md`](runbooks/backup-restore.md)
- Enroll a host: [`runbooks/client-enrollment.md`](runbooks/client-enrollment.md)
- Cross-platform testing: [`runbooks/testing-macos.md`](runbooks/testing-macos.md) ·
  [`runbooks/testing-windows.md`](runbooks/testing-windows.md)
- Reach subsystems over the tailnet: [`runbooks/tailscale-services.md`](runbooks/tailscale-services.md)
- Deferred federation: [ADR-0011](decisions/0011-defer-cross-host-federation.md)
- System integration map: [`architecture/system-integration.md`](architecture/system-integration.md)
