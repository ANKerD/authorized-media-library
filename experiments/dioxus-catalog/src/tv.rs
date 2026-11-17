use crate::{
    data_dir, flush_progress, media_base_for, write_private, write_progress, Media, Progress,
};
use dioxus::prelude::*;
use serde::{Deserialize, Serialize};
use std::time::Duration;

#[derive(Clone, PartialEq, Deserialize, Serialize)]
struct Device {
    id: String,
    name: String,
}

#[derive(Clone, PartialEq, Deserialize, Serialize)]
pub(crate) struct Session {
    device: Device,
    item: Media,
    base: String,
}

pub(crate) fn load_session() -> Result<Option<Session>, String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("tv-session.json");
    match std::fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes)
            .map(Some)
            .map_err(|e| format!("Registro de TV inválido: {e}")),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("Não foi possível ler a sessão de TV: {e}")),
    }
}

pub(crate) fn session_media(value: &Result<Option<Session>, String>) -> Option<String> {
    value
        .as_ref()
        .ok()
        .and_then(Option::as_ref)
        .map(|session| session.item.id.clone())
}

fn save_session(session: &Session) -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("tv-session.json");
    let bytes = serde_json::to_vec(session).map_err(|e| e.to_string())?;
    write_private(&path, &bytes)
}

fn remove_session() -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("tv-session.json");
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(format!("Não foi possível remover o registro da TV: {e}")),
    }
}

#[derive(Clone, Deserialize)]
struct Status {
    state: String,
    position: Option<f64>,
    duration: Option<f64>,
    #[serde(default)]
    media_id: Option<String>,
}

async fn response<T: serde::de::DeserializeOwned>(
    request: reqwest::RequestBuilder,
) -> Result<T, String> {
    let result = request
        .send()
        .await
        .map_err(|e| format!("Comunicação com o servidor: {e}"))?;
    let status = result.status();
    if !status.is_success() {
        let detail = result
            .json::<serde_json::Value>()
            .await
            .ok()
            .and_then(|body| {
                body.get("detail")
                    .and_then(|value| value.as_str())
                    .map(str::to_owned)
            });
        return Err(detail.unwrap_or_else(|| format!("Servidor respondeu {status}.")));
    }
    result
        .json()
        .await
        .map_err(|e| format!("Resposta inválida do servidor: {e}"))
}

async fn command(session: &Session, action: &str, position: f64) -> Result<(), String> {
    let _: serde_json::Value = response(reqwest::Client::new()
        .post(format!("{}/api/tv", session.base))
        .timeout(Duration::from_secs(if action == "start" { 200 } else { 10 }))
        .json(&serde_json::json!({"device_id":session.device.id,"media_id":session.item.id,"action":action,"position":position}))).await?;
    Ok(())
}

