use crate::{
    create_media_partial, download_sync, fetch, media_base_for, media_path, Library, Media,
    Transfer,
};
use tokio::io::AsyncWriteExt;

const MEDIA_CHANGED: &str = "A mídia mudou no servidor; atualize a biblioteca e tente novamente.";

#[derive(Clone)]
pub(super) enum DownloadEvent {
    Progress(Transfer),
    Retry(String),
    Finished(Result<(), String>),
}

async fn download_once(
    item: &Media,
    full_update: bool,
    fallback_base: &str,
    updates: &tokio::sync::watch::Sender<Option<DownloadEvent>>,
) -> Result<(), String> {
    if !download_sync::transfer_requested(item, full_update)? {
        return Err("Download cancelado.".into());
    }
    let target = media_path(item).ok_or("Identificador de mídia inválido")?;
    tokio::fs::create_dir_all(target.parent().ok_or("Diretório inválido")?)
        .await
        .map_err(|e| e.to_string())?;
    let mut partial = None;
    let result = async {
        let client = reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(10))
            .read_timeout(std::time::Duration::from_secs(30))
            .build()
            .map_err(|e| e.to_string())?;
        let base = media_base_for(&item.server_id).unwrap_or_else(|_| fallback_base.to_owned());
        let url = format!("{base}/api/media/{}", item.id);
        let mut response = client
            .get(&url)
            .send()
            .await
            .map_err(|e| e.to_string())?
            .error_for_status()
            .map_err(|e| e.to_string())?;
        if !download_sync::transfer_requested(item, full_update)? {
            return Err("Download cancelado.".into());
        }
        let revision_headers = response
            .headers()
            .get("x-bjorn-revision")
            .and_then(|v| v.to_str().ok())
            .zip(
                response
                    .headers()
                    .get("x-bjorn-server-id")
                    .and_then(|v| v.to_str().ok()),
            );
        if revision_headers.is_some_and(|(revision, owner)| {
            Some(revision) != item.revision.as_deref() || owner != item.server_id
        }) {
            return Err(MEDIA_CHANGED.into());
        }
        let supports_revision = revision_headers.is_some();
        let expected = response.content_length();
        let total = expected.or(item.size);
        updates.send_replace(Some(DownloadEvent::Progress(Transfer {
            received: 0,
            total,
            started: true,
        })));
        let mut last_update = std::time::Instant::now();
        let (path, file) = create_media_partial(&target)?;
        partial = Some(path.clone());
        let mut file = tokio::fs::File::from_std(file);
        let mut bytes = 0;
        let mut last_check = std::time::Instant::now();
        while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
            if last_check.elapsed() >= std::time::Duration::from_millis(250) {
                if !download_sync::transfer_requested(item, full_update)? {
                    return Err("Download cancelado.".into());
                }
                last_check = std::time::Instant::now();
            }
            file.write_all(&chunk).await.map_err(|e| e.to_string())?;
            bytes += chunk.len() as u64;
            if bytes == chunk.len() as u64
                || last_update.elapsed() >= std::time::Duration::from_millis(500)
                || total == Some(bytes)
            {
                updates.send_replace(Some(DownloadEvent::Progress(Transfer {
                    received: bytes,
                    total,
                    started: true,
                })));
                last_update = std::time::Instant::now();
            }
        }
        if expected.is_some_and(|size| size != bytes) || item.size.is_some_and(|size| size != bytes)
        {
            return Err("O tamanho recebido não corresponde ao arquivo do servidor.".to_owned());
        }
        file.sync_all().await.map_err(|e| e.to_string())?;
        if supports_revision {
            let head = client
                .head(&url)
                .timeout(std::time::Duration::from_secs(5))
                .send()
                .await
                .map_err(|e| e.to_string())?
                .error_for_status()
                .map_err(|e| e.to_string())?;
            let revision = head
                .headers()
                .get("x-bjorn-revision")
                .and_then(|v| v.to_str().ok());
            let owner = head
                .headers()
                .get("x-bjorn-server-id")
                .and_then(|v| v.to_str().ok());
            if revision != item.revision.as_deref() || owner != Some(item.server_id.as_str()) {
                return Err(MEDIA_CHANGED.into());
            }
        } else {
            let catalog: Library = fetch(format!("{base}/api/library")).await?;
            if catalog.server_id != item.server_id
                || !catalog
                    .media
                    .iter()
                    .any(|entry| entry.id == item.id && entry.revision == item.revision)
            {
                return Err(MEDIA_CHANGED.into());
            }
        }
        download_sync::commit_transfer(item, full_update, &path, &target)?;
        Ok(())
    }
    .await;
    if result.is_err() {
        if let Some(path) = partial {
            let _ = tokio::fs::remove_file(path).await;
        }
    }
    result
}

