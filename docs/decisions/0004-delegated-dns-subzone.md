# ADR-0004: FreeIPA serves only a delegated DNS subzone

**Status:** accepted · 2026-07-07

## Context

Lab DNS and DHCP are (and will remain) hosted outside FreeIPA. Kerberos and
client autodiscovery want SRV/TXT records under the IPA domain, and FreeIPA
manages those records automatically when it runs integrated DNS.

## Decision

FreeIPA runs integrated DNS (`--setup-dns`) but is authoritative **only** for
its own subzone `ipa.sntb.lab`. The realm is `IPA.SNTB.LAB`; DCs live inside
the subzone. The parent `sntb.lab` DNS delegates the subzone via NS + glue
records (phase 4). Everything else forwards upstream (`--auto-forwarders`,
DNSSEC validation off because upstream is an internal resolver).

## Consequences

- SRV records, replica records, and client autodiscovery are self-maintaining.
  No manual record sync with the external DNS.
- Client hosts can keep their names in the parent zone. Realm/domain mapping is
  handled by SRV lookups (the domain does not need to match the hostname suffix).
- Local phase 1 has no parent DNS: in-cluster resolution uses CoreDNS rewrites;
  workstation access uses mapped localhost ports and explicit `--server` flags.
