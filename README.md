# Biblioteca pessoal de mídia

> Arquitetura atual: Bonjour na LAN e Tailscale fora dela, com sincronização SQLite no Bjorn Server. Veja [configuração e migração](bjorn-server/TAILSCALE.md).

Os arquivos ficam no computador que executa o Bjorn Server. Na mesma rede, o cliente encontra-o por Bonjour/mDNS. Fora dela, conecta ao endereço privado configurado no Tailscale, sem abrir portas no roteador.

## Arquitetura

Veja a [visão geral e a documentação de cada componente](docs/architecture/README.md).
A documentação acompanha as mudanças de arquitetura no mesmo commit.

```mermaid
flowchart LR
    Clients["Clientes Bjorn"] <-->|"HTTP por rede local ou Tailscale"| Server["Bjorn Server"]
    Server --> Library["Biblioteca no disco e SQLite"]
    Clients --> Offline["Arquivos locais para uso offline"]
```

O Bjorn Server pausa transferências em conexões que o macOS classifica como caras (como Personal Hotspot), em Modo de Economia de Dados ou sem conexão disponível. Downloads ativos aguardam uma rede liberada; pedidos pendentes permanecem na fila. Para links de áudio e vídeo, é possível confirmar a consulta da playlist e autorizar cada item individualmente na rede atual; em rede não tarifada e sem restrições, a fila baixa automaticamente. O envio direto de mídia na rede local, inclusive entre Mac e iPhone no hotspot, continua disponível; conexões roteadas ou por VPN e atualizações do servidor permanecem bloqueadas. A reprodução no próprio Mac também continua disponível. A detecção depende da classificação do macOS: para hotspots não reconhecidos, ative o Modo de Economia de Dados nessa rede. Use o app nativo para iniciar o daemon; sem o monitor de rede ativo, o daemon macOS mantém as transferências bloqueadas.

O app tenta Bonjour primeiro e depois os servidores privados configurados. Se o computador estiver desligado, a lista permanece e os arquivos já baixados continuam disponíveis.

## Bjorn Server

Crie uma pasta fora deste repositório com suas mídias autorizadas. Subpastas viram pastas na biblioteca automaticamente; arquivos na raiz ficam em **Sem pasta**. Uma imagem chamada `__thumb__` (por exemplo, `__thumb__.jpg`) numa pasta é a capa dos áudios e vídeos dela e não aparece como item da biblioteca. Sem capa, o cliente gera uma prévia de um frame do vídeo com contraste alto.

Abra [`Bjorn Server.xcodeproj`](bjorn-server/Bjorn%20Server/Bjorn%20Server.xcodeproj) no Xcode e execute o app macOS **Bjorn Server**. Em um checkout local, **Instalar / atualizar daemon** coloca o runtime em `dist/bjorn-server/runtime`, registra um LaunchAgent do usuário, inicia no login e mantém o Bjorn Server ativo mesmo com a janela fechada. Uma instalação distribuída fora do checkout usa `~/Library/Application Support/Bjorn Server/runtime` como fallback. A UI macOS administra o daemon em `127.0.0.1:8082`; o processo de mídia usa `0.0.0.0:8081` e anuncia-se na rede local. Cada servidor tem identidade própria. Os clientes preferem Bonjour e usam a lista persistente de endereços privados Tailscale fora da LAN, sem separar as bibliotecas na navegação. Não abra portas no roteador; restrinja o acesso Tailscale à porta TCP 8081.

Após atualizar o código, execute o app macOS e escolha **Instalar / atualizar daemon**; em seguida, use **Reiniciar daemon**. Ele encerra o processo de mídia e inicia a versão nova sem exigir logout. O LaunchAgent mantém o daemon vivo e ele supervisiona o processo de mídia, reiniciando-o após uma queda com espera progressiva. Os logs ficam em `~/Library/Logs/Bjorn Server/`.

> O daemon roda como LaunchAgent do usuário. O macOS pode restringir pastas protegidas, como `Documentos`, quando acessadas por processos em segundo plano. Para funcionamento sem intervenção, mantenha a biblioteca em uma pasta não protegida pelo TCC (por exemplo `~/Bjorn Media`) ou conceda acesso ao interpretador do Bjorn quando o macOS solicitar.

### Compatibilidade automática com iPhone

O daemon verifica arquivos novos e existentes na pasta de mídia, inclusive os copiados pelo Finder. Após o arquivo ficar estável por pelo menos 10 segundos, processa uma conversão por vez com `ffmpeg` e `ffprobe` instalados no sistema. Vídeos incompatíveis viram MP4; áudio incompatível vira M4A. H.264/HEVC e AAC compatíveis são reaproveitados; os demais codecs são convertidos para H.264/AAC. O MP4 usa `faststart` para streaming.

A saída temporária fica oculta na própria pasta. Antes de publicar o convertido, o daemon verifica duração, quantidade de faixas e decodifica todo o vídeo/áudio para detectar erros. O original exato fica preservado na subpasta `.bjorn-originals`, ao lado do convertido, sem sobrescrever versões já guardadas. Pastas ocultas não entram no catálogo: apenas o convertido fica disponível para download e streaming. No Finder, use `Command + Shift + .` para ver os originais. A mudança é propagada pela sincronização normal; cópias antigas baixadas no celular precisam ser substituídas pelo novo item. Manter as duas versões exige espaço adicional; a conversão pode consumir CPU. O estado aparece na biblioteca do Bjorn Server.

