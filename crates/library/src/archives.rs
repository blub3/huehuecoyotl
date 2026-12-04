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

/// The `setting` keys of the archive options (their tab in Settings comes with issue #206).
pub const SCAN_DEPTH: &str = "archive_scan_depth";
pub const SKIP_DAMAGED: &str = "archive_skip_damaged";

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
}

/// Scan depth Thorough (the default): the headers of every part are read.
pub fn thorough(c: &Connection) -> Result<bool> {
    Ok(crate::copies::setting(c, SCAN_DEPTH)?.as_deref() != Some("quick"))
}

/// Skip damaged archives (default on).
pub fn skip_damaged(c: &Connection) -> Result<bool> {
    Ok(crate::copies::setting(c, SKIP_DAMAGED)?.as_deref() != Some("0"))
}

/// The archives of a library folder, by path.
pub fn of_source(c: &Connection, source: i64) -> Result<HashMap<String, ArchiveRow>> {
    let mut st = c.prepare(
        "SELECT path, format, state, reason, parts, missing, fingerprint, checked_at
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
        "INSERT INTO archive(source_id, path, format, state, reason, parts, missing, fingerprint, checked_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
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
            a.checked_at
        ])?;
    }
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
