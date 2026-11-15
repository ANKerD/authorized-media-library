# Bjorn Mobile

Abra [`Bjorn Client.xcodeproj`](Bjorn%20Client/Bjorn%20Client.xcodeproj) no Xcode e execute **Bjorn Mobile**. Bonjour descobre a rede local; em **Configurações → Acesso remoto**, cadastre os endereços privados dos servidores no Tailscale, um por linha. Sincronização ocorre diretamente com cada servidor. Não é necessário token Google. Veja o [guia de configuração e migração](../bjorn-server/TAILSCALE.md).

## Bjorn Desktop

No player de vídeo, **Expandir vídeo na janela** ocupa a área interna do Bjorn sem ativar a tela cheia do macOS. Use **Esc** ou o botão de sair para voltar; a fila lateral pode ser mostrada ou ocultada na visualização normal.

O [Bjorn Desktop](Bjorn%20Desktop/Bjorn%20Desktop.xcodeproj) tem bundle e cache independentes. É um cliente para iPad e Mac Catalyst, não o administrador Bjorn Server. Compartilha telas e rede com o Mobile: Bonjour, servidores privados Tailscale, downloads, fila, sincronização e player.

```bash
xcodebuild -project 'ios/Bjorn Desktop/Bjorn Desktop.xcodeproj' \
  -scheme 'Bjorn Desktop' \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath dist/bjorn-desktop-build.noindex \
  build
```

Após executar uma build local, desregistre seu aplicativo do Launch Services, como descrito em [artefatos locais](../dist/README.md). Use a instalação em `/Applications` no dia a dia para evitar entradas duplicadas no Spotlight.

## App-âncora de confiança

O mesmo projeto também pode gerar um app mínimo e separado para manter o perfil Apple Development confiável no iPhone se o Bjorn Client precisar ser removido. Ele não acessa mídia nem rede:

```bash
xcodebuild -project 'ios/Bjorn Client/Bjorn Client.xcodeproj' \
  -scheme 'Bjorn Mobile' -configuration Debug \
  -destination 'platform=iOS,name=SEU_IPHONE' -allowProvisioningUpdates \
  PRODUCT_BUNDLE_IDENTIFIER='com.SEUDOMINIO.Bjorn-Trust-Anchor' \
  PRODUCT_NAME='Bjorn Trust' \
  OTHER_SWIFT_FLAGS='$(inherited) -D TRUST_ANCHOR' build
```

O `URLSession` em background permite ao iOS continuar ou retomar transferências a critério do sistema; não há garantia de prazo nem execução contínua. A cota é opcional e bloqueia novos downloads que a excedam, sem apagar arquivos para abrir espaço. Os downloads ficam em Application Support, fora do iCloud e dos backups, e permanecem até a remoção manual. Concluir a reprodução, remover a mídia do servidor ou alterar sua versão não apaga a cópia local.

Ao abrir áudio ou vídeo não baixado, o app reproduz por streaming sem iniciar um download. O botão de download salva o arquivo para uso offline. Se um download solicitado terminar durante a reprodução, o player pode passar ao arquivo local, preservando posição e pausa. Downloads HTTP inválidos ou incompletos não são publicados no cache. Se o servidor estiver offline, a biblioteca permanece visível e arquivos locais continuam disponíveis; atualização do app não deve remover o cache. AirPlay utiliza o seletor nativo e a sessão de áudio de reprodução em segundo plano.

### Verificação de áudio local

Regressão de áudio local: `python3 ios/check-audio-playback.py '/caminho/para/audio.m4a'` compila e executa o início de reprodução extraído do código de produção. Verifica avanço do player com seek inicial, mídia concluída e seek interrompido, sem servidor. A reprodução do teste é silenciada; a saída de som e o AirPlay ainda exigem conferência no iPhone.

Sem argumento, gera um WAV temporário de três segundos. O workflow **Local audio playback** executa esse teste em pushes e pull requests que alteram o iOS.

### AirPlay para TV

Na rede local, o botão de TV do Bjorn prepara `/api/airplay/{id}/index.m3u8`. O servidor usa ffmpeg para HLS H.264/AAC, publica segmentos atomicamente e guarda o resultado em `.bjorn-airplay`, fora do catálogo, sem substituir o original ou o download offline. O catálogo fornece `airplay_base` com o IPv4 da rota padrão: o receptor não deve receber o endereço USB/link-local resolvido pelo iPhone. Alterações no tamanho ou na data do arquivo invalidam a versão preparada. A primeira conversão pode demorar; as seguintes reutilizam os segmentos. Ao retomar, o player espera pelo segmento da posição salva, com limite de três minutos e mensagem de erro.

