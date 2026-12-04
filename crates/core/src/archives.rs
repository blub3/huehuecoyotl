//! Files inside archives (issues #205, #206): one [`ArchiveLayer`] per library folder, under
//! playback, the media probe and Save, so an archive opened once stays open for the next read;
//! the passwords for encrypted archives (Settings → Archives); and how an item's archive is
//! stored, for the media page (issue #207).
//!
//! Passwords live in the system keystore (`archive-password:<id>`); the database keeps their
//! labels and which archive each one opened. They never go to logs or the diagnostics export.

use std::collections::{BTreeSet, HashMap};
use std::sync::Arc;

use huehuecoyotl_library::archives::{self, PasswordRow};
use huehuecoyotl_library::{catalog, copies, jobs};
use huehuecoyotl_vfs::archive::{archive_set, password_opens, split_archive_path};
use huehuecoyotl_vfs::{ArchiveLayer, ArchiveOptions, LocalSource, Source, VPath};
use serde_json::{Value, json};

use crate::library::enqueue_scan;
use crate::{CResult, CoreError, ErrorKind, Inner, secrets};

/// The job that tries the stored passwords on locked archives (low priority, one at a time).
pub(crate) const MATCH_JOB: &str = "archive_passwords";

/// An archive's path in its source, as the library's absolute paths are built.
fn in_source(root: Option<&str>, rel: &str) -> VPath {
    match root {
        Some(r) => VPath::new(format!("{r}/{rel}")),
        None => VPath::new(rel),
    }
}

async fn load_password(reference: String) -> String {
    tokio::task::spawn_blocking(move || secrets::load_password(&reference))
        .await
        .unwrap_or_default()
}

impl Inner {
    /// The folder's source with its archives readable, kept while its connection lasts.
    pub(crate) async fn archive_source(self: &Arc<Self>, id: i64) -> CResult<Arc<ArchiveLayer>> {
        let row = self
            .lib
            .read(move |c| catalog::source(c, id))
            .await?
            .ok_or_else(|| CoreError::new(ErrorKind::NotFound, format!("source {id}")))?;
        let raw: Option<Arc<dyn Source>> = if row.kind == "local" {
            None
        } else {
            Some(self.remote_source(id).await?)
        };
        if let Some(l) = self.archive_layers.lock().unwrap().get(&id) {
            // A new connection (the old one dropped) gets a new layer.
            let same = match &raw {
                None => true,
                Some(r) => Arc::ptr_eq(l.inner(), r),
            };
            if same {
                return Ok(l.clone());
            }
        }
        let (buffer_mb, remembered) = self
            .lib
            .read(move |c| Ok((archives::buffer_mb(c)?, archives::remembered(c, id)?)))
            .await?;
        let src = raw.unwrap_or_else(|| Arc::new(LocalSource));
        let options = ArchiveOptions {
            buffer_bytes: buffer_mb as usize * (1 << 20),
            ..ArchiveOptions::default()
        };
        let layer = Arc::new(ArchiveLayer::new(src, options));
        // Issue #206: the passwords that opened this folder's archives.
        for (path, pid) in remembered {
            let pw = load_password(archives::credential_ref(pid)).await;
            if !pw.is_empty() {
                layer.set_password(&in_source(row.root.as_deref(), &path), Some(pw));
            }
        }
        self.archive_layers
            .lock()
            .unwrap()
            .insert(id, layer.clone());
        Ok(layer)
    }

    /// After a scan, or when passwords change: archives are opened again at their next read.
    pub(crate) fn forget_archives(&self, id: i64) {
        self.archive_layers.lock().unwrap().remove(&id);
    }

    /// The passwords the archives of a folder remember, by id, for its scan.
    pub(crate) async fn remembered_passwords(&self, id: i64) -> HashMap<i64, String> {
        let ids = self
            .lib
            .read(move |c| archives::remembered(c, id))
            .await
            .unwrap_or_default();
        let mut out = HashMap::new();
        for (_, pid) in ids {
            if let std::collections::hash_map::Entry::Vacant(e) = out.entry(pid) {
                e.insert(load_password(archives::credential_ref(pid)).await);
            }
        }
        out
    }
}

