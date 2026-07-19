# SNTB local (phase 1) workflow. See docs/MASTER_PLAN.md.

CLUSTER      := sntb-local
# Pin every kubectl call to the k3d cluster: OrbStack's built-in k8s registers its
# own context and can steal the default. Bit us on 2026-07-09, see WORKLOG.
KUBECTL      := kubectl --context k3d-$(CLUSTER)
NAMESPACE    := identity
OVERLAY      := identity/freeipa/overlays/local
SECRET_NAME  := freeipa-passwords

.PHONY: tools up deploy redeploy status logs-dc1 logs-dc2 shell-dc1 kinit-test down nuke

## brew-install the local toolchain (docker engine not included, use OrbStack or Docker Desktop)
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

# ---- rke2-local staging tier (OrbStack VM; see clusters/rke2-local/README.md) ----
KUBECTL_RKE2 := kubectl --context rke2-local
OVERLAY_RKE2 := identity/freeipa/overlays/rke2-local

.PHONY: rke2-deploy rke2-redeploy rke2-status rke2-logs-dc1 rke2-logs-dc2 rke2-kinit-test

rke2-deploy:
	$(KUBECTL_RKE2) get ns $(NAMESPACE) >/dev/null 2>&1 || $(KUBECTL_RKE2) create ns $(NAMESPACE)
	@$(KUBECTL_RKE2) -n $(NAMESPACE) get secret $(SECRET_NAME) >/dev/null 2>&1 || { \
		PW=$$(openssl rand -base64 18); \
		$(KUBECTL_RKE2) -n $(NAMESPACE) create secret generic $(SECRET_NAME) --from-literal=password="$$PW"; \
		echo ">> Generated admin/DM password"; }
	kustomize build $(OVERLAY_RKE2) | $(KUBECTL_RKE2) apply -f -

rke2-redeploy:
	$(KUBECTL_RKE2) -n $(NAMESPACE) delete sts freeipa-dc1 freeipa-dc2 --ignore-not-found
	$(KUBECTL_RKE2) -n $(NAMESPACE) delete pvc data-freeipa-dc1-0 data-freeipa-dc2-0 --ignore-not-found
	kustomize build $(OVERLAY_RKE2) | $(KUBECTL_RKE2) apply -f -

rke2-status:
	$(KUBECTL_RKE2) -n $(NAMESPACE) get pods,pvc,svc -o wide

rke2-logs-dc1:
	$(KUBECTL_RKE2) -n $(NAMESPACE) logs -f freeipa-dc1-0

rke2-logs-dc2:
	$(KUBECTL_RKE2) -n $(NAMESPACE) logs -f freeipa-dc2-0

rke2-kinit-test:
	$(KUBECTL_RKE2) -n $(NAMESPACE) exec -it freeipa-dc1-0 -- \
		/bin/bash -c 'echo "$$PASSWORD" | kinit admin && klist && ipa server-find'

# ---- homelab tier (pi2 K3s, phase 4; see clusters/homelab/README.md) ----
# Context sntb-homelab = pi2's K3s API at https://192.168.50.52:6749
# (Tailscale fallback: 100.64.0.10, not in the API cert SANs, use LAN IP).
KUBECTL_HL := kubectl --context sntb-homelab
OVERLAY_HL := identity/freeipa/overlays/homelab

.PHONY: hl-deploy hl-redeploy hl-status hl-logs-dc1 hl-shell-dc1 hl-kinit-test

hl-deploy:
	$(KUBECTL_HL) get ns $(NAMESPACE) >/dev/null 2>&1 || $(KUBECTL_HL) create ns $(NAMESPACE)
	@$(KUBECTL_HL) -n $(NAMESPACE) get secret $(SECRET_NAME) >/dev/null 2>&1 || { \
		PW=$$(openssl rand -base64 18); \
		$(KUBECTL_HL) -n $(NAMESPACE) create secret generic $(SECRET_NAME) --from-literal=password="$$PW"; \
		echo ">> Generated admin/DM password (make hl-show-password)"; }
	kustomize build $(OVERLAY_HL) | $(KUBECTL_HL) apply -f -

hl-redeploy:
	$(KUBECTL_HL) -n $(NAMESPACE) delete sts freeipa-dc1 freeipa-dc2 --ignore-not-found
	$(KUBECTL_HL) -n $(NAMESPACE) delete pvc data-freeipa-dc1-0 data-freeipa-dc2-0 --ignore-not-found
	kustomize build $(OVERLAY_HL) | $(KUBECTL_HL) apply -f -

