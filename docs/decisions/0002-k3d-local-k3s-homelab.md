# ADR-0002: k3d for dev; RKE2 for staging (local VM) and the home lab

**Status:** accepted · 2026-07-07, homelab decision resolved 2026-07-13

## Context

Phase 1 ran on a macOS arm64 workstation with no prior container tooling. The
home-lab distro was initially deferred between k3s and RKE2 (both Rancher
lineage). By 2026-07-13, phases 1–2 were working on k3d and the operator chose
to commit to RKE2 and start learning its mechanics before lab hardware exists.

## Decision

Three tiers, promote-through-environments:

1. **Dev — k3d** (`sntb-local`): disposable clusters, fastest iteration loop,
   ships local-path storage and klipper-lb out of the box. Stays.
2. **Staging — RKE2 in an OrbStack Linux VM** (`rke2` machine, Rocky 9 arm64,
   context `rke2-local`): real RKE2 mechanics on this workstation — Pod
   Security Admission, MetalLB, explicit storage provisioning, Helm-managed
   CoreDNS. Config in `clusters/rke2-local/`.
3. **Prod — RKE2 on home-lab hardware** (phase 4): same manifests, new overlay
   with the lab's MetalLB pool and real storage.

## What RKE2 changes vs k3s/k3d (the integration surface)

| Concern | k3s/k3d gives you | RKE2 requires |
|---|---|---|
| LoadBalancer | klipper-lb built in | MetalLB (or kube-vip) |
| StorageClass | local-path by default | install local-path-provisioner or Longhorn |
| CoreDNS custom config | imports `coredns-custom` ConfigMap | `HelmChartConfig` for `rke2-coredns` |
| Privileged pods | permissive by default | PSA labels on the namespace (enforce: privileged) |
| Security posture | lightweight defaults | CIS-oriented hardening (the learning payoff) |

`identity/freeipa/base/` is untouched by the distro change — the base/overlay
split exists exactly for this.

## Consequences

- Two live clusters on the workstation (k3d + RKE2 VM); kubectl contexts are
  pinned everywhere after the 2026-07-09 wrong-cluster incident.
- The privileged-pod PSA labels land in the base namespace (harmless on k3d,
  required posture-work on RKE2) — starts the phase-5 hardening conversation.
- Cluster-specific config stays quarantined in `clusters/<name>/`, never in
  `identity/`.
