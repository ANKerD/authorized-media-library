# Bjorn Server

[Visão geral](README.md)

O servidor macOS combina um aplicativo SwiftUI com processos Python. O aplicativo mantém a autorização da biblioteca, instala o runtime e monitora a rede. O daemon administra trabalhos e supervisiona a API de mídia com reinício após falhas.

```mermaid
flowchart LR
    Launch["LaunchAgent do usuário"] --> Native["Processo nativo e bookmark"]
    Native --> Daemon["Daemon Python: localhost 8082"]
    Native --> Network["NWPathMonitor"]
    Network --> Guard["Bloqueio de transferências"]
    Daemon --> API["API de mídia: 8081"]
    API --> Guard
    API --> Library["Pasta de mídia e SQLite"]
    Daemon --> Workers["yt-dlp, aria2c e FFmpeg"]
    Workers --> Library
```

## Processos e dados

| Parte | Código | Estado |
|---|---|---|
| Aplicativo e wrapper nativo | [BjornServerApp.swift](../../bjorn-server/Bjorn%20Server/Bjorn%20Server/BjornServerApp.swift), [ContentView.swift](../../bjorn-server/Bjorn%20Server/Bjorn%20Server/ContentView.swift) | Configuração, bookmark e monitor de rede |
| Daemon administrativo | [daemon.py](../../bjorn-server/daemon.py) | Filas, processos e normalização |
| API e catálogo | [core.py](../../bjorn-server/core.py) | Arquivos, revisões, sincronização e HLS |
| Inicialização | [install-daemon.sh](../../bjorn-server/install-daemon.sh) | LaunchAgent na sessão do usuário |

A interface permite expandir pastas e subpastas da biblioteca; os conteúdos de cada pasta são carregados quando ela é aberta. A seleção e as operações atuam sobre os itens visíveis.

As portas, o endereço de escuta da API de mídia e o arquivo de configuração podem ser definidos por variáveis de ambiente para a POC Dioxus. A POC usa uma biblioteca independente e, por padrão, não anuncia Bonjour e escuta apenas em loopback. Com `BJORN_POC_LAN=1`, a API de mídia escuta na rede e anuncia `_bjorn-poc._tcp`; a administração permanece em loopback. A API de mídia não exige autenticação. As portas e o comportamento padrão da instalação permanecem os mesmos. Seu cliente sincroniza a lista de downloads desejados pela API de downloads por dispositivo, sem alterar as listas de outros dispositivos. O painel consulta `imports/preview` para oferecer limites de resolução nos envios de vídeo. O estado administrativo do download inclui origem compartilhada e opções da solicitação para permitir nova tentativa local sem alterar rascunhos; importações compartilhadas continuam usando sua própria fila.

No macOS, o inicializador da POC compila com `swiftc` e reutiliza um monitor próprio com `NWPathMonitor`, que grava um estado renovado a cada segundo no diretório da POC e encerra com o daemon. Ausência ou expiração do estado pausa transferências sujeitas à política de rede. Se o processo do monitor encerrar ou deixar de atualizar o estado, ele é reiniciado automaticamente. Se a compilação inicial falhar, é necessário reiniciar o servidor após corrigir a causa; um arquivo externo pode ser fornecido por `BJORN_NETWORK_STATE`.

Fechar a última janela encerra o processo da interface. O wrapper do LaunchAgent, o daemon e a API continuam em execução; abrir o aplicativo inicia outra interface. O link e o tipo de mídia ainda não enviados ficam nos ajustes da conta local do macOS.

O runtime pode ser substituído na atualização. `settings.json` e `library.bookmark` ficam em Application Support, fora dele. O checkout de desenvolvimento pode usar um runtime em `dist`; o app distribuído usa Application Support.

A rota `/bjorn-releases/` disponibiliza os artefatos locais de release pela mesma rede do servidor; os arquivos são limitados ao diretório local de distribuição.

