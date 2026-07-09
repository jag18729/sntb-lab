# SNTB local (phase 1) workflow. See docs/MASTER_PLAN.md.

CLUSTER      := sntb-local
# Pin every kubectl call to the k3d cluster: OrbStack's built-in k8s registers its
# own context and can steal the default (bit us on 2026-07-09 — see WORKLOG).
KUBECTL      := kubectl --context k3d-$(CLUSTER)
NAMESPACE    := identity
OVERLAY      := identity/freeipa/overlays/local
SECRET_NAME  := freeipa-passwords

.PHONY: tools up deploy redeploy status logs-dc1 logs-dc2 shell-dc1 kinit-test down nuke

## brew-install the local toolchain (docker engine NOT included — use OrbStack or Docker Desktop)
tools:
	brew install k3d kubernetes-cli kustomize
	@command -v docker >/dev/null || echo ">> No docker engine found. Install OrbStack (brew install --cask orbstack) or Docker Desktop, then start it."

## create the k3d cluster and apply cluster-level config (CoreDNS overrides)
up:
	k3d cluster create --config clusters/local/k3d-config.yaml
	$(KUBECTL) apply -f clusters/local/coredns-custom.yaml
	$(KUBECTL) -n kube-system rollout restart deployment coredns

## tear down FreeIPA pods+data and redeploy with current manifests (keeps cluster and secret)
redeploy:
	$(KUBECTL) -n $(NAMESPACE) delete sts freeipa-dc1 freeipa-dc2 --ignore-not-found
	$(KUBECTL) -n $(NAMESPACE) delete pvc data-freeipa-dc1-0 data-freeipa-dc2-0 --ignore-not-found
	kustomize build $(OVERLAY) | $(KUBECTL) apply -f -

## create namespace + admin secret (once), then deploy the FreeIPA overlay
deploy:
	$(KUBECTL) get ns $(NAMESPACE) >/dev/null 2>&1 || $(KUBECTL) create ns $(NAMESPACE)
	@$(KUBECTL) -n $(NAMESPACE) get secret $(SECRET_NAME) >/dev/null 2>&1 || { \
		PW=$$(openssl rand -base64 18); \
		$(KUBECTL) -n $(NAMESPACE) create secret generic $(SECRET_NAME) --from-literal=password="$$PW"; \
		echo ">> Generated admin/DM password (also: make show-password)"; }
	kustomize build $(OVERLAY) | $(KUBECTL) apply -f -

show-password:
	@$(KUBECTL) -n $(NAMESPACE) get secret $(SECRET_NAME) -o jsonpath='{.data.password}' | base64 -d; echo

status:
	$(KUBECTL) -n $(NAMESPACE) get pods,pvc,svc -o wide

logs-dc1:
	$(KUBECTL) -n $(NAMESPACE) logs -f freeipa-dc1-0

logs-dc2:
	$(KUBECTL) -n $(NAMESPACE) logs -f freeipa-dc2-0

shell-dc1:
	$(KUBECTL) -n $(NAMESPACE) exec -it freeipa-dc1-0 -- /bin/bash

## quick smoke test: kinit as admin inside dc1
kinit-test:
	$(KUBECTL) -n $(NAMESPACE) exec -it freeipa-dc1-0 -- \
		/bin/bash -c 'echo "$$PASSWORD" | kinit admin && klist && ipa server-find'

down:
	k3d cluster stop $(CLUSTER)

## destroy the cluster AND all FreeIPA data
nuke:
	k3d cluster delete $(CLUSTER)
