# Bjorn Deck

[Visão geral](README.md)

O cliente Linux e Steam Deck usa Electron. A implementação é própria e conversa com as mesmas APIs dos clientes Apple.

```mermaid
flowchart LR
    UI["renderer: biblioteca e player HTML"] <-->|"IPC permitido"| Bridge["preload"]
    Bridge <--> Main["main: rede e persistência"]
    Main <--> API["APIs dos servidores"]
    Main --> State["settings.json e state.json"]
    Main --> Files["Downloads locais"]
    Files --> Local["HTTP em localhost"]
    Local --> UI
```

[main.js](../../steamdeck/src/main.js) reúne Bonjour, rotas, sincronização, downloads e atualizações. [preload.js](../../steamdeck/src/preload.js) expõe a ponte IPC. [renderer.js](../../steamdeck/src/renderer.js) organiza a interface e o player. Electron usa isolamento de contexto e desabilita Node no renderer.

O cliente lembra vários servidores e preserva catálogos indisponíveis. Preferências e índices ficam no `userData` do Electron; os arquivos usam Downloads/Bjorn por padrão. Há seis downloads concorrentes, gravação em `.part`, validação de tamanho e rename ao concluir.

Um servidor HTTP local entrega arquivos baixados ao player. O progresso pendente sincroniza ao reconectar. Downloads marcados como reprodução concluída podem ser removidos após 12 horas; essa política difere do cliente Apple.

O cliente aplica patches de legenda e usa hls.js para streaming HLS. Ainda não possui o mesmo formulário de geração por IA e overlay de texto visual do cliente Apple.

`electron-updater` atualiza AppImages pelo feed do GCP. A comparação depende da versão semântica em [package.json](../../steamdeck/package.json); outra build com a mesma versão pode não provocar atualização. Veja [distribuição](distribution.md) e o [guia Deck](../../steamdeck/README.md).
