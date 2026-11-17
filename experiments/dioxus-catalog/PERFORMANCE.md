# Comparação exploratória: busca


## Lote com a fila independente da WebView

**O ensaio não demonstra que a interface Dioxus seja mais rápida.** Em 17/11/2026, cinco rodadas por cliente foram alternadas no mesmo Mac de dez núcleos, após uma rodada de aquecimento para cada um. As cópias Release usaram o código do Bjorn Desktop 0.2.25 instalado e a POC no commit `2a6818a`, com dados e identificadores isolados. A sequência medida foi Swift–POC, POC–Swift, Swift–POC, POC–Swift e Swift–POC.

A [fixture HTTP](benchmarks/batch_fixture.py), em `127.0.0.1:18081`, serviu oito arquivos sintéticos de 1 MiB, com espera de 50 ms entre blocos de 32 KiB. O relógio começou na primeira requisição de arquivo e terminou quando uma observação externa, a cada aproximadamente 50 ms, encontrou os oito arquivos finais no diretório. Após cada rodada foram verificados tamanho e conteúdo de todos os arquivos, além de oito requisições de download; a POC realizou oito confirmações de revisão por `HEAD`, enquanto o Swift não as realizou. Os [dados por rodada](benchmarks/batch-detached-queue.tsv) incluem aquecimentos e carga do sistema.

| Cliente | Mediana até encontrar os oito arquivos | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI | 3.481,15 ms | 3.395,98–3.639,53 ms | 5 |
| Dioxus | 3.374,14 ms | 3.314,99–3.549,09 ms | 5 |

As faixas se sobrepõem e a fonte simulada impõe aproximadamente 3,10 s para duas ondas de downloads. A carga média de um minuto variou de 2,78 a 3,67 durante as rodadas medidas, com outros aplicativos ativos. O início da interação não foi medido e encontrar arquivos no diretório não comprova atualização visual nem gravação física definitiva.

As cópias tiveram instrumentações diferentes: o Swift iniciou a fila sem sua interface habitual, usando uma janela vazia oculta; a POC criou a interface Dioxus invisível e solicitou o lote automaticamente. Portanto, as diferenças de inicialização e de verificação de revisão também impedem atribuir a diferença observada à tecnologia da interface. O ensaio não mede responsividade, memória, energia ou rede entre dispositivos.

## CPU com reprodução em segundo plano

**Resultado limitado: a amostra não demonstra vantagem da POC.** Em 17/11/2026, foram feitas cinco rodadas por cliente no mesmo Mac de dez núcleos lógicos, com processos reiniciados entre rodadas e o mesmo MP4 sintético de 30 segundos, 1280 × 720, H.264, 30 quadros/s e 20.562.956 bytes, servido em loopback pela API isolada. A ordem foi Swift–POC, POC–Swift, Swift–POC, POC–Swift e Swift–POC; os caches do sistema estavam aquecidos.

A cópia Swift Release usou o código do Desktop 0.2.25 instalado, com identificadores, sessões, diretório de downloads e rota de servidor próprios. A cópia Dioxus Release usou o código da POC em `f223d9f`; os arquivos Rust do cliente permaneciam iguais em `1166f9f`. Nenhuma instalação em uso foi alterada. As cópias foram instrumentadas para iniciar a mesma mídia automaticamente, com as janelas ocultas. O Swift carregou o catálogo explicitamente e ocultou sua janela; a POC criou a janela invisível, iniciou o player a partir do catálogo salvo e não inicializou a fila pela interação habitual. A POC acrescentou `crossorigin` ao vídeo e o servidor temporário aceitou CORS para a verificação do quadro.

Antes de cada leitura, o Swift confirmou um buffer de vídeo com `AVPlayerItemVideoOutput`, que foi removido antes da medição. A POC desenhou um quadro em um canvas e leu um pixel não preto; ambas confirmaram reprodução em andamento. Depois da leitura, o Swift informou avanço pelo estado do player e a POC pelo último progresso local salvo. Isso confirma pelo menos um quadro decodificado antes de cada amostra e avanço durante ela, mas não confirma apresentação no monitor nem decodificação contínua de todos os quadros.

O mesmo [amostrador de CPU](benchmarks/sample_cpu.py) leu os processos a cada aproximadamente 200 ms durante oito segundos; 100% representa um núcleo lógico. Os intervalos efetivos foram de 7,915 a 7,997 segundos. Os [dados por rodada](benchmarks/playback-background.tsv) incluem os estados de início e fim. Uma série exploratória anterior teve quatro leituras válidas, mas foi interrompida porque a próxima inicialização Swift não confirmou reprodução; elas estão identificadas separadamente no arquivo. Outra tentativa inicial terminou sem leitura válida. A sequência principal foi reiniciada com identificadores temporários distintos para as aberturas Swift.

| Processos medidos | Mediana de CPU | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI, processo principal | 8,42% | 7,16–8,88% | 5 |
| Dioxus, principal e WebKit de conteúdo, GPU e rede | 9,35% | 8,21–9,80% | 5 |

Os três processos WebKit contabilizados apareceram com a POC e encerraram depois dela. Os registros agregados da sessão, incluindo aquecimento e tentativas interrompidas, registraram 35 respostas `206` para a mídia e sete respostas `404` para tradução visual ausente; não foram separados por rodada. A carga média de um minuto era cerca de 3,4 antes e 3,2 depois, com outros aplicativos ativos.

Nas cinco rodadas principais da POC, o processo GPU do WebKit acumulou entre 0,53 e 0,64 segundo de CPU durante cada intervalo de aproximadamente oito segundos; os demais processos somados acumularam entre 0,12 e 0,14 segundo. O nome do processo não mede utilização da GPU. Em uma execução separada, `sample` coletou pilhas por três segundos em cada processo, sequencialmente; predominaram pilhas de espera e o perfil não identificou uma função responsável pelo consumo de CPU. A amostragem curta incluiu threads bloqueadas e não permite quantificar um gargalo.

As faixas se sobrepõem, o limitador não foi identificado e as instrumentações e comportamentos em segundo plano diferem. A leitura não inclui GPU, decodificadores ou serviços compartilhados, nem mede energia, apresentação visual ou interação. Portanto, ela não demonstra que um cliente completo seja mais rápido ou mais econômico; a comparação de interface visível continua pendente.

## Lote observado pelo mesmo ponto final

