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

## Servidor doméstico

Crie uma pasta fora deste repositório com suas mídias autorizadas. Subpastas viram pastas na biblioteca automaticamente; arquivos na raiz ficam em **Sem pasta**.

```bash
cd home-server
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
export MEDIA_ROOT="/caminho/para/suas-midias"
export OWNER_ID="seu-id-da-biblioteca"
export CONTROL_PLANE_URL="https://SEU-CLOUD-RUN.run.app"
export NODE_URL="http://IP-LOCAL-DESTE-MAC:8081"
uvicorn main:app --host 0.0.0.0 --port 8081
```

`NODE_URL` precisa ser alcançável pelo iPhone. Esta primeira versão é segura para LAN confiável: não exponha a porta do Mac diretamente à internet. Para uso fora de casa, configure antes uma VPN privada; encaminhamento de porta público não faz parte desta implementação.

## Cloud Run (plano de controle)

```bash
gcloud services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com firestore.googleapis.com
gcloud builds submit . --region=southamerica-east1 --config=cloudbuild.yaml --substitutions='_IMAGE=southamerica-east1-docker.pkg.dev/SEU_PROJETO/cloud-run-source-deploy/authorized-media-library:latest'
gcloud run deploy authorized-media-library --image=southamerica-east1-docker.pkg.dev/SEU_PROJETO/cloud-run-source-deploy/authorized-media-library:latest --region=southamerica-east1 --allow-unauthenticated
```

O backend exige apenas Firestore. O bucket criado pela versão anterior não é usado nem recebe novos arquivos; ele foi preservado para não apagar dados sem solicitação explícita.

## iOS

Informe a URL do Cloud Run em **Configurações**. O aplicativo resolve o servidor doméstico pelo plano de controle e baixa seus arquivos diretamente. Para HTTP na rede local, o alvo iOS precisa declarar uso de rede local e uma exceção ATS apropriada; prefira HTTPS atrás de uma VPN quando possível. O diretório [`ios/`](ios/README.md) descreve as limitações de tarefas em background.
