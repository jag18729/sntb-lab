# ADR-0008: Netlab telemetry reaches Artemis via an on-demand gnmic-to-MQTT bridge script

Date: 2026-07-19
Status: Accepted

## Context

First cross-subsystem integration: stream interface telemetry from the
network lab's SR Linux nodes (containerlab, ADR-0006) into the messaging
broker (Artemis on pi2 K3s, ADR-0007), so anything in the lab can subscribe
to router state over a protocol Artemis already speaks.

SR Linux exposes telemetry over gNMI (port 57400); Artemis exposes MQTT at
NodePort 30883. The obvious collector, gnmic, turned out to have **no MQTT
output**: its outputs are Kafka, NATS/JetStream, Prometheus, InfluxDB, file,
and OTLP (confirmed against the gnmic docs, 2026-07-19). There is no
zero-code path from gNMI into an MQTT broker.

Options considered:

1. Stand up Kafka or NATS to match one of gnmic's native outputs: a whole
   new piece of infrastructure to carry one flow into the broker the lab
   already has.
2. A persistent collector service (gnmic daemonized or containerized): a
   long-lived process pointed at a topology that is itself ephemeral
   (`make netlab-destroy` is always safe, the lab is torn down freely).
3. A small foreground bridge script, run on demand while the topology is up.

## Decision

Option 3: `network/scripts/telemetry-bridge.sh`, invoked as
`make netlab-telemetry`.

1. **Run-on-demand foreground, matching containerlab's ephemeral posture.**
   The bridge is only meaningful while the topology is deployed, so it runs
   in the foreground and stops on Ctrl+C. Each node gets its own pipeline in
   its own process group (`setsid`); a trap kills both groups on exit, so no
   orphaned gnmic or mosquitto_pub processes survive.
2. **Pipeline per node**: `gnmic subscribe --format event` piped through
   `jq -c --unbuffered .` into `mosquitto_pub -l`. gnmic pretty-prints even
   in event format (one JSON array per update, spread over multiple lines),
   so jq is required to compact each update onto one line, which `-l` then
   publishes as one message. jq is therefore a preflight dependency
   alongside gnmic and mosquitto-clients.
3. **Topics** are `network/telemetry/r1` and `network/telemetry/r2` on the
   MQTT side. Artemis maps the MQTT topic separator `/` to the core address
   delimiter `.`, so core-protocol consumers must subscribe to
   `topic://network.telemetry.r1`; subscribing to the slash form silently
   auto-creates a separate empty address and receives nothing.
4. **Preflight checks with one-line failures**: gnmic, mosquitto_pub, and jq
   on PATH; topology up (`containerlab inspect`); MQTT port reachable; the
   Artemis admin password readable (fetched at runtime from the k8s Secret
   `artemis-admin`, never stored in the repo).

## Consequences

- No new infrastructure. The bridge is one script and three small host
  dependencies; the broker, the topology, and the Makefile patterns all
  already existed.
- MQTT topics are multicast addresses on Artemis: a message published with
  no active subscriber is dropped, not queued. Consumers must start before
  the bridge. This is inherent to the topic (not queue) model, and is
  documented in the script's startup banner and in messaging.md.
- The Artemis password is passed to mosquitto_pub via `-P`, so it is visible
  in the host process list while the bridge runs. Accepted tradeoff, noted
  at the call site in the script: mosquitto_pub 2.0.18 offers no stdin or
  environment-variable password path, and its client config file would
  persist the secret on disk, which is worse than transient ps visibility on
  this single-user host.
- Coverage is deliberately narrow: ethernet-1/1 oper-state and statistics at
  a 10s sample interval. Adding paths or nodes is a script edit, not a
  config system. Fine at this scale; revisit if the topology grows.
- Verified end to end 2026-07-19: core consumers on both dotted topics
  received 5 messages each from one bridge run; payloads parse with jq and
  carry oper-state and statistics counters; disabling r2's link
  (`sudo docker exec clab-netlab-r2 sr_cli -e --post-command "commit now"
  "interface ethernet-1/1 admin-state disable"`) produced an oper-state
  `down` event on r1's topic within about a second; with the topology
  destroyed the bridge fails with a single clear error line and no leftover
  processes; `make ms-validate` still passes.
