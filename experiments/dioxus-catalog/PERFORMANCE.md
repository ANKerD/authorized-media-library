# Comparação exploratória: busca

Resultado: **inconclusivo**. A medição não demonstra ganho de desempenho do Dioxus. As medições abaixo antecedem a limitação de itens renderizados na biblioteca da POC e precisam ser repetidas após essa alteração.

Em 17/11/2026, no mesmo Mac, foram usadas builds Release dos dois clientes e um servidor Bjorn temporário com 353 mídias locais. Para isolar a instância SwiftUI da instalação em uso, a cópia foi compilada com identificador e sessões de download próprios, descoberta Bonjour desligada e endereço do servidor de teste; sincronização automática de downloads foi desligada. O Dioxus usou outro diretório de dados e o mesmo servidor. A biblioteca temporária continha principalmente PDFs pequenos, portanto não representa reprodução, miniaturas ou downloads reais.

A automação mudou o texto da busca para cinco títulos distintos e aguardou a árvore de acessibilidade. As execuções foram alternadas, e cada uma retornou o título esperado. Os intervalos incluem a operação de entrada e a observação da interface, além do processamento do aplicativo:

| Cliente | Medições em ms | Mediana | Faixa |
| --- | --- | --- | --- |
| SwiftUI | 935, 949, 954, 903, 861 | 935 ms | 861–954 ms |
| Dioxus | 860, 863, 859, 867, 840 | 860 ms | 840–867 ms |

Repetir a mesma entrada sem mudar o texto também levou 853–906 ms no SwiftUI e 859–895 ms no Dioxus. Essa operação ainda pode disparar eventos da interface, mas mostra que a automação tem custo comparável ao tempo total medido. A leitura isolada da árvore levou 46–77 ms e 39–48 ms, respectivamente. As medições não isolam o trabalho de busca, não identificam o limitador dos aplicativos e não sustentam uma comparação de velocidade. A carga no início era 4,82, 4,26 e 3,30 para 10 núcleos lógicos; as partes foram alternadas para reduzir o efeito de variações.

Não foram medidos tempo de abertura, memória total dos processos da WebView, rolagem, vídeo ou energia. Esses fluxos e a equivalência funcional ainda precisam ser verificados antes de decidir uma migração.

Em uma tentativa posterior de reduzir essa sobrecarga, a observação da árvore foi iniciada em paralelo com a operação de entrada. A primeira observação ocorreu somente após a conclusão da entrada e levou cerca de 1,04 s no total. O mecanismo disponível serializou essas operações nessa tentativa; portanto, não separou a latência do aplicativo da latência da automação. Essa tentativa não altera o resultado inconclusivo.

## Observação exploratória de memória

Em outra sessão no mesmo Mac, com as builds Release e o mesmo servidor e catálogo de teste, os dois clientes ficaram abertos simultaneamente. Foram realizadas cinco buscas alternadas por `Benchmark 0001` a `Benchmark 0005`; em cada cliente, a árvore de acessibilidade confirmou o resultado correspondente. Após cada par de buscas, `footprint -p` foi executado para cada processo e registrado o campo `phys_footprint`.

| Busca | SwiftUI, processo principal | Dioxus, principal | Dioxus, GPU | Dioxus, rede | Dioxus, conteúdo | Soma aproximada Dioxus |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 0001 | 69 MB | 27 MB | 17 MB | 6 MB | 25 MB | 75 MB |
| 0002 | 68 MB | 27 MB | 17 MB | 6 MB | 27 MB | 77 MB |
| 0003 | 69 MB | 27 MB | 17 MB | 6 MB | 30 MB | 80 MB |
| 0004 | 69 MB | 26 MB | 17 MB | 6 MB | 31 MB | 80 MB |
| 0005 | 69 MB | 26 MB | 17 MB | 6 MB | 33 MB | 82 MB |

Os processos auxiliares da WebView surgiram ao iniciar o Dioxus e encerraram ao fechá-lo, enquanto a cópia SwiftUI permanecia aberta. As somas usam valores arredondados fornecidos pelo utilitário e não são uma medição independente de memória exclusiva de todo o aplicativo: regiões compartilhadas e a contabilização do sistema podem afetar o resultado. Também são cinco observações de uma mesma execução, não cinco inicializações independentes; as interfaces e funcionalidades ainda diferem, o catálogo é sintético e a carga do Mac estava alta (aproximadamente 8 a 9 em dez núcleos, com outra compilação em andamento). O crescimento no processo de conteúdo merece investigação, mas esta amostra não prova vazamento nem sustenta uma escolha de arquitetura. Não foram medidos tempo de abertura, rolagem, reprodução ou energia.
