//! Archives in library folders (issue #205, SPEC 6, *Archives*; music and audiobook folders since
//! issue #225): the scanner looks into them as into folders, checks split sets for missing and
//! broken parts, and remembers each archive's state so a damaged set is not opened again until
//! one of its files changes.

use std::collections::HashMap;
use std::sync::Arc;

use huehuecoyotl_library::archives::{ArchiveRow, State};
use huehuecoyotl_vfs::archive::{
    ArchiveSet, archive_path, archive_set, missing_parts, next_part_name, set_files,
};
use huehuecoyotl_vfs::{
    ArchiveFormat, ArchiveLayer, ArchiveOptions, ArchiveProblem, ArchiveSource, Entry, MediaKind,
    Source, VPath, media_kind,
};

/// An archive found in a library folder: the file it opens by and that folder's entries.
pub(crate) struct Found {
    /// Relative to the library folder.
    pub rel: String,
    pub first: VPath,
    pub siblings: Arc<Vec<Entry>>,
}

/// Which files of an archive a scan takes: by the folder's content type.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Want {
    Video,
    /// Audio files and sidecar covers.
    Music,
    /// Audio files, covers and the metadata files of audiobooks.
    Books,
}

impl Want {
    fn takes(self, name: &str) -> bool {
        match self {
            Want::Video => media_kind(name) == MediaKind::Video,
            Want::Music => crate::music::is_audio(name) || crate::music::is_cover(name),
            Want::Books => {
                crate::audiobooks::is_book_audio(name) || crate::audiobooks::is_meta_file(name)
            }
        }
    }

    /// The files the folder plays, as opposed to covers and metadata.
    fn plays(self, name: &str) -> bool {
        match self {
            Want::Video => media_kind(name) == MediaKind::Video,
            Want::Music => crate::music::is_audio(name),
            Want::Books => crate::audiobooks::is_book_audio(name),
        }
    }
}

/// A file inside an archive that the scan takes, as the scan sees it.
pub(crate) struct Inside {
    /// `archive rel` + `//` + the path inside, relative to the library folder.
    pub rel: String,
    pub path: VPath,
    pub size: u64,
    pub mtime: i64,
}

#[derive(Default)]
pub(crate) struct Outcome {
    pub inside: Vec<Inside>,
    /// The state of every archive found, to record.
    pub rows: Vec<ArchiveRow>,
    /// Archives not read this time whose files in the library stay as they are (unchanged and
    /// fine, or not readable right now): their relative paths with the `//`.
    pub keep: Vec<String>,
}

fn format_name(f: ArchiveFormat) -> &'static str {
    match f {
        ArchiveFormat::Zip => "zip",
        ArchiveFormat::Tar => "tar",
        ArchiveFormat::TarGz => "tar.gz",
        ArchiveFormat::Rar => "rar",
        ArchiveFormat::SevenZ => "7z",
    }
}

/// FNV-1a over the names, sizes and times of the set's files, and the scan depth: any change
/// to a part (or a part arriving) checks the set again.
fn set_fingerprint(first: &VPath, siblings: &[Entry], thorough: bool) -> Vec<u8> {
    let mut files: Vec<&Entry> = set_files(first, siblings);
    files.sort_by(|a, b| a.name.cmp(&b.name));
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    let mut eat = |b: &[u8]| {
        for x in b {
            h ^= u64::from(*x);
            h = h.wrapping_mul(0x0100_0000_01b3);
        }
    };
    eat(&[u8::from(thorough)]);
    for f in files {
        eat(f.name.as_bytes());
        eat(&[0]);
        eat(&f.size.to_le_bytes());
        eat(&f.mtime.to_le_bytes());
    }
    h.to_le_bytes().to_vec()
}

