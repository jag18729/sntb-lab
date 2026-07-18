#!/bin/bash
# Same contract as the official apache/activemq-artemis image: on first boot,
# create the broker instance into $ARTEMIS_INSTANCE (empty PVC), honoring
# ARTEMIS_USER / ARTEMIS_PASSWORD / EXTRA_ARGS. Later boots skip create — the
# instance on the volume is the source of truth; edit its etc/ and restart.
set -e

INSTANCE_DIR="${ARTEMIS_INSTANCE:-/var/lib/artemis-instance}"

if [ ! -f "$INSTANCE_DIR/etc/broker.xml" ]; then
  echo ">> No instance at $INSTANCE_DIR — running artemis create"
  /opt/artemis/bin/artemis create "$INSTANCE_DIR" \
    --user "${ARTEMIS_USER:-artemis}" \
    --password "${ARTEMIS_PASSWORD:-artemis}" \
    --require-login \
    --silent \
    ${EXTRA_ARGS}
fi

exec "$INSTANCE_DIR/bin/artemis" "$@"
