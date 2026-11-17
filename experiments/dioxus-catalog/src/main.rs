use dioxus::prelude::*;
use serde::{Deserialize, Serialize};
use std::io::Write;

fn media_base() -> String {
    std::env::var("BJORN_POC_MEDIA")
        .unwrap_or_else(|_| "http://127.0.0.1:18081".into())
        .trim_end_matches('/')
        .into()
}
fn admin_base() -> String {
    std::env::var("BJORN_POC_ADMIN")
        .unwrap_or_else(|_| "http://127.0.0.1:18082".into())
        .trim_end_matches('/')
        .into()
}

#[derive(Clone, Default, Deserialize, Serialize)]
struct Library {
    folders: Vec<Folder>,
    media: Vec<Media>,
}
#[derive(Clone, Deserialize, Serialize)]
struct Folder {
    id: String,
    name: String,
    parent_id: Option<String>,
}
#[derive(Clone, Deserialize, Serialize)]
struct Media {
    id: String,
    title: String,
    #[serde(default)]
    server_id: String,
    folder_id: Option<String>,
    content_type: String,
    processing_state: Option<String>,
    #[serde(default)]
    size: Option<u64>,
    #[serde(default)]
    revision: Option<String>,
}
fn folder_path(folders: &[Folder], selected: &Folder) -> Vec<(String, String)> {
    let mut path = Vec::new();
    let mut current = Some(selected);
    while let Some(folder) = current {
        if path.len() >= folders.len() {
            break;
        }
        path.push((folder.id.clone(), folder.name.clone()));
        current = folder
            .parent_id
            .as_ref()
            .and_then(|id| folders.iter().find(|entry| &entry.id == id));
    }
    path.reverse();
    path
}

#[derive(Clone, Deserialize)]
struct Status {
    running: bool,
    network_paused: bool,
    download_status: String,
    conversion_status: String,
    config: ServerConfig,
    #[serde(default)]
    playlist_queue: Vec<PlaylistJob>,
    #[serde(default)]
    imports: Vec<ImportJob>,
}

#[derive(Clone, Deserialize, Serialize, PartialEq)]
struct ServerConfig {
    root_path: String,
    library_name: String,
    server_id: String,
    #[serde(default)]
    chrome_profile: String,
    #[serde(default)]
    lmstudio_model: String,
}

fn write_private(path: &std::path::Path, bytes: &[u8]) -> Result<(), String> {
    let parent = path.parent().ok_or("Pasta de dados inválida")?;
    std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    let temp = parent.join(format!(".{}.tmp", uuid::Uuid::new_v4()));
    let result = (|| {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temp).map_err(|e| e.to_string())?;
        file.write_all(bytes).map_err(|e| e.to_string())?;
        file.sync_all().map_err(|e| e.to_string())?;
        std::fs::rename(&temp, path).map_err(|e| e.to_string())
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(temp);
    }
    result
}

fn save_config_draft(config: &ServerConfig) -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("server-config-draft.json");
    let bytes = serde_json::to_vec(config).map_err(|e| e.to_string())?;
    write_private(&path, &bytes)
}

#[derive(Clone, Deserialize)]
struct PlaylistJob {
    id: uuid::Uuid,
    title: String,
    state: String,
    error: String,
    #[serde(default)]
    items: Vec<PlaylistItem>,
}
#[derive(Clone, Deserialize)]
struct PlaylistItem {
    index: u32,
    title: String,
    state: String,
    progress: f64,
    error: String,
    retryable: u8,
}
#[derive(Clone, Deserialize)]
struct ImportJob {
    id: uuid::Uuid,
    url: String,
    state: String,
    #[serde(default)]
    error: String,
}

fn queue_state(state: &str) -> &str {
    match state {
        "listing" => "Consultando",
        "ready" => "Ativa",
        "paused" => "Pausada",
        "queued" => "Na fila",
        "downloading" | "processing" => "Baixando",
        "downloaded" | "completed" => "Concluído",
        "failed" | "dlq" => "Falhou",
        other => other,
    }
}

async fn queue_action(path: &str, body: Option<serde_json::Value>) -> Result<(), String> {
    let client = reqwest::Client::new();
    let mut request = client
        .post(format!("{}/api/admin/{path}", admin_base()))
        .timeout(std::time::Duration::from_secs(5));
    if let Some(body) = body {
        request = request.json(&body);
    }
    let response = request
        .send()
        .await
        .map_err(|e| format!("Não foi possível confirmar a operação: {e}"))?;
    if response.status().is_success() {
        Ok(())
    } else {
        let status = response.status();
        let detail = response
            .json::<serde_json::Value>()
            .await
            .ok()
            .and_then(|v| v.get("detail").and_then(|x| x.as_str()).map(str::to_owned));
        Err(detail.unwrap_or_else(|| format!("Servidor recusou a operação: {status}")))
    }
}

