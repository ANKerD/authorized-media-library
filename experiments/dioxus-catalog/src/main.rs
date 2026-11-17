mod download_sync;
mod subtitle_patch;
mod tv;

use dioxus::prelude::*;
use lucide_dioxus::{
    ArrowDown, ArrowUp, Download, FileMusic, FilePlay, FileText, Folder as FolderIcon, ListPlus,
    RefreshCw, Trash,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::Write;
use tokio::io::AsyncWriteExt;
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

fn media_base() -> String {
    std::env::var("BJORN_POC_MEDIA")
        .unwrap_or_else(|_| "http://127.0.0.1:18081".into())
        .trim_end_matches('/')
        .into()
}
fn parse_media_servers(text: &str) -> Result<Vec<String>, String> {
    let mut result = Vec::new();
    for (line, value) in text.lines().enumerate() {
        let value = value.trim();
        if value.is_empty() {
            continue;
        }
        let url = reqwest::Url::parse(value)
            .map_err(|_| format!("Endereço inválido na linha {}.", line + 1))?;
        if !["http", "https"].contains(&url.scheme())
            || url.host().is_none()
            || !url.username().is_empty()
            || url.password().is_some()
            || url.path() != "/"
            || url.query().is_some()
            || url.fragment().is_some()
        {
            return Err(format!("Use apenas o endereço HTTP ou HTTPS do servidor na linha {}, sem caminho ou credenciais.", line + 1));
        }
        let base = url.as_str().trim_end_matches('/').to_owned();
        if !result.contains(&base) {
            result.push(base);
        }
    }
    Ok(result)
}

fn read_server_addresses(name: &str) -> Option<String> {
    data_dir().and_then(|dir| std::fs::read_to_string(dir.join(name)).ok())
}

fn remove_server_draft() -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("media-servers-draft");
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.to_string()),
    }
}

fn media_bases(discovered: &std::collections::BTreeMap<String, String>) -> Vec<String> {
    let mut bases = vec![media_base()];
    if let Ok(extra) = std::env::var("BJORN_POC_MEDIA_SERVERS") {
        for base in extra
            .split(',')
            .map(str::trim)
            .filter(|base| !base.is_empty())
        {
            let base = base.trim_end_matches('/').to_owned();
            if !bases.contains(&base) {
                bases.push(base);
            }
        }
    }
    if let Some(saved) = read_server_addresses("media-servers") {
        if let Ok(extra) = parse_media_servers(&saved) {
            for base in extra {
                if !bases.contains(&base) {
                    bases.push(base);
                }
            }
        }
    }
    for base in discovered.keys() {
        if !bases.contains(base) {
            bases.push(base.clone());
        }
    }
    bases
}

fn routes() -> &'static std::sync::RwLock<std::collections::BTreeMap<String, String>> {
    static ROUTES: std::sync::OnceLock<
        std::sync::RwLock<std::collections::BTreeMap<String, String>>,
    > = std::sync::OnceLock::new();
    ROUTES.get_or_init(Default::default)
}

fn media_base_for(owner: &str) -> Result<String, String> {
    routes()
        .read()
        .map_err(|e| e.to_string())?
        .get(owner)
        .cloned()
        .ok_or_else(|| "Servidor da mídia ainda não identificado.".into())
}

fn admin_base() -> String {
    std::env::var("BJORN_POC_ADMIN")
        .unwrap_or_else(|_| "http://127.0.0.1:18082".into())
        .trim_end_matches('/')
        .into()
}

#[derive(Clone, Default, Deserialize, Serialize)]
struct Library {
    #[serde(default)]
    server_id: String,
    #[serde(default)]
    library_name: String,
    #[serde(skip)]
    servers: std::collections::BTreeMap<String, String>,
    folders: Vec<Folder>,
    media: Vec<Media>,
}
fn cached_catalogs() -> std::collections::BTreeMap<String, Library> {
    let mut cached = data_dir()
        .and_then(|dir| std::fs::read(dir.join("server-catalogs.json")).ok())
        .and_then(|bytes| {
            serde_json::from_slice::<std::collections::BTreeMap<String, Library>>(&bytes).ok()
        })
        .unwrap_or_default();
    if cached.is_empty() {
        if let Some(mut old) = data_dir()
            .and_then(|dir| std::fs::read(dir.join("library.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<Library>(&bytes).ok())
        {
            if old.server_id.is_empty() {
                old.server_id = old
                    .media
                    .first()
                    .map(|item| item.server_id.clone())
                    .unwrap_or_default();
            }
            if !old.server_id.is_empty()
                && old.media.iter().all(|item| item.server_id == old.server_id)
            {
                cached.insert(media_base(), old);
            }
        }
    }
    cached
}

fn retain_local_missing<'a>(current: &mut Library, previous: impl Iterator<Item = &'a Library>) {
    let mut media_ids: std::collections::HashMap<_, _> = current
        .media
        .iter()
        .enumerate()
        .map(|(index, item)| (item.id.clone(), index))
        .collect();
    let mut folder_ids: std::collections::HashSet<_> = current
        .folders
        .iter()
        .map(|folder| folder.id.clone())
        .collect();
    for old in previous.filter(|old| old.server_id == current.server_id) {
        let mut folders = None;
        for item in &old.media {
            if let Some(&index) = media_ids.get(&item.id) {
                let now = &mut current.media[index];
                if now.local_copy.is_none() && !media_path(now).is_some_and(|path| path.is_file()) {
                    if let Some(saved) = local_media(item) {
                        if saved.revision != now.revision {
                            let mut saved = saved.clone();
                            saved.local_copy = None;
                            now.local_copy = Some(Box::new(saved));
                        }
                    }
                }
                continue;
            }
            if local_media(item).is_none() {
                continue;
            }
            media_ids.insert(item.id.clone(), current.media.len());
            let mut item = item.clone();
            let folders: &std::collections::HashMap<_, _> = folders.get_or_insert_with(|| {
                old.folders
                    .iter()
                    .map(|folder| (&folder.id, folder))
                    .collect()
            });
            let mut parent = item.folder_id.as_ref();
            for _ in 0..folders.len() {
                let Some(folder) = parent.and_then(|id| folders.get(id)) else {
                    break;
                };
                if folder_ids.insert(folder.id.clone()) {
                    let mut saved = (*folder).clone();
                    saved.missing_from_server = true;
                    current.folders.push(saved);
                }
                parent = folder.parent_id.as_ref();
            }
            item.missing_from_server = true;
            current.media.push(item);
        }
    }
}

fn combine_catalogs(
    cached: &std::collections::BTreeMap<String, Library>,
    preferred: &[String],
    discovered: &std::collections::BTreeMap<String, String>,
) -> Option<Library> {
    let mut combined = Library::default();
    let mut new_routes = std::collections::BTreeMap::new();
    let mut seen = std::collections::BTreeSet::new();
    let mut bases = preferred.to_vec();
    for base in media_bases(discovered) {
        if !bases.contains(&base) {
            bases.push(base);
        }
    }
    bases.extend(
        cached
            .keys()
            .filter(|base| base.starts_with("offline:"))
            .cloned(),
    );
    for base in bases {
        if let Some(data) = cached.get(&base) {
            if data.server_id.is_empty()
                || data
                    .media
                    .iter()
                    .any(|item| item.server_id != data.server_id)
                || !seen.insert(data.server_id.clone())
            {
                continue;
            }
            if preferred.contains(&base) {
                new_routes.insert(data.server_id.clone(), base);
            }
            let name = data.library_name.trim();
            combined.servers.insert(
                data.server_id.clone(),
                if name.is_empty() {
                    data.server_id.clone()
                } else {
                    name.to_owned()
                },
            );
            let available: Vec<_> = data
                .media
                .iter()
                .filter(|item| !item.missing_from_server || local_media(item).is_some())
                .collect();
            let mut needed = std::collections::HashSet::new();
            if available.iter().any(|item| item.missing_from_server) {
                let folder_map: std::collections::HashMap<_, _> = data
                    .folders
                    .iter()
                    .map(|folder| (&folder.id, folder))
                    .collect();
                for item in available.iter().filter(|item| item.missing_from_server) {
                    let mut parent = item.folder_id.as_ref();
                    for _ in 0..folder_map.len() {
                        let Some(folder) = parent.and_then(|id| folder_map.get(id)) else {
                            break;
                        };
                        if !needed.insert(folder.id.clone()) {
                            break;
                        }
                        parent = folder.parent_id.as_ref();
                    }
                }
            }
            combined.folders.extend(
                data.folders
                    .iter()
                    .filter(|folder| !folder.missing_from_server || needed.contains(&folder.id))
                    .cloned()
                    .map(|mut folder| {
                        folder.server_id = data.server_id.clone();
                        folder.search_name = search_key(&folder.name);
                        folder
                    }),
            );
            combined
                .media
                .extend(available.into_iter().cloned().map(|mut item| {
                    item.search_title = search_key(&item.title);
                    item.search_sort_key = search_key(&item.sort_key);
                    item
                }));
        }
    }
    let names = combined.servers.clone();
    for (id, name) in &mut combined.servers {
        if names
            .values()
            .filter(|candidate| *candidate == name)
            .count()
            > 1
        {
            *name = format!("{name} · {id}");
        }
    }
    if let Ok(mut current) = routes().write() {
        *current = new_routes;
    }
    (!seen.is_empty()).then_some(combined)
}

#[derive(Clone, Deserialize, Serialize)]
struct Folder {
    #[serde(default)]
    server_id: String,
    id: String,
    name: String,
    #[serde(skip)]
    search_name: String,
    parent_id: Option<String>,
    #[serde(default)]
    media_kind: Option<String>,
    #[serde(default)]
    missing_from_server: bool,
}
#[derive(Clone, PartialEq, Deserialize, Serialize)]
struct Media {
    id: String,
    title: String,
    #[serde(skip)]
    search_title: String,
    #[serde(skip)]
    search_sort_key: String,
    #[serde(default)]
    sort_key: String,
    #[serde(default)]
    server_id: String,
    folder_id: Option<String>,
    content_type: String,
    #[serde(default)]
    missing_from_server: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    local_copy: Option<Box<Media>>,
    #[serde(default)]
    thumbnail_id: Option<String>,
    #[serde(default)]
    thumbnail_revision: Option<String>,
    processing_state: Option<String>,
    #[serde(default)]
    size: Option<u64>,
    #[serde(default)]
    revision: Option<String>,
    #[serde(default)]
    visual_languages: Vec<String>,
}
fn action_label(
    action: &str,
    title: &str,
    owner: &str,
    servers: &std::collections::BTreeMap<String, String>,
) -> String {
    if servers.len() > 1 {
        format!(
            "{action} {title} — {}",
            servers.get(owner).map(String::as_str).unwrap_or(owner)
        )
    } else {
        format!("{action} {title}")
    }
}

fn online_thumbnail_url(item: &Media, generation: u64) -> Option<String> {
    let base = media_base_for(&item.server_id).ok()?;
    let mut url = if item.content_type.starts_with("video/") {
        if progress_path(item).is_none()
            || item
                .processing_state
                .as_deref()
                .is_some_and(|state| state != "ready")
        {
            return None;
        }
        let mut url =
            reqwest::Url::parse(&format!("{base}/api/media/{}/thumbnail", item.id)).ok()?;
        if let Some(revision) = &item.revision {
            url.query_pairs_mut().append_pair("revision", revision);
        }
        url
    } else {
        let id = item
            .thumbnail_id
            .as_ref()
            .filter(|id| !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_hexdigit()))?;
        reqwest::Url::parse(&format!("{base}/api/media/{id}")).ok()?
    };
    static SESSION: std::sync::OnceLock<uuid::Uuid> = std::sync::OnceLock::new();
    url.query_pairs_mut().append_pair(
        "poc_refresh",
        &format!("{}-{generation}", SESSION.get_or_init(uuid::Uuid::new_v4)),
    );
    Some(url.into())
}

fn thumbnail_path(item: &Media, ext: &str) -> Option<std::path::PathBuf> {
    let identity = if item.content_type.starts_with("video/") {
        "video".to_owned()
    } else {
        let id = item
            .thumbnail_id
            .as_deref()
            .filter(|id| !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_hexdigit()))?;
        match item.thumbnail_revision.as_deref() {
            Some(revision)
                if !revision.is_empty()
                    && revision.len() <= 128
                    && revision
                        .bytes()
                        .all(|byte| byte.is_ascii_digit() || byte == b':') =>
            {
                format!("{:x}", Sha256::digest(format!("{id}:{revision}")))
            }
            Some(_) => return None,
            None => id.to_owned(),
        }
    };
    Some(media_path(item)?.with_extension(format!("art-{identity}.{ext}")))
}

fn cached_thumbnail(item: &Media) -> Option<std::path::PathBuf> {
    ["jpg", "png", "gif", "webp"]
        .into_iter()
        .filter_map(|ext| thumbnail_path(item, ext))
        .find(|path| path.is_file())
}

fn thumbnail_url(item: &Media, generation: u64) -> Option<String> {
    if let Some(local) = local_media(item) {
        if let Some(path) = cached_thumbnail(local) {
            if let Ok(url) = local_file_url(&path) {
                return Some(url);
            }
        }
        if local.revision != item.revision {
            return None;
        }
    }
    online_thumbnail_url(item, generation)
}

async fn cache_thumbnail(item: &Media) -> Result<bool, String> {
    if cached_thumbnail(item).is_some() || !media_path(item).is_some_and(|path| path.is_file()) {
        return Ok(false);
    }
    let Some(url) = online_thumbnail_url(item, 0) else {
        return Ok(false);
    };
    let mut response = reqwest::Client::new()
        .get(url)
        .timeout(std::time::Duration::from_secs(45))
        .send()
        .await
        .map_err(|e| e.to_string())?
        .error_for_status()
        .map_err(|e| e.to_string())?;
    let ext = match response
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.split(';').next())
    {
        Some("image/jpeg") => "jpg",
        Some("image/png") => "png",
        Some("image/gif") => "gif",
        Some("image/webp") => "webp",
        _ => return Err("Formato de imagem não suportado.".into()),
    };
    const LIMIT: usize = 8 * 1024 * 1024;
    if response
        .content_length()
        .is_some_and(|length| length > LIMIT as u64)
    {
        return Err("Imagem excede o limite de tamanho.".into());
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
        if bytes.len() + chunk.len() > LIMIT {
            return Err("Imagem excede o limite de tamanho.".into());
        }
        bytes.extend_from_slice(&chunk);
    }
    let valid = match ext {
        "jpg" => bytes.starts_with(&[0xff, 0xd8, 0xff]),
        "png" => bytes.starts_with(b"\x89PNG\r\n\x1a\n"),
        "gif" => bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a"),
        "webp" => bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP",
        _ => false,
    };
    if !valid {
        return Err("Imagem inválida.".into());
    }
    if !media_path(item).is_some_and(|path| path.is_file()) {
        return Ok(false);
    }
    let path = thumbnail_path(item, ext).ok_or("Identificador de imagem inválido")?;
    let written = path.clone();
    tokio::task::spawn_blocking(move || write_private(&written, &bytes))
        .await
        .map_err(|e| e.to_string())??;
    if !media_path(item).is_some_and(|path| path.is_file()) {
        let _ = tokio::fs::remove_file(path).await;
        return Ok(false);
    }
    Ok(true)
}

fn remove_download_files(item: &Media) -> Result<(), String> {
    if item.id.is_empty() || !item.id.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err("Identificador de mídia inválido.".into());
    }
    let directory = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("downloads");
    let entries = match std::fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(e.to_string()),
    };
    let prefix = format!("{}-", item.id);
    for entry in entries {
        let path = entry.map_err(|e| e.to_string())?.path();
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        let Some(rest) = name.strip_prefix(&prefix) else {
            continue;
        };
        let Some((revision, suffix)) = rest.split_once('.') else {
            continue;
        };
        if revision.is_empty()
            || !revision
                .bytes()
                .all(|byte| byte.is_ascii_digit() || byte == b'-')
        {
            continue;
        }
        let artwork = suffix.strip_prefix("art-").is_some_and(|name| {
            name.rsplit_once('.').is_some_and(|(identity, ext)| {
                !identity.is_empty()
                    && identity
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
                    && ["jpg", "png", "gif", "webp"].contains(&ext)
            })
        });
        if !artwork
            && ![
                "mp4", "mp3", "m4a", "wav", "mov", "mkv", "pdf", "epub", "cbz", "cbr", "txt",
                "srt", "media",
            ]
            .contains(&suffix)
        {
            continue;
        }
        match std::fs::remove_file(path) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.to_string()),
        }
    }
    Ok(())
}

#[component]
fn Artwork(item: Media, source: Option<String>) -> Element {
    let mut failed = use_signal(|| None::<String>);
    let source = source.filter(|source| failed().as_ref() != Some(source));
    rsx! {
        span { class: "artwork", aria_hidden: "true",
            if let Some(source) = source {
                img { src: "{source}", alt: "", loading: "lazy", onerror: move |_| failed.set(Some(source.clone())) }
            } else if item.content_type.starts_with("video/") { FilePlay { size: 18 } }
            else if item.content_type.starts_with("audio/") { FileMusic { size: 18 } }
            else { FileText { size: 18 } }
        }
    }
}

fn search_key(value: &str) -> String {
    value
        .nfd()
        .filter(|c| !is_combining_mark(*c))
        .flat_map(char::to_lowercase)
        .collect()
}

fn media_kind<'a>(item: &Media, folders: &'a std::collections::HashMap<&str, &Folder>) -> &'a str {
    let mut parent = item.folder_id.as_deref();
    for _ in 0..folders.len() {
        let Some(folder) = parent.and_then(|id| folders.get(id)) else {
            break;
        };
        if let Some(kind) = folder.media_kind.as_deref() {
            return kind;
        }
        parent = folder.parent_id.as_deref();
    }
    if item.content_type.starts_with("video/") {
        "video"
    } else {
        "podcast"
    }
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

fn folder_media(data: &Library, id: &str) -> Vec<Media> {
    let ids: std::collections::HashSet<_> = data
        .folders
        .iter()
        .filter(|entry| {
            folder_path(&data.folders, entry)
                .iter()
                .any(|(ancestor, _)| ancestor == id)
        })
        .map(|entry| entry.id.as_str())
        .collect();
    data.media
        .iter()
        .filter(|entry| {
            entry
                .folder_id
                .as_deref()
                .is_some_and(|folder_id| ids.contains(folder_id))
        })
        .cloned()
        .collect()
}

#[derive(Clone, Deserialize)]
struct Status {
    running: bool,
    network_paused: bool,
    download_status: String,
    #[serde(default)]
    download: Option<ServerDownload>,
    conversion_status: String,
    #[serde(default)]
    subtitles: SubtitleServerStatus,
    config: ServerConfig,
    #[serde(default)]
    playlist_queue: Vec<PlaylistJob>,
    #[serde(default)]
    imports: Vec<ImportJob>,
}

