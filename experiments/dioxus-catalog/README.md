# POC: Bjorn com Dioxus

Protótipo macOS independente para explorar Dioxus 0.7. Conecta ao Bjorn Server local existente: a biblioteca usa `127.0.0.1:8081` e o painel usa o daemon em `127.0.0.1:8082`. Não substitui os aplicativos atuais.

A biblioteca lista pastas e mídias reais, permite navegar, buscar, filtrar áudio e vídeo, reproduzir pela WebView e baixar um arquivo por vez. A última lista é salva localmente; arquivos baixados são abertos pelo aplicativo padrão do macOS. A POC valida o tamanho recebido e identifica o arquivo pela revisão da mídia. O painel lê estado e fila, navega arquivos do servidor e envia links de áudio, vídeo ou documentos à API administrativa. O link digitado é guardado localmente como rascunho e removido após confirmação do pedido.

A POC não implementa descoberta de servidores, acesso remoto, reprodução offline no player, remoção e sincronização dos downloads, sincronização de progresso, legendas, gestão completa da fila, configurações ou os demais controles do Bjorn Server. A reprodução depende dos formatos aceitos pela WebView; há arquivos que exigem outro player. O envio de links e os fluxos offline ainda precisam de verificação completa. Não use este protótipo como substituto do Bjorn.

Execute no macOS com Rust, as ferramentas de linha de comando do Xcode e o Bjorn Server em execução:

```sh
cargo run --release --manifest-path experiments/dioxus-catalog/Cargo.toml
```

Os dados da POC ficam em `~/Library/Application Support/Bjorn Dioxus POC/` e são independentes dos dados do cliente Bjorn instalado.

## Desempenho

Ainda não há comparação válida com o Bjorn Desktop em SwiftUI: as funcionalidades são diferentes. Para comparar, é necessário usar os mesmos dados e fluxos, builds otimizados e medições repetidas de abertura, busca, rolagem, memória incluindo processos da WebView e consumo de energia. Não foi demonstrado ganho de desempenho.
