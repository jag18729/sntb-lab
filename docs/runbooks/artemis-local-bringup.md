# Runbook: bare-minimum Artemis on this Mac (k3d local tier)

Goal: get an Apache Artemis broker running and smoke-tested on the MacBook's local k3d
cluster with the least effort. Prod Artemis already runs on pi2 (ns `messaging`); this is
the **dev tier** parallel to it, using the net-new `messaging/artemis/overlays/local`
overlay. Estimated time: ~5 min once the cluster is up.

> [!note] Why an image swap
> The base StatefulSet pins **`sntb/artemis:2.55.0`**, a custom image built only on pi2
> (Docker Hub's official Artemis stopped at 2.44.0). The **local overlay swaps to the
> public `apache/activemq-artemis:2.44.0`** — same env contract per `messaging/artemis/
> image/docker-run.sh` — so nothing needs building. To match prod 2.55.0 exactly, see
> "Option B" at the bottom.

## Step 0 — adopt origin/main (once; brings in `messaging/`)

`messaging/` exists only on `origin/main`; the local checkout is the older `a8fa9e4`
lineage. Adopt it (safe — the 2026-07-26 untracked docs + the local overlay have zero
path collisions and survive the reset):

```sh
cd ~/Documents/GitHub/sntb
git branch backup/local-a8fa9e4 a8fa9e4      # preserve old lineage (skip if already done)
git fetch origin
git reset --hard origin/main
git status                                   # untracked: docs/OPERATIONS.md, .../artemis-local-bringup.md,
                                             #   messaging/artemis/overlays/local/, scripts/bootstrap-windows.ps1, ...
```

## Step 1 — cluster up

```sh
caffeinate -dim -t 2400 &                    # keep the laptop awake
docker info >/dev/null || open -a OrbStack   # engine running?
k3d cluster list | grep -q sntb-local || make up   # create dev cluster if absent
kubectl --context k3d-sntb-local get nodes   # Ready
```

## Step 2 — the out-of-band secret

The base requires Secret `artemis-admin` (keys `user`, `password`); it is never in git.

```sh
kubectl --context k3d-sntb-local create ns messaging 2>/dev/null || true
kubectl --context k3d-sntb-local -n messaging create secret generic artemis-admin \
  --from-literal=user=artemis \
  --from-literal=password="$(openssl rand -base64 18)"
# show it later: kubectl --context k3d-sntb-local -n messaging get secret artemis-admin \
#   -o jsonpath='{.data.password}' | base64 -d ; echo
```

## Step 3 — deploy the local overlay

```sh
kustomize build messaging/artemis/overlays/local | kubectl --context k3d-sntb-local apply -f -
kubectl --context k3d-sntb-local -n messaging rollout status statefulset/artemis --timeout=180s
kubectl --context k3d-sntb-local -n messaging get pods,pvc,svc
```

First boot runs `artemis create` into the empty PVC (well under a minute). The broker is
Ready when the console answers (readiness = `httpGet /console:8161`).

## Step 4 — verify (port-forward, since k3d does not map the 30xxx NodePorts)

```sh
# console + core, in one background port-forward:
kubectl --context k3d-sntb-local -n messaging port-forward svc/artemis 8161:8161 61616:61616 &
curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8161/console   # 200/302 = up
# WebUI: http://localhost:8161/console  (user artemis, password from Step 2)
```

Message round-trip with the local Artemis CLI (you already have
`~/artemis/apache-artemis-2.55.0` per the validate script default):

```sh
CLI=~/artemis/apache-artemis-2.55.0/bin/artemis
PW=$(kubectl --context k3d-sntb-local -n messaging get secret artemis-admin -o jsonpath='{.data.password}' | base64 -d)
$CLI producer --url tcp://localhost:61616 --user artemis --password "$PW" \
  --destination queue://SMOKE --message-count 20
$CLI consumer --url tcp://localhost:61616 --user artemis --password "$PW" \
  --destination queue://SMOKE --message-count 20 --receive-timeout 15000   # Consumed: 20  ✅
```

PVC-survival drill (the reason it runs on k8s): produce → `kubectl delete pod artemis-0`
→ wait Ready → consume; the 20 messages survive. (The repo's
`messaging/artemis/scripts/validate.sh` automates this but is hardwired to the
`sntb-homelab` context + NodePort `192.168.50.52:30616`; for the local tier use the
port-forward commands above, or copy the script to an `*-local` variant.)

## Teardown

```sh
kubectl --context k3d-sntb-local delete ns messaging   # removes broker + PVC
# secret and overlay are recreated by re-running Steps 2-3
```

---

## After it works: fold into the Makefile (tracked file — do post-adoption)

Add a local mirror of the `ms-*` block so the flow is `make ms-local-deploy`:

```make
# ---- messaging (Artemis) — local k3d dev tier ----
MS_OVERLAY_LOCAL := messaging/artemis/overlays/local
ms-local-deploy:
	@$(KUBECTL) -n $(MS_NAMESPACE) get secret artemis-admin >/dev/null 2>&1 || { \
	  echo ">> create it: kubectl --context k3d-$(CLUSTER) -n $(MS_NAMESPACE) create secret generic artemis-admin --from-literal=user=artemis --from-literal=password=<pw>"; exit 1; }
	kustomize build $(MS_OVERLAY_LOCAL) | $(KUBECTL) apply -f -
ms-local-status:
	$(KUBECTL) -n $(MS_NAMESPACE) get pods,pvc,svc -o wide
```

(`$(KUBECTL)` and `$(MS_NAMESPACE)` already exist in the Makefile; add `MS_NAMESPACE`'s
`messaging` value if the local block predates the `ms-*` section.)

## Option A vs B — the broker image

- **Option A (this runbook, bare-min): `apache/activemq-artemis:2.44.0`.** Public,
  multi-arch, zero build. Good enough for dev/smoke.
- **Option B (match prod 2.55.0):** build the repo image and import it into k3d, then
  delete the image patch from `overlays/local/kustomization.yaml`:

  ```sh
  cd messaging/artemis/image      # needs apache-artemis-2.55.0-bin.tar.gz alongside the Dockerfile
  docker build -t sntb/artemis:2.55.0 .
  k3d image import sntb/artemis:2.55.0 -c sntb-local
  ```

## Other nodes (optional)

- **rke2-local staging** (OrbStack Rocky 9 VM): same overlay works; it has MetalLB, but
  Artemis uses NodePort regardless. Deploy with `--context rke2-local` and add an
  `overlays/rke2-local` if you want the storageClass explicit. Heavier than k3d.
- **pi2** already runs the prod broker (`make ms-status`) — don't double-deploy there.

## Related

- Messaging architecture / ports: [`../architecture/messaging.md`](../architecture/messaging.md)
- Decision (NodePort, 2.55.0 image): [ADR-0007](../decisions/0007-messaging-artemis-nodeport.md)
- Operations overview: [`../OPERATIONS.md`](../OPERATIONS.md) · Deploy tiers: [`deploy-and-verify.md`](deploy-and-verify.md)
- Repo adoption details: project memory `repo-adoption-state`
