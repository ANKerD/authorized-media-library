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
    Receiver["Receptor HTTP e Bonjour"] --> Player
    API -->|"Descoberta e comandos locais"| Receiver
```

[MainActivity.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/MainActivity.java) monta a interface e integra reprodução. [Library.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/Library.java) gerencia catálogo, progresso, downloads e revisões.

O cliente combina descoberta NSD com servidores lembrados e manuais. Atualiza o catálogo enquanto a interface está visível. SharedPreferences preserva estado e progresso; os arquivos ficam no armazenamento do app. DownloadManager executa as transferências, e o progresso pendente sincroniza após reconexão.

Antes de solicitar um download, o cliente exige que o tamanho seja conhecido e que o armazenamento informado pelo sistema comporte o arquivo, o restante dos downloads ativos e uma margem de 500 MB. A regra também se aplica à sincronização automática; se não houver espaço, a interface mostra o motivo. O DownloadManager continua independente do aplicativo e não oferece limite de bytes por solicitação: alterações simultâneas no armazenamento por outros apps ou no tamanho da mídia durante a transferência podem reduzir a margem depois da verificação. A implementação não garante um mínimo absoluto durante a transferência.

[Receiver.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/Receiver.java) anuncia `_bjorncast._tcp.local.` enquanto o app está em primeiro plano. O servidor encontra o anúncio e envia comandos HTTP de início, pausa, reprodução, busca, parada e consulta de estado; o ExoPlayer busca a mídia diretamente do servidor. Ao sair do app, o anúncio e o receptor são encerrados e o player é pausado. O ID do receptor persiste no app; o token muda a cada abertura do receptor. O token é anunciado na rede local e não constitui pareamento seguro: qualquer dispositivo na mesma sub-rede que consiga observá-lo pode controlar o receptor. O receptor só aceita URLs HTTP da mídia servida pelo endereço que enviou o comando.

O servidor precisa estar acessível na mesma rede do Fire TV e possuir a mídia; uma cópia exclusiva do iPhone não é enviada por esse caminho. A opção aparece na tela Transmitir do Bjorn, separada do seletor AirPlay do sistema. Não implementa AirPlay e não aparece como destino de outros aplicativos. Formatos, imagem, som, descoberta multicast e controle físico precisam de verificação no Fire Stick.

[SubtitleDelta.java](../../firetv/app/src/main/java/com/andisodantas/bjorn/firetv/SubtitleDelta.java) aplica diferenças de legenda aos vídeos locais com validação e arquivo temporário. A interface recente de geração por IA e o overlay visual do cliente Apple ainda não estão disponíveis.

O APK é obtido na página local e instalado manualmente; o instalador Android exige permissão e confirmação. A consulta automática de atualizações foi desativada. Preservar o keystore é necessário para atualizar instalações existentes. Veja o [guia Fire TV](../../firetv/README.md) e [distribuição](distribution.md).
