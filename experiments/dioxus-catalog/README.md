# POC: Bjorn com Dioxus

Protótipo macOS independente para explorar Dioxus 0.7. Conecta ao Bjorn Server local existente: a biblioteca usa `127.0.0.1:8081` e o painel usa o daemon em `127.0.0.1:8082`. Não substitui os aplicativos atuais.

A biblioteca lista pastas e mídias reais, permite navegar, buscar e filtrar áudio e vídeo, e abre mídias na WebView. O painel lê o estado do daemon e envia links de download à API administrativa. O texto do link é guardado localmente como rascunho e removido após a confirmação do pedido.

A POC ainda não implementa descoberta de servidores, servidores remotos, cache offline, downloads no cliente, sincronização de progresso, legendas, fila, configurações e demais controles do Bjorn Server. A reprodução depende dos formatos compatíveis com a WebView. O envio de download e a reprodução completa ainda precisam de verificação manual. Não use este protótipo como substituto do Bjorn.

Execute no macOS com Rust, as ferramentas de linha de comando do Xcode e o Bjorn Server em execução:

```sh
cargo run --release --manifest-path experiments/dioxus-catalog/Cargo.toml
```

## Desempenho

Ainda não há comparação válida com o Bjorn Desktop em SwiftUI: as funcionalidades são diferentes. Para comparar, é necessário usar os mesmos dados e fluxos, builds otimizados e medições repetidas de abertura, busca, rolagem, memória incluindo processos da WebView e consumo de energia.