#[derive(Clone, Deserialize)]
struct AdminItem {
    name: String,
    path: String,
    kind: String,
}
#[derive(Deserialize)]
struct AdminLibrary {
    items: Vec<AdminItem>,
}

async fn fetch<T: serde::de::DeserializeOwned>(url: String) -> Result<T, String> {
    reqwest::Client::new()
        .get(url)
        .timeout(std::time::Duration::from_secs(5))
        .send()
        .await
        .map_err(|e| e.to_string())?
        .error_for_status()
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())
}

fn data_dir() -> Option<std::path::PathBuf> {
    std::env::var_os("BJORN_POC_DATA_DIR")
        .map(std::path::PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME").map(|home| {
                std::path::PathBuf::from(home).join("Library/Application Support/Bjorn Dioxus POC")
            })
        })
}

fn draft_path() -> Option<std::path::PathBuf> {
    data_dir().map(|path| path.join("download-draft"))
}

fn media_path(item: &Media) -> Option<std::path::PathBuf> {
    if !item.id.chars().all(|c| c.is_ascii_hexdigit()) || item.id.is_empty() {
        return None;
    }
    let revision = item.revision.as_deref()?;
    if revision.is_empty() || !revision.chars().all(|c| c.is_ascii_digit() || c == ':') {
        return None;
    }
    let revision = revision.replace(':', "-");
    let ext = match item.content_type.as_str() {
        "video/mp4" => "mp4",
        "audio/mpeg" => "mp3",
        "audio/mp4" => "m4a",
        "audio/x-m4a" => "m4a",
        "audio/wav" | "audio/x-wav" => "wav",
        "video/quicktime" => "mov",
        "video/x-matroska" => "mkv",
        "application/pdf" => "pdf",
        "application/x-subrip" => "srt",
        _ => "media",
    };
    data_dir().map(|path| {
        path.join("downloads")
            .join(format!("{}-{revision}.{ext}", item.id))
    })
}

fn offline_url(item: &Media) -> Result<Option<String>, String> {
    let Some(path) = media_path(item).filter(|p| p.is_file()) else {
        return Ok(None);
    };
    static SERVER: std::sync::OnceLock<Result<String, String>> = std::sync::OnceLock::new();
    let root = SERVER
        .get_or_init(|| {
            let directory = data_dir()
                .ok_or("Pasta local indisponível")?
                .join("downloads");
            std::fs::create_dir_all(&directory).map_err(|e| e.to_string())?;
            let listener = std::net::TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
            listener.set_nonblocking(true).map_err(|e| e.to_string())?;
            let port = listener.local_addr().map_err(|e| e.to_string())?.port();
            let token = uuid::Uuid::new_v4().to_string();
            let route = format!("/{token}");
            std::thread::spawn(move || {
                let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                else {
                    return;
                };
                runtime.block_on(async move {
                    let Ok(listener) = tokio::net::TcpListener::from_std(listener) else {
                        return;
                    };
                    let app = axum::Router::new()
                        .nest_service(&route, tower_http::services::ServeDir::new(directory));
                    let _ = axum::serve(listener, app).await;
                });
            });
            Ok(format!("http://127.0.0.1:{port}/{token}"))
        })
        .as_ref()
        .map_err(Clone::clone)?;
    let name = path
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or("Nome de arquivo inválido")?;
    Ok(Some(format!("{root}/{name}")))
}

async fn download(item: &Media) -> Result<(), String> {
    let target = media_path(item).ok_or("Identificador de mídia inválido")?;
    std::fs::create_dir_all(target.parent().ok_or("Diretório inválido")?)
        .map_err(|e| e.to_string())?;
    let partial = target.with_extension("partial");
    let result = async {
        let mut response = reqwest::get(format!("{}/api/media/{}", media_base(), item.id))
            .await
            .map_err(|e| e.to_string())?
            .error_for_status()
            .map_err(|e| e.to_string())?;
        let expected = response.content_length();
        let mut file = std::fs::File::create(&partial).map_err(|e| e.to_string())?;
        let mut bytes = 0;
        while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
            file.write_all(&chunk).map_err(|e| e.to_string())?;
            bytes += chunk.len() as u64;
        }
        if expected.is_some_and(|size| size != bytes) || item.size.is_some_and(|size| size != bytes)
        {
            return Err("O tamanho recebido não corresponde ao arquivo do servidor.".to_owned());
        }
        file.sync_all().map_err(|e| e.to_string())?;
        std::fs::rename(&partial, &target).map_err(|e| e.to_string())?;
        Ok(())
    }
    .await;
    if result.is_err() {
        let _ = std::fs::remove_file(partial);
    }
    result
}

