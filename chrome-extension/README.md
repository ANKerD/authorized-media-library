# Bjorn para Chrome

Também aceita magnet colado no campo e URLs HTTP(S) de arquivo `.torrent`. Links `.torrent` têm envio por clique direito; para magnet, use o campo da extensão. O servidor precisa de aria2 (`brew install aria2`). Torrents ficam em `Torrents`, entram na fila persistente/DLQ e preservam parciais para retomada. Recarregue a extensão após atualizar.

1. Abra `chrome://extensions` e ative **Modo do desenvolvedor**.
2. Clique em **Carregar sem compactação** e selecione esta pasta `chrome-extension`.
3. Fixe o Bjorn na barra do Chrome. Abra uma página com mídia, um link do Google Drive e clique na extensão; ou cole um link no campo.
4. Informe o endereço do servidor. No Mac que roda o Bjorn, use `http://localhost:8081`. Em outro computador, use o nome MagicDNS ou o endereço Tailscale do servidor, por exemplo `http://bjorn-server:8081`.
5. Escolha **Áudio / música**, **Podcast** ou **Vídeo**. As duas primeiras opções baixam somente áudio. Para vídeo, clique em **Consultar vídeo**, escolha a resolução com o tamanho estimado e confirme o envio. Autorize o acesso ao servidor escolhido; o endereço será lembrado. A estimativa inclui áudio e uma margem de 5%, mas pode variar após conversão.

Depois dessa configuração inicial, clique com o botão direito em qualquer link HTTP/HTTPS → **Enviar ao Bjorn Server**. A janela de confirmação permite escolher tipo e resolução antes do envio ao servidor salvo. O ícone da extensão mostra **OK** em verde quando o servidor aceita ou **!** em vermelho se falhar; passe o mouse para ver o motivo ou abra a extensão para consultar o último resultado.

O servidor consulta metadados em `POST /api/import/preview` e recebe a escolha em `POST /api/import`, como o compartilhamento do Mobile. Os links entram em `Shared`; playlists em `Shared/<nome da playlist>`. A consulta não baixa a mídia. Para playlists, o tamanho é a soma estimada dos itens, usando a resolução selecionada como limite máximo. Acompanhe progresso e erros do download no Bjorn Server; os clientes recebem os arquivos pela sincronização normal da biblioteca.

O envio continua no service worker se o popup fechar; ao reabrir, ele mostra o último resultado. Aceitação significa que o servidor persistiu o link, não que o download terminou. Outras importações ativas não bloqueiam o recebimento: o link aguarda na fila do servidor. Há três tentativas de download antes de entrar na DLQ, com erro e ação de tentar novamente no Bjorn Server. Servidor offline gera erro no navegador, sem fila offline/reenvio automático na extensão Chrome. Em caso de timeout, confira a fila no servidor antes de enviar novamente. Reimportar uma playlist substitui os arquivos anteriores, conforme a regra existente do importador.

Sem scripts injetados nas páginas, acesso ao histórico ou dependências npm. `activeTab` lê a URL da aba apenas ao abrir a extensão; acesso HTTP é solicitado somente para o servidor informado. Não exponha a API do Bjorn publicamente: use rede local ou Tailscale. A extensão não transfere cookies do Chrome; o download usa o perfil configurado no servidor.

Após mudanças na extensão, clique em **Recarregar** em `chrome://extensions`.

O servidor tenta URLs HTTP/HTTPS com yt-dlp, incluindo Google Drive e o extrator genérico. A resolução é opcional: sem metadados, envie o link para tentar a melhor qualidade disponível. Links privados dependem das permissões e da sessão configurada no servidor; um envio aceito não garante que o site permita baixar.