O catálogo e a resposta de mídia identificam arquivos M4A como `audio/mp4`, para que o AVPlayer reconheça o contêiner durante o streaming. O próprio Mac e dispositivos conectados diretamente à rede local podem consultar e reproduzir a mídia mesmo com a política de rede tarifada ativa. O servidor verifica a rota do endereço do cliente; rotas por gateway ou VPN continuam bloqueadas nessa condição.

As respostas de mídia GET e HEAD incluem a identidade do servidor e a revisão observada do arquivo nos cabeçalhos `X-Bjorn-Server-ID` e `X-Bjorn-Revision`. A POC compara esses valores com o catálogo e confirma novamente após baixar; em servidores sem os cabeçalhos, consulta o catálogo antes de concluir. Falhas ou revisões diferentes impedem a publicação da nova cópia.

Na reprodução direta, requisições HTTP por faixa consultam o caminho pelo identificador persistido, sem reconstruir todo o catálogo a cada trecho. Se o arquivo tiver sido movido, o catálogo é atualizado antes de tentar novamente. O servidor confere o estado de preparo e mantém a entrega parcial do arquivo.

Na raiz da biblioteca, `.bjorn-sync.sqlite3` usa WAL e guarda `media_identity`, `playback_progress`, `device_downloads`, `shared_imports`, `playlist_jobs`, `playlist_items` e `subtitle_jobs`. Arquivos JSON guardam ordenação e tipos das pastas. A API de mídia aceita vídeo, música, podcast ou `inherit` para remover o tipo próprio; subpastas sem tipo próprio herdam a classificação dos ancestrais. Ao mover uma pasta pela API administrativa, o daemon atualiza os caminhos dos tipos próprios dela e de suas subpastas. Escritas de tipos são serializadas entre os processos; se a gravação falhar, o daemon tenta desfazer a movimentação. Uma interrupção abrupta entre a movimentação e a gravação ainda pode exigir reparo manual. Diretórios ocultos preservam originais e caches de processamento, HLS e tradução visual. A varredura recursiva monta o catálogo e ignora caminhos ocultos.

O cache HLS de AirPlay em `.bjorn-airplay` tem limite flexível de 5 GiB. Na inicialização e a cada hora, o servidor remove primeiro as entradas menos recentes até atingir o limite, protegendo gerações em andamento e entradas acessadas nas últimas 24 horas. Entradas anteriores a essa política recebem 24 horas de proteção na primeira verificação. O servidor não recebe sinal de pausa do AirPlay; uma reprodução pausada por mais de 24 horas pode precisar regenerar o cache. A limpeza não percorre `.bjorn-originals` nem apaga a mídia da biblioteca.

Miniaturas de vídeo são geradas sob demanda com FFmpeg e guardadas em `.bjorn-thumbnails`, identificadas pela revisão do arquivo. A geração limita a duas tarefas simultâneas e escolhe um quadro próximo de 20% da duração, com fallback para o início. Capas `__thumb__` continuam disponíveis para áudio.

## Entrada e preparação de mídia

`POST /api/import` encaminha o pedido ao daemon. Importações compartilhadas persistem em SQLite, com deduplicação, tentativas limitadas e espera entre falhas. O trabalhador baixa para a biblioteca e propaga mudanças pelo catálogo. A POC consulta `GET /api/admin/chrome-profiles` para oferecer os perfis existentes no formulário de configuração; se a consulta falhar, mantém a edição por identificador.

Na POC, o painel de arquivos envia pedidos de geração de legenda para `POST /api/admin/subtitles/generate`, com caminho e idiomas escolhidos. O rascunho é local e associado ao identificador do servidor; ele não pode ser enviado se a identidade atual for diferente.

