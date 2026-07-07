# Runbook: enroll a Linux host into FreeIPA (off local auth)

Goal: a host where login, access control, and sudo come from the DCs — no local
user accounts in daily use. Works for a test VM/container (phase 3) and real lab
hosts (phase 4).

## Prerequisites

- Host resolves the DCs: either via the delegated zone (`dig dc1.ipa.sntb.lab`)
  or temporary `/etc/hosts` entries during phase 3 local testing.
- Host clock within 5 minutes of the DCs (enable chrony/ntpd).
- A break-glass **local** account with a strong vaulted password exists
  (`sudo`-capable). Never skip this on infrastructure hosts.

## Enroll

```sh
# RHEL-family
sudo dnf install -y ipa-client
# Debian-family: sudo apt install -y freeipa-client

sudo ipa-client-install \
  --domain=ipa.sntb.lab \
  --realm=IPA.SNTB.LAB \
  --server=dc1.ipa.sntb.lab --server=dc2.ipa.sntb.lab \
  --fixed-primary \
  --mkhomedir \
  --principal=admin
```

Notes:
- `--mkhomedir` — home directories auto-created on first login (pam_oddjob_mkhomedir).
- `--fixed-primary` + two `--server` flags: explicit server list with failover,
  useful until DNS SRV discovery is in place; once the delegated zone works,
  drop both and let autodiscovery do it.
- Force Kerberos over TCP (LB-friendly): in `/etc/krb5.conf` `[libdefaults]`
  add `udp_preference_limit = 1`.

## Verify

```sh
kinit <your-user>            # get a ticket as a directory user
klist
id <your-user>               # groups come from IPA via SSSD
ssh <your-user>@localhost    # login works, homedir created
sudo -l                      # sudo rules come from IPA (after phase-3 rules exist)
sudo ipa-client-automount 2>/dev/null || true   # only if using automount
```

## Cut over from local auth (per host)

1. Confirm the directory user can log in AND sudo (via IPA sudo rules).
2. Confirm HBAC: `ipa hbactest --user=<user> --host=<fqdn> --service=sshd`.
3. Lock (don't delete) the old local daily-driver account:
   `sudo usermod -L olduser`.
4. Leave the break-glass account untouched; record it in the vault.
5. After a week of clean operation, optionally archive the old user's home dir.

## Rollback / de-enrollment

```sh
sudo ipa-client-install --uninstall     # host side
ipa host-del <fqdn>                     # directory side (from a DC or enrolled admin host)
```

If the DCs are unreachable and you're locked out: console login with the
break-glass local account, then either fix connectivity or uninstall the client.
