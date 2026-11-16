# Legendas e tradução visual

[Visão geral](README.md)

O servidor executa trabalhos persistidos por vídeo. O cliente solicita o idioma e o modo, consulta o andamento e recebe a revisão pronta. Fechar a tela do cliente não encerra o trabalho.

```mermaid
flowchart TB
    Request["Pedido de legenda"] --> Job["Trabalho em SQLite"]
    Job --> Search["Provedores de legenda e ffsubsync"]
    Job --> Audio["Áudio original e faster-whisper"]
    Audio --> Translate["Tradução por LM Studio"]
    Search --> Text["Legenda textual"]
    Translate --> Text
    Text --> Remux["FFmpeg: nova faixa mov_text"]
    Job --> Frames["Frames e Apple Vision OCR"]
    Frames --> Vision["Modelo visual no LM Studio"]
    Vision --> Cues["JSON temporizado e estilo"]
    Cues --> HTML["WKWebView no cliente Apple"]
    Remux --> Sync["Revisão e patch dos downloads"]
```

## Caminhos de processamento

A busca usa provedores de legendas e `ffsubsync` para ajustar sincronização. A geração extrai a fala da faixa selecionada e transcreve com `faster-whisper`. LM Studio traduz o texto quando o idioma solicitado difere do original. A seleção procura evitar uma faixa dublada ambígua; o cliente também permite informar a origem.

As legendas textuais preservam os tempos e entram no arquivo como `mov_text`, sem reencodar o áudio e vídeo nesse passo. O original e arquivos auxiliares permanecem preservados.

A tradução visual amostra frames com FFmpeg e detecta texto, rostos e pessoas com Apple Vision. Um modelo visual local fornece traduções e características de estilo. O servidor grava cues JSON associados à revisão do vídeo.

O cliente Apple usa HTML fixo em WKWebView transparente. O posicionamento tenta regiões adjacentes, evitando o texto original e obstáculos detectados. A amostragem de dois frames por segundo perde textos muito rápidos; fontes e posicionamento são aproximados. O overlay não acompanha AirPlay e não está implementado nos outros clientes.

## Sincronização

O formulário oferece português por padrão, inglês, francês, alemão e outro idioma. `langcodes` normaliza os idiomas. O processamento depende das ferramentas e modelos locais disponíveis, sem garantia de download ou instalação automática deles.

Quando somente as legendas mudam, o servidor pode fornecer um patch com operações de cópia e inserção. O cliente verifica SHA-256 e substitui o arquivo após montar uma cópia temporária completa. O patch economiza rede, mas exige espaço adicional local.

Fontes: [subtitles.py](../../bjorn-server/subtitles.py), [trabalhador no daemon](../../bjorn-server/daemon.py) e [apresentação Apple](../../ios/Bjorn%20Client/Bjorn%20Client/SubtitleSupport.swift). O [guia de legendas](../../bjorn-server/SUBTITLES.md) contém configuração e operação.
