# Runbook: expose SNTB subsystems as Tailscale Services

Goal: reach the RKE2 staging API, the Auth Server, and the Artemis broker over the
tailnet, instead of depending on LAN/bridge paths. This is not a nicety right now — the
workstation currently **cannot open any TCP connection on the matrix LAN or to the
OrbStack bridge** (ICMP works, TCP is filtered; see issue #13), while TCP over Tailscale
works fine. Services route around that entirely.

Tailnet: **`tailnet-name.ts.net`**. A Service is reachable at
`<service-name>.tailnet-name.ts.net`.

## How this works (and the two constraints that shape everything)

A **Service host** is a tailnet device that advertises endpoints for a Service. You define
the Service in the admin console (name + ports), the host advertises it with
`tailscale serve`, and you approve the advertisement in the console.

> [!warning] Constraint 1 — `serve` proxies to **localhost only**
> The target must be a port on the advertising host (`tcp://localhost:PORT`). You cannot
> point a Service at another machine's IP. So the service host has to be the box where the
> port actually listens — which is why the RKE2 VM must join the tailnet itself, and why
> pi2 forwards to **NodePorts** rather than to the MetalLB IP `192.168.50.60`.

> [!warning] Constraint 0 — the service host must be a **tagged node**
> `tailscale serve --service=...` refuses with **`service hosts must be tagged nodes`** on a
> user-owned device. Defining the Service in the console is not enough; the advertising
> host has to carry an ACL tag. One-time setup:
>
> 1. **Access Controls** → add a tag owner:
>    ```json
>    "tagOwners": { "tag:sntb": ["autogroup:admin"] }
>    ```
> 2. **Tag the host.** For an existing node, the console is easiest:
>    Machines → the node → ⋯ → *Edit ACL tags* → add `tag:sntb`. For a new node, tag it at
>    first login: `tailscale up --advertise-tags=tag:sntb`.
>
> Know what tagging changes before doing it to a production node: a tagged device is
> governed **solely by ACL rules** — it loses the implicit access a user-owned device has.
> With the default allow-all policy nothing breaks; with a restrictive policy you can cut
> yourself off from the box. Tagged nodes also stop expiring, which is what you want for
> servers. **Check your ACL policy before tagging pi2** — it is the identity root of trust
> and the path you administer it over.

> [!warning] Constraint 0b — approve via **autoApprovers**, and re-advertise afterwards
> Console approval of a service host proved unreliable here (2026-07-26): advertisements
> sat unapproved, and `service-host` never appeared in the node's CapMap. The declarative
> path is more dependable — put this in the tailnet policy file:
>
> ```jsonc
> "autoApprovers": {
>     "routes":   { "192.168.50.0/24": ["tag:sntb"] },
>     "exitNode": ["tag:sntb"],
>     "services": {
>         "svc:artemis":  ["tag:sntb"],
>         "svc:ipa":      ["tag:sntb"],
>         "svc:rke2-api": ["tag:sntb"],
>     },
> },
> ```
>
> **Auto-approvers are not retroactive.** They only fire when Tailscale *first receives* an
> advertisement, so after saving the policy you must re-advertise:
>
> ```sh
> # routes / exit node
> sudo tailscale set --advertise-routes= --advertise-exit-node=false
> sudo tailscale set --advertise-exit-node --advertise-routes=192.168.50.0/24
> # services
> sudo tailscale serve clear svc:<name>      # then re-run the serve commands below
> ```
>
> This worked immediately for **routes and exit node** (`PrimaryRoutes` populated,
> `ExitNodeOption: True`). Service VIPs did **not** issue by the same route — see the
> "Known gap" section at the end.

> [!warning] Constraint 2 — **TCP only**
> Layer-4 Services carry TCP. UDP needs Linux layer-3 endpoints and extra OS setup. This
> matters for FreeIPA: Kerberos and DNS both prefer UDP. See the caveats below.

---

## 1. RKE2 staging API — the one that unblocks `make rke2-*`

The rke2 VM is **not currently on the tailnet**, and the Mac cannot reach it over TCP, so
the VM must advertise the Service itself.

```sh
# in the VM (Rocky 9)
orb -m rke2 sudo sh -c 'curl -fsSL https://tailscale.com/install.sh | sh'
# tag it at first login so it is eligible to host a Service (Constraint 0)
orb -m rke2 sudo tailscale up --advertise-tags=tag:sntb    # follow the auth URL it prints
```

Console → **Services → Define a Service**: name `rke2-api`, ports `tcp:6443`.

```sh
# advertise from the VM, then approve the pending advertisement in the console
orb -m rke2 sudo tailscale serve --service=svc:rke2-api --tcp=6443 tcp://localhost:6443
orb -m rke2 sudo tailscale serve status
```

Point the kubeconfig at it. The API cert has SANs `DNS:rke2.orb.local` and
`IP:192.168.60.17` but **not** the Service name, so validate against a real SAN rather
than disabling verification:

```sh
kubectl config set-cluster rke2-local --server=https://rke2-api.tailnet-name.ts.net:6443
kubectl config set-cluster rke2-local --tls-server-name=rke2.orb.local
kubectl --context rke2-local get nodes        # verify
```

## 2. Artemis broker (pi2)

pi2 is already on the tailnet (`100.64.0.10`). The broker is exposed as NodePorts, which
*do* listen on the node, so localhost forwarding works. Map the natural ports to the
NodePorts so clients use familiar numbers:

Console → Define a Service: name `artemis`, ports `tcp:61616,8161,5672,1883`.

```sh
# on pi2
sudo tailscale serve --service=svc:artemis --tcp=61616 tcp://localhost:30616   # core
sudo tailscale serve --service=svc:artemis --tcp=8161  tcp://localhost:30161   # console
sudo tailscale serve --service=svc:artemis --tcp=5672  tcp://localhost:30672   # AMQP
sudo tailscale serve --service=svc:artemis --tcp=1883  tcp://localhost:30883   # MQTT
sudo tailscale serve status
```

Verify from anywhere on the tailnet:

```sh
nc -vz artemis.tailnet-name.ts.net 61616
curl -sI http://artemis.tailnet-name.ts.net:8161/console | head -1
```

## 3. FreeIPA — the Auth Server (pi2)

NodePorts as of 2026-07-26 (re-check with
`kubectl --context sntb-homelab -n identity get svc freeipa-dc1`; they are stable unless
the Service is recreated):

| Service port | NodePort |
|---|---|
| 443 https | 32542 |
| 389 ldap | 32408 |
| 636 ldaps | 32201 |
| 88 kerberos | 32142 |
| 464 kpasswd | 31313 |
| 53 dns | 30642 |

Console → Define a Service: name `ipa`, ports `tcp:443,389,636,88,464,53`.

```sh
# on pi2
sudo tailscale serve --service=svc:ipa --tcp=443 tcp://localhost:32542
sudo tailscale serve --service=svc:ipa --tcp=389 tcp://localhost:32408
sudo tailscale serve --service=svc:ipa --tcp=636 tcp://localhost:32201
sudo tailscale serve --service=svc:ipa --tcp=88  tcp://localhost:32142
sudo tailscale serve --service=svc:ipa --tcp=464 tcp://localhost:31313
sudo tailscale serve --service=svc:ipa --tcp=53  tcp://localhost:30642
sudo tailscale serve status
```

> [!warning] Do NOT connect to FreeIPA *by the Service name* — map the IPA name to it
> Kerberos service principals and the TLS cert are bound to **`dc1.ipa.sntb.lab`**. A client
> that connects to `ipa.tailnet-name.ts.net` will ask the KDC for
> `HTTP/ipa.tailnet-name.ts.net@IPA.SNTB.LAB`, which does not exist, and GSSAPI fails —
> the same identity-binding trap as Bug 5 in the worklog.
>
> The correct pattern is: keep using **`dc1.ipa.sntb.lab`** everywhere, and make that name
> resolve to the Service. On a roaming client:
> ```sh
> # /etc/hosts (or split DNS): map the IPA name to the Service's tailnet address
> <tailnet-ip-of-svc:ipa>   dc1.ipa.sntb.lab
> ```
> Then `kinit`, LDAP, and the WebUI all keep working because the name matches the ticket
> and the certificate. The Service supplies transport only.

> [!warning] TCP-only consequences for identity
> - **Kerberos must run over TCP.** Set `udp_preference_limit = 1` in the client's
>   `/etc/krb5.conf` `[libdefaults]` — already this project's standing practice.
> - **Do not use this Service as a DNS resolver.** Port 53 here is TCP-only; ordinary
>   resolvers query over UDP first. AdGuard/UDM stay the resolution path.

> [!warning] This is the root of trust
> Exposing the Auth Server on the tailnet widens its reach. Restrict it with ACL tags on
> the Service (console → Access Controls) rather than leaving it open to every device.

---

## Verify (any Service)

```sh
tailscale status --json | jq '.Self.CapMap."service-host"'   # on the service host
tailscale serve status                                       # what this host advertises
nc -vz <service>.tailnet-name.ts.net <port>             # from another tailnet device
```

Advertisements stay **pending until approved** in the admin console (Services → the
service → Service hosts → Approve). If a connection is refused after approval, check ACLs
before re-debugging the host.

Turn an endpoint off by re-issuing the command with `off`:

```sh
sudo tailscale serve --service=svc:artemis --tcp=61616 tcp://localhost:30616 off
```

## Known gap — Service VIPs not issuing (as of 2026-07-26)

Everything on the host side is in place and verified, but **no Service has been assigned a
VIP**, so the three MagicDNS names do not resolve. State at the end of the session:

| Checked | Result |
|---|---|
| pi2 tagged | `tag:sntb` ✅ |
| pi2 `AdvertiseServices` | `['svc:artemis', 'svc:ipa']` ✅ |
| `rke2-staging` VM | joined, tagged, advertising `svc:rke2-api` ✅ |
| pi2 `service-host` capability | **absent** ❌ |
| `dig @100.100.100.100 artemis\|ipa\|rke2-api...` | **no answer** (from the Mac *and* from pi2) ❌ |
| Same query for `pi2.tailnet-name.ts.net` | resolves — so MagicDNS itself is healthy |

Ruled out along the way: plan gating (Services are available on the Free plan during public
beta), a stale client netmap (pi2 sees the same thing the workstation does), and port
mismatch (Service port lists were corrected to match what is advertised).

The missing `service-host` capability is the tell: the coordination server has not granted
the node service-host status, so no VIP is minted. Next things to try: confirm each
Service's *definition* still lists exactly the advertised ports, re-check for a pending
approval under Services → *Service hosts*, and if it still does not issue, treat it as a
beta-side issue worth a Tailscale support thread.

**What does work today, and is the more useful outcome:** pi2 is an approved **exit node**
and **subnet router** for `192.168.50.0/24` (`ExitNodeOption: True`,
`PrimaryRoutes: ['192.168.50.0/24']`), verified by routing the workstation's traffic through
it. Note this does *not* fix the workstation's own LAN access: macOS keeps routing
`192.168.50.0/24` out `en0` because it is the local subnet, which is exactly where the TCP
filter lives (issue #13).

## Related

- Why this is needed right now: issue #13 (host TCP filter on the workstation)
- Deferred cross-host federation, which uses the same mesh: [ADR-0011](../decisions/0011-defer-cross-host-federation.md)
- Placement and ports: [`../architecture/topology.md`](../architecture/topology.md) · [`../OPERATIONS.md`](../OPERATIONS.md)
