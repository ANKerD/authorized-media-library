use dioxus::prelude::*;
use serde::Deserialize;

const MEDIA: &str = "http://127.0.0.1:8081";
const ADMIN: &str = "http://127.0.0.1:8082";

#[derive(Clone, Default, Deserialize)]
struct Library {
    folders: Vec<Folder>,
    media: Vec<Media>,
}
#[derive(Clone, Deserialize)]
struct Folder {
    id: String,
    name: String,
    parent_id: Option<String>,
}
#[derive(Clone, Deserialize)]
struct Media {
    id: String,
    title: String,
    folder_id: Option<String>,
    content_type: String,
    processing_state: Option<String>,
}
#[derive(Clone, Deserialize)]
struct Status {
    running: bool,
    network_paused: bool,
    download_status: String,
    conversion_status: String,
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

fn draft_path() -> Option<std::path::PathBuf> {
    std::env::var_os("HOME").map(|home| {
        std::path::PathBuf::from(home)
            .join("Library/Application Support/Bjorn Dioxus POC/download-draft")
    })
}

fn main() {
    dioxus::launch(App);
}

#[component]
fn App() -> Element {
    let mut library = use_signal(|| None::<Library>);
    let mut status = use_signal(|| None::<Status>);
    let mut error = use_signal(String::new);
    let mut admin_error = use_signal(String::new);
    let mut page = use_signal(|| false);
    let mut folder = use_signal(|| None::<String>);
    let mut path = use_signal(Vec::<(String, String)>::new);
    let mut search = use_signal(String::new);
    let mut filter = use_signal(|| "Todos");
    let mut player = use_signal(|| None::<Media>);
    let mut draft = use_signal(|| {
        draft_path()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .unwrap_or_default()
    });
    let mut sending = use_signal(|| false);
    let mut notice = use_signal(String::new);
    let mut refresh = use_signal(|| 0u64);
    use_future(move || async move {
        let _ = refresh();
        match fetch::<Library>(format!("{MEDIA}/api/library")).await {
            Ok(data) => {
                library.set(Some(data));
                error.set(String::new());
            }
            Err(e) => error.set(format!("Não foi possível atualizar a biblioteca: {e}")),
        }
        match fetch::<Status>(format!("{ADMIN}/api/admin/status")).await {
            Ok(data) => {
                status.set(Some(data));
                admin_error.set(String::new());
            }
            Err(e) => admin_error.set(format!("Não foi possível verificar o servidor: {e}")),
        }
    });
    let data = library().unwrap_or_default();
    let query = search().to_lowercase();
    let current_folder = folder();
    let selected_filter = filter();
    let folders: Vec<_> = data
        .folders
        .into_iter()
        .filter(|f| {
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
            (if query.is_empty() {
                m.folder_id == current_folder
            } else {
                m.title.to_lowercase().contains(&query)
            }) && (selected_filter == "Todos"
                || (selected_filter == "Vídeos" && m.content_type.starts_with("video/"))
                || (selected_filter == "Áudios" && m.content_type.starts_with("audio/")))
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
                    }
                    button { onclick: move |_| refresh += 1, "Atualizar estado" }
                    h3 { "Baixar mídia" }
                    input { r#type: "url", placeholder: "Link do vídeo ou áudio", value: "{draft}", oninput: move |event| {
                        let value = event.value(); draft.set(value.clone());
                        if let Some(file) = draft_path() { if let Some(parent) = file.parent() { let _ = std::fs::create_dir_all(parent); } let _ = std::fs::write(&file, value);
                            #[cfg(unix)] { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(file, std::fs::Permissions::from_mode(0o600)); } }
                    } }
                    button { disabled: sending() || draft().trim().is_empty(), onclick: move |_| {
                        let url = draft(); sending.set(true); notice.set(String::new());
                        spawn(async move {
                            let result = reqwest::Client::new().post(format!("{ADMIN}/api/admin/download")).json(&serde_json::json!({"url": &url})).send().await;
                            match result {
                                Ok(response) if response.status().is_success() => { notice.set("Pedido enviado ao servidor.".into()); if draft() == url { draft.set(String::new()); if let Some(file) = draft_path() { let _ = std::fs::remove_file(file); } } refresh += 1; },
                                Ok(response) => notice.set(format!("Servidor recusou o pedido: {}", response.status())),
                                Err(e) => notice.set(format!("Não foi possível confirmar o pedido: {e}")),
                            }
                            sending.set(false);
                        });
                    }, "Enviar download" }
                    if !notice().is_empty() { p { "{notice}" } }
                } else {
                    h2 { "Biblioteca" }
                    if !error().is_empty() { p { class: "error", "{error}" } }
                    button { onclick: move |_| refresh += 1, "Atualizar biblioteca" }
                    input { r#type: "search", placeholder: "Buscar na biblioteca", value: "{search}", oninput: move |event| search.set(event.value()) }
                    div { class: "filters", for choice in ["Todos", "Vídeos", "Áudios"] { button { class: if filter() == choice { "active" } else { "" }, onclick: move |_| filter.set(choice), "{choice}" } } }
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
                        for item in media { button { class: "entry", disabled: item.processing_state.as_deref().is_some_and(|state| state != "ready"), onclick: move |_| player.set(Some(item.clone())), "▶  {item.title}" } }
                    }
                }
            }
        }
    }
}
