use crate::{create_media_partial, local_media, media_base_for, media_path, Media};
use base64::Engine;
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::io::{Read, Seek, SeekFrom, Write};

const MAX_PATCH: usize = 64 * 1024 * 1024;

#[derive(Deserialize)]
struct Plan {
    revision: String,
    base_sha256: String,
    sha256: String,
    size: u64,
    operations: Vec<Operation>,
}

#[derive(Deserialize)]
struct Operation {
    copy: Option<[u64; 2]>,
    data: Option<String>,
}

fn digest(path: &std::path::Path) -> Result<(String, u64), String> {
    let mut file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    let size = file.metadata().map_err(|e| e.to_string())?.len();
    let mut hash = Sha256::new();
    std::io::copy(&mut file, &mut hash).map_err(|e| e.to_string())?;
    Ok((format!("{:x}", hash.finalize()), size))
}

fn apply(
    compressed: Vec<u8>,
    base: &std::path::Path,
    partial: &std::path::Path,
    output: &mut std::fs::File,
    expected_revision: &str,
    expected_size: u64,
    base_hash: &str,
    base_size: u64,
) -> Result<(), String> {
    let mut json = Vec::new();
    flate2::read::GzDecoder::new(compressed.as_slice())
        .take((MAX_PATCH + 1) as u64)
        .read_to_end(&mut json)
        .map_err(|e| e.to_string())?;
    if json.len() > MAX_PATCH {
        return Err("Atualização de legendas excede o limite.".into());
    }
    let plan: Plan = serde_json::from_slice(&json).map_err(|e| e.to_string())?;
    if plan.revision != expected_revision
        || plan.size != expected_size
        || plan.base_sha256 != base_hash
    {
        return Err("A atualização não corresponde à versão esperada.".into());
    }
    let mut input = std::fs::File::open(base).map_err(|e| e.to_string())?;
    let mut written = 0u64;
    if plan.operations.is_empty() && plan.sha256 == base_hash && base_size == expected_size {
        written = std::io::copy(
            &mut (&mut input).take(expected_size.saturating_add(1)),
            &mut *output,
        )
        .map_err(|e| e.to_string())?;
    } else {
        for operation in plan.operations {
            let length = match (operation.copy, operation.data) {
                (Some([offset, length]), None)
                    if offset
                        .checked_add(length)
                        .is_some_and(|end| end <= base_size)
                        && written
                            .checked_add(length)
                            .is_some_and(|end| end <= expected_size) =>
                {
                    input
                        .seek(SeekFrom::Start(offset))
                        .map_err(|e| e.to_string())?;
                    let copied = std::io::copy(&mut (&mut input).take(length), &mut *output)
                        .map_err(|e| e.to_string())?;
                    if copied != length {
                        return Err("Cópia local incompleta.".into());
                    }
                    copied
                }
                (None, Some(data)) => {
                    let bytes = base64::engine::general_purpose::STANDARD
                        .decode(data)
                        .map_err(|e| e.to_string())?;
                    if written
                        .checked_add(bytes.len() as u64)
                        .is_none_or(|end| end > expected_size)
                    {
                        return Err("Atualização maior que o arquivo esperado.".into());
                    }
                    output.write_all(&bytes).map_err(|e| e.to_string())?;
                    bytes.len() as u64
                }
                _ => return Err("Operação de atualização inválida.".into()),
            };
            written = written
                .checked_add(length)
                .ok_or("Atualização grande demais")?;
            if written > expected_size {
                return Err("Atualização maior que o arquivo esperado.".into());
            }
        }
    }
    output.sync_all().map_err(|e| e.to_string())?;
    if written != expected_size
        || digest(partial)?.0 != plan.sha256
        || digest(base)? != (base_hash.to_owned(), base_size)
    {
        return Err("Não foi possível verificar a atualização.".into());
    }
    Ok(())
}

pub async fn prepare(item: &Media) -> Result<(std::path::PathBuf, std::fs::File), String> {
    let local = local_media(item)
        .and_then(media_path)
        .ok_or("Cópia local indisponível")?;
    let target = media_path(item).ok_or("Identificador inválido")?;
    let revision = item.revision.clone().ok_or("Revisão indisponível")?;
    let size = item.size.ok_or("Tamanho indisponível")?;
    let source = local.clone();
    let (base_hash, base_size) = tokio::task::spawn_blocking(move || digest(&source))
        .await
        .map_err(|e| e.to_string())??;
    let client = reqwest::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(10))
        .timeout(std::time::Duration::from_secs(300))
        .build()
        .map_err(|e| e.to_string())?;
    let mut response = client
        .get(format!(
            "{}/api/media/{}/subtitle-patch",
            media_base_for(&item.server_id)?,
            item.id
        ))
        .query(&[
            ("base", base_hash.as_str()),
            ("size", &base_size.to_string()),
        ])
        .header(reqwest::header::ACCEPT_ENCODING, "gzip")
        .send()
        .await
        .map_err(|e| e.without_url().to_string())?;
    if !response.status().is_success() {
        let status = response.status();
        return Err(format!("Servidor recusou a atualização ({status})."));
    }
    let mut compressed = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
        if compressed.len().saturating_add(chunk.len()) > MAX_PATCH {
            return Err("Atualização de legendas excede o limite.".into());
        }
        compressed.extend_from_slice(&chunk);
    }
    let (partial, mut guard) = create_media_partial(&target)?;
    let staged = partial.clone();
    let result = tokio::task::spawn_blocking(move || {
        apply(
            compressed, &local, &staged, &mut guard, &revision, size, &base_hash, base_size,
        )
        .map(|()| guard)
    })
    .await
    .map_err(|e| e.to_string())
    .and_then(|result| result);
    if result.is_err() {
        let _ = tokio::fs::remove_file(&partial).await;
    }
    result.map(|guard| (partial, guard))
}