/// Queue the matching job when there are locked archives and passwords to try.
pub(crate) async fn enqueue_matching(inner: &Arc<Inner>) {
    let r = inner
        .lib
        .write(|c| {
            let due = !archives::locked(c)?.is_empty() && !archives::passwords(c)?.is_empty();
            // Not deduplicated against a running job: it may have read the passwords before
            // the one just added. One waiting job is enough.
            let waiting: bool = c.query_row(
                "SELECT EXISTS(SELECT 1 FROM job WHERE kind = ?1 AND state = 'queued')",
                [MATCH_JOB],
                |r| r.get(0),
            )?;
            if due && !waiting {
                jobs::enqueue(c, MATCH_JOB, "{}", jobs::priority::BACKGROUND, None)?;
            }
            Ok(due)
        })
        .await;
    match r {
        Ok(true) => inner.wake.notify_waiters(),
        Ok(false) => {}
        Err(e) => tracing::error!("queueing the archive password job failed: {e}"),
    }
}

/// The matching job: each locked archive is tried with every stored password, using the
/// format's own check ([`password_opens`]). A password that opens one is remembered for it, and
/// its folder is scanned again.
pub(crate) async fn run_matching(inner: &Arc<Inner>) -> Result<(), String> {
    let (locked, rows) = inner
        .lib
        .read(|c| Ok((archives::locked(c)?, archives::passwords(c)?)))
        .await
        .map_err(|e| e.to_string())?;
    if locked.is_empty() || rows.is_empty() {
        return Ok(());
    }
    let mut passwords = Vec::new();
    for r in &rows {
        let pw = load_password(r.credential_ref.clone()).await;
        if !pw.is_empty() {
            passwords.push((r.id, pw));
        }
    }
    tracing::debug!(
        archives = locked.len(),
        passwords = passwords.len(),
        "archive passwords: trying"
    );
    let mut rescan = BTreeSet::new();
    for l in locked {
        let src = match inner.background_source(l.source_id, &l.kind).await {
            Ok(s) => s,
            Err(e) => {
                // Offline: tried again with the next scan.
                tracing::debug!(archive = %l.path, "archive passwords: source not reached: {e}");
                continue;
            }
        };
        let root = (!l.root.is_empty()).then_some(l.root.as_str());
        let first = in_source(root, &l.path);
        let dir = first.parent().unwrap_or_else(|| VPath::new("/"));
        let set = match src.list(&dir).await {
            Ok(siblings) => archive_set(&first, &siblings),
            Err(e) => Err(e),
        };
        let set = match set {
            Ok(s) => s,
            Err(e) => {
                tracing::debug!(archive = %l.path, "archive passwords: parts not found: {e}");
                continue;
            }
        };
        for (id, pw) in &passwords {
            match password_opens(src.clone(), set.clone(), pw).await {
                Ok(true) => {
                    let (s, p, id) = (l.source_id, l.path.clone(), *id);
                    inner
                        .lib
                        .write(move |c| archives::opened_with(c, s, &p, id))
                        .await
                        .map_err(|e| e.to_string())?;
                    tracing::info!(source = l.source_id, archive = %l.path, password = id, "archive opened by a stored password");
                    rescan.insert(l.source_id);
                    break;
                }
                Ok(false) => {
                    tracing::debug!(archive = %l.path, password = id, "archive passwords: no match")
                }
                Err(e) => {
                    tracing::warn!(archive = %l.path, "trying passwords stopped: {e}");
                    break;
                }
            }
        }
    }
    for s in rescan {
        inner.forget_archives(s);
        enqueue_scan(inner, s, jobs::priority::BACKGROUND).await;
    }
    inner.mark_changed();
    Ok(())
}

fn password_json(p: &PasswordRow) -> Value {
    json!({ "id": p.id, "label": p.label, "opens": p.opens })
}

/// Settings → Archives: the passwords (without the passwords) and the options.
async fn overview(inner: &Arc<Inner>) -> CResult<Value> {
    let (rows, buffer, thorough, skip) = inner
        .lib
        .read(|c| {
            Ok((
                archives::passwords(c)?,
                archives::buffer_mb(c)?,
                archives::thorough(c)?,
                archives::skip_damaged(c)?,
            ))
        })
        .await?;
    Ok(json!({
        "passwords": rows.iter().map(password_json).collect::<Vec<_>>(),
        "bufferMb": buffer,
        "bufferMin": archives::BUFFER_MB_RANGE.start(),
        "bufferMax": archives::BUFFER_MB_RANGE.end(),
        "scanDepth": if thorough { "thorough" } else { "quick" },
        "skipDamaged": skip,
    }))
}

/// Store a password in the keystore; a warning when it lasts only until the app closes.
async fn store(reference: String, password: String) -> Option<String> {
    tokio::task::spawn_blocking(move || secrets::store_password(&reference, &password))
        .await
        .ok()
        .and_then(Result::err)
}

