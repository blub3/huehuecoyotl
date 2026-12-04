//! Archives in library folders (issue #205, SPEC 6, *Archives*): each archive's state after
//! the last scan, so a damaged set is not opened again until one of its files changes, and the
//! Sources page can name the ones that need attention.
//!
//! Files inside an archive are ordinary `file` rows whose path is the archive's path, `//`,
//! and the path inside it.

use std::collections::HashMap;

use rusqlite::{Connection, params};

use crate::Result;

pub const SCHEMA: &str = r#"
CREATE TABLE archive (id INTEGER PRIMARY KEY,
                      source_id INTEGER NOT NULL REFERENCES source(id) ON DELETE CASCADE,
                      path TEXT NOT NULL,
                      format TEXT NOT NULL,
                      state TEXT NOT NULL CHECK (state IN ('ok','incomplete','damaged','locked')),
                      reason TEXT,
                      parts INTEGER NOT NULL,
                      missing TEXT,
                      fingerprint BLOB NOT NULL,
                      checked_at INTEGER NOT NULL,
                      UNIQUE (source_id, path));
"#;

/// Issue #206: the passwords tried on locked archives. The password itself is in the system
/// keystore under `credential_ref`; an archive remembers the one that opened it.
pub const PASSWORDS_SCHEMA: &str = r#"
CREATE TABLE archive_password (id INTEGER PRIMARY KEY,
                               label TEXT NOT NULL DEFAULT '',
                               credential_ref TEXT NOT NULL DEFAULT '',
                               added_at INTEGER NOT NULL);
ALTER TABLE archive ADD COLUMN password_id INTEGER REFERENCES archive_password(id) ON DELETE SET NULL;
"#;

/// The `setting` keys of the archive options (Settings → Archives, issue #206).
pub const SCAN_DEPTH: &str = "archive_scan_depth";
pub const SKIP_DAMAGED: &str = "archive_skip_damaged";
/// Decompressed output kept per reader of a compressed entry, in MB (16 to 1024, default 64).
pub const BUFFER_MB: &str = "archive_buffer_mb";
pub const BUFFER_MB_DEFAULT: u32 = 64;
pub const BUFFER_MB_RANGE: std::ops::RangeInclusive<u32> = 16..=1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum State {
    Ok,
    Incomplete,
    Damaged,
    Locked,
}

