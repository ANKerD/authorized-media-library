# Extensão Chrome

[Visão geral](README.md)

A extensão Manifest V3 envia URLs ao Bjorn Server. Não reproduz nem armazena a biblioteca. Mantém um servidor configurado em `chrome.storage.local`.

```mermaid
sequenceDiagram
    participant User as Usuário
    participant Extension as Popup e service worker
    participant API as Bjorn Server
    User->>Extension: Compartilha uma URL
    Extension->>API: POST /api/import/preview
    API-->>Extension: Resoluções disponíveis
    User->>Extension: Confirma tipo e qualidade
    Extension->>API: POST /api/import
    API-->>Extension: Pedido aceito
    Note over API: Download ocorre no servidor
```

[background.js](../../chrome-extension/background.js) integra o menu de contexto e abre o popup com o link. [popup.js](../../chrome-extension/popup.js) configura o servidor, consulta resoluções e envia URL, tipo de mídia e altura desejada. A extensão solicita permissão para a origem do servidor.

O preview de resoluções é opcional. O servidor decide como processar o link e mantém o trabalho de importação. Limitações de autenticação do site e dos extratores pertencem ao [servidor](server.md).

A distribuição atual é um ZIP. Não há canal Chrome Web Store nem `update_url` configurado para atualização automática. Veja o [guia da extensão](../../chrome-extension/README.md).
