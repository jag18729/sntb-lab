# SNTB local (phase 1) workflow. See docs/MASTER_PLAN.md.

CLUSTER      := sntb-local
NAMESPACE    := identity
OVERLAY      := identity/freeipa/overlays/local
SECRET_NAME  := freeipa-passwords

.PHONY: tools up deploy status logs-dc1 logs-dc2 shell-dc1 kinit-test down nuke

## brew-install the local toolchain (docker engine NOT included — use OrbStack or Docker Desktop)
tools:
	brew install k3d kubernetes-cli kustomize
	@command -v docker >/dev/null || echo ">> No docker engine found. Install OrbStack (brew install --cask orbstack) or Docker Desktop, then start it."

## create the k3d cluster and apply cluster-level config (CoreDNS overrides)
up:
	k3d cluster create --config clusters/local/k3d-config.yaml
	kubectl apply -f clusters/local/coredns-custom.yaml
	kubectl -n kube-system rollout restart deployment coredns

## create namespace + admin secret (once), then deploy the FreeIPA overlay
deploy:
	kubectl get ns $(NAMESPACE) >/dev/null 2>&1 || kubectl create ns $(NAMESPACE)
	@kubectl -n $(NAMESPACE) get secret $(SECRET_NAME) >/dev/null 2>&1 || { \
		PW=$$(openssl rand -base64 18); \
		kubectl -n $(NAMESPACE) create secret generic $(SECRET_NAME) --from-literal=password="$$PW"; \
		echo ">> Generated admin/DM password (also: make show-password)"; }
	kustomize build $(OVERLAY) | kubectl apply -f -

show-password:
	@kubectl -n $(NAMESPACE) get secret $(SECRET_NAME) -o jsonpath='{.data.password}' | base64 -d; echo

status:
	kubectl -n $(NAMESPACE) get pods,pvc,svc -o wide

logs-dc1:
	kubectl -n $(NAMESPACE) logs -f freeipa-dc1-0

logs-dc2:
	kubectl -n $(NAMESPACE) logs -f freeipa-dc2-0

shell-dc1:
	kubectl -n $(NAMESPACE) exec -it freeipa-dc1-0 -- /bin/bash

## quick smoke test: kinit as admin inside dc1
kinit-test:
	kubectl -n $(NAMESPACE) exec -it freeipa-dc1-0 -- \
		/bin/bash -c 'echo "$$PASSWORD" | kinit admin && klist && ipa server-find'

down:
	k3d cluster stop $(CLUSTER)

## destroy the cluster AND all FreeIPA data
nuke:
	k3d cluster delete $(CLUSTER)
