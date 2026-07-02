#!/usr/bin/env bash
#
# Nexusyn Enterprise (self-hosted) — instalador one-shot.
#
# Sobe a stack completa (engine com trava de licença + console + Postgres/Redis/
# Meili) com secure-by-default: segredos aleatórios fortes, tudo em 127.0.0.1,
# APP_DEBUG=false. Idempotente no essencial (não regenera .env já existente).
#
# As imagens (engine + console) são PRÉ-BUILDADAS pela RedFoxCode e publicadas em
# um registry PRIVADO (GHCR) — este instalador faz APENAS `docker compose pull`,
# nunca builda a partir de código-fonte. Você recebe, junto da licença, uma
# credencial de distribuição (GHCR_USERNAME / GHCR_TOKEN) com escopo SOMENTE
# `read:packages` — ela NUNCA dá acesso ao código-fonte do produto (nem ao mono
# repo, nem via API), só baixa as imagens já buildadas. É uma credencial de
# distribuição (não é pessoal do cliente) — não compartilhe fora da sua equipe.
#
# Uso:
#   ./install.sh                      # interativo (produção — cookie seguro)
#   ./install.sh --local              # dev local sem TLS (docker-compose.local.yml,
#                                      # cookie de sessão INSEGURO — nunca use em prod)
#   NEXUSYN_LICENSE_KEY=NXE-... EDITION=enterprise2 ADMIN_EMAIL=a@b.com \
#     ADMIN_PASSWORD=... GHCR_USERNAME=... GHCR_TOKEN=... ./install.sh # não-interativo
#
set -euo pipefail
cd "$(dirname "$0")"

COMPOSE_FILE="docker-compose.enterprise.yml"
LOCAL_COMPOSE_FILE="docker-compose.local.yml"
ENV_FILE=".env"
CONSOLE_ENV="console.env"

c_ok(){ printf '\033[32m✓\033[0m %s\n' "$*"; }
c_info(){ printf '\033[36m→\033[0m %s\n' "$*"; }
c_warn(){ printf '\033[33m!\033[0m %s\n' "$*"; }
c_err(){ printf '\033[31m✗ %s\033[0m\n' "$*" >&2; }
die(){ c_err "$*"; exit 1; }

gen(){ openssl rand -base64 "${1:-24}" | tr -d '\n/+=' | cut -c1-"${2:-32}"; }

# FIX 7 (auditoria 2026-07-02): modo de instalação. Default = produção (secure-by-
# default: cookie de sessão sempre seguro). --local é opt-in explícito pra dev sem
# TLS (usa docker-compose.local.yml, que publica o console em :80 sem reverse proxy).
LOCAL_MODE=false
for arg in "$@"; do
  case "$arg" in
    --local) LOCAL_MODE=true ;;
  esac
done

# ── 0. Pré-requisitos ────────────────────────────────────────────────────────
c_info "Verificando pré-requisitos…"
command -v docker >/dev/null || die "docker não encontrado. Instale o Docker."
docker compose version >/dev/null 2>&1 || die "docker compose (v2) não encontrado."
command -v openssl >/dev/null || die "openssl não encontrado."
command -v curl >/dev/null || die "curl não encontrado."
docker info >/dev/null 2>&1 || die "o daemon do Docker não está rodando."
c_ok "Docker, compose, openssl e curl OK."

if [ "$LOCAL_MODE" = true ]; then
  DC=(docker compose -f "$COMPOSE_FILE" -f "$LOCAL_COMPOSE_FILE")
  c_warn "Modo --local: docker-compose.local.yml aplicado (sem TLS, cookie de sessão INSEGURO)."
else
  DC=(docker compose -f "$COMPOSE_FILE")
fi

