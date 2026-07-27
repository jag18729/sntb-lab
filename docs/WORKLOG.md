# Worklog

## 2026-07-26. origin/main adopted; Artemis dev tier on the Mac; ops/scaling docs + agent guide

Housekeeping + documentation session, plus a real local deploy.

### What happened

- **Adopted `origin/main`.** The local checkout had drifted onto an older, unrelated
  lineage (`a8fa9e4`, phases 0-4) after a force-push; `git merge-base` with `origin/main`
  (`c91d09a`) was empty, so a plain pull could not work. Reconciled with
  `git branch backup/local-a8fa9e4 a8fa9e4` + `git tag pre-reset-2026-07-26` +
  `git reset --hard origin/main`. Old lineage preserved on the backup ref.
- **Artemis brought up on the Mac k3d dev tier** via the new
  `messaging/artemis/overlays/local` overlay: swaps the pi2-only `sntb/artemis:2.55.0`
  image for public `apache/activemq-artemis:2.44.0` (same env contract), `local-path`
  storage, and drops the homelab backup CronJob + PVC. Verified: 20-message
  produce/consume round trip **survived a pod delete/reschedule onto the same PV**.
  Runbook: `docs/runbooks/artemis-local-bringup.md`. Console via
  `kubectl -n messaging port-forward svc/artemis 8161:8161` (k3d doesn't map the 30xxx
  NodePorts).
- **New documentation** (goal: operate + scale across nodes):
  `CLAUDE.md` (agent on-ramp), `docs/OPERATIONS.md` (what-runs-where + day-2),
  `docs/SCALING.md` (cross-node roadmap + capacity rules), `docs/architecture/topology.md`
  (Mermaid fleet/placement/scaling diagrams), the DDI/deploy/testing runbooks, and
  `docs/decisions/0011-defer-cross-host-federation.md`.

### State / decisions carried

- **DDI host migration ON HOLD** — SpatiumDDI stays shadow on the ThinkStation; UDM
  `192.168.50.1` remains the LAN DNS/DHCP authority (currently unreachable).
- **pi1 out of service** (SD read-only 2026-07-15; SD→SSD pending) — excluded from work.
- **Cross-host federation deferred** (ADR-0011).
- **Next scaling unblocker:** a second ≥8GB NVMe node for `dc2` (`docs/SCALING.md`).

## 2026-07-20. Phase 5 backup gate: scheduled backup, proven restore, healthcheck

The phase-5 backup gate is cleared. dc1 now has a nightly backup, a rehearsed
restore with rollback proven, and scheduled health monitoring. Real host
enrollment is unblocked. See
[ADR-0010](decisions/0010-backup-restore-healthcheck.md) and the
[backup-restore runbook](runbooks/backup-restore.md).

### What was built

- **Backup subsystem** (commit b7bbff8), `identity/freeipa/backup/`: a dedicated
  `freeipa-backups` PVC (5Gi, local-path), a scoped ServiceAccount + Role
  (pods/exec on ns identity only), and CronJob `freeipa-backup` (`30 3 * * *`).
  The pod execs `ipa-backup --data --online` in dc1, streams the newest
  `ipa-data-*` onto the backups PVC, and prunes to newest 7 on the PVC / newest
  3 in-pod. Finding confirmed in-pod: ipa-backup 4.13.1 has no `--password`
  flag; the online backup binds over ldapi with root autobind, so no secret is
  mounted. Image `alpine/k8s:1.34.4` (multi-arch, ships bash + tar + jq);
  rancher/kubectl was rejected for having no shell.
- **Healthcheck monitoring** (commit b8ca347), same dir/SA: CronJob
  `freeipa-healthcheck` (`15 */6 * * *`) execs `ipa-healthcheck --output-type
  json --all`, writes the report to `/backups/health/` (newest 30), and fails
  only on ERROR/CRITICAL (WARNING passes). Single-DC baseline: 286 SUCCESS / 13
  WARNING / 0 ERROR / 0 CRITICAL. The 13 WARNINGs are expected and benign (12x
  ipahealthcheck.ipa.idns IPADNSSystemRecordsCheck for the SRV/URI/ipa-ca
  records a second DC would add, 1x ipahealthcheck.meta.core MetaCheck); the
  runbook says so, so nobody chases them.
