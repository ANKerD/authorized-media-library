# Clientes iPhone e Mac Desktop

[Visão geral](README.md)

Os dois projetos compartilham SwiftUI, catálogo, downloads e reprodução. O Desktop tem um entry point próprio. AVPlayer executa a reprodução; um observador próprio acompanha seu estado e taxa para manter os controles sincronizados, inclusive após ações nos controles nativos. A interface organiza Biblioteca, Player e Configurações.

A biblioteca é sincronizada periodicamente enquanto o app está ativo e ao voltar ao primeiro plano. A intenção de downloads é reenviada quando há mudanças locais pendentes ou divergência confirmada com o servidor. Em segundo plano, buscas e atualização incremental de legendas são canceladas; downloads já iniciados continuam sob controle do sistema, e o progresso de reprodução segue seu fluxo próprio. O hash de um arquivo usado para atualização de legendas é reutilizado enquanto caminho, tamanho e data de alteração não mudarem; a saída ainda é verificada antes da substituição.

```mermaid
flowchart LR
    Discovery["Bonjour e servidores lembrados"] --> Cache["MediaCache"]
    API["APIs dos servidores"] <--> Cache
    Cache --> Metadata["Catálogo e índices em UserDefaults"]
    Cache --> Files["Arquivos em AuthorizedMedia"]
    UI["ContentView e fila"] <--> Cache
    UI --> Player["AVPlayer"]
    Files --> Player
    API --> Player
    Player --> AirPlay["HTTP local e HLS para AirPlay"]
```

O seletor AirPlay prepara a mídia de vídeo antes de apresentar os destinos no Mobile e no Desktop. Quando a reprodução externa é ativada, o cliente também verifica se a fonte compatível foi preparada. No iOS, TVs são priorizadas quando o item é vídeo; para áudio, a lista usa a ordenação padrão. A lista de destinos é controlada pelo sistema e pode conter aparelhos apenas de áudio. A reprodução efetiva depende do receptor e da rota selecionada.

Ao fechar a última janela do Desktop, o cliente pausa a reprodução local e solicita a parada da TV DLNA selecionada antes de encerrar; se a TV ou o servidor não responderem, a parada remota não é confirmada. O daemon do Server continua independente.

No Desktop, o vídeo usa controles sempre visíveis para reprodução, posição, volume, velocidade, áudio, legendas e transmissão. Um botão no canto inferior direito maximiza o vídeo na janela e Esc retorna à visualização normal. O botão de fechar salva a posição, encerra o AVPlayer e retorna à biblioteca; a fila lateral pode ser aberta ou fechada.

Miniaturas de vídeos locais são extraídas no dispositivo; vídeos transmitidos normalmente usam a miniatura gerada pelo servidor, com a revisão do arquivo na URL. Continuar assistindo mostra até cinco vídeos incompletos, um por pasta, ordenados pela última reprodução registrada neste dispositivo. Registros anteriores sem data ficam depois dos que têm data, na ordem da biblioteca; a ordem recente não é sincronizada entre dispositivos. Ao abrir a biblioteca, os quadros são extraídos de forma assíncrona da posição salva, inclusive por leitura remota quando não há cópia local. O progresso é salvo periodicamente a cada dez segundos enquanto o player local está reproduzindo, além dos salvamentos em pausa e saída; a execução em segundo plano depende do sistema.

Quando o servidor informa uma falha de preparo, a biblioteca mostra a causa resumida e a recomendação de nova tentativa quando disponível. Falhas sem diagnóstico registrado são apresentadas como causa desconhecida.

## Responsabilidades

- [ContentView.swift](../../ios/Bjorn%20Client/Bjorn%20Client/ContentView.swift) reúne navegação, pesquisa, configurações, fila e controles de reprodução.
- [MediaCache.swift](../../ios/Bjorn%20Client/Bjorn%20Client/MediaCache.swift) reúne descoberta, rotas, catálogos, downloads, progresso e patches de legendas.
- [SubtitleSupport.swift](../../ios/Bjorn%20Client/Bjorn%20Client/SubtitleSupport.swift) contém o formulário de geração e o HTML de tradução visual.
- [BjornDesktopApp.swift](../../ios/Bjorn%20Desktop/Bjorn%20Desktop/BjornDesktopApp.swift) inicializa o cliente macOS.

`ContentView` e `MediaCache` concentram responsabilidades de vários fluxos. A implementação ainda não separa completamente interface, reprodução e sincronização.

## Sincronização e armazenamento

O cliente reúne catálogos por identidade de servidor e guarda endereços para reconexão. Consulta mudanças enquanto está ativo e ao voltar ao foreground. A pesquisa e os filtros usam o catálogo local. A biblioteca mostra vídeos com progresso salvo em “Continuar assistindo” e mantém um miniplayer durante a navegação. No Mac, uma barra lateral dá acesso à biblioteca, aos downloads e aos ajustes.

