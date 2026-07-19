# ddi: SpatiumDDI (shadow mode)

DNS / DHCP / IPAM subsystem for the SNTB lab, running SpatiumDDI
(github.com/spatiumddi/spatiumddi, Apache-2.0) via Docker Compose on the
ThinkStation. Version pinned to `2026.07.11-1`.

Stack: postgres, redis, migrate (one-shot), api, worker, beat, frontend,
plus the `dns` profile (BIND9 agent) and `dhcp` profile (Kea agent). The
docker socket is mounted read-only into api and worker so the Docker
integration can discover containerlab containers.

## Why shadow mode

The stack publishes offset host ports on purpose:

| Service      | Host port | Real-world port |
|--------------|-----------|-----------------|
| UI (nginx)   | 8077      | 80/443          |
| API          | 8000      | n/a             |
| DNS (BIND9)  | 1053      | 53              |
| DHCP (Kea)   | 6767/udp  | 67/udp          |
| Kea HA peer  | 8001      | n/a             |

On offset ports it cannot capture real LAN DNS or DHCP traffic. AdGuard
(pi0/pi1) and the UDM DHCP server stay authoritative; this stack holds
the lab address plan and proves the control-plane-to-agent sync path.
See [ADR-0009](../docs/decisions/0009-ddi-spatiumddi-shadow.md) and
[docs/architecture/ddi.md](../docs/architecture/ddi.md) for the promotion
gates toward pi2.

## Bring-up

1. Create the real env file (untracked; `.env` is gitignored):

       cp ddi/compose/.env.example ddi/compose/.env

   then replace every REPLACE_ME value per the generation comments in
   the file. Real secrets never go in git.

2. From the repo root:

       make ddi-up      # pulls images, starts core + dns + dhcp profiles
       make ddi-status  # compose ps
       make ddi-logs    # follow logs
       make ddi-down    # stop (volumes survive)

The user is not in the docker group on the ThinkStation, so the Makefile
targets use `sudo docker compose` (same pattern as the netlab targets).
UI at http://localhost:8077, API health at
http://localhost:8000/health/live.
