# SNTB Master Plan — Identity Subsystem (FreeIPA on Kubernetes)

**Goal:** replace per-host local accounts and scattered SSH keys ("Linux-Auth")
with two FreeIPA domain controllers providing centralized users, Kerberos SSO,
host-based access control (HBAC), and centralized sudo — built first on this
workstation, then promoted to the home lab as part of the Space Network Test Bed.

**Naming (placeholder — swap before phase 4 if you own a real domain):**

| Item | Value |
|------|-------|
| Parent lab domain | `sntb.lab` (DNS + DHCP hosted externally, not by FreeIPA) |
| IPA-managed subzone | `ipa.sntb.lab` (delegated to the DCs) |
| Kerberos realm | `IPA.SNTB.LAB` |
| Domain controllers | `dc1.ipa.sntb.lab`, `dc2.ipa.sntb.lab` |

> Using a subdomain of a domain you actually own (e.g. `ipa.example.com`) is the
> professional choice — it avoids TLS/DNS ambiguity forever. `.lab` is fine for a
> disconnected test bed. The domain is a single variable in the overlay config.

---

## Phase 0 — Workstation bootstrap

This Mac is Apple Silicon (arm64) with no container tooling installed yet.

- [x] Install a Docker engine: **OrbStack** (recommended on Apple Silicon — lighter,
      faster networking) or Docker Desktop. Give the VM ≥ 6 GB RAM: each FreeIPA DC
      wants ~2 GB, plus k3s overhead.
- [x] `make tools` — installs k3d, kubectl, kustomize via Homebrew.
- [x] Verified already: `quay.io/freeipa/freeipa-server:rocky-9` is multi-arch
      (amd64 + arm64), so the DCs run natively — no Rosetta/QEMU emulation.

## Phase 1 — First DC on local k3d ✅ (2026-07-09)

- [x] `make up` — creates the `sntb-local` k3d cluster from
      `clusters/local/k3d-config.yaml` and applies CoreDNS overrides so
      `dc1/dc2.ipa.sntb.lab` resolve inside the cluster.
- [x] `make deploy` — generates the admin password secret, applies the `local`
      overlay. dc1 runs an unattended `ipa-server-install` (~13 min; watch with
      `make logs-dc1`). Took 6 attempts and 5 k8s-specific bug fixes — see
      WORKLOG 2026-07-09 for the root causes (GSSAPI/PrivateTmp being the big one).
- [x] Validate: `make kinit-test` (admin TGT + `ipa server-find` ✓). WebUI at
      `https://localhost:4443` not yet visited — check next session.
- [x] Exit criteria: dc1 healthy across pod restarts (`kubectl delete pod
      freeipa-dc1-0` → came back `1/1 Ready` in <1 min from the `/data` PVC,
      no reinstall).

## Phase 2 — Second DC + replication (replication live; failover drill left)

- [x] dc2 waits for dc1 (init container), then runs `ipa-replica-install` with
      CA and DNS roles — full topology, either DC can serve everything.
- [x] Validate replication: user created via dc1 was readable on dc2 seconds
      later; `ipa topologysegment-find domain` shows dc1↔dc2, connectivity both.
- [x] Failover drill: scale dc1 to 0, confirm kinit + LDAP against dc2 still work,
      scale dc1 back, confirm replication convergence
      (`ipa topologysegment-find domain`). Done 2026-07-13 on the RKE2 tier —
      surfaced the **DNA ID-range gap** (fresh replicas can't allocate new UIDs
      until they claim a range chunk; see WORKLOG). Rule: force the chunk claim
      right after every replica install.
- [x] Exit criteria: documented failover behavior; both DCs survive restarts.
      **Phase 2 complete (2026-07-13).**

## Phase 3 — Identity design + client enrollment (the "get off Linux-Auth" part)

Design the directory the way production would (done 2026-07-13 on the RKE2 tier):

- [x] User model: personal admin accounts (`labadmin`, `labuser`), separation of
      `admin` (break-glass only — verified DENIED for ssh by HBAC).
- [x] Groups: `sntb-admins`, `sntb-operators`; hostgroup `operations-hosts`.
- [x] HBAC: `allow_all` DISABLED; `sntb-admins-all` (any service, any host),
      `sntb-operators-ops` (sshd on operations-hosts only). Verified both ways:
      hbactest + live PAM denial (`pam_sss(sshd:account): Access denied`) for an
      operator on a non-ops host holding a VALID Kerberos ticket.
- [x] Sudo: `sntb-admins-sudo-all` (ALL commands, all hosts, with authentication)
      — verified served from the directory on the enrolled client.