#[derive(Clone, Serialize, Deserialize)]
struct Progress {
    seconds: f64,
    pending: bool,
}

fn progress_path(item: &Media) -> Option<std::path::PathBuf> {
    if item.id.is_empty() || !item.id.chars().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    data_dir().map(|p| p.join("progress").join(format!("{}.json", item.id)))
}

fn read_progress(item: &Media) -> Option<Progress> {
    progress_path(item)
        .and_then(|p| std::fs::read(p).ok())
        .and_then(|data| serde_json::from_slice(&data).ok())
}

fn write_progress(item: &Media, value: &Progress) -> Result<(), String> {
    let path = progress_path(item).ok_or("Identificador inválido")?;
    let bytes = serde_json::to_vec(value).map_err(|e| e.to_string())?;
    write_private(&path, &bytes)
}

async fn resume(item: &Media) -> f64 {
    if progress_path(item).is_none() {
        return 0.0;
    }
    let local = read_progress(item);
    if local.as_ref().is_some_and(|v| v.pending) {
        return local.unwrap().seconds;
    }
    let response = reqwest::Client::new()
        .get(format!("{}/api/media/{}/progress", media_base(), item.id))
        .query(&[("owner_id", &item.server_id)])
        .timeout(std::time::Duration::from_secs(2))
        .send()
        .await;
    if let Ok(response) = response {
        if let Ok(response) = response.error_for_status() {
            if let Ok(value) = response.json::<serde_json::Value>().await {
                if let Some(current) = read_progress(item).filter(|progress| progress.pending) {
                    return current.seconds;
                }
                if let Some(seconds) = value
                    .get("seconds")
                    .and_then(|s| s.as_f64())
                    .filter(|s| s.is_finite() && *s >= 0.0)
                {
                    return seconds;
                }
            }
        }
    }
    local.map_or(0.0, |v| v.seconds)
}

async fn save_position(item: Media, syncing: Signal<bool>, mut notice: Signal<String>) {
    if progress_path(&item).is_none() {
        return;
    }
    let script = format!("const p = document.getElementById('bjorn-player'); return p?.dataset.mediaId === '{}' ? p.currentTime : null", item.id);
    let position = document::eval(&script).await;
    let Ok(value) = position else {
        return;
    };
    let Some(seconds) = value.as_f64().filter(|s| s.is_finite() && *s >= 0.0) else {
        return;
    };
    if let Err(e) = write_progress(
        &item,
        &Progress {
            seconds,
            pending: true,
        },
    ) {
        notice.set(format!("Não foi possível guardar o progresso: {e}"));
        return;
    }
    flush_progress(vec![item], syncing, notice).await;
}

async fn flush_progress(items: Vec<Media>, mut syncing: Signal<bool>, mut notice: Signal<String>) {
    if syncing() {
        return;
    }
    syncing.set(true);
    for item in items {
        loop {
            let Some(saved) = read_progress(&item).filter(|p| p.pending) else {
                break;
            };
            let result = reqwest::Client::new()
                .put(format!("{}/api/media/{}/progress", media_base(), item.id))
                .json(&serde_json::json!({"owner_id": item.server_id, "seconds": saved.seconds}))
                .timeout(std::time::Duration::from_secs(3))
                .send()
                .await;
            if !matches!(result, Ok(ref response) if response.status().is_success()) {
                break;
            }
            if let Some(current) = read_progress(&item) {
                if current.seconds == saved.seconds {
                    if let Err(e) = write_progress(
                        &item,
                        &Progress {
                            seconds: current.seconds,
                            pending: false,
                        },
                    ) {
                        notice.set(format!("Não foi possível guardar o progresso: {e}"));
                        break;
                    }
                }
            }
        }
    }
    syncing.set(false);
}

fn main() {
    dioxus::launch(App);
}

