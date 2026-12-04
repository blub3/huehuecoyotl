//! The parts of an archive read as one stream, and which file names belong to which archive.

use std::sync::Arc;

use crate::{Entry, Result, Source, VPath, VfsError};

/// The largest single read sent to the source.
const MAX_READ: u64 = 1 << 20;

/// The parts of an archive, in order, read as one stream across part boundaries.
pub(crate) struct Parts {
    src: Arc<dyn Source>,
    paths: Vec<VPath>,
    starts: Vec<u64>,
    total: u64,
}

impl Parts {
    pub(crate) async fn open(src: Arc<dyn Source>, paths: Vec<VPath>) -> Result<Self> {
        let mut starts = Vec::with_capacity(paths.len());
        let mut total = 0u64;
        for p in &paths {
            starts.push(total);
            total += src.stat(p).await?.size;
        }
        Ok(Self {
            src,
            paths,
            starts,
            total,
        })
    }

    pub(crate) fn total(&self) -> u64 {
        self.total
    }

    pub(crate) fn count(&self) -> usize {
        self.paths.len()
    }

    /// Where part `i` (a disk number of a spanned ZIP) starts in the stream.
    pub(crate) fn start_of(&self, i: usize) -> Result<u64> {
        self.starts
            .get(i)
            .copied()
            .ok_or_else(|| VfsError::NotFound(format!("part {} of the archive", i + 1)))
    }

    /// Up to `len` bytes from `off`; fewer only at the end of the stream.
    pub(crate) async fn read(&self, off: u64, len: usize) -> Result<Vec<u8>> {
        let end = (off + len as u64).min(self.total);
        let mut out = Vec::with_capacity(end.saturating_sub(off) as usize);
        let mut pos = off;
        while pos < end {
            let i = match self.starts.binary_search(&pos) {
                Ok(i) => i,
                Err(i) => i - 1,
            };
            let part_end = self.starts.get(i + 1).copied().unwrap_or(self.total);
            let n = (end.min(part_end) - pos).min(MAX_READ);
            let got = self
                .src
                .read_at(&self.paths[i], pos - self.starts[i], n as u32)
                .await?;
            if got.is_empty() {
                return Err(VfsError::Internal(format!(
                    "{} is shorter than it was",
                    self.paths[i]
                )));
            }
            pos += got.len() as u64;
            out.extend_from_slice(&got);
        }
        Ok(out)
    }

    /// Exactly `len` bytes from `off`, or an error naming the damage.
    pub(crate) async fn read_exact(&self, off: u64, len: usize) -> Result<Vec<u8>> {
        let b = self.read(off, len).await?;
        if b.len() < len {
            return Err(damaged("it ends early"));
        }
        Ok(b)
    }
}

pub(crate) fn damaged(why: &str) -> VfsError {
    VfsError::Internal(format!("damaged archive: {why}"))
}

/// The archive formats read without unpacking (issue #202).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ArchiveFormat {
    Zip,
    Tar,
    TarGz,
    Rar,
}

/// What a file name is: the file an archive is opened by, another part of one, or neither.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ArchiveRole {
    /// Open the archive by this file (`.zip`, `.tar`, `.tar.gz`, `.tgz`, or the `.001` of
    /// such a file split into numbered pieces).
    First(ArchiveFormat),
    /// Another part of an archive (`.z01`, `.002` …): never scanned on its own.
    Part,
    None,
}

fn format_of(name: &str) -> Option<ArchiveFormat> {
    if name.ends_with(".zip") {
        Some(ArchiveFormat::Zip)
    } else if name.ends_with(".tar") {
        Some(ArchiveFormat::Tar)
    } else if name.ends_with(".tar.gz") || name.ends_with(".tgz") {
        Some(ArchiveFormat::TarGz)
    } else if name.ends_with(".rar") {
        Some(ArchiveFormat::Rar)
    } else {
        None
    }
}

/// `name.001` → (`name`, 1) for three or more digits.
fn numbered(name: &str) -> Option<(&str, u32)> {
    let (stem, num) = name.rsplit_once('.')?;
    (num.len() >= 3 && num.bytes().all(|b| b.is_ascii_digit()))
        .then(|| num.parse().ok().map(|n| (stem, n)))
        .flatten()
}

