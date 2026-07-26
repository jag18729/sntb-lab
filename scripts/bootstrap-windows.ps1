<#
.SYNOPSIS
  One-shot dev-tier bring-up on the Windows THinkStation. Idempotent.
  The Windows analogue of scripts/bootstrap-local.sh: replicates `make up` +
  `make deploy` with direct kustomize/kubectl so no `make` is required.

.DESCRIPTION
  Engine is Rancher Desktop in dockerd (moby) mode; k3d runs on its Docker socket,
  matching the macOS dev tier (same clusters/local/k3d-config.yaml + overlays/local).
  Prefer running the repo's bash/Makefile flow inside WSL2 where you can — this script
  is for Windows hosts without WSL `make` set up. See docs/runbooks/testing-windows.md.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')   # repo root

$ctx     = 'k3d-sntb-local'
$cluster = 'sntb-local'
$ns      = 'identity'
$secret  = 'freeipa-passwords'
$overlay = 'identity/freeipa/overlays/local'

# --- 1. Tool check ---
$missing = @()
foreach ($t in 'docker','k3d','kubectl','kustomize') {
  if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { $missing += $t }
}
if ($missing.Count -gt 0) {
  Write-Host "Missing tools: $($missing -join ', ')"
  Write-Host '  Install Rancher Desktop (dockerd/moby mode) for the Docker engine,'
  Write-Host '  then k3d, kubectl, kustomize (e.g. via winget/scoop or inside WSL2).'
  exit 1
}
docker info *> $null
if ($LASTEXITCODE -ne 0) {
  Write-Host 'Docker engine not running. Start Rancher Desktop (dockerd mode).'; exit 1
}

# --- 2. Cluster (make up) ---
if (((k3d cluster list) -join "`n") -match "(?m)^$cluster\b") {
  Write-Host "Cluster $cluster already exists. Skipping create."
} else {
  k3d cluster create --config clusters/local/k3d-config.yaml
  kubectl --context $ctx apply -f clusters/local/coredns-custom.yaml
  kubectl --context $ctx -n kube-system rollout restart deployment coredns
}

# --- 3. Deploy (make deploy) ---
kubectl --context $ctx get ns $ns *> $null 2>&1
if ($LASTEXITCODE -ne 0) { kubectl --context $ctx create ns $ns }

kubectl --context $ctx -n $ns get secret $secret *> $null 2>&1
if ($LASTEXITCODE -ne 0) {
  $bytes = New-Object 'System.Byte[]' 18
  [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
  $pw = [Convert]::ToBase64String($bytes)
  kubectl --context $ctx -n $ns create secret generic $secret --from-literal=password="$pw"
  Write-Host '>> Generated admin/DM password. Retrieve later with:'
  Write-Host "     kubectl --context $ctx -n $ns get secret $secret -o jsonpath='{.data.password}' | base64 -d"
}

kustomize build $overlay | kubectl --context $ctx apply -f -

# --- 4. Next steps ---
Write-Host ''
Write-Host 'Deployed. dc1 installs in ~10 min, then dc2 joins (~10 more).'
Write-Host "  kubectl --context $ctx -n $ns logs -f freeipa-dc1-0     # watch the install"
Write-Host "  kubectl --context $ctx -n $ns get pods,pvc,svc -o wide  # status"
Write-Host "  kubectl --context $ctx -n $ns exec -it freeipa-dc1-0 -- bash -c 'echo `$PASSWORD | kinit admin && klist && ipa server-find'"
Write-Host '  WebUI: https://localhost:4443'
