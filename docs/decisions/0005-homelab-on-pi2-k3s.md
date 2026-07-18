# ADR-0005: Phase 4 runs on pi2's existing K3s, single-DC interim

Date: 2026-07-17
Status: accepted (supersedes the RKE2 + two-DC portion of the 2026-07-13
phase-4 decisions; everything else from that decision set stands)

## Context

The locked phase-4 plan called for RKE2 on consolidated Pi hardware with both
DCs at Site-A. Reality on deploy day:

- pi2 (Pi 5, 16GB, NVMe) is the only node meeting the identity sizing rule.
  It already runs K3s v1.34 with six production namespaces (guardquote, sentinel,
  heirloom, marketpulse, monitoring, nettools). RKE2 cannot coexist with K3s
  on one host. Replacing K3s means migrating all of that for zero functional
  gain (the RKE2 staging tier already proved the manifests are distro-portable).
- No second >=8GB node exists yet. pi1 (Pi 4, 8GB) fails the storage rule,
  and on deploy day its SD card was found emergency-read-only (ext4 journal
  abort), proving the "SD cards are an etcd/389-DS corruption hazard" clause
  in the worst way.

## Decision

1. **dc1 deploys to pi2's existing K3s cluster** via a `homelab` overlay.
   RKE2 remains the choice for any *new* cluster built for SNTB, but we do
   not replace a healthy production K3s to satisfy a distro preference.
2. **Single-DC posture for now**: dc2's StatefulSet ships in the overlay at
   `replicas: 0`, keeping the topology intent, conncheck plumbing, and
   Services in git. dc2 scales up when a second >=8GB NVMe node exists
   (MASTER_PLAN phase-4 hardware task).
3. dc1's identity IP is **192.168.50.60** (MetalLB L2 on pi2's eth2, matrix
   LAN). Reachable fleet-wide without per-zone PA-220 rules for DNS.
   Enrollment ports get per-zone rules host by host as clients enroll.

## Consequences

- Accepted risk: identity shares a failure domain with pi2's production
  stack until dc2 lands elsewhere. Mitigations: PVC on NVMe, `ipa-backup`
  CronJob (phase 5), break-glass local accounts stay on every host.
- The interim single DC makes the phase-5 backup/restore drill *mandatory*
  before any real host is enrolled beyond test scope.
- Cluster-specific facts the overlay depends on (sentinel.local cluster
  domain, servicelb disabled, docker runtime) are documented in
  clusters/homelab/README.md.