# ── 1. Entradas ──────────────────────────────────────────────────────────────
LICENSE_KEY="${NEXUSYN_LICENSE_KEY:-}"
EDITION="${EDITION:-}"
ADMIN_EMAIL="${ADMIN_EMAIL:-}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"
CONTROL_PLANE_URL="${NEXUSYN_CONTROL_PLANE_URL:-https://app.nexusyn.ai}"
CONSOLE_URL="${CONSOLE_URL:-http://localhost:8110}"
GHCR_USERNAME="${GHCR_USERNAME:-}"
GHCR_TOKEN="${GHCR_TOKEN:-}"
VERSION="${VERSION:-latest}"

[ -z "$LICENSE_KEY" ] && { read -rp "Chave de licença (NEXUSYN_LICENSE_KEY): " LICENSE_KEY; }
[ -z "$LICENSE_KEY" ] && die "Chave de licença é obrigatória."

[ -z "$GHCR_USERNAME" ] && { read -rp "Usuário do registry (GHCR_USERNAME, veio no e-mail): " GHCR_USERNAME; }
[ -z "$GHCR_USERNAME" ] && die "GHCR_USERNAME é obrigatório (veio no e-mail junto da licença)."
if [ -z "$GHCR_TOKEN" ]; then
  read -rsp "Token do registry (GHCR_TOKEN, veio no e-mail): " GHCR_TOKEN; echo
fi
[ -z "$GHCR_TOKEN" ] && die "GHCR_TOKEN é obrigatório (veio no e-mail junto da licença)."

if [ -z "$EDITION" ]; then
  read -rp "Edição [enterprise1 = sem IA | enterprise2 = com IA] (default enterprise2): " EDITION
  EDITION="${EDITION:-enterprise2}"
fi
case "$EDITION" in enterprise1|enterprise2) : ;; *) die "EDITION inválida: use enterprise1 ou enterprise2." ;; esac

[ -z "$ADMIN_EMAIL" ] && { read -rp "E-mail do admin do console: " ADMIN_EMAIL; }
[ -z "$ADMIN_EMAIL" ] && die "E-mail do admin é obrigatório."
if [ -z "$ADMIN_PASSWORD" ]; then
  read -rsp "Senha do admin do console (min 10): " ADMIN_PASSWORD; echo
fi
[ "${#ADMIN_PASSWORD}" -ge 10 ] || die "Senha do admin muito curta (min 10 caracteres)."

# ── 2. Segredos + .env do engine ─────────────────────────────────────────────
if [ -f "$ENV_FILE" ]; then
  c_warn "$ENV_FILE já existe — mantendo (não regenero segredos)."
  # shellcheck disable=SC1090
  set -a; . "./$ENV_FILE"; set +a
else
  c_info "Gerando segredos fortes e ${ENV_FILE}..."
  ENGINE_DB_PASSWORD="$(gen 24 32)"
  APP_USER_PASSWORD="$(gen 24 32)"
  DB_PASSWORD="$(gen 24 32)"
  REDIS_PASSWORD="$(gen 24 32)"
  MEILI_MASTER_KEY="$(gen 32 40)"
  CONFIG_ENC_KEY="$(openssl rand -base64 32)"
  NEXUS_BOOTSTRAP_SECRET="$(openssl rand -base64 32)"

  # Config de IA por edição: E2 usa a IA RedFoxCode via gateway (ai.nexusyn.ai),
  # autenticado pela própria license key; E1 fica vazio (o cliente traz os modelos).
  if [ "$EDITION" = "enterprise2" ]; then
    AICONF="# Enterprise - Projects: IA RedFoxCode integrada via gateway (auth = license key; white-label).
LLM_PRIMARY=minimax
MINIMAX_BASE_URL=https://ai.nexusyn.ai
MINIMAX_API_KEY=$LICENSE_KEY
MINIMAX_MODEL=nexusyn-chat
EMBED_PROVIDER=jina
JINA_BASE_URL=https://ai.nexusyn.ai
JINA_API_KEY=$LICENSE_KEY
JINA_EMBED_MODEL=nexusyn-embed
RERANKER=jina
JINA_RERANK_MODEL=nexusyn-rerank"
  else
    AICONF="# Enterprise - Privacidade: SEM IA integrada — configure os SEUS modelos (BYO). Exemplos:
