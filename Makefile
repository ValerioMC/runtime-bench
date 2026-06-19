PROFILE    := runtime-bench
NAMESPACE  := runtime-bench
KUBECTL    := kubectl -n $(NAMESPACE)
PID_FILE   := .forward.pids

# Service URLs (reachable after `make port-forward`)
JAVA_URL    := http://localhost:8081
PYTHON_URL  := http://localhost:8082
NODE_URL    := http://localhost:8083
RUST_URL    := http://localhost:8084

.DEFAULT_GOAL := help

.PHONY: help up down start stop build deploy port-forward stop-forward seed stress status \
        logs-java logs-python logs-node logs-rust k9s _wait-infra _wait-apps

# ---------------------------------------------------------------
# Public targets
# ---------------------------------------------------------------

help:
	@echo ""
	@echo "runtime-bench"
	@echo ""
	@echo "  make up           full setup: minikube + infra + build + deploy + port-forward"
	@echo "  make down         delete minikube profile (destroys all data)"
	@echo "  make start        start existing cluster + port-forwards"
	@echo "  make stop         pause cluster, kill port-forwards (preserves data)"
	@echo ""
	@echo "  make build        rebuild all 4 container images inside minikube"
	@echo "  make deploy       re-apply k8s manifests (no image rebuild)"
	@echo "  make port-forward start background port-forwards"
	@echo "  make stop-forward kill background port-forwards"
	@echo "  make seed         send 500 POST /api/orders to each service (one-shot)"
	@echo "  make stress       sustained load for 120s — use DURATION=300 to extend"
	@echo "  make status       show pod and service status"
	@echo ""
	@echo "  make logs-java    tail java-service logs"
	@echo "  make logs-python  tail python-service logs"
	@echo "  make logs-node    tail node-service logs"
	@echo "  make logs-rust    tail rust-service logs"
	@echo "  make k9s          open k9s on the runtime-bench cluster"
	@echo ""

# Full one-shot setup
up:
	@echo "==> Starting minikube (profile: $(PROFILE))"
	minikube start \
	  --profile $(PROFILE) \
	  --driver docker \
	  --cpus 4 \
	  --memory 8192 \
	  --disk-size 40g \
	  --kubernetes-version v1.31.0 || true
	minikube addons enable metrics-server --profile $(PROFILE)
	kubectl config use-context $(PROFILE)

	@echo "==> Applying namespace"
	kubectl apply -f k8s/namespace.yaml

	@echo "==> Deploying infrastructure (postgres, prometheus, grafana)"
	$(KUBECTL) apply -f k8s/postgres/
	$(KUBECTL) apply -f k8s/prometheus/
	$(KUBECTL) apply -f k8s/grafana/
	@$(MAKE) _wait-infra

	@echo "==> Building container images inside minikube"
	@$(MAKE) build

	@echo "==> Deploying application services"
	$(KUBECTL) apply -f k8s/java-service/
	$(KUBECTL) apply -f k8s/python-service/
	$(KUBECTL) apply -f k8s/node-service/
	$(KUBECTL) apply -f k8s/rust-service/
	@$(MAKE) _wait-apps

	@$(MAKE) port-forward

	@echo ""
	@echo "==> Done. Services available at:"
	@echo "    java-service    $(JAVA_URL)/health"
	@echo "    python-service  $(PYTHON_URL)/health"
	@echo "    node-service    $(NODE_URL)/health"
	@echo "    rust-service    $(RUST_URL)/health"
	@echo "    Prometheus      http://localhost:9090"
	@echo "    Grafana         http://localhost:3000  (admin/admin)"
	@echo ""
	@echo "    Run 'make seed' to send 500 orders to each service"
	@echo "    Run 'make stress' for sustained load (2 min default)"
	@echo ""

start:
	minikube start --profile $(PROFILE)
	kubectl config use-context $(PROFILE)
	@$(MAKE) port-forward

stop: stop-forward
	minikube stop --profile $(PROFILE)

# Tear down everything
down: stop-forward
	minikube delete --profile $(PROFILE)
	@rm -f $(PID_FILE)

# ---------------------------------------------------------------
# Build & deploy helpers
# ---------------------------------------------------------------

build:
	@echo "==> Building java-service"
	eval $$(minikube docker-env --profile $(PROFILE)) && \
	docker build -t java-service:latest apps/java-service/

	@echo "==> Building python-service"
	eval $$(minikube docker-env --profile $(PROFILE)) && \
	docker build -t python-service:latest apps/python-service/

	@echo "==> Building node-service"
	eval $$(minikube docker-env --profile $(PROFILE)) && \
	docker build -t node-service:latest apps/node-service/

	@echo "==> Building rust-service"
	eval $$(minikube docker-env --profile $(PROFILE)) && \
	docker build -t rust-service:latest apps/rust-service/

