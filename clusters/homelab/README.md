# homelab: pi2 K3s (phase 4 production tier)

The phase-4 identity tier runs on **pi2** (`sentinel-node`), a Raspberry Pi 5
with 16GB and an NVMe root, on the cluster that already serves guardquote,
sentinel, heirloom, marketpulse, monitoring, and nettools. ADR-0005 records
why this is K3s (not the RKE2 the 2026-07-13 plan named) and why it starts
single-DC.

## Cluster facts (verified 2026-07-17)

| Fact | Value | Consequence |
|------|-------|-------------|
| K3s | v1.34.4+k3s1, docker (cri-dockerd) runtime | `sudo docker build` to load local images |
| API | `https://192.168.50.52:6749` (nonstandard port) | context `sntb-homelab` |
| Node IP | 192.168.50.52 on **eth2** (matrix LAN, UDM side) | DC service IP lives here too |
| Cluster domain | **`sentinel.local`**, not cluster.local | coredns-custom rewrites differ from the other tiers |
| Disabled | servicelb, traefik | MetalLB owns LoadBalancer services |
| StorageClass | `local-path` (default) on the NVMe root | explicit in the overlay |
| Free RAM at deploy | ~7.4Gi of 16Gi | fits one DC (~2.5Gi); dc2 goes elsewhere |

## Bring-up order

```sh
# 0. kubeconfig (once, from the workstation):
ssh sysadmin@100.64.0.10 'cat /etc/rancher/k3s/k3s.yaml' \
  | sed 's|127.0.0.1|192.168.50.52|' > ~/.kube/sntb-homelab.yaml
# merge it in as context "sntb-homelab" (rename the default names first)

# 1. MetalLB (native manifests, pinned version) plus the identity pool:
kubectl --context sntb-homelab apply -f \
  https://raw.githubusercontent.com/metallb/metallb/v0.15.3/config/manifests/metallb-native.yaml
kubectl --context sntb-homelab -n metallb-system wait --for=condition=Available deploy/controller --timeout=180s
kubectl --context sntb-homelab apply -f clusters/homelab/metallb-pool.yaml

# 2. CoreDNS rewrites (sentinel.local names!):
kubectl --context sntb-homelab apply -f clusters/homelab/coredns-custom.yaml
kubectl --context sntb-homelab -n kube-system rollout restart deploy coredns

# 3. Deploy dc1 (from the repo root):
make hl-deploy
make hl-logs-dc1        # ~15-25 min unattended ipa-server-install
make hl-kinit-test
```

## Network placement

`dc1.ipa.sntb.lab` = **192.168.50.60**, announced by MetalLB L2 on eth2 only.
Matrix-LAN hosts (ThinkStation, Mac, UDM clients) reach it directly. DMZ-zone
hosts (pi0/pi1/rv2) route via the PA-220. Per-zone rules for
88/389/636/443/53/464 are an enrollment-time task, host by host.

**UDM to-dos** (Network app was 502 on deploy day): DHCP exclusion/reservation
for .60; static lease for pi2 eth2 .52.

## DNS

AdGuard (pi0 primary, pi1 secondary) gets a conditional upstream:

```
[/ipa.sntb.lab/]192.168.50.60
```

Parent domain `sntb.lab` stays external to IPA per ADR-0004.

## Capacity notes

The sizing rule (WORKLOG 2026-07-13) says ~2.5Gi per DC. The base manifests
request 2Gi and limit 3Gi. pi2 had ~7.4Gi available before deploy, so one DC
is comfortable and two is not. dc2 waits for a second >=8GB node (see
MASTER_PLAN phase 4 hardware task).