- Makefile targets `hl-backup-deploy/-run/-list/-pull` and
  `hl-health-run/-status`.

### Restore drill (rollback proven, and the gotcha that nearly hid it)

Pre-state: 4 users, 4 HBAC rules, kinit admin OK. Created marker user
`drilluser1` (count 4 to 5) after the backup was taken, so a correct restore of
that backup must remove it.

- **`ipa-restore --data --online` reported success (exit 0) but did NOT roll
  back.** `drilluser1` survived and the count stayed 5. The online data restore
  claims success without actually replacing userRoot on the running 389-DS.
- **Plain `ipa-restore --data` DID roll back.** It restarts Directory Server
  mid-restore and disables replication (both expected on a single DC). After it,
  `ipa user-show drilluser1` returned not-found, user count back to 4, HBAC
  still 4, dc1 1/1 Ready and serving. Rollback demonstrated end to end.

So the canonical restore command is
`ipa-restore --data --password=<DM> --unattended <backup>`, with **no**
`--online`. This is at the top of the runbook and in the ADR consequences. The
DM password equals the value of Secret `freeipa-passwords` (`make
hl-show-password`); the backup needs no password, only restore does. The
disruptive restore exec is human-gated: the automation permission classifier
blocks it for unattended agents, which is the correct posture for a destructive
op on the live DC.

### Off-PVC limit (recorded so it is not mistaken for off-site)

"Off-PVC" here means a separate `freeipa-backups` PVC plus a manual
`hl-backup-pull` to `~/sntb-backups/`. Both PVCs are local-path on the SAME pi2
NVMe, so this survives a bad restore or an accidental PVC delete but NOT
physical loss of the NVMe. The workstation pull is the only separate-media copy
today; a scheduled off-site push is still to build.

### Two Makefile bugs found and fixed

- **`hl-backup-pull` corrupted the binary** (commit efce960): `kubectl run -i`
  attaches over a WebSocket that re-encodes raw bytes as UTF-8 and mangled the
  tar. Fixed by base64-encoding the stream in-pod and decoding on the
  workstation, keeping it ASCII across the attach.
- **`hl-health-status` raced the helper pod** (commit dd0354c): it fed its jq
  script into a short-lived pod over stdin (`sh -s`); the non-tty attach raced
  the fast-exiting pod, so kubectl timed out and streamed nothing. Fixed by
  embedding the command in the pod spec (like `hl-backup-list`) to cat the raw
  JSON out and running jq on the workstation, which also sidesteps the
  no-comma/no-quote constraint of the helper-pod overrides JSON.

## 2026-07-17. Phase 4: dc1 LIVE on pi2 (production tier) + Bug 7

**dc1.ipa.sntb.lab is serving at 192.168.50.60** from pi2's existing K3s
cluster. Install was clean on the second attempt (first hit Bug 7, below).
~9 minutes end-to-end on the Pi 5 NVMe, faster than either Mac tier.

### What changed vs the locked plan → ADR-0005

K3s (not RKE2) on pi2; single DC (dc2 at `replicas: 0`) until a second >=8GB
NVMe node exists. Everything else stands: sntb.lab, AdGuard conditional
forwarding, node-local storage, MetalLB fixed IP.

### Deploy facts

- New `homelab` overlay + `clusters/homelab/` (MetalLB v0.15.3 pool
  192.168.50.60/32 pinned to eth2, coredns-custom for the **sentinel.local**
  cluster domain, pi2's K3s is non-default, `--cluster-domain=sentinel.local`).
- kubeconfig context `sntb-homelab` → https://192.168.50.52:6749; new
  `hl-*` Make targets mirror the rke2-* set.
- Validated: kinit-test ✓; restart-persistence ✓ (pod Ready again in 29s, no
  reinstall); WebUI over the LB from the LAN ✓; hbactest matrix ✓
  (labadmin=True / labops=False / admin=False on sshd@dc1).
- Phase-3 identity design is now **scripted**: `scripts/phase3-identity.sh`
  (idempotent; applied to the greenfield directory, allow_all disabled).
- AdGuard conditional upstream `[/ipa.sntb.lab/]192.168.50.60` live on pi0
  (primary) and pi1 (secondary). Both DMZ Pis reach .60:53 through the
  PA-220 already, no new rules needed for DNS. Enrollment ports get
  checked per host later.

### Bug 7, 16K-page kernel vs 389-DS's bundled jemalloc ✅ fixed

- **Symptom:** CrashLoopBackOff, container exit 123, `kubectl logs` empty.
  On the PVC: `AssertionError: Another instance named 'IPA-SNTB-LAB' may
  already exist` on every restart after the first.
- **Root cause (journal on the PVC proved it):** pi2's Pi 5 kernel
  (`6.12.75-rpt-rpi-2712`) uses **16K memory pages**. 389-DS ships a
  jemalloc built for 4K pages and LD_PRELOADs it into every dirsrv-unit
  process, even the ExecStartPre shell:
  `ds_systemd_ask_password_acl: <jemalloc>: Unsupported system page size`
  → `sh: xmalloc: cannot allocate 12 bytes` → dirsrv never starts → the
  image's failure path powers the container off (that's the silent 123).
  The first crash left a half-created dirsrv instance on /data; retries
  then failed instantly on the leftover (the misleading "already exist").
