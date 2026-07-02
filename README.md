# Nexusyn Enterprise — Install Kit

Este repo é o que o cliente Enterprise self-hosted recebe. **Não tem código-fonte
do produto** — só o instalador (`install.sh`), o `docker-compose.enterprise.yml`
e a documentação. As imagens Docker (já buildadas) ficam publicadas neste mesmo
namespace no GHCR: `ghcr.io/nexusyn/nexus-engine-enterprise` e
`ghcr.io/nexusyn/nexus-console-enterprise`.

O conteúdo (exceto `.github/workflows/release.yml`) é **sincronizado
automaticamente** a partir de `deploy/enterprise/` no mono repo privado
(`nexusyn/nexusyn`) pelo workflow `Release enterprise images` — não edite os
outros arquivos diretamente aqui, edite no mono e rode uma release.

Acesso de cliente = fine-grained PAT escopado só a este repo
(`Contents: Read` + `Packages: Read`), enviado por e-mail junto da licença.
Esse token não enxerga o mono repo.

Ver `install.sh` e `README.md` (gerados na próxima sync) pra instruções de instalação.
