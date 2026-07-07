# Worklog

## 2026-07-07 — First deploy: cluster up, DCs installed to 95%, one open bug

### Completed

- Phase 0 done: OrbStack (native arm64 engine), k3d v5.9.0, kubectl, kustomize installed.
- Repo created and pushed: https://github.com/jag18729/sntb (private, HTTPS remote w/ gh credentials — SSH key not available in the working environment).
- Cluster `sntb-local` created (k3s v1.35.5), CoreDNS overrides applied, namespace + generated `freeipa-passwords` secret in place (`make show-password`).
- Confirmed `quay.io/freeipa/freeipa-server:rocky-9` pulls and runs natively on arm64; systemd boots fine under k3d with `privileged: true`.

### Bugs found and FIXED (in git)

1. **ConfigMap in wrong namespace** — the base's `namespace:` transform doesn't
   apply to overlay-generated ConfigMaps; `freeipa-config` landed in `default`
   → `CreateContainerConfigError`. Fix: `namespace: identity` in each overlay.
2. **`/dev/shm` too small** — k8s defaults pods to 64Mi; 389-DS needs ~550Mi
   for BDB region files (`bdb_no_diskspace`, dirsrv won't start). Fix: 1Gi
   memory-backed emptyDir at `/dev/shm` in both StatefulSets.
3. **Replica install race** — dc2's init gate checked dc1's LDAP (389), which
   answers minutes before `ipa-server-install` finishes, so `ipa-replica-install`
   ran against a half-built master and failed. Fix: gate on 443+88+53 (+30s
   settle); readiness/startup probes moved 389→443 for the same reason.
   **Note: fixed in manifests but not yet applied to the live cluster** —
   applying would have restarted dc1 mid-install.

### OPEN BUG — resume here

dc1's `ipa-server-install` now gets through everything (dirsrv, KDC, custodia,
CA, SIDs) and fails at the **final stage**, "Configuring client side components"
(`ipa-client-install` running against itself):

```
KerberosError: No valid Negotiate header in server response
```

- Raised from the XML-RPC schema fetch (`client.forward('schema')` →
  `rpc.py _auth_complete`) — full trace in `/data/var/log/ipaclient-install.log`
  on dc1's PVC.
- dc2's earlier replica failure ended in the same client-install step, so this
  is likely one root cause, not two bugs.

**Next debugging steps (planned, not yet run):**

1. `kubectl -n identity exec freeipa-dc1-0 -- tail -25 /var/log/httpd/error_log`
   — the server-side GSSAPI failure reason lives here.
2. Check `systemctl is-active gssproxy`, container clock (`date`), and
   `klist -kt /var/lib/ipa/gssproxy/http.keytab` on dc1.
3. Hypotheses, in order: gssproxy/httpd GSSAPI issue inside the container;
   name/IP mismatch (in-pod `dc1.ipa.sntb.lab` resolves to the Service
   ClusterIP via CoreDNS rewrite, while httpd sees the pod IP — may need
   `IPA_SERVER_IP` env or an /etc/hosts self-entry via `hostAliases`);
   clock skew (unlikely — OrbStack syncs from macOS).
4. Whatever the fix is, it goes into the base manifests + this log.

### Recovery procedure for next session

Both PVCs hold failed partial installs — start clean with the fixed manifests:

```sh
kubectl -n identity delete sts freeipa-dc1 freeipa-dc2
kubectl -n identity delete pvc data-freeipa-dc1-0 data-freeipa-dc2-0
kustomize build identity/freeipa/overlays/local | kubectl apply -f -
make logs-dc1   # ~15 min to the client-components stage — watch what happens there
```

(Cluster and secret survive; `make nuke` only if the cluster itself misbehaves.)