deploy:
	$(KUBECTL) apply -f k8s/java-service/
	$(KUBECTL) apply -f k8s/python-service/
	$(KUBECTL) apply -f k8s/node-service/
	$(KUBECTL) apply -f k8s/rust-service/
	$(KUBECTL) rollout restart deployment/java-service
	$(KUBECTL) rollout restart deployment/python-service
	$(KUBECTL) rollout restart deployment/node-service
	$(KUBECTL) rollout restart deployment/rust-service

# ---------------------------------------------------------------
# Port-forward management
# ---------------------------------------------------------------

port-forward: stop-forward
	@echo "==> Starting port-forwards (background)"
	@kubectl port-forward svc/java-service   8081:8081 -n $(NAMESPACE) > /dev/null 2>&1 & echo $$! >> $(PID_FILE)
	@kubectl port-forward svc/python-service 8082:8082 -n $(NAMESPACE) > /dev/null 2>&1 & echo $$! >> $(PID_FILE)
	@kubectl port-forward svc/node-service   8083:8083 -n $(NAMESPACE) > /dev/null 2>&1 & echo $$! >> $(PID_FILE)
	@kubectl port-forward svc/rust-service   8084:8084 -n $(NAMESPACE) > /dev/null 2>&1 & echo $$! >> $(PID_FILE)
	@kubectl port-forward svc/postgres       5432:5432 -n $(NAMESPACE) > /dev/null 2>&1 & echo $$! >> $(PID_FILE)
	@kubectl port-forward svc/prometheus     9090:9090 -n $(NAMESPACE) > /dev/null 2>&1 & echo $$! >> $(PID_FILE)
	@kubectl port-forward svc/grafana        3000:3000 -n $(NAMESPACE) > /dev/null 2>&1 & echo $$! >> $(PID_FILE)
	@sleep 1
	@echo ""
	@echo "  Services"
	@echo "  --------"
	@echo "  java-service    http://localhost:8081"
	@echo "  python-service  http://localhost:8082"
	@echo "  node-service    http://localhost:8083"
	@echo "  rust-service    http://localhost:8084"
	@echo ""
	@echo "  Observability"
	@echo "  -------------"
	@echo "  Prometheus      http://localhost:9090"
	@echo "  Grafana         http://localhost:3000"
	@echo "                  user: admin   password: admin"
	@echo ""
	@echo "  Database"
	@echo "  --------"
	@echo "  PostgreSQL      localhost:5432"
	@echo "                  user: bench   password: bench   db: bench"
	@echo ""

stop-forward:
	@if [ -f $(PID_FILE) ]; then \
	  echo "==> Stopping port-forwards"; \
	  xargs kill 2>/dev/null < $(PID_FILE) || true; \
	  rm -f $(PID_FILE); \
	fi

# ---------------------------------------------------------------
# Load generation
# ---------------------------------------------------------------

seed:
	@bash scripts/seed.sh

stress:
	@bash scripts/stress.sh

# ---------------------------------------------------------------
# Observability
# ---------------------------------------------------------------

status:
	@echo "--- Pods ---"
	$(KUBECTL) get pods
	@echo ""
	@echo "--- Services ---"
	$(KUBECTL) get svc

logs-java:
	$(KUBECTL) logs -f deployment/java-service

logs-python:
	$(KUBECTL) logs -f deployment/python-service

logs-node:
	$(KUBECTL) logs -f deployment/node-service

logs-rust:
	$(KUBECTL) logs -f deployment/rust-service

k9s:
	k9s --context $(PROFILE) --namespace $(NAMESPACE)

# ---------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------

_wait-infra:
	@echo "==> Waiting for infrastructure pods"
	$(KUBECTL) rollout status deployment/postgres   --timeout=120s
	$(KUBECTL) rollout status deployment/prometheus --timeout=120s
	$(KUBECTL) rollout status deployment/grafana    --timeout=120s

_wait-apps:
	@echo "==> Waiting for application pods"
	$(KUBECTL) rollout status deployment/java-service   --timeout=180s
	$(KUBECTL) rollout status deployment/python-service --timeout=180s
	$(KUBECTL) rollout status deployment/node-service   --timeout=180s
	$(KUBECTL) rollout status deployment/rust-service   --timeout=180s