#[derive(Clone, Deserialize)]
struct ServerDownload {
    state: String,
    url: String,
    #[serde(default)]
    progress: Option<f64>,
    #[serde(default)]
    error: Option<String>,
    #[serde(default)]
    media_kind: Option<String>,
    #[serde(default)]
    include_video: Option<bool>,
    #[serde(default)]
    shared: Option<bool>,
    #[serde(default)]
    max_height: Option<u32>,
}

#[derive(Clone, Default, Deserialize)]
struct SubtitleServerStatus {
    #[serde(default)]
    status: String,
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

#[derive(Clone, Deserialize)]
struct ChromeProfile {
    id: String,
    name: String,
}

#[derive(Deserialize)]
struct ChromeProfiles {
    profiles: Vec<ChromeProfile>,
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

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct ImportOptions {
    url: String,
    kind: String,
    height: Option<u32>,
    #[serde(default)]
    include_video: bool,
}

impl Default for ImportOptions {
    fn default() -> Self {
        Self {
            url: String::new(),
            kind: "video".into(),
            height: None,
            include_video: false,
        }
    }
}

fn save_import_options(options: &ImportOptions) -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("import-options.json");
    write_private(
        &path,
        &serde_json::to_vec(options).map_err(|e| e.to_string())?,
    )
}

#[derive(Clone, Deserialize)]
struct ImportPreview {
    title: String,
    count: usize,
    resolutions: Vec<ImportResolution>,
}

#[derive(Clone, Deserialize)]
struct ImportResolution {
    height: u32,
    estimated_bytes: Option<u64>,
}

#[derive(Clone, Deserialize)]
struct PlaylistJob {
    id: uuid::Uuid,
    title: String,
    state: String,
    error: String,
    #[serde(default)]
    approved: u8,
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
    #[serde(default)]
    approved: u8,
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
        "idle" => "Nenhuma solicitação em andamento",
        "listing" => "Consultando",
        "ready" => "Ativa",
        "paused" => "Pausada",
        "queued" => "Na fila",
        "downloading" => "Baixando",
        "processing" => "Em processamento",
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

#[derive(Clone)]
struct VisualTrack {
    media_id: String,
    language: String,
    revision: String,
    data: serde_json::Value,
}

fn visual_html() -> Option<&'static str> {
    let source = include_str!("../../../ios/Bjorn Client/Bjorn Client/SubtitleSupport.swift");
    source
        .split_once("    static let html = #\"\"\"")?
        .1
        .split_once("    \"\"\"#")
        .map(|(html, _)| html)
}

fn valid_visual(data: &serde_json::Value, item: &Media, language: &str) -> bool {
    let dimensions = ["width", "height"].iter().all(|key| {
        data.get(key)
            .and_then(|v| v.as_f64())
            .is_some_and(|v| v > 0.0 && v <= 32768.0)
    });
    let valid_box = |value: &serde_json::Value| {
        value.as_array().is_some_and(|values| {
            values.len() == 4
                && values
                    .iter()
                    .all(|v| v.as_f64().is_some_and(|v| (0.0..=1.0).contains(&v)))
        })
    };
    let valid_time = |value: &serde_json::Value| {
        let start = value.get("start").and_then(|v| v.as_f64());
        let end = value.get("end").and_then(|v| v.as_f64());
        matches!((start, end), (Some(start), Some(end)) if start >= 0.0 && end > start)
    };
    item.revision.is_some()
        && data.get("version").and_then(|v| v.as_u64()) == Some(1)
        && data.get("language").and_then(|v| v.as_str()) == Some(language)
        && data.get("source_revision").and_then(|v| v.as_str()) == item.revision.as_deref()
        && dimensions
        && data.get("revision").and_then(|v| v.as_str()).is_some()
        && data
            .get("cues")
            .and_then(|v| v.as_array())
            .is_some_and(|cues| {
                cues.iter().all(|cue| {
                    valid_time(cue)
                        && cue.get("box").is_some_and(&valid_box)
                        && cue.get("text").and_then(|v| v.as_str()).is_some()
                        && cue.get("original").and_then(|v| v.as_str()).is_some()
                        && cue.get("font").and_then(|v| v.as_str()).is_some()
                        && cue.get("color").and_then(|v| v.as_str()).is_some()
                })
            })
        && data
            .get("frames")
            .and_then(|v| v.as_array())
            .is_some_and(|frames| {
                frames.iter().all(|frame| {
                    valid_time(frame)
                        && frame
                            .get("avoid")
                            .and_then(|v| v.as_array())
                            .is_some_and(|boxes| boxes.iter().all(&valid_box))
                })
            })
}

fn visual_path(item: &Media, language: &str) -> Option<std::path::PathBuf> {
    if progress_path(item).is_none()
        || !(2..=3).contains(&language.len())
        || !language.bytes().all(|b| b.is_ascii_lowercase())
    {
        return None;
    }
    data_dir().map(|dir| {
        dir.join("visual")
            .join(format!("{}.{}.json", item.id, language))
    })
}

async fn load_visual(
    item: &Media,
    language: &str,
) -> Result<(serde_json::Value, Option<String>), String> {
    let path = visual_path(item, language).ok_or("Idioma ou identificador inválido")?;
    let cached = || {
        std::fs::read(&path)
            .ok()
            .filter(|bytes| bytes.len() <= 16 * 1024 * 1024)
            .and_then(|bytes| serde_json::from_slice::<serde_json::Value>(&bytes).ok())
            .filter(|data| valid_visual(data, item, language))
    };
    let local_video = media_path(item).is_some_and(|path| path.is_file());
    let result = async {
        let mut response = reqwest::Client::new()
            .get(format!(
                "{}/api/media/{}/visual-subtitles/{language}",
                media_base_for(&item.server_id)?,
                item.id
            ))
            .timeout(std::time::Duration::from_secs(15))
            .send()
            .await
            .map_err(|e| e.to_string())?
            .error_for_status()
            .map_err(|e| e.to_string())?;
        if response
            .content_length()
            .is_some_and(|size| size > 16 * 1024 * 1024)
        {
            return Err("Tradução visual excede o limite de tamanho".into());
        }
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
            if bytes.len() + chunk.len() > 16 * 1024 * 1024 {
                return Err("Tradução visual excede o limite de tamanho".into());
            }
            bytes.extend_from_slice(&chunk);
        }
        let data: serde_json::Value = serde_json::from_slice(&bytes).map_err(|e| e.to_string())?;
        if !valid_visual(&data, item, language) {
            return Err("Tradução visual não corresponde à mídia".into());
        }
        let warning = write_private(&path, &bytes)
            .err()
            .map(|e| format!("Não foi possível salvar a tradução visual para uso offline: {e}"));
        Ok((data, warning))
    }
    .await;
    match result {
        Ok(value) => Ok(value),
        Err(error) => match local_video.then(cached).flatten() {
            Some(data) => Ok((data, None)),
            None => Err(error),
        },
    }
}

#[derive(Clone, Deserialize)]
struct SubtitleStatus {
    state: String,
    error: String,
}

#[derive(Clone, Deserialize, Serialize, PartialEq)]
struct SubtitleDraft {
    target: String,
    source: String,
    mode: String,
}

#[derive(Clone, Deserialize, Serialize, PartialEq)]
struct AdminSubtitleDraft {
    path: String,
    server_id: String,
    source: String,
    target: String,
}

fn save_admin_subtitle_draft(value: &AdminSubtitleDraft) -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("admin-subtitle-draft.json");
    write_private(
        &path,
        &serde_json::to_vec(value).map_err(|e| e.to_string())?,
    )
}

fn clear_admin_subtitle_draft() -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("admin-subtitle-draft.json");
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.to_string()),
    }
}
impl Default for SubtitleDraft {
    fn default() -> Self {
        Self {
            target: "pt".into(),
            source: "auto".into(),
            mode: "dialogue".into(),
        }
    }
}

type SubtitleDrafts = std::collections::BTreeMap<String, SubtitleDraft>;

fn load_subtitle_drafts() -> Result<SubtitleDrafts, String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("subtitle-drafts.json");
    match std::fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(|e| e.to_string()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(SubtitleDrafts::new()),
        Err(e) => Err(e.to_string()),
    }
}

fn change_subtitle_draft(
    mut drafts: Signal<Result<SubtitleDrafts, String>>,
    key: &str,
    value: Option<SubtitleDraft>,
) -> Result<(), String> {
    let mut next = drafts()?;
    match value {
        Some(value) => {
            next.insert(key.to_owned(), value);
        }
        None => {
            next.remove(key);
        }
    }
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("subtitle-drafts.json");
    write_private(
        &path,
        &serde_json::to_vec(&next).map_err(|e| e.to_string())?,
    )?;
    drafts.set(Ok(next));
    Ok(())
}

fn remove_legacy_subtitle_draft() -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("subtitle-draft.json");
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.to_string()),
    }
}

#[derive(Clone, Deserialize, Serialize, PartialEq)]
struct MoveDraft {
    source: String,
    destination: String,
    name: String,
}

fn save_move_draft(value: &MoveDraft) -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("move-draft.json");
    let bytes = serde_json::to_vec(value).map_err(|e| e.to_string())?;
    write_private(&path, &bytes)
}

fn remove_move_draft() -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("move-draft.json");
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.to_string()),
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

async fn reorder_media(item: &Media, data: &Library, down: bool) -> Result<(), String> {
    let mut ids: Vec<_> = data
        .media
        .iter()
        .filter(|entry| {
            entry.server_id == item.server_id
                && entry.folder_id == item.folder_id
                && !entry.missing_from_server
        })
        .map(|entry| entry.id.clone())
        .collect();
    let index = ids
        .iter()
        .position(|id| id == &item.id)
        .ok_or("Mídia não encontrada no catálogo")?;
    let next = if down {
        index.checked_add(1).filter(|next| *next < ids.len())
    } else {
        index.checked_sub(1)
    }
    .ok_or("A mídia já está no limite da lista")?;
    ids.swap(index, next);
    let response = reqwest::Client::new()
        .put(format!(
            "{}/api/library/order",
            media_base_for(&item.server_id)?
        ))
        .json(&serde_json::json!({"folder_id": item.folder_id, "media_ids": ids}))
        .timeout(std::time::Duration::from_secs(10))
        .send()
        .await
        .map_err(|e| e.without_url().to_string())?;
    if !response.status().is_success() {
        return Err(format!(
            "Servidor recusou a alteração ({}). Confira a lista atualizada e tente novamente.",
            response.status()
        ));
    }
    Ok(())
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

fn navigate_server(
    path: String,
    mut current: Signal<String>,
    mut error: Signal<String>,
    mut notice: Signal<String>,
) {
    let result = data_dir()
        .ok_or("Pasta de dados indisponível".to_owned())
        .and_then(|dir| write_private(&dir.join("server-folder"), path.as_bytes()));
    if let Err(e) = result {
        notice.set(format!("Não foi possível guardar a pasta aberta: {e}"));
    }
    error.set(String::new());
    current.set(path);
}

fn draft_path() -> Option<std::path::PathBuf> {
    data_dir().map(|path| path.join("download-draft"))
}

fn media_extension(content_type: &str) -> &'static str {
    match content_type {
        "video/mp4" => "mp4",
        "audio/mpeg" => "mp3",
        "audio/mp4" | "audio/x-m4a" => "m4a",
        "audio/wav" | "audio/x-wav" => "wav",
        "video/quicktime" => "mov",
        "video/x-matroska" => "mkv",
        "application/pdf" => "pdf",
        "application/epub+zip" => "epub",
        "application/vnd.comicbook+zip" => "cbz",
        "application/x-cbr" => "cbr",
        "text/plain" => "txt",
        "application/x-subrip" => "srt",
        _ => "media",
    }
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
    let ext = media_extension(&item.content_type);
    data_dir().map(|path| {
        let target = path
            .join("downloads")
            .join(format!("{}-{revision}.{ext}", item.id));
        let legacy = target.with_extension("media");
        if ext != "media" && !target.is_file() && legacy.is_file() {
            legacy
        } else {
            target
        }
    })
}

fn local_media(item: &Media) -> Option<&Media> {
    if media_path(item).is_some_and(|path| path.is_file()) {
        Some(item)
    } else {
        item.local_copy
            .as_deref()
            .filter(|saved| media_path(saved).is_some_and(|path| path.is_file()))
    }
}

async fn open_document(item: Media, mut notice: Signal<String>) {
    let result = tokio::task::spawn_blocking(move || -> Result<(), String> {
        let local = local_media(&item).ok_or("Documento local não encontrado")?;
        let path = media_path(local).ok_or("Identificador inválido")?;
        let ext = media_extension(&local.content_type);
        let target = if path.extension().is_some_and(|value| value == "media") && ext != "media" {
            let target = path.with_extension(ext);
            std::fs::hard_link(&path, &target)
                .map_err(|e| format!("Não foi possível preparar o documento: {e}"))?;
            let _ = std::fs::remove_file(path);
            target
        } else {
            path
        };
        let status = std::process::Command::new("open")
            .arg(target)
            .status()
            .map_err(|e| format!("Não foi possível abrir o documento: {e}"))?;
        if status.success() {
            Ok(())
        } else {
            Err(format!("Não foi possível abrir o documento: {status}"))
        }
    })
    .await;
    match result {
        Ok(Ok(())) => {}
        Ok(Err(e)) => notice.set(e),
        Err(e) => notice.set(format!("Não foi possível abrir o documento: {e}")),
    }
}

fn offline_url(item: &Media) -> Result<Option<(Media, String)>, String> {
    let Some(local) = local_media(item) else {
        return Ok(None);
    };
    let path = media_path(local).ok_or("Identificador inválido")?;
    let mut playback = item.clone();
    playback.revision = local.revision.clone();
    playback.content_type = local.content_type.clone();
    playback.size = local.size;
    playback.processing_state = local.processing_state.clone();
    playback.thumbnail_id = local.thumbnail_id.clone();
    playback.thumbnail_revision = local.thumbnail_revision.clone();
    playback.visual_languages = local.visual_languages.clone();
    playback.local_copy = None;
    Ok(Some((playback, local_file_url(&path)?)))
}

fn local_file_url(path: &std::path::Path) -> Result<String, String> {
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
    Ok(format!("{root}/{name}"))
}

fn create_media_partial(
    target: &std::path::Path,
) -> Result<(std::path::PathBuf, std::fs::File), String> {
    let id = uuid::Uuid::new_v4();
    let creating = target.with_extension(format!("{id}.creating"));
    let partial = target.with_extension(format!("{id}.pocpart"));
    let result = (|| {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let file = options.open(&creating).map_err(|e| e.to_string())?;
        file.try_lock().map_err(|e| e.to_string())?;
        std::fs::rename(&creating, &partial).map_err(|e| e.to_string())?;
        Ok((partial, file))
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(creating);
    }
    result
}

fn cleanup_media_partials() -> Result<(), String> {
    let directory = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("downloads");
    let entries = match std::fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(e.to_string()),
    };
    for entry in entries {
        let entry = entry.map_err(|e| e.to_string())?;
        if !entry.file_type().map_err(|e| e.to_string())?.is_file() {
            continue;
        }
        let name = entry.file_name();
        let Some((base, unique)) = name
            .to_str()
            .and_then(|s| s.strip_suffix(".pocpart"))
            .and_then(|s| s.rsplit_once('.'))
        else {
            continue;
        };
        let Some((id, revision)) = base.split_once('-') else {
            continue;
        };
        if id.is_empty()
            || !id.bytes().all(|c| c.is_ascii_hexdigit())
            || revision.is_empty()
            || !revision.bytes().all(|c| c.is_ascii_digit() || c == b'-')
            || uuid::Uuid::parse_str(unique).is_err()
        {
            continue;
        }
        let file = match std::fs::File::open(entry.path()) {
            Ok(file) => file,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => return Err(e.to_string()),
        };
        match file.try_lock() {
            Ok(()) => match std::fs::remove_file(entry.path()) {
                Ok(()) => (),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
                Err(e) => return Err(e.to_string()),
            },
            Err(std::fs::TryLockError::WouldBlock) => (),
            Err(std::fs::TryLockError::Error(e)) => return Err(e.to_string()),
        }
    }
    Ok(())
}

#[derive(Clone)]
struct Transfer {
    received: u64,
    total: Option<u64>,
}

type Transfers = std::collections::HashMap<(String, String), Transfer>;

fn transfer_key(item: &Media) -> (String, String) {
    (item.server_id.clone(), item.id.clone())
}

async fn download(
    item: &Media,
    registry: Signal<Result<download_sync::Registry, String>>,
    mut downloading: Signal<Transfers>,
) -> Result<(), String> {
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
        let base = media_base_for(&item.server_id)?;
        let url = format!("{base}/api/media/{}", item.id);
        let mut response = client
            .get(&url)
            .send()
            .await
            .map_err(|e| e.to_string())?
            .error_for_status()
            .map_err(|e| e.to_string())?;
        if !download_sync::wanted(&registry.peek(), item) {
            return Err("Download cancelado.".into());
        }
        let revision_headers = response.headers().get("x-bjorn-revision").and_then(|v| v.to_str().ok()).zip(response.headers().get("x-bjorn-server-id").and_then(|v| v.to_str().ok()));
        if revision_headers.is_some_and(|(revision, owner)| Some(revision) != item.revision.as_deref() || owner != item.server_id) {
            return Err("A mídia mudou no servidor; atualize a biblioteca e tente novamente.".into());
        }
        let supports_revision = revision_headers.is_some();
        let expected = response.content_length();
        let total = expected.or(item.size);
        downloading
            .write()
            .insert(transfer_key(item), Transfer { received: 0, total });
        let mut last_update = std::time::Instant::now();
        let (path, file) = create_media_partial(&target)?;
        partial = Some(path.clone());
        let mut file = tokio::fs::File::from_std(file);
        let mut bytes = 0;
        while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
            if !download_sync::wanted(&registry.peek(), item) {
                return Err("Download cancelado.".into());
            }
            file.write_all(&chunk).await.map_err(|e| e.to_string())?;
            bytes += chunk.len() as u64;
            if bytes == chunk.len() as u64
                || last_update.elapsed() >= std::time::Duration::from_millis(500)
                || total == Some(bytes)
            {
                downloading.write().insert(
                    transfer_key(item),
                    Transfer {
                        received: bytes,
                        total,
                    },
                );
                last_update = std::time::Instant::now();
            }
        }
        if expected.is_some_and(|size| size != bytes) || item.size.is_some_and(|size| size != bytes)
        {
            return Err("O tamanho recebido não corresponde ao arquivo do servidor.".to_owned());
        }
        file.sync_all().await.map_err(|e| e.to_string())?;
        if supports_revision {
            let head = client.head(&url).timeout(std::time::Duration::from_secs(5)).send().await.map_err(|e| e.to_string())?.error_for_status().map_err(|e| e.to_string())?;
            let revision = head.headers().get("x-bjorn-revision").and_then(|v| v.to_str().ok());
            let owner = head.headers().get("x-bjorn-server-id").and_then(|v| v.to_str().ok());
            if revision != item.revision.as_deref() || owner != Some(item.server_id.as_str()) {
                return Err("A mídia mudou no servidor; atualize a biblioteca e tente novamente.".into());
            }
        } else {
            let catalog: Library = fetch(format!("{base}/api/library")).await?;
            if catalog.server_id != item.server_id || !catalog.media.iter().any(|entry| entry.id == item.id && entry.revision == item.revision) {
                return Err("Não foi possível confirmar a revisão da mídia no servidor.".into());
            }
        }
        if !download_sync::wanted(&registry.peek(), item) {
            return Err("Download cancelado.".into());
        }
        tokio::fs::rename(&path, &target)
            .await
            .map_err(|e| e.to_string())?;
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

