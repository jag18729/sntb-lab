# Messaging subsystem architecture: Apache ActiveMQ Artemis

See [ADR-0007](../decisions/0007-messaging-artemis-nodeport.md) for why this
is a single broker on pi2 K3s, exposed via NodePort instead of MetalLB.

## Topology

```
messaging namespace, pi2 K3s cluster
  StatefulSet artemis (1 pod)
  PVC data-artemis-0 (5Gi, local-path)
    all broker state: broker.xml, users/roles, journal, paging

  Service artemis (headless)      -> stable in-cluster DNS: artemis-0.artemis
  Service artemis-external (NodePort)
    core    61616 -> 30616
    console  8161 -> 30161
    amqp     5672 -> 30672
    mqtt     1883 -> 30883
```

Reach the broker from outside the cluster at the node IP (192.168.50.52) or
pi2's Tailscale IP (100.64.0.10) on the NodePorts above.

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
`artemis create` against an empty PVC. To rotate the password afterward,
edit the broker's own `etc/artemis-users.properties` on the volume (see
`messaging/artemis/image/docker-run.sh` for the create/skip logic), then
restart the pod. Recreating the Secret alone does nothing once the instance
exists.

## Storage

5Gi PVC (`local-path`), same StorageClass as identity's DCs. No backup
CronJob yet; this is the next open item for the subsystem.

## Verify

```sh
kubectl --context sntb-homelab -n messaging get pods,pvc,svc -o wide
```

Verified 2026-07-17: 100-message round trip over the core protocol, and a
pod-delete persistence drill (deleted the pod, broker state was intact on
restart from the same PVC).