impl State {
    pub fn as_str(self) -> &'static str {
        match self {
            State::Ok => "ok",
            State::Incomplete => "incomplete",
            State::Damaged => "damaged",
            State::Locked => "locked",
        }
    }

    pub fn parse(s: &str) -> State {
        match s {
            "incomplete" => State::Incomplete,
            "damaged" => State::Damaged,
            "locked" => State::Locked,
            _ => State::Ok,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ArchiveRow {
    /// The file the archive opens by, relative to the library folder.
    pub path: String,
    /// `zip`, `tar`, `tar.gz` or `rar`.
    pub format: String,
    pub state: State,
    pub reason: Option<String>,
    /// Parts found.
    pub parts: u32,
    /// Names of missing parts.
    pub missing: Vec<String>,
    /// Names, sizes and times of the set's files when it was checked.
    pub fingerprint: Vec<u8>,
    /// Seconds since the Unix epoch.
    pub checked_at: i64,
    /// Issue #206: the stored password that opened it.
    pub password_id: Option<i64>,
}

/// Scan depth Thorough (the default): the headers of every part are read.
pub fn thorough(c: &Connection) -> Result<bool> {
    Ok(crate::copies::setting(c, SCAN_DEPTH)?.as_deref() != Some("quick"))
}

/// The buffer per reader of a compressed entry, in MB.
pub fn buffer_mb(c: &Connection) -> Result<u32> {
    Ok(crate::copies::setting(c, BUFFER_MB)?
        .and_then(|v| v.parse::<u32>().ok())
        .filter(|v| BUFFER_MB_RANGE.contains(v))
        .unwrap_or(BUFFER_MB_DEFAULT))
}

/// Skip damaged archives (default on).
pub fn skip_damaged(c: &Connection) -> Result<bool> {
    Ok(crate::copies::setting(c, SKIP_DAMAGED)?.as_deref() != Some("0"))
}

/// The archives of a library folder, by path.
pub fn of_source(c: &Connection, source: i64) -> Result<HashMap<String, ArchiveRow>> {
    let mut st = c.prepare(
        "SELECT path, format, state, reason, parts, missing, fingerprint, checked_at, password_id
         FROM archive WHERE source_id = ?1",
    )?;
    let rows = st.query_map([source], |r| {
        let missing: Option<String> = r.get(5)?;
        Ok(ArchiveRow {
            path: r.get(0)?,
            format: r.get(1)?,
            state: State::parse(&r.get::<_, String>(2)?),
            reason: r.get(3)?,
            parts: r.get(4)?,
            missing: missing
                .map(|m| m.lines().map(str::to_string).collect())
                .unwrap_or_default(),
            fingerprint: r.get(6)?,
            checked_at: r.get(7)?,
            password_id: r.get(8)?,
        })
    })?;
    let mut out = HashMap::new();
    for row in rows {
        let row = row?;
        out.insert(row.path.clone(), row);
    }
    Ok(out)
}

/// Keep exactly these archives for the folder (the ones the scan found).
pub fn replace(c: &Connection, source: i64, rows: &[ArchiveRow]) -> Result<()> {
    c.execute("DELETE FROM archive WHERE source_id = ?1", [source])?;
    let mut st = c.prepare(
        "INSERT INTO archive(source_id, path, format, state, reason, parts, missing, fingerprint, checked_at, password_id)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
    )?;
    for a in rows {
        let missing = (!a.missing.is_empty()).then(|| a.missing.join("\n"));
        st.execute(params![
            source,
            a.path,
            a.format,
            a.state.as_str(),
            a.reason,
            a.parts,
            missing,
            a.fingerprint,
            a.checked_at,
            a.password_id
        ])?;
    }
    Ok(())
}

/// Issue #207: open this archive again at the folder's next scan, also when it is skipped as
/// damaged or unchanged.
pub fn check_again(c: &Connection, source: i64, path: &str) -> Result<()> {
    c.execute(
        "UPDATE archive SET fingerprint = x'' WHERE source_id = ?1 AND path = ?2",
        params![source, path],
    )?;
    Ok(())
}

/// The archives of a folder that need attention (not `ok`), by path.
pub fn attention(c: &Connection, source: i64) -> Result<Vec<ArchiveRow>> {
    let mut rows: Vec<ArchiveRow> = of_source(c, source)?
        .into_values()
        .filter(|a| a.state != State::Ok)
        .collect();
    rows.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(rows)
}

// ---- passwords (issue #206) ----------------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
pub struct PasswordRow {
    pub id: i64,
    pub label: String,
    pub credential_ref: String,
    /// Archives it opened.
    pub opens: u32,
}

/// The keystore entry of a password.
pub fn credential_ref(id: i64) -> String {
    format!("archive-password:{id}")
}

pub fn passwords(c: &Connection) -> Result<Vec<PasswordRow>> {
    let mut st = c.prepare(
        "SELECT p.id, p.label, p.credential_ref,
                (SELECT count(*) FROM archive a WHERE a.password_id = p.id)
         FROM archive_password p ORDER BY p.id",
    )?;
    let rows = st.query_map([], |r| {
        Ok(PasswordRow {
            id: r.get(0)?,
            label: r.get(1)?,
            credential_ref: r.get(2)?,
            opens: r.get(3)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// A new password row; its keystore entry is the caller's.
pub fn add_password(c: &Connection, label: &str, now: i64) -> Result<PasswordRow> {
    c.execute(
        "INSERT INTO archive_password(label, added_at) VALUES (?1, ?2)",
        params![label, now],
    )?;
    let id = c.last_insert_rowid();
    let reference = credential_ref(id);
    c.execute(
        "UPDATE archive_password SET credential_ref = ?2 WHERE id = ?1",
        params![id, reference],
    )?;
    Ok(PasswordRow {
        id,
        label: label.into(),
        credential_ref: reference,
        opens: 0,
    })
}

pub fn set_label(c: &Connection, id: i64, label: &str) -> Result<()> {
    c.execute(
        "UPDATE archive_password SET label = ?2 WHERE id = ?1",
        params![id, label],
    )?;
    Ok(())
}

/// Forget a password. The archives it opened lose it and are checked again at the next scan
/// (their sources are returned).
pub fn remove_password(c: &Connection, id: i64) -> Result<Vec<i64>> {
    let sources = forget_password(c, id)?;
    c.execute("DELETE FROM archive_password WHERE id = ?1", [id])?;
    Ok(sources)
}

/// The archives a password opened lose it and are checked again at the next scan; their
/// sources, to scan.
pub fn forget_password(c: &Connection, id: i64) -> Result<Vec<i64>> {
    let mut st = c.prepare("SELECT DISTINCT source_id FROM archive WHERE password_id = ?1")?;
    let sources = st
        .query_map([id], |r| r.get(0))?
        .collect::<rusqlite::Result<Vec<i64>>>()?;
    c.execute(
        "UPDATE archive SET password_id = NULL, fingerprint = x'' WHERE password_id = ?1",
        [id],
    )?;
    Ok(sources)
}

/// What a password opened, by title: the items whose files are inside those archives.
pub fn opened_items(c: &Connection, id: i64) -> Result<Vec<String>> {
    let mut st = c.prepare(
        "SELECT DISTINCT coalesce(i.title, f.path) FROM archive a
         JOIN file f ON f.source_id = a.source_id AND substr(f.path, 1, length(a.path) + 2) = a.path || '//'
         LEFT JOIN item i ON i.id = f.item_id
         WHERE a.password_id = ?1 ORDER BY 1",
    )?;
    let rows = st.query_map([id], |r| r.get(0))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// A locked archive waiting for a password.
#[derive(Clone, Debug, PartialEq)]
pub struct Locked {
    pub source_id: i64,
    /// Relative to the folder.
    pub path: String,
    /// The folder's root.
    pub root: String,
    pub kind: String,
}

pub fn locked(c: &Connection) -> Result<Vec<Locked>> {
    let mut st = c.prepare(
        "SELECT a.source_id, a.path, coalesce(s.root, ''), s.kind FROM archive a
         JOIN source s ON s.id = a.source_id
         WHERE a.state = 'locked' AND a.password_id IS NULL ORDER BY a.source_id, a.path",
    )?;
    let rows = st.query_map([], |r| {
        Ok(Locked {
            source_id: r.get(0)?,
            path: r.get(1)?,
            root: r.get(2)?,
            kind: r.get(3)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// A password opened the archive: remember it, and have the next scan open the archive again.
pub fn opened_with(c: &Connection, source: i64, path: &str, password: i64) -> Result<()> {
    c.execute(
        "UPDATE archive SET password_id = ?3, fingerprint = x'' WHERE source_id = ?1 AND path = ?2",
        params![source, path, password],
    )?;
    Ok(())
}

/// The passwords the archives of a folder remember: (archive path, password id).
pub fn remembered(c: &Connection, source: i64) -> Result<Vec<(String, i64)>> {
    let mut st = c.prepare(
        "SELECT path, password_id FROM archive WHERE source_id = ?1 AND password_id IS NOT NULL",
    )?;
    let rows = st.query_map([source], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Library;

    fn row(path: &str, state: State) -> ArchiveRow {
        ArchiveRow {
            path: path.into(),
            format: "rar".into(),
            state,
            reason: (state != State::Ok).then(|| "why".into()),
            parts: 3,
            missing: if state == State::Incomplete {
                vec!["a.r01".into(), "a.r02".into()]
            } else {
                vec![]
            },
            fingerprint: vec![1, 2, 3],
            checked_at: 42,
            password_id: None,
        }
    }

    #[tokio::test]
    async fn rows_round_trip_and_settings_default() {
        let dir = tempfile::tempdir().unwrap();
        let lib = Library::open(&dir.path().join("lib.db")).unwrap();
        lib.write(|c| {
            assert!(thorough(c)?);
            assert!(skip_damaged(c)?);
            crate::copies::set_setting(c, SCAN_DEPTH, Some("quick"))?;
            crate::copies::set_setting(c, SKIP_DAMAGED, Some("0"))?;
            assert!(!thorough(c)?);
            assert!(!skip_damaged(c)?);
            let src = crate::LOCAL_SOURCE_ID;
            replace(
                c,
                src,
                &[row("a.rar", State::Incomplete), row("b.zip", State::Ok)],
            )?;
            let all = of_source(c, src)?;
            assert_eq!(all.len(), 2);
            assert_eq!(all["a.rar"], row("a.rar", State::Incomplete));
            let att = attention(c, src)?;
            assert_eq!(att.len(), 1);
            assert_eq!(att[0].missing, vec!["a.r01", "a.r02"]);
            replace(c, src, &[row("b.zip", State::Damaged)])?;
            assert_eq!(attention(c, src)?[0].path, "b.zip");
            Ok(())
        })
        .await
        .unwrap();
    }
}
