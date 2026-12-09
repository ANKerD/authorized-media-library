# Arquitetura do Bjorn

O Bjorn reúne bibliotecas de servidores independentes e mantém downloads nos clientes para reprodução offline. Cada servidor controla seus próprios arquivos. Os servidores não replicam bibliotecas entre si.

No macOS, fechar a janela do Bjorn Server encerra a interface; o daemon iniciado pelo LaunchAgent continua em segundo plano. Abrir o aplicativo inicia novamente a janela.

Os clientes acessam o servidor diretamente pela rede local ou pelo Tailscale. O Bjorn Server serve a distribuição local; uma página pública no Cloud Storage aponta para instaladores publicados no GitHub. O antigo backend Cloud Run e Firebase não fazem parte do runtime atual.

Os clientes Apple registram localmente a ordem recente de reprodução para a seção Continuar assistindo; o progresso continua sincronizado com o servidor. A atualização periódica da biblioteca ocorre com o app ativo. Veja [clientes Apple](apple-clients.md).

O preparo de mídia preserva as faixas de áudio, usa como principal a faixa marcada na entrada e pode remover faixas pretas incorporadas em novos vídeos, conforme detalhado em [Server](server.md). No player móvel, o zoom em tela cheia também funciona com arquivos já baixados.

O daemon usa o servidor local do LM Studio para as funções de IA de legendas e para o fallback de download. O modelo é selecionado nas configurações do Bjorn Server.

```mermaid
flowchart TB
    Apple["iPhone e Mac Desktop"] <-->|"Catálogo, mídia e sincronização"| API["API de cada Bjorn Server"]
    Deck["Steam Deck"] <--> API
    TV["Fire TV"] <-->|"Mídia e controles de receptor"| API
    Chrome["Extensão Chrome"] -->|"Importação de URLs"| API
    API --> Disk["Biblioteca e SQLite"]
    API --> Jobs["Downloads, conversão e legendas"]
    Jobs --> LM["LM Studio local"]
    Jobs --> Disk
    Apple --> Cache["Arquivos locais em cada cliente"]
    Deck --> Cache
    TV --> Cache
    Release["Scripts de publicação neste Mac"] --> Local["Bjorn Server: instaladores locais"]
    Release --> Phone["Instalação direta no iPhone registrado"]
    Local -.-> Apple
    Local -.-> Deck
    Local -.-> TV
    Local -.-> Chrome
    TF -.-> Apple
```

## Componentes

| Componente | Responsabilidade | Documentação |
|---|---|---|
| Bjorn Server | Biblioteca, API, trabalhos e controle da rede | [Servidor](server.md) |
| Clientes Apple | Interface compartilhada, downloads e AVPlayer | [iPhone e Mac](apple-clients.md) |
| Bjorn Deck | Cliente Electron para Linux e Steam Deck | [Deck](deck.md) |
| Bjorn Fire TV | Cliente Android com navegação por pastas, restauração de caminho e reprodução sequencial | [Fire TV](fire-tv.md) |
| Extensão Chrome | Envio de links para importação | [Chrome](chrome-extension.md) |
| Legendas | Busca, transcrição, tradução e apresentação visual | [Legendas](subtitles.md) |
| Distribuição | Releases assinadas sob demanda, instaladores e atualizações | [Distribuição](distribution.md) |

## Descoberta e comunicação

Bonjour anuncia `_bjorn._tcp.local.` na rede local. Os clientes associam endereços à identidade retornada pelo servidor e lembram rotas para novas tentativas. Endereços manuais permitem acesso por Tailscale. A conexão persistente significa cadastro e reconexão, sem um socket permanente.

A API de mídia usa TCP `8081`; a administração usa `127.0.0.1:8082`. Os contratos estão em [core.py](../../bjorn-server/core.py) e [daemon.py](../../bjorn-server/daemon.py). A busca da biblioteca nos clientes Apple opera sobre os catálogos já recebidos.

## Persistência e offline

Os clientes Apple e Steam Deck medem localmente o espaço ocupado por downloads, cache e arquivos temporários e oferecem uma lista de downloads por tamanho em Configurações.

Os arquivos do servidor definem o conteúdo da biblioteca. SQLite guarda identidades, progresso, downloads desejados por dispositivo, importações e trabalhos de legenda. Cada cliente preserva seu catálogo e os arquivos baixados. O servidor limita o cache de AirPlay sem apagar os originais; os detalhes e a janela de proteção estão em [Servidor](server.md).

O servidor gera miniaturas de vídeo sob demanda; os clientes Apple extraem quadros localmente para downloads. O cliente reproduz o arquivo local quando disponível ou usa streaming sem iniciar um download; ele sincroniza progresso pendente ao reconectar. O Desktop também acessa o servidor no mesmo Mac via loopback sem rede externa. O progresso do servidor é compartilhado por mídia, sem perfis independentes de pessoas. As listas de downloads usam identificação por dispositivo. Nos clientes Apple e na fila de playlists do servidor, downloads em lote podem aguardar uma rede não tarifada, com liberação individual para baixar imediatamente.

O filtro de servidores em Configurações controla a apresentação da biblioteca, sem desconectar servidores ou apagar downloads. A seleção desse filtro no cliente Apple ainda não persiste entre reinicializações.

## Fronteiras e limitações

- A API de mídia não tem autenticação por usuário, autorização por pasta ou TLS próprio. A rede e as regras externas do Tailscale delimitam o acesso.
- URLs de importação podem apontar para destinos internos. O catálogo ainda não verifica completamente a contenção de arquivos apontados por links simbólicos.
- Clientes Apple, Deck e Fire TV têm implementações e recursos parcialmente diferentes.
- O runtime preserva dados fora dos bundles, mas a abertura no iOS também depende da validade da distribuição e da assinatura.
- Código compilado, upload aceito, build disponível e atualização instalada são estados distintos. Esta documentação não certifica versões instaladas.

As páginas descrevem o código atual. Os guias operacionais existentes continuam responsáveis pelos passos de instalação e configuração. A regra de manutenção está em [AGENTS.md](../../AGENTS.md).

Para TVs DLNA e receptores Bjorn Fire TV, os clientes Apple solicitam ao servidor a descoberta na rede e os comandos de reprodução; detalhes em [Servidor](server.md) e [clientes Apple](apple-clients.md).
