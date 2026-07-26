# SNTB Scaling Plan — distribute across the fleet

**Goal:** move from "pi2 carries everything" to subsystems **spread across nodes with HA**.
Today pi2 runs identity `dc1`, Artemis, the backup/health CronJobs, *and* the pre-existing
prod apps — a single point of failure and a single memory budget. This plan spreads that
load, adds a second DC and broker resilience, promotes the DDI when its gates clear, and
rolls the fleet onto centralized identity.

Visual: [`architecture/topology.md`](architecture/topology.md). Day-2: [`OPERATIONS.md`](OPERATIONS.md).

---

## The fleet, scored for scaling

| Node | HW / arch | Constraint | Scale role |
|------|-----------|-----------|-----------|
| **pi2** (sentinel-node) | Pi 5, 16GB, NVMe, arm64 | already loaded (dc1 + Artemis + apps) | keep dc1; watch headroom (`kubectl top nodes`) |
| **pi0** | Pi 4B, 4GB, **SD**, arm64 | too little RAM + SD hazard | **IPA client**; keep AdGuard |
| **pi1** | Pi 4B, arm64 | **OUT — SD read-only, needs SD→SSD** | after fix: client, maybe obs tier |
| **pi3** | Pi 4B, **2GB**, arm64, Site-B | too small for a DC | **IPA client**; future dc3 site link |
| **rv2** | Orange Pi RV2, **riscv64**, 8GB, NVMe | **no riscv64 k8s/FreeIPA builds** | **IPA client only** (sssd/krb5 are ported) |
| **NEW node** | Pi 5 ≥8GB + NVMe (to acquire) | — | **dc2** host (the unblocker) |
| **ThinkStation** | Windows, WSL2, amd64 | desktop, not always-on | netlab + DDI; DDI→pi2 is gated |
| **MacBook Pro** | Apple Silicon, OrbStack | workstation | dev (k3d) + staging (RKE2 VM) |

### Capacity & placement rules (hard-won — do not violate)

1. **~2.5Gi per FreeIPA DC + ~2.5Gi control plane → one DC per 8GB node.** Two DCs + full
   control plane in 8GB = load 30 and probe-timeout crashloops that masquerade as "DNS broken."
   Spread DCs across nodes (which is the right HA topology anyway).
2. **SD cards corrupt under DB load.** Any identity/data node needs **NVMe**. pi1 proved the
   rule (card went read-only 2026-07-15).
3. **riscv64 (rv2) cannot run k8s or FreeIPA** — no builds. It can only ever be an **IPA client**.
4. **Measure before you place:** `kubectl --context sntb-homelab top nodes` /
   `top pods -A --sort-by=memory`. The ADR-0009 pi2 memory figure is stale; re-read it.

---

## Per-subsystem scale path

### Identity (FreeIPA) — the priority

- **Add `dc2` on a new ≥8GB NVMe node.** The `homelab` overlay already ships dc2 at
  `replicas: 0`; a second node is the only blocker. On join, **force the DNA range claim**
  immediately (throwaway `user-add` via the new replica) or it can't allocate UIDs during
  failover — the Phase-2 drill lesson. Verify `ipa-replica-manage dnarange-show`.
- **Payoffs:** true HA/failover, and the 12 benign healthcheck WARNINGs
  (IPADNSSystemRecordsCheck) clear once a second DC exists.
- **Enroll the fleet** onto FreeIPA (see below) — that is what makes centralized identity
  *used*, not just running.
- **Phase 4.5 (later):** `dc3` at Site-B over the Tailscale/PA-220 mesh → true multi-site.

### Messaging (Artemis)

- Today: single instance on pi2 (NodePort), backed by the PVC. Dev tier now also on the Mac
  k3d cluster (`messaging/artemis/overlays/local`, image `apache/activemq-artemis:2.44.0`).
- **Scale to HA** with an Artemis **shared-store or replication** pair on a second node
  (needs RWX storage or a replication topology — design when a node exists). Until then, the
  scale gap is a **backup CronJob for the broker** (the base ships one; it's homelab-only).
- Keep NodePort exposure — MetalLB's single pool IP is dedicated to dc1 (ADR-0007).

### DDI (SpatiumDDI) — gated

- Stays **shadow on the ThinkStation** until ADR-0009 gates clear: (a) pi2 memory headroom,
  (b) proven-useful, (c) an explicit `ddi.sntb.lab` delegation decision. The full pi2-K3s
  manifest design (Deployments/StatefulSets, NodePort shadow, docker-socket-proxy over
  Tailscale, pg_dump/restore migration, memory limits so beta DDI can't starve dc1) is banked
  in the planning notes — promotion is a reviewed apply, not a scramble.
- Going **authoritative** (real 53/67 + AdGuard delegation + UDM reservation) is a *separate*
  gated decision, recorded in its own ADR, UDM reservation first.

### Network lab (containerlab)

- Stays on the ThinkStation (no k8s). Scales by adding topologies / a routing protocol, which
  unlocks the DDI looking-glass BGP-peering integration candidate.

### Enroll the fleet onto FreeIPA

Order safest → riskiest, **per-host confirmation, break-glass account kept on each**:
**pi3** (Site-B monitor) → **rv2** (riscv64 *client*) → **pi0 last** (runs AdGuard/LAN DNS).
**pi1 excluded** until SD→SSD. Follow [`runbooks/client-enrollment.md`](runbooks/client-enrollment.md):
install `openssh-server` *before* enroll, OTP pre-registration, `udp_preference_limit=1`,
per-zone PA-220 ports 88/389/636/443/53/464. Gate on FreeIPA reachability from each zone.

---

## Phased roadmap (ordered; each gated)

1. **Acquire the dc2 node** — Pi 5 ≥8GB + NVMe HAT/SSD (~$70 where missing). The single
   biggest unblocker; everything HA depends on it.
2. **Stand up dc2** — scale the overlay replica up on the new node, force the DNA claim,
   verify replication + failover; the 12 DNS WARNINGs clear.
3. **Enroll the fleet** (pi3 → rv2 → pi0), keeping break-glass accounts.
4. **Broker durability** — deploy the Artemis backup CronJob; design shared-store HA when a
   node is free.
5. **DDI promotion** — only once its three gates clear; then, separately, the authoritative
   cutover.
6. **UDM hardening** (needs UDM reachable) — DHCP reservation for `.60`, static lease for pi2
   `.52`, `ipa.sntb.lab` search domain.
7. **pi1 recovery** — SD→SSD, then re-add to the fleet (obs tier and/or client).
8. **Phase 4.5** — dc3 at Site-B over the mesh; cross-host federation design is in
   [ADR-0011](decisions/0011-defer-cross-host-federation.md).

## What to buy next

- **One Pi 5 (8GB or 16GB) + NVMe HAT + SSD** → the dc2 host. Unblocks steps 2–4.
- (Optional) an SSD for pi1's SD→SSD migration → returns pi1 to service.

---

## Related

- Diagrams: [`architecture/topology.md`](architecture/topology.md)
- Agent guide: [`../CLAUDE.md`](../CLAUDE.md) · Operations: [`OPERATIONS.md`](OPERATIONS.md)
- Roadmap + phase status: [`MASTER_PLAN.md`](MASTER_PLAN.md)
- Deferred multi-site federation: [ADR-0011](decisions/0011-defer-cross-host-federation.md)
