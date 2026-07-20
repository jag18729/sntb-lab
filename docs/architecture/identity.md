# Identity subsystem architecture: FreeIPA on Kubernetes

## Topology

```
                     external DNS (sntb.lab)            DHCP (external)
                            │  delegates
                            ▼
                     ipa.sntb.lab (zone served by both DCs)
                            │
        ┌───────────────────┴───────────────────┐
        │                                       │
  dc1.ipa.sntb.lab                        dc2.ipa.sntb.lab
  StatefulSet freeipa-dc1 (1 pod)         StatefulSet freeipa-dc2 (1 pod)
  first master: CA, DNS, KRA-less         replica: CA + DNS roles
  PVC /data (all IPA state)               PVC /data
        └────────── 389-DS multi-master replication ──────────┘

  Clients (SSSD): Kerberos 88/464, LDAP 389/636, HTTPS 443, DNS 53
```

Two independent single-replica StatefulSets, **not** one StatefulSet with
`replicas: 2`, because FreeIPA replicas are individually-identified servers
(distinct certs, replication agreements, DNS records), not interchangeable pods.
Each DC keeps its entire state under `/data` (the image symlinks `/etc`, `/var`
internals there), so a pod reschedule is a reboot, not a reinstall.

## Why the pod spec looks the way it does

| Setting | Reason |
|---------|--------|
| `privileged: true` | The image boots systemd, which manages cgroups. Unprivileged systemd-in-k8s is possible but fragile across runtimes. Hardening to a minimal capability set is a phase-5 task. |
| `IPA_SERVER_HOSTNAME` env | Pins the IPA identity (`dc1.ipa.sntb.lab`) independent of the pod's kube hostname. |
| tmpfs at `/run`, `/tmp` | systemd requirement. |
| 1Gi tmpfs at `/dev/shm` | k8s defaults pods to a 64Mi `/dev/shm`; 389-DS needs ~550Mi there for BDB region files or `dirsrv` fails to start (`bdb_no_diskspace`). |
| `--no-ntp` | chronyd can't set the clock in a container; node time must be NTP-correct. |
| `--setup-dns --auto-forwarders --no-dnssec-validation` | Each DC serves the delegated zone; forwards everything else to the cluster resolver. DNSSEC validation off because upstream is CoreDNS. |
| Startup/readiness probes: TCP :443, up to ~30 min | First boot runs a full `ipa-server-install` or `ipa-replica-install`. Probing 389 is wrong: LDAP answers minutes before the install finishes. httpd (443) is the late, honest signal. |
| dc2 init container waits for dc1 :443+:88+:53 | Replica install must not start until the master is *fully* installed. Gating on LDAP alone races it against a half-built master (learned the hard way on first deploy). |

## Networking

- Per-DC ClusterIP Services (`freeipa-dc1`, `freeipa-dc2`) carry all protocols:
  80/443 (WebUI+API), 389/636 (LDAP/S), 88/464 TCP+UDP (Kerberos), 53 TCP+UDP (DNS).
- **In-cluster name resolution:** CoreDNS custom overrides rewrite
  `dc1.ipa.sntb.lab` to `freeipa-dc1.identity.svc.cluster.local` (and dc2), so the
  replica can find the master before IPA DNS exists. Lives in
  `clusters/local/coredns-custom.yaml` (k3s imports `coredns-custom` ConfigMap).
- **Local overlay:** dc1's Service is patched to `LoadBalancer`; k3d maps host
  ports (4443→443, 4389→389, 4088→88, 4053→53) so the Mac can reach the WebUI,
  LDAP, and Kerberos. Kerberos is used TCP-only from outside the cluster.
- **Homelab overlay (future):** MetalLB/kube-vip assigns each DC a fixed lab IP;
  the external DNS delegates `ipa.sntb.lab` to those IPs. No port remapping.

## Secrets

One secret (`freeipa-passwords/password`) seeds both the Directory Manager and
`admin` passwords via the image's `PASSWORD` env, and authenticates the replica
join. Created out-of-band by `make deploy` for now, moves to SOPS+age when the
repo goes GitOps (phase 5). **Never commit it.**

## Storage

10 Gi PVC per DC (default StorageClass: `local-path` on k3d/k3s). IPA data is
small. The CA and 389-DS changelogs grow slowly. PVC snapshots alone are not a
supported IPA backup. Backups are built (2026-07-20): the `freeipa-backup`
CronJob runs `ipa-backup --data --online` in dc1 and copies the result to a
dedicated `freeipa-backups` PVC, with a manual pull to the workstation. The
restore is proven and the single-NVMe limit is documented. See
[ADR-0010](../decisions/0010-backup-restore-healthcheck.md) and the
[backup-restore runbook](../runbooks/backup-restore.md).

## What is deliberately not here

- **DNS for the parent zone and DHCP.** Stays on external infrastructure. FreeIPA
  only owns its delegated subzone (ADR-0004).
- **NTP.** A node-level concern.
- **Ingress.** IPA terminates its own TLS with certs from its own CA. Fronting
  it with an ingress controller breaks Kerberos negotiation and cert pinning.
  Direct Service exposure only.
