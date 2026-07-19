#!/usr/bin/env bash
# Bridge SR Linux gNMI telemetry from the containerlab topology into the
# Artemis broker over MQTT. gnmic has no MQTT output (see ADR-0008), so this
# script pipes gnmic event output through jq -c (gnmic pretty-prints even in
# event format) into mosquitto_pub, one compact JSON message per update.
#
# Run on demand from the repo root (or via `make netlab-telemetry`) while the
# netlab topology is deployed. Ctrl+C stops both pipelines cleanly.
# Usage: network/scripts/telemetry-bridge.sh
set -euo pipefail

NODE_IP="192.168.50.52"          # pi2, Artemis NodePorts
MQTT_PORT="30883"
NODES="clab-netlab-r1 clab-netlab-r2"
TOPO="${NETLAB_TOPO:-network/topologies/srl-basic.clab.yml}"   # Makefile passes NETLAB_TOPO; default matches it
GNMI_PORT="57400"
GNMI_USER="admin"
GNMI_PASS="NokiaSrl1!"
SAMPLE_INTERVAL="10s"
TOPIC_PREFIX="network/telemetry"
KHL=(kubectl --context sntb-homelab -n messaging)

die() { echo "ERROR: $1" >&2; exit 1; }

# Resolve the repo root so the topology path works from any cwd.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

# ---- preflight ----
command -v gnmic >/dev/null 2>&1 \
  || die "gnmic not on PATH. Install: bash -c \"\$(curl -sL https://get-gnmic.openconfig.net)\" (installs to /usr/local/bin, needs sudo)"
command -v mosquitto_pub >/dev/null 2>&1 \
  || die "mosquitto_pub not on PATH. Install: sudo apt install mosquitto-clients"
command -v jq >/dev/null 2>&1 \
  || die "jq not on PATH. Install: sudo apt install jq"
sudo containerlab inspect -t "$TOPO" >/dev/null 2>&1 \
  || die "netlab topology is not up ($TOPO). Deploy it first: make netlab-deploy"
timeout 3 bash -c "cat < /dev/null > /dev/tcp/$NODE_IP/$MQTT_PORT" 2>/dev/null \
  || die "Artemis MQTT port unreachable at $NODE_IP:$MQTT_PORT (check pi2 / make ms-status)"
APW=$("${KHL[@]}" get secret artemis-admin -o jsonpath='{.data.password}' | base64 -d)
[[ -n "$APW" ]] \
  || die "could not read Artemis admin password from secret artemis-admin (context sntb-homelab)"
export APW   # read by the pipeline subshells; keeps quoting safe

# ---- bridge pipelines ----
PIDS=()
TOPICS=""

cleanup() {
  trap - INT TERM EXIT
  echo
  echo "Stopping telemetry bridge..."
  for pid in "${PIDS[@]}"; do
    kill -- -"$pid" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  echo "Bridge stopped."
}
trap cleanup INT TERM EXIT

for node in $NODES; do
  short="${node##*-}"   # clab-netlab-r1 -> r1
  topic="$TOPIC_PREFIX/$short"
  TOPICS="${TOPICS:+$TOPICS and }$topic"
  # setsid gives each pipeline its own process group so cleanup can kill
  # gnmic AND mosquitto_pub together, leaving no orphans.
  setsid bash -c "
    gnmic -a '$node:$GNMI_PORT' -u '$GNMI_USER' -p '$GNMI_PASS' --skip-verify \
      subscribe \
      --path '/interface[name=ethernet-1/1]/oper-state' \
      --path '/interface[name=ethernet-1/1]/statistics' \
      --sample-interval '$SAMPLE_INTERVAL' \
      --format event \
    | jq -c --unbuffered . |
    # -P exposes the password in ps while the bridge runs; accepted: mosquitto_pub 2.0.18 has no stdin or env password path, and a client config file would persist the secret on disk, which is worse.
    mosquitto_pub -h '$NODE_IP' -p '$MQTT_PORT' -u admin -P \"\$APW\" \
        -t '$topic' -l
  " &
  PIDS+=($!)
done

echo "Telemetry bridge running (pids: ${PIDS[*]})."
echo "  Subscribed : ethernet-1/1 oper-state + statistics on $NODES"
echo "               (gNMI :$GNMI_PORT, STREAM/SAMPLE every $SAMPLE_INTERVAL)"
echo "  Publishing : MQTT $NODE_IP:$MQTT_PORT, topics $TOPICS"
echo "  Consume    : ~/artemis/apache-artemis-2.55.0/bin/artemis consumer \\"
echo "                 --url tcp://$NODE_IP:30616 --user admin --password \"\$APW\" \\"
echo "                 --destination topic://network.telemetry.r1 --message-count 5"
echo "               (core-side address uses dots: Artemis maps MQTT / to .;"
echo "               start the consumer BEFORE publishing: MQTT topics drop"
echo "               messages that have no subscriber)"
echo "  Stop       : Ctrl+C"

wait