async fn run_requested_download(
    item: Media,
    registry: Signal<Result<download_sync::Registry, String>>,
    mut downloading: Signal<Transfers>,
    mut downloads_version: Signal<u64>,
    mut notice: Signal<String>,
) -> bool {
    notice.set(format!("Baixando {}…", item.title));
    let result = download(&item, registry, downloading).await;
    let still_wanted = download_sync::wanted(&registry(), &item);
    let retry = still_wanted && result.is_err();
    if !still_wanted {
        notice.set("Download cancelado.".into());
        if result.is_ok() {
            if let Some(path) = media_path(&item) {
                if let Err(e) = tokio::fs::remove_file(path).await {
                    notice.set(format!(
                        "Não foi possível remover o download cancelado: {e}"
                    ));
                }
            }
        }
    } else {
        match result {
            Ok(()) => {
                notice.set(match download_sync::set_full_update(registry, &item, false) {
                    Ok(()) => format!("Download concluído: {}", item.title),
                    Err(e) => format!("Download concluído, mas não foi possível atualizar o registro: {e}"),
                });
                downloads_version += 1;
                let item = item.clone();
                spawn(async move {
                    if cache_thumbnail(&item).await.unwrap_or(false) {
                        downloads_version += 1;
                    }
                });
            }
            Err(e) => notice.set(format!(
                "Não foi possível baixar {}; nova tentativa pendente: {e}",
                item.title
            )),
        }
    }
    downloading.write().remove(&transfer_key(&item));
    retry
}

#[derive(Clone, Serialize, Deserialize)]
struct Progress {
    seconds: f64,
    #[serde(default)]
    duration: Option<f64>,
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
    let Ok(base) = media_base_for(&item.server_id) else {
        return local.map_or(0.0, |v| v.seconds);
    };
    let response = reqwest::Client::new()
        .get(format!("{}/api/media/{}/progress", base, item.id))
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

async fn apply_playback_speed(id: &str, speed: f64) -> bool {
    let eval = document::eval(
        r#"const value = await dioxus.recv(); const player = document.getElementById('bjorn-player'); if (!player || player.dataset.mediaId !== value.id) return false; try { player.playbackRate = value.speed; return player.playbackRate === value.speed; } catch (_) { return false; }"#,
    );
    if eval
        .send(serde_json::json!({"id": id, "speed": speed}))
        .is_err()
    {
        return false;
    }
    matches!(eval.await, Ok(serde_json::Value::Bool(true)))
}

#[derive(Clone, Deserialize)]
struct PlaybackTrack {
    label: String,
    language: String,
    selected: bool,
}

#[derive(Clone, Default, Deserialize, Serialize, PartialEq)]
struct TrackPreferences {
    audio: Option<String>,
    subtitles: Option<String>,
}

fn save_track_preferences(value: &TrackPreferences) -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("track-preferences.json");
    write_private(
        &path,
        &serde_json::to_vec(value).map_err(|e| e.to_string())?,
    )
}

fn language_key(language: &str) -> String {
    let language = language.to_ascii_lowercase().replace('_', "-");
    let (base, rest) = language.split_once('-').unwrap_or((&language, ""));
    let base = match base {
        "eng" => "en",
        "por" => "pt",
        "spa" => "es",
        "fra" | "fre" => "fr",
        "deu" | "ger" => "de",
        "ita" => "it",
        "jpn" => "ja",
        "kor" => "ko",
        "zho" | "chi" => "zh",
        "tha" => "th",
        _ => base,
    };
    if rest.is_empty() {
        base.to_owned()
    } else {
        format!("{base}-{rest}")
    }
}

fn preferred_track(tracks: &[PlaybackTrack], language: &str) -> Option<i32> {
    let desired = language_key(language);
    if desired.is_empty() {
        return None;
    }
    let base = desired.split('-').next().unwrap_or_default();
    tracks
        .iter()
        .position(|track| language_key(&track.language) == desired)
        .or_else(|| {
            tracks
                .iter()
                .position(|track| language_key(&track.language).split('-').next() == Some(base))
        })
        .map(|index| index as i32)
}

#[derive(Clone, Deserialize)]
struct PlaybackTracks {
    audio: Vec<PlaybackTrack>,
    subtitles: Vec<PlaybackTrack>,
}

async fn playback_tracks(id: &str) -> Result<PlaybackTracks, String> {
    let eval = document::eval(
        r#"const id = await dioxus.recv(); const p = document.getElementById('bjorn-player'); if (!p || p.dataset.mediaId !== id) throw new Error('Reprodução alterada'); const label = (t, i) => t.label || t.language || `Faixa ${i + 1}`; return { audio: Array.from(p.audioTracks || [], (t, i) => ({label: label(t, i), language: t.language || '', selected: t.enabled})), subtitles: Array.from(p.textTracks || [], (t, i) => ({label: label(t, i), language: t.language || '', selected: t.mode === 'showing'})) };"#,
    );
    eval.send(id).map_err(|e| e.to_string())?;
    serde_json::from_value(eval.await.map_err(|e| e.to_string())?).map_err(|e| e.to_string())
}

async fn select_playback_track(id: &str, kind: &str, index: i32) -> bool {
    let eval = document::eval(
        r#"const v = await dioxus.recv(); const p = document.getElementById('bjorn-player'); if (!p || p.dataset.mediaId !== v.id) return false; const list = v.kind === 'audio' ? p.audioTracks : p.textTracks; if (!list || v.index < -1 || v.index >= list.length || (v.kind === 'audio' && v.index < 0)) return false; for (let i = 0; i < list.length; i++) { if (v.kind === 'audio') list[i].enabled = i === v.index; else list[i].mode = i === v.index ? 'showing' : 'disabled'; } return v.index < 0 ? Array.from(list).every(t => t.mode === 'disabled') : (v.kind === 'audio' ? list[v.index].enabled : list[v.index].mode === 'showing');"#,
    );
    if eval
        .send(serde_json::json!({"id": id, "kind": kind, "index": index}))
        .is_err()
    {
        return false;
    }
    matches!(eval.await, Ok(serde_json::Value::Bool(true)))
}

async fn restore_playback_tracks(
    id: String,
    epoch: u64,
    choice: u64,
    active_epoch: Signal<u64>,
    remote: Signal<bool>,
    choices: Signal<u64>,
    preferences: Signal<TrackPreferences>,
    mut tracks: Signal<Option<(u64, String, PlaybackTracks)>>,
) {
    tokio::time::sleep(std::time::Duration::from_millis(700)).await;
    let Ok(available) = playback_tracks(&id).await else {
        return;
    };
    if active_epoch() != epoch || remote() || choices() != choice {
        return;
    }
    let saved = preferences();
    if let Some(index) = saved
        .audio
        .as_deref()
        .and_then(|language| preferred_track(&available.audio, language))
    {
        let _ = select_playback_track(&id, "audio", index).await;
    }
    if active_epoch() != epoch || remote() || choices() != choice || preferences() != saved {
        return;
    }
    if let Some(language) = saved.subtitles.as_deref() {
        let index = if language.is_empty() {
            Some(-1)
        } else {
            preferred_track(&available.subtitles, language)
        };
        if let Some(index) = index {
            let _ = select_playback_track(&id, "subtitles", index).await;
        }
    }
    if active_epoch() == epoch && choices() == choice {
        if let Ok(updated) = playback_tracks(&id).await {
            if active_epoch() == epoch && choices() == choice {
                tracks.set(Some((epoch, id, updated)));
            }
        }
    }
}

async fn save_position(
    item: Media,
    syncing: Signal<bool>,
    mut notice: Signal<String>,
    mut progress_version: Signal<u64>,
    remote_playback: Signal<bool>,
    stale_local: Signal<Option<String>>,
) {
    if remote_playback()
        || stale_local().as_deref() == Some(&item.id)
        || progress_path(&item).is_none()
    {
        return;
    }
    let script = format!("const p = document.getElementById('bjorn-player'); return p?.dataset.mediaId === '{}' ? {{seconds: p.currentTime, duration: Number.isFinite(p.duration) ? p.duration : null}} : null", item.id);
    let position = document::eval(&script).await;
    let Ok(value) = position else {
        return;
    };
    if remote_playback() || stale_local().as_deref() == Some(&item.id) {
        return;
    }
    let Some(seconds) = value
        .get("seconds")
        .and_then(|v| v.as_f64())
        .filter(|s| s.is_finite() && *s >= 0.0)
    else {
        return;
    };
    if let Err(e) = write_progress(
        &item,
        &Progress {
            seconds,
            duration: value
                .get("duration")
                .and_then(|v| v.as_f64())
                .filter(|v| v.is_finite() && *v > 0.0),
            pending: true,
        },
    ) {
        notice.set(format!("Não foi possível guardar o progresso: {e}"));
        return;
    }
    progress_version += 1;
    spawn(async move {
        flush_progress(vec![item], syncing, notice).await;
    });
}

fn start_playback(
    item: Media,
    mut player: Signal<Option<(Media, String)>>,
    mut epoch: Signal<u64>,
    mut active_epoch: Signal<u64>,
    mut language: Signal<String>,
    syncing: Signal<bool>,
    mut notice: Signal<String>,
    progress_version: Signal<u64>,
    remote_playback: Signal<bool>,
    stale_local: Signal<Option<String>>,
) -> bool {
    if remote_playback() {
        notice.set("Pare a reprodução na TV antes de trocar de mídia.".into());
        return false;
    }
    let (item, source) = match offline_url(&item) {
        Ok(Some(local)) => local,
        Ok(None) => match media_base_for(&item.server_id) {
            Ok(base) => {
                let source = format!("{base}/api/media/{}", item.id);
                (item, source)
            }
            Err(e) => {
                notice.set(e);
                return false;
            }
        },
        Err(e) => {
            notice.set(format!("Não foi possível acessar o arquivo local: {e}"));
            return false;
        }
    };
    let previous = player().map(|(item, _)| item);
    epoch += 1;
    let request = epoch();
    let source = format!("{source}?playback={}", uuid::Uuid::new_v4());
    if let Some(previous) = previous {
        spawn(async move {
            save_position(
                previous,
                syncing,
                notice,
                progress_version,
                remote_playback,
                stale_local,
            )
            .await;
            if epoch() == request && !remote_playback() {
                language.set(String::new());
                active_epoch.set(request);
                player.set(Some((item, source)));
            }
        });
    } else {
        language.set(String::new());
        active_epoch.set(request);
        player.set(Some((item, source)));
    }
    true
}

fn finish_playback(
    item: Media,
    next: Option<Media>,
    player: Signal<Option<(Media, String)>>,
    epoch: Signal<u64>,
    active_epoch: Signal<u64>,
    expected_epoch: u64,
    language: Signal<String>,
    syncing: Signal<bool>,
    notice: Signal<String>,
    progress_version: Signal<u64>,
    remote_playback: Signal<bool>,
    stale_local: Signal<Option<String>>,
) {
    if remote_playback() {
        return;
    }
    if epoch() != expected_epoch
        || active_epoch() != expected_epoch
        || !player().as_ref().is_some_and(|(current, _)| {
            current.id == item.id && current.server_id == item.server_id
        })
    {
        return;
    }
    if let Some(next) = next {
        start_playback(
            next,
            player,
            epoch,
            active_epoch,
            language,
            syncing,
            notice,
            progress_version,
            remote_playback,
            stale_local,
        );
    } else {
        spawn(async move {
            save_position(
                item,
                syncing,
                notice,
                progress_version,
                remote_playback,
                stale_local,
            )
            .await;
        });
    }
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
            let Ok(base) = media_base_for(&item.server_id) else {
                break;
            };
            let result = reqwest::Client::new()
                .put(format!("{}/api/media/{}/progress", base, item.id))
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
                            duration: current.duration,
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
    dioxus::LaunchBuilder::desktop()
        .with_cfg(
            dioxus::desktop::Config::new().with_window(
                dioxus::desktop::WindowBuilder::new()
                    .with_title("Bjorn POC")
                    .with_always_on_top(false),
            ),
        )
        .launch(App);
}

