# Bjorn Fire TV

[Visão geral](README.md)

O cliente Fire OS usa Java Android, Media3 e ExoPlayer. A interface atende à navegação por controle remoto e possui fila de reprodução.

```mermaid
flowchart LR
    NSD["Descoberta Android NSD"] --> Library["Library: catálogo e sincronização"]
    API["APIs dos servidores"] <--> Library
    Library --> Prefs["SharedPreferences"]
    Library --> Downloads["DownloadManager e arquivos locais"]
    UI["MainActivity"] <--> Library
    UI --> Player["ExoPlayer e MediaSession"]
    Downloads --> Player
    API --> Player
```

[MainActivity.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/MainActivity.java) monta a interface, integra reprodução e controla atualizações. [Library.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/Library.java) gerencia catálogo, progresso, downloads e revisões.

O cliente combina descoberta NSD com servidores lembrados e manuais. Atualiza o catálogo enquanto a interface está visível. SharedPreferences preserva estado e progresso; os arquivos ficam no armazenamento do app. DownloadManager executa as transferências, e o progresso pendente sincroniza após reconexão.

[SubtitleDelta.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/SubtitleDelta.java) aplica diferenças de legenda aos vídeos locais com validação e arquivo temporário. A interface recente de geração por IA e o overlay visual do cliente Apple ainda não estão disponíveis.

O cliente verifica o manifesto de atualização diariamente, baixa o APK e valida SHA-256. O instalador Android exige permissão e confirmação. Preservar o keystore é necessário para atualizar instalações existentes. Veja o [guia Fire TV](../../firetv/README.md) e [distribuição](distribution.md).