Validação de 10/10/2026: MP4 direto ficou em espera na Samsung; HLS no Safari do Mac buscou segmentos pelo IP da própria TV, e o usuário confirmou movimento e som. O endpoint integrado passou por seis leituras concorrentes, decodificação H.264/AAC, rejeição de nomes inválidos e comparação byte a byte do download MP4. O iPhone registrou saída externa ativa e avanço de Rohan por mais de três minutos; confirmação visual desta versão do Bjorn ainda pendente.

O menu **Áudio e legendas** (balão de legendas) fica ao lado do título e nos controles em tela cheia. Usa a seleção nativa do AVPlayer, sem reiniciar a mídia, e permite desativar as legendas. A preferência de idioma é salva; o padrão de legendas é português do Brasil, se disponível. Os nomes de faixas do MP4 também são lidos, incluindo o metadado `Brazil`, que distingue as duas trilhas portuguesas de Rohan. Os quatro MKVs originais têm uma faixa de áudio japonesa e 34 legendas, todas preservadas nos MP4s. Não existe dublagem portuguesa nesses arquivos.

O HLS publica um manifesto mestre com todas as trilhas de áudio e legendas de texto WebVTT, sincronizadas ao timestamp do vídeo. O áudio principal continua multiplexado com o vídeo; alternativas são rendições separadas. Legendas não são queimadas na imagem. A versão do cache muda para impedir a reutilização do HLS anterior sem trilhas. Validação local: o código de seleção do app foi executado com MP4 offline e HLS, selecionou PT-BR, desativou/reativou legendas e manteve avanço da reprodução. Uma amostra sintética com dois áudios confirmou as duas opções nativas e a troca entre elas. A apresentação e a troca de trilhas na Samsung ainda exigem conferência no receptor.

Limites atuais desse caminho: HLS para AirPlay apenas na rede local; o acesso privado usa MP4 direto. A TV precisa alcançar o servidor, não basta o iPhone ter Tailscale. Áudios HLS são AAC estéreo; legendas de imagem exigem conversão manual e geram erro, não são descartadas. As faixas originais permanecem no MP4. O cache HLS não tem limpeza automática e depende do servidor ligado, mesmo se o MP4 estiver baixado no celular.

No iOS 26+, `AVRoutingPlaybackArbiter` indica explicitamente o `AVPlayer` atual como fonte preferida para vídeo externo. Se o espelhamento já estiver ativo, `usesExternalPlaybackWhileExternalScreenIsActive = true` permite ao iOS sair dele durante a reprodução e transmitir o vídeo dedicado. O app não captura nem transmite sua interface; a confirmação de saída dedicada e enquadramento na Samsung continua pendente.

No iOS, a superfície de vídeo em tela cheia usa `AVPlayerViewController`, com controles nativos ocultos e os controles do Bjorn sobrepostos. O controlador permanece associado ao mesmo `AVPlayer` durante as atualizações da interface. Em 10/10/2026, o usuário confirmou vídeo e som do teste H264 AAC na Samsung pelo Bjorn, após a correção `2fa07a3`. Pausa, avanço, tela bloqueada e outros vídeos da biblioteca ainda precisam de confirmação no receptor.

No iPhone/iPad, vídeos configuram a sessão `.playback` com política `.longFormVideo`; músicas e podcasts usam `.longFormAudio`. O `Info.plist` declara `AVInitialRouteSharingPolicy = LongFormVideo`. Priorizar TVs no seletor não substitui essa configuração da sessão. Falhas ao configurar a saída são exibidas, não ignoradas.

Músicas e podcasts mantêm a fonte local/streaming normal ao abrir o AirPlay; a preparação HLS e troca de fonte são exclusivas de vídeo. O visualizador psicodélico e seu processamento de áudio foram removidos; a tela de áudio é estática. A confirmação de som na Samsung, incluindo troca de vídeo para música sem desconectar, exige teste no receptor.

