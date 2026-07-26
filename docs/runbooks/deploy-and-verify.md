# Runbook: deploy & verify (OrbStack "Orbit" and beyond)

Goal: stand up the identity subsystem on any tier and prove it is actually serving, not
just "pods Up". Three tiers, one promote-through path (ADR-0002/ADR-0005):

| Tier | Context | Cluster | Host | Purpose |
|------|---------|---------|------|---------|
| **dev** | `k3d-sntb-local` | k3d (k3s in Docker) | this Mac, **OrbStack** engine | fast iterate |
| **staging** | `rke2-local` | real RKE2, Rocky 9 arm64 | **OrbStack** Linux VM | prod-like, MetalLB |
| **prod** | `sntb-homelab` | K3s v1.34.4 | **pi2** (sentinel-node) | dc1 LIVE at `.60` |

Every kubectl call in the Makefile is **pinned to a context** — OrbStack's built-in k8s
registers its own context and can steal the default (bit us 2026-07-09). Never rely on
the current-context; use the `make` targets or `--context` explicitly.

---

## OrbStack ("Orbit"): the engine and the VM

OrbStack plays two roles:

1. **Docker engine** for the dev tier's k3d cluster.
2. **Linux VM host** for the staging RKE2 cluster (`orbctl create rocky:9 rke2`).

Install and sanity:

```sh
brew install --cask orbstack           # or Docker Desktop for the dev tier only
make tools                             # brew install k3d kubernetes-cli kustomize
docker info                            # engine reachable?
orbctl config set k8s.enable false     # stop OrbStack's built-in k8s stealing context + RAM
```

> [!warning] Laptops sleep; VMs corrupt
> A Mac sleep can wedge the OrbStack VM and corrupt k3s/RKE2 state (full rollback observed
> 2026-07-09). Run `caffeinate -dim -t 2400` during any long install. Recovery:
> `orbctl stop && orbctl start`, re-apply the tier's CoreDNS config, restart coredns, redeploy.

---

## Tier 1 — dev (k3d on OrbStack)

```sh
make up          # create k3d cluster, apply CoreDNS overrides, restart coredns
make deploy      # create ns + generate freeipa-passwords secret (once), apply local overlay
make logs-dc1    # watch the ~13-min unattended ipa-server-install
```

**Verify:**

```sh
make status                        # pods/pvc/svc; dc1 should be 1/1 Ready
make kinit-test                    # kinit admin -> klist -> ipa server-find
# WebUI: https://localhost:4443
kubectl --context k3d-sntb-local -n identity delete pod freeipa-dc1-0   # restart test:
make status                        # comes back 1/1 Ready from the /data PVC, NO reinstall
```

Teardown: `make down` (stop, keep data) / `make nuke` (delete cluster + data).

---

## Tier 2 — staging (RKE2 in an OrbStack VM)

VM + cluster bring-up is a manual runbook (there is no `make` target that creates the VM):
[`../../clusters/rke2-local/README.md`](../../clusters/rke2-local/README.md). Once the
`rke2-local` context exists:

```sh
make rke2-deploy         # ns + secret + apply rke2-local overlay
make rke2-logs-dc1       # watch install
```

**Verify:**

```sh
make rke2-status
make rke2-kinit-test
# MetalLB LoadBalancer reachability from the Mac (pool 192.168.60.200-219):
curl -k https://192.168.60.200/ipa/ui        # 301/200 = DC serving over the LB IP
```

What RKE2 makes explicit that k3d gives for free (the learning payoff): MetalLB L2 pool
(no klipper-lb), `local-path-provisioner` by hand, CoreDNS via `HelmChartConfig`, and the
`identity` namespace's `enforce: privileged` PSA label. Rocky 9 also needs the
NetworkManager CNI exclusion or pods get "no route to host" to the API.

---

## Tier 3 — prod (pi2 K3s homelab)

Cluster facts and first bring-up: [`../../clusters/homelab/README.md`](../../clusters/homelab/README.md).
Context `sntb-homelab` (API `https://192.168.50.52:6749`). dc1 is already live — normal ops:

```sh
make hl-status
make hl-kinit-test
make hl-logs-dc1
```

Deploy/redeploy (only when intended — this is production identity):

```sh
make hl-deploy           # ns + secret (once) + apply homelab overlay; ~15-25 min install
make hl-redeploy         # delete STS+PVC + re-apply (clean slate; DESTROYS dc1 data)
```

**Verify a healthy prod DC:**

```sh
make hl-status                                 # freeipa-dc1-0 1/1 Ready
make hl-kinit-test                             # directory serving
make hl-health-status                          # 0 ERROR / 0 CRITICAL (13 WARNING is baseline)
dig ipa.sntb.lab @192.168.50.60 +short          # DC answers its subzone (via AdGuard forward on the LAN)
```

---

## Why the checks look the way they do

- **Probes are on 443, not 389.** LDAP answers minutes into the install; a DC isn't
  "Ready" until httpd is up near the end. `startupProbe` allows ~30 min. There is **no
  liveness probe** on purpose — restarting a DC mid-operation does more damage than good;
  alerting belongs to `ipa-healthcheck`.
- **"Port open" ≠ "service ready."** `kinit-test` (a real Kerberos round-trip +
  `ipa server-find`) is the smoke test that actually proves the stack, not a TCP check.
- **Restart-persistence is the real Phase-1 exit test** — delete the pod, confirm it
  returns configured from the PVC with no reinstall.

## Related

- Operations overview: [`../OPERATIONS.md`](../OPERATIONS.md)
- Platform-specific: [`testing-macos.md`](testing-macos.md) · [`testing-windows.md`](testing-windows.md)
- Backup/restore/health: [`backup-restore.md`](backup-restore.md)
