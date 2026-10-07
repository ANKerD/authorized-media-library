# Biblioteca pessoal de mídia autorizada

MVP para catálogo de arquivos que você possui ou tem permissão para hospedar. Não integra YouTube, não faz download/extrai conteúdo de plataformas de terceiros e não contorna restrições.

## Arquitetura

`Web estática + API FastAPI` roda no Cloud Run. Metadados ficam no Firestore; os binários permanecem no Cloud Storage. O endpoint emite URL V4 de leitura válida por 15 minutos. O app SwiftUI só reproduz arquivos totalmente baixados, mostra fila/progresso/falha de download e usa `URLSession` de background para mídia autorizada, mantendo uma cota local com remoção LRU. No modo Wi‑Fi, todos os itens são enfileirados em uma sessão que não usa dados móveis; no modo manual, downloads individuais podem usar dados móveis e o lote depende da opção explícita em Configurações. Pastas são documentos `folders`, referenciados por `folder_id` nos itens; cada uma tem o botão de download em lote sempre visível. A ordem de playlists é gravada no campo Firestore `position` pelo endpoint `PUT /api/playlists/order`, então é recuperada em qualquer dispositivo na próxima atualização. A posição de reprodução é salva por usuário em `playback_progress` ao pausar, a cada 10 segundos e ao sair do app; a próxima reprodução a retoma por padrão.

Esta primeira versão não tem autenticação: `owner_id` é apenas um identificador de demonstração. Não exponha a URL publicamente nem use dados privados antes de adicionar autenticação e autorização por item.

## Provisionamento e deploy (GCP)

Pré-requisito: `gcloud` instalado, uma conta/projeto GCP e faturamento habilitado. Nenhuma credencial é presumida.

```bash
cd authorized-media-library
export PROJECT_ID="seu-projeto"
export REGION="us-central1"
export BUCKET="${PROJECT_ID}-authorized-media"
gcloud auth login
gcloud config set project "$PROJECT_ID"
gcloud services enable run.googleapis.com cloudbuild.googleapis.com firestore.googleapis.com storage.googleapis.com iamcredentials.googleapis.com
gcloud firestore databases create --location="$REGION"
gcloud storage buckets create "gs://$BUCKET" --location="$REGION" --uniform-bucket-level-access
gcloud run deploy authorized-media-library --source . --region="$REGION" --allow-unauthenticated --set-env-vars="MEDIA_BUCKET=$BUCKET,CORS_ORIGINS=*"
```

Para URLs assinadas no Cloud Run, conceda ao service account de execução a capacidade de assinar blobs (o comando abaixo usa o service account padrão de Compute; prefira uma conta dedicada em produção):

```bash
export PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
gcloud projects add-iam-policy-binding "$PROJECT_ID" --member="serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" --role="roles/iam.serviceAccountTokenCreator"
gcloud storage buckets add-iam-policy-binding "gs://$BUCKET" --member="serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" --role="roles/storage.objectViewer"
```

Abra a URL retornada pelo deploy. Antes de registrar um item, envie o arquivo autorizado para o bucket, por exemplo:

```bash
gcloud storage cp ./meu-video.mp4 "gs://$BUCKET/media/meu-video.mp4"
```

## Variáveis

| Variável | Obrigatória | Uso |
| --- | --- | --- |
| `MEDIA_BUCKET` | sim | bucket Cloud Storage com os arquivos |
| `CORS_ORIGINS` | não | origens separadas por vírgula; padrão `*` para este MVP |
| `PORT` | não | fornecida pelo Cloud Run; padrão `8080` |

## Desenvolvimento e checks

```bash
cd backend
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
gcloud auth application-default login
export MEDIA_BUCKET=meu-bucket
uvicorn app.main:app --reload
curl http://127.0.0.1:8000/api/health
```

Para build local do container, execute na raiz: `docker build -f backend/Dockerfile .`.

O diretório [`ios/`](ios/README.md) contém a app SwiftUI. O iOS decide quando tarefas de background recebem tempo de execução; por isso a sincronização não é garantida imediatamente nem pode contornar regras de energia/rede do sistema.