- **Why the Mac tiers never saw it:** their VM kernels use 4K pages.
- **Fix (both DC wrappers, page-size-conditional):**
  `[ "$(getconf PAGESIZE)" != "4096" ] && rm -f /usr/lib64/dirsrv/lib/libjemalloc.so.2`.
  ld.so treats a missing LD_PRELOAD target as a warning; 389-DS runs on
  glibc malloc. 4K tiers keep jemalloc. (Host-side alternative, forcing
  the Pi to the 4K `kernel8.img`, rejected: wrong blast radius for a node
  running the whole production stack.)
- **Lessons:** (1) exit code + empty logs = look at the *persisted journal*
  on the PVC; (2) "already exists" on a fresh volume means a previous
  attempt died mid-create, find THAT failure; (3) arm64 ≠ arm64: page
  size is part of the ABI surface, and Pi 5 defaults differ from every VM.

### IPA_SERVER_IP now overlay-overridable

The wrapper's `IPA_SERVER_IP=<Service ClusterIP>` is right for in-cluster
tiers but wrong for LAN clients resolving through AdGuard. New
`IPA_SERVER_IP_OVERRIDE` env (homelab sets 192.168.50.60); dc1's A record
corrected via `ipa dnsrecord-mod`. Note: `ipa-server-update-self-ip-address`
**fails in-cluster** on every boot (GSS-TSIG nsupdate discovers the cluster
CoreDNS `ns.dns.sentinel.local` instead of IPA's named), pre-existing on
all tiers, harmless (it dies before modifying; the LDAP record stays).

### Collateral find, pi1 SD card emergency-read-only since 07-15

While adding pi1's AdGuard upstream: its root fs had been `emergency_ro`
for two days (ext4 journal abort, 61 errors, dockerd write triggered it).
PostgreSQL (GuardQuote) was refusing connections; monitoring couldn't
persist. Owner approved reboot → fsck. **This is the phase-4 storage rule
("SD cards are a corruption hazard") proving itself on schedule**, pi1
needs the SD→SSD migration before it's considered for any identity role.

### Next session

- [ ] Enroll first real client (pick an ops host; runbook + per-zone
      PA-220 ports 88/389/443/464/636 check)
- [ ] Phase-5 preview: `ipa-backup` CronJob + restore drill (mandatory
      while single-DC, see ADR-0005)
- [ ] UDM (Network app was 502 today): DHCP exclusion for .60, static
      lease for pi2 eth2 .52
- [ ] pi1: SD→SSD migration plan; fix adguardhome-sync (origin still
      points at pi0's old 192.168.50.101)
- [ ] **Apache Artemis 2.55.0** (tarball parked in ~/Downloads on the
      ThinkStation): next SNTB subsystem, messaging. Note: a prior
      session's memory says an Artemis-on-pi2-K3s image (NodePorts
      30616/30161) already exists, reconcile before building anew.
- [ ] Password policy + OTP (deferred phase-3 tail)

## 2026-07-13 (evening). Phase 3: identity design + client enrollment DONE

The "get off Linux-Auth" phase, on the RKE2 tier. All in the directory now:

- **Users:** `labadmin` + `labuser` (personal admins, members of `admins` and
  `sntb-admins`); `labops` (in `sntb-operators`); `admin` demoted to
  break-glass. HBAC-verified it cannot ssh anywhere.
- **HBAC:** `allow_all` disabled. `sntb-admins-all` (all hosts/services);
  `sntb-operators-ops` (sshd on `operations-hosts` hostgroup only).
- **Sudo:** `sntb-admins-sudo-all` (ALL, with authentication), served by SSSD.
- **Client:** `client1.ipa.sntb.lab` (Rocky 9 OrbStack VM) enrolled via the
  host-pre-registration OTP flow (no admin creds on the client).

### The demo that matters

`labuser` exists ONLY in the directory (uid 1408400007 from the IPA range):
kinit (forced first-password change) → **ssh with the Kerberos ticket, zero
passwords** → `/home/labuser` auto-created by oddjob → `sudo whoami` → root
via the IPA rule. Meanwhile `labops`, holding a perfectly VALID ticket, is
refused by sshd: `pam_sss(sshd:account): Access denied`, central HBAC
separating authentication from authorization.

### Findings for the runbook (both added there)

1. **Install openssh-server BEFORE `ipa-client-install`**, the installer
   skips components it can't find; a later sshd lacks GSSAPIAuthentication
   and SSO fails with an unhelpful "Permission denied".
2. **Local/directory username collisions break GSSAPI ssh authorization.**
   The VM's pre-existing local `labadmin` shadowed the IPA `labadmin` (files wins
   in nsswitch) and SSSD's principal→user mapping refused the login even
   though the token validated. Migration reality; the cut-over step (lock
   the local user) resolves it. Verified clean with the collision-free user.