Uma consulta de catálogo substituída ou cancelada não altera o estado da consulta mais recente. Uma falha temporária em um download não marca todos os servidores como offline: o item volta à fila e é tentado novamente após 15 segundos, sujeito à conectividade e à política de rede do cliente.

Os arquivos ficam em Application Support, no diretório `AuthorizedMedia`. Uma cópia baixada continua disponível quando o servidor conectado deixa de listar o arquivo; o item indica que não está mais no servidor e pode ser removido manualmente. Uma falha de conexão não é tratada como remoção confirmada. Índices e preferências ficam em UserDefaults. A restauração reconstrói caminhos quando o container muda após uma atualização do iOS. Os downloads ficam excluídos do backup do sistema.

URLSession usa sessões distintas para Wi-Fi e dados móveis, com transferências em background no dispositivo e até seis downloads simultâneos. Downloads em lote podem aguardar uma rede não tarifada e sem modo de dados reduzidos; a fila permite liberar arquivos individuais imediatamente, com confirmação para cada arquivo em rede tarifada ou restrita. A restrição de rede dos arquivos pendentes persiste no dispositivo. O cliente valida resposta e tamanho antes de registrar o arquivo. A cota não provoca remoção automática.

O Desktop tenta primeiro o servidor neste Mac pelo endereço de loopback, permitindo consultar o catálogo e reproduzir mídia local mesmo sem rede externa. Outros servidores continuam sujeitos à política de rede.

## Reprodução e integrações

O player prefere um arquivo local válido e usa streaming quando necessário, sem iniciar download durante a reprodução. Downloads solicitados pelo usuário podem ser retomados ou sincronizados conforme a configuração. Progresso local pendente é enviado depois da reconexão. A fila fica em memória; anterior e próximo percorrem mídias, inclusive pelos comandos da tela bloqueada. No iPhone e iPad, o controle de tela cheia alterna entre ajustar a imagem e preencher a tela, com possível corte nas bordas; a preferência fica no dispositivo e funciona em arquivos locais sem novo download. O zoom não altera a transmissão AirPlay.

O menu de legenda contém a solicitação de geração. Áudio usa um menu separado. [Legendas](subtitles.md) descreve os trabalhos no servidor e a camada HTML.

No iOS, [SharedImports.swift](../../ios/Bjorn%20Client/Bjorn%20Client/SharedImports.swift) e a [Share Extension](../../ios/Bjorn%20Share/ShareViewController.swift) guardam links pendentes no Keychain compartilhado. O app principal remove o pedido após o servidor confirmar o recebimento.

[AirPlayFileServer.swift](../../ios/Bjorn%20Client/Bjorn%20Client/AirPlayFileServer.swift) serve arquivos locais por FlyingFox. A velocidade fica bloqueada em 1× durante AirPlay. A TV precisa alcançar o aparelho pela LAN. A seleção de rede pressupõe IPv4 em `en0`; o overlay HTML não acompanha AirPlay.

As sessões background não garantem, por si só, retomada em toda situação de encerramento pelo sistema. O funcionamento físico e a recuperação precisam ser verificados no dispositivo. Veja o [guia iOS](../../ios/README.md).

O player oferece um botão de transmissão com o seletor AirPlay do sistema e a busca de TVs DLNA pelo servidor da mídia. A TV recebe o arquivo do servidor; ao retomar um vídeo, o servidor prepara uma cópia temporária a partir do quadro-chave mais próximo da posição pedida. O download no iPhone não é usado nesse caminho. O seletor conecta a TV e os controles do player enviam reprodução, pausa e busca; a posição é consultada na TV. Volume, velocidade e seleção de trilhas locais não controlam a TV DLNA. A TV pode recusar comandos. Se recusar pausa durante um vídeo, o Server para a TV e guarda a posição; ao retomar, prepara o vídeo novamente, e o player informa esse comportamento. No teste com a Samsung UN49MU6100, imagem, som e parada funcionaram; a TV recusou pausa pelo UPnP.

A mesma tela Transmitir também lista receptores Bjorn Fire TV encontrados pelo servidor da mídia. O aplicativo Fire TV precisa estar aberto e o servidor precisa estar acessível na mesma rede do receptor. O servidor entrega o arquivo do seu catálogo; um arquivo disponível somente como download no iPhone não é transmitido por esse caminho. Esse destino aparece na lista do Bjorn, não no seletor AirPlay do sistema.

Em Configurações → Armazenamento, iPhone e Mac medem o espaço ocupado pelos arquivos locais e ordenam os downloads por item. No iPhone a medição inclui as pastas de dados do app acessíveis ao processo. A parte de uma transferência que o sistema guarda fora do contêiner pode ficar fora da contagem. A remoção usa o mesmo fluxo de exclusão local da biblioteca.
