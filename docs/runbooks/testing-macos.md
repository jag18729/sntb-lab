# Runbook: platform test on macOS (MacBook Pro / OrbStack)

Goal: independently stand up and smoke-test the identity subsystem on an Apple-Silicon
Mac, as one half of a two-platform **portability matrix** (the other half is the Windows
THinkStation — [`testing-windows.md`](testing-windows.md)). The two runs are **independent**:
each machine brings up its own stack from the same manifests; they are not linked. The
point is to prove the manifests are portable, not to federate.

See [`testing-windows.md`](testing-windows.md) for the engine/LB/DNS comparison table.

## Environment

| Item | Value |
|------|-------|
| Host | MacBook Pro, Apple Silicon (arm64) |
| Engine | **OrbStack** (Docker + Linux VM) |
| Dev tier | k3d, context `k3d-sntb-local` |
| Staging tier | RKE2 in an OrbStack Rocky 9 VM, context `rke2-local` |
| Image | `quay.io/freeipa/freeipa-server:rocky-9` runs **native arm64** (no emulation) |

## Prerequisites

```sh
brew install --cask orbstack
brew install k3d kubernetes-cli kustomize     # = make tools
docker info                                   # engine reachable
orbctl config set k8s.enable false            # stop built-in k8s stealing context/RAM
```

## Stand up + smoke-test (dev tier)

```sh
caffeinate -dim -t 2400 &            # keep the laptop awake through the install
scripts/bootstrap-local.sh           # idempotent: make up + make deploy
make logs-dc1                        # ~10-13 min unattended install
```

Smoke test (the portability pass/fail):

```sh
make status                          # freeipa-dc1-0 (and dc2) 1/1 Ready
make kinit-test                      # kinit admin -> klist -> ipa server-find  ✅
kubectl --context k3d-sntb-local -n identity delete pod freeipa-dc1-0
make status                          # returns 1/1 Ready from PVC, NO reinstall  ✅
# WebUI: https://localhost:4443  (make show-password)
```

Optional staging pass (prod-like, MetalLB): follow
[`../../clusters/rke2-local/README.md`](../../clusters/rke2-local/README.md), then
`make rke2-deploy` / `make rke2-kinit-test` and
`curl -k https://192.168.60.200/ipa/ui`.

## Record the result

Log the run in the portability matrix (in [`testing-windows.md`](testing-windows.md)):
tier, arch (arm64), install time, and whether `kinit-test` + restart-persistence passed.
The Mac tiers run on 4K-page VM kernels, so they never hit the Pi 5's 16K-page jemalloc
bug (Bug 7) — a difference worth noting when comparing against pi2.

## Teardown

```sh
make down     # stop dev cluster (keep data)   |   make nuke = delete cluster + data
```

## Related

- Deploy & verify (all tiers): [`deploy-and-verify.md`](deploy-and-verify.md)
- Windows counterpart: [`testing-windows.md`](testing-windows.md)
- Operations overview: [`../OPERATIONS.md`](../OPERATIONS.md)
