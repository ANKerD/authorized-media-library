use crate::{data_dir, local_media, media_base_for, write_private, Media};
use dioxus::prelude::*;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Registry {
    device_id: uuid::Uuid,
    owners: BTreeMap<String, BTreeSet<String>>,
    pending: BTreeSet<String>,
    #[serde(default)]
    initialized: BTreeSet<String>,
    #[serde(default)]
    removed: BTreeMap<String, BTreeSet<String>>,
    #[serde(default)]
    priority: Option<(String, String)>,
    #[serde(default)]
    priority_generation: u64,
    #[serde(default)]
    full_updates: BTreeMap<String, BTreeMap<String, String>>,
}

fn registry_gate() -> &'static std::sync::Mutex<()> {
    static GATE: std::sync::OnceLock<std::sync::Mutex<()>> = std::sync::OnceLock::new();
    GATE.get_or_init(Default::default)
}

pub fn commit_transfer(
    item: &Media,
    full_update: bool,
    partial: &std::path::Path,
    target: &std::path::Path,
) -> Result<(), String> {
    let _guard = registry_gate().lock().map_err(|e| e.to_string())?;
    if !transfer_requested(item, full_update)? {
        return Err("Download cancelado.".into());
    }
    std::fs::rename(partial, target).map_err(|e| e.to_string())
}

fn save(value: &Registry) -> Result<(), String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("download-registry.json");
    let bytes = serde_json::to_vec(value).map_err(|e| e.to_string())?;
    {
        let _guard = registry_gate().lock().map_err(|e| e.to_string())?;
        write_private(&path, &bytes)?;
    }
    crate::download_queue::changed();
    Ok(())
}

pub fn load() -> Result<Registry, String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("download-registry.json");
    match std::fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes)
            .map_err(|e| format!("Registro de downloads inválido: {e}")),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let value = Registry {
                device_id: uuid::Uuid::new_v4(),
                owners: BTreeMap::new(),
                pending: BTreeSet::new(),
                initialized: BTreeSet::new(),
                removed: BTreeMap::new(),
                priority: None,
                priority_generation: 0,
                full_updates: BTreeMap::new(),
            };
            save(&value)?;
            Ok(value)
        }
        Err(e) => Err(e.to_string()),
    }
}

pub fn read_existing() -> Result<Registry, String> {
    let path = data_dir()
        .ok_or("Pasta de dados indisponível")?
        .join("download-registry.json");
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
    serde_json::from_slice(&bytes).map_err(|e| e.to_string())
}

pub fn transfer_requested(item: &Media, full_update: bool) -> Result<bool, String> {
    let state = read_existing()?;
    Ok(state
        .owners
        .get(&item.server_id)
        .is_some_and(|ids| ids.contains(&item.id))
        && (!full_update
            || state
                .full_updates
                .get(&item.server_id)
                .is_some_and(|updates| updates.contains_key(&item.id))))
}

pub fn wanted(state: &Result<Registry, String>, item: &Media) -> bool {
    state
        .as_ref()
        .ok()
        .and_then(|v| v.owners.get(&item.server_id))
        .is_some_and(|ids| ids.contains(&item.id))
}

pub fn wants_full_update(state: &Result<Registry, String>, item: &Media) -> bool {
    state
        .as_ref()
        .ok()
        .and_then(|value| value.full_updates.get(&item.server_id))
        .is_some_and(|updates| updates.contains_key(&item.id))
}

pub fn full_update_matches(state: &Result<Registry, String>, item: &Media) -> bool {
    state
        .as_ref()
        .ok()
        .and_then(|value| value.full_updates.get(&item.server_id))
        .and_then(|updates| updates.get(&item.id))
        .is_some_and(|revision| Some(revision.as_str()) == item.revision.as_deref())
}

pub fn set_full_update(
    mut state: Signal<Result<Registry, String>>,
    item: &Media,
    requested: bool,
) -> Result<(), String> {
    let mut next = state()?;
    if requested && !wanted(&Ok(next.clone()), item) {
        return Err("O download não está mais registrado.".into());
    }
    let changed = if requested {
        let revision = item
            .revision
            .as_ref()
            .ok_or("Revisão da mídia indisponível.")?;
        next.full_updates
            .entry(item.server_id.clone())
            .or_default()
            .insert(item.id.clone(), revision.clone())
            .as_ref()
            != Some(revision)
    } else {
        next.full_updates
            .get_mut(&item.server_id)
            .is_some_and(|updates| updates.remove(&item.id).is_some())
    };
    if changed {
        save(&next)?;
        state.set(Ok(next));
    }
    Ok(())
}

pub fn is_priority(state: &Result<Registry, String>, item: &Media) -> bool {
    state
        .as_ref()
        .ok()
        .and_then(|value| value.priority.as_ref())
        .is_some_and(|(owner, id)| owner == &item.server_id && id == &item.id)
}

pub fn priority_request(state: &Result<Registry, String>) -> Option<(&str, &str, u64)> {
    let state = state.as_ref().ok()?;
    let (owner, id) = state.priority.as_ref()?;
    Some((owner, id, state.priority_generation))
}

pub fn prioritize(mut state: Signal<Result<Registry, String>>, item: &Media) -> Result<(), String> {
    let mut next = state()?;
    if !wanted(&Ok(next.clone()), item) {
        return Err("O download não está mais pendente.".into());
    }
    next.priority = Some((item.server_id.clone(), item.id.clone()));
    next.priority_generation = next.priority_generation.wrapping_add(1);
    save(&next)?;
    state.set(Ok(next));
    Ok(())
}