Ao sair do AirPlay, tanto a mudança de rota de áudio quanto a mudança de reprodução externa podem iniciar a recuperação. O app ignora eventos de players antigos, invalida preparações pendentes e recria o player com a fonte normal, preservando posição e pausa. Se o usuário escolher outra mídia durante essa recuperação, a escolha mais recente prevalece e também recebe um player novo. Um `AVPlayer` em estado de falha não é reutilizado. A sequência conectar → desconectar → reproduzir outra mídia ainda exige confirmação na TV real.

Durante AirPlay (inclusive a preparação), a velocidade fica entre 0,5× e 2×: o slider limita seu intervalo, os atalhos acima de 2× ficam desabilitados e alterações acima de 2× feitas pelo controle nativo são corrigidas. Fora do AirPlay, o limite continua em 4×. Trata-se de uma proteção adotada após engasgos relatados no receptor Samsung; não é uma afirmação de limite universal do protocolo. Reprodução de vídeo e áudio em aparelhos independentes ainda não está implementada.

Inicie a mídia e use o botão AirPlay do player para selecionar a TV/Apple TV. A saída solicita `resizeAspect`: mantém o aspect ratio original da mídia, sem zoom, corte ou distorção, independentemente da viewport do iPhone. Vídeos com proporção diferente da TV podem ter barras legítimas; barras gravadas no arquivo também permanecem. O player solicita continuidade em segundo plano; é possível abrir outro app ou bloquear o iPhone sem encerrar a transmissão. Não force o encerramento do Bjorn. Ligações, outro app assumindo o áudio e perda da conexão podem interromper a reprodução.

Validação em aparelho real: reproduzir um vídeo horizontal em uma TV AirPlay, manter o iPhone em retrato, abrir outro app e bloquear/desbloquear a tela; confirmar imagem e áudio na TV, controles da tela bloqueada e retorno ao player. Repetir com um arquivo local e streaming, incluindo o término do download durante a transmissão. O simulador e o build não comprovam esse comportamento no receptor.

O botão do app usa a transmissão nativa de vídeo do AVPlayer. Não há uma segunda cena externa competindo pelo mesmo player. Ao abrir o seletor, o app prepara a URL HTTP antes da escolha da TV, preservando posição e pausa. Para vídeos baixados, o próprio iPhone entrega o arquivo com FlyingFox, HEAD e Range, pela interface Wi-Fi: somente uma rota aleatória para a mídia atual, sem expor o diretório de downloads. Ao alterar a velocidade, entrega HLS gerado sob demanda em trechos de 2 segundos do original: uma exportação por vez, sem processar além da posição + 10 segundos, cache próximo do ponto atual e descarte dos MP4 temporários após fragmentá-los. As trilhas de áudio são rendições HLS; legendas 3GPP/mov_text são WebVTT retimadas, e formatos não suportados geram erro explícito. Saltos podem aguardar buffering. O download local permanece intacto. Ao desconectar, o player volta à cópia local, se disponível, e encerra o servidor temporário. Sem Bjorn Server, a cópia local pode ser entregue pela mesma rede Wi-Fi da TV; esse caminho ainda precisa de confirmação na Samsung. Barras gravadas no vídeo ou impostas pela proporção da TV não são removidas.

O daemon prepara MP4/M4A com `faststart` e converte codecs incompatíveis, preservando o original em `.bjorn-originals` (oculto do catálogo). O cliente usa HTTP Range diretamente no servidor, por Bonjour ou Tailscale; não há relay Google no caminho.

## Instalação e atualização no iPhone

As abas são Biblioteca, Player e Configurações. Player reúne o vídeo/áudio em reprodução e a fila atual; abrir uma mídia leva a essa aba. A mesma fila é usada pelos controles de reprodução e pela lista em tela cheia.

No menu de um vídeo ou no botão de legendas do Player, escolha Gerar legendas. É possível solicitar falas, textos presentes na imagem ou ambos, em português ou inglês, e acompanhar fila, processamento e erro. A tarefa continua no Bjorn Server ao fechar a tela. Para vídeos com dublagens e sem marcação de trilha original, escolha o idioma original; o servidor recusa adivinhar entre idiomas diferentes. As falas usam Whisper e a tradução usa Ollama.

