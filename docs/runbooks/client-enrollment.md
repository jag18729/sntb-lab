# Runbook: enroll a Linux host into FreeIPA (off local auth)

Goal: a host where login, access control, and sudo come from the DCs, with no
local user accounts in daily use. Works for a test VM/container (phase 3) and
real lab hosts (phase 4).

## Prerequisites

- Host resolves the DCs: either via the delegated zone (`dig dc1.ipa.sntb.lab`)
  or temporary `/etc/hosts` entries during phase 3 local testing.
- Host clock within 5 minutes of the DCs (enable chrony/ntpd).
- A break-glass **local** account with a strong vaulted password exists
  (`sudo`-capable). Never skip this on infrastructure hosts.

## Enroll

Preferred: **pre-register the host with a one-time password** (no admin
credentials ever touch the client):

```sh
# On a DC / enrolled admin host:
ipa host-add client1.ipa.sntb.lab --random --force   # note the printed OTP
```

```sh
# On the client, RHEL-family. Install sshd first (see note below):
sudo dnf install -y ipa-client openssh-server
# Debian-family: sudo apt install -y freeipa-client openssh-server

sudo ipa-client-install \
  --domain=ipa.sntb.lab \
  --realm=IPA.SNTB.LAB \
  --server=dc1.ipa.sntb.lab --server=dc2.ipa.sntb.lab \
  --fixed-primary \
  --mkhomedir \
  --password='<the-OTP>' --unattended
```

Notes:
- `--mkhomedir`: home directories auto-created on first login (pam_oddjob_mkhomedir).
- `--fixed-primary` plus two `--server` flags: explicit server list with failover,
  useful until DNS SRV discovery is in place. Once the delegated zone works,
  drop both and let autodiscovery do it.
- Force Kerberos over TCP (LB-friendly): in `/etc/krb5.conf` `[libdefaults]`
  add `udp_preference_limit = 1`.
- **Install openssh-server BEFORE enrolling** (learned 2026-07-13): the
  installer only configures components it finds. sshd installed afterward
  lacks `GSSAPIAuthentication yes`, so SSO ssh fails with a bare
  "Permission denied". Fix after the fact:
  `printf 'GSSAPIAuthentication yes\n' > /etc/ssh/sshd_config.d/04-ipa.conf && systemctl restart sshd`
- **Local-user name collisions** (learned 2026-07-13): if a local account has
  the same name as the directory user (files wins in nsswitch), SSSD's
  principal→user mapping can fail GSSAPI ssh authorization even though the
  token validates. During migration, expect weirdness on collided names until
  the cut-over step locks the local account. Test with a clean directory-only
  user first.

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
