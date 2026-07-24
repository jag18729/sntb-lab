# Artemis on SNTB — diagrams

Mermaid diagrams explaining the messaging subsystem (Apache ActiveMQ Artemis
2.55.0 on pi2 K3s). Companion to `docs/architecture/messaging.md`, ADR-0007,
and ADR-0008. GitHub renders these inline.

## 1. The big picture — where Artemis sits

Only verified flows are drawn (numbered to match `system-integration.md`).
Identity is deliberately not integrated with messaging yet.

```mermaid
flowchart LR
  ADG["AdGuard DNS on pi0 / pi1"]
  subgraph TS["ThinkStation - WSL2, amd64"]
    CLAB["containerlab netlab: r1, r2 - Nokia SR Linux"]
    BR["telemetry-bridge.sh"]
    DDI["SpatiumDDI - shadow DNS / DHCP / IPAM"]
  end
  subgraph PI2["pi2 sentinel-node - arm64, K3s"]
    ART["Artemis broker - ns messaging - 192.168.50.52"]
    IPA["FreeIPA dc1 - ns identity - 192.168.50.60"]
  end
  CLAB -- "1 - gNMI subscribe :57400" --> BR
  BR -- "1 - MQTT publish :30883" --> ART
  DDI -. "2 - reads docker socket, discovers clab containers" .-> CLAB
  ADG -- "3 - conditional forward ipa.sntb.lab" --> IPA
```

## 2. Setup, start to finish — build → deploy → validate

The image is built on pi2 from the upstream tarball (Docker Hub stopped at
2.44.0). cri-dockerd shares docker's image store with K3s, so no registry is
involved; `imagePullPolicy: IfNotPresent`.

```mermaid
sequenceDiagram
  participant W as Workstation
  participant P as pi2 docker
  participant K as K3s API
  participant A as pod artemis-0
  W->>P: scp tarball + Dockerfile + docker-run.sh
  W->>P: docker build -t sntb/artemis:2.55.0
  Note over P: cri-dockerd shares the image store - no registry push
  W->>K: kubectl create secret artemis-admin (out of band, never committed)
  W->>K: kubectl apply -k messaging/artemis/overlays/homelab
  K->>A: schedule StatefulSet artemis, 1 replica
  A->>A: first boot - artemis create onto the empty PVC
  A-->>K: startupProbe passes - core port 61616 accepts
  A-->>K: readinessProbe passes - GET /console returns 200
  W->>A: make ms-validate - ports + PV-survival drill
```

## 3. Kubernetes topology

The pod is disposable; the volume is the broker. Pod runs non-root uid 1001,
all capabilities dropped.

```mermaid
flowchart TB
  CLIENT["clients on the LAN or Tailscale - 192.168.50.52 / 100.64.0.10"]
  subgraph NS["namespace messaging - pi2 K3s"]
    SS["StatefulSet artemis - 1 replica"] --> POD["pod artemis-0 - uid 1001, caps dropped"]
    POD --- PVC["PVC data-artemis-0 - 5Gi local-path - broker.xml, users, journal, paging"]
    HSVC["Service artemis - headless - in-cluster DNS artemis-0.artemis"] --> POD
    NSVC["Service artemis-external - NodePort 30616 / 30161 / 30672 / 30883"] --> POD
    CRON["CronJob artemis-backup - daily 03:00"] -.->|"mounts data read-only"| PVC
    CRON --> BPVC["PVC artemis-backups - 2Gi - 7-day retention"]
  end
  CLIENT --> NSVC
```

| Protocol | In-pod | NodePort | Use for |
|---|---|---|---|
| Core (native) | 61616 | 30616 | artemis CLI, JMS |
| Web console | 8161 | 30161 | Hawtio UI, probes |
| AMQP 1.0 | 5672 | 30672 | cross-language apps |
| MQTT | 1883 | 30883 | telemetry pub/sub |
| STOMP | 61613 | **none today** | scripts — in-cluster only; add nodePort 30613 if needed |

## 4. First boot vs restart — the one lifecycle rule

`ARTEMIS_USER` / `ARTEMIS_PASSWORD` only take effect on the very first
`artemis create` against an empty PVC. Every later boot ignores them.

```mermaid
stateDiagram-v2
  [*] --> Scheduled: kubectl apply -k
  Scheduled --> FirstBoot: PVC is empty
  Scheduled --> WarmStart: instance already on PVC
  FirstBoot --> Booting: artemis create - reads ARTEMIS_USER / ARTEMIS_PASSWORD
  WarmStart --> Booting: create skipped - env vars IGNORED
  Booting --> Serving: core acceptor 61616 accepts (startupProbe)
  Serving --> Ready: GET /console returns 200 (readinessProbe)
  Ready --> WarmStart: pod deleted or rescheduled - same PVC reattaches
```

## 5. Message flow — producers, addresses, consumers

Multicast address (topic) = live fan-out, drops if nobody subscribed.
Anycast address (queue) = journaled on the PVC until consumed.

```mermaid
flowchart LR
  subgraph PRO["producers"]
    TB["telemetry-bridge.sh - MQTT"]
    CLI["artemis CLI - core"]
    APP["team apps - AMQP 1.0"]
    STP["scripts - STOMP"]
  end
  subgraph BROKER["Artemis broker artemis-0"]
    ACC["acceptors - 61616 core / 5672 amqp / 1883 mqtt / 61613 stomp"]
    TOPIC["multicast address (topic) - e.g. network.telemetry.r1 - live fan-out, drops if no subscriber"]
    QUEUE["anycast address (queue) - journaled on the PVC until consumed"]
    ACC --> TOPIC
    ACC --> QUEUE
  end
  subgraph CON["consumers"]
    C1["artemis consumer - topic://network.telemetry.r1"]
    C2["worker - queue, each message to exactly one consumer"]
  end
  TB --> ACC
  CLI --> ACC
  APP --> ACC
  STP --> ACC
  TOPIC --> C1
  QUEUE --> C2
```

