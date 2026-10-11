# Bjorn Deck

Cliente Steam Deck: descoberta local por Bonjour, streaming e downloads em `~/Downloads/Bjorn`. Fora da LAN, conecta aos servidores privados Tailscale configurados, sem relay Google.

## Usar no Steam Deck

1. Baixe o arquivo `Bjorn Deck-*.AppImage` da release e marque-o como executavel no Desktop Mode.
2. Instale e conecte o Tailscale oficial. Configure `http://IP-TAILSCALE:8081` em **Bjorn Servers no Tailscale**; vários endereços podem ser separados por espaço.
3. No Steam, use **Add a Non-Steam Game** para adicionar o AppImage. Selecione o layout **Gamepad** no Steam Input; mouse/teclado também funcionam.

O cache e as configuracoes ficam em `~/.config/Bjorn Deck`. Remover um download pelo app o remove somente deste Deck; a biblioteca no Bjorn Server nao e alterada.

## Controles no Deck

Touch funciona na linha inteira, controles e sliders. Segure uma linha para abrir o menu; arraste para a direita para enfileirar e para a esquerda para remover o download local. A ação acontece apenas ao soltar depois do limiar; voltar antes de soltar cancela. O aviso tátil depende do suporte do dispositivo/Steam Input.

Com um controle conectado: **D-pad ou analógico vertical** move o foco, **A** aciona, **X** abre o menu da linha, **B** volta/fecha, **Y** entra em tela cheia, **Menu** abre a fila de reprodução e **View** abre os downloads. Esquerda/direita ajustam sliders e seletores; fora deles, esquerda volta e direita avança o foco.

## Funcionalidades

- Vídeo, música, podcast e documentos; PDF/EPUB/CBZ/CBR abrem no aplicativo padrão depois do download.
- Fila de reprodução de um único tipo de mídia, próxima faixa automática e ordem aleatória apenas para músicas. Clicar numa música inclui as seguintes da pasta; outras mídias começam sozinhas.
- Player próprio com seek, velocidade de 0,5× a 4× em passos de 0,05 e controles que desaparecem após três segundos em tela cheia. Fila e velocidade abrem lateralmente.
- Seis efeitos MilkDrop via Butterchurn, com renderização limitada a 30 fps, resolução interna 640×360 e opção sem efeito. Pausa e janela oculta interrompem a renderização.
- Downloads com progresso em bytes, seis vagas, cancelamento e prioridade com interrupção de outro download. O interrompido volta para a fila; sua transferência recomeça quando houver vaga. Confirmação nativa para lotes acima de 1 GB.
- Limite de armazenamento de 1 a 900 GB, ou sem limite; intenção de download por dispositivo e progresso máximo sincronizados diretamente com cada servidor. Alterações offline são reenviadas na reconexão.
- Catálogo preservado offline; arquivos sem cópia local ficam indisponíveis. Exclusões confirmadas pelo servidor removem também a cópia local. Música não exibe indicador de visto; demais mídias usam progresso cinza e “Visto” a partir de 90%.
- Reordenação da biblioteca por arrastar com persistência no servidor; ícones outlined, alvos de toque de 44 px, miniaturas compactas e títulos com quebra de linha.

## Diferenças de plataforma e validação

Linux não oferece o seletor AirPlay nativo do iOS. Para TV, use a saída de vídeo do Deck/dock; transmitir por AirPlay não está implementado no Deck.

**Áudio e legendas do servidor** usa o HLS existente do Bjorn para selecionar trilhas de vídeo, preferindo português. Requer servidor acessível. A reprodução offline usa os codecs do Electron; trilhas embutidas não expostas pelo Chromium podem ser abertas pelo menu **Abrir no player do sistema**, com um player compatível instalado.

A sincronização automática atual usa qualquer conexão disponível; não diferencia Wi-Fi de rede móvel. O AppImage é Linux x64. Foram verificados no Mac o empacotamento, downloads HTTP reais, preempção das seis vagas, Range, cache offline/reconexão e a interface Chromium em 1280×800, incluindo áudio, MilkDrop, painéis laterais e troca HLS entre japonês/inglês com legenda portuguesa. Game Mode, controle físico, vibração, áudio/decodificação no SteamOS e consumo de bateria ainda precisam de validação no Deck.

## Desenvolvimento e pacote

```sh
cd steamdeck
npm install
npm start
npm run package:linux
```

O pacote Linux é criado em `steamdeck/dist/`. O campo **Servidor manual** continua disponível, sem desabilitar Bonjour. Veja [acesso, restrições e migração](../bjorn-server/TAILSCALE.md).
