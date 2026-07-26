# Runbook: operate the DDI (SpatiumDDI, shadow mode)

Goal: bring up, use, and verify the DNS/DHCP/IPAM control plane that holds the SNTB lab
address plan. It runs **SpatiumDDI** via Docker Compose **on the ThinkStation**, in
**shadow mode** on offset ports so it never competes with the real LAN authority.

Design and gates: [ADR-0009](../decisions/0009-ddi-spatiumddi-shadow.md);
architecture: [`../architecture/ddi.md`](../architecture/ddi.md).

> [!warning] Shadow, not authoritative
> DNS is on **1053** and DHCP on **6767**, so this stack cannot capture real LAN traffic.
> The **UDM (`192.168.50.1`) owns LAN DHCP** and **AdGuard (pi0/pi1) owns LAN DNS**;
> `ddi.sntb.lab` is **not** delegated. Promotion to pi2 and any authoritative cutover are
> gated in ADR-0009 — see [`ddi-promotion.md`](ddi-promotion.md) *(future)*, not this runbook.

## Prerequisites

- Run **on the ThinkStation** (WSL2, amd64). Commands use `sudo docker compose` because
  the operator is not in the docker group (same pattern as the netlab targets).
- Real env file exists (untracked): `cp ddi/compose/.env.example ddi/compose/.env`, then
  replace every `REPLACE_ME` per the generation comments (`openssl rand -hex 32`, and a
  Fernet key for `CREDENTIAL_ENCRYPTION_KEY`). `chmod 600 ddi/compose/.env`. Never commit it.
- `DOCKER_GID` in `.env` matches `stat -c '%g' /var/run/docker.sock` (110 on the
  ThinkStation; a wrong gid = EACCES for the container uid).

## Bring-up

```sh
make ddi-up        # pulls images, starts core + dns + dhcp profiles
make ddi-status    # compose ps -a
make ddi-logs      # follow
make ddi-down      # stop (named volumes survive)
```

Expected on first bring-up:
- `migrate` runs `alembic upgrade head` and exits 0.
- `dns-bind9` restarts a few times while it races the api (connection refused → registers),
  then settles. Not a crash loop.
- **Admin-seed race**: the api seeds `admin`/`admin` (forced change) only if the users table
  exists and is empty. On a cold start the api can beat `migrate`, silently skip the seed,
  and login fails. One-time fix:

  ```sh
  sudo docker compose --project-directory ddi/compose --profile dns --profile dhcp restart api
  # api log then shows: default_admin_created
  ```

## First-login (once)

No other endpoint works until the forced password change is done. UI at
`http://localhost:8077`, or via the API (`localhost:8000`, Swagger at `/api/docs`):

```sh
# POST /api/v1/auth/login        {username, password}   -> token
# POST /api/v1/auth/change-password {current_password, new_password}
```

Store the new admin credentials in the untracked `ddi/compose/.env.admin` (chmod 600) —
a separate file compose does **not** load, so the password never lands in a container env.

## The address plan (IPAM) — the reason this stack exists

SpatiumDDI's IPAM is the **lab address-plan-of-record**. Hierarchy is **space > block >
subnet**. As built (`POST /api/v1/ipam/...`, or the UI equivalent):

| Level | Value | Notes |
|-------|-------|-------|
| space | `sntb-lab` | the lab |
| block | `192.168.50.0/24` | matrix LAN (UDM side) → also a `/24` subnet |
| block | `100.64.0.0/10` | Tailscale CGNAT — left block-only (a `/10` subnet is wrong granularity) |
| block | `172.20.20.0/24` | containerlab mgmt net `clab` → also a `/24` subnet |

Agent registration is automatic: both agents self-register with the `DNS_AGENT_KEY` /
`DHCP_AGENT_KEY` from `.env` (api log: `dns_agent_registered`, `dhcp_agent_registered`).
Confirm: `GET /api/v1/dns/groups` (a `default` group is auto-created),
`GET /api/v1/dns/groups/{gid}/servers`, `GET /api/v1/dhcp/servers`.

### Add a DNS zone + record (proves control-plane → agent sync)

```sh
# POST /api/v1/dns/groups/{gid}/zones             name=ddi.sntb.lab, zone_type=primary, kind=forward
# POST /api/v1/dns/groups/{gid}/zones/{zid}/records  name=test, record_type=A, value=192.168.50.52
```

Sync to the bind9 agent is automatic via longpoll; resolvable within seconds.

### Docker discovery (containerlab nodes → IPAM)

Feature-gated, off by default. On the ThinkStation the api/worker mount
`/var/run/docker.sock` read-only, so the control plane can mirror the `clab-netlab-*`
containers into IPAM (integration flow #2):

```sh
# PATCH /api/v1/admin/feature-modules/integrations.docker   {"enabled": true}
# POST  /api/v1/docker/hosts/test
# POST  /api/v1/docker/hosts   connection_type=unix, endpoint=/var/run/docker.sock,
#                              ipam_space_id=<sntb-lab>, mirror_containers=true
# POST  /api/v1/docker/hosts/{id}/sync
```

Note: use the plain path `/var/run/docker.sock` (the `unix://` scheme form fails with
ENOENT). Mirrored containers appear as IPAM addresses
(`GET /api/v1/ipam/addresses/search?q=clab`). The mirror auto-creates parent blocks for
container networks (e.g. `172.16.0.0/12`); harmless, leave them.

## Verify

```sh
make ddi-status                                   # all Up (healthy), migrate Exited (0)
curl -s localhost:8000/health/live                # {"status":"ok"}
dig @127.0.0.1 -p 1053 test.ddi.sntb.lab +short   # 192.168.50.52  (control plane -> agent sync)
sudo ss -ulnp | grep -w :67                       # NOTHING: real DHCP untouched, only 6767
```

Persistence: zone, record, IPAM, and admin login all survive `make ddi-down && make ddi-up`
(state is in the postgres named volume). WSL2 note: verify from this host (`localhost`);
LAN reachability is out of scope for shadow mode.

## Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| login fails right after first bring-up | admin-seed race — `restart api` (see Bring-up) |
| `dns-bind9` keeps restarting early | racing the api on cold start; settles after api is up |
| container EACCES on the docker socket | `DOCKER_GID` ≠ host socket gid; fix in `.env`, recreate |
| `make ddi-up` refuses to start | `ddi/compose/.env` missing — create it from `.env.example` |
| Docker discovery finds nothing | feature module disabled, or endpoint given as `unix://…` |

## Related

- Architecture + ports: [`../architecture/ddi.md`](../architecture/ddi.md)
- Decision + promotion gates: [ADR-0009](../decisions/0009-ddi-spatiumddi-shadow.md)
- Where the DDI fits: [`../architecture/system-integration.md`](../architecture/system-integration.md)
- Operations overview: [`../OPERATIONS.md`](../OPERATIONS.md)
