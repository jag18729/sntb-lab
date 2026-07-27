# SNTB: Space Network Test Bed

Infrastructure monorepo for the Space Network Test Bed. A professional-grade home
lab built subsystem by subsystem.

- **identity**: two FreeIPA domain controllers running on Kubernetes. They replace
  per-host local accounts ("Linux-Auth") with centralized users, Kerberos SSO,
  HBAC, and sudo policy.
- **messaging**: Apache ActiveMQ Artemis, a message broker for the rest of the
  lab (AMQP, MQTT, STOMP, and Artemis's native core protocol).
- **network**: a containerlab routing and protocol lab, separate from production
  gear, with a telemetry bridge streaming router state into the broker.
- **ddi**: SpatiumDDI (DNS/DHCP/IPAM) in shadow mode: one control plane over
  BIND9 and Kea agents on offset ports, holding the lab address plan.

## Repo map

```
sntb/
├── docs/
│   ├── MASTER_PLAN.md           # Phased roadmap. Start here.
│   ├── architecture/
│   │   ├── identity.md          # FreeIPA topology, DNS, storage, security design
│   │   ├── messaging.md         # Artemis topology, image build, secrets, storage
│   │   ├── network-lab.md       # containerlab plus SR Linux setup and usage
│   │   ├── ddi.md               # SpatiumDDI topology, ports, config runbook
│   │   └── system-integration.md # Cross-subsystem view: what connects to what
│   ├── decisions/               # Architecture Decision Records (ADRs)
│   └── runbooks/
│       └── client-enrollment.md # Moving a host off local auth onto FreeIPA
├── identity/
│   └── freeipa/
│       ├── base/                # Kustomize base: 2 DC StatefulSets + Services
│       └── overlays/
│           ├── local/           # dev: k3d on the workstation
│           ├── rke2-local/      # staging: RKE2 in an OrbStack VM (MetalLB IPs)
│           └── homelab/         # Phase 4: pi2 K3s production tier (dc1 live)
├── messaging/
│   └── artemis/
│       ├── image/               # Dockerfile, built on pi2 from the upstream tarball
│       ├── base/                # Kustomize base: StatefulSet + headless/NodePort Services
│       └── overlays/
│           └── homelab/         # pi2 K3s: local-path storage class, live
├── clusters/
│   ├── local/                   # k3d cluster config + CoreDNS customization
│   ├── rke2-local/              # RKE2 VM runbook, MetalLB pool, CoreDNS HelmChartConfig
│   └── homelab/                 # pi2 K3s: MetalLB pool, CoreDNS custom, bring-up runbook
├── network/
│   ├── scripts/                 # telemetry-bridge.sh: gNMI to Artemis MQTT (ADR-0008)
│   └── topologies/              # containerlab topologies (Nokia SR Linux, ADR-0006)
├── ddi/
│   ├── compose/                 # SpatiumDDI stack, pinned; secrets in untracked .env
│   └── README.md                # Shadow-mode DNS/DHCP/IPAM bring-up (ADR-0009)
├── scripts/
│   ├── bootstrap-local.sh       # One-shot local bring-up
│   └── phase3-identity.sh       # Idempotent directory design (users/HBAC/sudo)
└── Makefile                     # make tools / up / deploy / status / down
```

## Quick start (local, phase 1)

Requires a Docker engine (OrbStack or Docker Desktop) running on this Mac.

```sh
make tools     # brew-install k3d, kubectl, kustomize
make up        # create the k3d cluster (sntb-local) + CoreDNS overrides
make deploy    # generate admin secret, deploy dc1 + dc2
make status    # watch the install (dc1 takes ~10 min, then dc2 joins)
```

Then see [docs/runbooks/client-enrollment.md](docs/runbooks/client-enrollment.md)
to enroll a test client and log in with a FreeIPA identity.

## Status

| Phase | Scope | State |
|-------|-------|-------|
| 0 | Workstation tooling bootstrap | **Done.** OrbStack, k3d, kubectl, kustomize. |
| 1 | dc1 on local k3d | **Done.** Clean install, kinit and restart persistence verified. |
| 2 | dc2 replica plus failover test | **Done.** Failover drill passed on the RKE2 tier. DNA range gap found and fixed. |
| - | RKE2 staging tier (`rke2-local`, ADR-0002) | **Live.** Full topology on RKE2 in an OrbStack VM. MetalLB, PSA, explicit storage. |
| 3 | Identity design (users, groups, HBAC, sudo) plus client enrollment | **Done.** allow_all off, SSO ssh and central sudo proven, scripted in `scripts/phase3-identity.sh`. |
| 4 | Home lab deployment (`homelab` overlay on pi2 K3s, ADR-0005) | **dc1 live at 192.168.50.60.** Single-DC interim, dc2 awaits a second node. |
| 5 | Backups, monitoring, SOPS, fleet enrollments | **Backups + monitoring done (2026-07-20).** Nightly `ipa-backup` + rehearsed restore + `ipa-healthcheck` on dc1. Fleet enrollment unblocked; SOPS+age still open. |
| - | Messaging: Artemis on pi2 K3s, NodePort (ADR-0007) | **Live at 192.168.50.52 (NodePorts 30616/30161/30672/30883).** 100-message round trip and pod-delete persistence drill both passed. Dev tier also live on the Mac k3d cluster (`messaging/artemis/overlays/local`, 2026-07-26). |
| - | Network lab (containerlab plus Nokia SR Linux, ADR-0006) | **Live.** Image pulled, topology deployed on the ThinkStation. Cisco XRd Free and Cisco IOL were both ruled out on licensing grounds first. Telemetry bridge into Artemis validated end to end (ADR-0008). |
| - | DDI: SpatiumDDI shadow DNS/DHCP/IPAM on the ThinkStation (ADR-0009) | **Live in shadow mode.** Offset ports 1053/6767; AdGuard and UDM stay authoritative. Zone sync, Kea sync, Docker discovery, and persistence all validated. |
| - | Cross-subsystem integration ([docs/architecture/system-integration.md](docs/architecture/system-integration.md)) | **Two live flows.** netlab telemetry into Artemis MQTT; SpatiumDDI Docker discovery sees the clab containers. Identity not yet integrated. |

**Resuming work?** Read [docs/WORKLOG.md](docs/WORKLOG.md). Session log, every
bug's root cause, and what's next. Five k8s-specific bugs were found and fixed
getting FreeIPA to install (GSSAPI/PrivateTmp, PTR leaks, conncheck vs readiness).
All documented there.

**Contributing?** `make validate` before you push (CI runs the same checks, plus FreeIPA
invariant and secret-hygiene gates). Work is tracked as issues via the forms in
[.github/ISSUE_TEMPLATE/](.github/ISSUE_TEMPLATE/); deploys to the live Auth Server are
human-gated ([ADR-0012](docs/decisions/0012-ci-cd-and-issue-workflow.md)).

**Operating or scaling this?** Start with [CLAUDE.md](CLAUDE.md) (agent/human on-ramp),
then [docs/OPERATIONS.md](docs/OPERATIONS.md) (what-runs-where + day-2),
[docs/SCALING.md](docs/SCALING.md) (cross-node roadmap), and
[docs/architecture/topology.md](docs/architecture/topology.md) (diagrams). Platform
testing on macOS/Windows: [docs/runbooks/](docs/runbooks/).

## Key design decisions

Recorded as ADRs in [docs/decisions/](docs/decisions/). Highlights:

- FreeIPA runs on Kubernetes as **one StatefulSet per DC** (identity-pinned pets,
  not interchangeable replicas). [ADR-0001](docs/decisions/0001-freeipa-on-kubernetes.md)
- **k3d locally, then k3s/RKE2 in the lab.** Same Rancher lineage. [ADR-0002](docs/decisions/0002-k3d-local-k3s-homelab.md)
- Image `quay.io/freeipa/freeipa-server:rocky-9`. Multi-arch: arm64 native on
  Apple Silicon, amd64 in the lab. [ADR-0003](docs/decisions/0003-rocky9-image.md)
- FreeIPA serves only a **delegated DNS subzone** (`ipa.sntb.lab`). Parent DNS and
  DHCP stay external. [ADR-0004](docs/decisions/0004-delegated-dns-subzone.md)
- Phase 4 runs on **pi2's existing K3s**, not a new RKE2 cluster. Single-DC
  until a second node exists. [ADR-0005](docs/decisions/0005-homelab-on-pi2-k3s.md)
- Messaging's broker image is **built on pi2 from the upstream tarball**, not
  pulled from a registry, and exposed via **NodePort, not MetalLB** (identity
  already owns the one MetalLB pool). [ADR-0007](docs/decisions/0007-messaging-artemis-nodeport.md)
- Network lab runs **containerlab plus Nokia SR Linux on the ThinkStation.**
  No Kubernetes. Cisco XRd Free and Cisco IOL were both ruled out on
  licensing and sourcing grounds. [ADR-0006](docs/decisions/0006-network-lab-containerlab-srlinux.md)
- Netlab telemetry reaches Artemis through an **on-demand gnmic-to-MQTT
  bridge script** (gnmic has no MQTT output), matching containerlab's
  ephemeral posture. [ADR-0008](docs/decisions/0008-telemetry-gnmic-mqtt-bridge.md)
- DNS/DHCP/IPAM is **SpatiumDDI in shadow mode** on the ThinkStation: offset
  ports keep AdGuard and the UDM authoritative; promotion to pi2 is gated.
  [ADR-0009](docs/decisions/0009-ddi-spatiumddi-shadow.md)
