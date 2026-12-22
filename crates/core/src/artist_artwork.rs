use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use huehuecoyotl_library::artist_artwork::{self as data, Collection, Picture};
use huehuecoyotl_metadata::music::GalleryArtwork;
use serde_json::json;
use sha2::{Digest, Sha256};

use crate::{Core, CoreError, ErrorKind, Event, Inner};

const MAX_IMAGE_BYTES: u64 = 16 * 1024 * 1024;

fn unavailable() -> CoreError {
    CoreError::new(ErrorKind::NotFound, "This artwork is no longer available.")
}

fn digest(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

pub(crate) fn picture_candidate(
    subject: &str,
    provider: &str,
    entry: &GalleryArtwork,
    album_id: Option<i64>,
) -> Option<Picture> {
    let mut url = url::Url::parse(&entry.url).ok()?;
    let host = url.host_str()?;
    // Artwork is served separately from the API endpoints containing credentials.
    let known = match provider {
        "fanarttv" => host == "fanart.tv" || host.ends_with(".fanart.tv"),
        "theaudiodb" => host == "theaudiodb.com" || host.ends_with(".theaudiodb.com"),
        _ => false,
    };
    if !known
        || !matches!(url.scheme(), "http" | "https")
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return None;
    }
    url.set_scheme("https").ok()?;
    url.set_fragment(None);
    let id =
        digest(format!("{subject}\n{provider}\n{}\n{album_id:?}\n{url}", entry.kind).as_bytes());
    Some(Picture {
        id,
        kind: entry.kind.into(),
        album_id,
        provider: Some(provider.into()),
        remote: Some(url.to_string()),
        original: true,
        exportable: entry.exportable,
        ..Default::default()
    })
}

pub(crate) fn store_bytes(
    folder: &Path,
    bytes: &[u8],
    picture: &mut Picture,
) -> Result<(), String> {
    if bytes.len() as u64 > MAX_IMAGE_BYTES {
        return Err("The artwork exceeds the image cache size limit.".into());
    }
    let (format, width, height) = huehuecoyotl_metadata::artwork::inspect(bytes)?;
    let hash = digest(bytes);
    std::fs::create_dir_all(folder).map_err(|e| e.to_string())?;
    let path = folder.join(format!("{hash}.{format}"));
    if !path.is_file() {
        let mut pending = tempfile::NamedTempFile::new_in(folder).map_err(|e| e.to_string())?;
        pending.write_all(bytes).map_err(|e| e.to_string())?;
        if let Err(error) = pending.persist_noclobber(&path)
            && error.error.kind() != std::io::ErrorKind::AlreadyExists
        {
            return Err(error.error.to_string());
        }
    }
    picture.path = Some(path.to_string_lossy().into_owned());
    picture.width = Some(width);
    picture.height = Some(height);
    picture.format = Some(format.into());
    picture.byte_count = Some(bytes.len() as i64);
    picture.digest = Some(hash);
    Ok(())
}

pub(crate) fn picture_cache(inner: &Inner) -> PathBuf {
    inner.data_dir.join("artwork").join("gallery")
}

async fn inspect_availability(mut collection: Collection) -> Result<Collection, CoreError> {
    tokio::task::spawn_blocking(move || {
        collection.pictures.retain_mut(|picture| {
            if let Some(path) = &picture.path {
                match std::fs::metadata(path) {
                    Ok(info) if info.is_file() => {
                        picture.byte_count = i64::try_from(info.len()).ok();
                        return true;
                    }
                    _ => {
                        picture.path = None;
                        picture.thumbnail = None;
                    }
                }
            }
            picture.remote.is_some()
        });
        collection
    })
    .await
    .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))
}

async fn get_collection(inner: &Inner, artist: i64) -> Result<Collection, CoreError> {
    let locale = inner.wikimedia.as_ref().map(|_| inner.language.clone());
    let value = inner
        .lib
        .read(move |c| {
            let mut collection = data::collection(c, artist)?;
            if let (Some(collection), Some(locale)) = (&mut collection, locale.as_deref()) {
                crate::open_artist::apply_collection(c, collection, locale)?;
            }
            Ok(collection)
        })
        .await?
        .ok_or_else(unavailable)?;
    inspect_availability(value).await
}

