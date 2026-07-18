#!/bin/bash
# Phase-3 identity design, scripted (originally applied by hand on the RKE2
# staging tier, 2026-07-13). Greenfield-safe and idempotent: existing objects
# are left alone, so it can re-run after a rebuild or on a new tier.
#
# Run inside a DC pod with an admin TGT:
#   kubectl -n identity exec -it freeipa-dc1-0 -- bash -c \
#     'echo "$PASSWORD" | kinit admin && bash -s' < scripts/phase3-identity.sh
#
# Design (see docs/MASTER_PLAN.md phase 3):
#   users:   labadmin, labuser  -> sntb-admins   (personal admin accounts)
#            labops         -> sntb-operators (operator test account)
#            admin           -> break-glass only (no ssh: not in any HBAC rule)
#   HBAC:    allow_all DISABLED
#            sntb-admins-all      : sntb-admins, any service, any host
#            sntb-operators-ops   : sntb-operators, sshd only, operations-hosts only
#   sudo:    sntb-admins-sudo-all : ALL commands everywhere, with authentication
set -euo pipefail

have() { ipa "$1-show" "$2" >/dev/null 2>&1; }

pw() { openssl rand -base64 12; }

# --- users ------------------------------------------------------------------
declare -A CREATED_PW=()
for u in labadmin:Rafael:Garcia labuser:Rafael:Garcia labops:Ops:Test; do
  IFS=: read -r login first last <<<"$u"
  if ! have user "$login"; then
    P=$(pw)
    echo "$P" | ipa user-add "$login" --first="$first" --last="$last" --password
    CREATED_PW[$login]=$P
  else
    echo "user $login exists, skipping"
  fi
done

# --- groups -----------------------------------------------------------------
have group sntb-admins    || ipa group-add sntb-admins    --desc="SNTB administrators"
have group sntb-operators || ipa group-add sntb-operators --desc="SNTB operators"
ipa group-add-member sntb-admins    --users=labadmin --users=labuser || true
ipa group-add-member sntb-operators --users=labops               || true

# --- hostgroup --------------------------------------------------------------
have hostgroup operations-hosts || ipa hostgroup-add operations-hosts \
  --desc="Hosts operators may ssh into"

# --- HBAC -------------------------------------------------------------------
if ! have hbacrule sntb-admins-all; then
  ipa hbacrule-add sntb-admins-all --desc="Admins: any service on any host" \
    --hostcat=all --servicecat=all
  ipa hbacrule-add-user sntb-admins-all --groups=sntb-admins
fi
if ! have hbacrule sntb-operators-ops; then
  ipa hbacrule-add sntb-operators-ops --desc="Operators: sshd on operations-hosts"
  ipa hbacrule-add-user    sntb-operators-ops --groups=sntb-operators
  ipa hbacrule-add-host    sntb-operators-ops --hostgroups=operations-hosts
  ipa hbacrule-add-service sntb-operators-ops --hbacsvcs=sshd
fi
# The cutover: nothing implicit remains once allow_all is off.
ipa hbacrule-disable allow_all || true

# --- sudo -------------------------------------------------------------------
if ! have sudorule sntb-admins-sudo-all; then
  ipa sudorule-add sntb-admins-sudo-all \
    --desc="Admins: all commands everywhere (password required)" \
    --hostcat=all --cmdcat=all --runasusercat=all --runasgroupcat=all
  ipa sudorule-add-user sntb-admins-sudo-all --groups=sntb-admins
fi

# --- summary ----------------------------------------------------------------
echo
echo "=== HBAC rules ===";  ipa hbacrule-find --sizelimit 10 | grep -E "Rule name|Enabled"
echo "=== Sudo rules ===";  ipa sudorule-find --sizelimit 10 | grep -E "Rule name|Enabled"
if [ "${#CREATED_PW[@]}" -gt 0 ]; then
  echo
  echo "=== Initial passwords (IPA forces a change at first login) ==="
  for k in "${!CREATED_PW[@]}"; do echo "  $k: ${CREATED_PW[$k]}"; done
fi
