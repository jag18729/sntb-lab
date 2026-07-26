# Topology & scaling diagrams

Visual map of the whole test bed: the physical fleet, what runs where today, how the
subsystems connect, and where they go as the lab scales across nodes. Diagrams are Mermaid
(GitHub renders them inline). Keep this current as placement changes — it is the picture
`CLAUDE.md` and `docs/SCALING.md` point at.

State captured: 2026-07-26 (origin/main adopted; Artemis dev tier live on the Mac).

---

## 1. Physical fleet — two sites on a Tailscale mesh

```mermaid
graph TB
    subgraph reveal["Site-A site (home) — 192.168.50.0/24 matrix LAN"]
        udm["UDM 192.168.50.1<br/>LAN DNS + DHCP authority"]
        subgraph pi2box["pi2 sentinel-node — Pi 5 16GB NVMe arm64"]
            pi2["K3s v1.34.4 (context sntb-homelab)<br/>identity dc1 + Artemis + backups + prod apps"]
        end
        pi0["pi0 — Pi 4B 4GB SD<br/>AdGuard DNS (primary) + CI runner"]
        pi1["pi1 — OUT OF SERVICE<br/>(SD read-only; needs SD to SSD)"]
        rv2["rv2 — Orange Pi RV2 riscv64 8GB NVMe<br/>Suricata IDS (k8s not possible)"]
        think["ThinkStation — Windows WSL2 amd64<br/>netlab (containerlab) + SpatiumDDI (shadow)"]
        mac["MacBook Pro — Apple Silicon<br/>OrbStack: k3d dev + RKE2 staging VM"]
    end

    subgraph site-b["Site-B site (remote) — 192.168.2.x via PA-220"]
        pi3["pi3 — Pi 4B 2GB<br/>monitoring agent"]
    end

    ts(("Tailscale mesh"))
    reveal --- ts --- site-b
    udm --- pi2
    pi0 -.->|"forward ipa.sntb.lab"| pi2
```

---

## 2. What runs where today (subsystem placement)

```mermaid
graph LR
    subgraph pi2["pi2 K3s (sntb-homelab)"]
        dc1["ns identity<br/>FreeIPA dc1 · 192.168.50.60 (MetalLB)<br/>dc2 replicas=0 (no 2nd node yet)"]
        art["ns messaging<br/>Artemis · NodePorts 30616/30161/30672/30883"]
        bk["ns identity<br/>backup + healthcheck CronJobs"]
    end
    subgraph think["ThinkStation (WSL2)"]
        clab["netlab: containerlab + SR Linux · gNMI"]
        ddi["SpatiumDDI (shadow)<br/>DNS 1053 · DHCP 6767 · IPAM"]
    end
    subgraph mac["MacBook Pro (OrbStack)"]
        k3d["k3d sntb-local: Artemis dev tier (NEW)<br/>+ RKE2 staging VM (identity)"]
    end
    adg["AdGuard (pi0/pi1)"]

    clab -->|"gNMI to MQTT bridge"| art
    ddi -->|"ro docker.sock discovery"| clab
    adg -->|"conditional forward ipa.sntb.lab"| dc1
```

> [!note] Single-point risk
> pi2 carries identity **and** messaging **and** the pre-existing prod apps. That
> concentration is exactly what the scaling work (below) spreads out.

---

## 3. Cross-subsystem flows (verified today)

Mirror of `system-integration.md`. Only flows that exist and are validated are drawn.

```mermaid
flowchart LR
    srl["SR Linux r1/r2<br/>(ThinkStation)"] -->|"1. gNMI subscribe → gnmic"| bridge["telemetry-bridge.sh"]
    bridge -->|"1. MQTT publish :30883<br/>network/telemetry/r1,/r2"| artemis["Artemis (pi2)"]
    ddi["SpatiumDDI (ThinkStation)"] -->|"2. read-only docker.sock"| clab["clab-netlab-* containers"]
    adguard["AdGuard (pi0/pi1)"] -->|"3. conditional forward"| ipa["FreeIPA dc1 (pi2)"]

    note["Identity NOT yet integrated:<br/>nothing authenticates against FreeIPA yet"]
```

---

## 4. Scaling target — distribute across nodes + add HA

Where subsystems go as the fleet grows. Dashed = planned / gated. See `docs/SCALING.md`.

```mermaid
graph TB
    subgraph now["NOW"]
        n1["pi2: dc1 + Artemis + apps<br/>(single point)"]
    end
    subgraph target["TARGET (scaled)"]
        subgraph identity["identity — HA"]
            t_dc1["dc1 · pi2 (NVMe)"]
            t_dc2["dc2 · NEW ≥8GB NVMe node<br/>(force DNA claim on join)"]
            t_dc1 <-->|"multi-master replication"| t_dc2
            t_dc3["dc3 · Site-B (phase 4.5, over mesh)"]
            t_dc1 -.-> t_dc3
        end
        subgraph msg["messaging"]
            t_art["Artemis primary · pi2"]
            t_art2["Artemis backup/HA · 2nd node (shared-store)"]
            t_art -.-> t_art2
        end
        subgraph ddiT["ddi (gated, ADR-0009)"]
            t_ddi["SpatiumDDI → pi2 K3s or dedicated node<br/>then authoritative ddi.sntb.lab"]
        end
        subgraph clients["fleet on FreeIPA (enroll)"]
            c["pi0 · pi3 · rv2 (client) · pi1 (after SD→SSD)"]
        end
        t_dc1 -.->|"SSSD / HBAC / sudo"| clients
    end
    now ==>|"add nodes, spread load"| target
```

> [!warning] Capacity + arch constraints (drive every placement)
> ~2.5Gi per FreeIPA DC → **one DC per 8GB node**, spread across nodes. **SD cards corrupt
> under DB load** — identity/data nodes need **NVMe**. **rv2 is riscv64** — no k8s/FreeIPA
> builds, so it can only ever be an **IPA client**, never a DC.

---

## Related

- Cross-node roadmap + per-subsystem scale path: [`../SCALING.md`](../SCALING.md)
- What connects to what (prose): [`system-integration.md`](system-integration.md)
- Operations: [`../OPERATIONS.md`](../OPERATIONS.md) · Agent guide: [`../../CLAUDE.md`](../../CLAUDE.md)
- Rich Kerberos / bug-anatomy diagrams live in the Obsidian vault `SNTB Architecture & Diagrams.md`.