#[component]
pub fn TvControls(
    item: Option<Media>,
    syncing: Signal<bool>,
    notice: Signal<String>,
    mut progress_version: Signal<u64>,
    mut remote_playback: Signal<bool>,
    mut stale_local: Signal<Option<String>>,
    mut session: Signal<Result<Option<Session>, String>>,
) -> Element {
    let mut devices = use_signal(Vec::<Device>::new);
    let mut status = use_signal(|| None::<Status>);
    let mut searching = use_signal(|| false);
    let mut busy = use_signal(|| false);
    let mut message = use_signal(String::new);
    let mut sought = use_signal(String::new);
    let mut seek = use_signal(String::new);

    use_future(move || async move {
        loop {
            if let Some(current) = session().ok().flatten() {
                if !busy() {
                    let result: Result<Status, String> = response(
                        reqwest::Client::new()
                            .get(format!("{}/api/tv/status", current.base))
                            .query(&[("device_id", &current.device.id)])
                            .timeout(Duration::from_secs(5)),
                    )
                    .await;
                    if session().as_ref().ok().and_then(Option::as_ref) == Some(&current) && !busy()
                    {
                        match result {
                            Ok(value) => {
                                if value.media_id.as_deref() == Some(&current.item.id)
                                    && matches!(value.state.as_str(), "PLAYING" | "PAUSED_PLAYBACK")
                                {
                                    if let Some(seconds) =
                                        value.position.filter(|v| v.is_finite() && *v >= 0.0)
                                    {
                                        let progress = Progress {
                                            seconds,
                                            duration: value
                                                .duration
                                                .filter(|v| v.is_finite() && *v > 0.0),
                                            pending: true,
                                        };
                                        match write_progress(&current.item, &progress) {
                                            Ok(()) => {
                                                progress_version += 1;
                                                spawn(flush_progress(
                                                    vec![current.item.clone()],
                                                    syncing,
                                                    notice,
                                                ));
                                            }
                                            Err(e) => message.set(format!(
                                                "Não foi possível guardar o progresso da TV: {e}"
                                            )),
                                        }
                                    }
                                }
                                status.set(Some(value));
                                if message().starts_with("Não foi possível consultar a TV:") {
                                    message.set(String::new());
                                }
                            }
                            Err(e) => {
                                status.set(None);
                                message.set(format!("Não foi possível consultar a TV: {e}"));
                            }
                        }
                    }
                }
            }
            tokio::time::sleep(Duration::from_secs(3)).await;
        }
    });

    rsx! {
        if item.is_some() || !matches!(session(), Ok(None)) || !message().is_empty() {
            details { open: !matches!(session(), Ok(None)) || !message().is_empty(), summary { "Reproduzir em TV de rede" }
                if let Err(problem) = session() {
                    p { "{problem} O estado da TV não foi confirmado." }
                    button { onclick: move |_| match remove_session() {
                        Ok(()) => { session.set(Ok(None)); remote_playback.set(false); message.set("Registro local removido. A parada da TV não foi confirmada.".into()); }
                        Err(e) => message.set(e),
                    }, "Remover registro local da TV" }
                } else if let Some(current) = session().ok().flatten() {
                    p { "TV: {current.device.name} · {current.item.title}" }
                    if let Some(value) = status() {
                        if value.media_id.as_deref() != Some(&current.item.id) { p { "A TV não confirmou que está reproduzindo esta mídia; o progresso não será salvo para ela." } }
                        p { "Estado informado pela TV: " {match value.state.as_str() { "PLAYING" => "reproduzindo", "PAUSED_PLAYBACK" => "pausada", "STOPPED" => "parada", _ => "não reconhecido" }}
                            if let Some(position) = value.position { " · {position:.0} s" }
                            if let Some(duration) = value.duration { " / {duration:.0} s" }
                        }
                    } else { p { "Estado da TV não confirmado." } }
                    div { class: "playback-controls",
                        for (label, action) in [("Reproduzir", "play"), ("Pausar", "pause"), ("Parar TV", "stop")] {
                            button { disabled: busy(), onclick: { let current = current.clone(); move |_| {
                                let current = current.clone(); busy.set(true); message.set(String::new());
                                spawn(async move {
                                    let result = command(&current, action, 0.0).await;
                                    match result {
                                        Ok(()) if action == "stop" => match remove_session() {
                                            Ok(()) => { session.set(Ok(None)); remote_playback.set(false); status.set(None); message.set("Pedido para parar aceito pela TV.".into()); }
                                            Err(e) => message.set(e),
                                        }
                                        Ok(()) => { status.set(None); message.set("Comando aceito; aguardando estado da TV.".into()); }
                                        Err(e) => { status.set(None); message.set(e); }
                                    }
                                    busy.set(false);
                                });
                            } }, "{label}" }
                        }
                    }
                    label { "Posição em segundos"
                        input { r#type: "number", min: "0", step: "1", value: "{seek}", oninput: move |event| seek.set(event.value()) }
                    }
                    button { disabled: busy(), onclick: { let current = current.clone(); move |_| {
                        let Ok(position) = seek().parse::<f64>() else { message.set("Informe a posição em segundos.".into()); return; };
                        if !position.is_finite() || position < 0.0 { message.set("Informe uma posição válida.".into()); return; }
                        let current = current.clone(); busy.set(true); message.set(String::new());
                        spawn(async move { match command(&current, "seek", position).await { Ok(()) => { status.set(None); message.set("Posição solicitada; aguardando estado da TV.".into()); }, Err(e) => message.set(e) } busy.set(false); });
                    } }, "Ir para posição" }
                    button { disabled: busy(), onclick: { let current = current.clone(); move |_| {
                        let current = current.clone(); busy.set(true); status.set(None); message.set("Buscando a mesma TV novamente…".into());
                        spawn(async move {
                            let result = response::<Vec<Device>>(reqwest::Client::new().get(format!("{}/api/tv", current.base)).timeout(Duration::from_secs(15))).await;
                            match result {
                                Ok(found) if found.iter().any(|device| device.id == current.device.id) => message.set("TV encontrada; aguardando estado e identificação da mídia.".into()),
                                Ok(_) => message.set("TV não encontrada nesta busca; o estado da reprodução não foi confirmado.".into()),
                                Err(e) => message.set(format!("Não foi possível buscar a TV: {e}")),
                            }
                            busy.set(false);
                        });
                    } }, "Buscar esta TV novamente" }
                    button { disabled: busy(), onclick: move |_| {
                        match remove_session() {
                            Ok(()) => { session.set(Ok(None)); remote_playback.set(false); status.set(None); message.set("Controle desconectado. A parada da TV não foi confirmada; use o controle da TV se necessário.".into()); }
                            Err(e) => message.set(e),
                        }
                    }, "Desconectar controle da TV" }
                    p { "A sessão é restaurada ao reabrir a POC; o estado depende da resposta da TV." }
                } else if let Some(item) = item.clone() {
                    button { disabled: searching() || busy(), onclick: { let item = item.clone(); move |_| {
                        let item = item.clone(); searching.set(true); message.set(String::new()); devices.write().clear(); sought.set(String::new());
                        spawn(async move {
                            let result = match media_base_for(&item.server_id) {
                                Ok(base) => response::<Vec<Device>>(reqwest::Client::new().get(format!("{base}/api/tv")).timeout(Duration::from_secs(15))).await,
                                Err(e) => Err(e),
                            };
                            match result { Ok(found) => { if found.is_empty() { message.set("Nenhuma TV encontrada nesta busca.".into()); } devices.set(found); sought.set(format!("{}:{}", item.server_id, item.id)); }, Err(e) => message.set(e) }
                            searching.set(false);
                        });
                    } }, if searching() { "Buscando TVs…" } else { "Buscar TVs" } }
                    if sought() == format!("{}:{}", item.server_id, item.id) {
                        for device in devices() {
                            button { disabled: busy(), onclick: { let item = item.clone(); let device = device.clone(); move |_| {
                                let item = item.clone(); let device = device.clone(); busy.set(true); message.set("Solicitando reprodução; aguarde a confirmação da TV.".into());
                                spawn(async move {
                                    let base = match media_base_for(&item.server_id) { Ok(value) => value, Err(e) => { message.set(e); busy.set(false); return; } };
                                    let current = Session { device, item: item.clone(), base };
                                    if let Err(e) = save_session(&current) { message.set(format!("Não foi possível guardar a sessão da TV: {e}")); busy.set(false); return; }
                                    remote_playback.set(true);
                                    stale_local.set(Some(item.id.clone()));
                                    session.set(Ok(Some(current.clone())));
                                    let eval = document::eval("const id = await dioxus.recv(); const p = document.getElementById('bjorn-player'); if (!p || p.dataset.mediaId !== id) return 0; const position = Number.isFinite(p.currentTime) ? p.currentTime : 0; p.pause(); return position;");
                                    let _ = eval.send(item.id.clone());
                                    let position = eval.await.ok().and_then(|v| v.as_f64()).filter(|v| v.is_finite() && *v >= 0.0).unwrap_or(0.0);
                                    match command(&current, "start", position).await {
                                        Ok(()) => {
                                            let pause = document::eval("const id = await dioxus.recv(); const p = document.getElementById('bjorn-player'); if (!p || p.dataset.mediaId !== id) return false; p.pause(); return true;");
                                            let _ = pause.send(item.id);
                                            let matched = matches!(pause.await, Ok(serde_json::Value::Bool(true)));
                                            if !matched {
                                                match command(&current, "stop", 0.0).await {
                                                    Ok(()) => match remove_session() {
                                                        Ok(()) => { session.set(Ok(None)); remote_playback.set(false); message.set("A mídia mudou; foi solicitado parar a TV.".into()); },
                                                        Err(e) => message.set(e),
                                                    },
                                                    Err(e) => { session.set(Ok(Some(current))); message.set(format!("A mídia mudou e não foi possível confirmar a parada da TV: {e}")); }
                                                }
                                            } else { session.set(Ok(Some(current))); status.set(None); message.set("Reprodução confirmada pela TV; aguarde o estado atualizado.".into()); }
                                        }
                                        Err(e) => { session.set(Ok(Some(current))); status.set(None); message.set(format!("A reprodução não foi confirmada: {e}. Verifique a TV ou solicite a parada.")); },
                                    }
                                    busy.set(false);
                                });
                            } }, "{device.name}" }
                        }
                    }
                }
                if !message().is_empty() { p { "{message}" } }
                if item.is_none() && matches!(session(), Ok(None)) && !message().is_empty() {
                    button { onclick: move |_| message.set(String::new()), "Dispensar aviso" }
                }
            }
        }
    }
}