#   LLM_PRIMARY=ollama-turbo / OLLAMA_API_KEY=... / OLLAMA_MODEL=...
#   EMBED_PROVIDER=jina / JINA_API_KEY=<sua chave Jina> (ou outro provider de embed)
LLM_PRIMARY="
  fi

  cat > "$ENV_FILE" <<EOF
# GERADO por install.sh — NÃO commitar. Segredos fortes aleatórios.
NEXUSYN_LICENSE_KEY=$LICENSE_KEY
NEXUSYN_CONTROL_PLANE_URL=$CONTROL_PLANE_URL
NEXUSYN_INSTANCE_ID=$(hostname)
VECTOR_INDEX=hnsw
EDITION=$EDITION
# Versão das imagens pré-buildadas (GHCR) — fixada aqui pra `docker compose pull`
# futuro sempre usar a mesma versão até você trocar deliberadamente.
VERSION=$VERSION

ENGINE_DB_PASSWORD=$ENGINE_DB_PASSWORD
APP_USER_PASSWORD=$APP_USER_PASSWORD
DB_PASSWORD=$DB_PASSWORD
REDIS_PASSWORD=$REDIS_PASSWORD
MEILI_MASTER_KEY=$MEILI_MASTER_KEY
CONFIG_ENC_KEY=$CONFIG_ENC_KEY
NEXUS_BOOTSTRAP_SECRET=$NEXUS_BOOTSTRAP_SECRET

$AICONF
EOF
  chmod 600 "$ENV_FILE"
  # shellcheck disable=SC1090
  set -a; . "./$ENV_FILE"; set +a
  c_ok "$ENV_FILE criado (chmod 600)."
fi

# ── 3. Pull das imagens pré-buildadas (nunca builda a partir de código-fonte) ─
c_info "Autenticando no registry de imagens (GHCR)…"
printf '%s' "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USERNAME" --password-stdin \
  || die "Login no GHCR falhou — confira GHCR_USERNAME/GHCR_TOKEN (vieram por e-mail com a licença)."
c_ok "Login no registry OK."

c_info "Baixando imagens (engine enterprise + console), versão ${VERSION}…"
VERSION="$VERSION" "${DC[@]}" pull nexus console

# ── 4. Postgres do engine + migrate (semeia schema + bootstrap token) ────────
c_info "Subindo Postgres do engine…"
"${DC[@]}" up -d nexus-postgres
c_info "Aguardando Postgres do engine ficar saudável…"
for i in $(seq 1 30); do
  "${DC[@]}" exec -T nexus-postgres pg_isready -U nexus -d nexus >/dev/null 2>&1 && break
  sleep 2; [ "$i" = 30 ] && die "Postgres do engine não subiu a tempo."
done
c_ok "Postgres do engine pronto."

c_info "Rodando migrations do engine (semeia bootstrap token)…"
"${DC[@]}" run --rm nexus migrate up

c_info "Subindo engine + worker…"
"${DC[@]}" up -d nexus worker
for i in $(seq 1 30); do
  curl -fsS http://127.0.0.1:8044/health >/dev/null 2>&1 && break
  sleep 2; [ "$i" = 30 ] && die "Engine não respondeu /health a tempo."
done
c_ok "Engine no ar (http://127.0.0.1:8044)."

