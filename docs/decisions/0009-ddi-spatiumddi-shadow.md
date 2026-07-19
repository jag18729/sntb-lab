# ADR-0009: DDI subsystem is SpatiumDDI in shadow mode on the ThinkStation

Date: 2026-07-19
Status: Accepted

## Context

The master plan's phase 5 has foreshadowed a DNS/DHCP subsystem since the
delegation decision (ADR-0004): parent DNS and DHCP stay external to
FreeIPA, served by a future SNTB subsystem, "likely BIND or Kea". This ADR
is that subsystem arriving, not new scope.

Requirements:

- One control plane over DNS, DHCP, and IPAM, rather than hand-managing
  BIND and Kea configs on separate hosts.
- Zero impact on production name resolution and addressing: AdGuard
  (pi0/pi1) and the UDM's DHCP server are live for the whole LAN and must
  stay authoritative until a deliberate cutover decision.
- Fits the repo's subsystem pattern: pinned versions, tracked config,
  secrets out-of-band, Makefile targets.

## Decision

1. **SpatiumDDI** (github.com/spatiumddi/spatiumddi, Apache-2.0, beta),
   pinned to CalVer tag `2026.07.11-1`. It drives BIND9 DNS agents and Kea
   DHCP agents from a single control plane with built-in IPAM, exactly the
   BIND/Kea shape the master plan foreshadowed but with one pane of glass.
   Its integration surface also matches gear already in this lab: UniFi,
   Tailscale, Palo Alto, Kubernetes, and Docker.
2. **Docker Compose on the ThinkStation, not pi2 K3s.** Three reasons, none
   of them CPU architecture: pi2 memory was at 62% (10126Mi) on 2026-07-19
   with FreeIPA dc1 and Artemis resident; SpatiumDDI is beta software; and
   the repo already has a tier-promotion precedent (identity went
   workstation k3d, then RKE2 staging, then pi2, ADR-0002/ADR-0005).
   The images at the pinned tag are multi-arch amd64+arm64 (verified via
   `docker manifest inspect`), so architecture does **not** block eventual
   pi2 promotion.
3. **Shadow mode via offset host ports**: DNS on 1053, DHCP on 6767. On
   offset ports the stack cannot capture real LAN DNS or DHCP traffic even
   by accident; AdGuard and the UDM stay authoritative, and `ddi.sntb.lab`
   is not delegated from AdGuard. The stack still proves the whole
   control-plane-to-agent sync path and holds the lab address plan.
4. **Docker socket mounted read-only into api and worker** so the Docker
   integration discovers the containerlab containers: cross-subsystem
   visibility into the network lab with no agent installed there.
5. **Promotion to pi2 is gated, not drifted into.** Gates: (a) pi2 memory
   headroom re-measured and sufficient; (b) the subsystem has proven useful
   in shadow (address plan actually maintained, sync path exercised over
   time); (c) an explicit decision to delegate `ddi.sntb.lab` from AdGuard,
   following the ADR-0004 delegation model.

## Consequences

- Production DNS/DHCP is untouched by construction. Verified 2026-07-19:
  nothing listens on real port 67 on the host (only 6767), and normal
  resolution via 192.168.50.1 still works while the stack runs.
- Secrets discipline matches the other subsystems: real values live in the
  untracked `ddi/compose/.env` (chmod 600); the changed admin credentials
  live in a separate untracked `ddi/compose/.env.admin` that compose does
  not load, keeping them out of container environments. The repo carries
  `.env.example` with placeholders and generation commands only.
- Beta software risk is contained by the version pin (bump deliberately),
  the shadow posture (worst case is a broken shadow, not a broken LAN), and
  postgres state in a named volume that survives `make ddi-down`.
- Running on the ThinkStation means the subsystem is only up when that host
  is; acceptable for shadow mode, and one more reason promotion to pi2 is
  the long-term home if the subsystem earns it.
- Validated 2026-07-19 (full run): all services healthy, migrate exited 0;
  API `/health/live` returns 200; `dig @127.0.0.1 -p 1053
  test.ddi.sntb.lab` returns 192.168.50.52, proving control-plane-to-agent
  sync; the Kea agent reports synced config; Docker discovery mirrors
  clab-netlab-r1/r2 into IPAM; zone, records, and IPAM data survive a full
  down/up cycle.