> **The slash/dot trap.** Artemis maps the MQTT separator `/` to the core
> delimiter `.`. Core consumers must use `topic://network.telemetry.r1`;
> the slash form silently auto-creates a separate empty address.

## 6. Telemetry bridge — gNMI → MQTT (ADR-0008)

gnmic has no MQTT output, so a foreground script bridges per node:
`gnmic subscribe | jq -c | mosquitto_pub -l`. Run with `make netlab-telemetry`.

```mermaid
sequenceDiagram
  participant C as core consumer
  participant A as Artemis MQTT :30883
  participant G as gnmic subscribe
  participant R as SR Linux r1
  participant J as jq -c
  participant M as mosquitto_pub -l
  Note over C,A: start the consumer FIRST - topics drop unheard messages
  C->>A: subscribe topic://network.telemetry.r1
  G->>R: gNMI subscribe :57400 - ethernet-1/1, 10s samples
  R-->>G: oper-state + statistics updates
  G->>J: pretty-printed JSON event (multi-line)
  J->>M: compacted to one line
  M->>A: publish network/telemetry/r1
  A-->>C: delivered as network.telemetry.r1
```

## 7. Stateful STOMP from the containerlab host

61613 is open in-cluster only — `artemis-external` has no STOMP NodePort.
Either add `{name: stomp, port: 61613, nodePort: 30613}` to services.yaml,
or port-forward for ad-hoc use. For state that survives restarts, send to an
anycast queue with `persistent:true` and use client-individual acks.

```mermaid
flowchart LR
  subgraph TS["ThinkStation - containerlab host"]
    PY["STOMP producer - python stomp.py"]
  end
  subgraph K8S["pi2 K3s - namespace messaging"]
    EXT["Service artemis-external - add nodePort 30613 for stomp"]
    PF["kubectl port-forward svc/artemis 61613 - ad-hoc alternative"]
    POD["artemis-0 - stomp acceptor :61613"]
    Q["anycast queue clab.events - journaled on PVC, survives pod restarts"]
  end
  CONS["consumer - SUBSCRIBE ack:client-individual"]
  PY -- "option A" --> EXT --> POD
  PY -. "option B" .-> PF -.-> POD
  POD --> Q --> CONS
```

## 8. Secrets & password rotation

After first boot the credentials live in `artemis-users.properties` on the
volume; the Secret plays no functional role. Rotation edits the file, then
restarts the pod.

```mermaid
sequenceDiagram
  participant O as operator
  participant P as pod artemis-0
  participant K as K3s
  Note over O,P: env vars seeded only the FIRST create - editing the Secret alone does nothing now
  O->>O: NEWPW=$(openssl rand -base64 18)
  O->>P: exec artemis mask --hash NEWPW
  P-->>O: ENC(hash)
  O->>P: exec sed - replace admin = ENC(...) in etc/artemis-users.properties
  O->>K: kubectl delete pod artemis-0
  K->>P: pod restarts - instance exists, create skipped, journal intact
  O->>K: update Secret artemis-admin to match (documentation only)
```

## 9. Backups and the PV-survival drill

Nightly snapshot to a separate 2Gi PVC, 7-day retention. Limit: both PVCs
share pi2's NVMe — this is pod-loss protection, not disk-loss protection.

```mermaid
sequenceDiagram
  participant C as CronJob artemis-backup - 03:00
  participant D as PVC data-artemis-0 (mounted ro)
  participant B as PVC artemis-backups - 2Gi
  C->>D: read broker state
  C->>B: write dated tarball
  C->>B: prune - find -mtime +7 -delete
  Note over C,B: manual run - kubectl create job --from=cronjob/artemis-backup
```

```mermaid
sequenceDiagram
  participant V as validate.sh
  participant A as broker artemis-0
  participant K as K3s
  V->>A: produce 20 persistent messages to queue VALIDATE-$$
  V->>K: kubectl delete pod artemis-0
  K->>A: reschedule - SAME PV reattaches
  V->>A: consume 20 of 20 - state survived
```

## 10. Porting to Oracle Linux 8 + RKE2

- **Image into cluster**: RKE2 uses containerd, not cri-dockerd — push to a
  registry or `docker save sntb/artemis:2.55.0 | ctr -n k8s.io images import -`
  on each node.
- **Architecture**: rebuild on amd64; the tarball is pure Java, the
  eclipse-temurin base is multi-arch.
- **StorageClass**: RKE2 ships no default — install local-path-provisioner or
  set your SC in the volumeClaimTemplate.
- **Pod Security**: the hardened pod passes restricted PSA as-is.
- **Context/firewall**: change `CTX` in validate.sh; if firewalld is on, open
  the NodePorts (30616/30161/30672/30883, +30613 if STOMP is exposed).

## Pitfalls checklist

1. Env vars only seed the *first* `artemis create` — rotate via the file on
   the volume, not the Secret.
2. MQTT `/` maps to core `.` — the wrong topic form fails silently.
3. Topics drop unheard messages; queues keep them. Consumers before bridge.
4. STOMP has no NodePort today (in-cluster 61613 only).
5. Never set `imagePullPolicy: Always` — the image only exists locally.
6. `local-path` enforces no quota; the 5Gi request is advisory.
7. The MetalLB /32 belongs to FreeIPA — Artemis is NodePort by decision
   (ADR-0007).
8. Nightly backups are same-disk, not off-site.