# ── 5. Token master pro console ──────────────────────────────────────────────
c_info "Emitindo token master para o console…"
TOKEN_OUT="$("${DC[@]}" exec -T nexus nexus admin create-token master "Console self-host" '*' 2>&1 || true)"
MASTER_TOKEN="$(printf '%s' "$TOKEN_OUT" | grep -oE '[0-9]+\|[a-f0-9]{64}' | head -1 || true)"
# FIX 8 (auditoria 2026-07-02): nunca imprimir o token completo no log de erro —
# mascara qualquer sequência hex longa (16+ chars) antes de exibir o diagnóstico.
[ -z "$MASTER_TOKEN" ] && { c_err "Não consegui extrair o token. Saída do comando (mascarada):"; printf '%s\n' "$TOKEN_OUT" | sed -E 's/[a-f0-9]{16,}/[REDACTED]/g'; die "Abortando."; }
c_ok "Token master emitido."

# ── 6. console.env ───────────────────────────────────────────────────────────
# FIX 7 (auditoria 2026-07-02): secure-by-default — cookie de sessão sempre
# seguro, EXCETO em --local (dev, sem TLS, docker-compose.local.yml). Em
# produção real o console fica atrás de um reverse proxy com TLS (ver mensagem
# final), então SECURE_COOKIE=true é correto mesmo com CONSOLE_URL apontando
# pra um host http:// interno.
if [ "$LOCAL_MODE" = true ]; then
  SECURE_COOKIE=false
else
  SECURE_COOKIE=true
  case "$CONSOLE_URL" in
    https://*) : ;;
    *) c_warn "CONSOLE_URL='$CONSOLE_URL' não é https:// mas SECURE_COOKIE=true (modo produção). Garanta TLS no reverse proxy na frente, ou rode com --local para dev sem TLS." ;;
  esac
fi
c_info "Gerando ${CONSOLE_ENV}..."
cat > "$CONSOLE_ENV" <<EOF
APP_NAME=Nexusyn
APP_ENV=production
APP_KEY=base64:$(openssl rand -base64 32)
APP_DEBUG=false
APP_URL=$CONSOLE_URL
APP_LOCALE=pt
APP_FALLBACK_LOCALE=en
BCRYPT_ROUNDS=12
LOG_CHANNEL=stack
LOG_LEVEL=warning

DB_CONNECTION=pgsql
DB_HOST=console-postgres
DB_PORT=5432
DB_DATABASE=nexus_console
DB_USERNAME=nexus_console
DB_PASSWORD=$DB_PASSWORD

SESSION_DRIVER=database
SESSION_SECURE_COOKIE=$SECURE_COOKIE
QUEUE_CONNECTION=database
CACHE_STORE=database

REDIS_CLIENT=phpredis
REDIS_HOST=console-redis
REDIS_PASSWORD=$REDIS_PASSWORD
REDIS_PORT=6379

# SCOUT_DRIVER=database → Meilisearch NÃO é usado (laravel/scout nem está no
# composer.json). Credenciais mantidas aqui só pra funcionar se o operador
# ativar o serviço opt-in (docker compose --profile search up -d) e trocar o
# driver — ver FIX 4 da auditoria 2026-07-02 no docker-compose.enterprise.yml.
SCOUT_DRIVER=database
MEILISEARCH_HOST=http://console-meilisearch:7700
MEILISEARCH_KEY=$MEILI_MASTER_KEY

MAIL_MAILER=log

# Self-host: billing DESLIGADO (licença é a trava, não o Stripe).
BILLING_ENABLED=false

# Engine
NEXUS_API_URL=http://nexus:8044
NEXUS_MASTER_TOKEN=$MASTER_TOKEN
NEXUS_DEFAULT_TENANT_SLUG=default
NEXUS_AUTO_PROVISION=true

# Bootstrap do admin (usado pelo nexus:setup)
SETUP_ADMIN_EMAIL=$ADMIN_EMAIL
SETUP_ADMIN_PASSWORD=$ADMIN_PASSWORD
EOF
chmod 600 "$CONSOLE_ENV"
c_ok "$CONSOLE_ENV criado (chmod 600)."

