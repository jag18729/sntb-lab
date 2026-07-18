# rke2-local: RKE2 staging cluster in an OrbStack VM

The middle tier of the promote-through-environments path (ADR-0002):
k3d (dev), then **RKE2 VM (staging)**, then RKE2 home lab (prod, phase 4).

Runs real RKE2 on Rocky 9 arm64 inside an OrbStack Linux machine. Same
security posture, LoadBalancer, storage, and CoreDNS mechanics the lab will use.

## Bring-up

```sh
# 1. VM + RKE2 server
orbctl create rocky:9 rke2
orb -m rke2 sudo bash -c 'mkdir -p /etc/rancher/rke2 && printf "tls-san:\n  - rke2.orb.local\n  - $(hostname -I | cut -d" " -f1)\nwrite-kubeconfig-mode: \"0644\"\n" > /etc/rancher/rke2/config.yaml'
orb -m rke2 sudo bash -c 'curl -sfL https://get.rke2.io | sh - && systemctl enable --now rke2-server'
# first start pulls images, allow ~5 min. Watch: orb -m rke2 sudo journalctl -u rke2-server -f

# 2. kubeconfig, into Mac context "rke2-local"
orb -m rke2 sudo cat /etc/rancher/rke2/rke2.yaml \
  | sed 's/127.0.0.1/rke2.orb.local/; s/default/rke2-local/g' \
  > ~/.kube/rke2-local.yaml   # BSD sed: no \b word boundaries
export KUBECONFIG=~/.kube/config:~/.kube/rke2-local.yaml
kubectl config view --flatten > ~/.kube/config.new && mv ~/.kube/config.new ~/.kube/config

# 3. Storage. RKE2 ships no default StorageClass (k3s bundles local-path, RKE2 does not)
kubectl --context rke2-local apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.30/deploy/local-path-storage.yaml
kubectl --context rke2-local patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'

# 4. MetalLB. RKE2 has no built-in LoadBalancer (klipper-lb is k3s-only)
kubectl --context rke2-local apply -f https://raw.githubusercontent.com/metallb/metallb/v0.14.8/config/manifests/metallb-native.yaml
kubectl --context rke2-local -n metallb-system wait --for=condition=Available deploy/controller --timeout=120s
kubectl --context rke2-local apply -f clusters/rke2-local/metallb-pool.yaml

# 5. CoreDNS rewrites (HelmChartConfig, not the k3s coredns-custom ConfigMap)
kubectl --context rke2-local apply -f clusters/rke2-local/coredns-helmchartconfig.yaml
# rke2's helm controller re-renders rke2-coredns; verify with:
#   kubectl --context rke2-local -n kube-system get cm rke2-coredns-rke2-coredns -o yaml | grep -A2 rewrite

# 6. Deploy FreeIPA (fresh directory, greenfield, not migrated from k3d)
kubectl --context rke2-local get ns identity >/dev/null 2>&1 || kubectl --context rke2-local create ns identity
kubectl --context rke2-local -n identity create secret generic freeipa-passwords \
  --from-literal=password="$(openssl rand -base64 18)"
kustomize build identity/freeipa/overlays/rke2-local | kubectl --context rke2-local apply -f -
```

## Differences from the k3d cluster (what this tier teaches)

| Concern | k3d | rke2-local |
|---|---|---|
| LoadBalancer | klipper-lb + port maps | MetalLB L2 pool (192.168.60.200-219) |
| StorageClass | local-path built in | local-path-provisioner installed explicitly |
| CoreDNS custom | `coredns-custom` ConfigMap import | `HelmChartConfig` for `rke2-coredns` |
| Privileged pods | permissive | PSA, `identity` ns labeled `enforce: privileged` (in base) |
| Reaching services from Mac | localhost port maps | MetalLB IPs routed directly (OrbStack subnet) |

## Teardown

```sh
orbctl delete rke2          # whole VM, cluster and all
kubectl config delete-context rke2-local
```
