# ADR-0011: Defer cross-host FreeIPA federation (MacBook ↔ THinkStation)

Date: 2026-07-26
Status: Accepted

## Context

A proposal surfaced to federate the two developer workstations — the MacBook Pro
(OrbStack) and the Windows THinkStation (Rancher Desktop / WSL2) — into one FreeIPA
realm now, with a domain controller on each host replicating across the Tailscale mesh.

Weighed against the current state, this is premature:

- **The essentials are already placed and the priority is elsewhere.** `dc1` is live on
  pi2; Artemis, backups, and healthcheck are live on pi2; netlab + the DDI stack run on
  the THinkStation. The near-term work is consolidating/using those (the DDI, host
  enrollment, docs), not adding a second replicating realm.
- **Cross-cluster FreeIPA replication is genuinely hard here.** The DCs live *inside
  separate Kubernetes clusters on separate physical hosts*. FreeIPA is acutely
  hostname/IP/PTR-sensitive (the entire WORKLOG bug ledger — GSSAPI/PrivateTmp, PTR
  mismatch, conncheck dial-back — is that sensitivity). Making two in-cluster DCs reach
  each other across a mesh is a real networking project, not a config toggle.
- **Realm-collision risk.** Federating the workstations under the locked `IPA.SNTB.LAB`
  realm would preempt the eventual Pi home-lab prod realm; it would have to be torn down
  or migrated before Phase 4 completes.
- **Reachability blockers right now.** The UDM (`192.168.50.1`) is unreachable and pi1 is
  out of service, so the live substrate for a federation experiment is not even fully up.

## Decision

**Defer cross-host federation.** Do no cross-host DC replication work now. Keep each
platform's stack **independent** — the same manifests deployed side by side as a
portability matrix (see `docs/runbooks/testing-macos.md` and `testing-windows.md`), not a
joined realm.

When it is revisited, the intended shape (captured so it isn't re-derived) is:

1. **Mesh exposure: the Tailscale Kubernetes operator.** Install it on each cluster and
   expose each DC Service onto the tailnet with a stable MagicDNS name under the tailnet
   **`tailnet-name.ts.net`** + a 100.x IP. This is the cleanest per-service exposure
   and works identically on OrbStack and Rancher Desktop. (Alternatives considered:
   per-host subnet routers advertising each cluster's MetalLB range; host Tailscale +
   NodePort port-mapping — both messier for FreeIPA's many ports.)

   Note the identity-binding trap that applies to *any* mesh exposure of FreeIPA:
   Kerberos principals and the TLS cert are bound to `dc1.ipa.sntb.lab`, so clients must
   keep using that name and have it resolve to the mesh address — never connect by the
   mesh name directly. Worked example in
   [`../runbooks/tailscale-services.md`](../runbooks/tailscale-services.md).
2. **Realm: a dedicated, disposable test realm** (e.g. domain `fed.sntb.lab`, realm
   `FED.SNTB.LAB`) so the experiment never collides with the future Pi prod
   `IPA.SNTB.LAB`.
3. **Tier: RKE2 on both hosts** (OrbStack Rocky 9 VM on the Mac; a WSL2 Rocky 9 distro on
   Windows) — both already use MetalLB LoadBalancer IPs, the realistic path to stable
   cross-host addressing and closest to the eventual Pi prod.
4. **Force the DNA range claim** on the second DC right after the replica install (the
   Phase-2 failover-drill lesson), and remember peer `/etc/hosts` mapping to Service
   ClusterIPs and `publishNotReadyAddresses` — the cross-cluster equivalents of the
   in-cluster replica fixes.

## Consequences

- The two platforms stay independent; the portability matrix in the testing runbooks is
  the deliverable, not a shared realm.
- No risk to the locked `IPA.SNTB.LAB` realm or the Phase-4 Pi build.
- The design above is banked; a future ADR (superseding this one) will record the
  execution decision once the essentials are consolidated and the UDM/pi1 are back.
- The path also generalizes to the real Phase-4.5 goal — a third DC at the Site-B site
  over the Tailscale/PA-220 mesh — so the operator-exposure work is not throwaway.
