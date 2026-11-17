# POC: catálogo com Dioxus

Protótipo isolado da tela de biblioteca do Bjorn Desktop, usando Dioxus 0.7 e a WebView do macOS. Busca e filtros operam apenas sobre quatro pastas fictícias; não acessa servidores, arquivos, downloads ou reprodução. As opções da barra lateral são apenas referências visuais.

Execute no macOS com Rust e as ferramentas de linha de comando do Xcode instaladas:

```sh
cargo run --release --manifest-path experiments/dioxus-catalog/Cargo.toml
```

## Desempenho

Esta POC não permite concluir que Dioxus é mais rápido ou mais lento que o Bjorn atual, feito em SwiftUI: os aplicativos executam trabalhos diferentes. Uma comparação útil exige os mesmos dados, funcionalidades e condições, versões otimizadas, repetição das medições e observação do tempo até a biblioteca utilizável, busca, rolagem, memória de todos os processos (incluindo WebView) e consumo de energia. Também seria necessário investigar acessibilidade, reprodução e integração com o sistema antes de decidir por uma migração.