A tradução da imagem usa Apple Vision, fornecido por PyObjC no servidor Mac, e um modelo visual instalado no Ollama. A análise amostra dois quadros por segundo, reconhece textos e protege regiões de textos, rostos e pessoas. O modelo retorna somente dados validados: tradução e aproximações de fonte, cor, peso e inclinação. Uma camada HTML local no WKWebView posiciona os textos acima, abaixo, ao lado ou na diagonal, sem sobrepor as regiões detectadas nem outras traduções. Na falta de espaço, usa a faixa externa reservada sob o vídeo. A fonte original não é reconstruída: há aproximação com fontes do sistema; aparições inferiores a meio segundo podem escapar da amostragem. Essa função é Beta.

As faixas visuais ficam em `.bjorn-visual/` ao lado do vídeo, sem alterar sua imagem. São baixadas para Application Support do cliente e acompanham a reprodução offline, com botão para ocultá-las. O HTML usa `textContent`, estilos limitados e CSP sem conexões externas; texto do vídeo/modelo nunca vira HTML executável. A revisão da mídia impede reaproveitar uma tradução em um vídeo substituído. No AirPlay, as legendas nativas das falas continuam disponíveis, mas a camada HTML visual aparece somente no player local do iPhone/Mac.

Para receber atualizações pelo TestFlight, use somente o grupo interno Equipe, com atualizações automáticas ativadas no TestFlight do iPhone. Gere novas builds com `python3 distribution/testflight.py --upload`, confirme o processamento e a disponibilidade no grupo. Atualize por cima da instalação existente, preservando bundle ID, equipe e downloads; não desinstale o app.

Cada build do TestFlight expira 90 dias após o upload. O job local publica outra build a cada sete dias, usando o último upload aceito como referência. O iPhone precisa se conectar à internet para receber essa atualização antes do vencimento; não há instalação TestFlight com validade ilimitada offline.

Instale o agendamento neste Mac com `bash distribution/install-testflight-cron.sh`. Ele usa o launchd, sem Codex, e executa `distribution/testflight.py --scheduled` a cada hora e no login. O prazo de sete dias fica em `~/Library/Application Support/Bjorn Releases/testflight.json`. O contador persistente reserva builds antes do envio, inclusive em falhas, sem criar commits vazios. Um lock impede execuções simultâneas. Falhas de publicação não avançam a data do último upload e geram notificação local; o job tenta novamente na hora seguinte. Logs: `~/Library/Logs/Bjorn Releases/testflight.log` e `dist/testflight/{archive,upload}.log`. O status `UPLOAD_ACCEPTED` confirma apenas o envio; o processamento e a distribuição automática ao grupo interno Equipe continuam na Apple.

O Mac precisa estar ligado, com sessão iniciada, internet e conta Apple autenticada no Xcode. O agendamento de calendário retoma verificações após o repouso. Para disparar a verificação, use `launchctl kickstart gui/$(id -u)/com.andisodantas.bjorn-testflight-renewal`. Para parar, use `launchctl bootout gui/$(id -u)/com.andisodantas.bjorn-testflight-renewal` e mova o plist de `~/Library/LaunchAgents/` para fora dessa pasta. A automação anterior do Codex deve permanecer desativada.

O antigo LaunchAgent `com.andisodantas.bjorn-mobile-renewal` e `refresh-mobile.sh` foram removidos: instalavam builds de desenvolvimento sobre o TestFlight e podiam restaurar um perfil de apenas sete dias. Em Macs com o agente antigo instalado, remova-o do launchd com `launchctl bootout gui/$(id -u)/com.andisodantas.bjorn-mobile-renewal` e mova seu plist de `~/Library/LaunchAgents/` para fora dessa pasta.

Para recuperar o iPhone cadastrado do proprietário sem depender da instalação manual no TestFlight, exporte o archive assinado com `xcodebuild -exportArchive`, método `release-testing`, equipe `5CPG4K9HB5` e assinatura automática. Antes da instalação direta, confira os perfis do app e da extensão: UDID autorizado, mesma equipe, `get-task-allow=false` e pelo menos 180 dias de validade tanto nos perfis quanto no certificado. Instale com `devicectl device install app`, sem desinstalar, e confirme abertura e preservação dos arquivos. Essa distribuição Ad Hoc não é enviada para revisão da Apple.