/// The name the parser reads for a file inside an archive: the archive's name without its
/// archive extensions stands for a folder (`Heat (1995).zip//Heat.mkv` reads as
/// `Heat (1995)/Heat.mkv`), except where it only repeats the file's own name, as scene
/// releases do (`Release.2026/rls-1080p.rar//rls-1080p.mkv` reads as `Release.2026/rls-1080p.mkv`,
/// like the unpacked file would).
pub(crate) fn parse_name(rel: &str) -> String {
    let Some((archive, inner)) = rel.split_once(huehuecoyotl_vfs::archive::ARCHIVE_SEP) else {
        return rel.to_string();
    };
    let (dir, name) = match archive.rsplit_once('/') {
        Some((d, n)) => (Some(d), n),
        None => (None, archive),
    };
    let mut stem = name.to_string();
    loop {
        let lower = stem.to_ascii_lowercase();
        let Some((head, ext)) = lower.rsplit_once('.') else {
            break;
        };
        let archive_ext = matches!(ext, "rar" | "zip" | "7z" | "tar" | "gz" | "tgz")
            || (ext.len() == 3 && ext.bytes().all(|b| b.is_ascii_digit()))
            || ext
                .strip_prefix("part")
                .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()));
        if !archive_ext || head.is_empty() {
            break;
        }
        stem.truncate(head.len());
    }
    let file_stem = inner.rsplit_once('.').map_or(inner, |(s, _)| s);
    let level = if file_stem.eq_ignore_ascii_case(&stem) {
        String::new()
    } else {
        format!("{stem}/")
    };
    match dir {
        Some(d) => format!("{d}/{level}{inner}"),
        None => format!("{level}{inner}"),
    }
}

fn row(a: &Found, set: Option<&ArchiveSet>, fp: &[u8], now: i64) -> ArchiveRow {
    ArchiveRow {
        path: a.rel.clone(),
        format: set
            .map(|s| format_name(s.format))
            .unwrap_or("unknown")
            .to_string(),
        state: State::Ok,
        reason: None,
        parts: set.map_or(1, |s| s.parts.len() as u32),
        missing: Vec::new(),
        fingerprint: fp.to_vec(),
        checked_at: now,
        password_id: None,
    }
}

/// What the last scan knew of a folder's archives, and the archive settings.
pub(crate) struct Known {
    prior: HashMap<String, ArchiveRow>,
    thorough: bool,
    skip_damaged: bool,
}

impl Known {
    pub(crate) async fn load(
        lib: &huehuecoyotl_library::Library,
        source_id: i64,
    ) -> Result<Self, crate::scan::ScanError> {
        Ok(lib
            .read(move |c| {
                use huehuecoyotl_library::archives as a;
                Ok(Known {
                    prior: a::of_source(c, source_id)?,
                    thorough: a::thorough(c)?,
                    skip_damaged: a::skip_damaged(c)?,
                })
            })
            .await?)
    }
}

