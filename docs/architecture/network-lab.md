# Network lab: containerlab and Nokia SR Linux

See [ADR-0006](../decisions/0006-network-lab-containerlab-srlinux.md) for the
full story. Two Cisco options (XRd Free, then IOL) were tried and ruled out
the same day, both blocked by image-sourcing licensing walls, before landing
on SR Linux, which is genuinely free with no account needed.

## One-time setup (per host)

1. Docker engine running (`sudo systemctl start docker`).
2. containerlab installed:
   ```sh
   curl -sL https://get.containerlab.dev | sudo bash
   sudo usermod -aG clab_admins $USER   # then re-login, or `newgrp clab_admins`
   ```
3. Pull the image. No login, no account:
   ```sh
   docker pull ghcr.io/nokia/srlinux
   ```
   That's it. No manual download, no `docker load`, no EULA.

## Running the lab

```sh
make netlab-deploy    # containerlab deploy -t network/topologies/srl-basic.clab.yml
make netlab-status    # containerlab inspect for this topology
make netlab-destroy   # tear down (safe, no persistent state)
```

`srl-basic.clab.yml` is two SR Linux nodes (`r1`, `r2`) on a point-to-point
link. The topology file's `e1-1` shorthand maps to interface `ethernet-1/1`
in the CLI and config. Connect with:

```sh
docker exec -it clab-netlab-r1 sr_cli
# non-interactive: docker exec clab-netlab-r1 sr_cli -d "show interface ethernet-1/1"
```

Verified 2026-07-18: both nodes came up. `show interface ethernet-1/1`
reports `up, speed 25G` on both r1 and r2. The veth link is real, not just
two containers running side by side.

Default credentials, if you ever need to hit the management interface some
other way: `admin` / `NokiaSrl1!`. containerlab also auto-enables SSH pubkey
auth for root, admin, and linuxadmin if you have keys in `~/.ssh`.

## Notes

- Topology name and node names are prefixed `clab-netlab-*` by containerlab's
  default naming (`name: netlab` in the topology file).
- No k8s, no kustomize overlays here. containerlab's own YAML is the
  topology-as-code, so there's no `clusters/` equivalent for this subsystem.
- Nothing here persists data worth backing up. `make netlab-destroy` any time.
- SR Linux images are multi-arch, amd64 and arm64 since release 24.10.1. This
  subsystem could move to an arm64 host later without an image change, unlike
  the Cisco options that were considered first.
