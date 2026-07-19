# Messaging subsystem architecture: Apache ActiveMQ Artemis

See [ADR-0007](../decisions/0007-messaging-artemis-nodeport.md) for why this
is a single broker on pi2 K3s, exposed via NodePort instead of MetalLB.

## Topology

```
messaging namespace, pi2 K3s cluster
  StatefulSet artemis (1 pod)
    runAsNonRoot uid 1001, all capabilities dropped
  PVC data-artemis-0 (5Gi, local-path)
    all broker state: broker.xml, users/roles, journal, paging

  Service artemis (headless)      -> stable in-cluster DNS: artemis-0.artemis
  Service artemis-external (NodePort)
    core    61616 -> 30616
    console  8161 -> 30161
    amqp     5672 -> 30672
    mqtt     1883 -> 30883

  CronJob artemis-backup (daily 03:00, 7-day retention)
  PVC artemis-backups (2Gi, local-path)
```

Reach the broker from outside the cluster at the node IP (192.168.50.52) or
pi2's Tailscale IP (100.64.0.10) on the NodePorts above.

## External producers

`network/telemetry/*` is a live external producer path: the network lab's
telemetry bridge (`make netlab-telemetry`, [ADR-0008](../decisions/0008-telemetry-gnmic-mqtt-bridge.md))
publishes SR Linux interface telemetry over MQTT (:30883) on topics
`network/telemetry/r1` and `network/telemetry/r2` while the netlab topology
is up. Two gotchas for consumers:

- Artemis maps the MQTT topic separator `/` to the core address delimiter
  `.`, so core-protocol consumers must use `topic://network.telemetry.r1`;
  subscribing to the slash form silently auto-creates a separate empty
  address and receives nothing.
- MQTT topics are multicast addresses: messages published with no active
  subscriber are dropped, not queued. Start the consumer before the bridge.

```sh
APW=$(kubectl --context sntb-homelab -n messaging get secret artemis-admin -o jsonpath='{.data.password}' | base64 -d)
~/artemis/apache-artemis-2.55.0/bin/artemis consumer --url tcp://192.168.50.52:30616 \
  --user admin --password "$APW" \
  --destination topic://network.telemetry.r1 --message-count 5
```

## Image

Built on pi2 from the upstream binary tarball, not pulled from a registry:

```sh
scp apache-artemis-2.55.0-bin.tar.gz Dockerfile docker-run.sh pi2:/tmp/artemis-build/
ssh pi2 "cd /tmp/artemis-build && sudo docker build -t sntb/artemis:2.55.0 ."
```

`imagePullPolicy: IfNotPresent`. cri-dockerd shares docker's local image
store with K3s, so the image is available to the cluster the moment the
build finishes, no registry push needed.

## Secrets

Secret `artemis-admin` (keys `user`, `password`) is created out-of-band and
never committed, same discipline as identity's `freeipa-passwords`. Env vars
`ARTEMIS_USER` / `ARTEMIS_PASSWORD` only take effect on the very first
`artemis create` against an empty PVC. Recreating the Secret alone does
nothing once the instance exists. To actually rotate the password:

```sh
NEWPW=$(openssl rand -base64 18)
HASH=$(kubectl --context sntb-homelab -n messaging exec artemis-0 -- \
  /opt/artemis/bin/artemis mask --hash "$NEWPW" | grep -oP '(?<=result: ).*')
kubectl --context sntb-homelab -n messaging exec artemis-0 -- sh -c \
  "sed -i 's|^admin = ENC(.*)|admin = ENC($HASH)|' /var/lib/artemis-instance/etc/artemis-users.properties"
kubectl --context sntb-homelab -n messaging delete pod artemis-0   # re-reads the file; broker.xml already exists so create is skipped, no data lost
```
Then update the Secret to match, for documentation consistency only (it
plays no functional role after first boot). Full walkthrough with
verification steps: Obsidian `Artemis - Diagrams & Ops Runbook.md` §4.

## Storage

5Gi PVC (`data-artemis-0`, `local-path`), same StorageClass as identity's
DCs. Note `local-path` enforces no capacity quota: the 5Gi request is
advisory; the journal could in principle grow to fill the node's disk with
no warning. Not urgent (23MB used as of 2026-07-18 on a 234G disk) but a
known gap, not an assumed safety net.

Backed up nightly by CronJob `artemis-backup` onto a separate 2Gi PVC
(`artemis-backups`), 7-day retention. Trigger manually with:
```sh
kubectl --context sntb-homelab -n messaging create job --from=cronjob/artemis-backup artemis-backup-manual
```

## Verify

```sh
kubectl --context sntb-homelab -n messaging get pods,pvc,svc,cronjob -o wide
make ms-validate   # scripted: ports reachable + PV-survival drill (messaging/artemis/scripts/validate.sh)
```

Verified 2026-07-17: 100-message round trip over the core protocol, and a
pod-delete persistence drill (deleted the pod, broker state was intact on
restart from the same PVC).

Verified 2026-07-19: security-hardened StatefulSet (non-root, capabilities
dropped, httpGet probes, CPU limit) redeployed cleanly; `make ms-validate`
passes; manual backup Job produced a tarball and pruning ran. Deliberately
still open: Prometheus metrics, HA live/backup pair, secret sealing.
