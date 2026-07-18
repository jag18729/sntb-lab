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
