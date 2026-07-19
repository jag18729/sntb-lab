#!/usr/bin/env bash
# Repeatable smoke test for the Artemis messaging subsystem: confirms the
# broker is reachable on every protocol port and that the PVC actually
# survives a pod reschedule (the whole reason this runs on Kubernetes).
#
# Run from anywhere with kubectl + the artemis CLI tarball available locally.
# Usage: messaging/artemis/scripts/validate.sh
set -euo pipefail

CTX="sntb-homelab"
NS="messaging"
NODE_IP="192.168.50.52"
ARTEMIS_HOME="${ARTEMIS_HOME:-$HOME/artemis/apache-artemis-2.55.0}"
KMSG=(kubectl --context "$CTX" -n "$NS")
CLI="$ARTEMIS_HOME/bin/artemis"
QUEUE="VALIDATE-$$"
MSG_COUNT=20
FAILED=0

pass() { echo "  OK  - $1"; }
fail() { echo "  FAIL - $1"; FAILED=1; }

echo "== 1. pod and PVC state =="
if [[ "$("${KMSG[@]}" get pod artemis-0 -o jsonpath='{.status.phase}' 2>/dev/null)" == "Running" ]] \
  && [[ "$("${KMSG[@]}" get pod artemis-0 -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null)" == "true" ]]; then
  pass "pod artemis-0 Running and Ready"
else
  fail "pod artemis-0 not Ready"
fi

if [[ "$("${KMSG[@]}" get pvc data-artemis-0 -o jsonpath='{.status.phase}' 2>/dev/null)" == "Bound" ]]; then
  pass "PVC data-artemis-0 Bound"
else
  fail "PVC data-artemis-0 not Bound"
fi

echo "== 2. protocol ports reachable ($NODE_IP) =="
for portspec in "core:30616" "console:30161" "amqp:30672" "mqtt:30883"; do
  name="${portspec%%:*}"; port="${portspec##*:}"
  if timeout 3 bash -c "cat < /dev/null > /dev/tcp/$NODE_IP/$port" 2>/dev/null; then
    pass "$name port $port accepts connections"
  else
    fail "$name port $port unreachable"
  fi
done

if [[ ! -x "$CLI" ]]; then
  fail "artemis CLI not found/executable at $CLI (set ARTEMIS_HOME)"
  echo "== validation aborted: cannot run the PV-survival drill without the CLI =="
  exit 1
fi

APW=$("${KMSG[@]}" get secret artemis-admin -o jsonpath='{.data.password}' | base64 -d)
BROKER_URL="tcp://$NODE_IP:30616"

echo "== 3. PV-survival drill: produce $MSG_COUNT persistent messages, delete pod, confirm they survive =="
PV_BEFORE=$("${KMSG[@]}" get pvc data-artemis-0 -o jsonpath='{.spec.volumeName}')

if "$CLI" producer --url "$BROKER_URL" --user admin --password "$APW" \
    --destination "queue://$QUEUE" --message-count "$MSG_COUNT" >/dev/null 2>&1; then
  pass "produced $MSG_COUNT messages to $QUEUE"
else
  fail "producer failed"
fi

"${KMSG[@]}" delete pod artemis-0 >/dev/null
"${KMSG[@]}" wait --for=condition=Ready pod/artemis-0 --timeout=120s >/dev/null

PV_AFTER=$("${KMSG[@]}" get pvc data-artemis-0 -o jsonpath='{.spec.volumeName}')
if [[ "$PV_BEFORE" == "$PV_AFTER" ]]; then
  pass "same PV reattached after reschedule ($PV_AFTER)"
else
  fail "PV changed across reschedule: was $PV_BEFORE, now $PV_AFTER"
fi

RECEIVED=$("$CLI" consumer --url "$BROKER_URL" --user admin --password "$APW" \
    --destination "queue://$QUEUE" --message-count "$MSG_COUNT" --receive-timeout 15000 2>&1 \
    | grep -oP 'Consumed: \K[0-9]+' | tail -1 || echo 0)
if [[ "${RECEIVED:-0}" -eq "$MSG_COUNT" ]]; then
  pass "all $MSG_COUNT messages survived the reschedule"
else
  fail "expected $MSG_COUNT messages, consumer got ${RECEIVED:-0}"
fi

echo "== cleanup =="
"${KMSG[@]}" exec artemis-0 -- /opt/artemis/bin/artemis queue delete --name "$QUEUE" \
  --url tcp://localhost:61616 --user admin --password "$APW" >/dev/null 2>&1 || true

echo
if [[ "$FAILED" -eq 0 ]]; then
  echo "ALL CHECKS PASSED"
  exit 0
else
  echo "ONE OR MORE CHECKS FAILED"
  exit 1
fi
