# ADR-0006: Network subsystem runs on containerlab and Nokia SR Linux, on the ThinkStation

Date: 2026-07-18
Status: Accepted. Image choice revised twice the same day, see Revision history.

## Context

SNTB's first two subsystems (identity, messaging) are host and service
infrastructure. The next need is a **routing and network-protocol lab**, a
place to build and break real router topologies (BGP, OSPF, and so on)
without touching production gear (UDM, PA-220s, the Pi fleet).

Requirements:
- Free, no strings. No paid license, no gray-market image sourcing.
- Real NOS behavior, not FRR or another vendor-neutral CLI approximation.
- Fits the existing subsystem pattern: git-tracked topology-as-code,
  reproducible from a clean host.

### Revision history: two Cisco options ruled out the same day (2026-07-18)

1. **Cisco XRd Control Plane ("XRd Free").** The containerized IOS XR image
   has a genuinely license-free personal-use mode. But Cisco Software Central
   gates the download behind a service contract on the Cisco.com profile
   (a direct purchase agreement, or a partner/reseller relationship). No
   contract, no download. Ruled out.
2. **Cisco IOL.** Containerlab's own docs (`containerlab.dev/manual/kinds/cisco_iol`)
   say the documented source is **Cisco's CML reference-platform (refplat)
   ISO**. That means it ships bundled with a CML license ($199/yr Personal
   edition), not as a standalone free download. Community-circulated IOL
   binaries exist outside that channel, but sourcing one is a legal gray
   area. Ruled out as the basis for a repo instruction.

Both attempts hit the same wall. "Free to run" and "free to obtain" are
different claims for Cisco NOS images. Only a CML purchase satisfies the
second one legitimately.

## Decision

**Nokia SR Linux.** Genuinely free: no license, no account, no contract.
Pulled anonymously from a public registry (`ghcr.io/nokia/srlinux`), with a
first-class official containerlab kind (`nokia_srlinux`). Not Cisco-branded,
but real BGP, OSPF, EVPN, and similar protocol behavior, and it's what
containerlab's own tutorials are built around. Better-trodden path than
either Cisco option would have been.

1. **containerlab** (Apache-2.0, installed via the official install script)
   runs directly on the ThinkStation's Docker engine. No Kubernetes involved.
   This is topology-as-code, not a long-lived service, so it doesn't need
   the k3d/RKE2/K3s promotion path the other subsystems use.
2. Image `ghcr.io/nokia/srlinux:latest`, pulled straight from GHCR. No
   `docker load`, no manual download step, no credentials. Anyone cloning the
   repo can run the topology with just `docker pull` and `containerlab deploy`.
3. Top-level dir **`network/`** holds containerlab topology files
   (`*.clab.yml`), mirroring how `identity/` and `messaging/` hold their
   subsystem's manifests.

## Consequences

- Fully reproducible from a clean host. No vendor account, no license file,
  no image to source out-of-band. This is a simpler operational story than
  the Cisco path would have been at either checkpoint above.
- SR Linux images have been ARM64-native since release 24.10.1, with
  automatic architecture selection. Unlike the Cisco options, this could in
  principle run on pi2 later if that's worth revisiting. Not planned now,
  for the same reason as before: this is a learning and test lab, and
  doesn't belong on the production K3s cluster.
- This subsystem has no persistent state to back up. Topologies are
  ephemeral, so `containerlab destroy` is always safe.
- If Cisco-specific CLI or behavior training is ever actually required, for
  example for a certification track, CML Personal remains the legitimate
  paid path. Revisit then, rather than routing around the licensing again.
