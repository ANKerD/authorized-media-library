# Biblioteca pessoal de mídia

Os arquivos ficam exclusivamente no computador que executa o Bjorn Server. Na mesma rede, o iPhone encontra-o por Bonjour/mDNS e transfere diretamente. Fora da rede, o servidor abre um túnel WebSocket persistente de saída para o Cloud Run; o iPhone usa o Cloud Run como relay, sem IP fixo nem porta exposta no Mac.

## Arquitetura

```text
mesma rede: iPhone ── Bonjour/mDNS ──> Bjorn Server ──> pasta de mídia
outra rede: iPhone ── Cloud Run relay ── WebSocket persistente ──> Bjorn Server ──> pasta de mídia
```

O app tenta a rede local primeiro e só usa o relay quando ela não está disponível. Se o computador estiver desligado, os arquivos já baixados continuam disponíveis no iPhone.

## Bjorn Server

Crie uma pasta fora deste repositório com suas mídias autorizadas. Subpastas viram pastas na biblioteca automaticamente; arquivos na raiz ficam em **Sem pasta**. Uma imagem chamada `__thumb__` (por exemplo, `__thumb__.jpg`) numa pasta é a capa dos áudios e vídeos dela e não aparece como item da biblioteca. Sem capa, o cliente gera uma prévia de um frame do vídeo com contraste alto.

Abra [`Bjorn Server.xcodeproj`](bjorn-server/Bjorn%20Server/Bjorn%20Server.xcodeproj) no Xcode e execute o app macOS **Bjorn Server**. Em um checkout local, **Instalar / atualizar daemon** coloca o runtime em `dist/bjorn-server/runtime`, registra um LaunchAgent do usuário, inicia no login e mantém o Bjorn Server ativo mesmo com a janela fechada. Uma instalação distribuída fora do checkout usa `~/Library/Application Support/Bjorn Server/runtime` como fallback. A UI macOS passa a administrar o daemon em `127.0.0.1:8082`; o processo de mídia continua em `0.0.0.0:8081` e anuncia-se automaticamente ao iPhone na mesma rede. Cada servidor tem uma identidade própria; o iPhone descobre todos os servidores na LAN e preserva-os para usar o túnel remoto quando estiverem fora da mesma rede. Não exponha a porta do Mac: o acesso remoto usa uma conexão de saída autenticada.

Após atualizar o código, execute o app macOS e escolha **Instalar / atualizar daemon**; em seguida, use **Reiniciar daemon**. Ele encerra o processo de mídia e inicia a versão nova sem exigir logout. O LaunchAgent mantém o daemon vivo e ele supervisiona o processo de mídia, reiniciando-o após uma queda com espera progressiva. Os logs ficam em `~/Library/Logs/Bjorn Server/`.

> O daemon roda como LaunchAgent do usuário para manter o acesso ao Keychain. O macOS pode restringir pastas protegidas, como `Documentos`, quando acessadas por processos em segundo plano. Para funcionamento sem intervenção, mantenha a biblioteca em uma pasta não protegida pelo TCC (por exemplo `~/Bjorn Media`) ou conceda acesso ao interpretador do Bjorn quando o macOS solicitar.

### Compatibilidade automática com iPhone

O daemon verifica arquivos novos e existentes na pasta de mídia, inclusive os copiados pelo Finder. Após o arquivo ficar estável por pelo menos 10 segundos, processa uma conversão por vez com `ffmpeg` e `ffprobe` instalados no sistema. Vídeos incompatíveis viram MP4; áudio incompatível vira M4A. H.264/HEVC e AAC compatíveis são reaproveitados; os demais codecs são convertidos para H.264/AAC. O MP4 usa `faststart` para streaming.