pub fn clear_priority(
    mut state: Signal<Result<Registry, String>>,
    item: &Media,
) -> Result<(), String> {
    let mut next = state()?;
    if is_priority(&Ok(next.clone()), item) {
        next.priority = None;
        save(&next)?;
        state.set(Ok(next));
    }
    Ok(())
}

pub fn change(
    state: Signal<Result<Registry, String>>,
    item: &Media,
    add: bool,
) -> Result<(), String> {
    change_many(state, std::slice::from_ref(item), add)
}

pub fn change_many(
    mut state: Signal<Result<Registry, String>>,
    items: &[Media],
    add: bool,
) -> Result<(), String> {
    let mut next = state().map_err(|e| format!("Não foi possível guardar o download: {e}"))?;
    let mut changed = false;
    for item in items {
        if item.server_id.is_empty() {
            return Err("Servidor da mídia não identificado.".into());
        }
        let ids = next.owners.entry(item.server_id.clone()).or_default();
        let removed = next.removed.entry(item.server_id.clone()).or_default();
        let updated = if add {
            let inserted = ids.insert(item.id.clone());
            removed.remove(&item.id) || inserted
        } else {
            let erased = ids.remove(&item.id);
            removed.insert(item.id.clone()) || erased
        };
        if !add
            && next
                .full_updates
                .get_mut(&item.server_id)
                .is_some_and(|updates| updates.remove(&item.id).is_some())
        {
            changed = true;
        }
        if !add
            && next
                .priority
                .as_ref()
                .is_some_and(|(owner, id)| owner == &item.server_id && id == &item.id)
        {
            next.priority = None;
            changed = true;
        }
        if updated {
            next.pending.insert(item.server_id.clone());
            changed = true;
        }
    }
    if changed {
        save(&next)?;
        state.set(Ok(next));
    }
    Ok(())
}

#[derive(Deserialize)]
struct RemoteDownloads {
    configured: bool,
    media_ids: BTreeSet<String>,
}

pub fn has_pending(state: &Result<Registry, String>) -> bool {
    state
        .as_ref()
        .ok()
        .is_some_and(|value| !value.pending.is_empty())
}

pub async fn flush(mut state: Signal<Result<Registry, String>>, items: &[Media]) {
    let Ok(snapshot) = state() else { return };
    let local: Vec<_> = items
        .iter()
        .filter(|item| {
            !item.server_id.is_empty()
                && !snapshot.initialized.contains(&item.server_id)
                && !snapshot
                    .removed
                    .get(&item.server_id)
                    .is_some_and(|ids| ids.contains(&item.id))
                && !snapshot
                    .owners
                    .get(&item.server_id)
                    .is_some_and(|ids| ids.contains(&item.id))
                && local_media(item).is_some()
        })
        .cloned()
        .collect();
    if !local.is_empty() && change_many(state, &local, true).is_err() {
        return;
    }
    let Ok(snapshot) = state() else { return };
    let owners: BTreeSet<_> = items
        .iter()
        .map(|item| item.server_id.clone())
        .filter(|id| !id.is_empty())
        .chain(snapshot.pending.iter().cloned())
        .collect();
    let client = reqwest::Client::new();
    for owner in owners {
        let Ok(current) = state() else { return };
        let Ok(base) = media_base_for(&owner) else {
            continue;
        };
        let url = format!("{base}/api/devices/{}/downloads", current.device_id);
        if !current.initialized.contains(&owner) || !current.pending.contains(&owner) {
            let response = client
                .get(&url)
                .query(&[("owner_id", &owner)])
                .timeout(std::time::Duration::from_secs(3))
                .send()
                .await;
            let Ok(response) = response else { continue };
            let Ok(response) = response.error_for_status() else {
                continue;
            };
            let Ok(remote) = response.json::<RemoteDownloads>().await else {
                continue;
            };
            if remote.media_ids.iter().any(|id| {
                id.len() != 64
                    || !id
                        .bytes()
                        .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
            }) {
                continue;
            }
            let Ok(mut current) = state() else { return };
            if !current.initialized.contains(&owner) || !current.pending.contains(&owner) {
                let previous = current.clone();
                let removed = current.removed.get(&owner).cloned().unwrap_or_default();
                let ids = current.owners.entry(owner.clone()).or_default();
                ids.extend(
                    remote
                        .media_ids
                        .iter()
                        .filter(|id| !removed.contains(*id))
                        .cloned(),
                );
                if (!remote.configured && !ids.is_empty())
                    || (remote.configured && *ids != remote.media_ids)
                {
                    current.pending.insert(owner.clone());
                }
                current.initialized.insert(owner.clone());
                if current != previous {
                    if save(&current).is_err() {
                        continue;
                    }
                    state.set(Ok(current));
                }
            }
        }
        let Ok(snapshot) = state() else { return };
        if !snapshot.pending.contains(&owner) {
            continue;
        }
        let ids = snapshot.owners.get(&owner).cloned().unwrap_or_default();
        let result = client
            .put(&url)
            .json(&serde_json::json!({"owner_id": owner, "media_ids": ids}))
            .timeout(std::time::Duration::from_secs(3))
            .send()
            .await;
        if !matches!(result, Ok(ref response) if response.status().is_success()) {
            continue;
        }
        if let Ok(mut current) = state() {
            if current.owners.get(&owner) == snapshot.owners.get(&owner)
                && current.removed.get(&owner) == snapshot.removed.get(&owner)
            {
                current.pending.remove(&owner);
                current.removed.remove(&owner);
                if save(&current).is_ok() {
                    state.set(Ok(current));
                }
            }
        }
    }
}