A instalação direta confirmada fica registrada no Mac em `~/Library/Application Support/Bjorn Mobile/registered-installation.json`, incluindo build, URL do bundle no aparelho e validade. O mesmo job local executa `distribution/renew-registered-iphone.py`, que verifica a menor validade de perfil/certificado e renova quando restam 60 dias. Quando há um archive assinado mais novo da versão atual, tenta instalar também após o envio e nas verificações horárias. Só atualiza diretamente se a URL instalada ainda corresponder ao registro: uma troca pelo TestFlight ou por outro instalador não pode ser sobrescrita. Exportações de renovação têm no máximo uma tentativa por dia; indisponibilidade do aparelho é verificada novamente na próxima hora. Mac e iPhone precisam se conectar antes do vencimento. A primeira abertura de uma build Ad Hoc exige acesso à internet para a verificação de assinatura da Apple.

## Compartilhar links do YouTube e torrents

Também aceita magnet BitTorrent v1 (`urn:btih`) e URLs HTTP(S) terminando em `.torrent`. Envie pelo menu Compartilhar do celular ou pelo campo de link do Bjorn Server. Torrents entram na mesma fila persistente, com tentativas e DLQ; não são executados como links do YouTube. Requer `aria2c` no Mac (`brew install aria2`). O destino é `Torrents/<identificador>/<arquivos do torrent>`. A transferência ocorre numa pasta oculta e só publica arquivos concluídos. Interrupções preservam os dados parciais para retomada. Não sobrescreve arquivos existentes nem executa conteúdo baixado. Upload aos peers pode ocorrer durante a transferência; seeding após conclusão fica desabilitado. Use apenas conteúdo que você tem autorização para distribuir/baixar. O suporte de aria2 a magnets é v1, não v2 puro.

No YouTube, Brave ou Safari, use Compartilhar → Bjorn (ative em Mais se necessário). A extensão mostra o link recebido, sem campo de texto ou configuração de servidor. Toque em “Adicionar à fila” para confirmar; depois ela grava o link na caixa de saída compartilhada com o Mobile e mostra sucesso ou erro, sem fechar automaticamente. Não depende de rede para receber o link. Usa Keychain Sharing no grupo padrão do Mobile; cada pedido tem UUID próprio, sem sobrescrever os demais. App e extensão devem ser assinados com o mesmo grupo de acesso.

Ao abrir o Mobile, a sincronização existente envia os pedidos por `POST /api/import/youtube`, usando os servidores já descobertos/configurados. O pedido fica vinculado ao primeiro servidor escolhido (ordem estável por ID), sem trocar de destino em uma falha. Somente uma resposta 202 com o mesmo UUID remove a cópia local; timeout, servidor antigo ou indisponível mantêm o pedido pendente. O servidor deduplica por UUID, inclusive após reinícios. O iOS não garante execução contínua em segundo plano: depois de compartilhar, abra o Mobile para garantir o envio; enquanto ativo, ele tenta a cada sincronização. Não é necessário manter o Mobile aberto durante o download no servidor.

O servidor persiste os pedidos em `shared_imports`, no SQLite `.bjorn-sync.sqlite3` da biblioteca. Processa um por vez, sem competir com uma importação manual ativa. Falhas têm três tentativas (esperas de 30 e 120 segundos), depois ficam na DLQ com URL, erro e contagem. Pedidos interrompidos por reinício voltam à fila. A seção “Links compartilhados” do Bjorn Server mostra até 200 registros recentes e permite tentar novamente os da DLQ; a lista completa permanece no banco. Administração local: `GET /api/admin/imports` e `POST /api/admin/imports/{uuid}/retry`, porta 8082.

Os compartilhamentos também são deduplicados por URL canônica: o mesmo ID de vídeo em `watch`, `youtu.be`, `shorts` ou `live` vira um único pedido, ignorando parâmetros de compartilhamento. Links com `list` representam a playlist inteira, independentemente do vídeo selecionado. Um índice único no SQLite impede duplicações concorrentes; a migração consolida pedidos antigos equivalentes, preferindo os concluídos. Isso vale também para pedidos concluídos e na DLQ: reenviar não reinicia o download; para repetir, use o download manual ou a ação de tentar novamente da DLQ.

Vídeos avulsos ficam em `Shared`; playlists em `Shared/<nome da playlist>`. Os clientes recebem o resultado pela sincronização normal. Reimportar a mesma playlist segue a regra existente de substituir os arquivos anteriores; repetir uma execução interrompida pode refazer o download. O endpoint depende do isolamento da rede privada, assim como as demais APIs de mídia; não exponha a porta 8081 publicamente.
