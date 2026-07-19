# ADR-0007: Messaging subsystem is Apache ActiveMQ Artemis on pi2 K3s, exposed via NodePort

Date: 2026-07-17
Status: Accepted

## Context

SNTB's second subsystem, after identity, is a message broker for the rest of
the lab to use: queues, topics, and pub/sub across AMQP, MQTT, STOMP, and
Artemis's native core protocol.

Requirements:
- Runs on the same pi2 K3s cluster as identity, rather than standing up new
  infrastructure just for one broker.
- Reachable from outside the cluster, at fixed, predictable ports.
- Reproducible from a clean image build, since Docker Hub's official
  `apache/activemq-artemis` image had stopped publishing past 2.44.0 and the
  lab wants 2.55.0 to match the local learning install.

## Decision

1. **Image built on pi2 from the upstream binary tarball**, not pulled from a
   registry. `messaging/artemis/image/Dockerfile` extracts
   `apache-artemis-2.55.0-bin.tar.gz` onto `eclipse-temurin:21-jre-noble`. Built
   directly on pi2 (native arm64) so cri-dockerd's shared image store picks it
   up with no registry involved, `imagePullPolicy: IfNotPresent`.
2. **Single StatefulSet, one replica** (`messaging/artemis/base/statefulset.yaml`).
   The broker's entire runtime state (`broker.xml`, users, roles, journal,
   paging) lives on the PVC. Env vars only take effect on the very first
   `artemis create` against an empty volume, matching the FreeIPA pattern in
   identity of "state lives on disk, not in the pod spec."
3. **External access via NodePort, not MetalLB.** The homelab's MetalLB pool
   is a single `/32` dedicated to FreeIPA's dc1 (192.168.50.60, ADR-0005).
   Rather than carve out a second pool, Artemis is reachable directly at the
   node IP (192.168.50.52) or pi2's Tailscale IP (100.64.0.10) on fixed
   NodePorts: core 30616, console 30161, AMQP 30672, MQTT 30883.
4. Namespace `messaging`, separate from `identity`, same cluster.
5. **Pod Security hardening applied at deploy, not deferred**, unlike identity
   (FreeIPA needs `privileged: true` for systemd-in-container, tracked as a
   phase-5 item there). Artemis has no such constraint: the image already
   drops to uid 1001, so the StatefulSet runs `runAsNonRoot`,
   `allowPrivilegeEscalation: false`, and drops all capabilities from day one.
6. **Readiness/liveness probe on the console (`httpGet /console:8161`), not a
   bare TCP accept.** A TCP accept succeeds before Hawtio/Jolokia has finished
   initializing; the HTTP probe is a strictly stronger "is it actually usable"
   signal, and needs no credentials.
7. **CPU capped at 1 core** (`limits.cpu: "1"`), memory limit unchanged at
   2560Mi. pi2 is shared with FreeIPA dc1; this bounds worst-case
   noisy-neighbor impact. No CPU limit had been set previously; this was an
   intentional gap closed on 2026-07-19, not a reaction to an observed problem.
8. **Daily backup CronJob** (`messaging/artemis/base/backup-cronjob.yaml`)
   replaces the earlier manual `tar` snapshot. Mounts the broker PVC
   read-only plus a dedicated 2Gi `artemis-backups` PVC, snapshots nightly at
   03:00, retains 7 days via `find -mtime +7 -delete` in the job itself.
9. **Repeatable smoke test** (`messaging/artemis/scripts/validate.sh`, `make
   ms-validate`): checks pod/PVC health, all four protocol ports, and re-runs
   the PV-survival drill (produce N persistent messages, delete the pod,
   confirm the same PV reattaches and all N messages are still consumable).
   No test tooling had existed for either subsystem before this.

## Consequences

- No MetalLB pool contention with identity. Simpler to reason about at the
  cost of NodePort's usual tradeoffs (fixed high port numbers, traffic hits
  every node even though only pi2 runs the pod).
- The admin credentials (Secret `artemis-admin`) are created out-of-band and
  never committed, same discipline as `freeipa-passwords`.
- Rebuilding the image means repeating the manual build-on-pi2 step. This is
  acceptable for a single-broker lab, but if this subsystem ever needs
  reproducible CI builds, revisit with a proper image registry.
- Verified 2026-07-17: 100-message round trip, and a pod-delete persistence
  drill (broker state survived a pod recreation against the same PVC).
- Verified 2026-07-19: security-hardened StatefulSet reapplied cleanly, pod
  came back Ready running as uid 1001 with all capabilities dropped;
  `make ms-validate` passes end-to-end; a manually triggered backup Job wrote
  a tarball to `artemis-backups` and pruning logic ran correctly.
- Deliberately still deferred: Prometheus metrics plugin, HA live/backup
  broker pair, and SOPS/sealed-secrets for `artemis-admin` (identity doesn't
  do secret sealing yet either; a repo-wide pattern change, not specific to
  this subsystem).