#[component]
fn App() -> Element {
    let mut discovered = use_signal(|| {
        data_dir()
            .and_then(|dir| std::fs::read(dir.join("discovered-servers.json")).ok())
            .and_then(|bytes| {
                serde_json::from_slice::<std::collections::BTreeMap<String, String>>(&bytes).ok()
            })
            .unwrap_or_default()
    });
    let mut library = use_signal(|| {
        combine_catalogs(&cached_catalogs(), &[], &discovered()).map(std::sync::Arc::new)
    });
    let mut status = use_signal(|| None::<Status>);
    let mut error = use_signal(String::new);
    let mut admin_error = use_signal(String::new);
    let mut chrome_profiles = use_signal(|| None::<Result<Vec<ChromeProfile>, String>>);
    let mut page = use_signal(|| false);
    let mut folder = use_signal(|| None::<String>);
    let mut path = use_signal(Vec::<(String, String)>::new);
    let mut search = use_signal(String::new);
    let mut filter = use_signal(|| "Todos");
    let mut visible_items = use_signal(|| 30usize);
    let mut player = use_signal(|| None::<(Media, String)>);
    let tv_session = use_signal(tv::load_session);
    let remote_playback = use_signal(|| !matches!(tv_session(), Ok(None)));
    let mut stale_local = use_signal(|| tv::session_media(&tv_session()));
    let mut playback_speed = use_signal(|| 1.0_f64);
    let mut tracks = use_signal(|| None::<(u64, String, PlaybackTracks)>);
    let mut track_choice = use_signal(|| 0u64);
    let mut track_preferences = use_signal(|| {
        data_dir()
            .and_then(|dir| std::fs::read(dir.join("track-preferences.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<TrackPreferences>(&bytes).ok())
            .unwrap_or_default()
    });
    let mut queue_origin = use_signal(|| None::<Media>);
    let mut queued_extras = use_signal(Vec::<(String, String)>::new);
    let mut shuffle_enabled = use_signal(|| false);
    let mut shuffle_order = use_signal(Vec::<(String, String)>::new);
    let mut queue_excluded =
        use_signal(std::collections::HashMap::<String, std::collections::HashSet<String>>::new);
    let mut player_epoch = use_signal(|| 0u64);
    let active_player_epoch = use_signal(|| 0u64);
    let mut visual_language = use_signal(String::new);
    let mut visual_track = use_signal(|| None::<VisualTrack>);
    let mut visual_error = use_signal(String::new);
    let subtitle_drafts = use_signal(load_subtitle_drafts);
    let mut legacy_subtitle_draft = use_signal(|| {
        data_dir()
            .and_then(|p| std::fs::read(p.join("subtitle-draft.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<SubtitleDraft>(&bytes).ok())
    });
    let mut subtitle_status = use_signal(|| None::<(String, SubtitleStatus)>);
    let mut subtitle_error = use_signal(|| None::<(String, String)>);
    let mut subtitle_message = use_signal(|| None::<(String, String)>);
    let mut subtitle_sending = use_signal(|| false);
    let mut subtitle_epoch = use_signal(|| 0u64);
    let syncing = use_signal(|| false);
    let mut last_position = use_signal(std::time::Instant::now);
    let mut downloading = use_signal(Transfers::new);
    let mut show_download_queue = use_signal(|| false);
    let mut download_queue_limit = use_signal(|| 30usize);
    let download_wakeup = use_hook(|| std::sync::Arc::new(tokio::sync::Notify::new()));
    let registry = use_signal(download_sync::load);
    let mut downloads_version = use_signal(|| 0u64);
    let mut document_to_open = use_signal(|| None::<Media>);
    let progress_version = use_signal(|| 0u64);
    let mut client_notice = use_signal(String::new);
    let mut server_addresses = use_signal(|| {
        read_server_addresses("media-servers-draft")
            .or_else(|| read_server_addresses("media-servers"))
            .unwrap_or_default()
    });
    let mut addresses_notice = use_signal(String::new);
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
    let mut import_options = use_signal(|| {
        data_dir()
            .and_then(|dir| std::fs::read(dir.join("import-options.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<ImportOptions>(&bytes).ok())
            .unwrap_or_default()
    });
    let mut preview = use_signal(|| None::<(String, ImportPreview)>);
    let mut preview_loading = use_signal(|| false);
    let mut preview_epoch = use_signal(|| 0u64);
    let server_path = use_signal(|| {
        data_dir()
            .and_then(|dir| std::fs::read_to_string(dir.join("server-folder")).ok())
            .filter(|path| !path.is_empty())
            .unwrap_or_else(|| ".".to_owned())
    });
    let mut new_folder = use_signal(|| {
        data_dir()
            .and_then(|p| std::fs::read_to_string(p.join("folder-draft")).ok())
            .unwrap_or_default()
    });
    let mut move_draft = use_signal(|| {
        data_dir()
            .and_then(|p| std::fs::read(p.join("move-draft.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<MoveDraft>(&bytes).ok())
    });
    let mut admin_subtitle = use_signal(|| {
        data_dir()
            .and_then(|p| std::fs::read(p.join("admin-subtitle-draft.json")).ok())
            .and_then(|bytes| serde_json::from_slice::<AdminSubtitleDraft>(&bytes).ok())
    });
    let mut trash_selection = use_signal(|| None::<Vec<AdminItem>>);
    let mut selected_server_items = use_signal(std::collections::BTreeSet::<String>::new);
    let mut failed_import_removal = use_signal(|| None::<uuid::Uuid>);
    let mut clear_failed_imports = use_signal(|| false);
    let mut folder_download_removal = use_signal(|| None::<String>);
    let mut server_items = use_signal(Vec::<AdminItem>::new);
    let mut server_items_path = use_signal(|| None::<String>);
    let mut server_search = use_signal(|| {
        data_dir()
            .and_then(|path| std::fs::read_to_string(path.join("server-search-draft")).ok())
            .unwrap_or_default()
    });
    let mut server_error = use_signal(String::new);
    let mut sending = use_signal(|| false);
    let mut reordering = use_signal(|| false);
    let mut notice = use_signal(String::new);
    let mut refresh = use_signal(|| 0u64);
    use_effect(move || {
        let _ = downloads_version();
        let Some(requested) = document_to_open() else {
            return;
        };
        if !download_sync::wanted(&registry(), &requested) {
            document_to_open.set(None);
            return;
        }
        let item = library()
            .and_then(|catalog| {
                catalog
                    .media
                    .iter()
                    .find(|item| item.id == requested.id && item.server_id == requested.server_id)
                    .cloned()
            })
            .unwrap_or(requested);
        if local_media(&item).is_some() {
            document_to_open.set(None);
            spawn(open_document(item, client_notice));
        }
    });
    use_future(move || async move {
        match tokio::task::spawn_blocking(cleanup_media_partials).await {
            Ok(Ok(())) => (),
            Ok(Err(e)) => client_notice.set(format!(
                "Não foi possível limpar arquivos temporários interrompidos: {e}"
            )),
            Err(e) => client_notice.set(format!(
                "Não foi possível verificar arquivos temporários interrompidos: {e}"
            )),
        }
    });
    use_future(move || async move {
        let daemon = match mdns_sd::ServiceDaemon::new() {
            Ok(value) => value,
            Err(e) => {
                client_notice.set(format!(
                    "Não foi possível iniciar a descoberta de servidores: {e}"
                ));
                return;
            }
        };
        let receiver = match daemon.browse("_bjorn-poc._tcp.local.") {
            Ok(value) => value,
            Err(e) => {
                client_notice.set(format!("Não foi possível buscar servidores: {e}"));
                return;
            }
        };
        while let Ok(event) = receiver.recv_async().await {
            if let mdns_sd::ServiceEvent::ServiceResolved(service) = event {
                let Some(owner) = service.get_property_val_str("node_id").filter(|id| {
                    !id.is_empty()
                        && id.len() <= 128
                        && id
                            .bytes()
                            .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_')
                }) else {
                    continue;
                };
                if service.port == 0 {
                    continue;
                }
                let mut next = discovered();
                for address in service
                    .get_addresses_v4()
                    .into_iter()
                    .filter(|ip| ip.is_private() || ip.is_link_local())
                {
                    next.insert(
                        format!("http://{address}:{}", service.port),
                        owner.to_owned(),
                    );
                }
                if next != discovered() {
                    let saved = data_dir()
                        .ok_or("Pasta de dados indisponível".to_owned())
                        .and_then(|dir| {
                            serde_json::to_vec(&next)
                                .map_err(|e| e.to_string())
                                .and_then(|bytes| {
                                    write_private(&dir.join("discovered-servers.json"), &bytes)
                                })
                        });
                    if let Err(e) = saved {
                        client_notice.set(format!(
                            "Não foi possível guardar os servidores encontrados: {e}"
                        ));
                    }
                    discovered.set(next);
                }
            }
        }
    });
    use_resource(move || {
        let item = player().map(|(item, _)| item);
        let language = visual_language();
        async move {
            visual_track.set(None);
            visual_error.set(String::new());
            if let Some(item) = item
                .filter(|item| !language.is_empty() && item.visual_languages.contains(&language))
            {
                match load_visual(&item, &language).await {
                    Ok((data, warning)) => {
                        if let Some(warning) = warning {
                            client_notice.set(warning);
                        }
                        let revision = data
                            .get("revision")
                            .and_then(|v| v.as_str())
                            .unwrap_or_default()
                            .to_owned();
                        visual_track.set(Some(VisualTrack {
                            media_id: item.id,
                            language,
                            revision,
                            data,
                        }));
                    }
                    Err(error) => visual_error.set(format!(
                        "Não foi possível carregar a tradução visual: {error}"
                    )),
                }
            }
        }
    });
    use_future(move || async move {
        loop {
            if let Some((item, _)) = player().filter(|(item, _)| {
                item.content_type.starts_with("video/") && progress_path(item).is_some()
            }) {
                let epoch = subtitle_epoch();
                let id = item.id.clone();
                let key = format!("{}:{}", item.server_id, id);
                let result = match media_base_for(&item.server_id) {
                    Ok(base) => {
                        fetch::<SubtitleStatus>(format!("{base}/api/media/{id}/subtitles")).await
                    }
                    Err(e) => Err(e),
                };
                if subtitle_epoch() == epoch
                    && player().as_ref().is_some_and(|(current, _)| {
                        current.id == id && current.server_id == item.server_id
                    })
                {
                    match result {
                        Ok(value) => {
                            if value.state == "completed"
                                && subtitle_status().is_some_and(|(previous_id, previous)| {
                                    previous_id == key
                                        && ["queued", "processing"]
                                            .contains(&previous.state.as_str())
                                })
                            {
                                refresh += 1;
                            }
                            subtitle_status.set(Some((key, value)));
                            subtitle_error.set(None);
                        }
                        Err(e) => {
                            subtitle_status.set(None);
                            subtitle_error.set(Some((
                                key,
                                format!("Não foi possível verificar o estado das legendas: {e}"),
                            )));
                        }
                    }
                }
            }
            tokio::time::sleep(std::time::Duration::from_secs(3)).await;
        }
    });
    use_resource(move || {
        let active = page();
        let _ = refresh();
        async move {
            if active {
                chrome_profiles.set(Some(
                    fetch::<ChromeProfiles>(format!("{}/api/admin/chrome-profiles", admin_base()))
                        .await
                        .map(|data| data.profiles),
                ));
            }
        }
    });
    use_future(move || async move {
        loop {
            let items = library()
                .map(|value| value.media.clone())
                .unwrap_or_default();
            flush_progress(items, syncing, client_notice).await;
            tokio::time::sleep(std::time::Duration::from_secs(15)).await;
        }
    });
    use_future(move || async move {
        let mut attempted = std::collections::BTreeMap::<String, std::time::Instant>::new();
        loop {
            let items = library()
                .map(|value| value.media.clone())
                .unwrap_or_default();
            let desired = registry();
            for item in items {
                if !download_sync::wanted(&desired, &item) {
                    continue;
                }
                let key = format!(
                    "{}:{}:{}:{}:{}",
                    item.server_id,
                    item.id,
                    item.revision.as_deref().unwrap_or_default(),
                    item.thumbnail_id.as_deref().unwrap_or_default(),
                    item.thumbnail_revision.as_deref().unwrap_or_default()
                );
                if attempted
                    .get(&key)
                    .is_some_and(|time| time.elapsed() < std::time::Duration::from_secs(300))
                {
                    continue;
                }
                if !media_path(&item).is_some_and(|path| path.is_file())
                    || online_thumbnail_url(&item, 0).is_none()
                {
                    continue;
                }
                attempted.insert(key, std::time::Instant::now());
                if cached_thumbnail(&item).is_some() {
                    continue;
                }
                if cache_thumbnail(&item).await.unwrap_or(false) {
                    downloads_version += 1;
                }
                break;
            }
            tokio::time::sleep(std::time::Duration::from_secs(15)).await;
        }
    });
    use_future({
        let wakeup = download_wakeup.clone();
        move || {
            let wakeup = wakeup.clone();
            async move {
                let attempted =
                    std::rc::Rc::new(std::cell::RefCell::new(std::collections::HashMap::<
                        (String, String, Option<String>),
                        std::time::Instant,
                    >::new()));
                let mut patch_attempted = std::collections::HashMap::<
                    (String, String, Option<String>),
                    std::time::Instant,
                >::new();
                loop {
                    let items = library()
                        .map(|value| value.media.clone())
                        .unwrap_or_default();
                    download_sync::flush(registry, &items).await;
                    for item in &items {
                        if download_sync::full_update_matches(&registry.peek(), item) && media_path(item).is_some_and(|path| path.is_file()) {
                            if let Err(e) = download_sync::set_full_update(registry, item, false) { client_notice.set(format!("Não foi possível atualizar o registro: {e}")); }
                        }
                    }
                    {
                        let desired = registry();
                        let mut candidates: Vec<_> = items
                            .iter()
                            .filter(|item| {
                                download_sync::wanted(&desired, item)
                                    && !item.missing_from_server
                                    && media_base_for(&item.server_id).is_ok()
                                    && !downloading.peek().contains_key(&transfer_key(item))
                                    && !media_path(item).is_some_and(|p| p.is_file())
                                    && (local_media(item).is_none() || download_sync::wants_full_update(&desired, item))
                                    && item
                                        .processing_state
                                        .as_deref()
                                        .is_none_or(|state| state == "ready")
                                    && (download_sync::is_priority(&desired, item)
                                        || attempted
                                            .borrow()
                                            .get(&(
                                                item.server_id.clone(),
                                                item.id.clone(),
                                                item.revision.clone(),
                                            ))
                                            .is_none_or(|time| time.elapsed().as_secs() >= 15))
                            })
                            .cloned()
                            .collect();
                        candidates.sort_by_key(|item| !download_sync::is_priority(&desired, item));
                        let slots = 6usize.saturating_sub(downloading.peek().len());
                        for item in candidates.into_iter().take(slots) {
                            let key = (
                                item.server_id.clone(),
                                item.id.clone(),
                                item.revision.clone(),
                            );
                            downloading.write().insert(
                                transfer_key(&item),
                                Transfer {
                                    received: 0,
                                    total: item.size,
                                },
                            );
                            let wakeup = wakeup.clone();
                            let attempted = attempted.clone();
                            spawn(async move {
                                let retry = run_requested_download(
                                    item.clone(),
                                    registry,
                                    downloading,
                                    downloads_version,
                                    client_notice,
                                )
                                .await;
                                if retry {
                                    attempted
                                        .borrow_mut()
                                        .insert(key, std::time::Instant::now());
                                } else {
                                    attempted.borrow_mut().remove(&key);
                                }
                                if let Err(e) = download_sync::clear_priority(registry, &item) {
                                    client_notice.set(format!(
                                        "Não foi possível atualizar a prioridade: {e}"
                                    ));
                                }
                                wakeup.notify_one();
                            });
                        }
                        if downloading.peek().is_empty() {
                            if let Some(item) = items.into_iter().find(|item| {
                                let key = (
                                    item.server_id.clone(),
                                    item.id.clone(),
                                    item.revision.clone(),
                                );
                                download_sync::wanted(&desired, item)
                                    && !item.missing_from_server
                                    && media_base_for(&item.server_id).is_ok()
                                    && item
                                        .processing_state
                                        .as_deref()
                                        .is_none_or(|state| state == "ready")
                                    && ["mp4", "m4v", "mov"].contains(
                                        &std::path::Path::new(&item.sort_key)
                                            .extension()
                                            .and_then(|s| s.to_str())
                                            .unwrap_or_default()
                                            .to_ascii_lowercase()
                                            .as_str(),
                                    )
                                    && local_media(item)
                                        .is_some_and(|local| local.revision != item.revision)
                                    && patch_attempted
                                        .get(&key)
                                        .is_none_or(|time| time.elapsed().as_secs() >= 60)
                            }) {
                                patch_attempted.insert(
                                    (
                                        item.server_id.clone(),
                                        item.id.clone(),
                                        item.revision.clone(),
                                    ),
                                    std::time::Instant::now(),
                                );
                                downloading.write().insert(
                                    transfer_key(&item),
                                    Transfer {
                                        received: 0,
                                        total: None,
                                    },
                                );
                                client_notice
                                    .set(format!("Atualizando legendas de {}…", item.title));
                                match subtitle_patch::prepare(&item).await {
                            Ok((partial, guard)) => {
                                let current = library().is_some_and(|data| data.media.iter().any(|current| current.id == item.id && current.server_id == item.server_id && current.revision == item.revision));
                                if current && download_sync::wanted(&registry(), &item) && local_media(&item).is_some() {
                                    match tokio::fs::rename(&partial, media_path(&item).unwrap()).await {
                                        Ok(()) => { downloads_version += 1; client_notice.set(format!("Legendas de {} atualizadas.", item.title)); }
                                        Err(e) => { let _ = tokio::fs::remove_file(&partial).await; client_notice.set(format!("Não foi possível salvar as legendas: {e}")); }
                                    }
                                } else { let _ = tokio::fs::remove_file(&partial).await; }
                                drop(guard);
                            }
                            Err(e) => client_notice.set(format!("Não foi possível atualizar as legendas de {}; cópia anterior preservada: {e}", item.title)),
                        }
                                downloading.write().remove(&transfer_key(&item));
                            }
                        }
                    }
                    let _ =
                        tokio::time::timeout(std::time::Duration::from_secs(15), wakeup.notified())
                            .await;
                }
            }
        }
    });
    use_future(move || async move {
        loop {
            tokio::time::sleep(std::time::Duration::from_secs(15)).await;
            if !error.peek().is_empty() {
                refresh += 1;
            }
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
    let catalog_download_wakeup = download_wakeup.clone();
    use_resource(move || {
        let wakeup = catalog_download_wakeup.clone();
        let _ = refresh();
        let found = discovered();
        async move {
            let mut cached = cached_catalogs();
            let mut failures = Vec::new();
            let mut reachable = Vec::new();
            let manual = media_bases(&Default::default());
            for base in media_bases(&found) {
                match fetch::<Library>(format!("{base}/api/library"))
                    .await
                    .and_then(|data| {
                        if (!manual.contains(&base)
                            && found
                                .get(&base)
                                .is_some_and(|expected| expected != &data.server_id))
                            || data.server_id.is_empty()
                            || data
                                .media
                                .iter()
                                .any(|item| item.server_id != data.server_id)
                        {
                            Err("O catálogo não identifica consistentemente seu servidor.".into())
                        } else {
                            Ok(data)
                        }
                    }) {
                    Ok(mut data) => {
                        for item in &mut data.media {
                            item.missing_from_server = false;
                            item.local_copy = None;
                        }
                        for folder in &mut data.folders {
                            folder.missing_from_server = false;
                        }
                        retain_local_missing(&mut data, cached.values());
                        reachable.push(base.clone());
                        if let Some(previous) = cached
                            .get(&base)
                            .filter(|previous| previous.server_id != data.server_id)
                            .cloned()
                        {
                            cached.insert(format!("offline:{}", previous.server_id), previous);
                        }
                        cached.insert(base, data);
                    }
                    Err(e) => failures.push((base, e)),
                }
            }
            let failures: Vec<_> = failures
                .into_iter()
                .filter(|(base, _)| {
                    !found.get(base).is_some_and(|owner| {
                        reachable.iter().any(|base| {
                            cached
                                .get(base)
                                .is_some_and(|library| &library.server_id == owner)
                        })
                    })
                })
                .map(|(base, e)| format!("{base}: {e}"))
                .collect();
            let data = combine_catalogs(&cached, &reachable, &found);
            let saved = data_dir()
                .ok_or("Pasta de dados indisponível".to_owned())
                .and_then(|dir| {
                    serde_json::to_vec(&cached)
                        .map_err(|e| e.to_string())
                        .and_then(|bytes| write_private(&dir.join("server-catalogs.json"), &bytes))
                });
            if let Err(e) = saved {
                client_notice.set(format!(
                    "Não foi possível atualizar a biblioteca offline: {e}"
                ));
            }
            if let Some((mut current, source)) = player() {
                if let Some(updated) = data
                    .as_ref()
                    .into_iter()
                    .flat_map(|library| library.media.iter())
                    .find(|item| {
                        item.id == current.id
                            && item.server_id == current.server_id
                            && item.revision == current.revision
                    })
                {
                    if updated.visual_languages != current.visual_languages {
                        current.visual_languages = updated.visual_languages.clone();
                        player.set(Some((current, source)));
                    }
                }
            }
            library.set(data.map(std::sync::Arc::new));
            wakeup.notify_one();
            error.set(if failures.is_empty() { String::new() } else { format!("Não foi possível atualizar todas as bibliotecas; os dados salvos podem estar desatualizados: {}", failures.join("; ")) });
            match fetch::<Status>(format!("{}/api/admin/status", admin_base())).await {
                Ok(data) => {
                    status.set(Some(data));
                    admin_error.set(String::new());
                }
                Err(e) => admin_error.set(format!("Não foi possível verificar o servidor: {e}")),
            }
        }
    });
    use_resource(move || {
        let _ = refresh();
        let selected_path = server_path();
        async move {
            let result = reqwest::Client::new()
                .post(format!("{}/api/admin/library", admin_base()))
                .json(&serde_json::json!({"path": selected_path, "include_tree": false}))
                .timeout(std::time::Duration::from_secs(10))
                .send()
                .await;
            if server_path() != selected_path {
                return;
            }
            match result {
                Ok(response) if response.status().is_success() => {
                    let decoded = response.json::<AdminLibrary>().await;
                    if server_path() != selected_path {
                        return;
                    }
                    match decoded {
                        Ok(value) => {
                            selected_server_items
                                .write()
                                .retain(|path| value.items.iter().any(|item| &item.path == path));
                            server_items.set(value.items);
                            server_items_path.set(Some(selected_path.clone()));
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
    let continuing = use_memo(move || {
        let _ = progress_version();
        library()
            .unwrap_or_default()
            .media
            .iter()
            .filter(|item| {
                let effective = if item.local_copy.is_some() {
                    local_media(item).unwrap_or(item)
                } else {
                    item
                };
                effective.content_type.starts_with("video/")
            })
            .cloned()
            .filter_map(|item| {
                let saved = read_progress(&item)?;
                let duration = saved.duration?;
                if saved.seconds > 0.0
                    && saved.seconds / duration < 0.9
                    && (item
                        .processing_state
                        .as_deref()
                        .is_none_or(|state| state == "ready")
                        || local_media(&item).is_some())
                {
                    Some((item, saved.seconds / duration))
                } else {
                    None
                }
            })
            .take(12)
            .collect::<Vec<_>>()
    });
    let playback_queue = use_memo(move || {
        let _ = downloads_version();
        let Some(origin) = queue_origin() else {
            return Vec::new();
        };
        let data = library().unwrap_or_default();
        let folders = data
            .folders
            .iter()
            .map(|folder| (folder.id.as_str(), folder))
            .collect();
        let kind = media_kind(&origin, &folders);
        let excluded = queue_excluded();
        let playable = |item: &&Media| {
            let effective = if item.local_copy.is_some() {
                local_media(item).unwrap_or(item)
            } else {
                item
            };
            (effective.content_type.starts_with("audio/")
                || effective.content_type.starts_with("video/"))
                && media_kind(effective, &folders) == kind
                && (item
                    .processing_state
                    .as_deref()
                    .is_none_or(|state| state == "ready")
                    || local_media(item).is_some())
        };
        let mut queue = data
            .media
            .iter()
            .filter(|item| {
                item.server_id == origin.server_id
                    && item.folder_id == origin.folder_id
                    && !excluded
                        .get(&item.server_id)
                        .is_some_and(|ids| ids.contains(&item.id))
                    && playable(item)
            })
            .cloned()
            .collect::<Vec<_>>();
        for (owner, id) in queued_extras() {
            if let Some(item) = data
                .media
                .iter()
                .find(|item| item.server_id == owner && item.id == id)
                .filter(playable)
            {
                if !queue
                    .iter()
                    .any(|entry| entry.server_id == owner && entry.id == id)
                {
                    queue.push(item.clone());
                }
            }
        }
        let order = shuffle_order();
        if !order.is_empty() {
            let positions: std::collections::HashMap<_, _> = order
                .iter()
                .enumerate()
                .map(|(index, key)| (key, index))
                .collect();
            queue.sort_by_key(|item| {
                positions
                    .get(&(item.server_id.clone(), item.id.clone()))
                    .copied()
                    .unwrap_or(usize::MAX)
            });
        }
        queue
    });
    let queue = playback_queue();
    let queue_index = player().and_then(|(item, _)| {
        queue
            .iter()
            .position(|candidate| candidate.id == item.id && candidate.server_id == item.server_id)
    });
    let previous_item = queue_index
        .and_then(|index| index.checked_sub(1))
        .and_then(|index| queue.get(index))
        .cloned();
    let next_item = queue_index.and_then(|index| queue.get(index + 1)).cloned();
    let _ = downloads_version();
    let data = library().unwrap_or_default();
    let server_names = data.servers.clone();
    let subtitle_key = player()
        .map(|(item, _)| format!("{}:{}", item.server_id, item.id))
        .unwrap_or_default();
    let subtitle_draft = subtitle_drafts()
        .ok()
        .and_then(|drafts| drafts.get(&subtitle_key).cloned())
        .unwrap_or_default();
    let pending_downloads: Vec<_> = if show_download_queue() {
        let desired = registry();
        let active = downloading();
        data.media
            .iter()
            .filter(|item| {
                (download_sync::wanted(&desired, item) || active.contains_key(&transfer_key(item)))
                    && local_media(item).is_none()
            })
            .take(download_queue_limit().saturating_add(1))
            .cloned()
            .collect()
    } else {
        Vec::new()
    };
    let playback_folders: std::collections::HashMap<_, _> = if player().is_some() {
        data.folders
            .iter()
            .map(|folder| (folder.id.as_str(), folder))
            .collect()
    } else {
        Default::default()
    };
    let playback_kind =
        queue_origin().map(|origin| media_kind(&origin, &playback_folders).to_owned());
    let query = search_key(search().trim());
    let admin_query = search_key(server_search().trim());
    let current_folder = folder();
    let selected_filter = filter();
    let mut matching_folders = std::collections::HashSet::new();
    let mut matching_media = std::collections::HashSet::new();
    if selected_filter != "Todos" {
        let by_id: std::collections::HashMap<_, _> = data
            .folders
            .iter()
            .map(|folder| (folder.id.as_str(), folder))
            .collect();
        for item in &data.media {
            let effective = if item.local_copy.is_some() {
                local_media(item).unwrap_or(item)
            } else {
                item
            };
            let audio = effective.content_type.starts_with("audio/");
            let matches = match selected_filter {
                "Vídeos" => effective.content_type.starts_with("video/"),
                "Áudios" => audio,
                "Músicas" => audio && media_kind(effective, &by_id) == "music",
                "Podcasts" => (audio || effective.content_type.starts_with("video/")) && media_kind(effective, &by_id) == "podcast",
                "Downloads" => local_media(item).is_some(),
                _ => false,
            };
            if !matches {
                continue;
            }
            matching_media.insert(item.id.as_str());
            let mut parent = item.folder_id.as_deref();
            for _ in 0..data.folders.len() {
                let Some(folder) = parent.and_then(|id| by_id.get(id)) else {
                    break;
                };
                if !matching_folders.insert(folder.id.as_str()) {
                    break;
                }
                parent = folder.parent_id.as_deref();
            }
        }
    }
    let folders: Vec<_> = data
        .folders
        .iter()
        .filter(|f| {
            if selected_filter != "Todos" && !matching_folders.contains(f.id.as_str()) {
                return false;
            }
            if query.is_empty() {
                f.parent_id == current_folder
            } else {
                f.search_name.contains(&query)
            }
        })
        .map(|item| (item.clone(), folder_path(&data.folders, item)))
        .collect();
    let media: Vec<_> = data
        .media
        .iter()
        .filter(|m| {
            (if query.is_empty() {
                m.folder_id == current_folder
            } else {
                m.search_title.contains(&query) || m.search_sort_key.contains(&query)
            }) && (selected_filter == "Todos" || matching_media.contains(m.id.as_str()))
        })
        .collect();
    let total_items = folders.len() + media.len();
    let mut order_groups = std::collections::HashMap::<&str, Vec<&str>>::new();
    if selected_filter == "Todos" && query.is_empty() {
        for item in data
            .media
            .iter()
            .filter(|item| item.folder_id == current_folder && !item.missing_from_server)
        {
            order_groups
                .entry(item.server_id.as_str())
                .or_default()
                .push(item.id.as_str());
        }
    }
    let order_positions: std::collections::HashMap<_, _> = order_groups
        .values()
        .flat_map(|ids| {
            ids.iter()
                .enumerate()
                .map(|(index, id)| (*id, (index > 0, index + 1 < ids.len())))
        })
        .collect();
    let folder_limit = folders.len().min(visible_items());
    let media_limit = visible_items().saturating_sub(folder_limit);
    rsx! {
        style { {include_str!("style.css")} }
        div { class: "shell",
            aside {
                h1 { "Bjorn" }
                button { class: if !page() { "nav selected" } else { "nav" }, onclick: move |_| { if page() { refresh += 1; } page.set(false); }, "Biblioteca" }
                button { class: if page() { "nav selected" } else { "nav" }, onclick: move |_| page.set(true), "Servidor" }
            }
            main {
                tv::TvControls { item: player().map(|(item, _)| item), syncing, notice: client_notice, progress_version, remote_playback, stale_local, session: tv_session }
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
                        button { disabled: sending(), onclick: move |_| { sending.set(true); spawn(async move {
                            notice.set(match queue_action("restart", None).await { Ok(()) => "Reinício solicitado; verificando o estado do servidor.".into(), Err(e) => e });
                            sending.set(false); refresh += 1;
                        }); }, "Reiniciar servidor da POC" }
                        if state.network_paused { p { "Transferências pausadas: rede limitada, conexão indisponível ou estado da rede não confirmado." } }
                        if !state.download_status.is_empty() { p { "{state.download_status}" } }
                        if let Some(download) = state.download.filter(|job| job.state != "idle") {
                            section { class: "queue-job", aria_label: "Download do servidor",
                                h3 { "Download do servidor" }
                                p { "{queue_state(&download.state)} · {download.url}" }
                                if let Some(progress) = download.progress.filter(|value| value.is_finite() && *value > 0.0 && *value <= 100.0) {
                                    progress { max: "100", value: "{progress}", aria_label: "Progresso do download do servidor" }
                                    span { "{progress:.0}%" }
                                }
                                if let Some(error) = download.error.as_ref().filter(|value| !value.is_empty()) { p { class: "error", "{error}" } }
                                if download.state == "failed" && download.shared == Some(false) && download.media_kind.as_deref().is_some_and(|kind| ["video", "music", "podcast", "document"].contains(&kind)) && !download.url.is_empty() {
                                    button { disabled: sending(), onclick: { let job = download.clone(); move |_| { let job = job.clone(); sending.set(true); spawn(async move {
                                        let body = serde_json::json!({"url": job.url, "media_kind": job.media_kind, "include_video": job.include_video.unwrap_or(false), "shared": false, "max_height": job.max_height});
                                        notice.set(match queue_action("download", Some(body)).await { Ok(()) => "Nova tentativa solicitada.".into(), Err(e) => e });
                                        sending.set(false); refresh += 1;
                                    }); } }, "Tentar download novamente" }
                                }
                            }
                        }
                        if !state.conversion_status.is_empty() { p { "{state.conversion_status}" } }
                        if !state.subtitles.status.is_empty() { p { "Legendas: {state.subtitles.status}" } }
                        h3 { "Fila" }
                        if state.playlist_queue.is_empty() && state.imports.is_empty() { p { "Nenhum item na fila." } }
                        for job in state.playlist_queue {
                            div { class: "queue-job",
                                strong { if job.title.is_empty() { "Playlist" } else { "{job.title}" } }
                                p { "Estado: {queue_state(&job.state)}" }
                                if !job.error.is_empty() { p { class: "error", "{job.error}" } }
                                if job.state == "failed" || (job.state == "listing" && state.network_paused && job.approved == 0) {
                                    button { disabled: sending(), onclick: { let allow_metered = state.network_paused; move |_| { let id = job.id; sending.set(true); spawn(async move {
                                        notice.set(match queue_action(&format!("playlist-queue/{id}/inspect"), Some(serde_json::json!({"allow_metered": allow_metered}))).await { Ok(()) => "Consulta solicitada.".into(), Err(e) => e });
                                        sending.set(false); refresh += 1;
                                    }); } }, if state.network_paused { "Consultar mesmo com rede limitada ou não confirmada" } else { "Tentar consulta novamente" } }
                                }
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
                                        if item.retryable == 1 && (item.state == "failed" || ((state.network_paused || job.state == "paused") && item.approved == 0 && ["queued", "downloading"].contains(&item.state.as_str()))) {
                                            button { disabled: sending(), onclick: { let allow_metered = state.network_paused || job.state == "paused"; move |_| { let id = job.id; let index = item.index; sending.set(true); spawn(async move {
                                                notice.set(match queue_action(&format!("playlist-queue/{id}/{index}/download"), Some(serde_json::json!({"allow_metered": allow_metered}))).await { Ok(()) => "Download solicitado.".into(), Err(e) => e });
                                                sending.set(false); refresh += 1;
                                            }); } }, if state.network_paused { "Baixar mesmo com rede limitada ou não confirmada" } else if job.state == "paused" { "Baixar agora" } else { "Tentar novamente" } }
                                        }
                                    }
                                }
                            }
                        }
                        if state.imports.iter().any(|job| job.state == "dlq") {
                            if clear_failed_imports() {
                                div { class: "queue-job", role: "alert",
                                    p { "Remover todos os links com falha? Os arquivos e os downloads em andamento serão mantidos." }
                                    button { disabled: sending(), onclick: move |_| { sending.set(true); spawn(async move {
                                        let result = reqwest::Client::new().delete(format!("{}/api/admin/imports/dlq", admin_base())).timeout(std::time::Duration::from_secs(5)).send().await;
                                        match result {
                                            Ok(response) if response.status().is_success() => { clear_failed_imports.set(false); failed_import_removal.set(None); notice.set("Links com falha removidos da fila.".into()); refresh += 1; }
                                            Ok(response) => notice.set(format!("Servidor recusou a operação: {}", response.status())),
                                            Err(e) => notice.set(format!("Não foi possível confirmar a operação: {e}")),
                                        }
                                        sending.set(false);
                                    }); }, "Confirmar remoção das falhas" }
                                    button { disabled: sending(), onclick: move |_| clear_failed_imports.set(false), "Cancelar" }
                                }
                            } else {
                                button { disabled: sending(), onclick: move |_| clear_failed_imports.set(true), "Limpar falhas" }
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
                                    if failed_import_removal() == Some(job.id) {
                                        p { role: "alert", "Remover este link com falha da fila?" }
                                        button { disabled: sending(), onclick: move |_| { let id = job.id; sending.set(true); spawn(async move {
                                            let result = reqwest::Client::new().delete(format!("{}/api/admin/imports/{id}", admin_base())).timeout(std::time::Duration::from_secs(5)).send().await;
                                            match result {
                                                Ok(response) if response.status().is_success() => { failed_import_removal.set(None); notice.set("Link removido da fila.".into()); refresh += 1; }
                                                Ok(response) => { let code = response.status(); let detail = response.json::<serde_json::Value>().await.ok().and_then(|v| v.get("detail").and_then(|x| x.as_str()).map(str::to_owned)); notice.set(detail.unwrap_or_else(|| format!("Servidor recusou a operação: {code}"))); }
                                                Err(e) => notice.set(format!("Não foi possível confirmar a operação: {e}")),
                                            }
                                            sending.set(false);
                                        }); }, "Confirmar remoção" }
                                        button { disabled: sending(), onclick: move |_| failed_import_removal.set(None), "Cancelar" }
                                    } else {
                                        button { disabled: sending(), onclick: move |_| failed_import_removal.set(Some(job.id)), "Remover da fila" }
                                    }
                                }
                            }
                        }
                    }
                    div { class: "filters",
                    button { disabled: sending(), onclick: move |_| { sending.set(true); spawn(async move {
                        notice.set(match queue_action("queue/dismiss-completed", None).await { Ok(()) => "Solicitação de limpeza da fila processada.".into(), Err(e) => e });
                        sending.set(false); refresh += 1;
                    }); }, "Remover concluídos da fila" }
                    button { onclick: move |_| refresh += 1, "Atualizar estado" }
                    button { onclick: move |_| { spawn(async move {
                        match reqwest::Client::new().post(format!("{}/api/admin/playlist-queue/retry-failed", admin_base())).send().await {
                            Ok(response) if response.status().is_success() => { notice.set("Solicitação de reenvio processada.".into()); refresh += 1; },
                            Ok(response) => notice.set(format!("Não foi possível reenfileirar: {}", response.status())),
                            Err(e) => notice.set(format!("Não foi possível confirmar a operação: {e}")),
                        }
                    }); }, "Tentar novamente os itens com falha" }
                    }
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
                            if let Some(Ok(profiles)) = chrome_profiles() {
                                select { value: "{current.chrome_profile}", onchange: { let mut value = current.clone(); move |event| {
                                    value.chrome_profile = event.value(); config.set(Some(value.clone()));
                                    if let Err(e) = save_config_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                } },
                                    option { value: "", "Sem perfil" }
                                    if !current.chrome_profile.is_empty() && !profiles.iter().any(|profile| profile.id == current.chrome_profile) {
                                        option { value: "{current.chrome_profile}", "{current.chrome_profile} · perfil salvo não encontrado" }
                                    }
                                    for profile in profiles { option { value: "{profile.id}", "{profile.name} ({profile.id})" } }
                                }
                            } else {
                                input { value: "{current.chrome_profile}", oninput: { let mut value = current.clone(); move |event| {
                                    value.chrome_profile = event.value(); config.set(Some(value.clone()));
                                    if let Err(e) = save_config_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                } } }
                            }
                        }
                        if let Some(Err(e)) = chrome_profiles() { p { "Não foi possível consultar os perfis do Chrome: {e}" } }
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
                                        match response.json::<Status>().await {
                                            Ok(updated) => { status.set(Some(updated)); admin_error.set(String::new()); notice.set("Configuração salva.".into()); },
                                            Err(_) => { admin_error.set("Configuração salva; verificando o estado atual do servidor.".into()); notice.set("Configuração salva.".into()); },
                                        }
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
                        let value = event.value(); draft.set(value.clone()); preview.set(None); preview_epoch += 1; preview_loading.set(false);
                        let mut options = import_options(); options.url = value.clone(); options.height = None;
                        if let Err(e) = save_import_options(&options) { notice.set(format!("Não foi possível guardar as opções: {e}")); }
                        import_options.set(options);
                        let result = draft_path().ok_or("Pasta de dados indisponível".to_owned()).and_then(|file| write_private(&file, value.as_bytes()));
                        if let Err(e) = result { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                    } }
                    div { class: "filters", for (label, value) in [("Vídeo", "video"), ("Música", "music"), ("Podcast", "podcast"), ("Documento", "document")] { button { class: if import_options().kind == value { "active" } else { "" }, onclick: move |_| {
                        let mut options = import_options(); options.kind = value.into(); options.height = None; options.url = draft();
                        if let Err(e) = save_import_options(&options) { notice.set(format!("Não foi possível guardar as opções: {e}")); }
                        import_options.set(options); preview.set(None); preview_epoch += 1; preview_loading.set(false);
                    }, "{label}" } } }
                    if import_options().kind == "podcast" {
                        div { class: "filters", for (label, value) in [("Só áudio", false), ("Com vídeo", true)] { button { class: if import_options().include_video == value { "active" } else { "" }, onclick: move |_| {
                            let mut options = import_options(); options.include_video = value;
                            if let Err(e) = save_import_options(&options) { notice.set(format!("Não foi possível guardar as opções: {e}")); }
                            import_options.set(options);
                        }, "{label}" } } }
                    }
                    if import_options().kind == "video" && reqwest::Url::parse(draft().trim()).ok().is_some_and(|url| ["http", "https"].contains(&url.scheme()) && !url.path().to_ascii_lowercase().ends_with(".torrent")) {
                        button { disabled: preview_loading(), onclick: move |_| {
                            let url = draft(); preview_epoch += 1; let epoch = preview_epoch(); preview_loading.set(true); preview.set(None); notice.set(String::new());
                            spawn(async move {
                                let result = async {
                                    reqwest::Client::new().post(format!("{}/api/admin/imports/preview", admin_base()))
                                        .json(&serde_json::json!({"url": url.trim(), "media_kind": "video"}))
                                        .timeout(std::time::Duration::from_secs(180)).send().await?
                                        .error_for_status()?.json::<ImportPreview>().await
                                }.await;
                                if preview_epoch() == epoch && draft() == url && import_options().kind == "video" {
                                    match result {
                                        Ok(value) => preview.set(Some((url, value))),
                                        Err(e) => notice.set(format!("Não foi possível consultar as resoluções: {e}")),
                                    }
                                }
                                if preview_epoch() == epoch { preview_loading.set(false); }
                            });
                        }, if preview_loading() { "Consultando resoluções…" } else { "Consultar resoluções" } }
                        if let Some((url, value)) = preview().filter(|(url, _)| url == &draft()) {
                            p { "{value.title} · {value.count} item(ns). As estimativas podem variar." }
                            if value.resolutions.is_empty() { p { "Nenhuma resolução foi retornada. Você pode tentar a melhor disponível." } }
                            label { "Resolução máxima"
                                select { value: import_options().height.map(|v| v.to_string()).unwrap_or_default(), onchange: move |event| {
                                    let mut options = import_options(); options.url = url.clone(); options.height = event.value().parse().ok();
                                    if let Err(e) = save_import_options(&options) { notice.set(format!("Não foi possível guardar as opções: {e}")); }
                                    import_options.set(options);
                                },
                                    option { value: "", "Melhor disponível" }
                                    if let Some(height) = import_options().height.filter(|height| !value.resolutions.iter().any(|resolution| &resolution.height == height)) {
                                        option { value: "{height}", "{height}p · escolha salva, não retornada na consulta" }
                                    }
                                    for resolution in value.resolutions {
                                        option { value: "{resolution.height}", if let Some(bytes) = resolution.estimated_bytes { "{resolution.height}p · aproximadamente {(bytes as f64 / 1_000_000.0):.1} MB" } else { "{resolution.height}p · tamanho não estimado" } }
                                    }
                                }
                            }
                        } else if let Some(height) = import_options().height.filter(|_| import_options().url == draft()) {
                            p { "Resolução máxima salva no rascunho: {height}p. Consulte as resoluções para alterá-la." }
                        }
                    }
                    button { disabled: sending() || draft().trim().is_empty(), onclick: move |_| {
                        let url = draft(); let options = import_options(); let media_kind = options.kind.clone(); let height = if options.url == url && media_kind == "video" { options.height } else { None }; sending.set(true); notice.set(String::new());
                        spawn(async move {
                            let trimmed = url.trim();
                            let torrent = reqwest::Url::parse(trimmed).ok().is_some_and(|parsed| parsed.scheme() == "magnet" || parsed.path().to_ascii_lowercase().ends_with(".torrent"));
                            let endpoint = if media_kind == "document" || torrent { "download" } else { "playlist-queue" };
                            let result = reqwest::Client::new().post(format!("{}/api/admin/{endpoint}", admin_base())).json(&serde_json::json!({"url": trimmed, "media_kind": media_kind, "max_height": height, "include_video": media_kind == "podcast" && options.include_video})).timeout(std::time::Duration::from_secs(30)).send().await;
                            match result {
                                Ok(response) if response.status().is_success() => { notice.set("Pedido enviado ao servidor.".into()); if draft() == url && import_options() == options { draft.set(String::new()); preview.set(None); if let Some(file) = draft_path() { let _ = std::fs::remove_file(file); } let mut options = import_options(); options.url.clear(); options.height = None; if let Err(e) = save_import_options(&options) { notice.set(format!("Pedido enviado, mas não foi possível limpar as opções: {e}")); } import_options.set(options); } refresh += 1; },
                                Ok(response) => notice.set(format!("Servidor recusou o pedido: {}", response.status())),
                                Err(e) => notice.set(format!("Não foi possível confirmar o pedido: {e}")),
                            }
                            sending.set(false);
                        });
                    }, "Enviar download" }
                    if !notice().is_empty() { p { "{notice}" } }
                    h3 { "Arquivos do servidor" }
                    if let Some(value) = admin_subtitle() {
                        section { class: "queue-job", aria_label: "Gerar legenda no servidor",
                            h4 { "Gerar legenda" }
                            p { "{value.path}" }
                            if status().is_none_or(|server| server.config.server_id != value.server_id) {
                                p { "Este rascunho pertence a outro servidor. Restaure a configuração anterior ou descarte o pedido." }
                            }
                            label { "Idioma do áudio"
                                select { value: "{value.source}", onchange: { let mut value = value.clone(); move |event| {
                                    value.source = event.value(); admin_subtitle.set(Some(value.clone()));
                                    if let Err(e) = save_admin_subtitle_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                } },
                                    for (id, name) in [("auto", "Detectar automaticamente"), ("pt", "Português"), ("en", "Inglês"), ("fr", "Francês"), ("ja", "Japonês"), ("zh", "Chinês"), ("ko", "Coreano")] { option { value: "{id}", "{name}" } }
                                }
                            }
                            label { "Gerar legenda em"
                                select { value: "{value.target}", onchange: { let mut value = value.clone(); move |event| {
                                    value.target = event.value(); admin_subtitle.set(Some(value.clone()));
                                    if let Err(e) = save_admin_subtitle_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                } }, option { value: "pt", "Português" } option { value: "en", "Inglês" } }
                            }
                            p { "A geração transcreve a primeira faixa de áudio e pode conter erros. A tradução depende do modelo configurado no servidor." }
                            button { disabled: sending() || !admin_error().is_empty() || status().is_none_or(|server| server.config.server_id != value.server_id), onclick: { let value = value.clone(); move |_| { let value = value.clone(); sending.set(true); spawn(async move {
                                let body = serde_json::json!({"path": value.path, "source": value.source, "target": value.target});
                                match queue_action("subtitles/generate", Some(body)).await {
                                    Ok(()) => {
                                        notice.set("Geração de legenda solicitada ao servidor.".into());
                                        if admin_subtitle().as_ref() == Some(&value) {
                                            match clear_admin_subtitle_draft() {
                                                Ok(()) => admin_subtitle.set(None),
                                                Err(e) => notice.set(format!("Solicitação enviada, mas não foi possível limpar o rascunho: {e}")),
                                            }
                                        }
                                        refresh += 1;
                                    }
                                    Err(e) => notice.set(e),
                                }
                                sending.set(false);
                            }); } }, "Solicitar geração" }
                            button { disabled: sending(), onclick: move |_| match clear_admin_subtitle_draft() {
                                Ok(()) => admin_subtitle.set(None),
                                Err(e) => notice.set(format!("Não foi possível descartar o rascunho: {e}")),
                            }, "Descartar pedido" }
                        }
                    }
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
                    div { class: "breadcrumbs", button { disabled: sending() || trash_selection().is_some(), onclick: move |_| { selected_server_items.write().clear(); navigate_server(".".to_owned(), server_path, server_error, notice); }, "Biblioteca" } span { "{server_path}" } }
                    label { "Pesquisar nesta pasta"
                        input { r#type: "search", disabled: sending() || trash_selection().is_some(), value: "{server_search}", oninput: move |event| {
                            selected_server_items.write().clear();
                            let value = event.value();
                            server_search.set(value.clone());
                            if let Some(path) = data_dir() {
                                if let Err(e) = write_private(&path.join("server-search-draft"), value.as_bytes()) { notice.set(format!("Não foi possível guardar a pesquisa: {e}")); }
                            } else { notice.set("Não foi possível guardar a pesquisa: pasta de dados indisponível.".into()); }
                        } }
                    }
                    if let Some(value) = move_draft() {
                        div { class: "queue-job",
                            p { "Organizar: {value.source}" }
                            label { "Pasta de destino (relativa à biblioteca; . indica a raiz)"
                                input { value: "{value.destination}", oninput: move |event| {
                                    if let Some(mut value) = move_draft() { value.destination = event.value(); move_draft.set(Some(value.clone()));
                                        if let Err(e) = save_move_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                    }
                                } }
                            }
                            label { "Nome no destino"
                                input { value: "{value.name}", oninput: move |event| {
                                    if let Some(mut value) = move_draft() { value.name = event.value(); move_draft.set(Some(value.clone()));
                                        if let Err(e) = save_move_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                    }
                                } }
                            }
                            button { disabled: sending() || value.name.trim().is_empty() || value.destination.trim().is_empty(), onclick: move |_| {
                                let original = value.clone(); sending.set(true);
                                spawn(async move {
                                    let body = serde_json::json!({"source": original.source, "destination_folder": original.destination.trim(), "new_name": original.name.trim()});
                                    match queue_action("move", Some(body)).await {
                                        Ok(()) => { notice.set("Item organizado na biblioteca.".into()); if move_draft().as_ref() == Some(&original) { match remove_move_draft() { Ok(()) => move_draft.set(None), Err(e) => notice.set(format!("Item organizado, mas não foi possível remover o rascunho: {e}")) } } refresh += 1; }
                                        Err(e) => notice.set(e),
                                    }
                                    sending.set(false);
                                });
                            }, "Mover ou renomear" }
                            button { disabled: sending(), onclick: move |_| { match remove_move_draft() { Ok(()) => move_draft.set(None), Err(e) => notice.set(format!("Não foi possível descartar o rascunho: {e}")) } }, "Descartar edição" }
                        }
                    }
                    if let Some(items) = trash_selection() {
                        div { class: "queue-job", role: "alert",
                            p { "Mover {items.len()} item(ns) para a Lixeira?" }
                            ul { for item in &items { li { "{item.path}" } } }
                            button { disabled: sending(), onclick: move |_| { let paths: Vec<_> = items.iter().map(|item| item.path.clone()).collect(); sending.set(true); spawn(async move {
                                let result = reqwest::Client::new().delete(format!("{}/api/admin/library", admin_base())).json(&serde_json::json!({"paths": paths})).timeout(std::time::Duration::from_secs(30)).send().await;
                                match result {
                                    Ok(response) if response.status().is_success() => {
                                        match response.json::<serde_json::Value>().await {
                                            Ok(value) if value.get("paths").and_then(|paths| paths.as_array()).is_some() => { let count = value["paths"].as_array().map_or(0, Vec::len); notice.set(format!("{count} item(ns) movido(s) para a Lixeira.")); trash_selection.set(None); selected_server_items.write().clear(); }
                                            _ => notice.set("Não foi possível confirmar os itens movidos. Confira a pasta antes de tentar novamente.".into()),
                                        }
                                        refresh += 1;
                                    }
                                    Ok(response) => { let code = response.status(); let detail = response.json::<serde_json::Value>().await.ok().and_then(|v| v.get("detail").and_then(|v| v.as_str()).map(str::to_owned)); notice.set(detail.unwrap_or_else(|| format!("Servidor recusou a operação: {code}"))); refresh += 1; }
                                    Err(e) => { notice.set(format!("Não foi possível confirmar a operação; confira a pasta antes de tentar novamente: {e}")); refresh += 1; }
                                }
                                sending.set(false);
                            }); }, "Confirmar envio à Lixeira" }
                            button { disabled: sending(), onclick: move |_| trash_selection.set(None), "Cancelar" }
                        }
                    }
                    if server_items_path().as_deref() != Some(&server_path()) && server_error().is_empty() { p { "Carregando arquivos desta pasta…" } }
                    if server_items_path().as_deref() == Some(&server_path()) && server_error().is_empty() {
                        if !selected_server_items().is_empty() {
                            button { disabled: sending() || move_draft().is_some() || trash_selection().is_some(), onclick: move |_| {
                                let selected = selected_server_items();
                                let items = server_items().into_iter().filter(|item| selected.contains(&item.path)).collect::<Vec<_>>();
                                if !items.is_empty() { trash_selection.set(Some(items)); }
                            }, "Mover selecionados para a Lixeira ({selected_server_items().len()})" }
                        }
                        if server_items().iter().all(|item| !search_key(&item.name).contains(&admin_query)) { p { if server_search().trim().is_empty() { "Pasta sem itens." } else { "Nenhum item encontrado nesta pasta." } } }
                        for item in server_items().into_iter().filter(|item| search_key(&item.name).contains(&admin_query)) {
                        div { class: "media-row",
                            button { class: "icon-button", aria_label: "Selecionar {item.name}", aria_pressed: "{selected_server_items().contains(&item.path)}", disabled: sending() || trash_selection().is_some(), onclick: { let path = item.path.clone(); move |_| {
                                if selected_server_items().contains(&path) { selected_server_items.write().remove(&path); }
                                else if selected_server_items().len() < 1000 { selected_server_items.write().insert(path.clone()); }
                                else { notice.set("Selecione até 1000 itens por vez.".into()); }
                            } }, if selected_server_items().contains(&item.path) { "☑" } else { "☐" } }
                            if item.kind == "folder" { button { class: "entry", disabled: sending() || trash_selection().is_some(), onclick: { let path = item.path.clone(); move |_| { selected_server_items.write().clear(); navigate_server(path.clone(), server_path, server_error, notice); } }, "▸ {item.name}" } }
                            else { span { class: "entry", "{item.name}" } }
                            if item.kind == "folder" {
                                details { summary { "Classificar {item.name}" }
                                    if let Some(kind) = status().and_then(|state| {
                                        let id = format!("{:x}", Sha256::digest(format!("{}:{}", state.config.server_id, item.path).as_bytes()));
                                        data.folders.iter().find(|folder| folder.id == id && folder.server_id == state.config.server_id).map(|folder| folder.media_kind.clone())
                                    }) {
                                        p { "Último catálogo — tipo próprio: " {match kind.as_deref() { Some("video") => "Vídeo", Some("music") => "Música", Some("podcast") => "Podcast", None => "Herdado", Some(_) => "Outro" }} }
                                    } else { p { "Tipo da pasta ainda não verificado no catálogo." } }
                                    p { "Subpastas sem tipo próprio herdam esta classificação." }
                                    for (label, kind) in [("Herdar", "inherit"), ("Vídeo", "video"), ("Música", "music"), ("Podcast", "podcast")] {
                                        button { disabled: sending() || status().is_none() || !admin_error().is_empty(), aria_label: "{label}: {item.name}", onclick: { let path = item.path.clone(); move |_| {
                                            let path = path.clone(); let owner = status().map(|value| value.config.server_id).unwrap_or_default(); sending.set(true);
                                            spawn(async move {
                                                let result = match media_base_for(&owner) {
                                                    Ok(base) => reqwest::Client::new().put(format!("{base}/api/library/folder-media-kind")).json(&serde_json::json!({"path": path, "media_kind": kind})).timeout(std::time::Duration::from_secs(5)).send().await.map_err(|e| e.to_string()),
                                                    Err(e) => Err(e),
                                                };
                                                notice.set(match result {
                                                    Ok(response) if response.status().is_success() => "Classificação da pasta atualizada.".into(),
                                                    Ok(response) => format!("Servidor recusou a classificação: {}", response.status()),
                                                    Err(e) => format!("Não foi possível confirmar a classificação: {e}"),
                                                });
                                                sending.set(false); refresh += 1;
                                            });
                                        } }, "{label}" }
                                    }
                                }
                            }
                            if item.kind != "folder" && std::path::Path::new(&item.path).extension().and_then(|ext| ext.to_str()).is_some_and(|ext| ["mp4", "mov", "m4v"].iter().any(|supported| ext.eq_ignore_ascii_case(supported))) {
                                button { disabled: sending(), onclick: { let path = item.path.clone(); move |_| { let path = path.clone(); sending.set(true); spawn(async move {
                                    notice.set(match queue_action("subtitles/search", Some(serde_json::json!({"path": path}))).await { Ok(()) => "Busca de legendas solicitada ao servidor.".into(), Err(e) => e });
                                    sending.set(false); refresh += 1;
                                }); } }, "Buscar legendas: {item.name}" }
                                button { disabled: sending() || admin_subtitle().is_some() || status().is_none() || !admin_error().is_empty(), onclick: { let path = item.path.clone(); move |_| {
                                    let Some(server) = status() else { return; };
                                    let value = AdminSubtitleDraft { path: path.clone(), server_id: server.config.server_id, source: "auto".into(), target: "pt".into() };
                                    match save_admin_subtitle_draft(&value) {
                                        Ok(()) => admin_subtitle.set(Some(value)),
                                        Err(e) => notice.set(format!("Não foi possível guardar o rascunho: {e}")),
                                    }
                                } }, "Gerar legenda: {item.name}" }
                            }
                            button { disabled: sending() || move_draft().is_some() || trash_selection().is_some(), onclick: { let item = item.clone(); move |_| {
                                let value = MoveDraft { source: item.path.clone(), destination: server_path(), name: item.name.clone() };
                                if let Err(e) = save_move_draft(&value) { notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                move_draft.set(Some(value));
                            } }, "Organizar {item.name}" }
                            button { disabled: sending() || trash_selection().is_some() || move_draft().is_some(), onclick: { let item = item.clone(); move |_| trash_selection.set(Some(vec![item.clone()])) }, "Lixeira: {item.name}" }
                        }
                        }
                    }
                } else {
                    div { class: "page-heading", h2 { "Biblioteca" }
                        button { class: "icon-button", aria_label: "Atualizar biblioteca", title: "Atualizar biblioteca", onclick: move |_| refresh += 1,
                            span { aria_hidden: "true", RefreshCw { size: 18 } }
                        }
                    }
                    button { aria_expanded: "{show_download_queue}", onclick: move |_| { show_download_queue.toggle(); download_queue_limit.set(30); }, if show_download_queue() { "Fechar downloads pendentes" } else { "Downloads pendentes" } }
                    if show_download_queue() {
                        section { aria_label: "Downloads pendentes", h3 { "Downloads pendentes" }
                            if registry().is_err() { p { "Não foi possível verificar os downloads." } }
                            else if library().is_none() { p { "Não há catálogo local para verificar os downloads." } }
                            else if pending_downloads.is_empty() { p { "Nenhum download pendente no catálogo disponível." } }
                            for item in pending_downloads.iter().take(download_queue_limit()).cloned() {
                                div { class: "media-row",
                                    span { class: "entry", "{item.title}" if server_names.len() > 1 { if let Some(name) = server_names.get(&item.server_id) { small { class: "media-status", "{name}" } } } }
                                    if let Some(transfer) = downloading().get(&transfer_key(&item)).cloned() {
                                        if !download_sync::wanted(&registry(), &item) { span { "Cancelamento solicitado" } }
                                        else if let Some(total) = transfer.total.filter(|total| *total > 0) {
                                            progress { max: "100", value: "{((transfer.received as u128 * 100) / total as u128).min(100)}", aria_label: "Download de {item.title}" }
                                            span { "{((transfer.received as u128 * 100) / total as u128).min(100)}%" }
                                        } else { span { "{transfer.received} bytes recebidos" } }
                                    } else if item.missing_from_server { span { "Não consta no catálogo confirmado" } }
                                    else if item.processing_state.as_deref() == Some("failed") { span { "Preparo falhou" } }
                                    else if item.processing_state.as_deref() == Some("processing") { span { "Em preparo" } }
                                    else if item.processing_state.as_deref().is_some_and(|state| state != "ready") { span { "Aguardando preparo" } }
                                    else { span { "Aguardando download" } }
                                    if !downloading().contains_key(&transfer_key(&item)) && download_sync::wanted(&registry(), &item) {
                                        if download_sync::is_priority(&registry(), &item) { span { "Prioridade solicitada" } }
                                        else { button { aria_label: action_label("Priorizar download de", &item.title, &item.server_id, &server_names), onclick: { let item = item.clone(); let wakeup = download_wakeup.clone(); move |_| {
                                            client_notice.set(match download_sync::prioritize(registry, &item) { Ok(()) => { wakeup.notify_one(); "Prioridade solicitada; os downloads ativos continuarão.".into() }, Err(e) => e });
                                        } }, "Priorizar" } }
                                    }
                                    button { disabled: !download_sync::wanted(&registry(), &item), aria_label: action_label("Cancelar download de", &item.title, &item.server_id, &server_names), onclick: { let item = item.clone(); let wakeup = download_wakeup.clone(); move |_| {
                                        client_notice.set(match download_sync::change(registry, &item, false) { Ok(()) => { wakeup.notify_one(); "Cancelamento solicitado.".into() }, Err(e) => e });
                                    } }, "Cancelar" }
                                }
                            }
                            if pending_downloads.len() > download_queue_limit() { button { onclick: move |_| download_queue_limit += 30, "Mostrar mais" } }
                        }
                    }
                    details { class: "server-settings",
                        summary { "Servidores adicionais" }
                        p { "Informe um endereço HTTP ou HTTPS por linha. O servidor local da POC é incluído automaticamente." }
                        label { "Endereços dos servidores"
                            textarea { rows: "3", value: "{server_addresses}", oninput: move |event| {
                                let value = event.value(); server_addresses.set(value.clone());
                                addresses_notice.set(match data_dir().ok_or("Pasta de dados indisponível".to_owned()).and_then(|dir| write_private(&dir.join("media-servers-draft"), value.as_bytes())) {
                                    Ok(()) => String::new(), Err(e) => format!("Não foi possível guardar o rascunho: {e}"),
                                });
                            } }
                        }
                        if !addresses_notice().is_empty() { p { role: "status", "{addresses_notice}" } }
                        div { class: "filters",
                            button { onclick: move |_| {
                                let value = server_addresses();
                                let saved = parse_media_servers(&value).and_then(|servers| {
                                    let text = servers.join("\n");
                                    data_dir().ok_or("Pasta de dados indisponível".to_owned()).and_then(|dir| write_private(&dir.join("media-servers"), text.as_bytes()))?;
                                    Ok(text)
                                });
                                match saved {
                                    Ok(text) => { server_addresses.set(text); refresh += 1; addresses_notice.set(match remove_server_draft() { Ok(()) => "Endereços salvos. Atualizando bibliotecas.".into(), Err(e) => format!("Endereços salvos, mas não foi possível remover o rascunho: {e}") }); }
                                    Err(e) => addresses_notice.set(e),
                                }
                            }, "Salvar endereços" }
                            button { onclick: move |_| { match remove_server_draft() {
                                Ok(()) => { server_addresses.set(read_server_addresses("media-servers").unwrap_or_default()); addresses_notice.set("Edição descartada.".into()); }
                                Err(e) => addresses_notice.set(format!("Não foi possível descartar o rascunho: {e}")),
                            } }, "Descartar edição" }
                        }
                    }
                    if !error().is_empty() { p { class: "error", "{error}" } }
                    if !client_notice().is_empty() { p { "{client_notice}" } }
                    if let Some(item) = document_to_open() {
                        p { "Aguardando download para abrir {item.title}." }
                        button { onclick: move |_| document_to_open.set(None), "Cancelar abertura" }
                    }
                    if let Err(e) = registry() { p { class: "error", "Não foi possível carregar o registro de downloads: {e}" } }
                    else if download_sync::has_pending(&registry()) { p { "Alterações de downloads aguardam sincronização." } }
                    input { r#type: "search", placeholder: "Buscar na biblioteca", value: "{search}", oninput: move |event| { search.set(event.value()); visible_items.set(30); } }
                    div { class: "filters", for choice in ["Todos", "Vídeos", "Áudios", "Músicas", "Podcasts", "Downloads"] { button { class: if filter() == choice { "active" } else { "" }, onclick: move |_| { filter.set(choice); visible_items.set(30); }, "{choice}" } } }
                    if !path().is_empty() { div { class: "breadcrumbs",
                        button { onclick: move |_| { folder.set(None); path.write().clear(); visible_items.set(30); }, "Biblioteca" }
                        for (index, (id, name)) in path().into_iter().enumerate() { button { onclick: move |_| { folder.set(Some(id.clone())); path.write().truncate(index + 1); visible_items.set(30); }, "{name}" } }
                    } }
                    if folder().is_none() && query.is_empty() && (filter() == "Todos" || filter() == "Vídeos") && !continuing().is_empty() {
                        section { aria_label: "Continuar assistindo", h3 { "Continuar assistindo" }
                            for (item, fraction) in continuing() {
                                button { aria_label: action_label("Continuar assistindo", &item.title, &item.server_id, &server_names), onclick: move |_| {
                                    if start_playback(item.clone(), player, player_epoch, active_player_epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local) { queue_origin.set(Some(local_media(&item).unwrap_or(&item).clone())); queued_extras.write().clear(); queue_excluded.write().clear(); shuffle_enabled.set(false); shuffle_order.write().clear(); }
                                }, "{item.title} · {(fraction * 100.0).round()}%" if server_names.len() > 1 { if let Some(name) = server_names.get(&item.server_id) { " · {name}" } } }
                            }
                        }
                    }
                    if let Some((item, source)) = player() {
                        div { class: "player", h3 { "{item.title}" }
                            if server_names.len() > 1 { if let Some(name) = server_names.get(&item.server_id) { p { "Servidor: {name}" } } }
                            if queue.len() > 1 {
                                div { class: "playback-controls",
                                    button { disabled: previous_item.is_none(), onclick: { let previous = previous_item.clone(); move |_| { if let Some(item) = previous.clone() { start_playback(item, player, player_epoch, active_player_epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local); } } }, "Anterior" }
                                    span { "{queue_index.map_or(0, |index| index + 1)} de {queue.len()}" }
                                    button { disabled: next_item.is_none(), onclick: { let next = next_item.clone(); move |_| { if let Some(item) = next.clone() { start_playback(item, player, player_epoch, active_player_epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local); } } }, "Próxima" }
                                }
                            }
                            button { disabled: remote_playback(), onclick: { let item = item.clone(); move |_| { let item = item.clone(); player_epoch += 1; let epoch = player_epoch(); spawn(async move { save_position(item, syncing, client_notice, progress_version, remote_playback, stale_local).await; if player_epoch() == epoch && !remote_playback() { player.set(None); queue_origin.set(None); queued_extras.write().clear(); queue_excluded.write().clear(); shuffle_enabled.set(false); shuffle_order.write().clear(); } }); } }, "Fechar reprodução" }
                            label { "Velocidade"
                                select { value: "{playback_speed}", onchange: { let id = item.id.clone(); move |event| { let id = id.clone(); let epoch = active_player_epoch();
                                    if let Ok(rate) = event.value().parse::<f64>() { if [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0].contains(&rate) { spawn(async move {
                                        let applied = apply_playback_speed(&id, rate).await;
                                        if active_player_epoch() == epoch { if applied { playback_speed.set(rate); } else { client_notice.set("Não foi possível alterar a velocidade desta mídia.".into()); } }
                                    }); } }
                                } }, for rate in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0] { option { value: "{rate}", "{rate}×" } } }
                            }
                            button { disabled: remote_playback(), onclick: { let id = item.id.clone(); move |_| { let id = id.clone(); let epoch = active_player_epoch(); track_choice += 1; spawn(async move {
                                match playback_tracks(&id).await {
                                    Ok(value) if active_player_epoch() == epoch => tracks.set(Some((epoch, id, value))),
                                    Err(e) if active_player_epoch() == epoch => client_notice.set(format!("Não foi possível consultar as faixas: {e}")),
                                    _ => (),
                                }
                            }); } }, "Atualizar faixas de áudio e legenda" }
                            if remote_playback() { p { "A seleção de faixas controla apenas a reprodução local." } }
                            if let Some((_, _, available)) = tracks().filter(|(epoch, id, _)| *epoch == active_player_epoch() && id == &item.id) {
                                if available.audio.len() > 1 {
                                    label { "Áudio"
                                        select { disabled: remote_playback(), value: "{available.audio.iter().position(|track| track.selected).map(|index| index.to_string()).unwrap_or_default()}", onchange: { let id = item.id.clone(); move |event| { let id = id.clone(); let index = event.value().parse::<i32>().unwrap_or(-1); let epoch = active_player_epoch(); track_choice += 1; spawn(async move {
                                            if select_playback_track(&id, "audio", index).await && active_player_epoch() == epoch {
                                                let language = tracks().and_then(|(e, _, data)| (e == epoch).then(|| data.audio.get(index as usize).map(|t| t.language.clone())).flatten()).filter(|s| !s.is_empty() && s != "und");
                                                let mut preferences = track_preferences(); preferences.audio = language;
                                                if let Err(e) = save_track_preferences(&preferences) { client_notice.set(format!("Áudio selecionado, mas não foi possível guardar a preferência: {e}")); }
                                                track_preferences.set(preferences);
                                            } else if active_player_epoch() == epoch { client_notice.set("Não foi possível selecionar o áudio.".into()); }
                                            if let Ok(value) = playback_tracks(&id).await { if active_player_epoch() == epoch { tracks.set(Some((epoch, id, value))); } }
                                        }); } },
                                            for (index, track) in available.audio.iter().enumerate() { option { value: "{index}", "{track.label} · {index + 1}" } }
                                        }
                                    }
                                }
                                if !available.subtitles.is_empty() {
                                    label { "Legendas"
                                        select { disabled: remote_playback(), value: available.subtitles.iter().position(|track| track.selected).map(|index| index.to_string()).unwrap_or_else(|| "-2".into()), onchange: { let id = item.id.clone(); move |event| { let id = id.clone(); let index = event.value().parse::<i32>().unwrap_or(-1); let epoch = active_player_epoch(); track_choice += 1; spawn(async move {
                                            if select_playback_track(&id, "subtitles", index).await && active_player_epoch() == epoch {
                                                let language = if index < 0 { Some(String::new()) } else { tracks().and_then(|(e, _, data)| (e == epoch).then(|| data.subtitles.get(index as usize).map(|t| t.language.clone())).flatten()).filter(|s| !s.is_empty()) };
                                                let mut preferences = track_preferences(); preferences.subtitles = language;
                                                if let Err(e) = save_track_preferences(&preferences) { client_notice.set(format!("Legenda selecionada, mas não foi possível guardar a preferência: {e}")); }
                                                track_preferences.set(preferences);
                                            } else if active_player_epoch() == epoch { client_notice.set("Não foi possível selecionar a legenda.".into()); }
                                            if let Ok(value) = playback_tracks(&id).await { if active_player_epoch() == epoch { tracks.set(Some((epoch, id, value))); } }
                                        }); } },
                                            option { value: "-2", disabled: true, "Seleção automática ou não confirmada" }
                                            option { value: "-1", "Desativar legendas" }
                                            for (index, track) in available.subtitles.iter().enumerate() { option { value: "{index}", "{track.label} · {index + 1}" } }
                                        }
                                    }
                                }
                                if available.audio.len() <= 1 && available.subtitles.is_empty() { p { "Nenhuma faixa alternativa informada pelo reprodutor." } }
                            }
                            if !queue.is_empty() {
                                details { summary { "Fila de reprodução ({queue.len()})" }
                                    if playback_kind.as_deref() == Some("music") {
                                        button { aria_pressed: "{shuffle_enabled}", onclick: { let queue = queue.clone(); move |_| {
                                            if shuffle_enabled() { shuffle_enabled.set(false); }
                                            else {
                                                let mut order = queue.iter().map(|item| (item.server_id.clone(), item.id.clone())).collect::<Vec<_>>();
                                                if let Some(index) = queue_index { order[index + 1..].sort_by_cached_key(|_| uuid::Uuid::new_v4()); }
                                                shuffle_order.set(order); shuffle_enabled.set(true);
                                            }
                                        } }, if shuffle_enabled() { "Desativar ordem aleatória" } else { "Ativar ordem aleatória" } }
                                    }
                                    for (index, queued) in queue.iter().enumerate() {
                                        div { class: "queue-item", button { class: "entry", aria_label: action_label("Reproduzir da fila", &queued.title, &queued.server_id, &server_names), onclick: { let queued = queued.clone(); move |_| { start_playback(queued.clone(), player, player_epoch, active_player_epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local); } }, "{queued.title}" }
                                            button { class: "icon-button", title: "Mover para cima", disabled: index == 0, aria_label: action_label("Mover para cima na fila", &queued.title, &queued.server_id, &server_names), onclick: { let key = (queued.server_id.clone(), queued.id.clone()); move |_| {
                                                let mut order = playback_queue.read().iter().map(|entry| (entry.server_id.clone(), entry.id.clone())).collect::<Vec<_>>();
                                                if let Some(position) = order.iter().position(|entry| entry == &key).and_then(|i| i.checked_sub(1)) { order.swap(position, position + 1); shuffle_order.set(order); }
                                            } }, span { aria_hidden: "true", ArrowUp { size: 18 } } }
                                            button { class: "icon-button", title: "Mover para baixo", disabled: index + 1 == queue.len(), aria_label: action_label("Mover para baixo na fila", &queued.title, &queued.server_id, &server_names), onclick: { let key = (queued.server_id.clone(), queued.id.clone()); move |_| {
                                                let mut order = playback_queue.read().iter().map(|entry| (entry.server_id.clone(), entry.id.clone())).collect::<Vec<_>>();
                                                if let Some(position) = order.iter().position(|entry| entry == &key).filter(|i| i + 1 < order.len()) { order.swap(position, position + 1); shuffle_order.set(order); }
                                            } }, span { aria_hidden: "true", ArrowDown { size: 18 } } }
                                            if queued.id == item.id && queued.server_id == item.server_id { span { "Em reprodução" } }
                                            else {
                                                button { aria_label: action_label("Remover da fila", &queued.title, &queued.server_id, &server_names), onclick: { let key = (queued.server_id.clone(), queued.id.clone()); move |_| { queued_extras.write().retain(|entry| entry != &key); queue_excluded.write().entry(key.0.clone()).or_default().insert(key.1.clone()); } }, "Remover" }
                                            }
                                        }
                                    }
                                }
                            }
                            if let Some(updated) = data.media.iter().find(|updated| updated.id == item.id && updated.server_id == item.server_id && updated.revision != item.revision) {
                                if updated.local_copy.is_some() && local_media(updated).is_some_and(|local| local.revision != updated.revision) {
                                    p { "Há uma nova versão; a cópia anterior continua disponível." }
                                } else if updated.processing_state.as_deref().is_some_and(|state| state != "ready") {
                                    p { "Nova versão em preparo no servidor." }
                                } else {
                                    button { onclick: { let updated = updated.clone(); move |_| { start_playback(updated.clone(), player, player_epoch, active_player_epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local); } }, "Abrir versão atualizada" }
                                }
                            }
                            if item.content_type.starts_with("audio/") { audio { id: "bjorn-player", "data-media-id": "{item.id}", controls: true, autoplay: stale_local().as_deref() != Some(&item.id), src: "{source}",
                                onloadedmetadata: { let item = item.clone(); move |_| { let item = item.clone(); let speed = playback_speed(); let epoch = active_player_epoch(); let choice = track_choice(); spawn(async move { if !apply_playback_speed(&item.id, speed).await && active_player_epoch() == epoch { client_notice.set("Não foi possível aplicar a velocidade de reprodução.".into()); } spawn(restore_playback_tracks(item.id.clone(), epoch, choice, active_player_epoch, remote_playback, track_choice, track_preferences, tracks)); let seconds = resume(&item).await; if seconds > 0.0 { let _ = document::eval(&format!("const p = document.getElementById('bjorn-player'); if (p && p.dataset.mediaId === '{}' && p.currentTime < 2 && (!Number.isFinite(p.duration) || {seconds} < p.duration - 1)) p.currentTime = {seconds};", item.id)).await; } }); } },
                                ontimeupdate: { let item = item.clone(); move |_| { if !remote_playback() && last_position().elapsed().as_secs() >= 5 { last_position.set(std::time::Instant::now()); let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice, progress_version, remote_playback, stale_local).await; }); } } },
                                onerror: move |_| client_notice.set("Não foi possível reproduzir esta mídia. Verifique o formato e a conexão.".into()),
                                onplaying: { let id = item.id.clone(); move |_| { if remote_playback() { spawn(async move { let _ = document::eval("const p = document.getElementById('bjorn-player'); if (p) p.pause();").await; }); } else { if stale_local().as_deref() == Some(&id) { stale_local.set(None); } if client_notice() == "Não foi possível reproduzir esta mídia. Verifique o formato e a conexão." { client_notice.set(String::new()); } } } },
                                onpause: { let item = item.clone(); move |_| { if !remote_playback() { let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice, progress_version, remote_playback, stale_local).await; }); } } },
                                onended: { let item = item.clone(); let next = next_item.clone(); let epoch = active_player_epoch(); move |_| finish_playback(item.clone(), next.clone(), player, player_epoch, active_player_epoch, epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local) }
                            } }
                            else { div { class: "video-stage", video { id: "bjorn-player", "data-media-id": "{item.id}", controls: true, autoplay: stale_local().as_deref() != Some(&item.id), src: "{source}",
                                onloadedmetadata: { let item = item.clone(); move |_| { let item = item.clone(); let speed = playback_speed(); let epoch = active_player_epoch(); let choice = track_choice(); spawn(async move { let _ = document::eval("const p = document.getElementById('bjorn-player'); if (p && !p.dataset.shown) { p.dataset.shown = '1'; p.scrollIntoView({block: 'center'}); }").await; if !apply_playback_speed(&item.id, speed).await && active_player_epoch() == epoch { client_notice.set("Não foi possível aplicar a velocidade de reprodução.".into()); } spawn(restore_playback_tracks(item.id.clone(), epoch, choice, active_player_epoch, remote_playback, track_choice, track_preferences, tracks)); let seconds = resume(&item).await; if seconds > 0.0 { let _ = document::eval(&format!("const p = document.getElementById('bjorn-player'); if (p && p.dataset.mediaId === '{}' && p.currentTime < 2 && (!Number.isFinite(p.duration) || {seconds} < p.duration - 1)) p.currentTime = {seconds};", item.id)).await; } }); } },
                                ontimeupdate: { let item = item.clone(); move |_| { if !remote_playback() && last_position().elapsed().as_secs() >= 5 { last_position.set(std::time::Instant::now()); let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice, progress_version, remote_playback, stale_local).await; }); } } },
                                onerror: move |_| client_notice.set("Não foi possível reproduzir esta mídia. Verifique o formato e a conexão.".into()),
                                onplaying: { let id = item.id.clone(); move |_| { if remote_playback() { spawn(async move { let _ = document::eval("const p = document.getElementById('bjorn-player'); if (p) p.pause();").await; }); } else { if stale_local().as_deref() == Some(&id) { stale_local.set(None); } if client_notice() == "Não foi possível reproduzir esta mídia. Verifique o formato e a conexão." { client_notice.set(String::new()); } } } },
                                onpause: { let item = item.clone(); move |_| { if !remote_playback() { let item = item.clone(); spawn(async move { save_position(item, syncing, client_notice, progress_version, remote_playback, stale_local).await; }); } } },
                                onended: { let item = item.clone(); let next = next_item.clone(); let epoch = active_player_epoch(); move |_| finish_playback(item.clone(), next.clone(), player, player_epoch, active_player_epoch, epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local) }
                            }
                            if let Some(track) = visual_track().filter(|track| track.media_id == item.id && track.language == visual_language()) {
                                if let Some(html) = visual_html() {
                                    iframe { key: "{track.media_id}-{track.language}-{track.revision}", id: "visual-overlay", class: "visual-overlay", title: "Tradução de texto na imagem", srcdoc: "{html}",
                                        onload: move |_| { let track = track.clone(); spawn(async move {
                                            let eval = document::eval(r#"const payload = await dioxus.recv(); const frame = document.getElementById('visual-overlay'); const video = document.getElementById('bjorn-player'); if (!frame || !video || video.dataset.mediaId !== payload.id || typeof frame.contentWindow.setTrack !== 'function') return false; const target = frame.contentWindow; target.setTrack(payload.track); const draw = () => { if (frame.isConnected && video.isConnected) target.render(video.currentTime, 64); }; video.addEventListener('timeupdate', draw); video.addEventListener('seeked', draw); video.addEventListener('loadedmetadata', draw); draw(); return true;"#);
                                            let sent = eval.send(serde_json::json!({"id": track.media_id, "track": track.data}));
                                            if sent.is_err() || !matches!(eval.await, Ok(serde_json::Value::Bool(true))) { visual_error.set("Não foi possível exibir a tradução visual.".into()); }
                                        }); }
                                    }
                                } else { p { class: "error", "Não foi possível carregar a apresentação da tradução visual." } }
                            }
                            } }
                            if item.content_type.starts_with("video/") {
                                if !item.visual_languages.is_empty() {
                                    label { "Texto na imagem"
                                        select { value: "{visual_language}", onchange: move |event| visual_language.set(event.value()),
                                            option { value: "", "Desativado" }
                                            for language in item.visual_languages.iter().filter(|language| visual_path(&item, language).is_some()) {
                                                option { value: "{language}", "{language}" }
                                            }
                                        }
                                    }
                                    if !visual_error().is_empty() { p { class: "error", "{visual_error}" } }
                                }
                                details {
                                    summary { "Gerar legendas" }
                                    p { "A geração usa a configuração atual do servidor da mídia." }
                                    if let Err(e) = subtitle_drafts() { p { class: "error", "Não foi possível carregar os rascunhos: {e}" } }
                                    if legacy_subtitle_draft().is_some() {
                                        p { "Há um rascunho antigo sem vídeo identificado. Escolha se deseja usá-lo neste vídeo." }
                                        button { disabled: !subtitle_drafts().as_ref().is_ok_and(|drafts| !drafts.contains_key(&subtitle_key)), onclick: { let key = subtitle_key.clone(); move |_| {
                                            if let Some(value) = legacy_subtitle_draft() {
                                                match change_subtitle_draft(subtitle_drafts, &key, Some(value)) {
                                                    Ok(()) => match remove_legacy_subtitle_draft() {
                                                        Ok(()) => legacy_subtitle_draft.set(None),
                                                        Err(e) => client_notice.set(format!("Rascunho copiado, mas não foi possível remover o antigo: {e}")),
                                                    },
                                                    Err(e) => client_notice.set(format!("Não foi possível guardar o rascunho: {e}")),
                                                }
                                            }
                                        } }, "Usar rascunho antigo neste vídeo" }
                                        button { onclick: move |_| match remove_legacy_subtitle_draft() {
                                            Ok(()) => legacy_subtitle_draft.set(None),
                                            Err(e) => client_notice.set(format!("Não foi possível descartar o rascunho: {e}")),
                                        }, "Descartar rascunho antigo" }
                                    }
                                    label { "Idioma de destino"
                                        input { disabled: subtitle_drafts().is_err(), value: "{subtitle_draft.target}", placeholder: "Ex.: pt ou espanhol", oninput: { let key = subtitle_key.clone(); move |event| {
                                            let mut value = subtitle_drafts().ok().and_then(|drafts| drafts.get(&key).cloned()).unwrap_or_default(); value.target = event.value();
                                            if let Err(e) = change_subtitle_draft(subtitle_drafts, &key, Some(value)) { client_notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                        } } }
                                    }
                                    label { "Idioma do áudio"
                                        select { disabled: subtitle_drafts().is_err(), value: "{subtitle_draft.source}", onchange: { let key = subtitle_key.clone(); move |event| {
                                            let mut value = subtitle_drafts().ok().and_then(|drafts| drafts.get(&key).cloned()).unwrap_or_default(); value.source = event.value();
                                            if let Err(e) = change_subtitle_draft(subtitle_drafts, &key, Some(value)) { client_notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                        } },
                                            option { value: "auto", "Detectar automaticamente" }
                                            option { value: "en", "Inglês" } option { value: "pt", "Português" }
                                            option { value: "fr", "Francês" } option { value: "de", "Alemão" }
                                            option { value: "es", "Espanhol" } option { value: "ja", "Japonês" }
                                            option { value: "zh", "Chinês" } option { value: "ko", "Coreano" } option { value: "th", "Tailandês" }
                                        }
                                    }
                                    label { "Conteúdo"
                                        select { disabled: subtitle_drafts().is_err(), value: "{subtitle_draft.mode}", onchange: { let key = subtitle_key.clone(); move |event| {
                                            let mut value = subtitle_drafts().ok().and_then(|drafts| drafts.get(&key).cloned()).unwrap_or_default(); value.mode = event.value();
                                            if let Err(e) = change_subtitle_draft(subtitle_drafts, &key, Some(value)) { client_notice.set(format!("Não foi possível guardar o rascunho: {e}")); }
                                        } },
                                            option { value: "dialogue", "Diálogo" }
                                            option { value: "both", "Diálogo e texto na imagem" }
                                            option { value: "visual", "Texto na imagem" }
                                        }
                                    }
                                    if subtitle_drafts().as_ref().is_ok_and(|drafts| drafts.contains_key(&subtitle_key)) {
                                        button { disabled: subtitle_sending(), onclick: { let key = subtitle_key.clone(); move |_| {
                                            if let Err(e) = change_subtitle_draft(subtitle_drafts, &key, None) { client_notice.set(format!("Não foi possível descartar o rascunho: {e}")); }
                                        } }, "Descartar rascunho deste vídeo" }
                                    }
                                    if let Some((_, job)) = subtitle_status().filter(|(key, _)| key == &subtitle_key) {
                                        p { "Estado: {queue_state(&job.state)}" }
                                        if !job.error.is_empty() { p { class: "error", "{job.error}" } }
                                    } else if let Some((_, error)) = subtitle_error().filter(|(key, _)| key == &subtitle_key) { p { class: "error", "{error}" } }
                                    else { p { "Verificando estado das legendas…" } }
                                    if let Some((_, message)) = subtitle_message().filter(|(key, _)| key == &subtitle_key) { p { "{message}" } }
                                    button { disabled: subtitle_sending() || subtitle_drafts().is_err() || progress_path(&item).is_none() || subtitle_draft.target.trim().chars().count() < 2 || subtitle_draft.target.trim().chars().count() > 80 || !subtitle_status().is_some_and(|(key, job)| key == subtitle_key && !["queued", "processing"].contains(&job.state.as_str())),
                                        onclick: { let id = item.id.clone(); let owner = item.server_id.clone(); let key = subtitle_key.clone(); move |_| { let id = id.clone(); let owner = owner.clone(); let key = key.clone(); let original = subtitle_drafts().ok().and_then(|drafts| drafts.get(&key).cloned()).unwrap_or_default(); let mut value = original.clone(); value.target = value.target.trim().to_owned(); subtitle_sending.set(true); subtitle_epoch += 1; subtitle_message.set(None);
                                            spawn(async move {
                                                let result = match media_base_for(&owner) { Ok(base) => reqwest::Client::new().post(format!("{base}/api/media/{id}/subtitles")).json(&value).timeout(std::time::Duration::from_secs(30)).send().await.map_err(|e| e.to_string()), Err(e) => Err(e) };
                                                match result {
                                                    Ok(response) if response.status() == reqwest::StatusCode::ACCEPTED => {
                                                        subtitle_message.set(Some((key.clone(), "Solicitação enviada ao servidor.".into())));
                                                        subtitle_status.set(Some((key.clone(), SubtitleStatus { state: "queued".into(), error: String::new() })));
                                                        if subtitle_drafts().as_ref().is_ok_and(|drafts| drafts.get(&key) == Some(&original)) {
                                                            if let Err(e) = change_subtitle_draft(subtitle_drafts, &key, None) { client_notice.set(format!("Solicitação enviada, mas não foi possível limpar o rascunho: {e}")); }
                                                        }
                                                    }
                                                    Ok(response) => { let code = response.status(); let detail = response.json::<serde_json::Value>().await.ok().and_then(|v| v.get("detail").and_then(|v| v.as_str()).map(str::to_owned)); subtitle_message.set(Some((key, detail.unwrap_or_else(|| format!("Servidor recusou o pedido: {code}"))))); }
                                                    Err(e) => subtitle_message.set(Some((key, format!("Não foi possível confirmar a solicitação: {e}")))),
                                                }
                                                subtitle_sending.set(false);
                                            });
                                        } }, "Solicitar geração" }
                                }
                            }
                        }
                    }
                    section { aria_label: "Itens da biblioteca",
                        if total_items == 0 {
                            if library().is_none() {
                                if error().is_empty() { p { "Carregando biblioteca…" } }
                                else { p { "Nenhuma biblioteca salva neste dispositivo." } }
                            } else if !query.is_empty() { p { "Nenhum resultado para esta busca." } }
                            else if selected_filter == "Downloads" { p { "Nenhum download neste dispositivo." } }
                            else { p { "Nenhum item nesta pasta." } }
                        }
                        for (item, ancestry) in folders.into_iter().take(folder_limit) {
                            div { key: "{item.id}", class: "media-row",
                                button { class: "entry", onclick: { let item = item.clone(); move |_| { folder.set(Some(item.id.clone())); path.set(ancestry.clone()); search.set(String::new()); visible_items.set(30); } }, span { aria_hidden: "true", FolderIcon { size: 18 } } span { class: "entry-title", "{item.name}" } if server_names.len() > 1 { if let Some(name) = server_names.get(&item.server_id) { small { class: "media-status", "{name}" } } } }
                                button { class: "icon-button", aria_label: action_label("Baixar", &format!("{} e subpastas", item.name), &item.server_id, &server_names), title: "Baixar pasta", onclick: { let id = item.id.clone(); let wakeup = download_wakeup.clone(); move |_| {
                                    let data = library().unwrap_or_default();
                                    let items = folder_media(&data, &id);
                                    client_notice.set(if items.is_empty() { "Nenhuma mídia nesta pasta ou nas subpastas.".into() } else { match download_sync::change_many(registry, &items, true) { Ok(()) => { wakeup.notify_one(); format!("{} itens adicionados aos downloads.", items.len()) }, Err(e) => e } });
                                } }, span { aria_hidden: "true", Download { size: 18 } } }
                                if folder_download_removal().as_deref() == Some(item.id.as_str()) {
                                    div { role: "alert",
                                        p { "Remover os downloads de {item.name} e suas subpastas deste dispositivo?" }
                                        button { onclick: { let id = item.id.clone(); move |_| {
                                            let items: Vec<_> = folder_media(&library().unwrap_or_default(), &id).into_iter().filter(|entry| download_sync::wanted(&registry(), entry) || local_media(entry).is_some()).collect();
                                            match download_sync::change_many(registry, &items, false) {
                                                Ok(()) => {
                                                    let errors: Vec<_> = items.iter().filter_map(|entry| remove_download_files(entry).err()).collect();
                                                    downloads_version += 1;
                                                    if items.iter().any(|entry| entry.missing_from_server) { refresh += 1; }
                                                    client_notice.set(if errors.is_empty() { format!("Downloads de {} itens removidos ou cancelados.", items.len()) } else { format!("Não foi possível remover todos os arquivos locais: {}", errors.join("; ")) });
                                                    folder_download_removal.set(None);
                                                }
                                                Err(e) => client_notice.set(e),
                                            }
                                        } }, "Confirmar remoção" }
                                        button { onclick: move |_| folder_download_removal.set(None), "Cancelar" }
                                    }
                                } else {
                                    button { class: "icon-button", aria_label: action_label("Remover downloads de", &format!("{} e subpastas", item.name), &item.server_id, &server_names), title: "Remover downloads da pasta", onclick: { let id = item.id.clone(); move |_| folder_download_removal.set(Some(id.clone())) }, span { aria_hidden: "true", Trash { size: 18 } } }
                                }
                            }
                        }
                        for item in media.into_iter().take(media_limit).cloned() {
                            div { key: "{item.id}", class: "media-row",
                                button { class: "entry", disabled: item.processing_state.as_deref().is_some_and(|state| state != "ready") && local_media(&item).is_none(), onclick: { let item = item.clone(); let download_wakeup = download_wakeup.clone(); move |_| {
                                    document_to_open.set(None);
                                    let content_type = local_media(&item).unwrap_or(&item).content_type.clone();
                                    if content_type.starts_with("video/") || content_type.starts_with("audio/") { if start_playback(item.clone(), player, player_epoch, active_player_epoch, visual_language, syncing, client_notice, progress_version, remote_playback, stale_local) { queue_origin.set(Some(local_media(&item).unwrap_or(&item).clone())); queued_extras.write().clear(); queue_excluded.write().clear(); shuffle_enabled.set(false); shuffle_order.write().clear(); } }
                                    else {
                                        if local_media(&item).is_some() {
                                            spawn(open_document(item.clone(), client_notice));
                                        } else {
                                            match download_sync::change(registry, &item, true) {
                                                Ok(()) => {
                                                    document_to_open.set(Some(item.clone()));
                                                    let priority = download_sync::prioritize(registry, &item);
                                                    download_wakeup.notify_one();
                                                    client_notice.set(match priority {
                                                        Ok(()) => format!("{} será aberto após o download.", item.title),
                                                        Err(e) => format!("Download solicitado, mas não foi possível priorizá-lo: {e}"),
                                                    });
                                                }
                                                Err(e) => client_notice.set(e),
                                            }
                                        }
                                    }
                                } },
                                    Artwork { item: item.clone(), source: thumbnail_url(&item, refresh()) }
                                    span { class: "entry-title", "{item.title}" }
                                    if server_names.len() > 1 { if let Some(name) = server_names.get(&item.server_id) { small { class: "media-status", "{name}" } } }
                                    if item.missing_from_server { small { class: "media-status", "Não constava no último catálogo recebido" } }
                                    else if local_media(&item).is_some_and(|local| local.revision != item.revision) { small { class: "media-status", "Cópia local anterior" } }
                                    if let Some(state) = item.processing_state.as_deref().filter(|state| *state != "ready") {
                                        small { class: "media-status", match state { "pending" => "Aguardando preparo", "processing" => "Em preparo", "failed" => "Falha no preparo", _ => "Estado de preparo não reconhecido" } }
                                    }
                                }
                                if let Some(kind) = playback_kind.as_deref() {
                                    if player().is_some() && (local_media(&item).unwrap_or(&item).content_type.starts_with("audio/") || local_media(&item).unwrap_or(&item).content_type.starts_with("video/")) {
                                        button { class: "icon-button", aria_label: action_label("Adicionar à fila", &item.title, &item.server_id, &server_names), title: "Adicionar à fila",
                                            disabled: item.processing_state.as_deref().is_some_and(|state| state != "ready") && local_media(&item).is_none() || media_kind(local_media(&item).unwrap_or(&item), &playback_folders) != kind || queue.iter().any(|entry| entry.id == item.id && entry.server_id == item.server_id),
                                            onclick: { let key = (item.server_id.clone(), item.id.clone()); move |_| { queued_extras.write().push(key.clone()); client_notice.set("Mídia adicionada à fila.".into()); } }, span { aria_hidden: "true", ListPlus { size: 18 } }
                                        }
                                    }
                                }
                                if let Some((can_up, can_down)) = order_positions.get(item.id.as_str()).copied().filter(|(up, down)| *up || *down) {
                                    for (down, enabled) in [(false, can_up), (true, can_down)] {
                                        button { class: "icon-button", disabled: reordering() || !enabled,
                                            aria_label: action_label(if down { "Mover para baixo" } else { "Mover para cima" }, &item.title, &item.server_id, &server_names),
                                            title: if down { "Mover para baixo" } else { "Mover para cima" },
                                            onclick: { let item = item.clone(); move |_| { let item = item.clone(); let data = library().unwrap_or_default(); reordering.set(true); spawn(async move {
                                                client_notice.set(match reorder_media(&item, &data, down).await { Ok(()) => "Ordem atualizada.".into(), Err(e) => format!("Não foi possível confirmar a ordem: {e}") });
                                                reordering.set(false); refresh += 1;
                                            }); } },
                                            if down { span { aria_hidden: "true", ArrowDown { size: 18 } } } else { span { aria_hidden: "true", ArrowUp { size: 18 } } }
                                        }
                                    }
                                }
                                if let Some(transfer) = downloading().get(&transfer_key(&item)).cloned() {
                                    if let Some(total) = transfer.total.filter(|total| *total > 0) {
                                        div { class: "transfer-progress",
                                            span { "Recebendo {((transfer.received as u128 * 100) / total as u128).min(100)}%" }
                                            progress { max: "100", value: "{((transfer.received as u128 * 100) / total as u128).min(100)}", aria_label: "Download de {item.title}" }
                                        }
                                    } else if item.local_copy.is_some() { span { class: "transfer-progress", "Atualizando legendas…" } }
                                    else { span { class: "transfer-progress", "{transfer.received} bytes recebidos" } }
                                } else if download_sync::wants_full_update(&registry(), &item) {
                                    span { class: "transfer-progress", "Atualização completa na fila" }
                                } else if !item.missing_from_server && download_sync::wanted(&registry(), &item) && local_media(&item).is_none() {
                                    span { class: "transfer-progress", "Na fila" }
                                }
                                if local_media(&item).is_some() {
                                    if download_sync::wants_full_update(&registry(), &item) {
                                        button { disabled: downloading().contains_key(&transfer_key(&item)), onclick: { let item = item.clone(); move |_| {
                                            if !downloading.peek().contains_key(&transfer_key(&item)) {
                                                client_notice.set(match download_sync::set_full_update(registry, &item, false) { Ok(()) => "Atualização cancelada; a cópia anterior foi mantida.".into(), Err(e) => format!("Não foi possível cancelar a atualização: {e}") });
                                            }
                                        } }, "Cancelar atualização" }
                                    } else if !item.missing_from_server && local_media(&item).is_some_and(|local| local.revision != item.revision) {
                                        button { disabled: !downloading().is_empty() || item.processing_state.as_deref().is_some_and(|state| state != "ready"), onclick: { let item = item.clone(); let wakeup = download_wakeup.clone(); move |_| {
                                            let item = item.clone();
                                            match download_sync::set_full_update(registry, &item, true) {
                                                Ok(()) => { client_notice.set("Atualização solicitada; a cópia anterior continua disponível.".into()); wakeup.notify_one(); }
                                                Err(e) => client_notice.set(format!("Não foi possível registrar a atualização: {e}")),
                                            }
                                        } }, "Baixar nova versão completa" }
                                    }
                                    button { class: "icon-button", aria_label: action_label("Remover download de", &item.title, &item.server_id, &server_names), title: "Remover download", onclick: { let item = item.clone(); move |_| {
                                        match download_sync::change(registry, &item, false) {
                                            Ok(()) => match remove_download_files(&item) { Ok(()) => { client_notice.set("Download removido deste dispositivo.".into()); downloads_version += 1; if item.missing_from_server { refresh += 1; } }, Err(e) => client_notice.set(format!("Não foi possível remover todos os arquivos locais: {e}")) },
                                            Err(e) => client_notice.set(e),
                                        }
                                    } }, span { aria_hidden: "true", Trash { size: 18 } } }
                                } else if download_sync::wanted(&registry(), &item) {
                                    button { aria_label: action_label("Cancelar download de", &item.title, &item.server_id, &server_names), onclick: { let item = item.clone(); move |_| {
                                        client_notice.set(match download_sync::change(registry, &item, false) { Ok(()) => "Cancelamento solicitado.".into(), Err(e) => e });
                                    } }, "Cancelar download" }
                                } else {
                                    button { class: "icon-button", aria_label: action_label("Baixar", &item.title, &item.server_id, &server_names), title: "Baixar", disabled: item.processing_state.as_deref().is_some_and(|state| state != "ready"), onclick: { let item = item.clone(); let wakeup = download_wakeup.clone(); move |_| {
                                        match download_sync::change(registry, &item, true) {
                                            Ok(()) => { client_notice.set("Item adicionado à fila de downloads.".into()); wakeup.notify_one(); }
                                            Err(e) => client_notice.set(e),
                                        }
                                    } }, span { aria_hidden: "true", Download { size: 18 } } }
                                }
                            }
                        }
                        if total_items > visible_items() {
                            button { onclick: move |_| visible_items += 30, "Mostrar mais ({total_items} itens no total)" }
                        }
                    }
                }
            }
        }
    }
}
