# Legendas locais opcionais

A busca ocorre somente pelo menu de clique direito de um vídeo pronto:
**Buscar legendas · português e inglês**. Não há varredura automática da biblioteca.
Ela exige LM Studio ativo em `127.0.0.1:1234`, um modelo já instalado e as
dependências opcionais no Python usado pelo daemon:

```sh
dist/bjorn-server/runtime/.venv/bin/python -m pip install -r bjorn-server/requirements-subtitles.txt
```

Ative o servidor local do LM Studio e selecione, nas configurações do Bjorn Server, um modelo disponível; para textos na imagem, escolha um modelo com visão.
Nesta instalação, foi escolhido `prism-ml/bonsai-27b` no LM Studio: o modelo anterior escolhido, `qwen/qwen3.8-27b`, não carregou por falta de memória. A escolha pode ser alterada nas configurações.
Sem LM Studio ou sem as dependências, o processamento não começa. Não há download
automático de modelos nem chamadas a modelos pagos.

O servidor identifica o título com LM Studio e busca português e inglês nos
provedores de legendas. O título e os metadados da obra são enviados a esses
provedores; o alinhamento com o áudio acontece no Mac. Os provedores
podem ficar indisponíveis, exigir autenticação ou não ter a obra. Se necessário,
adicione `Nome do vídeo.pt.srt` ou `Nome do vídeo.en.srt` junto ao vídeo.
O OpenSubtitles exige uma conta para download: o processo do daemon pode receber
`OPENSUBTITLES_USERNAME` e `OPENSUBTITLES_PASSWORD` no ambiente. Essas credenciais
não são incluídas na biblioteca nem retornadas pela API de status.

O ffsubsync estima um único deslocamento usando um trecho de até cinco minutos,
a partir de um minuto antes da primeira fala da legenda. Esse deslocamento é
aplicado à legenda inteira, mantendo os intervalos originais entre as falas.
Não há IA nem tokens no alinhamento. A busca não traduz mais idiomas ausentes
automaticamente; o LM Studio é usado apenas para identificar o título.
O resultado é rejeitado se perder falas, produzir deslocamentos inconsistentes
ou tempos inválidos. Um deslocamento global não corrige diferenças de cortes
nem deriva causada por edições/framerates diferentes.
Uma solicitação manual busca opções adicionais mesmo se português e inglês já
estiverem embutidos. As faixas existentes são copiadas, não substituídas. Novas
faixas recebem identificação de origem. Resultados idênticos à referência
existente não são duplicados.

O arquivo final mantém as trilhas originais, sem reencodar áudio ou vídeo, e
inclui as novas legendas, com português antes de inglês. O original é retido
em `.bjorn-originals`; a publicação é atômica. As legendas são faixas internas
selecionáveis pelos leitores, não texto gravado sobre a imagem. Falhas ficam
registradas no SQLite da biblioteca; para tentar novamente, use o mesmo menu
do vídeo. Pedidos manuais interrompidos retomam após reiniciar o daemon; registros
da antiga varredura automática não geram novas buscas.

## Gerar legenda · Beta

A opção está sempre visível no menu de vídeos compatíveis, sem exigir tentativa
externa anterior. A API também permite pedidos diretos. O vídeo precisa estar
pronto e as dependências locais disponíveis; pedidos duplicados em andamento
continuam bloqueados. Não há geração automática: o usuário precisa solicitá-la.

No menu de um vídeo pronto, escolha **Gerar legenda · Beta…**, selecione o
idioma do áudio (automático, inglês, português, francês, japonês, chinês ou
coreano) e a saída em português ou inglês. O pedido é persistido na mesma fila
local de legendas; não existe geração automática nem chamadas a provedores de
legendas nesta ação. Pedidos duplicados para o mesmo vídeo em andamento são
recusados. O áudio é sempre transcrito no idioma original detectado. Se a saída
for em outro idioma, o texto é traduzido pelo modelo LM Studio selecionado; se os
idiomas coincidirem, não precisa de LM Studio.

Whisper small multilíngue, via `faster-whisper`, analisa a **primeira trilha de
áudio**, não os quadros do vídeo. O processamento roda no Mac em CPU/int8, um
pedido por vez. O primeiro uso baixa cerca de 500 MB do Hugging Face, e o modelo
fica no cache do usuário para uso local posterior. O conteúdo não é enviado a
uma API de IA. A detecção de voz reduz transcrição de silêncio, mas não elimina
erros ou alucinações. Arquivos longos podem demorar horas. A transcrição ocorre
num processo separado, encerrado se o daemon parar; pedidos interrompidos voltam
à fila. A tradução parte da transcrição original e preserva os tempos de cada fala.

O resultado fica em `Nome.generated.pt.srt` ou `Nome.generated.en.srt` e também
como uma nova faixa interna **gerada por IA · Beta**. Refazer a geração atualiza
esse SRT e adiciona uma nova faixa, preservando todas as anteriores. Português
fica antes de inglês e os demais idiomas mantêm sua ordem. Áudio e vídeo são
copiados sem recodificação; o original é preservado. O cliente recebe as novas
legendas pelo mesmo patch incremental descrito abaixo. Revise o resultado:
os seis idiomas de entrada são aceitos, mas não há garantia de precisão.

API local: `POST /api/admin/subtitles/generate` com
`{"path":"Filme.mp4","target":"pt","source":"auto"}` retorna `202` após
persistir o pedido. Idiomas fora das opções são rejeitados com `422`.

## Atualizar clientes já baixados

O catálogo anuncia uma revisão do arquivo. Clientes com um vídeo completo de
uma revisão anterior solicitam `/api/media/{id}/subtitle-patch`, informando
SHA-256 e tamanho da cópia local. O servidor compara os pacotes de vídeo/áudio
com o original preservado e envia apenas novas legendas, cabeçalhos MP4 e
instruções para reaproveitar bytes locais. Não há recodificação nem transferência
dos pacotes de vídeo/áudio. O resultado deve ter exatamente o SHA-256 do arquivo
atual do servidor antes de substituir atomicamente a cópia local.

É necessário espaço temporário para reconstruir o MP4 no dispositivo. Downloads
incompletos não recebem patches. Uma falha mantém o vídeo local e permite nova
tentativa na reconexão. Não se inicia um download completo como fallback
silencioso. Atualizações que também mudam vídeo/áudio, ou cuja versão original
não foi preservada no servidor, são recusadas; nesse caso o usuário pode remover
a cópia local e solicitar um download completo explicitamente.