3. IPA sudo takes over immediately on enrollment, the previously
   passwordless local sudo started demanding a password the moment SSSD's
   sudo provider went live. Expected, but startling if you forget.

Phase 3 essentially complete (password policy/OTP deferred). Next: phase 4
planning or k3d-tier parity.

## 2026-07-13 (later). Failover drill PASSED on RKE2: Phase 2 exit criteria met

Drill: scale dc1→0, operate via dc2, scale back, verify convergence. Results:

| Check | Result |
|---|---|
| kinit via dc2 (dc1 down) | OK |
| LDAP reads via dc2 | OK |
| CA role on dc2 | enabled |
| Non-allocating writes via dc2 | OK |
| **user-add via dc2** | **FAILED. DNA range gap (finding)** |
| Convergence dc2→dc1 after failback | OK (marker attribute replicated) |
| dc1 restart persistence | OK |
| dc2 restart persistence | OK (boots from PVC, no reinstall) |

### Finding: DNA ID-range gap on fresh replicas

`ipa user-add` via dc2 with dc1 down failed:
`Operations error: Allocation of a new value for range cn=posix ids... failed`.

FreeIPA's Distributed Numeric Assignment plugin hands each master a chunk of
the UID/GID range **lazily, on first allocation**. dc2 had never created a
user, owned no range, and couldn't claim one with dc1 (the range holder)
unreachable. A replica is NOT fully write-capable during a failover until it
has claimed a DNA chunk.

**Fix applied:** created (and removed) a user via dc2 with both DCs up.
Forces the range split. Verified with `ipa-replica-manage dnarange-show`:

```
dc1.ipa.sntb.lab: 1408400004-1408500499
dc2.ipa.sntb.lab: 1408500501-1408599999
```

**Runbook rule:** after every `ipa-replica-install`, immediately create a
throwaway user via the NEW replica to force its DNA chunk claim. Add to the
phase-4 deployment checklist.

### Testing note

First dc2 restart-verification raced itself: `kubectl delete pod --wait=false`
followed by a readiness poll matched the OLD terminating pod and exec'd into a
dying container ("Cannot contact any KDC", a false alarm). Wait for the new
pod (or use `--wait`) before verifying.

## 2026-07-13. RKE2 staging tier live: full topology, fixes proven distro-portable

### What was built (commit 3c04d77 + this one)

- ADR-0002 resolved: **RKE2** chosen. Tiers: k3d (dev) → RKE2 OrbStack VM
  (staging, `rke2-local` context) → RKE2 home lab (prod, phase 4).
- `clusters/rke2-local/`: bring-up runbook, MetalLB pool + L2 advert, CoreDNS
  rewrites as HelmChartConfig. `identity/freeipa/overlays/rke2-local/` with
  pinned per-DC LoadBalancer IPs (192.168.60.200/.201). `make rke2-*` targets.
