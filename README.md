# Biblioteca pessoal de mídia

Os arquivos ficam exclusivamente no computador que executa o servidor doméstico. O Bjorn Server anuncia a biblioteca automaticamente na rede local por Bonjour/mDNS; não há Cloud Run, Cloud Storage, IP fixo ou tráfego de mídia fora da LAN.

## Arquitetura

```text
iPhone ── Bonjour/mDNS ──> servidor doméstico / pasta de mídia
   └──── download direto ───────────────────────> arquivos locais
```

O app descobre o servidor ao abrir e baixa diretamente dele. Se o computador estiver desligado ou o iPhone estiver em outra rede, a sincronização fica indisponível e os arquivos já baixados continuam disponíveis no iPhone.

## Bjorn Server

Crie uma pasta fora deste repositório com suas mídias autorizadas. Subpastas viram pastas na biblioteca automaticamente; arquivos na raiz ficam em **Sem pasta**. Uma imagem chamada `__thumb__` (por exemplo, `__thumb__.jpg`) numa pasta é a capa dos áudios e vídeos dela e não aparece como item da biblioteca. Sem capa, o cliente gera uma prévia de um frame do vídeo com contraste alto.

```bash
cd bjorn-server
/usr/bin/python3 bjorn_server.py
```

Na primeira inicialização, o app cria seu ambiente Python local e instala o motor do servidor. Escolha a pasta de mídias e inicie: o Bjorn Server executa em `0.0.0.0:8081` e anuncia-se automaticamente ao iPhone na mesma rede. Esta primeira versão é segura para LAN confiável: não exponha a porta do Mac diretamente à internet. Para uso fora de casa, configure antes uma VPN privada; encaminhamento de porta público não faz parte desta implementação.

No Bjorn Server, informe uma URL de vídeo, Short ou playlist pública/não listada do YouTube no campo **YouTube** e escolha **Baixar vídeo ou playlist**. O app pede confirmação e executa `yt-dlp` localmente; os arquivos ficam na pasta de mídia escolhida e entram na biblioteca automaticamente.

## Bjorn Client (iOS)

Não é preciso preencher nada em **Configurações**: o app encontra o Bjorn Server automaticamente por Bonjour. O campo de servidor manual é só uma alternativa para VPNs ou redes que bloqueiam multicast. O aplicativo baixa arquivos de vídeo e áudio diretamente. Para HTTP na rede local, o alvo iOS declara uso de rede local e uma exceção ATS apropriada; prefira HTTPS atrás de uma VPN quando possível. O diretório [`ios/`](ios/README.md) descreve as limitações de tarefas em background.