A saída temporária fica oculta na própria pasta. Antes de publicar o convertido, o daemon verifica duração, quantidade de faixas e decodifica todo o vídeo/áudio para detectar erros. O original exato fica preservado na subpasta `.bjorn-originals`, ao lado do convertido, sem sobrescrever versões já guardadas. Pastas ocultas não entram no catálogo: apenas o convertido fica disponível para download e streaming. No Finder, use `Command + Shift + .` para ver os originais. A mudança é propagada pela sincronização normal; cópias antigas baixadas no celular precisam ser substituídas pelo novo item. Manter as duas versões exige espaço adicional; a conversão pode consumir CPU. O estado aparece na biblioteca do Bjorn Server.

O servidor preserva todas as trilhas de áudio e legendas de texto. Ordena as legendas por português, inglês e demais idiomas, mantendo a ordem original dentro de cada grupo, e marca somente a primeira como padrão. A mesma regra vale para o MP4 e para o manifesto HLS do AirPlay; uma preferência explícita do usuário no player pode substituir o padrão. Antes de publicar o MP4, verifica também os idiomas e a marcação da legenda principal. Arquivos MP4 já compatíveis são remultiplexados se a ordem ou a legenda padrão precisar de ajuste.

Falhas, conflitos de nome e alterações no original durante a conversão preservam o original e mostram um erro. Legendas de texto são convertidas para `mov_text` (estilos ASS/SSA podem mudar); legendas de imagem e múltiplas faixas de vídeo exigem tratamento manual para não descartar conteúdo. Arquivos que falharam são tentados novamente após serem alterados ou ao reiniciar o serviço.

### Fallback remoto pelo Cloud Run

O relay é automático para um Bjorn Client provisionado: o app tenta Bonjour primeiro e consulta o Cloud Run quando a descoberta local falha. O Mac só abre uma conexão WebSocket **de saída**; não exponha a porta `8081` na internet.

#### Configuração inicial do relay

O relay requer uma chave compartilhada. Gere-a uma vez, configure-a no Cloud Run e guarde-a no Keychain do Mac — nunca no repositório:

```bash
export BJORN_SERVER_ID='andisso'
export BJORN_TUNNEL_SECRET="$(openssl rand -hex 32)"
gcloud run deploy authorized-media-library --image=SEU_IMAGE --region=southamerica-east1 --allow-unauthenticated --min-instances=1 --max-instances=1 --timeout=3600 --set-env-vars="BJORN_TUNNEL_SECRET=$BJORN_TUNNEL_SECRET"
```

#### Configuração do Bjorn Server

Abra o Bjorn Server e preencha **URL do Cloud Run**, **ID do servidor** e **Chave do túnel** antes de iniciar. O ID é a identidade pública usada tanto no Bonjour quanto no relay; escolha um valor único com letras minúsculas, números, hífen ou sublinhado (por exemplo, `andisso`). O app salva a URL, ID e pasta em `~/Library/Application Support/Bjorn Server/settings.json` (sem a chave); a chave fica no Keychain do macOS. Em reinicializações futuras basta abrir o Bjorn Server e escolher **Iniciar servidor**. O túnel reconecta automaticamente após uma queda ou reciclagem do Cloud Run, com espera progressiva de 1 a 30 segundos. O endpoint local `/api/health` informa `tunnel_connected` para diagnóstico.

Para configurar uma instalação sem abrir a tela novamente, use o mesmo ID para o Keychain e para as variáveis do processo:

```bash
security add-generic-password -U -s 'Bjorn Server Tunnel' -a "$BJORN_SERVER_ID" -w "$BJORN_TUNNEL_SECRET"
cd bjorn-server
CONTROL_PLANE_URL='https://SEU-RELAY.run.app' \
BJORN_SERVER_ID="$BJORN_SERVER_ID" \
BJORN_TUNNEL_SECRET="$(security find-generic-password -s 'Bjorn Server Tunnel' -a "$BJORN_SERVER_ID" -w)" \
MEDIA_ROOT='/caminho/para/midias' \
python3 bjorn_server.py
```

#### Provisionamento automático do Bjorn Client

O URL oficial do relay já vem como padrão no cliente. Para não pedir chave ao usuário, injete a chave apenas no build pessoal; `Info.plist` usa `$(BJORN_TUNNEL_TOKEN)`, portanto nenhum segredo é versionado:

