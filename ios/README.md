# Bjorn Mobile

Abra [`Bjorn Client.xcodeproj`](Bjorn%20Client/Bjorn%20Client.xcodeproj) no Xcode e execute o esquema **Bjorn Mobile** em um simulador ou iPhone. O projeto já inclui os modos de segundo plano para *Background fetch* e *Background processing*. Com o Bjorn Server aberto na mesma rede, o app o encontra automaticamente por Bonjour/mDNS. Em um build pessoal, injete `BJORN_TUNNEL_TOKEN` durante o build para habilitar o fallback automático via Cloud Run quando Bonjour/mDNS falhar; o token não é salvo no projeto. Builds sem token podem configurar em **Acesso remoto** uma ou mais URLs do Cloud Run e a chave do túnel; a descoberta local continua sendo a prioridade. O guia completo de configuração e verificação está no [README principal](../README.md#fallback-remoto-pelo-cloud-run).

## Bjorn Desktop

O [Bjorn Desktop](Bjorn%20Desktop/Bjorn%20Desktop.xcodeproj) é outro app, com bundle próprio e cache independente. Ele é um cliente — não confundir com o **Bjorn Server**, que administra e serve a pasta de mídia. O alvo é iPad e Mac Catalyst, reutilizando as mesmas telas e a mesma camada de rede do Bjorn Mobile: descoberta Bonjour, relay Cloud Run, downloads offline, fila, sincronização e player.

```bash
xcodebuild -project 'ios/Bjorn Desktop/Bjorn Desktop.xcodeproj' \
  -scheme 'Bjorn Desktop' \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  build
```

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

O `URLSession` em background permite ao iOS continuar ou retomar transferências a critério do sistema; não há garantia de prazo nem execução contínua. A cota é opcional e bloqueia novos downloads que a excedam, sem apagar arquivos para abrir espaço. O cache fica fora do iCloud e dos backups. A remoção manual é respeitada; a expiração automática ocorre 12 horas após concluir a reprodução.

Ao abrir uma mídia não baixada, o app inicia streaming e prioriza o download. Ao concluir, o mesmo `AVPlayer` troca para o arquivo local, preservando posição, velocidade e pausa. Downloads HTTP inválidos ou incompletos não são publicados no cache. Se o servidor estiver offline, a biblioteca permanece visível e arquivos locais continuam disponíveis; atualização do app não deve remover o cache. AirPlay utiliza o seletor nativo e a sessão de áudio de reprodução em segundo plano.

### Verificação de áudio local

Regressão de áudio local: `python3 ios/check-audio-playback.py '/caminho/para/audio.m4a'` compila e executa o medidor e a instalação do tap extraídos do código de produção. Verifica inicialização do armazenamento, retenção do medidor e avanço do player com seek inicial, sem servidor. A reprodução do teste é silenciada; a saída de som e o AirPlay ainda exigem conferência no iPhone.

Sem argumento, gera um WAV temporário de três segundos. O workflow **Local audio playback** executa esse teste em pushes e pull requests que alteram o iOS.

### AirPlay para TV

Na rede local, o botão de TV do Bjorn prepara `/api/airplay/{id}/index.m3u8`. O servidor usa ffmpeg para HLS H.264/AAC, publica segmentos atomicamente e guarda o resultado em `.bjorn-airplay`, fora do catálogo, sem substituir o original ou o download offline. O catálogo fornece `airplay_base` com o IPv4 da rota padrão: o receptor não deve receber o endereço USB/link-local resolvido pelo iPhone. Alterações no tamanho ou na data do arquivo invalidam a versão preparada. A primeira conversão pode demorar; as seguintes reutilizam os segmentos. Ao retomar, o player espera pelo segmento da posição salva, com limite de três minutos e mensagem de erro.

Validação de 10/10/2026: MP4 direto ficou em espera na Samsung; HLS no Safari do Mac buscou segmentos pelo IP da própria TV, e o usuário confirmou movimento e som. O endpoint integrado passou por seis leituras concorrentes, decodificação H.264/AAC, rejeição de nomes inválidos e comparação byte a byte do download MP4. O iPhone registrou saída externa ativa e avanço de Rohan por mais de três minutos; confirmação visual desta versão do Bjorn ainda pendente.

O menu **Áudio e legendas** (balão de legendas) fica ao lado do título e nos controles em tela cheia. Usa a seleção nativa do AVPlayer, sem reiniciar a mídia, e permite desativar as legendas. A preferência de idioma é salva; o padrão de legendas é português do Brasil, se disponível. Os nomes de faixas do MP4 também são lidos, incluindo o metadado `Brazil`, que distingue as duas trilhas portuguesas de Rohan. Os quatro MKVs originais têm uma faixa de áudio japonesa e 34 legendas, todas preservadas nos MP4s. Não existe dublagem portuguesa nesses arquivos.

O HLS publica um manifesto mestre com todas as trilhas de áudio e legendas de texto WebVTT, sincronizadas ao timestamp do vídeo. O áudio principal continua multiplexado com o vídeo; alternativas são rendições separadas. Legendas não são queimadas na imagem. A versão do cache muda para impedir a reutilização do HLS anterior sem trilhas. Validação local: o código de seleção do app foi executado com MP4 offline e HLS, selecionou PT-BR, desativou/reativou legendas e manteve avanço da reprodução. Uma amostra sintética com dois áudios confirmou as duas opções nativas e a troca entre elas. A apresentação e a troca de trilhas na Samsung ainda exigem conferência no receptor.

Limites atuais desse caminho: apenas rede local; o túnel continua com MP4 autenticado. Áudios HLS são AAC estéreo; legendas de imagem exigem conversão manual e geram erro, não são descartadas. As faixas originais permanecem no MP4. O cache HLS não tem limpeza automática e depende do servidor ligado, mesmo se o MP4 estiver baixado no celular.

No iOS 26+, `AVRoutingPlaybackArbiter` indica explicitamente o `AVPlayer` atual como fonte preferida para vídeo externo. Se o espelhamento já estiver ativo, `usesExternalPlaybackWhileExternalScreenIsActive = true` permite ao iOS sair dele durante a reprodução e transmitir o vídeo dedicado. O app não captura nem transmite sua interface; a confirmação de saída dedicada e enquadramento na Samsung continua pendente.

No iOS, a superfície de vídeo em tela cheia usa `AVPlayerViewController`, com controles nativos ocultos e os controles do Bjorn sobrepostos. O controlador permanece associado ao mesmo `AVPlayer` durante as atualizações da interface. Em 10/10/2026, o usuário confirmou vídeo e som do teste H264 AAC na Samsung pelo Bjorn, após a correção `2fa07a3`. Pausa, avanço, tela bloqueada e outros vídeos da biblioteca ainda precisam de confirmação no receptor.

No iPhone/iPad, vídeos configuram a sessão `.playback` com política `.longFormVideo`; músicas e podcasts usam `.longFormAudio`. O `Info.plist` declara `AVInitialRouteSharingPolicy = LongFormVideo`. Priorizar TVs no seletor não substitui essa configuração da sessão. Falhas ao configurar a saída são exibidas, não ignoradas.

Inicie a mídia e use o botão AirPlay do player para selecionar a TV/Apple TV. A saída solicita `resizeAspect`: mantém o aspect ratio original da mídia, sem zoom, corte ou distorção, independentemente da viewport do iPhone. Vídeos com proporção diferente da TV podem ter barras legítimas; barras gravadas no arquivo também permanecem. O player solicita continuidade em segundo plano; é possível abrir outro app ou bloquear o iPhone sem encerrar a transmissão. Não force o encerramento do Bjorn. Ligações, outro app assumindo o áudio e perda da conexão podem interromper a reprodução.

Validação em aparelho real: reproduzir um vídeo horizontal em uma TV AirPlay, manter o iPhone em retrato, abrir outro app e bloquear/desbloquear a tela; confirmar imagem e áudio na TV, controles da tela bloqueada e retorno ao player. Repetir com um arquivo local e streaming, incluindo o término do download durante a transmissão. O simulador e o build não comprovam esse comportamento no receptor.

O botão do app usa a transmissão nativa de vídeo do AVPlayer. Não há uma segunda cena externa competindo pelo mesmo player. Ao abrir o seletor, se houver conexão com o servidor, o app prepara a URL HTTP antes da escolha da TV, preservando posição e pausa. Isso também vale para o próximo item durante AirPlay. O download local permanece intacto. Não há troca de fonte durante a negociação da rota ou quando o download termina com AirPlay ativo; ao desconectar, o player volta à cópia local, se disponível. Cancelar o seletor pode manter o streaming da mídia atual até trocar de item. Sem servidor, a cópia local continua disponível, mas seu AirPlay na Samsung ainda não foi validado. Barras gravadas no vídeo ou impostas pela proporção da TV não são removidas.

O daemon prepara MP4/M4A com `faststart` e converte codecs incompatíveis, preservando o original em `.bjorn-originals` (oculto do catálogo). O túnel respeita o intervalo de bytes solicitado pelo player, sem truncá-lo. O relay e o daemon usam uma janela de quatro blocos de 64 KiB por transferência e cancelamento explícito: um consumidor parado não pode bloquear os demais. Atualize os dois componentes juntos para habilitar esse controle de fluxo.
