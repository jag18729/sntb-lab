# Runbook: platform test on Windows (THinkStation / Rancher Desktop + WSL2)

Goal: independently stand up and smoke-test the identity subsystem on the Windows
THinkStation, as the other half of the two-platform **portability matrix**
([`testing-macos.md`](testing-macos.md)). The two runs are **independent** — same
manifests, different platform, no link between them. This proves portability; it is **not**
the deferred cross-host federation (see [ADR-0011](../decisions/0011-defer-cross-host-federation.md)).

OrbStack is macOS-only, so the Windows engine is **Rancher Desktop** (bundled k3s +
dockerd/moby on WSL2) — the closest one-app equivalent. The THinkStation already runs
netlab + the DDI stack in WSL2, so WSL2 is the established execution environment here.

## Environment

| Item | Value |
|------|-------|
| Host | THinkStation, Windows, amd64 |
| Engine | **Rancher Desktop** (dockerd/moby mode) on **WSL2** |
| Dev tier | k3d on the Rancher Desktop docker engine, context `k3d-sntb-local` |
| Where you run `make` | inside a **WSL2 Ubuntu** distro (Linux flow, unchanged) |
| Image | `freeipa-server:rocky-9` runs **native amd64** |

## Prerequisites

1. Install **Rancher Desktop**; in Preferences set **Container Engine = dockerd (moby)**
   and enable **WSL integration** for your Ubuntu distro. (k3d needs a Docker socket;
   Rancher Desktop's dockerd provides it.)
2. In the WSL2 Ubuntu distro, install the toolchain (Linux, not Windows, binaries so the
   repo's bash/Makefile flow works unchanged):

   ```sh
   # inside WSL2 Ubuntu
   sudo apt update && sudo apt install -y make
   # k3d:
   curl -s https://raw.githubusercontent.com/k3d-io/k3d/main/install.sh | bash
   # kubectl + kustomize: install per their docs (or `snap install kubectl --classic`)
   docker info      # reaches Rancher Desktop's engine via WSL integration
   ```

## Stand up + smoke-test

**Option A — the Linux flow inside WSL2 (recommended, identical to macOS dev tier):**

```sh
# inside WSL2 Ubuntu, at the repo root
scripts/bootstrap-local.sh      # make up + make deploy
make logs-dc1                   # ~10-13 min unattended install
make status
make kinit-test                 # kinit admin -> klist -> ipa server-find  ✅
```

**Option B — from Windows PowerShell (no `make`):** the standalone bootstrap replicates
`make up` + `make deploy` with direct `kustomize`/`kubectl` (uses the same k3d cluster and
`overlays/local`):

```powershell
# from the repo root in PowerShell (docker/k3d/kubectl/kustomize on PATH)
.\scripts\bootstrap-windows.ps1
kubectl --context k3d-sntb-local -n identity get pods -w   # watch to Ready
```

Restart-persistence pass (the real portability test):

```sh
kubectl --context k3d-sntb-local -n identity delete pod freeipa-dc1-0
# comes back 1/1 Ready from the /data PVC, NO reinstall  ✅
```

## Platform comparison (fill in as you test)

| Concern | macOS (MacBook Pro) | Windows (THinkStation) |
|---------|---------------------|------------------------|
| Engine | OrbStack | Rancher Desktop (dockerd) on WSL2 |
| Arch | arm64 (native) | amd64 (native) |
| Dev cluster | k3d | k3d (on Rancher Desktop's dockerd) |
| Where `make` runs | macOS shell | WSL2 Ubuntu shell |
| LoadBalancer (dev) | k3d klipper-lb | k3d klipper-lb |
| Staging LB | MetalLB (OrbStack VM subnet) | MetalLB (WSL2 Rocky 9 distro) — future |
| Kernel page size | 4K (VM) | 4K (WSL2) — neither hits the Pi 5 16K jemalloc bug |
| Sleep hazard | Mac sleep wedges the VM (`caffeinate`) | WSL2 shutdown on host sleep — restart the distro |
| `kinit-test` | ☐ pass | ☐ pass |
| restart-persistence | ☐ pass | ☐ pass |
| install time | ___ min | ___ min |

## Notes & gotchas

- **Run the repo's bash/Makefile flow inside WSL2**, not native PowerShell, wherever you
  can — it is byte-for-byte the Linux path the manifests are validated on. Reserve the
  PowerShell bootstrap for hosts where WSL `make` isn't set up.
- Rancher Desktop's kubectl context is `rancher-desktop` (its built-in k3s). We do **not**
  use it here — we run **k3d** on its dockerd so the tier matches the Mac dev tier exactly
  (same `clusters/local/k3d-config.yaml`, same `overlays/local`).
- A WSL2 RKE2 staging tier (Rocky 9 distro → RKE2 + MetalLB) mirrors the Mac staging tier
  and is the natural next step; it is out of scope for the first portability pass.

## Related

- macOS counterpart: [`testing-macos.md`](testing-macos.md)
- Deploy & verify: [`deploy-and-verify.md`](deploy-and-verify.md)
- Why not federate the two: [ADR-0011](../decisions/0011-defer-cross-host-federation.md)