/// Look into the archives found. `layer` keeps the archives opened here, so new files can be
/// fingerprinted without opening them again.
pub(crate) async fn scan(
    src: &Arc<dyn Source>,
    layer: &ArchiveLayer,
    found: &[Found],
    known: &Known,
    passwords: &HashMap<i64, String>,
    want: Want,
) -> Outcome {
    let (prior, thorough, skip_damaged) = (&known.prior, known.thorough, known.skip_damaged);
    let now = crate::scan::now_ms() / 1000;
    let mut out = Outcome::default();
    for a in found {
        let keep_prefix = format!("{}{}", a.rel, huehuecoyotl_vfs::archive::ARCHIVE_SEP);
        let fp = set_fingerprint(&a.first, &a.siblings, thorough);
        if let Some(p) = prior.get(&a.rel)
            && p.fingerprint == fp
        {
            let again = match p.state {
                State::Ok => {
                    out.keep.push(keep_prefix.clone());
                    false
                }
                // Tried again when a password is added (issue #206).
                State::Locked => false,
                State::Incomplete | State::Damaged => !skip_damaged,
            };
            if !again {
                out.rows.push(p.clone());
                continue;
            }
        }
        let set = match archive_set(&a.first, &a.siblings) {
            Ok(s) => s,
            Err(e) => {
                tracing::warn!(archive = %a.rel, "not an archive after all: {e}");
                continue;
            }
        };
        let mut r = row(a, Some(&set), &fp, now);
        // Completeness by name first: a gap between parts is seen without opening anything.
        let missing = missing_parts(&a.first, &a.siblings);
        if !missing.is_empty() {
            r.state = State::Incomplete;
            r.reason = Some(format!("{} part(s) missing", missing.len()));
            r.missing = missing;
            out.rows.push(r);
            continue;
        }
        // Issue #206: the password that opened it before (found by the matching job).
        let remembered = prior
            .get(&a.rel)
            .and_then(|p| p.password_id)
            .and_then(|id| passwords.get(&id).map(|pw| (id, pw.clone())));
        r.password_id = remembered.as_ref().map(|(id, _)| *id);
        let options = ArchiveOptions {
            first_part_only: !thorough,
            password: remembered.map(|(_, pw)| pw),
            ..ArchiveOptions::default()
        };
        match ArchiveSource::open_set(src.clone(), set.clone(), options).await {
            Ok(archive) => {
                let archive = Arc::new(archive);
                let mut locked = false;
                for e in archive.entries() {
                    if !want.takes(e.path.file_name()) {
                        continue;
                    }
                    // Only what the folder plays decides Locked: an encrypted cover alone
                    // does not.
                    locked |= want.plays(e.path.file_name())
                        && e.unsupported.as_deref() == Some("encrypted");
                    let inner = e.path.as_str().trim_start_matches('/');
                    out.inside.push(Inside {
                        rel: format!("{keep_prefix}{inner}"),
                        path: archive_path(&a.first, &e.path),
                        size: e.size,
                        mtime: archive.stat(&e.path).await.map_or(0, |s| s.mtime),
                    });
                }
                if locked {
                    r.state = State::Locked;
                    r.reason = Some("a password is needed".into());
                    r.password_id = None;
                }
                layer.insert(a.first.clone(), archive);
            }
            Err(e) => match ArchiveProblem::of(&e) {
                Some(ArchiveProblem::Incomplete(why)) => {
                    r.state = State::Incomplete;
                    if why.ends_with("is missing") {
                        r.missing = next_part_name(&a.first, set.parts.len())
                            .into_iter()
                            .collect();
                    }
                    r.reason = Some(why);
                }
                Some(ArchiveProblem::Damaged(why)) => {
                    r.state = State::Damaged;
                    r.reason = Some(why);
                }
                Some(ArchiveProblem::Locked(why)) => {
                    r.state = State::Locked;
                    r.reason = Some(why);
                    r.password_id = None;
                }
                None => {
                    // The source, not the archive: keep what the library has and check later.
                    tracing::warn!(archive = %a.rel, "archive not readable right now: {e}");
                    out.keep.push(keep_prefix);
                    if let Some(p) = prior.get(&a.rel) {
                        out.rows.push(p.clone());
                    }
                    continue;
                }
            },
        }
        if r.state != State::Ok {
            tracing::info!(archive = %a.rel, state = r.state.as_str(), reason = ?r.reason, "archive needs attention");
        }
        out.rows.push(r);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_for_the_parser() {
        assert_eq!(
            parse_name("Movies/Alien.1979.part1.rar//Alien.mkv"),
            "Movies/Alien.1979/Alien.mkv"
        );
        assert_eq!(
            parse_name("Heat (1995).zip//Heat.mkv"),
            "Heat (1995)/Heat.mkv"
        );
        assert_eq!(parse_name("a/b.tar.gz//c/d.mkv"), "a/b/c/d.mkv");
        assert_eq!(parse_name("Ronin.1998.zip.001//x.mkv"), "Ronin.1998/x.mkv");
        assert_eq!(
            parse_name("Ronin (1998).7z.001//x.mkv"),
            "Ronin (1998)/x.mkv"
        );
        assert_eq!(parse_name("Movies/Alien.mkv"), "Movies/Alien.mkv");
        assert_eq!(
            parse_name("Movies/Release.2026.1080p-GRP/grp-rls-1080p.rar//grp-rls-1080p.mkv"),
            "Movies/Release.2026.1080p-GRP/grp-rls-1080p.mkv",
            "a name that only repeats the file's is no folder"
        );
    }

    /// Issue #212: a scene episode reads the same packed and unpacked.
    #[test]
    fn scene_episode_inside_an_archive() {
        use crate::parse::{Kind, parse};
        let dir = "TV-Shows/Show.S06E01.Episode.Title.German.DL.1080p.BluRay.x264-GRP";
        let packed = parse(&parse_name(&format!(
            "{dir}/grp-show.s06e01-1080p.rar//grp-show.s06e01-1080p.mkv"
        )));
        let plain = parse(&format!("{dir}/grp-show.s06e01-1080p.mkv"));
        assert_eq!(packed, plain);
        assert_eq!(
            (
                packed.kind,
                packed.title.as_str(),
                packed.season,
                packed.episodes
            ),
            (Kind::Episode, "Show", Some(6), vec![1])
        );
        assert_eq!(packed.show_title.as_deref(), Some("Show"));
    }
}