/// Issue #207: the archive a file lies in, with its folder: (source, archive row, the archive's
/// first part and the path inside it), or `None` for a file that is not in an archive.
async fn archive_of_file(
    inner: &Arc<Inner>,
    file_id: i64,
) -> CResult<Option<(catalog::SourceRow, archives::ArchiveRow, VPath, VPath)>> {
    inner
        .lib
        .read(move |c| {
            let f: Option<(i64, String)> = c
                .query_row(
                    "SELECT source_id, path FROM file WHERE id = ?1",
                    [file_id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .ok();
            let Some((sid, path)) = f else {
                return Ok(None);
            };
            let Some(src) = catalog::source(c, sid)? else {
                return Ok(None);
            };
            // File and archive paths are relative to the folder, like in the scan.
            let full = in_source(src.root.as_deref(), &path);
            let Some((first, inside)) = split_archive_path(&full) else {
                return Ok(None);
            };
            let row = archives::of_source(c, sid)?
                .into_values()
                .find(|a| in_source(src.root.as_deref(), &a.path) == first);
            Ok(row.map(|r| (src, r, first, inside)))
        })
        .await
        .map_err(Into::into)
}

/// How long the media page waits for a share before it shows what the library knows.
const INFO_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(8);

/// Issue #207: the archive of a file for the media page: its parts (names and sizes when the
/// folder can be read, else only their number), what is missing, the last check, and whether
/// the file is stored or compressed inside. `null` for a file that is not in an archive.
async fn archive_info(inner: &Arc<Inner>, file_id: i64) -> CResult<Value> {
    let Some((src, row, first, inside)) = archive_of_file(inner, file_id).await? else {
        return Ok(json!({ "fileId": file_id, "inArchive": false }));
    };
    let thorough = inner.lib.read(archives::thorough).await?;
    let id = src.id;
    let kind = src.kind.clone();
    let inner2 = inner.clone();
    let first2 = first.clone();
    let live = tokio::time::timeout(INFO_TIMEOUT, async move {
        let s = inner2.background_source(id, &kind).await.ok()?;
        let dir = first2.parent().unwrap_or_else(|| VPath::new("/"));
        let siblings = s.list(&dir).await.ok()?;
        let set = archive_set(&first2, &siblings).ok()?;
        let parts: Vec<Value> = set
            .parts
            .iter()
            .map(|p| {
                let name = p.file_name().to_string();
                let size = siblings
                    .iter()
                    .find(|e| e.name == name)
                    .map_or(0, |e| e.size);
                json!({ "name": name, "size": size })
            })
            .collect();
        Some(parts)
    })
    .await
    .ok()
    .flatten();
    // Stored or compressed: only from an archive that opens (a locked or broken one is not
    // opened again here).
    let mut stored = Value::Null;
    let mut encrypted = Value::Null;
    if row.state == archives::State::Ok {
        let layer = tokio::time::timeout(INFO_TIMEOUT, async {
            let layer = inner.archive_source(id).await.ok()?;
            layer.archive(&first).await.ok()
        })
        .await
        .ok()
        .flatten();
        if let Some(a) = layer
            && let Some(e) = a.entries().into_iter().find(|e| e.path == inside)
        {
            stored = json!(!e.compressed);
            encrypted = json!(e.encrypted);
        }
    }
    let state = row.state.as_str();
    Ok(json!({
        "fileId": file_id,
        "inArchive": true,
        "name": first.file_name(),
        "format": row.format,
        "state": state,
        "reason": row.reason,
        "partCount": row.parts as usize + row.missing.len(),
        "found": row.parts,
        "missing": row.missing,
        "parts": live,
        "checkedAt": row.checked_at,
        "thorough": thorough,
        "stored": stored,
        "encrypted": encrypted,
    }))
}

/// Issue #207: Check again: the archive is opened again at the folder's next scan, queued now.
async fn recheck(inner: &Arc<Inner>, file_id: i64) -> CResult<()> {
    let Some((src, row, _, _)) = archive_of_file(inner, file_id).await? else {
        return Ok(());
    };
    let (sid, path) = (src.id, row.path);
    inner
        .lib
        .write(move |c| archives::check_again(c, sid, &path))
        .await?;
    inner.forget_archives(sid);
    enqueue_scan(inner, sid, jobs::priority::USER).await;
    Ok(())
}

/// The archives a password opened lose it: drop their layers and scan their folders again.
async fn rescan(inner: &Arc<Inner>, sources: Vec<i64>) {
    for s in sources {
        inner.forget_archives(s);
        enqueue_scan(inner, s, jobs::priority::BACKGROUND).await;
    }
}

/// Issue #206: Settings → Archives through `library_call`. `archives`, `archiveSettings`
/// {bufferMb, scanDepth, skipDamaged}, `archivePasswordAdd` {label, password},
/// `archivePasswordEdit` {id, label, password?}, `archivePassword` {id} (to show it),
/// `archivePasswordRemovePreview` {id} and `archivePasswordRemove` {id}; for the media page
/// (issue #207) `archiveInfo` {fileId} and `archiveRecheck` {fileId}.
pub(crate) async fn action(
    inner: &Arc<Inner>,
    name: &str,
    args: &Value,
) -> CResult<Option<(&'static str, Value)>> {
    let id = args["id"].as_i64().unwrap_or(0);
    let bad = |m: &str| CoreError::new(ErrorKind::Unsupported, m);
    Ok(Some(match name {
        "archives" => ("archives", overview(inner).await?),
        // Issue #207: the media page.
        "archiveInfo" => {
            let file = args["fileId"].as_i64().unwrap_or(0);
            ("archiveInfo", archive_info(inner, file).await?)
        }
        "archiveRecheck" => {
            let file = args["fileId"].as_i64().unwrap_or(0);
            recheck(inner, file).await?;
            let mut v = archive_info(inner, file).await?;
            v["checking"] = json!(true);
            ("archiveInfo", v)
        }
        "archiveSettings" => {
            let buffer = args["bufferMb"].as_u64();
            if let Some(b) = buffer
                && !archives::BUFFER_MB_RANGE.contains(&(b as u32))
            {
                return Err(bad("The buffer must be 16 to 1024 MB."));
            }
            let depth = args["scanDepth"].as_str().map(str::to_string);
            if depth
                .as_deref()
                .is_some_and(|d| d != "quick" && d != "thorough")
            {
                return Err(bad("unknown scan depth"));
            }
            let skip = args["skipDamaged"].as_bool();
            inner
                .lib
                .write(move |c| {
                    if let Some(b) = buffer {
                        copies::set_setting(c, archives::BUFFER_MB, Some(&b.to_string()))?;
                    }
                    if let Some(d) = depth {
                        copies::set_setting(c, archives::SCAN_DEPTH, Some(&d))?;
                    }
                    if let Some(s) = skip {
                        copies::set_setting(
                            c,
                            archives::SKIP_DAMAGED,
                            Some(if s { "1" } else { "0" }),
                        )?;
                    }
                    Ok(())
                })
                .await?;
            if buffer.is_some() {
                // New readers use the new size.
                inner.archive_layers.lock().unwrap().clear();
            }
            ("archives", overview(inner).await?)
        }
        "archivePasswordAdd" => {
            let password = args["password"].as_str().unwrap_or("").to_string();
            if password.is_empty() {
                return Err(bad("Please enter a password."));
            }
            let label = args["label"].as_str().unwrap_or("").trim().to_string();
            let now = crate::library::now_s();
            let row = inner
                .lib
                .write(move |c| archives::add_password(c, &label, now))
                .await?;
            let warning = store(row.credential_ref, password).await;
            // A new password retries every locked archive.
            enqueue_matching(inner).await;
            let mut v = overview(inner).await?;
            v["warning"] = json!(warning);
            ("archives", v)
        }
        "archivePasswordEdit" => {
            let label = args["label"].as_str().unwrap_or("").trim().to_string();
            let password = args["password"].as_str().unwrap_or("").to_string();
            let sources = inner
                .lib
                .write(move |c| {
                    archives::set_label(c, id, &label)?;
                    if password.is_empty() {
                        Ok(Vec::new())
                    } else {
                        archives::forget_password(c, id)
                    }
                })
                .await?;
            let mut warning = None;
            if let Some(pw) = args["password"].as_str().filter(|p| !p.is_empty()) {
                warning = store(archives::credential_ref(id), pw.to_string()).await;
                rescan(inner, sources).await;
                enqueue_matching(inner).await;
            }
            let mut v = overview(inner).await?;
            v["warning"] = json!(warning);
            ("archives", v)
        }
        "archivePassword" => {
            let pw = load_password(archives::credential_ref(id)).await;
            ("archivePassword", json!({ "id": id, "password": pw }))
        }
        "archivePasswordRemovePreview" => {
            let items = inner
                .lib
                .read(move |c| archives::opened_items(c, id))
                .await?;
            (
                "archivePasswordRemovePreview",
                json!({ "id": id, "items": items }),
            )
        }
        "archivePasswordRemove" => {
            let sources = inner
                .lib
                .write(move |c| archives::remove_password(c, id))
                .await?;
            let reference = archives::credential_ref(id);
            let _ = tokio::task::spawn_blocking(move || secrets::delete_password(&reference)).await;
            rescan(inner, sources).await;
            ("archives", overview(inner).await?)
        }
        _ => return Ok(None),
    }))
}
