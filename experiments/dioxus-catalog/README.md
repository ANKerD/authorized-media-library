# POC: Bjorn com Dioxus

Protótipo macOS independente para explorar Dioxus 0.7. Usa um Bjorn Server separado: a biblioteca usa `127.0.0.1:18081` e a administração usa `127.0.0.1:18082`. O servidor da POC mantém configuração e pasta de mídia próprias e não anuncia Bonjour. Não substitui os aplicativos atuais.

A biblioteca lista pastas e mídias reais, mostra o estado de preparo, permite navegar, buscar, filtrar áudio e vídeo, reproduzir pela WebView e enfileirar arquivos individuais ou uma pasta com suas subpastas, baixando um arquivo por vez. A lista exibe 30 itens inicialmente e permite mostrar mais; a busca considera títulos, nomes de ordenação e pastas de todo o catálogo, sem diferenciar maiúsculas ou acentos. A última lista é salva localmente; o cliente rejeita catálogos sem identificação de servidor ou com mídias atribuídas a outro servidor e, se a atualização falhar, tenta novamente enquanto estiver aberto. O player reúne as mídias reproduzíveis da mesma pasta e categoria em sequência, com controles anterior e próxima e avanço automático; a sequência também funciona com arquivos baixados offline. Arquivos baixados de áudio e vídeo são reproduzidos no próprio player, inclusive sem o servidor; documentos baixados abrem no aplicativo padrão do macOS mesmo offline. PDF e texto foram abertos em testes; EPUB foi baixado e reconhecido como tal, sem validação de leitura no aplicativo externo. CBZ e CBR seguem o mesmo tratamento de extensão e ainda precisam de verificação completa. O progresso e a duração são salvos localmente; vídeos iniciados e ainda não concluídos aparecem em Continuar assistindo, inclusive offline. O progresso é reenviado em segundo plano enquanto o cliente está aberto, inclusive após reinício ou reconexão. Registros antigos passam a aparecer após uma nova reprodução que informe a duração. Ao reabrir mídia cuja posição salva está no último segundo, a reprodução começa do início. A lista de downloads desejados é guardada localmente e sincronizada com o servidor por identificador de dispositivo; solicitações pendentes sobrevivem a reinícios e arquivos ausentes são tentados novamente com o cliente aberto. Durante a transferência, o cliente mostra o percentual quando o tamanho é conhecido ou a quantidade recebida em bytes; itens pendentes aparecem na fila. O cancelamento é solicitado imediatamente e aguarda a interrupção da transferência. A POC grava downloads sem bloquear a interface, limita o tempo sem resposta, valida o tamanho recebido e identifica o arquivo pela revisão da mídia. Em falhas tratadas, remove o arquivo parcial. O painel mostra estado e fila, retoma playlists pausadas, autoriza consultas e itens específicos em rede limitada, reenfileira falhas, remove links com falha após confirmação e remove entradas concluídas da fila, navega, cria pastas e move ou renomeia arquivos e pastas e os envia à Lixeira após confirmação, configura e inicia ou para o servidor e envia links de música, podcast, vídeo ou documentos à API administrativa. Para vídeos HTTP, pode consultar resoluções e estimativas no servidor e enviar um limite de resolução; a seleção fica em rascunho até o envio confirmado. Alterações de configuração e organização não salvas ficam em rascunho local. O link digitado é guardado localmente como rascunho e removido após confirmação do pedido. Ao voltar do painel do servidor, a biblioteca é atualizada. Um download de PDF por HTTPS e um vídeo enfileirado, processado e reproduzido foram verificados de ponta a ponta com servidor, cliente e arquivos sintéticos isolados. O player oferece as legendas incorporadas suportadas pela WebView e tradução visual disponível no servidor; a tradução visual é guardada para reprodução offline. O usuário pode solicitar a geração de diálogo e de texto na imagem e acompanhar o estado da solicitação; o formulário mantém um rascunho local.

A POC não implementa descoberta de servidores, acesso remoto, gerenciamento dos downloads de outros dispositivos, gestão completa de legendas, gestão completa da fila ou os demais controles do Bjorn Server. A reprodução depende dos formatos aceitos pela WebView; há arquivos que exigem outro player. A geração real de legendas depende das ferramentas e modelos configurados no servidor e ainda não foi verificada de ponta a ponta. O envio de links e outros formatos de mídia ainda precisam de verificação completa. Não use este protótipo como substituto do Bjorn.

No macOS, com Rust, Xcode e Python 3.10 ou mais recente, instale as dependências do servidor em um ambiente virtual e inicie o daemon da POC:

```sh
python3 -m venv .venv
.venv/bin/pip install -r bjorn-server/requirements.txt
.venv/bin/python experiments/dioxus-catalog/server.py
```

Em outro terminal, inicie o cliente:

```sh
cargo run --release --manifest-path experiments/dioxus-catalog/Cargo.toml
```

Para parar o servidor da POC, pressione Ctrl+C no primeiro terminal. A pasta de mídia inicial é `server-media` dentro do diretório de dados abaixo. O daemon da POC lê o estado de rede publicado pelo Bjorn Server instalado; sem um estado recente, transferências de rede ficam bloqueadas por precaução.

Os dados da POC ficam em `~/Library/Application Support/Bjorn Dioxus POC/` e são independentes dos dados do cliente Bjorn instalado.

## Desempenho

A comparação exploratória de busca é inconclusiva e está registrada em [PERFORMANCE.md](PERFORMANCE.md). Ainda faltam equivalência funcional e medições de outros fluxos.