**Resultado limitado: a amostra não demonstra diferença entre os clientes.** Em repetição do ensaio abaixo, a observação externa consultou os diretórios isolados de ambos os clientes aproximadamente a cada 50 ms e parou o relógio quando encontrou oito arquivos finais. O relógio começou na primeira requisição à mesma fixture. Depois da leitura, os oito arquivos de cada rodada tiveram tamanho e conteúdo verificados; no Swift também se confirmou que o cliente reconheceu as oito URLs locais. A POC confirmou as oito revisões por `HEAD`, enquanto o Swift não realizou essa verificação. O aparecimento do arquivo não mede quando a interface apresenta o estado concluído.

Usaram-se as mesmas builds, arquivo sintético, atraso por bloco e procedimento de aquecimento descritos no ensaio seguinte. Foram cinco rodadas por cliente, intercaladas em pares e com processos reiniciados; [batch-same-endpoint.tsv](benchmarks/batch-same-endpoint.tsv) registra os tempos e a carga em cada rodada.

| Cliente | Mediana até oito arquivos finais | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI | 3.517,76 ms | 3.471,68–4.074,25 ms | 5 |
| Dioxus | 3.580,69 ms | 3.334,48–3.831,43 ms | 5 |

As faixas se sobrepõem. A carga média de um minuto variou de 9,91 a 30,16 entre os registros antes e depois das rodadas, em dez núcleos lógicos, com outros aplicativos ativos. O atraso por transferência limita a fixture e as verificações realizadas pelos clientes diferem. A série não mede interface visível, energia ou rede real e não demonstra que uma arquitetura seja mais rápida.

## Download de lote até os arquivos estarem disponíveis

**Resultado diagnóstico: a amostra não estabelece uma vantagem geral da POC.** Em 17/11/2026, após uma rodada de aquecimento por cliente, foram realizadas cinco rodadas independentes para cada um, alternando a ordem em pares. A cópia SwiftUI Release usou o código do Desktop 0.2.25 instalado, com sessões, identificadores e diretórios isolados; a POC Release usou `c8a9e4c`. As duas cópias foram instrumentadas para solicitar automaticamente os mesmos oito downloads e mantiveram suas janelas ocultas. A fixture local de [lote](benchmarks/batch_fixture.py) forneceu oito arquivos sintéticos de 1 MiB, com cabeçalhos de revisão habilitados e atraso de 50 ms entre blocos de 32 KiB. Os dados estão em [batch-persisted.tsv](benchmarks/batch-persisted.tsv).

O relógio começou na primeira requisição de arquivo à fixture. Para a POC, terminou quando a observação externa encontrou os oito arquivos finais; para Swift, quando encontrou um registro temporário escrito após o cliente confirmar as oito URLs locais. A POC foi observada aproximadamente a cada 50 ms; o registro Swift foi escrito após verificações aproximadamente a cada 100 ms e observado a cada 50 ms. Depois, o conteúdo completo dos oito arquivos foi conferido em todas as rodadas. A POC fez oito requisições `HEAD` de confirmação por rodada; o Swift não fez essas verificações adicionais. Esse ponto final não mede o momento em que a interface informa a conclusão.

| Cliente | Mediana até arquivos disponíveis | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI | 3.691,79 ms | 3.630,98–3.890,25 ms | 5 |
| Dioxus | 3.503,76 ms | 3.407,03–3.564,58 ms | 5 |

O atraso configurado e o limite de transferências simultâneas impõem aproximadamente 3,10 s para duas ondas, antes dos demais custos. A carga média de um minuto passou de 32,96 antes do ensaio para 20,57 depois, em dez núcleos lógicos, com outros aplicativos ativos. As diferenças na observação, na confirmação de revisão e na instrumentação impedem atribuir a diferença entre os tempos à tecnologia da interface. O ensaio não mede interface visível, energia ou rede real e precisa ser repetido sob carga controlada antes de embasar uma escolha de arquitetura.

## Download de lote com rede simulada