Ao mover ou renomear arquivos e pastas pela API administrativa, o daemon atualiza os caminhos dos pedidos de legenda associados e move as traduções visuais de cada arquivo. Ele recusa a movimentação enquanto uma legenda desses arquivos está em processamento e também recusa conflitos com pedidos ou traduções já registrados no destino. Falhas tratadas revertem a movimentação; uma interrupção abrupta entre operações no disco e no banco pode exigir reparo manual.
Na reversão de uma pasta, o daemon preserva alterações simultâneas em outras pastas e reaplica, no caminho restaurado, mudanças de classificação confirmadas dentro da pasta durante a movimentação.
Na movimentação pela API administrativa, o daemon atualiza os caminhos das identidades registradas, inclusive quando uma cópia entre sistemas de arquivos muda o inode. Nesse caso, ele compara o SHA-256 antes e depois da cópia para atualizar apenas as traduções visuais que correspondiam à revisão anterior; isso exige ler os vídeos com traduções válidas. Se o conteúdo ou a revisão não coincidir, a tradução não é atualizada. Movimentações externas que mudam a identidade do arquivo podem gerar um novo ID.

`yt-dlp` tenta URLs HTTP e HTTPS, com tratamento específico para YouTube e extratores genéricos. A versão incluída no runtime usa os clientes padrão e incorporado do YouTube e os componentes EJS com Deno para os desafios JavaScript; o pacote inclui Deno e suas bibliotecas assinadas. Google Drive depende do acesso ao link e do extrator; não há integração OAuth dedicada. Cookies de um perfil Chrome configurado podem fornecer uma sessão. Torrents usam `aria2c` em um fluxo separado; a fila preserva o tipo selecionado e classifica a pasta resultante quando o tipo é música ou podcast.

Na primeira execução após a atualização do extrator, itens visíveis do YouTube que falharam com pedido de recarga, verificação de robô, formato indisponível ou bloqueio de reprodução incorporada são devolvidos à fila uma única vez. Eles seguem as regras existentes de Wi-Fi, rede tarifada e pausa; uma nova falha permanece visível para o usuário.

A ação “Tentar todas novamente” reenfileira de uma vez as consultas de playlists e os itens com link que falharam. Itens ocultos, em andamento e concluídos não são alterados; a ação não autoriza uso de rede tarifada nem retoma playlists pausadas.

Links de áudio e vídeo enviados pela interface entram em uma fila persistente. O servidor consulta os itens e baixa cada um automaticamente em rede não tarifada e sem restrições. Em rede tarifada ou restrita, a consulta do link exige confirmação e cada item exige autorização própria; uma mudança de rede pausa os downloads não autorizados. A fila sobrevive a reinícios e preserva arquivos existentes. Uma playlist colocada em pausa administrativa mantém a liberação individual e oferece retomada dos downloads automáticos pela interface.
Para links individuais de música e podcast, o servidor cria uma pasta identificada pela solicitação e aplica nela o tipo escolhido. Downloads anteriores não são movidos nem reclassificados.
Novas playlists também recebem uma pasta identificada pela solicitação, para evitar que títulos iguais misturem arquivos ou alterem a classificação de outra importação. Trabalhos já listados mantêm a pasta registrada.
Para itens HTML incorporados, a fila guarda o cabeçalho de origem informado pelo extrator e o reaplica no download. Itens listados antes dessa mudança não recebem esse cabeçalho retroativamente.
Ao extrair áudio, o servidor prefere uma faixa de áudio separada; se não houver uma disponível, tenta a mídia combinada e extrai o áudio com ffmpeg.
Para podcasts na fila, a opção de incluir vídeo é persistida junto à solicitação; trabalhos anteriores continuam sendo tratados como apenas áudio. Solicitações do mesmo link com opções distintas são independentes.

Quando o download falha, LM Studio pode escolher entre URLs de mídia extraídas de uma quantidade limitada do HTML. O fallback não executa código proposto pelo modelo e não garante suporte a qualquer site.

O Server mostra o estado de preparo junto aos arquivos da biblioteca e aos downloads identificados na fila. A seção de arquivos também mostra o arquivo que está sendo convertido. Ao fechar a interface, o daemon oculta da fila somente itens cujo download e preparo terminaram; os registros persistem para deduplicação, e itens pendentes, em andamento, falhos ou não identificados permanecem visíveis. Downloads novos registram o caminho do arquivo; itens antigos só são associados quando há correspondência inequívoca. O preparo não fornece percentual de conversão.