- RKE2 makes explicit everything k3s bundles: MetalLB (no klipper-lb),
  local-path-provisioner (no default StorageClass), HelmChartConfig for
  CoreDNS (no coredns-custom import), PSA labels now load-bearing.

### Results

- **dc1 installed clean on the FIRST attempt**, all five k8s fixes from the
  07-09 session (wrapper identity + PrivateTmp, peer /etc/hosts mapping,
  publishNotReadyAddresses, IPA_SERVER_IP) are distro-portable, not k3d quirks.
- MetalLB verified end-to-end: WebUI reachable from the Mac at the LB IP.
- dc2 replica: **succeeded on attempt 3** after a capacity saga (below).
- Replication verified on RKE2: topology segment dc1↔dc2 (connectivity both),
  user round-trip dc1→dc2, cleanup replicated.

### The capacity saga (dc2 attempts 1–2 failed; root cause: VM starvation)

Symptoms: dc2's client-enrollment failed with "LDAP server is not responding"
(attempt 1) and `ipa-join: Couldn't resolve host name` (attempt 2); cluster
CoreDNS crashlooping (18 restarts) alongside autoscaler/metrics/ingress, all
timing out kubelet HTTP probes while raw TCP worked. VM load average 27–38 on
8 CPUs, <900MB available. The full RKE2 control plane + TWO FreeIPA DCs do not
fit in an 8GB VM.

Fixes (freed ~5GB):
1. `orbctl config set k8s.enable false`. OrbStack's built-in k8s (unused, and
   the culprit of the 07-09 wrong-context incident) was still burning a full
   control plane.
2. k3d cluster stopped while working on the RKE2 tier (`k3d cluster start
   sntb-local` to resume the dev tier).
3. RKE2 extras disabled in `/etc/rancher/rke2/config.yaml`:
   `disable: [rke2-ingress-nginx, rke2-metrics-server]`.

After: load ~2, 4.9GB available, attempt 3 sailed through.

**Phase-4 sizing rule derived:** RKE2 control plane (~2.5GB with extras
trimmed) + ~2.5GB per FreeIPA DC + real headroom. An 8GB node runs ONE DC
comfortably, not two. Spread DCs across nodes in the lab (which is the right
topology anyway).

### Other notes

- Rocky 9 + RKE2 requires the NetworkManager CNI-interface exclusion
  (`/etc/NetworkManager/conf.d/rke2-canal.conf`), pod→API "no route to host"
  on first boot without it.
- MetalLB pinned-IP annotation is `metallb.universe.tf/loadBalancerIPs`
  (`metallb.io/` is silently ignored).
- Stale-replica cleanup before every replica re-run: `ipa server-del
  dc2.ipa.sntb.lab --force` on dc1, else topology metadata blocks the re-join.
- k3d cluster is STOPPED (not deleted), its FreeIPA pair is intact on PVCs.
- Still pending from phase 2: the failover drill (either cluster).

## 2026-07-09. GSSAPI bug root-caused and FIXED; dc1 installs clean

### The root cause (Bug 4, "No valid Negotiate header")

Two stacked k8s-specific breaks, both invisible under docker:

1. **Server identity.** Apache derives its server name by reverse-resolving the
   pod IP through /etc/hosts, where kubelet's managed line puts the pod FQDN
   first. The image entrypoint fixes /etc/hosts on first boot only; kubelet
   regenerates the file on every container start, and systemd resets the
   hostname from kubelet's /etc/hostname (pod name). Docker sets both correctly
   via `--hostname`.