O servidor preserva todas as trilhas de áudio e legendas de texto. Mantém como áudio principal a faixa marcada como padrão no arquivo de entrada, ou a primeira quando não houver marcação. Ordena as legendas por português, inglês e demais idiomas, mantendo a ordem original dentro de cada grupo, e marca somente a primeira como padrão. As mesmas regras valem para o MP4 e para o manifesto HLS do AirPlay; uma preferência explícita do usuário no player pode substituir o padrão. Antes de publicar o MP4, verifica também os idiomas e as marcações principais. Arquivos MP4 já compatíveis são remultiplexados se a ordem ou a marcação padrão precisar de ajuste.

No Mobile, a alteração de velocidade durante AirPlay gera HLS no próprio dispositivo com AVFoundation, em trechos de 2 segundos do original e somente quando requisitados. O processamento aguarda quando o final do próximo trecho ultrapassa a posição atual + 10 segundos do original. Há uma exportação por vez, cache limitado à vizinhança da posição atual e cancelamento ao trocar a fonte ou desconectar. Áudios são rendições selecionáveis; legendas 3GPP/mov_text viram WebVTT com tempos ajustados. Outros formatos de legenda geram erro, não são descartados silenciosamente. A TV toca a mídia retimada em 1×; retomada e busca continuam no tempo original. Saltos podem aguardar buffering. O arquivo baixado permanece intacto. O iPhone entrega a mídia por HTTP na interface Wi-Fi, em porta dinâmica e caminho aleatório; MP4 direto suporta HEAD e Range via FlyingFox. A Samsung não recebe uma URL file:// do sandbox. Com a mídia baixada, processamento e entrega não dependem do Bjorn Server; iPhone e TV precisam se alcançar pela rede local. Reprodução nativa HLS, faixas e o limite de processamento foram verificados no Mac; fluidez na Samsung e continuidade com o servidor desligado ainda exigem validação no aparelho.

Falhas, conflitos de nome e alterações no original durante a conversão preservam o original e mostram um erro. Legendas de texto são convertidas para `mov_text` (estilos ASS/SSA podem mudar); legendas de imagem e múltiplas faixas de vídeo exigem tratamento manual para não descartar conteúdo. Arquivos que falharam são tentados novamente após serem alterados ou ao reiniciar o serviço.

### Acesso remoto e sincronização

Use o [guia Tailscale](bjorn-server/TAILSCALE.md). Não há relay permanente nem banco Google no runtime atual. O runtime atual não usa o backend Cloud Run antigo; os instaladores são preparados neste Mac e disponibilizados pelo Bjorn Server, conforme [`distribution/RELEASE.txt`](distribution/RELEASE.txt). A migração preserva os IDs e guarda um backup dos dados antigos antes do desligamento dos recursos.

## Bjorn Client (iOS)

Na rede local o app encontra os servidores por Bonjour. Em **Configurações → Servidores**, adicione o endereço Tailscale de cada servidor remoto. Mobile e Desktop compartilham a camada de rede; ambos preservam catálogo e downloads offline. O diretório [`ios/`](ios/README.md) descreve as limitações de tarefas em background.

## TV e Steam Deck

O [Bjorn Fire TV](firetv/README.md) é o cliente Android nativo para Fire Stick com Fire OS, instalável por APK. O [Bjorn Deck](steamdeck/README.md) é o cliente Linux/AppImage com suporte a controle e touch. Ambos usam a biblioteca e a sincronização dos mesmos servidores.

## Importar links

O Bjorn Server aceita URLs HTTP/HTTPS de qualquer domínio para tentativa de download com yt-dlp, incluindo Google Drive, YouTube e sites atendidos pelo extrator genérico. Mobile e Chrome apenas enviam o link ao servidor. A consulta de resoluções é opcional; sem escolha, usa a melhor qualidade disponível. Conteúdo privado depende do acesso da sessão configurada no servidor. Torrents e documentos diretos mantêm os fluxos próprios.

Se o yt-dlp falhar, o servidor consulta o LM Studio local. Havendo um modelo selecionado no Bjorn Server,
lê até 256 KiB da página e pede ao modelo configurado que selecione URLs de mídia
entre até 80 links encontrados. Tenta até 20 URLs, uma vez cada, pelo próprio yt-dlp.
O fallback não executa código ou comandos sugeridos pelo modelo, não instala modelos
e preserva arquivos existentes. Só marca como concluído se todas as mídias selecionadas
forem baixadas; falhas continuam visíveis na fila. Sem LM Studio disponível, mantém o erro
original. Páginas que exigem JavaScript ou autenticação podem continuar sem download.

## Licença

O código do Bjorn está sob a [licença MIT](LICENSE). Componentes de terceiros
mantêm suas próprias licenças; veja [distribution/THIRD-PARTY.txt](distribution/THIRD-PARTY.txt).