Falhas de preparo novas registram um diagnóstico resumido por arquivo e, quando identificável, se uma nova tentativa pode ajudar. O catálogo fornece essas informações aos clientes; detalhes técnicos continuam no registro local do daemon. Falhas antigas podem não ter diagnóstico, e a classificação desconhecida não implica que a falha seja transitória.

O daemon percorre a biblioteca também após reinícios e compara a versão da regra de preparo registrada para cada arquivo com a regra atual. Arquivos preparados por regras antigas são reavaliados um de cada vez; se ainda forem compatíveis, apenas o registro é atualizado. Durante a reavaliação o arquivo pronto continua disponível. Se precisar de conversão, o resultado é validado antes da troca e cópias anteriores são preservadas em `.bjorn-originals`; falhas mantêm a versão existente e são tentadas novamente após cinco minutos. Ao mudar as regras de normalização, atualize `PROCESSING_VERSION` em [core.py](../../bjorn-server/core.py). O cache HLS usa sua própria assinatura e é gerado sob demanda, não antecipadamente para toda a biblioteca.

Áudio AAC de seis canais é preparado com o layout 5.1 reconhecido pelos players Apple, preservando as faixas de idioma. Arquivos preparados anteriormente são reavaliados para corrigir faixas incompatíveis.

FFprobe identifica as faixas. FFmpeg reaproveita codecs compatíveis e converte quando necessário. A saída temporária fica na mesma unidade; validações de duração, faixas e decodificação antecedem a publicação atômica. O original permanece em `.bjorn-originals`. Faixas incompatíveis que seriam descartadas exigem tratamento manual.

## Disponibilidade e rede

O LaunchAgent depende da sessão do usuário. Importações compartilhadas, filas de playlists e trabalhos de legenda sobrevivem a reinícios; nem todo estado administrativo ou tarefa temporária é persistido.

O anúncio Bonjour é atualizado quando mudam os endereços do servidor. O monitor nativo sinaliza conexões caras, restritas ou indisponíveis. Sem sinal recente, o daemon macOS bloqueia transferências por precaução. A política depende da classificação do macOS. Conexões de rede local diretamente conectadas continuam disponíveis, inclusive no hotspot; conexões roteadas ou por VPN permanecem bloqueadas. Não há coleta geral de todos os caches e originais.

Guias operacionais: [README principal](../../README.md), [acesso por Tailscale](../../bjorn-server/TAILSCALE.md) e [legendas](subtitles.md).

O catálogo informa o identificador e a revisão da capa associada a cada mídia de áudio ou vídeo; clientes podem usar a revisão para invalidar cópias locais.

Quando a API de mídia escuta apenas no endereço local, o catálogo não anuncia um endereço de reprodução para dispositivos externos.

O estado da TV inclui o identificador da mídia somente quando o endereço informado pelo receptor corresponde ao enviado pelo servidor ou a um arquivo direto deste servidor. Trechos temporários anteriores ao reinício e receptores que não informam o endereço podem não ser identificados.

A descoberta de TVs DLNA usa SSDP no servidor e os comandos UPnP AVTransport para enviar o arquivo HTTP da biblioteca, consultar estado e posição e controlar reprodução e busca. No macOS, se uma Samsung deixar de responder ao SSDP, a busca também consulta seu serviço DMR nos vizinhos de rede conhecidos. O servidor precisa estar na mesma rede da TV; comandos só aceitam dispositivos encontrados na busca e mídias do catálogo. Ao iniciar um vídeo em uma posição salva, o servidor cria uma cópia temporária sem recodificação a partir do quadro-chave mais próximo e ajusta a posição informada ao cliente; a cópia é removida ao parar, ao substituí-la ou ao encerrar o servidor. O início pode diferir alguns segundos da posição solicitada. Quando uma TV recusa a pausa DLNA com erro 701 durante um vídeo, o servidor confirma a posição, para o receptor e guarda a posição; ao retomar, prepara o vídeo novamente. O estado informado continua sendo parado até a reprodução ser confirmada. O receptor pode pedir autorização e determina os formatos aceitos. A API não confirma imagem ou som apenas pelo aceite do comando.
