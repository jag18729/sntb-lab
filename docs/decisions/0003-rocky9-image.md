# ADR-0003: FreeIPA image = quay.io/freeipa/freeipa-server:rocky-9

**Status:** accepted · 2026-07-07

## Context

The workstation is Apple Silicon (arm64); the home lab will likely be amd64.
Checked quay.io manifests directly: `rocky-9` and `almalinux-9` tags are
multi-arch (amd64 + arm64); the fedora tags checked were not available or
single-arch.

## Decision

Use `quay.io/freeipa/freeipa-server:rocky-9` everywhere. One tag, native
execution on both architectures, RHEL-compatible base (matches how this would
look in a professional shop). Pin to a digest when the homelab goes GitOps.

## Consequences

- No QEMU/Rosetta emulation locally (systemd + 389-DS under emulation would be
  painfully slow and flaky).
- Rocky 9 lifecycle runs to 2032; revisit at rocky-10 image availability.
