# DDI subsystem architecture: SpatiumDDI (shadow mode)

See [ADR-0009](../decisions/0009-ddi-spatiumddi-shadow.md) for why this is
SpatiumDDI, why it runs via compose on the ThinkStation instead of pi2 K3s,
and the gates for promoting it.

## Topology

```
ThinkStation, Docker Compose
(--project-directory ddi/compose, profiles dns + dhcp, pinned 2026.07.11-1)

  frontend (nginx)     host 8077 -> 80      UI
  api (uvicorn)        host 8000 -> 8000    REST control plane
  worker + beat                             Celery tasks and schedules
  migrate (one-shot)                        schema migrations, exits 0
  postgres 16          named volume         all state, survives ddi-down
  redis 8.6                                 Celery broker / result backend

  dns-bind9 agent      host 1053 -> 53      shadow DNS (tcp+udp)
  dhcp-kea agent       host 6767 -> 67/udp  shadow DHCP
                       host 8001 -> 8000    Kea HA hook port, unused

  control plane -> agents : longpoll config sync (zone and record changes
                            reach the bind9 agent within seconds)
  api + worker -> /var/run/docker.sock (read-only) : container discovery
```

## Ports

| Host port | Container | Purpose |
|-----------|-----------|---------|
| 8077 | frontend 80 | UI (nginx) |
| 8000 | api 8000 | REST API. Health at `/health/live`; OpenAPI at `/api/openapi.json`; Swagger UI at `/api/docs` (not `/docs`) |
| 1053 tcp+udp | dns-bind9 53 | shadow DNS, offset on purpose |
| 6767/udp | dhcp-kea 67 | shadow DHCP, offset on purpose |
| 8001 | dhcp-kea 8000 | Kea HA hook port. UNUSED: no HA pair is configured, so nothing answers here. Not a management endpoint; the Kea control agent listens on container port 8544, which is deliberately unmapped |

## Why shadow mode

The offset ports are the point: on 1053/6767 this stack cannot capture real
LAN DNS or DHCP traffic, so AdGuard (pi0/pi1) and the UDM DHCP server stay
authoritative while the stack holds the lab address plan and proves the
control-plane-to-agent sync path. `ddi.sntb.lab` is not delegated from
AdGuard; delegation is a promotion gate in ADR-0009, not a default.

## Secrets

- `ddi/compose/.env` (untracked, chmod 600): all stack secrets, created from
  the committed `ddi/compose/.env.example` by replacing every REPLACE_ME
  value per the generation comments. Never commit real values.
- `ddi/compose/.env.admin` (untracked, chmod 600): the admin UI/API
  credentials after the forced first-login password change. Kept in a
  separate file that compose does not load, so the password never lands in
  container environments.
- Integration credentials (UniFi, Tailscale, and similar) go into the
  control plane via UI/API only, encrypted at rest with
  `CREDENTIAL_ENCRYPTION_KEY`; never into git.

## One-time configuration runbook

As run on 2026-07-19, via the REST API at `localhost:8000` (OpenAPI at
`/api/openapi.json`, Swagger at `/api/docs`). Every step has a UI
equivalent at `http://localhost:8077`.

1. **Bring-up and the admin seed race.** `make ddi-up`, then watch
   `make ddi-status`. The api seeds a default admin (`admin`/`admin`, with
   forced password change) at startup only if the users table exists and is
   empty. On the very first bring-up the api can start before migrate has
   finished, in which case the seed is skipped silently and login fails.
   One-time fix, after first bring-up:

   ```sh
   sudo docker compose --project-directory ddi/compose --profile dns --profile dhcp restart api
   ```

   The api log then shows `default_admin_created`. Also expected on first
   bring-up: dns-bind9 restarts a few times while it races the api
   (connection refused, then registers); it settles and is not a loop.
2. **Forced password change.** No other endpoint works until it is done:
   `POST /api/v1/auth/login` (JSON username/password), then
   `POST /api/v1/auth/change-password` (current_password, new_password).
   Store the new credentials in the untracked `ddi/compose/.env.admin`
   (chmod 600).
3. **Agent registration: no manual step.** Both agents self-register using
   the DNS_AGENT_KEY / DHCP_AGENT_KEY values already in `.env` (api log:
   `dns_agent_registered`, `dhcp_agent_registered`). Confirm via
   `GET /api/v1/dns/groups` (a group `default` is auto-created), then
   `GET /api/v1/dns/groups/{gid}/servers` and `GET /api/v1/dhcp/servers`.
4. **IPAM.** The hierarchy is space > block > subnet. As built: space
   `sntb-lab` (`POST /api/v1/ipam/spaces`); blocks
   (`POST /api/v1/ipam/blocks`) for 192.168.50.0/24 (matrix LAN),
   100.64.0.0/10 (Tailscale CGNAT, left block-only, a /10 subnet is the
   wrong granularity), and 172.20.20.0/24 (containerlab mgmt net `clab`);
   subnets (`POST /api/v1/ipam/subnets`) for the two /24s.
5. **DNS zone and record.** `POST /api/v1/dns/groups/{gid}/zones` (name
   `ddi.sntb.lab`, zone_type primary, kind forward), then
   `POST /api/v1/dns/groups/{gid}/zones/{zid}/records` (name `test`,
   record_type A, value 192.168.50.52). Sync to the bind9 agent is automatic
   via agent longpoll; resolvable within seconds.
6. **Docker integration (feature-gated, off by default).** Enable with
   `PATCH /api/v1/admin/feature-modules/integrations.docker` and body
   `{"enabled": true}`. Then `POST /api/v1/docker/hosts/test` and
   `POST /api/v1/docker/hosts` with connection_type `unix`, endpoint
   `/var/run/docker.sock` (the plain path; `unix://` scheme forms fail with
   ENOENT), an `ipam_space_id`, and `mirror_containers` true.
   `POST /api/v1/docker/hosts/{id}/sync` forces a sync; mirrored containers
   land as IPAM addresses (`GET /api/v1/ipam/addresses/search?q=clab`).
   The mirror also auto-creates parent blocks for container networks (e.g.
   172.16.0.0/12); harmless, leave them.
7. **UniFi and Tailscale integrations**: not configured yet. Their feature
   modules are also disabled by default; enable the same way when there is
   a reason to, credentials into the UI/API only.

## Verify

```sh
make ddi-status                                   # all Up (healthy), migrate Exited (0)
curl -s localhost:8000/health/live                # {"status":"ok"}
dig @127.0.0.1 -p 1053 test.ddi.sntb.lab +short   # 192.168.50.52 (control plane -> agent sync)
sudo ss -ulnp | grep -w :67                       # NOTHING: real DHCP port untouched, only 6767
```

Verified 2026-07-19: all of the above, plus Docker discovery listing
clab-netlab-r1/r2 in IPAM with the netlab topology deployed, and full
persistence across `make ddi-down && make ddi-up` (zone, record, IPAM, and
admin login intact from the postgres volume). WSL2 note: verify from this
host (localhost); LAN reachability is out of scope for shadow mode.
