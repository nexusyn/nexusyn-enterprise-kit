# Nexusyn Enterprise — Self-Hosted

Instalação turnkey das edições **Enterprise - Privacidade** (sem IA integrada) e
**Enterprise - Projects** (com IA integrada) do Nexusyn, para rodar na infraestrutura do cliente.

## Distribuição — não é git clone do produto

O cliente **nunca recebe o mono repo privado** (`nexusyn/nexusyn`, com todo o código-fonte
SaaS+enterprise). A entrega é:

1. Este diretório (`deploy/enterprise/`) — só compose + instalador, sem código-fonte — vive no
   repo **público** `nexusyn/nexusyn-enterprise-kit` (sincronizado deste diretório a cada
   release). Público é seguro aqui: não tem nada além de compose/shell/docs.
2. As imagens **já buildadas** (`ghcr.io/nexusyn/nexus-engine-enterprise` e
   `nexus-console-enterprise`) — publicadas no GHCR, **privadas** (a imagem do console contém
   o PHP/Laravel do console em texto puro — self-contained só embute código, não compila PHP —
   então isso sim precisa ficar atrás de credencial pra não vazar de graça pra qualquer um).
3. Uma **credencial de distribuição** (`GHCR_USERNAME` / `GHCR_TOKEN`, classic PAT escopado
   SÓ em `read:packages` — sem `repo`, então não lê código-fonte nem via API) enviada por
   e-mail junto da licença. Puxa as imagens, só isso. Nota: essa credencial hoje é
   compartilhada entre clientes (limitação da API do GitHub — fine-grained PAT não cobre
   `Packages`); rotação é global, não por cliente. Evolução natural: registry próprio
   gateado pela license key (mesmo padrão do AI Gateway), com revogação por cliente de verdade.

O `install.sh` faz só `docker login` + `docker compose pull` — nunca `build`.

## Instalar

```bash
cd deploy/enterprise   # ou o clone do nexusyn-enterprise-kit
./install.sh
```

Ou não-interativo:

```bash
NEXUSYN_LICENSE_KEY=NXE-XXXX-XXXX-XXXX EDITION=enterprise2 \
  ADMIN_EMAIL=voce@empresa.com ADMIN_PASSWORD='uma-senha-forte' \
  GHCR_USERNAME=nexusyn-cliente-xyz GHCR_TOKEN=ghp_xxx \
  ./install.sh
```

O instalador:
1. Verifica pré-requisitos (Docker, Compose v2, openssl, curl).
2. Gera segredos aleatórios fortes → `.env` (engine) e `console.env` (Laravel), `chmod 600`.
3. Faz login no registry (GHCR) e **baixa** as imagens pré-buildadas — o **engine com
   `-tags=enterprise`** (trava de licença ativa) e o console. Nada é buildado localmente.
4. Sobe Postgres, roda migrations (semeia o bootstrap token), sobe engine + worker.
5. Emite um token master e sobe o console (migrations + admin via `nexus:setup`).
6. Smoke test e imprime as URLs.

Tudo escuta em `127.0.0.1` (secure-by-default). Coloque um reverse proxy com TLS na frente
das portas **8110** (console) e **8044** (engine `/v1` = REST + MCP).

## Arquivos

| Arquivo | Papel |
|---|---|
| `install.sh` | Instalador one-shot (login + pull + up) |
| `docker-compose.enterprise.yml` | Stack completa (engine enterprise + console + Postgres/Redis/Meili), imagens via GHCR |
| `postgres-init.sh` | Init do Postgres do engine (role `nexus_app` não-superuser) |
| `.env.enterprise.example` | Referência das variáveis do engine/compose |
| `.env` / `console.env` | **Gerados** pelo installer — segredos, NÃO commitar |

## Upgrade de versão

```bash
# edite VERSION= em .env (ex. 1.5.0), depois:
docker login ghcr.io -u $GHCR_USERNAME --password-stdin <<< "$GHCR_TOKEN"
docker compose -f docker-compose.enterprise.yml pull nexus console
docker compose -f docker-compose.enterprise.yml up -d
```

## Licença e trava

O engine revalida a licença a cada 12h contra `NEXUSYN_CONTROL_PLANE_URL`
(default `https://app.nexusyn.ai`). Só o **estado da assinatura** trafega — nenhum dado do
cliente. Cancelou? **30 dias de carência**; depois, escrita/geração bloqueiam (HTTP 402),
leitura/export seguem. **Dados nunca são apagados.**

## Enterprise - Privacidade (traga sua IA)

Edite `.env` (`LLM_PRIMARY` + chaves do seu provedor) e:

```bash
docker compose -f docker-compose.enterprise.yml up -d nexus worker
```

## Operação

```bash
# logs
docker compose -f docker-compose.enterprise.yml logs -f nexus
# parar / subir
docker compose -f docker-compose.enterprise.yml down
docker compose -f docker-compose.enterprise.yml up -d
```

Backup: os volumes Docker guardam os dados (Postgres do engine e do console, uploads).
Guarde também `.env` e `console.env`.
