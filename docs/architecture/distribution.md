# Distribuição local

[Visão geral](README.md)

Os artefatos são compilados e assinados no Mac e gravados no diretório local de releases, fora da biblioteca. No macOS, os componentes internos do Sparkle são assinados antes do aplicativo, com Developer ID e carimbo de tempo. O Bjorn Server oferece os arquivos em `/bjorn-releases/` pela rede local ou Tailscale; não há bucket ou servidor GCP no caminho.

[release.py](../../distribution/release.py) gera os DMGs Mac, AppImage, APK Fire TV, extensão Chrome, código-fonte e archive iOS. Os artefatos versionados são preservados por hash e o manifesto só é atualizado após a cópia. Quando acionado manualmente para uma release, [auto-release.py](../../distribution/auto-release.py) prepara os artefatos e instala os apps Mac quando as tarefas do servidor permitem. O iPhone registrado é atualizado diretamente quando acessível, com validação de assinatura e verificação do inventário offline. Pushes não iniciam releases; etapas pendentes exigem novo acionamento manual.

A página local usa URLs relativas. Em outro aparelho, abra `http://NOME-DO-SERVIDOR:8081/bjorn-releases/index.html` na LAN ou pelo MagicDNS do Tailscale. O servidor precisa estar ligado. Não exponha a porta à internet.

Os clientes distribuídos anteriormente consultavam feeds no GCP; novos builds não fazem essas consultas. A verificação automática de atualizações no Deck e Fire TV e o menu Sparkle dos apps Mac foram desativados enquanto não há descoberta de feeds locais por cliente. Os instaladores permanecem disponíveis manualmente na página local. A instalação no Mac responsável e no iPhone registrado depende do serviço local de release e das credenciais Apple.

O Tailscale pode usar relay quando não estabelece conexão direta; esta implementação não bloqueia conexões retransmitidas. O acesso à API e aos instaladores depende das regras da rede e do Tailscale, pois a API não autentica usuários individualmente. O app Android para celular ainda não existe.
