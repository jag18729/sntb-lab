# ADR-0002: k3d for local dev; k3s/RKE2 family targeted for the home lab

**Status:** accepted (local) / provisional (homelab) · 2026-07-07

## Context

Phase 1 runs on a macOS arm64 workstation with no prior container tooling. The
home-lab distro is undecided but the operator is considering the Rancher family
(k3s, RKE2).

## Decision

Local: **k3d** (k3s in Docker) — disposable clusters from a declarative config,
ships local-path storage and klipper-lb out of the box, and behaves like the
probable homelab target. Homelab: defer the k3s vs RKE2 choice to phase 4;
manifests stay distro-agnostic (plain Kustomize, no k3s-specific resources
except the CoreDNS override, which is isolated under `clusters/local/`).

## Consequences

- What works on k3d transfers to k3s with minimal surprises; RKE2 adds
  pod-security posture work for the privileged FreeIPA pods.
- Cluster-specific config is quarantined in `clusters/<name>/`, never in
  `identity/`.
