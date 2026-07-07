# ADR-0001: Run FreeIPA DCs on Kubernetes as StatefulSet-per-DC

**Status:** accepted · 2026-07-07

## Context

SNTB needs centralized identity (2 FreeIPA DCs). The operator wants Kubernetes
as the platform, locally first and then in the home lab. FreeIPA upstream
supports containers (freeipa-container) under Docker/Podman but does not
officially support Kubernetes: DCs are stateful, identity-pinned, run systemd,
and need privileged pods.

## Decision

Run each DC as its own single-replica StatefulSet with a pinned IPA hostname
(`IPA_SERVER_HOSTNAME`), a dedicated `/data` PVC, privileged securityContext,
and per-DC Services. Never scale a DC StatefulSet above 1; adding a DC means
adding a new StatefulSet + `ipa-replica-install`.

## Consequences

- We own the operational glue (install ordering, probes, DNS bootstrap,
  backup/restore) that a supported platform would provide.
- Excellent learning value and full GitOps-ability of the identity plane.
- Fallback if it becomes untenable: FreeIPA in two small VMs, everything else
  stays in k8s. Manifest structure keeps this cheap (identity config and docs
  are platform-independent).
