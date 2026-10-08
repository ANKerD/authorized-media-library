# Biblioteca pessoal de mídia

Os arquivos ficam exclusivamente no computador que executa o servidor doméstico. O Google Cloud é apenas um plano de controle: ele anuncia o endpoint do computador quando este envia heartbeat e guarda o ponto de reprodução. Não há Cloud Storage, URL assinada ou tráfego de mídia pelo Cloud Run.

## Arquitetura

```text
iPhone ── download direto ──> servidor doméstico / pasta de mídia
   │                                  │ heartbeat
   └──── Cloud Run + Firestore <──────┘
             presença do nó + progresso
```

O app só baixa quando encontra um nó com heartbeat recente e o endpoint local responde. Se o computador estiver desligado, fora da rede alcançável ou sem internet, a sincronização fica indisponível e os arquivos já baixados continuam disponíveis no iPhone.

## Bjorn Server

Crie uma pasta fora deste repositório com suas mídias autorizadas. Subpastas viram pastas na biblioteca automaticamente; arquivos na raiz ficam em **Sem pasta**. Uma imagem chamada `__thumb__` (por exemplo, `__thumb__.jpg`) numa pasta é a capa dos áudios e vídeos dela e não aparece como item da biblioteca. Sem capa, o cliente gera uma prévia de um frame do vídeo com contraste alto.

```bash
cd bjorn-server
/usr/bin/python3 bjorn_server.py
```

Na primeira inicialização, o app cria seu ambiente Python local e instala o motor do servidor. Escolha a pasta de mídias, informe o ID da biblioteca e a URL local deste Mac alcançável pelo iPhone. O Bjorn Server executa em `0.0.0.0:8081` e envia heartbeat ao plano de controle. Esta primeira versão é segura para LAN confiável: não exponha a porta do Mac diretamente à internet. Para uso fora de casa, configure antes uma VPN privada; encaminhamento de porta público não faz parte desta implementação.

Na página do plano de controle, cole a URL de um vídeo, Short ou playlist pública/não listada do YouTube para obter e copiar links estáveis. A consulta não baixa vídeos nem retorna URLs temporárias de reprodução.

No Bjorn Server, informe a mesma URL no campo **YouTube** e escolha **Baixar vídeo ou playlist**. O app pede confirmação e executa `yt-dlp` localmente; os arquivos ficam na pasta de mídia escolhida e entram na biblioteca automaticamente.

## Cloud Run (plano de controle)

```bash
gcloud services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com firestore.googleapis.com
gcloud builds submit . --region=southamerica-east1 --config=cloudbuild.yaml --substitutions='_IMAGE=southamerica-east1-docker.pkg.dev/SEU_PROJETO/cloud-run-source-deploy/authorized-media-library:latest'
gcloud run deploy authorized-media-library --image=southamerica-east1-docker.pkg.dev/SEU_PROJETO/cloud-run-source-deploy/authorized-media-library:latest --region=southamerica-east1 --allow-unauthenticated
```

O backend exige apenas Firestore. O bucket criado pela versão anterior não é usado nem recebe novos arquivos; ele foi preservado para não apagar dados sem solicitação explícita.

## Bjorn Client (iOS)

Informe a URL HTTP do **Bjorn Server** em **Configurações** para uso inteiramente local; o Cloud Run é opcional e só serve para descobrir o servidor fora da rede local. O aplicativo baixa arquivos de vídeo e áudio diretamente. Para HTTP na rede local, o alvo iOS precisa declarar uso de rede local e uma exceção ATS apropriada; prefira HTTPS atrás de uma VPN quando possível. O diretório [`ios/`](ios/README.md) descreve as limitações de tarefas em background.
