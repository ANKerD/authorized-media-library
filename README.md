# Biblioteca pessoal de mídia

Os arquivos ficam exclusivamente no computador que executa o Bjorn Server. Na mesma rede, o iPhone encontra-o por Bonjour/mDNS e transfere diretamente. Fora da rede, o servidor abre um túnel WebSocket persistente de saída para o Cloud Run; o iPhone usa o Cloud Run como relay, sem IP fixo nem porta exposta no Mac.

## Arquitetura

```text
mesma rede: iPhone ── Bonjour/mDNS ──> Bjorn Server ──> pasta de mídia
outra rede: iPhone ── Cloud Run relay ── WebSocket persistente ──> Bjorn Server ──> pasta de mídia
```

O app tenta a rede local primeiro e só usa o relay quando ela não está disponível. Se o computador estiver desligado, os arquivos já baixados continuam disponíveis no iPhone.

## Bjorn Server

Crie uma pasta fora deste repositório com suas mídias autorizadas. Subpastas viram pastas na biblioteca automaticamente; arquivos na raiz ficam em **Sem pasta**. Uma imagem chamada `__thumb__` (por exemplo, `__thumb__.jpg`) numa pasta é a capa dos áudios e vídeos dela e não aparece como item da biblioteca. Sem capa, o cliente gera uma prévia de um frame do vídeo com contraste alto.

```bash
cd bjorn-server
/usr/bin/python3 bjorn_server.py
```

Na primeira inicialização, o app cria seu ambiente Python local e instala o motor do servidor. Escolha a pasta de mídias e inicie: o Bjorn Server executa em `0.0.0.0:8081` e anuncia-se automaticamente ao iPhone na mesma rede. Cada servidor tem uma identidade própria; o iPhone descobre todos os servidores na LAN e preserva-os para usar o túnel remoto quando estiverem fora da mesma rede. Não exponha a porta do Mac: o acesso remoto usa uma conexão de saída autenticada.

### Fallback remoto pelo Cloud Run

O relay requer uma configuração única de pareamento. Gere um ID e uma chave, mantenha a mesma chave no Cloud Run, no Bjorn Server e no iPhone:

```bash
export BJORN_TUNNEL_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
export BJORN_TUNNEL_SECRET="$(openssl rand -hex 32)"
gcloud run deploy authorized-media-library --image=SEU_IMAGE --region=southamerica-east1 --allow-unauthenticated --min-instances=1 --max-instances=1 --timeout=3600 --set-env-vars="BJORN_TUNNEL_SECRET=$BJORN_TUNNEL_SECRET"
```

No Bjorn Server, preencha **URL do Cloud Run**, **ID do servidor** e **Chave do túnel** antes de iniciar. A chave fica no Keychain do macOS; as demais configurações ficam em `~/Library/Application Support/Bjorn Server`. No iPhone, informe uma ou mais URLs do Cloud Run e a chave: os servidores online são descobertos automaticamente. O servidor reconecta automaticamente após uma queda ou reciclagem do Cloud Run.

No Bjorn Server, informe uma URL de vídeo, Short ou playlist pública/não listada do YouTube no campo **YouTube** e escolha **Baixar vídeo ou playlist**. O app pede confirmação e executa `yt-dlp` localmente; os arquivos ficam na pasta de mídia escolhida e entram na biblioteca automaticamente.

## Bjorn Client (iOS)

Não é preciso preencher nada em **Configurações** para a rede local: o app encontra o Bjorn Server automaticamente por Bonjour. O campo de servidor manual é uma alternativa para VPNs ou redes que bloqueiam multicast. Em outra rede, informe as URLs do Cloud Run e a chave do túnel. O aplicativo baixa arquivos de vídeo e áudio diretamente na LAN, ou através do relay autenticado. O diretório [`ios/`](ios/README.md) descreve as limitações de tarefas em background.