#[component]
fn App() -> Element {
    let mut library = use_signal(|| {
        data_dir()
            .and_then(|p| std::fs::read(p.join("library.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<Library>(&bytes).ok())
    });
    let mut status = use_signal(|| None::<Status>);
    let mut error = use_signal(String::new);
    let mut admin_error = use_signal(String::new);
    let mut page = use_signal(|| false);
    let mut folder = use_signal(|| None::<String>);
    let mut path = use_signal(Vec::<(String, String)>::new);
    let mut search = use_signal(String::new);
    let mut filter = use_signal(|| "Todos");
    let mut player = use_signal(|| None::<(Media, String)>);
    let syncing = use_signal(|| false);
    let mut last_position = use_signal(std::time::Instant::now);
    let mut downloading = use_signal(|| None::<String>);
    let mut downloads_version = use_signal(|| 0u64);
    let mut client_notice = use_signal(String::new);
    let mut draft = use_signal(|| {
        draft_path()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .unwrap_or_default()
    });
    let mut config = use_signal(|| {
        data_dir()
            .and_then(|dir| std::fs::read(dir.join("server-config-draft.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<ServerConfig>(&bytes).ok())
    });
    let mut kind = use_signal(|| "video");
    let mut server_path = use_signal(|| ".".to_owned());
    let mut new_folder = use_signal(|| {
        data_dir()
            .and_then(|p| std::fs::read_to_string(p.join("folder-draft")).ok())
            .unwrap_or_default()
    });
    let mut server_items = use_signal(Vec::<AdminItem>::new);
    let mut server_error = use_signal(String::new);
    let mut sending = use_signal(|| false);
    let mut notice = use_signal(String::new);
    let mut refresh = use_signal(|| 0u64);
    use_future(move || async move {
        loop {
            let items = library().map(|value| value.media).unwrap_or_default();
            flush_progress(items, syncing, client_notice).await;
            tokio::time::sleep(std::time::Duration::from_secs(15)).await;
        }
    });
    use_future(move || async move {
        loop {
            tokio::time::sleep(std::time::Duration::from_secs(5)).await;
            if page() {
                match fetch::<Status>(format!("{}/api/admin/status", admin_base())).await {
                    Ok(data) => {
                        status.set(Some(data));
                        admin_error.set(String::new());
                    }
                    Err(e) => {
                        admin_error.set(format!("Não foi possível verificar o servidor: {e}"))
                    }
                }
            }
        }
    });
    use_resource(move || {
        let _ = refresh();
        let selected_path = server_path();
        async move {
            match fetch::<Library>(format!("{}/api/library", media_base())).await {
            Ok(data) => {
                let cached = data_dir().ok_or("Pasta de dados indisponível".to_owned())
                    .and_then(|dir| serde_json::to_vec(&data).map_err(|e| e.to_string()).and_then(|bytes| write_private(&dir.join("library.json"), &bytes)));
                if let Err(e) = cached { client_notice.set(format!("Não foi possível atualizar a biblioteca offline: {e}")); }
                library.set(Some(data));
                error.set(String::new());
            }
            Err(e) => error.set(format!("Não foi possível atualizar a biblioteca; os dados salvos podem estar desatualizados: {e}")),
        }
            match fetch::<Status>(format!("{}/api/admin/status", admin_base())).await {
                Ok(data) => {
                    status.set(Some(data));
                    admin_error.set(String::new());
                }
                Err(e) => admin_error.set(format!("Não foi possível verificar o servidor: {e}")),
            }
            let result = reqwest::Client::new()
                .post(format!("{}/api/admin/library", admin_base()))
                .json(&serde_json::json!({"path": selected_path, "include_tree": false}))
                .send()
                .await;
            match result {
                Ok(response) if response.status().is_success() => {
                    match response.json::<AdminLibrary>().await {
                        Ok(value) => {
                            server_items.set(value.items);
                            server_error.set(String::new());
                        }
                        Err(e) => {
                            server_error.set(format!("Não foi possível ler os arquivos: {e}"))
                        }
                    }
                }
                Ok(response) => server_error.set(format!(
                    "Não foi possível listar os arquivos: {}",
                    response.status()
                )),
                Err(e) => server_error.set(format!("Não foi possível listar os arquivos: {e}")),
            }
        }
    });
    let _ = downloads_version();
    let data = library().unwrap_or_default();
    let query = search().to_lowercase();
    let current_folder = folder();
    let selected_filter = filter();
    let folders: Vec<_> = data
        .folders
        .iter()
        .filter(|f| {
            if selected_filter == "Downloads" {
                return false;
            }
            if query.is_empty() {
                f.parent_id == current_folder
            } else {
                f.name.to_lowercase().contains(&query)
            }
        })
        .map(|item| (item.clone(), folder_path(&data.folders, item)))
        .collect();
    let media: Vec<_> = data
        .media
        .into_iter()
        .filter(|m| {
            (if selected_filter == "Downloads" {
                query.is_empty() || m.title.to_lowercase().contains(&query)
            } else if query.is_empty() {
                m.folder_id == current_folder
            } else {
                m.title.to_lowercase().contains(&query)
            }) && (selected_filter == "Todos"
                || (selected_filter == "Vídeos" && m.content_type.starts_with("video/"))
                || (selected_filter == "Áudios" && m.content_type.starts_with("audio/"))
                || (selected_filter == "Downloads" && media_path(m).is_some_and(|p| p.is_file())))
        })
        .collect();
    rsx! {
        style { {include_str!("style.css")} }
        div { class: "shell",
            aside {
                h1 { "Bjorn" }
                button { class: if !page() { "nav selected" } else { "nav" }, onclick: move |_| page.set(false), "Biblioteca" }
                button { class: if page() { "nav selected" } else { "nav" }, onclick: move |_| page.set(true), "Servidor" }
            }
            main {
                if page() {
                    h2 { "Servidor" }
                    if !admin_error().is_empty() { p { class: "error", "{admin_error}" } }
                    if let Some(state) = status().filter(|_| admin_error().is_empty()) {
                        p { if state.running { "Servidor de mídia em execução" } else { "Servidor de mídia parado" } }
                        if state.running {
                            button { disabled: sending(), onclick: move |_| { sending.set(true); spawn(async move {
                                notice.set(match queue_action("stop", None).await { Ok(()) => "Servidor parado.".into(), Err(e) => e });
                                sending.set(false); refresh += 1;
                            }); }, "Parar servidor" }
                        } else {
                            button { disabled: sending(), onclick: { let saved = state.config.clone(); move |_| {
                                let saved = saved.clone(); sending.set(true); spawn(async move {
                                    let result = reqwest::Client::new().put(format!("{}/api/admin/config", admin_base())).json(&saved).timeout(std::time::Duration::from_secs(15)).send().await;
                                    notice.set(match result {
                                        Ok(response) if response.status().is_success() => "Solicitação para iniciar enviada.".into(),
                                        Ok(response) => format!("Não foi possível iniciar: {}", response.status()),
                                        Err(e) => format!("Não foi possível confirmar o início: {e}"),
                                    });
                                    sending.set(false); refresh += 1;
                                });
                            } }, "Iniciar servidor" }
                        }
                        if state.network_paused { p { "Transferências pausadas pela rede." } }
                        if !state.download_status.is_empty() { p { "{state.download_status}" } }
                        if !state.conversion_status.is_empty() { p { "{state.conversion_status}" } }
                        h3 { "Fila" }
                        if state.playlist_queue.is_empty() && state.imports.is_empty() { p { "Nenhum item na fila." } }
                        for job in state.playlist_queue {
                            div { class: "queue-job",
                                strong { if job.title.is_empty() { "Playlist" } else { "{job.title}" } }
                                p { "Estado: {queue_state(&job.state)}" }
                                if !job.error.is_empty() { p { class: "error", "{job.error}" } }
                                if job.state == "paused" {
                                    button { disabled: sending(), onclick: move |_| { let id = job.id; sending.set(true); spawn(async move {
                                        notice.set(match queue_action(&format!("playlist-queue/{id}/resume"), None).await { Ok(()) => "Retomada solicitada.".into(), Err(e) => e });
                                        sending.set(false); refresh += 1;
                                    }); }, "Retomar playlist" }
                                }
                                for item in job.items {
                                    div { class: "queue-item",
                                        span { "{item.index}. {item.title} · {queue_state(&item.state)}" }
                                        if item.state == "downloading" { span { " · {item.progress:.0}%" } }
                                        if !item.error.is_empty() { p { class: "error", "{item.error}" } }
                                        if item.state == "failed" && item.retryable == 1 && !state.network_paused {
                                            button { disabled: sending(), onclick: move |_| { let id = job.id; let index = item.index; sending.set(true); spawn(async move {
                                                notice.set(match queue_action(&format!("playlist-queue/{id}/{index}/download"), Some(serde_json::json!({"allow_metered": false}))).await { Ok(()) => "Item reenfileirado.".into(), Err(e) => e });
                                                sending.set(false); refresh += 1;
                                            }); }, "Tentar novamente" }
                                        }
                                    }
                                }
                            }
                        }
                        for job in state.imports {
                            div { class: "queue-job", p { "{job.url} · {queue_state(&job.state)}" }
                                if !job.error.is_empty() { p { class: "error", "{job.error}" } }
                                if job.state == "dlq" {
                                    button { disabled: sending(), onclick: move |_| { let id = job.id; sending.set(true); spawn(async move {
                                        notice.set(match queue_action(&format!("imports/{id}/retry"), None).await { Ok(()) => "Link reenfileirado.".into(), Err(e) => e });
                                        sending.set(false); refresh += 1;
                                    }); }, "Tentar novamente" }
                                }
                            }
                        }
                    }
                    button { onclick: move |_| refresh += 1, "Atualizar estado" }
                    button { onclick: move |_| { spawn(async move {
                        match reqwest::Client::new().post(format!("{}/api/admin/playlist-queue/retry-failed", admin_base())).send().await {
                            Ok(response) if response.status().is_success() => { notice.set("Solicitação de reenvio processada.".into()); refresh += 1; },
                            Ok(response) => notice.set(format!("Não foi possível reenfileirar: {}", response.status())),
                            Err(e) => notice.set(format!("Não foi possível confirmar a operação: {e}")),
                        }
                    }); }, "Tentar novamente os itens com falha" }
                    if let Some(current) = status().filter(|_| admin_error().is_empty()).map(|s| config().unwrap_or(s.config)) {
                        h3 { "Configuração do servidor da POC" }
                        label { "Pasta de mídia"
                            input { value: "{current.root_path}", oninput: { let mut value = current.clone(); move |event| {
                                value.root_path = event.value(); config.set(Some(value.clone()));
                                if let Err(e) = save_config_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                            } } }
                        }
                        label { "Nome da biblioteca"
                            input { value: "{current.library_name}", oninput: { let mut value = current.clone(); move |event| {
                                value.library_name = event.value(); config.set(Some(value.clone()));
                                if let Err(e) = save_config_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                            } } }
                        }
                        label { "ID do servidor"
                            input { value: "{current.server_id}", oninput: { let mut value = current.clone(); move |event| {
                                value.server_id = event.value(); config.set(Some(value.clone()));
                                if let Err(e) = save_config_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                            } } }
                        }
                        label { "Perfil do Chrome"
                            input { value: "{current.chrome_profile}", oninput: { let mut value = current.clone(); move |event| {
                                value.chrome_profile = event.value(); config.set(Some(value.clone()));
                                if let Err(e) = save_config_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                            } } }
                        }
                        label { "Modelo configurado para legendas"
                            input { value: "{current.lmstudio_model}", oninput: { let mut value = current.clone(); move |event| {
                                value.lmstudio_model = event.value(); config.set(Some(value.clone()));
                                if let Err(e) = save_config_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                            } } }
                        }
                        button { disabled: sending() || config().is_none(), onclick: { let value = current.clone(); move |_| {
                            let value = value.clone(); sending.set(true);
                            spawn(async move {
                                let result = reqwest::Client::new().put(format!("{}/api/admin/config", admin_base())).json(&value).timeout(std::time::Duration::from_secs(15)).send().await;
                                match result {
                                    Ok(response) if response.status().is_success() => {
                                        notice.set("Configuração salva.".into());
                                        if config().as_ref() == Some(&value) { config.set(None); if let Some(dir) = data_dir() { let _ = std::fs::remove_file(dir.join("server-config-draft.json")); } }
                                        refresh += 1;
                                    }
                                    Ok(response) => { let code = response.status(); let detail = response.json::<serde_json::Value>().await.ok().and_then(|v| v.get("detail").and_then(|v| v.as_str()).map(str::to_owned)); notice.set(detail.unwrap_or_else(|| format!("Não foi possível salvar: {code}"))); }
                                    Err(e) => notice.set(format!("Não foi possível confirmar a alteração: {e}")),
                                }
                                sending.set(false);
                            });
                        } }, "Salvar configuração" }
                    }
                    h3 { "Baixar mídia" }
                    input { r#type: "url", placeholder: "Link do vídeo ou áudio", value: "{draft}", oninput: move |event| {
                        let value = event.value(); draft.set(value.clone());
                        let result = draft_path().ok_or("Pasta de dados indisponível".to_owned()).and_then(|file| write_private(&file, value.as_bytes()));
                        if let Err(e) = result { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                    } }
                    div { class: "filters", for (label, value) in [("Vídeo", "video"), ("Música", "music"), ("Podcast", "podcast"), ("Documento", "document")] { button { class: if kind() == value { "active" } else { "" }, onclick: move |_| kind.set(value), "{label}" } } }
                    button { disabled: sending() || draft().trim().is_empty(), onclick: move |_| {
                        let url = draft(); let media_kind = kind(); sending.set(true); notice.set(String::new());
                        spawn(async move {
                            let trimmed = url.trim();
                            let torrent = reqwest::Url::parse(trimmed).ok().is_some_and(|parsed| parsed.scheme() == "magnet" || parsed.path().to_ascii_lowercase().ends_with(".torrent"));
                            let endpoint = if media_kind == "document" || torrent { "download" } else { "playlist-queue" };
                            let result = reqwest::Client::new().post(format!("{}/api/admin/{endpoint}", admin_base())).json(&serde_json::json!({"url": trimmed, "media_kind": media_kind})).send().await;
                            match result {
                                Ok(response) if response.status().is_success() => { notice.set("Pedido enviado ao servidor.".into()); if draft() == url { draft.set(String::new()); if let Some(file) = draft_path() { let _ = std::fs::remove_file(file); } } refresh += 1; },
                                Ok(response) => notice.set(format!("Servidor recusou o pedido: {}", response.status())),
                                Err(e) => notice.set(format!("Não foi possível confirmar o pedido: {e}")),
                            }
                            sending.set(false);
                        });
                    }, "Enviar download" }
                    if !notice().is_empty() { p { "{notice}" } }
                    h3 { "Arquivos do servidor" }
                    input { placeholder: "Nome da nova pasta", value: "{new_folder}", oninput: move |event| {
                        let value = event.value(); new_folder.set(value.clone());
                        let result = data_dir().ok_or("Pasta de dados indisponível".to_owned()).and_then(|dir| write_private(&dir.join("folder-draft"), value.as_bytes()));
                        if let Err(e) = result { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                    } }
                    button { disabled: sending() || new_folder().trim().is_empty(), onclick: move |_| {
                        let name = new_folder(); let parent = server_path();
                        if name.trim().contains('/') || name.trim() == "." || name.trim() == ".." { notice.set("Informe apenas o nome da pasta.".into()); return; }
                        let path = if parent == "." { name.trim().to_owned() } else { format!("{parent}/{}", name.trim()) };
                        sending.set(true);
                        spawn(async move {
                            match reqwest::Client::new().post(format!("{}/api/admin/folders", admin_base())).json(&serde_json::json!({"path": path})).send().await {
                                Ok(response) if response.status().is_success() => { notice.set("Pasta criada.".into()); if new_folder() == name { new_folder.set(String::new()); if let Some(dir) = data_dir() { let _ = std::fs::remove_file(dir.join("folder-draft")); } } refresh += 1; },
                                Ok(response) => notice.set(format!("Não foi possível criar a pasta: {}", response.status())),
                                Err(e) => notice.set(format!("Não foi possível confirmar a criação: {e}")),
                            }
                            sending.set(false);
                        });
                    }, "Criar pasta" }
                    if !server_error().is_empty() { p { class: "error", "{server_error}" } }
                    div { class: "breadcrumbs", button { onclick: move |_| server_path.set(".".to_owned()), "Biblioteca" } span { "{server_path}" } }
                    for item in server_items() {
                        if item.kind == "folder" { button { class: "entry", onclick: move |_| server_path.set(item.path.clone()), "▸ {item.name}" } }
                        else { div { class: "entry", "{item.name}" } }
                    }
                } else {
                    h2 { "Biblioteca" }
                    if !error().is_empty() { p { class: "error", "{error}" } }
                    if !client_notice().is_empty() { p { "{client_notice}" } }
                    button { onclick: move |_| refresh += 1, "Atualizar biblioteca" }
                    input { r#type: "search", placeholder: "Buscar na biblioteca", value: "{search}", oninput: move |event| search.set(event.value()) }
                    div { class: "filters", for choice in ["Todos", "Vídeos", "Áudios", "Downloads"] { button { class: if filter() == choice { "active" } else { "" }, onclick: move |_| filter.set(choice), "{choice}" } } }
                    div { class: "breadcrumbs",
                        button { onclick: move |_| { folder.set(None); path.write().clear(); }, "Biblioteca" }
                        for (index, (id, name)) in path().into_iter().enumerate() { button { onclick: move |_| { folder.set(Some(id.clone())); path.write().truncate(index + 1); }, "{name}" } }
                    }
                    if let Some((item, source)) = player() {
                        div { class: "player", h3 { "{item.title}" } button { onclick: { let item = item.clone(); move |_| { let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice).await; player.set(None); }); } }, "Fechar reprodução" }
                            if item.content_type.starts_with("audio/") { audio { id: "bjorn-player", "data-media-id": "{item.id}", controls: true, autoplay: true, src: "{source}",
                                onloadedmetadata: { let item = item.clone(); move |_| { let item = item.clone(); spawn(async move { let seconds = resume(&item).await; if seconds > 0.0 { let _ = document::eval(&format!("const p = document.getElementById('bjorn-player'); if (p && p.dataset.mediaId === '{}' && p.currentTime < 2) p.currentTime = {seconds};", item.id)).await; } }); } },
                                ontimeupdate: { let item = item.clone(); move |_| { if last_position().elapsed().as_secs() >= 5 { last_position.set(std::time::Instant::now()); let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice).await; }); } } },
                                onerror: move |_| client_notice.set("Não foi possível reproduzir esta mídia. Verifique o formato e a conexão.".into()),
                                onpause: { let item = item.clone(); move |_| { let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice).await; }); } }
                            } }
                            else { video { id: "bjorn-player", "data-media-id": "{item.id}", controls: true, autoplay: true, src: "{source}",
                                onloadedmetadata: { let item = item.clone(); move |_| { let item = item.clone(); spawn(async move { let seconds = resume(&item).await; if seconds > 0.0 { let _ = document::eval(&format!("const p = document.getElementById('bjorn-player'); if (p && p.dataset.mediaId === '{}' && p.currentTime < 2) p.currentTime = {seconds};", item.id)).await; } }); } },
                                ontimeupdate: { let item = item.clone(); move |_| { if last_position().elapsed().as_secs() >= 5 { last_position.set(std::time::Instant::now()); let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice).await; }); } } },
                                onerror: move |_| client_notice.set("Não foi possível reproduzir esta mídia. Verifique o formato e a conexão.".into()),
                                onpause: { let item = item.clone(); move |_| { let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice).await; }); } }
                            } }
                        }
                    }
                    section { aria_label: "Itens da biblioteca",
                        for (item, ancestry) in folders { button { class: "entry", onclick: move |_| { folder.set(Some(item.id.clone())); path.set(ancestry.clone()); search.set(String::new()); }, "▸  {item.name}" } }
                        for item in media {
                            div { class: "media-row",
                                button { class: "entry", disabled: item.processing_state.as_deref().is_some_and(|state| state != "ready") && !media_path(&item).is_some_and(|p| p.is_file()), onclick: { let item = item.clone(); move |_| {
                                    if item.content_type.starts_with("video/") || item.content_type.starts_with("audio/") { match offline_url(&item) { Ok(source) => player.set(Some((item.clone(), source.unwrap_or_else(|| format!("{}/api/media/{}", media_base(), item.id))))), Err(e) => client_notice.set(format!("Não foi possível acessar o arquivo local: {e}")) } }
                                    else if let Err(e) = std::process::Command::new("open").arg(format!("{}/api/media/{}", media_base(), item.id)).spawn() { client_notice.set(format!("Não foi possível abrir o arquivo: {e}")); }
                                } }, "▶  {item.title}" }
                                if let Some(file) = media_path(&item).filter(|p| p.is_file()) {
                                    button { aria_label: "Remover download de {item.title}", onclick: move |_| {
                                        match std::fs::remove_file(&file) { Ok(()) => { client_notice.set("Download removido deste dispositivo.".into()); downloads_version += 1; }, Err(e) => client_notice.set(format!("Não foi possível remover o download: {e}")) }
                                    }, "Remover download" }
                                } else {
                                    button { aria_label: "Baixar {item.title}", disabled: downloading().is_some() || item.processing_state.as_deref().is_some_and(|state| state != "ready"), onclick: { let item = item.clone(); move |_| { let item = item.clone(); downloading.set(Some(item.id.clone())); client_notice.set(format!("Baixando {}…", item.title)); spawn(async move { match download(&item).await { Ok(()) => { client_notice.set(format!("Download concluído: {}", item.title)); downloads_version += 1; }, Err(e) => client_notice.set(format!("Não foi possível baixar {}: {e}", item.title)) }; downloading.set(None); }); } }, "Baixar" }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
