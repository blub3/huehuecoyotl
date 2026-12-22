use std::collections::HashSet;
use std::path::Path;

use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};

use crate::{DbError, Result};

#[derive(Clone, Debug, Default, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Picture {
    pub id: String,
    pub kind: String,
    pub album_id: Option<i64>,
    pub album: Option<String>,
    pub provider: Option<String>,
    pub path: Option<String>,
    pub thumbnail: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub format: Option<String>,
    pub byte_count: Option<i64>,
    pub original: bool,
    pub exportable: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credit: Option<serde_json::Value>,
    #[serde(skip)]
    pub remote: Option<String>,
    #[serde(skip)]
    pub digest: Option<String>,
    #[serde(skip)]
    pub cached_id: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BackgroundChoice {
    pub mode: String,
    pub picture_id: Option<String>,
    pub position: f64,
}

impl Default for BackgroundChoice {
    fn default() -> Self {
        Self {
            mode: "automatic".into(),
            picture_id: None,
            position: 0.65,
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Collection {
    pub artist_id: i64,
    pub subject: String,
    pub name: String,
    pub biography: String,
    pub portrait: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub biography_credit: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub portrait_credit: Option<serde_json::Value>,
    pub release_count: u32,
    pub choice: BackgroundChoice,
    pub pictures: Vec<Picture>,
}

pub fn identity(c: &Connection, artist: i64) -> rusqlite::Result<Option<(String, String)>> {
    c.query_row(
        "SELECT coalesce(i.title, ''),
                coalesce('mb:' || (SELECT lower(e.value) FROM external_id e
                    WHERE e.item_id = i.id AND e.provider = 'musicbrainz' AND e.kind = 'artist'
                    ORDER BY e.value LIMIT 1),
                    'local:' || coalesce(nullif(i.group_key, ''), '#' || i.id))
         FROM item i WHERE i.id = ?1 AND i.kind = 'artist'",
        [artist],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
    .optional()
}

/// Gallery originals survive a rebuild of the artist items and their display tiers.
pub(crate) fn cached_portrait(c: &Connection, subject: &str) -> rusqlite::Result<String> {
    let mut statement = c.prepare_cached(
        "SELECT local_path FROM artist_picture
         WHERE subject = ?1 AND kind = 'portrait' AND original = 1 AND local_path IS NOT NULL
         ORDER BY rowid",
    )?;
    let paths = statement.query_map([subject], |row| row.get::<_, String>(0))?;
    for path in paths {
        let path = path?;
        if Path::new(&path).is_file() {
            return Ok(path);
        }
    }
    Ok(String::new())
}

pub(crate) fn display_portrait(c: &Connection, artist: i64, subject: &str) -> Result<String> {
    let poster = crate::music::art(c, artist, "poster")?;
    if Path::new(&poster).is_file() {
        return Ok(poster);
    }
    Ok(cached_portrait(c, subject)?)
}

pub fn collection(c: &Connection, artist: i64) -> Result<Option<Collection>> {
    let Some((name, subject)) = identity(c, artist)? else {
        return Ok(None);
    };
    let choice = c
        .query_row(
            "SELECT mode, picture_id, position FROM artist_background_choice WHERE subject = ?1",
            [&subject],
            |r| {
                Ok(BackgroundChoice {
                    mode: r.get(0)?,
                    picture_id: r.get(1)?,
                    position: r.get(2)?,
                })
            },
        )
        .optional()?
        .unwrap_or_default();

    let mut statement = c.prepare(
        "SELECT p.id, p.kind, p.album_id, coalesce(a.title, p.saved_album_title), p.provider, p.local_path, p.width, p.height,
                p.format, p.byte_count, p.original, p.exportable, p.remote, p.digest, p.cached_id
         FROM artist_picture p LEFT JOIN item a ON a.id = p.album_id
         WHERE p.subject = ?1 ORDER BY p.rowid",
    )?;
    let mut pictures = statement
        .query_map([&subject], |r| {
            Ok(Picture {
                id: r.get(0)?,
                kind: r.get(1)?,
                album_id: r.get(2)?,
                album: r.get(3)?,
                provider: r.get(4)?,
                path: r.get(5)?,
                width: r.get(6)?,
                height: r.get(7)?,
                format: r.get(8)?,
                byte_count: r.get(9)?,
                original: r.get(10)?,
                exportable: r.get(11)?,
                remote: r.get(12)?,
                digest: r.get(13)?,
                cached_id: r.get(14)?,
                thumbnail: None,
                credit: None,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    // Each legacy image contributes its full tier and a thumbnail, never a second tile.
    let mut statement = c.prepare(
        "WITH albums(id) AS (
             SELECT id FROM item WHERE kind = 'album' AND parent_id = ?1
             UNION SELECT t.parent_id FROM credit cr JOIN item t ON t.id = cr.item_id
               WHERE cr.artist_id = ?1 AND t.kind = 'track'
             UNION SELECT a.id FROM credit cr JOIN item a ON a.id = cr.item_id
               WHERE cr.artist_id = ?1 AND a.kind = 'album'
         )
         SELECT w.item_id, w.role, i.title, w.local_path, w.width, w.height,
             (SELECT grid.local_path FROM artwork grid
              WHERE grid.item_id = w.item_id AND grid.role = 'poster_grid' LIMIT 1),
             w.remote_path
         FROM artwork w JOIN item i ON i.id = w.item_id
         WHERE w.local_path IS NOT NULL AND (
           (w.item_id = ?1 AND w.role IN ('backdrop', 'poster', 'logo'))
           OR (w.item_id IN albums AND w.role IN ('poster', 'back', 'disc')))
         ORDER BY (w.item_id != ?1), w.role, i.sort_title, i.id",
    )?;
    let legacy = statement
        .query_map([artist], |r| {
            let owner: i64 = r.get(0)?;
            let role: String = r.get(1)?;
            let artist_image = owner == artist;
            let kind = match (artist_image, role.as_str()) {
                (true, "poster") => "portrait",
                (_, "poster") => "cover",
                (_, "backdrop") => "background",
                (_, "back") => "back",
                (_, "disc") => "disc",
                _ => "logo",
            };
            let path: String = r.get(3)?;
            let remote: Option<String> = r.get(7)?;
            let format = std::path::Path::new(&path)
                .extension()
                .and_then(|ext| ext.to_str())
                .map(str::to_owned);
            Ok(Picture {
                id: format!("cache:{owner}:{role}"),
                kind: kind.into(),
                album_id: (!artist_image).then_some(owner),
                album: if artist_image { None } else { r.get(2)? },
                path: Some(path),
                width: r.get(4)?,
                height: r.get(5)?,
                thumbnail: if role == "poster" { r.get(6)? } else { None },
                exportable: !artist_image && matches!(kind, "cover" | "back") && remote.is_none(),
                remote,
                format,
                ..Default::default()
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let resolved: HashSet<_> = pictures
        .iter()
        .filter(|p| p.path.is_some())
        .filter_map(|p| p.remote.clone())
        .collect();
    let snapshots: HashSet<_> = pictures
        .iter()
        .filter(|p| p.path.is_some())
        .filter_map(|p| p.cached_id.clone())
        .collect();
    pictures.extend(legacy.into_iter().filter(|p| {
        !snapshots.contains(&p.id) && p.remote.as_ref().is_none_or(|url| !resolved.contains(url))
    }));
    // Keep an explicitly selected entry when a byte-identical image came from another source.
    pictures.sort_by_key(|picture| choice.picture_id.as_deref() != Some(picture.id.as_str()));
    let mut digests = HashSet::new();
    pictures.retain(|p| {
        p.digest
            .as_ref()
            .is_none_or(|digest| digests.insert(digest.clone()))
    });
    let (biography, release_count) = c.query_row(
        "SELECT coalesce(overview, ''), (SELECT count(*) FROM item WHERE parent_id = ?1 AND kind = 'album')
         FROM item WHERE id = ?1",
        [artist], |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    let portrait = display_portrait(c, artist, &subject)?;
    Ok(Some(Collection {
        artist_id: artist,
        subject,
        name,
        biography,
        portrait,
        biography_credit: None,
        portrait_credit: None,
        release_count,
        choice,
        pictures,
    }))
}

pub fn add_picture(c: &Connection, subject: &str, picture: &Picture) -> Result<()> {
    c.execute(
        "INSERT INTO artist_picture(id, subject, album_id, kind, provider, remote, local_path, width,
                height, format, byte_count, digest, original, exportable, cached_id, saved_album_title)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)
         ON CONFLICT(id) DO UPDATE SET
            local_path = coalesce(excluded.local_path, local_path),
            width = coalesce(excluded.width, width), height = coalesce(excluded.height, height),
            format = coalesce(excluded.format, format), byte_count = coalesce(excluded.byte_count, byte_count),
            digest = coalesce(excluded.digest, digest), exportable = excluded.exportable",
        params![picture.id, subject, picture.album_id, picture.kind, picture.provider, picture.remote,
            picture.path, picture.width, picture.height, picture.format, picture.byte_count,
            picture.digest, picture.original, picture.exportable, picture.cached_id, picture.album],
    )?;
    Ok(())
}

pub fn cached_origin(c: &Connection, provider: &str, remote: &str) -> Result<Option<Picture>> {
    Ok(c.query_row(
        "SELECT local_path, width, height, format, byte_count, digest FROM artist_picture
         WHERE provider = ?1 AND remote = ?2 AND local_path IS NOT NULL LIMIT 1",
        [provider, remote],
        |r| {
            Ok(Picture {
                path: r.get(0)?,
                width: r.get(1)?,
                height: r.get(2)?,
                format: r.get(3)?,
                byte_count: r.get(4)?,
                digest: r.get(5)?,
                ..Default::default()
            })
        },
    )
    .optional()?)
}

pub fn choose(
    c: &Connection,
    subject: &str,
    mode: &str,
    id: Option<&str>,
    position: f64,
) -> Result<()> {
    match mode {
        "automatic" => {
            c.execute(
                "DELETE FROM artist_background_choice WHERE subject = ?1",
                [subject],
            )?;
        }
        "manual" | "off" => {
            if mode == "manual" {
                let allowed = c.query_row(
                    "SELECT EXISTS(SELECT 1 FROM artist_picture WHERE subject = ?1 AND id = ?2
                       AND local_path IS NOT NULL AND kind IN ('background','portrait','promotional','cover'))",
                    params![subject, id], |r| r.get::<_, bool>(0),
                )?;
                if !allowed {
                    return Err(DbError::Other(
                        "This artwork cannot be used as a background.".into(),
                    ));
                }
            }
            c.execute(
                "INSERT INTO artist_background_choice(subject, mode, picture_id, position) VALUES (?1,?2,?3,?4)
                 ON CONFLICT(subject) DO UPDATE SET mode=excluded.mode, picture_id=excluded.picture_id, position=excluded.position",
                params![subject, mode, id.filter(|_| mode == "manual"), position.clamp(0.0, 1.0)],
            )?;
        }
        _ => return Err(DbError::Other("Unknown artist background mode.".into())),
    }
    Ok(())
}
