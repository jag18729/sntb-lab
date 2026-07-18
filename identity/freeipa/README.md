# FreeIPA on Kubernetes: manifests

Design rationale lives in [docs/architecture/identity.md](../../docs/architecture/identity.md).
This README is the operator's view.

## First bring-up sequence

1. `make up`: k3d cluster plus CoreDNS overrides (`clusters/local/`).
2. `make deploy`: namespace, generated `freeipa-passwords` secret, this overlay.
3. dc1 pod starts, then runs unattended `ipa-server-install` (~10 min on Apple Silicon).
   Watch: `make logs-dc1`. dc2's init container idles until dc1's LDAP answers,
   then dc2 runs `ipa-replica-install` (~10 more min).
4. `make kinit-test`: Kerberos sanity check, `ipa server-find` should list both DCs.

Re-applying is safe: installs only run when `/data` is unconfigured; afterwards
pod starts are ordinary service startups from the PVC.

## Day-2 commands

```sh
make show-password                      # admin + Directory Manager password
make shell-dc1                          # bash on dc1
ipa server-find                         # both DCs registered?
ipa topologysegment-find domain         # replication agreements
ipa-healthcheck                         # full health sweep (run on a DC)
getcert list                            # certmonger-tracked certs and renewals
```

WebUI: `https://localhost:4443` (dc1 through the k3d port map). The cert is
signed by the new IPA CA. Export it once with
`kubectl -n identity exec freeipa-dc1-0 -- cat /etc/ipa/ca.crt` and trust it.

## Troubleshooting

- **Install progress/failures:** `/data/var/log/ipaserver-install.log` (dc1) or
  `ipareplica-install.log` (dc2) inside the pod. The PVC keeps them across
  restarts.
- **Pod up, services down:** `kubectl exec ... -- systemctl status ipa` and
  `journalctl -xe` inside the pod. It's a systemd box.
- **dc2 stuck in init:** either dc1 is not ready yet (normal for ~10 min), or
  CoreDNS overrides are not applied (`dig dc1.ipa.sntb.lab` from any pod should answer).
- **Wipe one DC (last resort):** from the *surviving* DC run
  `ipa server-del dcX.ipa.sntb.lab`, then delete the StatefulSet AND its PVC,
  re-apply. Never delete a replica's volume while it's still in the topology.
- **Wipe everything:** `make nuke` (destroys cluster + data).

## Invariants: do not break

- One StatefulSet per DC, `replicas` stays 1.
- `/data` PVC is the DC's identity; deleting it = decommissioning that DC.
- No ingress in front of IPA; clients talk to the Services directly.
- The `freeipa-passwords` secret never enters git.
