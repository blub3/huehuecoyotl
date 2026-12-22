use std::path::Path;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use huehuecoyotl_library::artist_artwork::{Collection, Picture};
use huehuecoyotl_library::rusqlite::{self, Connection, OptionalExtension, params};
use huehuecoyotl_library::{DbError, jobs, music};
use huehuecoyotl_metadata::MetaError;
use huehuecoyotl_metadata::wikimedia::Biography;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::Inner;

pub(crate) const JOB: &str = "open_artist";
pub(crate) const KINDS: &[&str] = &[JOB];
const SUCCESS_TTL: i64 = 30 * 24 * 3600;
const MISSING_TTL: i64 = 7 * 24 * 3600;

#[derive(Default, Deserialize, Serialize)]
struct CachedArtist {
    biography: Option<Biography>,
    portrait: Option<Picture>,
}

fn timestamp() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |time| time.as_secs() as i64)
}

fn db(error: DbError) -> MetaError {
    MetaError::Other(error.to_string())
}

/// An additive, Store-owned cache. Keep the shared library schema version compatible
/// with direct-distribution builds when switching back to one on the same Mac.
pub(crate) fn initialize(connection: &mut Connection) -> huehuecoyotl_library::Result<()> {
    connection.execute_batch(
        "CREATE TABLE IF NOT EXISTS open_artist_cache (
            subject TEXT NOT NULL, locale TEXT NOT NULL, content TEXT NOT NULL,
            refresh_after INTEGER NOT NULL, PRIMARY KEY (subject, locale)
        )",
    )?;
    music::prepare_online_choice(connection)?;
    Ok(())
}

