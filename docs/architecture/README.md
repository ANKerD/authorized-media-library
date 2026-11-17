# Arquitetura do Bjorn

O Bjorn reúne bibliotecas de servidores independentes e mantém downloads nos clientes para reprodução offline. Cada servidor controla seus próprios arquivos. Os servidores não replicam bibliotecas entre si.

No macOS, fechar a janela do Bjorn Server encerra a interface; o daemon iniciado pelo LaunchAgent continua em segundo plano. Abrir o aplicativo inicia novamente a janela.

Os clientes acessam o servidor diretamente pela rede local ou pelo Tailscale. A distribuição local dos aplicativos é servida pelo próprio Bjorn Server. O antigo backend Cloud Run e Firebase não fazem parte do runtime atual.

O daemon usa o servidor local do LM Studio para as funções de IA de legendas e para o fallback de download. O modelo é selecionado nas configurações do Bjorn Server.

```mermaid
flowchart TB
    Apple["iPhone e Mac Desktop"] <-->|"Catálogo, mídia e sincronização"| API["API de cada Bjorn Server"]
    Deck["Steam Deck"] <--> API
    TV["Fire TV"] <--> API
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
| Bjorn Fire TV | Cliente Android com controle remoto | [Fire TV](fire-tv.md) |
| Extensão Chrome | Envio de links para importação | [Chrome](chrome-extension.md) |
| Legendas | Busca, transcrição, tradução e apresentação visual | [Legendas](subtitles.md) |
| Distribuição | Releases assinadas sob demanda, instaladores e atualizações | [Distribuição](distribution.md) |

## Descoberta e comunicação

Na POC, o formulário administrativo consulta os perfis Chrome disponíveis no servidor local; a escolha integra o rascunho da configuração e é enviada quando ela é salva.

O painel administrativo da POC também solicita a geração de legendas para arquivos do servidor. O rascunho identifica o servidor de origem e é mantido até o envio confirmado ou descarte.

No player da POC, os rascunhos de legendas são separados por servidor e mídia. Um rascunho de versões anteriores sem identificação pode ser associado explicitamente ao vídeo atual ou descartado.

O player da POC consulta as faixas de áudio e legenda expostas pela WebView e permite selecioná-las ou desativar legendas. A disponibilidade depende do formato e do suporte da WebView. As preferências de idioma são guardadas no cliente e reaplicadas após o carregamento das faixas, quando compatíveis.

A fila local da POC inicia até seis downloads simultâneos; o cancelamento e o progresso são individuais. Após falha, uma nova tentativa automática aguarda pelo menos 15 segundos; priorizar o item libera a próxima tentativa. A atualização incremental de legendas aguarda a conclusão das transferências ativas.

No macOS, o servidor da POC mantém um monitor de rede próprio e tenta reiniciá-lo se ele encerrar ou deixar de atualizar o estado. Se o estado não for atualizado, a fila de rede aguarda confirmação; o monitor não depende do Bjorn Server instalado.

Bonjour anuncia `_bjorn._tcp.local.` na rede local. Os clientes associam endereços à identidade retornada pelo servidor e lembram rotas para novas tentativas. Endereços manuais permitem acesso por Tailscale. A conexão persistente significa cadastro e reconexão, sem um socket permanente.

Por padrão, a API de mídia usa TCP `8081`; a administração usa `127.0.0.1:8082`. A POC Dioxus pode iniciar uma instância isolada em `127.0.0.1:18081` e `127.0.0.1:18082`, com configuração e biblioteca separadas. Seu cliente valida o identificador do servidor e a propriedade das mídias recebidas, mantém catálogos por endereço e direciona mídia, reordenação e sincronização ao servidor de origem. Endereços extras podem ser configurados pela interface ou por variável de ambiente; edições não salvas ficam em rascunho local. No painel do servidor da POC, a pasta aberta e a pesquisa são mantidas localmente; a lista apresentada pertence à última leitura confirmada dessa pasta, consultada separadamente da atualização dos catálogos. A seleção de itens permite solicitar um envio em lote à Lixeira pela API administrativa, após confirmação. O cliente também descobre anúncios Bonjour exclusivos da POC e verifica a identidade informada no catálogo. Para TVs DLNA, o cliente consulta e controla a API do servidor de origem e salva o progresso informado pelo receptor quando o servidor identifica a mídia da sessão. Durante a sessão remota, pausa o player local e impede a troca de mídia; a posição anterior do player local não substitui o progresso remoto ao parar. Se a parada não for confirmada, o usuário pode desconectar o controle local sem afirmar que a TV parou. A sessão é guardada localmente antes do comando e restaurada após reiniciar o cliente; o estado do receptor é consultado novamente. Se o servidor perder a descoberta da TV, o cliente pode buscar o mesmo dispositivo novamente sem descartar a sessão; quando a mídia não é identificada, o progresso não é atribuído ao item anterior. Mantém e sincroniza a lista de downloads desejados por dispositivo e tenta novamente os arquivos ausentes enquanto está aberto. Os itens já enviados ao agendador de downloads da POC e suas transferências executam em tarefas Tokio independentes da confirmação de renderização da WebView, com até seis transferências ativas. A prioridade da próxima tentativa é mantida localmente entre reinícios e não altera as listas de outros dispositivos. Uma atualização completa solicitada explicitamente também fica pendente no registro local até concluir ou ser cancelada; a cópia anterior permanece acessível. Antes de concluir um download, a POC confirma a identidade do servidor e a revisão da mídia; se não puder confirmá-las, preserva a cópia anterior. Novos downloads e reconstruções de legendas usam parciais identificados e bloqueados; ao iniciar, o cliente remove os que não estão em uso, sem limpar parciais antigos. Para revisões de legenda de MP4/MOV baixados, solicita o patch incremental, reconstrói uma cópia temporária e verifica tamanho e hashes antes de disponibilizá-la; a cópia anterior permanece disponível e o download completo exige ação explícita. O painel da POC consulta resoluções e o estado dos downloads pela API administrativa, permite repetir pedidos locais falhos sem sobrescrever o rascunho e define ou remove a classificação própria de pastas pela API de mídia. Os contratos estão em [core.py](../../bjorn-server/core.py) e [daemon.py](../../bjorn-server/daemon.py). A busca da biblioteca nos clientes Apple opera sobre os catálogos já recebidos.

## Persistência e offline

Importações de torrent mantêm na fila o tipo de mídia escolhido; música e podcast também classificam a pasta resultante no catálogo.
Links individuais de música e podcast também recebem uma pasta própria com a classificação escolhida.
Ao mover arquivos ou pastas pela API administrativa, o servidor atualiza os caminhos dos pedidos de legenda e das identidades já registradas. Ao cruzar sistemas de arquivos, verifica o conteúdo antes de atualizar a revisão de traduções visuais válidas; uma mídia em processamento de legenda não pode ser movida até a operação terminar.
Se uma movimentação de pasta for revertida, classificações alteradas simultaneamente em outras pastas são preservadas; mudanças confirmadas na pasta movida são aplicadas ao caminho restaurado.
Cada nova playlist recebe uma pasta própria, mesmo quando outra tem o mesmo título.
Ao listar mídias HTML incorporadas, o servidor conserva o endereço de origem indicado pelo extrator para as requisições dos itens.
Quando necessário, o servidor extrai áudio de uma mídia que combina vídeo e áudio.
Na POC, podcasts podem ser enviados como áudio ou com vídeo; a opção é persistida na fila do servidor.

Os arquivos do servidor definem o conteúdo da biblioteca. SQLite guarda identidades, progresso, downloads desejados por dispositivo, importações e trabalhos de legenda. Cada cliente preserva seu catálogo e os arquivos baixados. Ao mover pastas pela API administrativa, o servidor atualiza os caminhos das classificações próprias. Na POC, um download que deixou de constar no catálogo confirmado permanece acessível com sua hierarquia até ser removido localmente; falhas de comunicação não confirmam ausência. Ao receber uma revisão nova, o cliente mantém acessível a cópia anterior até concluir a nova transferência e só remove revisões antigas quando o download é removido. O cliente da POC também guarda localmente a duração e a posição para oferecer a retomada de vídeos; o servidor sincroniza a posição. O servidor limita o cache de AirPlay sem apagar os originais; os detalhes e a janela de proteção estão em [Servidor](server.md).

O servidor gera miniaturas de vídeo sob demanda; os clientes Apple extraem quadros localmente para downloads. O servidor informa a revisão da capa associada a cada mídia. A POC solicita miniaturas e capas ao servidor e as guarda por revisão em segundo plano para mídias baixadas; usa ícones quando não consegue carregá-las e remove a imagem local junto com o download. O cliente reproduz o arquivo local quando disponível ou usa streaming sem iniciar um download; ele sincroniza progresso pendente ao reconectar. O Desktop também acessa o servidor no mesmo Mac via loopback sem rede externa. O progresso do servidor é compartilhado por mídia, sem perfis independentes de pessoas. As listas de downloads usam identificação por dispositivo. Nos clientes Apple e na fila de playlists do servidor, downloads em lote podem aguardar uma rede não tarifada, com liberação individual para baixar imediatamente.

O filtro de servidores em Configurações controla a apresentação da biblioteca, sem desconectar servidores ou apagar downloads. A seleção desse filtro no cliente Apple ainda não persiste entre reinicializações.

## Fronteiras e limitações

- A API de mídia não tem autenticação por usuário, autorização por pasta ou TLS próprio. A rede e as regras externas do Tailscale delimitam o acesso.
- URLs de importação podem apontar para destinos internos. O catálogo ainda não verifica completamente a contenção de arquivos apontados por links simbólicos.
- Clientes Apple, Deck e Fire TV têm implementações e recursos parcialmente diferentes.
- O runtime preserva dados fora dos bundles, mas a abertura no iOS também depende da validade da distribuição e da assinatura.
- Código compilado, upload aceito, build disponível e atualização instalada são estados distintos. Esta documentação não certifica versões instaladas.

As páginas descrevem o código atual. Os guias operacionais existentes continuam responsáveis pelos passos de instalação e configuração. A regra de manutenção está em [AGENTS.md](../../AGENTS.md).

Para TVs DLNA, os clientes Apple solicitam ao servidor a descoberta na rede e os comandos de reprodução; detalhes em [Servidor](server.md) e [clientes Apple](apple-clients.md).
