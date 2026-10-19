# Bjorn para Chrome

Também aceita magnet colado no campo e URLs HTTP(S) de arquivo `.torrent`. Links `.torrent` têm envio por clique direito; para magnet, use o campo da extensão. O servidor precisa de aria2 (`brew install aria2`). Torrents ficam em `Torrents`, entram na fila persistente/DLQ e preservam parciais para retomada. Recarregue a extensão após atualizar.

1. Abra `chrome://extensions` e ative **Modo do desenvolvedor**.
2. Clique em **Carregar sem compactação** e selecione esta pasta `chrome-extension`.
3. Fixe o Bjorn na barra do Chrome. Abra um vídeo ou playlist do YouTube e clique na extensão; ou cole um link no campo.
4. Informe o endereço do servidor. No Mac que roda o Bjorn, use `http://localhost:8081`. Em outro computador, use o endereço do Mac na rede/Tailscale, por exemplo `http://macbook-air-de-andiso:8081`.
5. Clique em **Enviar para baixar** e autorize o acesso ao servidor escolhido. O endereço será lembrado.

Depois dessa configuração inicial, clique com o botão direito em um link do YouTube (inclusive na thumbnail que aponta para o vídeo) → **Enviar ao Bjorn Server**. Envia direto ao servidor salvo, sem abrir o formulário. O ícone da extensão mostra **OK** em verde quando o servidor aceita ou **!** em vermelho se falhar; passe o mouse para ver o motivo ou abra a extensão para consultar o último resultado. Sem servidor configurado ou sem permissão, o envio não acontece e o aviso orienta configurar pela extensão. Por enquanto, apenas links HTTPS de vídeos/playlists do YouTube são suportados.

O servidor baixa vídeo e áudio usando `POST /api/import/youtube`, como o compartilhamento do Mobile. Vídeos entram em `Shared`; playlists em `Shared/<nome da playlist>`. Acompanhe progresso e erros do download no Bjorn Server; os clientes recebem os arquivos pela sincronização normal da biblioteca.

O envio continua no service worker se o popup fechar; ao reabrir, ele mostra o último resultado. Aceitação significa que o servidor persistiu o link, não que o download terminou. Outras importações ativas não bloqueiam o recebimento: o link aguarda na fila do servidor. Há três tentativas de download antes de entrar na DLQ, com erro e ação de tentar novamente no Bjorn Server. Servidor offline gera erro no navegador, sem fila offline/reenvio automático na extensão Chrome. Em caso de timeout, confira a fila no servidor antes de enviar novamente. Reimportar uma playlist substitui os arquivos anteriores, conforme a regra existente do importador.

Sem scripts injetados nas páginas, acesso ao histórico ou dependências npm. `activeTab` lê a URL da aba apenas ao abrir a extensão; acesso HTTP é solicitado somente para o servidor informado. Não exponha a API do Bjorn publicamente: use rede local ou Tailscale. A extensão não transfere cookies do Chrome; o download usa o perfil configurado no servidor.

Após mudanças na extensão, clique em **Recarregar** em `chrome://extensions`.
