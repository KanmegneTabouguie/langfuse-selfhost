# langfuse-selfhost — portable Langfuse self-host (make <target>). Detail: ./README.md
COMPOSE         := docker compose
NET             := shared-infra-net

# On the current box, Langfuse reuses the shared Postgres + R2 and joins shared-infra-net.
BOX_COMPOSE     := $(COMPOSE) -f docker-compose.yml
# Bare substrate: bundle Postgres + MinIO + a self-created local network.
BUNDLED_COMPOSE := $(COMPOSE) -f docker-compose.yml -f docker-compose.bundled.yml

# SOPS + age — secrets encrypted at rest. Private identity: ~/.config/sops/age/keys.txt
AGE_KEY  := $(HOME)/.config/sops/age/keys.txt
SOPS     := SOPS_AGE_KEY_FILE=$(AGE_KEY) sops --input-type dotenv --output-type dotenv

.DEFAULT_GOAL := help
.PHONY: help up up-bundled down logs ps config pull \
        secrets-decrypt secrets-encrypt secrets-edit \
        prod-secrets-decrypt prod-secrets-encrypt prod-secrets-edit

help: ## List targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'

# --- run (current box: reuses shared PG + R2, joins shared-infra-net) ---------
up: ## Start Langfuse on the box (external shared PG + R2). Requires shared-infra-net to exist.
	@docker network inspect $(NET) >/dev/null 2>&1 || { echo "❌ $(NET) absent — démarre shared-infra d'abord (make -C ../shared-infra net)"; exit 1; }
	@test -f .env || { echo "❌ .env manquant — make prod-secrets-decrypt (box) ou cp .env.example .env"; exit 1; }
	$(BOX_COMPOSE) up -d
	@echo "✅ Langfuse up — web reachable on shared-infra-net as langfuse-web:3000 (expose via the box edge: deploy/box/)"

up-bundled: ## Start Langfuse SELF-CONTAINED (bundled Postgres + MinIO, local network) — bare substrate
	@test -f .env || { echo "❌ .env manquant — cp .env.example .env puis remplis-le"; exit 1; }
	$(BUNDLED_COMPOSE) up -d
	@echo "✅ Langfuse (bundled) up — MinIO console :9091 · web :3000 (wire your own reverse proxy)"

down: ## Stop Langfuse (keep volumes/data)
	$(BUNDLED_COMPOSE) down

logs: ## Follow logs
	$(BOX_COMPOSE) logs -f

ps: ## Container status
	$(BOX_COMPOSE) ps

config: ## Render + validate the merged compose (box variant)
	$(BOX_COMPOSE) config >/dev/null && echo "✅ box compose valid"

pull: ## Pull pinned images
	$(BOX_COMPOSE) pull

# --- Secrets (SOPS + age) — same conventions as shared-infra ------------------
secrets-decrypt: ## Decrypt .env.sops -> .env (if .env absent)
	@if [ -f .env.sops ] && [ ! -f .env ]; then \
	  test -f $(AGE_KEY) || { echo "❌ age key absent ($(AGE_KEY))"; exit 1; }; \
	  $(SOPS) --decrypt .env.sops > .env && echo "🔓 .env decrypted"; \
	elif [ -f .env.sops ] && [ -f .env ]; then echo "ℹ️  .env already present — not overwritten"; fi

secrets-encrypt: ## Encrypt .env -> .env.sops (committable)
	@test -f .env || { echo "❌ .env absent"; exit 1; }
	@test -f $(AGE_KEY) || { echo "❌ age key absent"; exit 1; }
	$(SOPS) --encrypt .env > .env.sops && echo "🔒 .env.sops updated — git add .env.sops"

secrets-edit: ## Edit .env.sops in place (decrypt, $$EDITOR, re-encrypt on save)
	@test -f $(AGE_KEY) || { echo "❌ age key absent"; exit 1; }
	SOPS_AGE_KEY_FILE=$(AGE_KEY) sops .env.sops

# --- PROD secrets (run ON THE BOX) --------------------------------------------
prod-secrets-decrypt: ## Decrypt .env.prod.sops -> .env (box only; never overwrites an existing .env)
	@test -f .env.prod.sops || { echo "❌ .env.prod.sops absent"; exit 1; }
	@if [ -f .env ]; then echo "ℹ️  .env already present — not overwritten (shred first if rotating)"; \
	else test -f $(AGE_KEY) || { echo "❌ age key absent"; exit 1; }; \
	  $(SOPS) --decrypt .env.prod.sops > .env && echo "🔓 .env (PROD) decrypted"; fi

prod-secrets-encrypt: ## Encrypt .env (prod) -> .env.prod.sops (committable)
	@test -f .env || { echo "❌ .env absent"; exit 1; }
	@test -f $(AGE_KEY) || { echo "❌ age key absent"; exit 1; }
	$(SOPS) --encrypt .env > .env.prod.sops && echo "🔒 .env.prod.sops updated"

prod-secrets-edit: ## Edit .env.prod.sops in place
	@test -f $(AGE_KEY) || { echo "❌ age key absent"; exit 1; }
	SOPS_AGE_KEY_FILE=$(AGE_KEY) sops .env.prod.sops