/// `name.part3.rar` → (`name`, 3, digits).
fn rar_part(name: &str) -> Option<(&str, u32, usize)> {
    let stem = name.strip_suffix(".rar")?;
    let (base, num) = stem.rsplit_once(".part")?;
    (!num.is_empty() && num.bytes().all(|b| b.is_ascii_digit()))
        .then(|| num.parse().ok().map(|n| (base, n, num.len())))
        .flatten()
}

/// `name.r00`, `name.s01` … (old RAR volume names).
fn old_rar_part(name: &str) -> bool {
    name.rsplit_once('.').is_some_and(|(_, ext)| {
        let b = ext.as_bytes();
        b.len() == 3
            && (b'r'..=b'z').contains(&b[0])
            && b[1].is_ascii_digit()
            && b[2].is_ascii_digit()
    })
}

/// `name.z01` → (`name`, 1).
fn spanned_part(name: &str) -> Option<(&str, u32)> {
    let (stem, ext) = name.rsplit_once('.')?;
    let num = ext.strip_prefix('z')?;
    (num.len() >= 2 && num.bytes().all(|b| b.is_ascii_digit()))
        .then(|| num.parse().ok().map(|n| (stem, n)))
        .flatten()
}

pub fn archive_role(name: &str) -> ArchiveRole {
    let lower = name.to_ascii_lowercase();
    if let Some((stem, n)) = numbered(&lower) {
        return match (format_of(stem), n) {
            (Some(f), 1) => ArchiveRole::First(f),
            (Some(_), _) => ArchiveRole::Part,
            (None, _) => ArchiveRole::None,
        };
    }
    if let Some((_, n, _)) = rar_part(&lower) {
        return if n <= 1 {
            ArchiveRole::First(ArchiveFormat::Rar)
        } else {
            ArchiveRole::Part
        };
    }
    if spanned_part(&lower).is_some() || old_rar_part(&lower) {
        return ArchiveRole::Part;
    }
    format_of(&lower).map_or(ArchiveRole::None, ArchiveRole::First)
}

/// The parts of one archive, in stream order.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ArchiveSet {
    pub format: ArchiveFormat,
    pub parts: Vec<VPath>,
    /// A spanned ZIP (`.z01` … `.zip`), whose offsets count from the start of each part. Pieces
    /// numbered `.001` … are cut from one file, so their offsets count from the first piece.
    pub spanned: bool,
}

