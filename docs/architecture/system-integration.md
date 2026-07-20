# System integration: how the SNTB subsystems connect

One page for the cross-subsystem view. Per-subsystem detail lives in
[identity.md](identity.md), [messaging.md](messaging.md),
[network-lab.md](network-lab.md), and [ddi.md](ddi.md). Only flows that
exist and have been verified are drawn here; wishful arrows are listed
separately under candidates.

Operational hardening for identity (scheduled backup, proven restore, and
`ipa-healthcheck` monitoring on dc1) is in
[ADR-0010](../decisions/0010-backup-restore-healthcheck.md) and the
[backup-restore runbook](../runbooks/backup-restore.md).

## The two hosts

```
ThinkStation (WSL2, amd64)                 pi2 / sentinel-node (arm64, K3s)
+-----------------------------------+      +--------------------------------+
| containerlab topology "netlab"    |      | ns messaging                   |
|   clab-netlab-r1 <-e1-1-> r2      |      |   Artemis broker (artemis-0)   |
|   Nokia SR Linux, gNMI :57400     |      |   NodePorts: core 30616,       |
|         |                         |      |   console 30161, AMQP 30672,   |
|         | (1) gNMI subscribe      |      |   MQTT 30883                   |
|         v                         |      |                                |
|   telemetry-bridge.sh             |      | ns identity                    |
|   gnmic | jq -c | mosquitto_pub --+----->|   FreeIPA dc1                  |
|             MQTT to :30883        | (1)  |   192.168.50.60 (MetalLB)       |
|                                   |      |   NOT integrated with the      |
| SpatiumDDI compose stack          |      |   other subsystems yet         |
|   api/worker                      |      +--------------------------------+
|      |  (2) ro docker socket:                          ^
|      |      discovers the clab-*                       | (3) conditional
|      v      containers                                 |     forward
|   /var/run/docker.sock                     AdGuard (pi0/pi1):
|   bind9 :1053, kea :6767 (shadow)          [/ipa.sntb.lab/]192.168.50.60
+-----------------------------------+
```

## Connected today

| # | Flow | Direction | Since | Detail |
|---|------|-----------|-------|--------|
| 1 | netlab -> messaging | SR Linux gNMI, bridged to Artemis MQTT :30883, topics `network/telemetry/r1` and `/r2` (core consumers use `topic://network.telemetry.r1`) | 2026-07-19 | [ADR-0008](../decisions/0008-telemetry-gnmic-mqtt-bridge.md), `make netlab-telemetry` |
| 2 | ddi -> netlab | SpatiumDDI's Docker integration reads the docker socket (read-only) and mirrors the clab-netlab-* containers into IPAM | 2026-07-19 | [ADR-0009](../decisions/0009-ddi-spatiumddi-shadow.md), [ddi.md](ddi.md) |
| 3 | LAN DNS -> identity | AdGuard (pi0/pi1) conditionally forwards `ipa.sntb.lab` to FreeIPA dc1 at 192.168.50.60 | 2026-07-17 | Pre-existing delegation model, [ADR-0004](../decisions/0004-delegated-dns-subzone.md) |

Everything else is deliberately not connected. In particular **identity is
not yet integrated with messaging, the network lab, or the DDI stack**: no
subsystem authenticates against FreeIPA, and the only inbound path to it is
the DNS delegation above.

## Candidate next integrations

Listed so they are chosen deliberately, not discovered by accident:

- FreeIPA-backed AAA for the other subsystems (Artemis console/broker
  auth, SpatiumDDI login) instead of per-subsystem local admins.
- SpatiumDDI's looking-glass BGP peering against the SR Linux nodes once
  the netlab topology runs a routing protocol.
- Kea actually serving DHCP to a netlab access topology (containers as
  DHCP clients), still on offset ports, still shadow to the LAN.
- DDI promotion to pi2 K3s and delegation of `ddi.sntb.lab` from AdGuard;
  both gated in [ADR-0009](../decisions/0009-ddi-spatiumddi-shadow.md).