pub(crate) async fn enqueue(inner: &Arc<Inner>, artists: &[i64]) {
    if inner.wikimedia.is_none() {
        return;
    }
    let artists = artists.to_vec();
    let locale = inner.language.clone();
    let queued = inner.lib.write(move |c| {
        if !music::online(c)? {
            return Ok(false);
        }
        let subjects = if artists.is_empty() {
            let mut query = c.prepare(
                "SELECT DISTINCT 'mb:' || lower(e.value) FROM external_id e
                 JOIN item i ON i.id = e.item_id
                 LEFT JOIN open_artist_cache a ON a.subject = 'mb:' || lower(e.value) AND a.locale = ?1
                 WHERE i.kind = 'artist' AND e.kind = 'artist' AND e.provider = 'musicbrainz'
                     AND (a.refresh_after IS NULL OR a.refresh_after <= ?2)
                 ORDER BY 1"
            )?;
            query.query_map(params![locale, timestamp()], |row| row.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?
        } else {
            let mut subjects = Vec::new();
            for id in &artists {
                if let Some((_, subject)) = huehuecoyotl_library::artist_artwork::identity(c, *id)?
                    && subject.starts_with("mb:")
                    && due(c, &subject, &locale)?
                {
                    subjects.push(subject);
                }
            }
            subjects
        };
        for subject in &subjects {
            jobs::enqueue(c, JOB, &json!({ "subject": subject, "locale": locale }).to_string(),
                if artists.is_empty() { jobs::priority::BACKGROUND } else { jobs::priority::NORMAL },
                Some(&format!("{JOB}:{subject}:{locale}")))?;
        }
        Ok(!subjects.is_empty())
    }).await;
    if matches!(queued, Ok(true)) {
        inner.wake.notify_waiters();
    }
}

/// A gallery refresh makes its cached result due without discarding the visible content.
pub(crate) async fn refresh(inner: &Arc<Inner>, artist: i64) {
    let locale = inner.language.clone();
    let result = inner.lib.write(move |c| {
        if music::online(c)?
            && let Some((_, subject)) = huehuecoyotl_library::artist_artwork::identity(c, artist)?
        {
            c.execute("UPDATE open_artist_cache SET refresh_after = 0 WHERE subject = ?1 AND locale = ?2",
                params![subject, locale])?;
        }
        Ok(())
    }).await;
    if result.is_ok() {
        enqueue(inner, &[artist]).await;
    }
}

fn due(connection: &Connection, subject: &str, locale: &str) -> huehuecoyotl_library::Result<bool> {
    let next = connection
        .query_row(
            "SELECT refresh_after FROM open_artist_cache WHERE subject = ?1 AND locale = ?2",
            params![subject, locale],
            |row| row.get::<_, i64>(0),
        )
        .optional()?;
    Ok(next.is_none_or(|time| time <= timestamp()))
}

fn cached(
    connection: &Connection,
    subject: &str,
    locale: &str,
) -> huehuecoyotl_library::Result<CachedArtist> {
    let json: Option<String> = connection
        .query_row(
            "SELECT content FROM open_artist_cache WHERE subject = ?1 AND locale = ?2",
            params![subject, locale],
            |row| row.get(0),
        )
        .optional()?;
    json.map(|data| serde_json::from_str(&data).map_err(|error| DbError::Other(error.to_string())))
        .transpose()
        .map(Option::unwrap_or_default)
}

pub(crate) async fn lookup(inner: &Arc<Inner>, job: &Value) -> Result<(), MetaError> {
    let (Some(wikimedia), Some(subject), Some(locale)) = (
        &inner.wikimedia,
        job["subject"].as_str(),
        job["locale"].as_str(),
    ) else {
        return Ok(());
    };
    let Some(mbid) = subject.strip_prefix("mb:") else {
        return Ok(());
    };
    if locale != inner.language {
        return Ok(());
    }

    let mut changes = inner.online_music_changed.subscribe();
    let key = (subject.to_owned(), locale.to_owned());
    let ready = inner
        .lib
        .read(move |c| {
            Ok(music::online(c)?
                && due(c, &key.0, &key.1)?
                && c.query_row(
                    "SELECT EXISTS (
                SELECT 1 FROM external_id e JOIN item i ON i.id = e.item_id
                WHERE i.kind = 'artist' AND e.kind = 'artist' AND e.provider = 'musicbrainz'
                    AND 'mb:' || lower(e.value) = ?1
            )",
                    [&key.0],
                    |row| row.get::<_, bool>(0),
                )?)
        })
        .await
        .map_err(db)?;
    if !ready {
        return Ok(());
    }
    let provider = inner.music();
    let fetch = async {
        match provider.artist_wikidata(mbid).await {
            Ok(Some(qid)) => wikimedia.artist(mbid, &qid, locale).await,
            Ok(None) | Err(MetaError::NotFound) => Ok(Default::default()),
            Err(error) => Err(error),
        }
    };
    let fresh = tokio::select! {
        biased;
        _ = changes.changed() => return Ok(()),
        result = fetch => result?,
    };

    let portrait = if let Some(photo) = fresh.portrait {
        let folder = crate::artist_artwork::picture_cache(inner);
        let mut picture = Picture {
            kind: "portrait".into(),
            provider: Some("wikimedia".into()),
            credit: Some(json!(photo.credit)),
            original: true,
            ..Default::default()
        };
        tokio::task::spawn_blocking(move || {
            crate::artist_artwork::store_bytes(&folder, &photo.data, &mut picture)?;
            picture.id = format!("commons:{}", picture.digest.as_deref().unwrap_or_default());
            Ok::<_, String>(picture)
        })
        .await
        .map_err(|error| MetaError::Other(error.to_string()))?
        .map(Some)
        .map_err(MetaError::Other)?
    } else {
        None
    };

    let key = (subject.to_owned(), locale.to_owned());
    let saved = inner
        .lib
        .write(move |c| {
            if !music::online(c)? {
                return Ok(false);
            }
            let ttl = if fresh.biography.is_some() && portrait.is_some() {
                SUCCESS_TTL
            } else {
                MISSING_TTL
            };
            let result = CachedArtist {
                biography: fresh.biography,
                portrait,
            };
            let content = serde_json::to_string(&result)
                .map_err(|error| DbError::Other(error.to_string()))?;
            c.execute(
                "INSERT INTO open_artist_cache (subject, locale, content, refresh_after)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(subject, locale) DO UPDATE SET content = excluded.content,
                 refresh_after = excluded.refresh_after",
                params![key.0, key.1, content, timestamp() + ttl],
            )?;
            Ok(true)
        })
        .await
        .map_err(db)?;
    if saved {
        inner.mark_changed();
    }
    Ok(())
}