async fn prepare(
    inner: &Arc<Inner>,
    subject: &str,
    mut picture: Picture,
) -> Result<Picture, CoreError> {
    if picture
        .path
        .as_ref()
        .is_some_and(|path| Path::new(path).is_file())
    {
        return Ok(picture);
    }
    let (Some(provider), Some(remote)) = (picture.provider.clone(), picture.remote.clone()) else {
        return Err(unavailable());
    };
    // A second view requesting this image can reuse the first view's completed download.
    let _guard = inner.artwork_download.lock().await;
    let lookup = (provider.clone(), remote.clone());
    if let Some(cached) = inner
        .lib
        .read(move |c| data::cached_origin(c, &lookup.0, &lookup.1))
        .await?
        && cached
            .path
            .as_ref()
            .is_some_and(|path| Path::new(path).is_file())
    {
        picture.path = cached.path;
        picture.width = cached.width;
        picture.height = cached.height;
        picture.format = cached.format;
        picture.byte_count = cached.byte_count;
        picture.digest = cached.digest;
    } else {
        if !inner.lib.read(huehuecoyotl_library::music::online).await? {
            return Err(CoreError::new(
                ErrorKind::Unsupported,
                "This image is available from the artwork provider.",
            ));
        }
        let bytes = crate::extras::gallery_image(inner, &provider, &remote).await?;
        let folder = picture_cache(inner);
        picture = tokio::task::spawn_blocking(move || {
            store_bytes(&folder, &bytes, &mut picture)?;
            Ok::<_, String>(picture)
        })
        .await
        .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))?
        .map_err(|message| CoreError::new(ErrorKind::Unsupported, message))?;
    }
    let stored = picture.clone();
    let subject = subject.to_owned();
    inner
        .lib
        .write(move |c| data::add_picture(c, &subject, &stored))
        .await?;
    Ok(picture)
}

fn response(request_id: u64, contents: serde_json::Value) -> Event {
    Event::MusicDetail {
        request_id,
        kind: "artistArtwork".into(),
        json: contents.to_string(),
    }
}

impl Core {
    pub fn artist_artwork(&self, request_id: u64, artist: i64, refresh: bool) {
        self.spawn(request_id, move |inner| async move {
            if inner.wikimedia.is_some() {
                if refresh {
                    crate::open_artist::refresh(&inner, artist).await;
                } else {
                    crate::open_artist::enqueue(&inner, &[artist]).await;
                }
            } else if refresh {
                inner.load_music_keys().await;
                crate::extras::lookup_artist(&inner, artist)
                    .await
                    .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))?;
            }
            let collection = get_collection(&inner, artist).await?;
            Ok(response(request_id, json!({ "collection": collection })))
        });
    }

    pub fn artist_artwork_picture(
        &self,
        request_id: u64,
        artist: i64,
        subject: String,
        id: String,
    ) {
        self.spawn(request_id, move |inner| async move {
            let collection = get_collection(&inner, artist).await?;
            if collection.subject != subject {
                return Err(unavailable());
            }
            let picture = collection
                .pictures
                .into_iter()
                .find(|p| p.id == id)
                .ok_or_else(unavailable)?;
            let prepared = prepare(&inner, &subject, picture).await?;
            Ok(response(request_id, json!({ "picture": prepared })))
        });
    }

    pub fn artist_background(
        &self,
        request_id: u64,
        artist: i64,
        subject: String,
        mode: String,
        id: Option<String>,
        position: f64,
    ) {
        self.spawn(request_id, move |inner| async move {
            let collection = get_collection(&inner, artist).await?;
            if collection.subject != subject {
                return Err(unavailable());
            }
            let mut selected = None;
            if mode == "manual" {
                let picture = collection
                    .pictures
                    .into_iter()
                    .find(|p| {
                        Some(&p.id) == id.as_ref()
                            && p.provider.as_deref() != Some("wikimedia")
                            && matches!(
                                p.kind.as_str(),
                                "background" | "promotional" | "portrait" | "cover"
                            )
                    })
                    .ok_or_else(unavailable)?;
                let mut picture = prepare(&inner, &subject, picture).await?;
                // Keep the selected bytes if a rescan overwrites a tier or removes an album.
                if picture.id.starts_with("cache:") || picture.album_id.is_some() {
                    let folder = picture_cache(&inner);
                    let owner = subject.clone();
                    picture = tokio::task::spawn_blocking(move || {
                        let path = picture
                            .path
                            .as_deref()
                            .ok_or("The cached image is missing.")?;
                        let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
                        store_bytes(&folder, &bytes, &mut picture)?;
                        picture.cached_id = Some(picture.id.clone());
                        picture.album_id = None;
                        picture.id = digest(
                            format!(
                                "{owner}\nsaved\n{}\n{}",
                                picture.id,
                                picture.digest.as_deref().unwrap_or_default()
                            )
                            .as_bytes(),
                        );
                        Ok::<_, String>(picture)
                    })
                    .await
                    .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))?
                    .map_err(|message| CoreError::new(ErrorKind::Internal, message))?;
                }
                selected = Some(picture);
            }
            inner
                .lib
                .write(move |c| {
                    let tx = c.transaction()?;
                    if !data::identity(&tx, artist)?.is_some_and(|(_, current)| current == subject)
                    {
                        return Err(huehuecoyotl_library::DbError::Other(
                            "The artist match changed. Reopen the artwork gallery.".into(),
                        ));
                    }
                    if let Some(picture) = &selected {
                        data::add_picture(&tx, &subject, picture)?;
                    }
                    data::choose(
                        &tx,
                        &subject,
                        &mode,
                        selected.as_ref().map(|p| p.id.as_str()),
                        position,
                    )?;
                    tx.commit()?;
                    Ok(())
                })
                .await?;
            let collection = get_collection(&inner, artist).await?;
            Ok(response(request_id, json!({ "collection": collection })))
        });
    }
}