- [ ] Password policy + optional OTP (FreeIPA has native 2FA) — deferred.
- [x] Enrolled test client (`client1.ipa.sntb.lab`, Rocky 9 OrbStack VM) via the
      OTP pre-registration flow; pure directory user `labuser`: SSO ssh with a
      Kerberos ticket (no password), homedir auto-created, sudo→root from IPA.
- [x] Exit criteria: auth, access control, and sudo all come from the DCs for
      directory users on client1; the local VM account remains only as the
      break-glass the runbook mandates anyway.

## Phase 4 — Home lab deployment (decisions locked 2026-07-13)

**Target:** both DCs at the Site-A site on consolidated Raspberry Pi hardware
(arm64 — the multi-arch image choice in ADR-0003 was for this). Domain stays
`sntb.lab` / realm `IPA.SNTB.LAB` — FINAL (owner decision, twice confirmed;
internal-only lab naming, site-b.us stays a Cloudflare-only public concern).

- [x] Lab distro: **RKE2** (ADR-0002 resolved; staging tier proved the manifests).
- [ ] Hardware consolidation plan (FIRST TASK): inventory pi0/pi1 models+RAM;
      decide how Pi 2 (Pi 5 16GB, NVMe, currently K3s + services) hosts or
      shares identity duty. Sizing rule: RKE2 ~2.5GB + ~2.5GB per DC —
      the 16GB unit can host RKE2 + one DC comfortably; second DC needs a
      second ≥8GB node. NVMe per identity node (SD cards are an etcd/389-DS
      corruption hazard); ~$70/node for HAT+SSD where missing.
- [ ] Stable service IPs: MetalLB pool carved from the Site-A LAN (UDM-managed;
      confirm subnet/VLAN — observability lives at 192.168.20.x).
- [ ] DNS: **AdGuard conditional forwarding** for `ipa.sntb.lab` → the two DC
      MetalLB IPs (upstream-per-domain, the delegation substitute — ADR-0004's
      split still holds: parent DNS external to IPA). UDM keeps DHCP; set
      domain search list so short names resolve.
- [ ] Storage: node-pinned local-path + scheduled `ipa-backup` exports
      (Longhorn deferred — two-node cluster, blast radius accepted; the
      restore drill is a phase-5 requirement anyway).
- [ ] Directory: greenfield on the lab cluster; re-run the phase-3 design
      (users/groups/HBAC/sudo are a 10-minute script now).
- [ ] Enroll the real lab hosts one at a time (pi0/pi1/pi3 as clients); keep a
      local break-glass account with a vaulted password on each host.
- [ ] Later (phase 4.5, optional): third DC at the Site-B site over the
      Tailscale/PA-220 mesh — true multi-site replication.

## Phase 5 — Operations hardening & future integrations

- [ ] Backups: CronJob running `ipa-backup --data --online` on dc1, shipped off-PVC;
      restore drill documented and rehearsed once.
- [ ] Monitoring: `ipa-healthcheck` on a schedule; replication-lag and cert-expiry
      alerts (certmonger auto-renews, but watch it).
- [ ] Secrets management for GitOps: SOPS + age (repo currently expects the admin
      secret created out-of-band, which is fine pre-GitOps).
- [ ] TLS: decide whether lab services trust the IPA CA (distribute the CA cert)
      or IPA gets certs from an external CA.
- [ ] DNS/DHCP subsystem planning (external to FreeIPA — future SNTB subsystem:
      likely BIND or Kea + this delegation model).
- [ ] Optional: Keycloak federated to FreeIPA for web-app SSO (OIDC/SAML on top
      of the directory).

---

## Known risks / eyes-open list

1. **FreeIPA on Kubernetes is not an officially supported topology.** The
   freeipa-container image targets Docker/Podman; on k8s we run it as a
   systemd-in-container privileged pod. Mitigations: StatefulSets with pinned
   hostnames (`IPA_SERVER_HOSTNAME`), all state on `/data` PVCs, disciplined
   backups. If it ever becomes more fight than value, the fallback is FreeIPA
   in two small VMs and everything *else* in k8s (ADR-0001).
2. **Kerberos UDP through load balancers** is flaky; we force TCP on clients
   (`udp_preference_limit = 1` in krb5.conf). Documented in the runbook.
3. **Time sync**: containers can't run chronyd meaningfully (`--no-ntp`);
   Kerberos tolerates ±5 min. Node clocks must be NTP-synced (lab hosts) —
   Docker Desktop/OrbStack VMs sync from macOS.
4. **No clean uninstall**: deleting a replica requires `ipa server-del` from the
   surviving DC before destroying its volume, or topology metadata rots.
5. **Self-hosting your own auth**: keep per-host break-glass local accounts and
   an offline copy of the Directory Manager password.