pub(crate) fn apply_detail(
    connection: &Connection,
    detail: music::ArtistDetail,
    locale: &str,
) -> huehuecoyotl_library::Result<Value> {
    let cached = cached(connection, &detail.artwork_subject, locale)?;
    let mut value = json!(detail);
    if let Some(biography) = cached.biography {
        value["biography"] = json!(biography.text);
        value["biographyCredit"] = json!(biography.credit);
        value["biographyArticle"] = json!(biography.article);
    }
    if detail.image.is_empty()
        && let Some(portrait) = cached.portrait
        && let Some(path) = portrait.path.filter(|path| Path::new(path).is_file())
    {
        value["image"] = json!(path);
        value["portraitCredit"] = json!(portrait.credit);
    }
    Ok(value)
}

pub(crate) fn apply_collection(
    connection: &Connection,
    collection: &mut Collection,
    locale: &str,
) -> huehuecoyotl_library::Result<()> {
    let cached = cached(connection, &collection.subject, locale)?;
    if let Some(biography) = cached.biography {
        collection.biography = biography.text;
        collection.biography_credit = Some(json!(biography.credit));
    }
    if let Some(portrait) = cached.portrait
        && let Some(path) = portrait
            .path
            .as_ref()
            .filter(|path| Path::new(path).is_file())
    {
        if collection.portrait.is_empty() {
            collection.portrait = path.clone();
            collection.portrait_credit = portrait.credit.clone();
        }
        collection.pictures.push(portrait);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use huehuecoyotl_metadata::wikimedia::Credit;

    #[test]
    fn store_cache_preserves_library_schema_and_keeps_credits_with_the_asset() {
        let mut connection = Connection::open_in_memory().unwrap();
        huehuecoyotl_library::migrate(&mut connection).unwrap();
        let version = |c: &Connection| {
            c.pragma_query_value(None, "user_version", |r| r.get::<_, i64>(0))
                .unwrap()
        };
        let original = version(&connection);
        initialize(&mut connection).unwrap();
        assert_eq!(version(&connection), original);
        assert!(!music::online(&connection).unwrap());

        let credit = Credit {
            source: "https://en.wikipedia.org/wiki/Example?oldid=123".into(),
            author: "Wikipedia contributors".into(),
            license: "CC BY-SA 4.0".into(),
            license_url: "https://creativecommons.org/licenses/by-sa/4.0/".into(),
            changes: None,
        };
        let subject = "mb:11111111-2222-4333-8444-555555555555";
        let photo = tempfile::NamedTempFile::new().unwrap();
        let data = CachedArtist {
            biography: Some(Biography {
                text: "An example biography.".into(),
                language: "en".into(),
                article: "https://en.wikipedia.org/wiki/Example".into(),
                credit,
            }),
            portrait: Some(Picture {
                path: Some(photo.path().to_string_lossy().into_owned()),
                credit: Some(json!({"author": "Example Photographer"})),
                ..Default::default()
            }),
        };
        connection
            .execute(
                "INSERT INTO open_artist_cache VALUES (?1, 'en', ?2, ?3)",
                params![
                    subject,
                    serde_json::to_string(&data).unwrap(),
                    timestamp() + 300
                ],
            )
            .unwrap();
        assert!(!due(&connection, subject, "en").unwrap());
        assert!(due(&connection, subject, "de").unwrap());
        let detail = |image: &str| music::ArtistDetail {
            artwork_subject: subject.into(),
            image: image.into(),
            ..Default::default()
        };
        let sourced = apply_detail(&connection, detail(""), "en").unwrap();
        assert_eq!(sourced["biographyCredit"]["license"], "CC BY-SA 4.0");
        assert_eq!(sourced["portraitCredit"]["author"], "Example Photographer");
        let local = apply_detail(&connection, detail("local-portrait.jpg"), "en").unwrap();
        assert_eq!(local["image"], "local-portrait.jpg");
        assert!(local.get("portraitCredit").is_none());
        let missing = apply_detail(&connection, detail(""), "de").unwrap();
        assert!(missing.get("biographyCredit").is_none());
    }
}
