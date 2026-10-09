# Bjorn Deck

Cliente Steam Deck para a biblioteca Bjorn. Ele descobre servidores na rede local por mDNS, reproduz por streaming e baixa para `~/Downloads/Bjorn`; quando a rede local nao encontra o servidor, usa o relay Cloud Run ja configurado pelo Bjorn Server.

## Usar no Steam Deck

1. Baixe o arquivo `Bjorn Deck-*.AppImage` da release e marque-o como executavel no Desktop Mode.
2. Abra-o uma vez e configure a chave do relay se o servidor nao aparecer automaticamente na rede local.
3. No Steam, use **Add a Non-Steam Game** para adicionar o AppImage. O Steam Input pode ser usado como mouse/teclado; os botoes e os controles de midia recebem foco normalmente.

O cache e as configuracoes ficam em `~/.config/Bjorn Deck`. Remover um download pelo app o remove somente deste Deck; a biblioteca no Bjorn Server nao e alterada.

## Controles no Deck

Touch funciona diretamente nas linhas, controles e sliders. Com um controle conectado: **D-pad ou analógico vertical** move o foco, **A** aciona o elemento selecionado, **B/D-pad esquerdo** volta ou fecha a fila, **D-pad direito** confirma, **Y** abre o vídeo em tela cheia e **Menu** abre a fila de downloads.

## Desenvolvimento e pacote

```sh
cd steamdeck
npm install
npm start
npm run package:linux
```

O pacote Linux e criado em `steamdeck/dist/`. Para desenvolvimento local, informe `http://IP-DO-BJORN-SERVER:8081` em **Servidor manual**. A chave do relay e a URL do Cloud Run sao configuradas apenas no dispositivo, nunca gravadas no repositorio.
