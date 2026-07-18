# ADR-0006: Network subsystem runs on containerlab + Nokia SR Linux, on the ThinkStation

Date: 2026-07-18
Status: accepted (image choice revised twice same day — see Revision history)

## Context

SNTB's first two subsystems (identity, messaging) are host/service infrastructure.
The next need is a **routing/network-protocol lab** — a place to build and break
real router topologies (BGP, OSPF, etc.) without touching production gear
(UDM, PA-220s, the Pi fleet).

Requirements:
- Free, no strings — no paid license, no gray-market image sourcing.
- Real NOS behavior, not FRR or another vendor-neutral CLI approximation.
- Fits the existing subsystem pattern: git-tracked topology-as-code, reproducible
  from a clean host.

### Revision history — two Cisco options ruled out same day (2026-07-18)

1. **Cisco XRd Control Plane ("XRd Free")** — the containerized IOS XR image
   has a genuinely license-free personal-use mode, but Cisco Software Central
   gates the *download* behind a service contract on the Cisco.com profile
   (direct purchase agreement or partner/reseller relationship). No contract,
   no download — ruled out.
2. **Cisco IOL** — containerlab's own docs (`containerlab.dev/manual/kinds/cisco_iol`)
   say the documented source is **Cisco's CML reference-platform (refplat)
   ISO**, i.e. it ships bundled with a CML license ($199/yr Personal edition),
   not as a standalone free download. Community-circulated IOL binaries exist
   outside that channel, but sourcing one is a legal gray area — ruled out as
   the basis for a repo instruction.

Both attempts hit the same wall: "free to run" and "free to obtain" are
different claims for Cisco NOS images, and only a CML purchase satisfies the
second one legitimately.

## Decision

**Nokia SR Linux** — genuinely free (no license, no account, no contract),
pulled anonymously from a public registry (`ghcr.io/nokia/srlinux`), with a
first-class official containerlab kind (`nokia_srlinux`). Not Cisco-branded,
but real BGP/OSPF/EVPN/etc. behavior, and it's what containerlab's own
tutorials are built around — better-trodden path than either Cisco option
would have been.

1. **containerlab** (Apache-2.0, apt-installed via the official install
   script) runs directly on the ThinkStation's Docker engine — no Kubernetes
   involved. Topology-as-code, not a long-lived service, so it doesn't need
   the k3d/RKE2/K3s promotion path the other subsystems use.
2. Image `ghcr.io/nokia/srlinux:latest`, pulled straight from GHCR — no
   `docker load`, no manual download step, no credentials. Anyone cloning the
   repo can run the topology with just `docker pull` + `containerlab deploy`.
3. Top-level dir **`network/`** holds containerlab topology files
   (`*.clab.yml`), mirroring how `identity/` and `messaging/` hold their
   subsystem's manifests.

## Consequences

- Fully reproducible from a clean host — no vendor account, no license file,
  no image to source out-of-band. This is a meaningfully simpler operational
  story than the Cisco path would have been at either checkpoint above.
- SR Linux images have been ARM64-native since release 24.10.1 (multi-arch
  manifest, automatic selection) — unlike the Cisco options, this could in
  principle run on pi2 later if that's ever worth revisiting. Not planned now
  (same reasoning as before: this is a learning/test lab, doesn't belong on
  the production K3s cluster).
- This subsystem has no persistent state to back up — topologies are
  ephemeral, `containerlab destroy` is always safe.
- If Cisco-specific CLI/behavior training is ever actually required (e.g. for
  a certification track), CML Personal remains the legitimate paid path —
  revisit then rather than routing around the licensing again.
