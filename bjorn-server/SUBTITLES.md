# Legendas locais opcionais

A busca ocorre somente pelo menu de clique direito de um vídeo pronto:
**Buscar legendas · português e inglês**. Não há varredura automática da biblioteca.
Ela exige Ollama ativo em `127.0.0.1:11434`, um modelo já instalado e as
dependências opcionais no Python usado pelo daemon:

```sh
dist/bjorn-server/runtime/.venv/bin/python -m pip install -r bjorn-server/requirements-subtitles.txt
```

Selecione um modelo instalado, como `qwen2.5:7b`, nas configurações do servidor.
Sem Ollama ou sem as dependências, o processamento não começa. Não há download
automático de modelos nem chamadas a modelos pagos.

O servidor identifica o título com Ollama e busca português e inglês nos
provedores de legendas. O título e os metadados da obra são enviados a esses
provedores; tradução e alinhamento com o áudio acontecem no Mac. Os provedores
podem ficar indisponíveis, exigir autenticação ou não ter a obra. Se necessário,
adicione `Nome do vídeo.pt.srt` ou `Nome do vídeo.en.srt` junto ao vídeo.
O OpenSubtitles exige uma conta para download: o processo do daemon pode receber
`OPENSUBTITLES_USERNAME` e `OPENSUBTITLES_PASSWORD` no ambiente. Essas credenciais
não são incluídas na biblioteca nem retornadas pela API de status.

Uma língua ausente pode ser traduzida da outra com Ollama. O ffsubsync alinha
as falas com o áudio. O resultado é rejeitado se perder falas ou produzir tempos
inválidos. Tradução automática não garante precisão, e autosync não corrige
necessariamente legendas feitas para uma edição diferente do filme.
Uma solicitação manual busca opções adicionais mesmo se português e inglês já
estiverem embutidos. As faixas existentes são copiadas, não substituídas. Novas
faixas recebem identificação de origem; traduções aparecem como **tradução local**.
Uma tradução da legenda embutida herda seus tempos; legendas externas passam pelo
alinhamento com áudio. Resultados idênticos à referência existente não são duplicados.

O arquivo final mantém as trilhas originais, sem reencodar áudio ou vídeo, e
inclui as novas legendas, com português antes de inglês. O original é retido
em `.bjorn-originals`; a publicação é atômica. As legendas são faixas internas
selecionáveis pelos leitores, não texto gravado sobre a imagem. Falhas ficam
registradas no SQLite da biblioteca; para tentar novamente, use o mesmo menu
do vídeo. Pedidos manuais interrompidos retomam após reiniciar o daemon; registros
da antiga varredura automática não geram novas buscas.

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