**Resultado limitado: não houve diferença mensurável neste cenário dominado pela fonte.** Em 17/11/2026, foram feitas cinco rodadas independentes por cliente no mesmo Mac de dez núcleos lógicos. A cópia Swift Release é a descrita em [CPU na reprodução com a base atualizada](#cpu-na-reprodução-com-a-base-atualizada); a POC Release usa o commit `ad430ba`. As cópias usaram dados e identificadores separados dos aplicativos instalados. A sequência foi Swift–POC, Swift–POC, POC–Swift, Swift–POC e POC–Swift.

A [fixture HTTP](benchmarks/batch_fixture.py) escutou somente em `127.0.0.1:18081` e forneceu oito arquivos sintéticos de 1 MiB. Cada resposta aguardou 50 ms entre blocos de 32 KiB, simulando uma fonte limitada por transferência. Em cada rodada, o lote foi solicitado pela interface; no Swift foi escolhida a opção de aguardar Wi-Fi. O relógio da fixture mediu da chegada da primeira requisição de arquivo até o envio do último byte do lote. Esse intervalo não inclui a interação inicial nem comprova quando a UI informou a conclusão ou quando o último arquivo foi persistido.

| Cliente | Mediana | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI | 3.366,46 ms | 3.322,58–3.391,39 ms | 5 |
| Dioxus | 3.335,51 ms | 3.328,85–3.365,46 ms | 5 |

A verificação de revisão adicionada posteriormente à POC não estava presente nessa medição. Para um novo ensaio, `BJORN_FIXTURE_REVISION_HEADERS=1` habilita na fixture os cabeçalhos de revisão e as respostas `HEAD`; `/head-result` registra essas requisições. O registro do `HEAD` não comprova que o arquivo foi persistido: a próxima comparação também precisa observar os arquivos finais de ambos os clientes. O padrão da fixture continua representando um servidor sem os cabeçalhos.

Cada rodada teve oito requisições distintas, 8.388.608 bytes enviados e pico de seis requisições simultâneas; os oito arquivos finais de cada rodada tinham o tamanho esperado e conteúdo uniforme. A correspondência exata entre nome e conteúdo foi verificada nos cinco lotes Dioxus e no último lote Swift; os arquivos Swift das rodadas anteriores foram removidos ao preparar as rodadas seguintes. Os registros resumidos estão em [batch-download.tsv](benchmarks/batch-download.tsv). A fixture não registra erros dos endpoints auxiliares; a POC não tinha servidor administrativo nesse ensaio.

O atraso configurado impõe ao menos 1,55 s por arquivo e aproximadamente 3,10 s para duas ondas, antes do trabalho de rede e da fila. As faixas das medições se sobrepõem, e o limitador observado é a própria fonte simulada. A carga média de um minuto foi 4,04 antes e 2,46 depois, com outros aplicativos ativos. O ensaio não mede uma rede real, CPU, energia nem latência da interface; também não substitui a verificação das diferenças funcionais entre os clientes.

Resultado geral: **inconclusivo**. As medições ainda não demonstram ganho de desempenho do Dioxus. As primeiras observações usaram uma cópia SwiftUI baseada no Bjorn 0.2.18 e antecederam a limitação de itens renderizados na POC; medições posteriores, descritas separadamente, usaram o SwiftUI 0.2.25. A branch foi depois atualizada com o Bjorn 0.2.26, sem repetir essas medições; as builds, cargas e limitações específicas constam em cada seção.

Em 17/11/2026, no mesmo Mac, foram usadas builds Release dos dois clientes e um servidor Bjorn temporário com 353 mídias locais. Para isolar a instância SwiftUI da instalação em uso, a cópia foi compilada com identificador e sessões de download próprios, descoberta Bonjour desligada e endereço do servidor de teste; sincronização automática de downloads foi desligada. A cópia SwiftUI ainda apontava para o diretório padrão de arquivos baixados, embora usasse metadados e identificador próprios; isso limita a garantia de isolamento e foi corrigido na preparação da próxima cópia. O Dioxus usou outro diretório de dados e o mesmo servidor. A biblioteca temporária continha principalmente PDFs pequenos, portanto não representa reprodução, miniaturas ou downloads reais.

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

## Tentativa de medir abertura com catálogo em cache

Após limitar a lista inicial da POC, foram feitas cinco aberturas válidas de cada build Release no mesmo Mac, em ordem aproximadamente alternada, encerrando o processo de teste entre aberturas. As duas cópias usaram o catálogo local da mesma biblioteca sintética; a verificação exigiu encontrar `Benchmark 0000` na árvore de acessibilidade. O relógio incluiu a chamada da ferramenta que abre ou seleciona a aplicação **e** uma leitura adicional da árvore. As cópias tinham configurações isoladas da instalação em uso. Os caches de disco e do sistema estavam aquecidos.

| Cliente | Tempos observados | Mediana | Faixa |
| --- | --- | ---: | ---: |
| SwiftUI | 2.209, 2.353, 2.304, 3.095, 3.187 ms | 2.353 ms | 2.209–3.187 ms |
| Dioxus | 2.188, 848, 811, 929, 928 ms | 928 ms | 811–2.188 ms |

Uma tentativa adicional da POC foi descartada porque a ferramenta reportou falha de captura antes de terminar a medição; a tentativa seguinte foi incluída acima. Não houve falha de resultado nas cinco observações válidas por cliente. Uma calibração com a janela já aberta levou 152 ms na POC e 870 ms no SwiftUI; são observações individuais, não um custo constante que se possa subtrair. No fim, a carga média era 3,76 em dez núcleos, com outros aplicativos ativos.

**Resultado: inconclusivo.** A chamada usada para iniciar e inspecionar as aplicações também faz trabalho de automação diferente em cada cliente, e a calibração mostra que esse custo não é desprezível. Além disso, uma leitura da árvore confirma que um item está presente, mas não mede de forma equivalente o primeiro quadro visível, nem prova que todas as operações iniciais terminaram. Os clientes ainda diferem em funcionalidades e quantidade de linhas renderizadas. Esses tempos não demonstram que uma implementação abre mais rápido; uma comparação precisa instrumentar pontos de início e apresentação equivalentes e medir também interação e recursos sob cargas representativas.

## Diagnóstico de atualização da busca na versão 0.2.25

Foi preparada uma cópia Release do Bjorn Desktop 0.2.25 a partir do commit `1e9b4eb`, com identificador, sessões e diretório de downloads próprios; a descoberta foi desligada e a API apontada para o servidor de teste em `127.0.0.1:18081`. A POC foi compilada em Release a partir do código após `0d49a19`. Ambas usaram o catálogo sintético da mesma instância e mantiveram os aplicativos abertos durante cinco buscas alternadas. Em cada busca, a árvore de acessibilidade confirmou o resultado pedido.

As cópias foram instrumentadas apenas para o diagnóstico. No SwiftUI, o relógio começou no setter do campo de busca e terminou na atualização de uma `NSViewRepresentable` adicionada ao resultado correspondente. Na POC, começou no evento `input` da WebView e terminou quando um `MutationObserver` encontrou o título esperado na seção de resultados. O relógio não inclui o tempo da automação de entrada ou de leitura da árvore de acessibilidade.

| Busca | SwiftUI: setter até atualização da view | Dioxus: evento até alteração do DOM |
| --- | ---: | ---: |
| 0020 | 110,8 ms | 294 ms |
| 0021 | 19,2 ms | 6 ms |
| 0022 | 21,7 ms | 31 ms |
| 0023 | 25,7 ms | 82 ms |
| 0024 | 17,6 ms | 4 ms |

A carga média no início era 16,01 em dez núcleos, com outros trabalhos ativos. Houve uma busca preliminar em cada cliente para verificar a instrumentação; ela não está na tabela. Os resultados da tabela foram confirmados para as cinco buscas em cada cliente.

**Resultado: inconclusivo.** A dispersão é grande e os pontos finais não são equivalentes: atualizar uma view AppKit e observar uma mutação do DOM não comprovam a apresentação do quadro ao usuário, e os pontos de entrada também pertencem a camadas diferentes. Uma tentativa de usar `requestAnimationFrame` na WebView não chamou o callback nessa condição de execução, embora o DOM tenha sido atualizado; não foi descartada seletivamente nenhuma amostra da tabela. Esta medição não justifica afirmar que uma interface é mais rápida, nem substitui uma medição com pontos de apresentação equivalentes, cargas representativas e repetição em condições menos ruidosas.

## Memória após aberturas independentes

Em outra sessão no mesmo Mac, foram abertas cinco vezes as cópias Release do cliente SwiftUI 0.2.25 e da POC no commit `212c71b`, com um servidor de teste em `127.0.0.1:18081` e o mesmo servidor com catálogo sintético. Os clientes foram encerrados entre as observações, com a ordem de abertura alternada quando possível. A árvore de acessibilidade confirmou `Benchmark 0000` em ambas as janelas antes de cada leitura. O servidor respondeu às consultas de biblioteca. Em uma abertura, o macOS retornou erro ao abrir o SwiftUI; a abertura foi repetida, e a tabela inclui a execução que abriu e exibiu o catálogo.

O comando `footprint -p` forneceu o campo `phys_footprint` de cada processo. A tabela soma o processo principal da POC e os três processos WebKit observados nessa sessão: GPU, rede e conteúdo. Eles encerraram ao fechar a POC na última observação. Os valores são aproximados e convertidos para MB; cada coluna abaixo representa uma abertura independente.

| Cliente | 1 | 2 | 3 | 4 | 5 | Mediana | Faixa |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| SwiftUI, processo principal | 89 | 89 | 82 | 91 | 91 | 89 | 82–91 |
| Dioxus, principal e WebKit somados | 65 | 65 | 67 | 75 | 76 | 67 | 65–76 |

Os componentes da POC variaram entre 23–26 MB no processo principal, 11–14 MB na GPU, aproximadamente 5 MB na rede e 25–34 MB no conteúdo. As leituras ocorreram após a verificação pela árvore de acessibilidade, sem intervalo idêntico desde cada abertura; a carga média de um minuto variou de 3,87 a 2,19 em dez núcleos, com outros aplicativos em uso.

**Interpretação limitada:** nesta amostra, a soma observada para a POC foi menor, mas somar footprints pode contar regiões compartilhadas mais de uma vez; não é uma medida de memória exclusiva. A POC exibe 30 entradas inicialmente e o SwiftUI usa sua própria lista virtualizada, e as funcionalidades não são idênticas. Os dados não demonstram menor memória para cargas equivalentes, nem velocidade melhor. Não foram medidos tempo até o quadro visível, rolagem, reprodução ou energia.

## Busca em 5.000 itens

Em 17/11/2026, uma fixture HTTP isolada em `127.0.0.1:18081` serviu um catálogo sintético de 5.000 PDFs. As cópias Release do SwiftUI 0.2.25 e da POC no commit `63b4cf4` acessaram essa mesma resposta. Antes da medição, ambas encontraram `Benchmark 4999`; isso confirmou que a busca alcançava o final da lista. Os dados são sintéticos e não representam transferência ou reprodução de arquivos.

Foram realizadas cinco buscas distintas por cliente, alternando a ordem dentro dos pares. O cronômetro mediu a chamada de acessibilidade para alterar o texto mais a leitura da árvore de acessibilidade; cada amostra só foi considerada correta quando a árvore continha a ação de abrir o título solicitado. Todas as dez amostras retornaram o título esperado.

| Cliente | Buscas em ms | Mediana | Faixa |
| --- | --- | ---: | ---: |
| SwiftUI | 1.060, 735, 1.046, 1.125, 974 | 1.046 | 735–1.125 |
| Dioxus | 586, 923, 655, 768, 948 | 768 | 586–948 |

Para calibrar o custo da ferramenta, repetir o texto já presente e ler a árvore levou 608 e 1.289 ms no SwiftUI e 1.395 e 915 ms no Dioxus. Essa repetição não é uma medida pura da ferramenta: ela ainda pode disparar trabalho nos clientes. Uma amostragem de 15 segundos realizada separadamente durante buscas mostrou chamadas de acessibilidade nos dois processos e, no Dioxus, cópias de objetos da biblioteca e normalização de texto. Ela não mede a participação precisa de cada etapa no intervalo acima. A carga média de um minuto passou de 5,52 a 7,05 em dez núcleos, com outros trabalhos ativos.

**Resultado: inconclusivo.** A diferença entre medianas é menor do que a variação observada na própria calibração, e a medição inclui a automação e a leitura da árvore, sem medir o momento em que o quadro é apresentado na tela. Os clientes ainda diferem em funcionalidades e renderização. Os dados não sustentam uma afirmação de maior velocidade de nenhuma das implementações.

## Diagnóstico com callbacks de desenho

Para reduzir o custo da automação dentro da medição, foram preparadas cópias Release instrumentadas do SwiftUI 0.2.25 e da POC no commit `994bd87`. A fixture continuou servindo o catálogo sintético de 5.000 mídias pela porta 18081. As cópias tinham dados independentes dos aplicativos instalados. Houve uma busca inicial de calibração; ela não integra a tabela.

No SwiftUI, o relógio iniciou no setter do campo de busca e terminou no método `draw` de uma `NSViewRepresentable` colocada como fundo da linha cujo título correspondia à consulta. Na POC, iniciou no evento `input` da WebView e terminou em um callback de `requestAnimationFrame` que encontrou, no DOM da lista, um botão com o título consultado. A verificação pela árvore de acessibilidade ocorreu fora desses intervalos. Esse procedimento não inclui o tempo da automação, mas os dois pontos finais são callbacks de frameworks distintos: nenhum comprova quando o compositor apresentou o quadro ao usuário.

Foram 20 buscas distintas por cliente, alternadas; a ordem inicial foi invertida na segunda metade. Cada cliente registrou exatamente um callback por consulta e a árvore de acessibilidade confirmou todos os 40 resultados. As amostras estão em [search-callbacks.tsv](benchmarks/search-callbacks.tsv).

| Cliente | Mediana | Faixa | Amostras |
| --- | ---: | ---: | ---: |
| SwiftUI: setter até `draw` da view auxiliar | 52,4 ms | 38,3–82,8 ms | 20 |
| Dioxus: evento `input` até callback com resultado no DOM | 34,5 ms | 23–54 ms | 20 |

Nos pares com o mesmo título, o callback da POC ocorreu em menos tempo em 19 de 20 observações; a mediana das diferenças pareadas foi de 17,3 ms. A carga média de um minuto variou aproximadamente de 5 a 8 em dez núcleos, com outros trabalhos ativos. Uma amostragem separada durante buscas mostrou trabalho de acessibilidade nos dois processos e cópia de objetos e normalização de texto no Dioxus, mas não estabeleceu o custo preciso de cada etapa.

**Resultado limitado ao diagnóstico:** esses registros indicam tempos diferentes até os callbacks instrumentados nesta fixture. Eles não provam uma diferença equivalente na apresentação visual, nem que a POC completa seja mais rápida: os pontos de início e fim não são idênticos, a tela e as funcionalidades diferem, e não foram medidos rolagem, reprodução ou energia. Uma decisão de migração ainda depende dessas medições e da equivalência funcional.

## Início de reprodução por streaming local

Foram preparadas builds Release instrumentadas do Bjorn Desktop SwiftUI 0.2.25 e da POC no commit `36fc3d7`, com dados separados da instalação. Um servidor de mídia Bjorn isolado na porta 18081 serviu cópias do mesmo MP4 sintético de 24 segundos, com áudio silencioso e 26.478 bytes por arquivo. Para iniciar todos os vídeos em zero, uma camada de teste respondeu `0` às consultas de progresso; a biblioteca e os arquivos foram servidos pelo código de mídia. As cópias tinham nomes e identificadores diferentes. Foi usado um vídeo de aquecimento antes das medições.

O relógio começou ao acionar a mídia na lista. No SwiftUI, terminou quando `AVPlayer.timeControlStatus` informou `.playing` para o arquivo solicitado; na POC, terminou quando o evento `playing` da WebView chegou ao código Rust para o mesmo arquivo. A reprodução não foi pausada pela instrumentação. Esses pontos são próximos, mas não idênticos: o evento da WebView atravessa a comunicação entre processos e o observador Swift é despachado para a thread principal. Nenhum dos dois marca a apresentação do primeiro quadro na tela.

Foram medidos dez pares, alternando qual cliente iniciava primeiro. Os vídeos selecionados não eram consecutivos, pois o SwiftUI pode pré-carregar o próximo item da fila. Em cada par, ambos abriram o vídeo solicitado; o servidor registrou respostas HTTP 206 a pedidos de faixa de cada player, e os registros locais de progresso posteriores mostram posição maior que zero nos dois clientes. As medições e as posições verificadas estão em [playback-start.tsv](benchmarks/playback-start.tsv).

| Cliente | Mediana até o evento de reprodução | Faixa | Pares |
| --- | ---: | ---: | ---: |
| SwiftUI | 191,9 ms | 141,9–292,4 ms | 10 |
| Dioxus | 175,5 ms | 61,2–267,2 ms | 10 |

A mediana nos primeiros cinco pares foi 232,3 ms no SwiftUI e 124,3 ms no Dioxus; nos cinco seguintes, foi 191,3 ms e 211,1 ms, respectivamente. A carga média de um minuto foi de aproximadamente 5,9 a 10,4 em dez núcleos, com outros trabalhos ativos. O aquecimento do sistema e a variação de carga não foram isolados. Uma tentativa de perfil separada não conseguiu iniciar os dois vídeos e não identificou o custo dominante.

Uma rodada anterior foi descartada antes desta medição porque a instrumentação pausava o SwiftUI ao primeiro estado `.playing`, antes de confirmar o avanço do vídeo. Nessa rodada também houve um tempo limite da automação e uma amostra que podia ter sido pré-carregada; seus números não foram misturados aos dez pares acima.

**Resultado: nenhuma diferença de velocidade demonstrada neste cenário.** As faixas se sobrepõem, o sentido da diferença muda entre as metades e os pontos de observação não são equivalentes ao primeiro quadro visível. O arquivo é muito pequeno e os caches estavam aquecidos; os resultados não estabelecem desempenho com vídeos reais maiores, rede remota, rolagem ou consumo de energia.

## Memória com miniaturas de vídeo

Em 17/11/2026, foram comparadas cinco aberturas independentes, alternando os clientes no mesmo Mac. A cópia Release do SwiftUI foi compilada a partir da versão 0.2.25, com identificador, cache e sessões próprios, descoberta Bonjour desativada e endereço de teste; a POC Release foi compilada no commit `c208c36`. Ambas usaram o mesmo servidor de mídia isolado na porta 18081, com 54 cópias de um MP4 sintético silencioso de 26.478 bytes. As miniaturas já estavam geradas no servidor. Antes de cada leitura, a árvore de acessibilidade confirmou `Benchmark Video 00`, e aguardaram-se cinco segundos. As duas primeiras aberturas SwiftUI foram iniciadas pela ferramenta de acessibilidade e as outras três pelo executável; a POC foi iniciada pelo executável. Os tempos totais desde a abertura até a leitura não foram idênticos.

Os registros do servidor confirmaram respostas HTTP 200 para miniaturas solicitadas pelos dois clientes. O trecho de log examinado continha 84 respostas para o SwiftUI e 95 para a POC, incluindo possíveis pedidos adjacentes às medições; não foi mantida contagem por abertura. Não houve erro HTTP de miniatura nesse trecho. As janelas tinham tamanhos diferentes e os clientes apresentam quantidades diferentes de linhas e funcionalidades. A POC começa com 30 entradas e usa carregamento preguiçoso das imagens; a lista SwiftUI usa sua própria renderização.

| Cliente | Footprint observado por abertura | Mediana | Faixa |
| --- | --- | ---: | ---: |
| SwiftUI, processo principal | 72, 70, 69, 69, 68 MB | 69 MB | 68–72 MB |
| Dioxus, principal e três processos WebKit somados | 90,6, 89,6, 90,6, 91,8, 89,9 MB | 90,6 MB | 89,6–91,8 MB |

As somas são aproximadas: o `footprint` forneceu valores arredondados em MB para três processos e em KB para o processo de rede, convertidos aqui dividindo por 1.024. Os registros originais por processo estão em [memory-artwork.tsv](benchmarks/memory-artwork.tsv). O processo de conteúdo WebKit respondeu por 47–48 MB; GPU, por 11–14 MB; rede, por aproximadamente 5,6–6,9 MB; e o principal da POC, por 24–26 MB. Os três processos WebKit observados desapareceram ao encerrar a POC. A carga média de um minuto variou aproximadamente de 1,7 a 1,5 em dez núcleos, com outros aplicativos ativos.

**Resultado limitado:** nesta amostra, a soma dos footprints da POC foi maior. Somar processos pode contar regiões compartilhadas mais de uma vez, e a diferença de janela, renderização, recursos e tempo decorrido impede interpretar esses valores como memória exclusiva ou generalizar para cargas equivalentes. O vídeo e as imagens são muito pequenos e repetidos. A origem interna da memória não foi perfilada, e esta medição não informa tempo de resposta, rolagem, reprodução ou energia.

## Diagnóstico da busca indexada na POC

Em 17/11/2026, foram comparadas duas builds Release instrumentadas da própria POC: uma a partir do commit `17a1028` e outra com o catálogo compartilhado e os textos de busca normalizados na leitura do catálogo. O servidor HTTP isolado na porta 18081 forneceu o mesmo catálogo sintético de 5.000 PDFs para ambas. As cópias usaram identificadores e diretórios de dados distintos e permaneceram abertas simultaneamente. Para cada consulta, a árvore de acessibilidade confirmou o resultado esperado; não houve resultado incorreto nas 80 consultas medidas.

O primeiro diagnóstico mediu 20 pares alternados do evento `input` até um callback `requestAnimationFrame` que encontrou o resultado no DOM; na segunda metade a ordem dos clientes foi invertida. Uma segunda rodada repetiu 20 pares com a mesma técnica e acrescentou um relógio no código Rust, da obtenção do catálogo até a conclusão da filtragem e contagem. Cada consulta retornou um item e produziu um registro de filtragem. As consultas de aquecimento e de perfil não estão nos dados. As medições estão em [search-index.tsv](benchmarks/search-index.tsv).

| Medição | Antes, mediana (faixa) | Depois, mediana (faixa) | Pares |
| --- | ---: | ---: | ---: |
| Callback da WebView, primeira rodada | 17,5 ms (13–29) | 22 ms (12–29) | 20 |
| Callback da WebView, segunda rodada | 26 ms (12–29) | 25 ms (11–30) | 20 |
| Filtragem Rust, segunda rodada | 2,553 ms (2,264–3,277) | 0,321 ms (0,203–1,012) | 20 |

Uma amostragem separada do processo anterior, durante oito buscas, encontrou chamadas de normalização de texto e alocação no caminho da lista, além de tempo ocioso aguardando eventos; ela não quantifica a participação dessas chamadas no intervalo completo. Em uma leitura isolada com os dois aplicativos abertos, o footprint do processo principal foi 32 MB antes e 34 MB depois, sem incluir WebKit; não houve repetição suficiente para concluir uma diferença de memória. A carga média de um minuto ficou aproximadamente entre 2,5 e 2,9 em dez núcleos, com outros processos ativos.

**Resultado:** a filtragem instrumentada foi menor neste catálogo, mas não houve melhora demonstrável no tempo até o callback da WebView: as faixas se sobrepõem e os callbacks dependem da sincronização de quadros. O relógio interno mede apenas parte do trabalho e não comprova apresentação na tela. Os dados não comparam esta versão com o cliente SwiftUI e não sustentam uma afirmação de que a POC completa seja mais rápida. O custo de memória e o efeito em catálogos reais, rolagem e energia ainda precisam de avaliação.

## CPU durante reprodução de vídeo sintético

Em 17/11/2026, foram observadas cinco reproduções por cliente no mesmo Mac de dez núcleos lógicos. A cópia Release isolada do SwiftUI 0.2.25 e a POC Release no commit `b15ee2a` acessaram o mesmo servidor de teste na porta 18081. O catálogo continha um MP4 sintético de 30 segundos, 1280 × 720, 30 quadros/s, H.264 e áudio silencioso, com cerca de 20 MiB. A cópia Swift usava identificador e dados próprios e a POC usava outro diretório. Os dois aplicativos permaneceram abertos; o vídeo do outro cliente estava fechado durante cada amostra. Os caches de disco e rede estavam aquecidos.

Foram feitos cinco pares, alternando a ordem dos clientes. Cada vídeo foi iniciado pela interface e fechado depois da medição; a árvore de acessibilidade registrou posição entre quatro e cinco segundos em todas as dez rodadas. Um processo externo consultou `ps` a cada aproximadamente 250 ms. Para cada rodada, a diferença do tempo de CPU acumulado entre a primeira e a última leitura dentro do intervalo de quatro segundos foi dividida pelo tempo transcorrido entre essas leituras. O percentual usa 100% para um núcleo lógico. Os registros e a ordem estão em [playback-cpu.tsv](benchmarks/playback-cpu.tsv).

| Processos medidos | Mediana de CPU | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI, processo principal | 9,46% | 8,58–9,94% | 5 |
| Dioxus, principal e processos WebKit de conteúdo, GPU e rede | 9,45% | 8,66–10,48% | 5 |

Entre o início da primeira janela de medição e o fim da última, o servidor registrou 19 respostas HTTP 206 para mídia: nove com agente AppleCoreMedia e dez com agente WebKit. Os pedidos podem incluir várias faixas por reprodução e não foram associados individualmente a todas as rodadas; a observação do avanço dos players foi feita separadamente. A carga média de um minuto era 1,83 no início e 2,58 após as rodadas. O intervalo efetivamente coberto pelas leituras variou de 3,697 a 3,962 segundos, pois as leituras não coincidiram exatamente com as bordas das janelas.

**Resultado: nenhuma diferença de CPU demonstrada nesta amostra.** A diferença entre as medianas é pequena diante da variação das rodadas. O método mede apenas os processos listados: não inclui GPU, decodificadores ou serviços compartilhados do sistema, nem mede energia ou latência da interface. As janelas tinham dimensões diferentes (900 × 450 e 800 × 632 pontos), as interfaces e funcionalidades diferem, e os clientes não foram reiniciados entre rodadas. O arquivo e a carga são sintéticos e não representam todos os vídeos ou redes. Perfis separados durante reprodução mostraram espera de eventos em ambos e trabalho de renderização no WebKit, mas não identificaram o limitador nem quantificaram o custo de decodificação. Esses dados não demonstram que uma versão seja mais rápida ou que consuma menos energia.

## Diagnóstico da cópia de itens da lista na POC

Em 17/11/2026, foram comparadas duas builds Release instrumentadas da POC: o commit `8e809ff` e o commit `b15ee2a`, cuja única alteração adia a cópia das mídias até depois do limite de itens exibidos. Um servidor HTTP isolado na porta 18081 forneceu o mesmo catálogo sintético de 5.000 PDFs. As builds usaram diretórios separados e permaneceram abertas simultaneamente; a lista inicial mostrava 30 itens em cada uma.

Em cada uma de dez rodadas por build, a automação mudou o filtro para Vídeos e depois voltou para Todos. Antes de cada retorno, confirmou que Vídeos estava vazio; depois, confirmou o primeiro item e o botão para mostrar mais de um total de 5.000. As duas primeiras renderizações de cada build serviram de aquecimento e não constam na tabela. O relógio instrumentado mediu o trecho síncrono do componente Rust desde a leitura do catálogo até a construção do resultado `rsx!`, incluindo a filtragem e as estruturas de ordenação. Não mediu o processamento posterior do Dioxus, a comunicação com a WebView nem o quadro visível. As primeiras cinco rodadas foram na ordem anterior–otimizada e as cinco restantes na ordem inversa. Os valores estão em [view-clones.tsv](benchmarks/view-clones.tsv).

| Build | Mediana | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| Antes | 1,805 ms | 1,662–2,023 ms | 10 |
| Cópia limitada aos itens exibidos | 0,822 ms | 0,786–0,965 ms | 10 |

Uma amostragem separada da build anterior durante interações encontrou cópias de `Media` e alocações no caminho do componente, mas não mediu sua participação exata no tempo total. A carga média de um minuto passou de 2,23 a 3,59 em dez núcleos, com outros aplicativos ativos. O mesmo processo foi usado em todas as rodadas de cada build; não foram medidas aberturas independentes.

**Resultado limitado:** o trecho síncrono medido foi menor após a alteração nesta fixture. A diferença entre medianas foi cerca de 0,98 ms; não há medição de quadro apresentado ou de tempo de interação completo que demonstre uma melhora perceptível. Esta comparação é entre duas versões da POC e não estabelece vantagem sobre o Bjorn SwiftUI, nem comportamento em bibliotecas reais.

## CPU na reprodução com janelas do mesmo tamanho

**Resultado: a amostra não demonstra uma vantagem de CPU da POC.** Em 17/11/2026, foram feitas cinco reproduções por cliente no mesmo Mac de dez núcleos lógicos. Uma cópia isolada Release do SwiftUI 0.2.25 e a POC Release no commit `18fad4c` acessaram o mesmo servidor de teste em `127.0.0.1:18081`, com um MP4 sintético de 30 segundos, 1280 × 720, 30 quadros/s, H.264 e áudio silencioso, de aproximadamente 20 MiB. A POC foi compilada em uma cópia temporária, com alteração apenas no tamanho inicial da janela; o macOS informou 900 × 450 pontos para ambas as janelas. A área ocupada pelo vídeo e os controles ainda diferem. Os aplicativos usaram dados isolados, permaneceram abertos e tiveram o player fechado entre rodadas; caches estavam aquecidos.

As ordens foram Swift–POC, POC–Swift, Swift–POC, POC–Swift e Swift–POC. A posição no servidor foi zerada entre as reproduções seguintes; na primeira rodada a POC retomou aos 10 segundos após a reprodução Swift, enquanto as demais começaram próximas de zero. A árvore de acessibilidade confirmou avanço em todos os players. Um processo externo leu `ps` aproximadamente a cada 200 ms; em cada janela de quatro segundos, o tempo de CPU acumulado entre a primeira e a última leitura foi dividido pelo intervalo efetivamente observado. O percentual considera 100% para um núcleo lógico. Os intervalos e valores por rodada estão em [playback-equal-window.tsv](benchmarks/playback-equal-window.tsv).

| Processos medidos | Mediana de CPU | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI, processo principal | 9,25% | 8,76–9,78% | 5 |
| Dioxus, principal e processos WebKit de conteúdo, GPU e rede | 10,80% | 7,51–10,88% | 5 |

Os três processos WebKit observados encerraram após o fechamento da POC, enquanto o cliente Swift permaneceu aberto. As leituras cobriram entre 3,665 e 3,898 segundos por rodada. A carga média de um minuto foi 1,99 antes da preparação e 2,49 após as rodadas, com outros aplicativos em uso. A última rodada da POC ficou abaixo das demais; a origem da variação não foi identificada. Os registros do servidor não foram preservados por rodada, portanto não foi possível conferir individualmente todas as respostas HTTP ou quantificar erros.

A medição soma somente os processos indicados, sem contabilizar GPU, decodificadores e serviços compartilhados do sistema. Ela não mede energia, latência de interação ou quadros apresentados; o vídeo, a rede local e a biblioteca são sintéticos, e as telas não são equivalentes. Os clientes não foram reiniciados entre rodadas e a primeira posição da POC diferiu das demais. Assim, apesar das janelas externas iguais, esta amostra não permite concluir que um cliente consuma mais CPU em uso geral nem que uma arquitetura seja mais rápida.

## CPU na reprodução com a base atualizada

Em uma repetição posterior com a POC atual, a inspeção visual mostrou o player inicialmente fora da área visível. Depois de rolar até ele, a captura da janela mostrou a área do vídeo preta enquanto o progresso avançava; uma captura do desktop constatou que as janelas de teste não estavam visíveis na área de trabalho naquele momento. Isso não permite determinar se a POC apresentava os quadros na tela. Essas leituras foram descartadas. As capturas do ensaio abaixo registraram o tamanho das janelas, mas não demonstram que o vídeo da POC estivesse visível durante cada leitura; portanto, a comparação de CPU também não isola o custo de apresentação do vídeo.

**Resultado: esta amostra não demonstra diferença de CPU entre os clientes.** Em 17/11/2026, foram feitas cinco reproduções por cliente no mesmo Mac de dez núcleos lógicos. A cópia Swift Release foi compilada a partir do código da branch `main` no commit `cca2f2d`; os arquivos dos clientes Apple são idênticos aos do commit `1e9b4eb`, correspondente ao Bjorn Desktop 0.2.25 instalado. A POC Release partiu do commit `8afe821`, com a dimensão inicial da janela ajustada somente na cópia de medição. Não foram alteradas as instalações em uso.

Ambos acessaram a API de mídia da POC isolada em `127.0.0.1:18081`, com o mesmo MP4 sintético de 30 segundos, H.264, 1280 × 720, 30 quadros/s, áudio silencioso e 20.562.956 bytes. A cópia Swift tinha identificador, sessões de download e diretório próprios, descoberta Bonjour desativada e o endereço local da fixture; a POC usou outro diretório. As capturas das duas janelas mediram 1800 × 900 pixels; o conteúdo, a fila e os controles são diferentes. Houve uma reprodução de aquecimento em cada cliente e os caches estavam aquecidos.

A ordem foi Swift–POC, POC–Swift, Swift–POC, POC–Swift e Swift–POC. Os aplicativos permaneceram abertos, mas apenas um player reproduzia em cada rodada. A posição no servidor foi zerada entre as rodadas; a árvore de acessibilidade mostrou início próximo de zero e avanço para pelo menos 13 segundos após cada leitura. Um processo externo consultou `ps` aproximadamente a cada 200 ms durante oito segundos; dividiu-se a variação do tempo de CPU dos processos pelo intervalo entre as primeiras e últimas leituras. Cada rodada teve 38 leituras. O percentual usa 100% para um núcleo lógico. Os dados por rodada estão em [playback-2026-source.tsv](benchmarks/playback-2026-source.tsv); o cálculo foi feito com o mesmo método de [sample_cpu.py](benchmarks/sample_cpu.py), passando o nome do cliente e os PIDs separados por vírgula.

| Processos medidos | Mediana de CPU | Faixa | Rodadas |
| --- | ---: | ---: | ---: |
| SwiftUI, processo principal | 9,48% | 9,35–9,87% | 5 |
| Dioxus, principal e WebKit de conteúdo, GPU e rede | 9,65% | 9,39–10,25% | 5 |

Os três processos WebKit contabilizados apareceram ao abrir a POC e desapareceram ao fechá-la, enquanto o cliente Swift permanecia aberto. A duração efetiva das leituras variou de 7,79 a 8,00 segundos. A carga média de um minuto era 3,16 antes e 3,05 depois, com outros aplicativos ativos. Os registros globais do servidor incluem aquecimento e rodadas: 24 respostas `206` para o arquivo e nenhum erro no arquivo; três consultas de legendas visuais retornaram `404`, pois a fixture não tinha essa legenda. Os registros não foram associados individualmente a cada rodada.

A variação se sobrepõe à diferença entre medianas. Esta leitura inclui apenas os processos indicados e não contabiliza o uso de GPU, decodificadores ou outros serviços compartilhados. Não mede energia, quadros apresentados, tempo de resposta ou desempenho em rede real, e as interfaces e funcionalidades não são equivalentes. Não houve reinicializações independentes entre rodadas. O limite interno não foi identificado nesta execução; portanto, o resultado não sustenta escolher uma arquitetura como mais rápida ou mais econômica.

## Memória da biblioteca com miniaturas na base atualizada

**Resultado limitado:** a soma dos footprints observados da POC foi maior nesta fixture, mas isso não estabelece memória exclusiva nem compara interfaces equivalentes. Em 17/11/2026, foram feitas cinco aberturas independentes por cliente no mesmo Mac de dez núcleos lógicos. A cópia Swift Release usou o código Apple de `cca2f2d`, idêntico nessa área ao Desktop 0.2.25 instalado, com identificador, sessões e diretório de downloads próprios, descoberta desativada e servidor de teste. A POC Release usou `4cd7c6f` com ajuste apenas no tamanho inicial da janela na cópia de medição. As instalações usuais permaneceram intactas.

O servidor isolado em `127.0.0.1:18081` forneceu 54 cópias de um MP4 sintético de 26.478 bytes, H.264, 320 × 240, 45 quadros/s e áudio AAC. As 54 miniaturas foram geradas antes da medição, com zero erros. Caches de disco e sistema estavam aquecidos. Em cada abertura, apenas o cliente medido estava aberto; a janela foi trazida à frente e a árvore de acessibilidade confirmou `Benchmark Video 00`, com 54 itens indicados pela POC. Após essa confirmação, aguardaram-se cinco segundos e leu-se `phys_footprint` com `footprint -p`. Capturas separadas mostraram janelas de 1800 × 900 pixels, mas o número de itens e a área das imagens não são equivalentes. A ordem foi Swift–POC, POC–Swift, Swift–POC, POC–Swift, Swift–POC.

| Processos medidos | Mediana por abertura | Faixa | Aberturas |
| --- | ---: | ---: | ---: |
| SwiftUI, processo principal | 66 MB | 66–66 MB | 5 |
| Dioxus, principal e WebKit de conteúdo, GPU e rede somados | 84,55 MB | 84,44–84,56 MB | 5 |

O `footprint` apresentou valores arredondados em MB para os processos principais, GPU e conteúdo; o processo de rede veio em KB e foi dividido por 1.024. A soma pode contar memória compartilhada mais de uma vez. O processo de conteúdo da POC marcou 42 MB, mas a origem interna dessa memória não foi perfilada. Os registros por processo e abertura estão em [memory-current.tsv](benchmarks/memory-current.tsv); [sample_memory.py](benchmarks/sample_memory.py) documenta a leitura e contagem de respostas.

Durante cada leitura, o servidor registrou 17 respostas de miniatura no SwiftUI e 11 na POC, todas HTTP 200. O log completo da fixture não registrou respostas HTTP de erro. A quantidade diferente reflete trabalho observável diferente e impede atribuir a diferença de footprint apenas à arquitetura. Os três processos WebKit observados deixaram de existir após fechar a POC; a carga média de um minuto passou de aproximadamente 2,68 a 2,33, com outros aplicativos ativos. Uma série exploratória anterior não foi incluída por não ter confirmado a janela em primeiro plano. Esta medição não avalia bibliotecas reais, consumo de energia, velocidade de abertura ou uso após rolagem.

## Diagnóstico de decodificação fora da área visível

Uma cópia temporária da POC baseada no commit `f223d9f` iniciou automaticamente o MP4 sintético do ensaio de CPU, sem trazer sua janela para a frente. Para permitir a leitura do quadro, a cópia adicionou `crossorigin` ao elemento de vídeo e a API temporária aceitou requisições CORS; essas alterações não foram aplicadas ao produto. Um callback da WebView desenhou o vídeo em um canvas após dois segundos e leu um pixel não preto, com o elemento em reprodução, estado de dados disponível e dimensões de 1280 × 720. O progresso local também avançou. O servidor e o cliente usaram dados isolados em loopback.

Essa observação confirma que a WebView decodificou conteúdo nessa execução. Ela não confirma que o quadro tenha sido apresentado no monitor, não compara a POC com o cliente Swift e não mede desempenho. A comparação de vídeo requer janelas efetivamente visíveis e condições equivalentes.