struct DownloadJob {
    item: Media,
    full_update: bool,
    fallback_base: String,
    updates: tokio::sync::watch::Sender<Option<DownloadEvent>>,
    ready_at: tokio::time::Instant,
}

fn queue_notify() -> &'static tokio::sync::Notify {
    static NOTIFY: std::sync::OnceLock<tokio::sync::Notify> = std::sync::OnceLock::new();
    NOTIFY.get_or_init(tokio::sync::Notify::new)
}

pub(super) fn changed() {
    queue_notify().notify_one();
}

async fn run_download_queue(mut incoming: tokio::sync::mpsc::UnboundedReceiver<DownloadJob>) {
    let (finished, mut completions) =
        tokio::sync::mpsc::unbounded_channel::<(DownloadJob, Result<(), String>)>();
    let mut pending = std::collections::VecDeque::<DownloadJob>::new();
    let mut active = 0usize;
    let mut applied_priority: Option<(String, String, u64)> = None;
    loop {
        while let Ok(job) = incoming.try_recv() {
            pending.push_back(job);
        }
        while active < 6 {
            let state = download_sync::read_existing();
            let priority_request =
                download_sync::priority_request(&state).filter(|(owner, id, generation)| {
                    !applied_priority
                        .as_ref()
                        .is_some_and(|(a, b, c)| a == owner && b == id && c == generation)
                });
            let priority = priority_request.and_then(|(owner, id, _)| {
                pending
                    .iter()
                    .position(|job| job.item.server_id == owner && job.item.id == id)
            });
            let next = priority.or_else(|| {
                pending
                    .iter()
                    .position(|job| job.ready_at <= tokio::time::Instant::now())
            });
            let Some(index) = next else { break };
            let job = pending.remove(index).expect("Índice da fila válido");
            if priority == Some(index) {
                applied_priority = priority_request
                    .map(|(owner, id, generation)| (owner.to_owned(), id.to_owned(), generation));
            }
            if matches!(
                download_sync::transfer_requested(&job.item, job.full_update),
                Ok(false)
            ) {
                job.updates.send_replace(Some(DownloadEvent::Finished(Err(
                    "Download cancelado.".into()
                ))));
                continue;
            }
            active += 1;
            job.updates
                .send_replace(Some(DownloadEvent::Progress(Transfer {
                    received: 0,
                    total: job.item.size,
                    started: true,
                })));
            let finished = finished.clone();
            let item = job.item.clone();
            let base = job.fallback_base.clone();
            let updates = job.updates.clone();
            let full_update = job.full_update;
            let task =
                tokio::spawn(
                    async move { download_once(&item, full_update, &base, &updates).await },
                );
            tokio::spawn(async move {
                let result = task
                    .await
                    .unwrap_or_else(|e| Err(format!("A transferência foi interrompida: {e}")));
                let _ = finished.send((job, result));
            });
        }
        let next_retry = if active < 6 {
            pending.iter().map(|job| job.ready_at).min()
        } else {
            None
        }
        .unwrap_or_else(|| tokio::time::Instant::now() + std::time::Duration::from_secs(86400));
        tokio::select! {
            Some(job) = incoming.recv() => pending.push_back(job),
            Some((mut job, result)) = completions.recv(), if active > 0 => {
                active -= 1;
                match result {
                    Ok(()) => { job.updates.send_replace(Some(DownloadEvent::Finished(Ok(())))); }
                    Err(error) if error == MEDIA_CHANGED || error == "Download cancelado." => { job.updates.send_replace(Some(DownloadEvent::Finished(Err(error)))); }
                    Err(error) => {
                        job.updates.send_replace(Some(DownloadEvent::Retry(error)));
                        job.ready_at = tokio::time::Instant::now() + std::time::Duration::from_secs(15);
                        pending.push_back(job);
                    }
                }
            }
            _ = queue_notify().notified() => {},
            _ = tokio::time::sleep_until(next_retry), if !pending.is_empty() && active < 6 => {},
        }
    }
}

pub(super) fn begin_download(
    item: &Media,
    full_update: bool,
) -> Result<tokio::sync::watch::Receiver<Option<DownloadEvent>>, String> {
    static QUEUE: std::sync::OnceLock<tokio::sync::mpsc::UnboundedSender<DownloadJob>> =
        std::sync::OnceLock::new();
    let queue = QUEUE.get_or_init(|| {
        let (sender, receiver) = tokio::sync::mpsc::unbounded_channel();
        tokio::spawn(run_download_queue(receiver));
        sender
    });
    let (updates, receiver) = tokio::sync::watch::channel(None);
    let job = DownloadJob {
        item: item.clone(),
        full_update,
        fallback_base: media_base_for(&item.server_id)?,
        updates,
        ready_at: tokio::time::Instant::now(),
    };
    queue
        .send(job)
        .map_err(|_| "Fila de downloads indisponível".to_owned())?;
    Ok(receiver)
}
