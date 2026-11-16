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

[MainActivity.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/MainActivity.java) monta a interface e integra reprodução. [Library.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/Library.java) gerencia catálogo, progresso, downloads e revisões.

O cliente combina descoberta NSD com servidores lembrados e manuais. Atualiza o catálogo enquanto a interface está visível. SharedPreferences preserva estado e progresso; os arquivos ficam no armazenamento do app. DownloadManager executa as transferências, e o progresso pendente sincroniza após reconexão.

Antes de solicitar um download, o cliente exige que o tamanho seja conhecido e que o armazenamento informado pelo sistema comporte o arquivo, o restante dos downloads ativos e uma margem de 500 MB. A regra também se aplica à sincronização automática; se não houver espaço, a interface mostra o motivo. O DownloadManager continua independente do aplicativo e não oferece limite de bytes por solicitação: alterações simultâneas no armazenamento por outros apps ou no tamanho da mídia durante a transferência podem reduzir a margem depois da verificação. A implementação não garante um mínimo absoluto durante a transferência.

[SubtitleDelta.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/SubtitleDelta.java) aplica diferenças de legenda aos vídeos locais com validação e arquivo temporário. A interface recente de geração por IA e o overlay visual do cliente Apple ainda não estão disponíveis.

O APK é obtido na página local e instalado manualmente; o instalador Android exige permissão e confirmação. A consulta automática de atualizações foi desativada. Preservar o keystore é necessário para atualizar instalações existentes. Veja o [guia Fire TV](../../firetv/README.md) e [distribuição](distribution.md).
