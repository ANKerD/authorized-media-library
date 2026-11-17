# Documentação da arquitetura

## Releases do Bjorn

- Faça deploy, publicação e instalação somente quando Anderson solicitar uma release. Use a skill `bjorn-release`; tarefas cotidianas e pushes não iniciam releases. Ao fazer uma release, verifique a instalação do Desktop e Server neste Mac e do app no iPhone; informe impedimentos.

A documentação mantida do Bjorn começa em [docs/architecture/README.md](docs/architecture/README.md).

- Ao alterar responsabilidades, comunicação, persistência, segurança ou distribuição, atualize a visão geral e as páginas dos componentes afetados no mesmo commit.
- Descreva o comportamento implementado. Identifique limitações e configurações pendentes; não apresente uma intenção como funcionalidade pronta.
- Mantenha descrições sucintas, links relativos para o código e diagramas Mermaid que correspondam ao fluxo atual.
- Não coloque credenciais, caminhos pessoais ou números transitórios de builds instaladas na documentação de arquitetura.
- Use os guias existentes para instruções operacionais. Evite copiar essas instruções para várias páginas.