2. **PrivateTmp hides the gssproxy socket (the killer).** The image symlinks
   `/var/lib/gssproxy -> /tmp/var/lib/gssproxy`; RHEL's httpd.service runs with
   `PrivateTmp=yes`, so httpd workers get a private empty /tmp and the socket
   doesn't exist in their mount namespace. strace on a worker during the failing
   request: `connect(default.sock)=ENOENT` → fallback `open(/etc/krb5.keytab)=
   EACCES` (apache can't read it) → `SPNEGO cannot find mechanisms to negotiate`
   → 401 without `WWW-Authenticate: Negotiate` → ipa-client-install dies.
   Under docker the container lacks CAP_SYS_ADMIN, systemd silently skips the
   sandbox, and the bug never fires, our `privileged: true` is what armed it.

**Fix:** startup `command:` wrapper in both StatefulSets, writes /etc/hostname,
puts the IPA hostname first on kubelet's pod-IP /etc/hosts line, and drops
`PrivateTmp=false` into /usr/lib/systemd/system/httpd.service.d/. Validated
live before redeploying: authenticated `curl --negotiate` → HTTP 200 ping().

### Debugging notes worth keeping

- The 07-08 hairpin-NAT hypothesis was wrong; its `hostAliases: 127.0.0.1` fix
  crashed installs harder (FreeIPA refuses loopback-resolving hostnames).
  Reverted. Lesson: read the image entrypoint before patching around it.
- **False-positive trap:** an unauthenticated curl showing the Negotiate header
  proves nothing, mod_auth_gssapi only acquires creds when *processing* a
  token. Test with a real ticket (`kinit -kt /etc/krb5.keytab host/...`).
- Apache error_log timestamps are `[Thu Jul 09 ...]`, not ISO, grep accordingly.
- gssproxy `debug_level = 3` shows whether httpd ever contacts it (it didn't).
- The same acquire *worked* as a fresh apache-uid process, that narrowed it to
  the httpd process context, and strace closed the case.

### Other incidents this session

- **Mac sleep corrupted the k3d cluster's state** (OrbStack VM wedged mid-install
  on 07-08 night). After `orbctl stop/start`, kubectl's default context silently
  switched to OrbStack's built-in k8s cluster, a whole debugging cycle ran on
  the wrong cluster before the pod-CIDR mismatch (10.42.x vs 192.168.194.x) gave
  it away. Makefile now pins `kubectl --context k3d-sntb-local`; accidental
  deployment on the orbstack cluster removed. Run `caffeinate -dim` during installs.
- `make redeploy` target added (STSs + PVCs + re-apply in one step).

### Two more k8s bugs found and fixed during the dc2 replica install

- **Kube PTR records leak the cluster name.** Replica promotion reverse-resolves
  the master's IP; the PTR for a Service/pod IP answers with the cluster-internal
  name, and CoreDNS `rewrite` can't touch PTR record *data*, install fails with
  "host name does not match primary host name". Fix: each DC's wrapper maps the
  *peer's* IPA name to its Service ClusterIP in /etc/hosts (files win both
  directions, and the ClusterIP is stable across pod restarts).
- **conncheck vs readiness.** `ipa-replica-conncheck` has the master dial back
  into the still-installing replica, whose pod is NotReady, so its ClusterIP
  Service has no endpoints and every port "fails". Fix:
  `publishNotReadyAddresses: true` on both Services (the k8s switch for exactly
  this stateful-bootstrap pattern).
- Also: wrappers now export `IPA_SERVER_IP=<own Service ClusterIP>` so IPA
  advertises the stable Service IP instead of the ephemeral pod IP (a stale
  pod-IP A record for dc1 was already visible in warnings after its restart).

### Status. Phase 1 COMPLETE, Phase 2 replication live

- dc1: installed clean end-to-end (attempt #6). kinit-test passed (admin TGT +
  `ipa server-find`). Pod-restart persistence test passed: back `1/1 Ready` in
  <1 min from the /data PVC, no reinstall.
