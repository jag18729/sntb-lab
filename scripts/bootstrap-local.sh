#!/usr/bin/env bash
# One-shot phase-1 bring-up on the workstation. Idempotent.
set -euo pipefail
cd "$(dirname "$0")/.."

missing=()
for t in docker k3d kubectl kustomize; do
  command -v "$t" >/dev/null 2>&1 || missing+=("$t")
done
if [[ ${#missing[@]} -gt 0 ]]; then
  echo "Missing tools: ${missing[*]}"
  echo "  brew install k3d kubernetes-cli kustomize"
  echo "  docker engine: brew install --cask orbstack   (or Docker Desktop)"
  exit 1
fi
docker info >/dev/null 2>&1 || { echo "Docker engine not running — start OrbStack/Docker Desktop."; exit 1; }

if ! k3d cluster list | grep -q '^sntb-local'; then
  make up
else
  echo "Cluster sntb-local already exists — skipping create."
fi

make deploy

echo
echo "Deployed. dc1 installs in ~10 min, then dc2 joins (~10 more)."
echo "  make logs-dc1     # watch the install"
echo "  make status"
echo "  make kinit-test   # when both pods are Ready"
echo "  WebUI: https://localhost:4443  (password: make show-password)"
