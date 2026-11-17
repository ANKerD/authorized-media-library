use dioxus::prelude::*;
use serde::{Deserialize, Serialize};
use std::io::Write;

const MEDIA: &str = "http://127.0.0.1:8081";
const ADMIN: &str = "http://127.0.0.1:8082";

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
    folder_id: Option<String>,
    content_type: String,
    processing_state: Option<String>,
    #[serde(default)]
    size: Option<u64>,
    #[serde(default)]
    revision: Option<String>,
}
#[derive(Clone, Deserialize)]
struct Status {
    running: bool,
    network_paused: bool,
    download_status: String,
    conversion_status: String,
    #[serde(default)]
    playlist_queue: Vec<serde_json::Value>,
    #[serde(default)]
    imports: Vec<serde_json::Value>,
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
    reqwest::get(url)
        .await
        .map_err(|e| e.to_string())?
        .error_for_status()
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())
}

fn data_dir() -> Option<std::path::PathBuf> {
    std::env::var_os("HOME").map(|home| {
        std::path::PathBuf::from(home).join("Library/Application Support/Bjorn Dioxus POC")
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

async fn download(item: &Media) -> Result<(), String> {
    let target = media_path(item).ok_or("Identificador de mídia inválido")?;
    std::fs::create_dir_all(target.parent().ok_or("Diretório inválido")?)
        .map_err(|e| e.to_string())?;
    let partial = target.with_extension("partial");
    let result = async {
        let mut response = reqwest::get(format!("{MEDIA}/api/media/{}", item.id))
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
    let mut player = use_signal(|| None::<Media>);
    let mut downloading = use_signal(|| None::<String>);
    let mut downloads_version = use_signal(|| 0u64);
    let mut client_notice = use_signal(String::new);
    let mut draft = use_signal(|| {
        draft_path()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .unwrap_or_default()
    });
    let mut kind = use_signal(|| "video");
    let mut server_path = use_signal(|| ".".to_owned());
    let mut server_items = use_signal(Vec::<AdminItem>::new);
    let mut server_error = use_signal(String::new);
    let mut sending = use_signal(|| false);
    let mut notice = use_signal(String::new);
    let mut refresh = use_signal(|| 0u64);
    use_future(move || async move {
        let _ = refresh();
        let selected_path = server_path();
        match fetch::<Library>(format!("{MEDIA}/api/library")).await {
            Ok(data) => {
                if let Some(dir) = data_dir() { if std::fs::create_dir_all(&dir).is_ok() { if let Ok(bytes) = serde_json::to_vec(&data) { let _ = std::fs::write(dir.join("library.json"), bytes); } } }
                library.set(Some(data));
                error.set(String::new());
            }
            Err(e) => error.set(format!("Não foi possível atualizar a biblioteca; os dados salvos podem estar desatualizados: {e}")),
        }
        match fetch::<Status>(format!("{ADMIN}/api/admin/status")).await {
            Ok(data) => {
                status.set(Some(data));
                admin_error.set(String::new());
            }
            Err(e) => admin_error.set(format!("Não foi possível verificar o servidor: {e}")),
        }
        let result = reqwest::Client::new()
            .post(format!("{ADMIN}/api/admin/library"))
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
                    Err(e) => server_error.set(format!("Não foi possível ler os arquivos: {e}")),
                }
            }
            Ok(response) => server_error.set(format!(
                "Não foi possível listar os arquivos: {}",
                response.status()
            )),
            Err(e) => server_error.set(format!("Não foi possível listar os arquivos: {e}")),
        }
    });
    let _ = downloads_version();
    let data = library().unwrap_or_default();
    let query = search().to_lowercase();
    let current_folder = folder();
    let selected_filter = filter();
    let folders: Vec<_> = data
        .folders
        .into_iter()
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
                        if state.network_paused { p { "Transferências pausadas pela rede." } }
                        if !state.download_status.is_empty() { p { "{state.download_status}" } }
                        if !state.conversion_status.is_empty() { p { "{state.conversion_status}" } }
                        h3 { "Fila" }
                        if state.playlist_queue.is_empty() && state.imports.is_empty() { p { "Nenhum item na fila." } }
                        for job in state.playlist_queue.iter().chain(state.imports.iter()) {
                            p { {format!("{} · {}", job.get("title").or_else(|| job.get("url")).and_then(|v| v.as_str()).unwrap_or("Item"), job.get("state").and_then(|v| v.as_str()).unwrap_or("estado não informado"))} }
                        }
                    }
                    button { onclick: move |_| refresh += 1, "Atualizar estado" }
                    h3 { "Baixar mídia" }
                    input { r#type: "url", placeholder: "Link do vídeo ou áudio", value: "{draft}", oninput: move |event| {
                        let value = event.value(); draft.set(value.clone());
                        if let Some(file) = draft_path() { if let Some(parent) = file.parent() { let _ = std::fs::create_dir_all(parent); } let _ = std::fs::write(&file, value);
                            #[cfg(unix)] { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(file, std::fs::Permissions::from_mode(0o600)); } }
                    } }
                    div { class: "filters", for (label, value) in [("Vídeo", "video"), ("Áudio", "audio"), ("Documento", "document")] { button { class: if kind() == value { "active" } else { "" }, onclick: move |_| kind.set(value), "{label}" } } }
                    button { disabled: sending() || draft().trim().is_empty(), onclick: move |_| {
                        let url = draft(); let media_kind = kind(); sending.set(true); notice.set(String::new());
                        spawn(async move {
                            let result = reqwest::Client::new().post(format!("{ADMIN}/api/admin/download")).json(&serde_json::json!({"url": &url, "media_kind": media_kind})).send().await;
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
                    if let Some(item) = player() {
                        div { class: "player", h3 { "{item.title}" } button { onclick: move |_| player.set(None), "Fechar reprodução" }
                            if item.content_type.starts_with("audio/") { audio { controls: true, autoplay: true, src: "{MEDIA}/api/media/{item.id}" } }
                            else { video { controls: true, autoplay: true, src: "{MEDIA}/api/media/{item.id}" } }
                        }
                    }
                    section { aria_label: "Itens da biblioteca",
                        for item in folders { button { class: "entry", onclick: move |_| { folder.set(Some(item.id.clone())); path.write().push((item.id.clone(), item.name.clone())); search.set(String::new()); }, "▸  {item.name}" } }
                        for item in media {
                            div { class: "media-row",
                                button { class: "entry", disabled: item.processing_state.as_deref().is_some_and(|state| state != "ready"), onclick: { let item = item.clone(); move |_| {
                                    if item.content_type.starts_with("video/") || item.content_type.starts_with("audio/") { player.set(Some(item.clone())); }
                                    else if let Err(e) = std::process::Command::new("open").arg(format!("{MEDIA}/api/media/{}", item.id)).spawn() { client_notice.set(format!("Não foi possível abrir o arquivo: {e}")); }
                                } }, "▶  {item.title}" }
                                if let Some(file) = media_path(&item).filter(|p| p.is_file()) {
                                    button { aria_label: "Abrir arquivo de {item.title}", onclick: move |_| { if let Err(e) = std::process::Command::new("open").arg(&file).spawn() { client_notice.set(format!("Não foi possível abrir o arquivo: {e}")); } }, "Abrir arquivo" }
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