hl-show-password:
	@$(KUBECTL_HL) -n $(NAMESPACE) get secret $(SECRET_NAME) -o jsonpath='{.data.password}' | base64 -d; echo

hl-status:
	$(KUBECTL_HL) -n $(NAMESPACE) get pods,pvc,svc -o wide

hl-logs-dc1:
	$(KUBECTL_HL) -n $(NAMESPACE) logs -f freeipa-dc1-0

hl-shell-dc1:
	$(KUBECTL_HL) -n $(NAMESPACE) exec -it freeipa-dc1-0 -- /bin/bash

hl-kinit-test:
	$(KUBECTL_HL) -n $(NAMESPACE) exec -it freeipa-dc1-0 -- \
		/bin/bash -c 'echo "$$PASSWORD" | kinit admin && klist && ipa server-find'

# ---- messaging (Artemis on pi2 K3s; see docs/architecture/messaging.md, ADR-0007) ----
MS_NAMESPACE := messaging
MS_OVERLAY   := messaging/artemis/overlays/homelab

.PHONY: ms-deploy ms-status ms-logs ms-shell ms-validate

## Secret "artemis-admin" is created out-of-band (see messaging/artemis/base/kustomization.yaml), not generated here
ms-deploy:
	@$(KUBECTL_HL) -n $(MS_NAMESPACE) get secret artemis-admin >/dev/null 2>&1 || { \
		echo ">> Secret artemis-admin not found. Create it first:"; \
		echo "     kubectl --context sntb-homelab -n $(MS_NAMESPACE) create secret generic artemis-admin \\"; \
		echo "       --from-literal=user=artemis --from-literal=password=<your-password>"; \
		exit 1; }
	kustomize build $(MS_OVERLAY) | $(KUBECTL_HL) apply -f -

ms-status:
	$(KUBECTL_HL) -n $(MS_NAMESPACE) get pods,pvc,svc -o wide

ms-logs:
	$(KUBECTL_HL) -n $(MS_NAMESPACE) logs -f artemis-0

ms-shell:
	$(KUBECTL_HL) -n $(MS_NAMESPACE) exec -it artemis-0 -- /bin/bash

## Smoke test: ports reachable + PVC survives a pod reschedule. Needs the
## artemis CLI locally (default ~/artemis/apache-artemis-2.55.0, override
## with ARTEMIS_HOME).
ms-validate:
	messaging/artemis/scripts/validate.sh

# ---- network lab (containerlab + Nokia SR Linux, ThinkStation; see ADR-0006) ----
NETLAB_TOPO := network/topologies/srl-basic.clab.yml

.PHONY: netlab-deploy netlab-destroy netlab-status netlab-telemetry

netlab-deploy:
	sudo containerlab deploy -t $(NETLAB_TOPO)

netlab-destroy:
	sudo containerlab destroy -t $(NETLAB_TOPO)

netlab-status:
	sudo containerlab inspect -t $(NETLAB_TOPO)

## stream SR Linux ethernet-1/1 telemetry into Artemis MQTT (topology must be up; Ctrl+C to stop)
netlab-telemetry:
	NETLAB_TOPO=$(NETLAB_TOPO) network/scripts/telemetry-bridge.sh

# ---- ddi (SpatiumDDI shadow DNS/DHCP/IPAM, ThinkStation compose; see ddi/README.md, ADR-0009) ----
# sudo matches the netlab pattern: the user is not in the docker group.
DDI_DIR     := ddi/compose
DDI_COMPOSE := sudo docker compose --project-directory $(DDI_DIR) --profile dns --profile dhcp

.PHONY: ddi-up ddi-down ddi-status ddi-logs

## Real secrets live in the untracked ddi/compose/.env (created from .env.example, see ddi/README.md)
ddi-up:
	@test -f $(DDI_DIR)/.env || { \
		echo ">> $(DDI_DIR)/.env not found. Create it first:"; \
		echo "     cp $(DDI_DIR)/.env.example $(DDI_DIR)/.env"; \
		echo "   then replace every REPLACE_ME value per the comments in the file."; \
		exit 1; }
	$(DDI_COMPOSE) up -d

ddi-down:
	$(DDI_COMPOSE) down

ddi-status:
	$(DDI_COMPOSE) ps -a

ddi-logs:
	$(DDI_COMPOSE) logs -f