- dc2: replica install succeeded (attempt #3). CA + DNS roles.
- Replication verified: `ipa topologysegment-find domain` shows
  dc1↔dc2 (connectivity: both); user added on dc1 was readable on dc2 seconds
  later and deleted from dc2.
- Remaining for Phase 2 exit: the failover drill (scale dc1 to 0, kinit via
  dc2, scale back, verify convergence).

### Next session, pick up here

```sh
make status                                  # both DCs should be 1/1 Running
# 1. Failover drill (phase 2 exit):
kubectl --context k3d-sntb-local -n identity scale sts freeipa-dc1 --replicas=0
kubectl --context k3d-sntb-local -n identity exec freeipa-dc2-0 -- \
  bash -c 'echo "$PASSWORD" | kinit admin && ipa user-find --sizelimit 3'
kubectl --context k3d-sntb-local -n identity scale sts freeipa-dc1 --replicas=1
# wait for dc1 Ready, then verify convergence:
#   ipa topologysegment-find domain  (on either DC)
# 2. Visit the WebUI: https://localhost:4443 (accept the IPA CA cert)
# 3. Then phase 3 (see MASTER_PLAN): personal admin account, groups,
#    disable allow_all HBAC, sudo rules, enroll a test client
#    (docs/runbooks/client-enrollment.md)
```

Known open items (not blockers):
- WebUI at https://localhost:4443 never visited, sanity-check the LB port map.
- Both DCs' IPA DNS A records now hold Service ClusterIPs via IPA_SERVER_IP;
  confirm after the failover drill that records survived dc1's scale-down.
- `caffeinate -dim` during any long install. Mac sleep corrupts k3s state.

## 2026-07-07. First deploy: cluster up, DCs installed to 95%, one open bug

### Completed

- Phase 0 done: OrbStack (native arm64 engine), k3d v5.9.0, kubectl, kustomize installed.
- Repo created and pushed: https://github.com/jag18729/sntb-lab (private, HTTPS remote w/ gh credentials. SSH key not available in the working environment).
- Cluster `sntb-local` created (k3s v1.35.5), CoreDNS overrides applied, namespace + generated `freeipa-passwords` secret in place (`make show-password`).
- Confirmed `quay.io/freeipa/freeipa-server:rocky-9` pulls and runs natively on arm64; systemd boots fine under k3d with `privileged: true`.

### Bugs found and FIXED (in git)

1. **ConfigMap in wrong namespace**, the base's `namespace:` transform doesn't
   apply to overlay-generated ConfigMaps; `freeipa-config` landed in `default`
   → `CreateContainerConfigError`. Fix: `namespace: identity` in each overlay.
2. **`/dev/shm` too small**, k8s defaults pods to 64Mi; 389-DS needs ~550Mi
   for BDB region files (`bdb_no_diskspace`, dirsrv won't start). Fix: 1Gi
   memory-backed emptyDir at `/dev/shm` in both StatefulSets.
3. **Replica install race**, dc2's init gate checked dc1's LDAP (389), which
   answers minutes before `ipa-server-install` finishes, so `ipa-replica-install`
   ran against a half-built master and failed. Fix: gate on 443+88+53 (+30s
   settle); readiness/startup probes moved 389→443 for the same reason.
   **Note: fixed in manifests but not yet applied to the live cluster.**
   Applying would have restarted dc1 mid-install.

### OPEN BUG, resume here

dc1's `ipa-server-install` now gets through everything (dirsrv, KDC, custodia,
CA, SIDs) and fails at the **final stage**, "Configuring client side components"
(`ipa-client-install` running against itself):

```
KerberosError: No valid Negotiate header in server response
```

- Raised from the XML-RPC schema fetch (`client.forward('schema')` →
  `rpc.py _auth_complete`), full trace in `/data/var/log/ipaclient-install.log`
  on dc1's PVC.
- dc2's earlier replica failure ended in the same client-install step, so this
  is likely one root cause, not two bugs.

**Next debugging steps (planned, not yet run):**

1. `kubectl -n identity exec freeipa-dc1-0 -- tail -25 /var/log/httpd/error_log`.
   The server-side GSSAPI failure reason lives here.
2. Check `systemctl is-active gssproxy`, container clock (`date`), and
   `klist -kt /var/lib/ipa/gssproxy/http.keytab` on dc1.
3. Hypotheses, in order: gssproxy/httpd GSSAPI issue inside the container;
   name/IP mismatch (in-pod `dc1.ipa.sntb.lab` resolves to the Service
   ClusterIP via CoreDNS rewrite, while httpd sees the pod IP, may need
   `IPA_SERVER_IP` env or an /etc/hosts self-entry via `hostAliases`);
   clock skew (unlikely. OrbStack syncs from macOS).
4. Whatever the fix is, it goes into the base manifests + this log.

### Recovery procedure for next session

Both PVCs hold failed partial installs, start clean with the fixed manifests:

```sh
kubectl -n identity delete sts freeipa-dc1 freeipa-dc2
kubectl -n identity delete pvc data-freeipa-dc1-0 data-freeipa-dc2-0
kustomize build identity/freeipa/overlays/local | kubectl apply -f -
make logs-dc1   # ~15 min to the client-components stage, watch what happens there
```

(Cluster and secret survive; `make nuke` only if the cluster itself misbehaves.)