```bash
export BJORN_TUNNEL_TOKEN="$(security find-generic-password -s 'Bjorn Server Tunnel' -a "$BJORN_SERVER_ID" -w)"
xcodebuild -project 'ios/Bjorn Client/Bjorn Client.xcodeproj' \
  -scheme 'Bjorn Client' -configuration Debug \
  -destination 'platform=iOS,name=SEU_IPHONE' \
  BJORN_TUNNEL_TOKEN="$BJORN_TUNNEL_TOKEN" build
```

Não distribua esse `.app` ou IPA: esse build contém a credencial do relay. Para um cliente não provisionado, mantenha a URL e a chave na tela **Acesso remoto**. Uma vez conectado, ele descobre automaticamente todos os servidores online daquele relay.

#### Verificação

Para detectar downloads incompletos e regressões no HTTP Range, compare os arquivos servidos com os arquivos da biblioteca:

```bash
python3 bjorn-server/check-downloads.py http://localhost:8081 '/caminho/para/midias' 'Nome da pasta'
BJORN_TUNNEL_TOKEN="$(security find-generic-password -s 'Bjorn Server Tunnel' -a "$BJORN_SERVER_ID" -w)" \
  python3 bjorn-server/check-downloads.py "https://SEU-RELAY.run.app/api/tunnel/$BJORN_SERVER_ID" '/caminho/para/midias' 'Nome da pasta'
```

O teste não altera a biblioteca: verifica tamanho e SHA-256 de cada download inteiro e de um range completo, com até quatro transferências simultâneas. Pelo relay, transfere duas vezes o conteúdo da pasta e pode gerar cobrança de tráfego. Isso valida o transporte, não substitui a reprodução no iPhone real.

Com o Bjorn Server iniciado, confirme que o Cloud Run enxerga o túnel e consegue buscar a biblioteca. O retorno deve conter o seu ID e uma resposta JSON da biblioteca:

```bash
curl --get --data-urlencode "token=$(security find-generic-password -s 'Bjorn Server Tunnel' -a "$BJORN_SERVER_ID" -w)" \
  'https://SEU-RELAY.run.app/api/tunnels'
curl --get --data-urlencode "token=$(security find-generic-password -s 'Bjorn Server Tunnel' -a "$BJORN_SERVER_ID" -w)" \
  "https://SEU-RELAY.run.app/api/tunnel/$BJORN_SERVER_ID/api/library"
```

No Bjorn Server, informe uma URL de vídeo, Short ou playlist pública/não listada do YouTube no campo **YouTube** e escolha **Baixar vídeo ou playlist**. O app executa `yt-dlp` localmente; os arquivos ficam na pasta de mídia escolhida e entram na biblioteca automaticamente. Caso o YouTube exija confirmação, selecione na UI um perfil Chrome dedicado com uma conta secundária; o daemon lê os cookies localmente, sem exportá-los ou salvá-los na configuração. Falhas de playlist ficam visíveis na UI e podem ser reenviadas com **Tentar novamente**.

Em **Organizar biblioteca**, caminhos são sempre relativos à raiz da biblioteca: crie `Clássicos/Mozart` para criar pastas e subpastas, ou mova `arquivo.mp4` para `Clássicos`. O daemon bloqueia caminhos que escapem da raiz configurada.

## Bjorn Client (iOS)

Não é preciso preencher nada em **Configurações** para a rede local: o app encontra o Bjorn Server automaticamente por Bonjour. O campo de servidor manual é uma alternativa para VPNs ou redes que bloqueiam multicast. Um build provisionado também usa o Cloud Run automaticamente quando Bonjour não encontra um servidor; builds sem chave continuam podendo configurar **Acesso remoto** manualmente. O aplicativo baixa arquivos de vídeo e áudio diretamente na LAN, ou através do relay autenticado. O diretório [`ios/`](ios/README.md) descreve as limitações de tarefas em background.