# ── 7. Console: infra + app + migrate + setup ────────────────────────────────
# FIX 4 (auditoria 2026-07-02): Meilisearch NÃO sobe por padrão — SCOUT_DRIVER=
# database, laravel/scout nem está instalado, então era superfície morta com
# credencial exposta sem propósito. Fica atrás do profile "search" no compose;
# quem quiser ativar roda: docker compose -f $COMPOSE_FILE --profile search up -d console-meilisearch
c_info "Subindo Postgres/Redis do console…"
"${DC[@]}" up -d console-postgres console-redis
for i in $(seq 1 30); do
  "${DC[@]}" exec -T console-postgres pg_isready -U nexus_console -d nexus_console >/dev/null 2>&1 && break
  sleep 2; [ "$i" = 30 ] && die "Postgres do console não subiu a tempo."
done
c_ok "Infra do console pronta."

c_info "Subindo console (app + worker + scheduler)…"
"${DC[@]}" up -d console console-worker console-scheduler
sleep 5

c_info "Migrations do console…"
"${DC[@]}" exec -T console php artisan migrate --force
c_info "Bootstrap do admin + tenant (nexus:setup)…"
# TODO (FIX 8, auditoria 2026-07-02): --password=$ADMIN_PASSWORD fica visível em
# `ps`/logs do container durante a execução do exec. O comando nexus:setup
# (console/app/Console/Commands/SetupCommand.php) só aceita a senha via --password
# ou prompt interativo ($this->secret) — não lê de env var/STDIN hoje. Mudar pra
# var de ambiente (ex. NEXUS_SETUP_ADMIN_PASSWORD) exige alterar o Command (fora
# do escopo desta correção, que não toca em .php). Mitigação parcial: `exec -T`
# roda dentro do container, então o processo do host não vê o argumento — mas
# `docker top`/`ps` DENTRO do container ainda expõe.
"${DC[@]}" exec -T console php artisan nexus:setup \
  --email="$ADMIN_EMAIL" --password="$ADMIN_PASSWORD" --name="Admin" --tenant=default
"${DC[@]}" exec -T console php artisan config:cache >/dev/null 2>&1 || true

# ── 8. Smoke test ────────────────────────────────────────────────────────────
c_info "Smoke test…"
curl -fsS http://127.0.0.1:8044/health >/dev/null && c_ok "engine /health OK"
curl -fsS http://127.0.0.1:8044/ready  >/dev/null && c_ok "engine /ready OK" || c_warn "engine /ready ainda não pronto (pode levar alguns segundos)"
curl -fsS -o /dev/null http://127.0.0.1:8110 && c_ok "console respondendo" || c_warn "console ainda subindo"

cat <<EOF

$(c_ok "Instalação concluída — edição $EDITION")

  Console:  $CONSOLE_URL   (local: http://127.0.0.1:8110)
  Engine:   http://127.0.0.1:8044   (REST + MCP em /v1)
  Login:    $ADMIN_EMAIL
  Versão das imagens: $VERSION (pinada em $ENV_FILE — só muda rodando VERSION=x.y.z ${DC[*]} pull)

Próximos passos:
  • Coloque um reverse proxy (Traefik/Nginx) com TLS na frente das portas 8110/8044.
  • Enterprise - Privacidade (sem IA): edite $ENV_FILE com os SEUS modelos (LLM_PRIMARY + chaves) e rode:
        docker compose -f $COMPOSE_FILE up -d nexus worker
  • A licença é revalidada a cada 12h. Se a assinatura for cancelada, o software
    funciona por mais 30 dias (carência) e depois trava escrita/geração — os dados
    NUNCA são apagados.
  • Meilisearch NÃO sobe por padrão (não usado — SCOUT_DRIVER=database). Pra ativar:
        docker compose -f $COMPOSE_FILE --profile search up -d console-meilisearch
    e trocar SCOUT_DRIVER=meilisearch em $CONSOLE_ENV.

Segredos em $ENV_FILE e $CONSOLE_ENV (chmod 600) — faça backup em local seguro.
EOF