/// The parts of the archive opened by `first`, found among `siblings` (the entries of its
/// folder). Parts after a gap are not included: the archive then reports what is missing.
pub fn archive_set(first: &VPath, siblings: &[Entry]) -> Result<ArchiveSet> {
    let name = first.file_name().to_string();
    let lower = name.to_ascii_lowercase();
    let ArchiveRole::First(format) = archive_role(&name) else {
        return Err(VfsError::Unsupported(format!("{name} is not an archive")));
    };
    let dir = first.parent().unwrap_or_else(|| VPath::new("/"));
    let find = |want: &str| {
        siblings
            .iter()
            .find(|e| !e.is_dir && e.name.to_ascii_lowercase() == want)
            .map(|e| dir.join(&e.name))
    };
    if let Some((stem, _)) = numbered(&lower) {
        let width = lower.len() - stem.len() - 1;
        let mut parts = vec![first.clone()];
        for n in 2.. {
            match find(&format!("{stem}.{n:0width$}")) {
                Some(p) => parts.push(p),
                None => break,
            }
        }
        return Ok(ArchiveSet {
            format,
            parts,
            spanned: false,
        });
    }
    if let Some((base, first_n, width)) = rar_part(&lower) {
        let mut parts = vec![first.clone()];
        for n in first_n + 1.. {
            match find(&format!("{base}.part{n:0width$}.rar")) {
                Some(p) => parts.push(p),
                None => break,
            }
        }
        return Ok(ArchiveSet {
            format,
            parts,
            spanned: false,
        });
    }
    if format == ArchiveFormat::Rar {
        // Old names: `name.rar`, then `name.r00` … `name.r99`, `name.s00` …
        let stem = &lower[..lower.len() - 4];
        let mut parts = vec![first.clone()];
        'letters: for letter in b'r'..=b'z' {
            for n in 0..100 {
                match find(&format!("{stem}.{}{n:02}", letter as char)) {
                    Some(p) => parts.push(p),
                    None => break 'letters,
                }
            }
        }
        return Ok(ArchiveSet {
            format,
            parts,
            spanned: false,
        });
    }
    let mut parts = Vec::new();
    if format == ArchiveFormat::Zip {
        let stem = &lower[..lower.len() - 4];
        for n in 1.. {
            match find(&format!("{stem}.z{n:02}")) {
                Some(p) => parts.push(p),
                None => break,
            }
        }
    }
    let spanned = !parts.is_empty();
    parts.push(first.clone());
    Ok(ArchiveSet {
        format,
        parts,
        spanned,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(name: &str) -> Entry {
        Entry {
            path: VPath::new(format!("/m/{name}")),
            name: name.into(),
            is_dir: false,
            size: 1,
            mtime: 0,
        }
    }

    #[test]
    fn roles() {
        use ArchiveFormat::*;
        assert_eq!(archive_role("Film.ZIP"), ArchiveRole::First(Zip));
        assert_eq!(archive_role("a.tar"), ArchiveRole::First(Tar));
        assert_eq!(archive_role("a.tgz"), ArchiveRole::First(TarGz));
        assert_eq!(archive_role("a.tar.gz"), ArchiveRole::First(TarGz));
        assert_eq!(archive_role("a.zip.001"), ArchiveRole::First(Zip));
        assert_eq!(archive_role("a.zip.002"), ArchiveRole::Part);
        assert_eq!(archive_role("a.z01"), ArchiveRole::Part);
        assert_eq!(archive_role("a.mkv"), ArchiveRole::None);
        assert_eq!(archive_role("a.mkv.001"), ArchiveRole::None);
        assert_eq!(archive_role("a.gz"), ArchiveRole::None);
        assert_eq!(archive_role("Film.part01.rar"), ArchiveRole::First(Rar));
        assert_eq!(archive_role("Film.part1.rar"), ArchiveRole::First(Rar));
        assert_eq!(archive_role("Film.part02.rar"), ArchiveRole::Part);
        assert_eq!(archive_role("film.rar"), ArchiveRole::First(Rar));
        assert_eq!(archive_role("film.r00"), ArchiveRole::Part);
        assert_eq!(archive_role("film.s12"), ArchiveRole::Part);
        assert_eq!(archive_role("film.raw"), ArchiveRole::None);
    }

    #[test]
    fn sets() {
        let sib: Vec<_> = [
            "m.z01",
            "m.Z02",
            "m.zip",
            "n.zip.001",
            "n.zip.002",
            "n.zip.004",
        ]
        .iter()
        .map(|n| entry(n))
        .collect();
        let s = archive_set(&VPath::new("/m/m.zip"), &sib).unwrap();
        let names: Vec<_> = s.parts.iter().map(|p| p.file_name().to_string()).collect();
        assert_eq!(names, ["m.z01", "m.Z02", "m.zip"]);
        assert!(s.spanned);
        let s = archive_set(&VPath::new("/m/n.zip.001"), &sib).unwrap();
        assert_eq!(s.parts.len(), 2, "stops at the gap");
        assert!(!s.spanned);
        let sib: Vec<_> = [
            "f.part01.rar",
            "f.part02.rar",
            "f.part03.rar",
            "g.rar",
            "g.r00",
            "g.r01",
            "g.r03",
        ]
        .iter()
        .map(|n| entry(n))
        .collect();
        let s = archive_set(&VPath::new("/m/f.part01.rar"), &sib).unwrap();
        assert_eq!(s.parts.len(), 3);
        let s = archive_set(&VPath::new("/m/g.rar"), &sib).unwrap();
        let names: Vec<_> = s.parts.iter().map(|p| p.file_name().to_string()).collect();
        assert_eq!(names, ["g.rar", "g.r00", "g.r01"]);
        let s = archive_set(&VPath::new("/m/o.tar"), &sib).unwrap();
        assert_eq!(s.parts, [VPath::new("/m/o.tar")]);
    }
}
