//! Archives read without unpacking (issue #202, SPEC 6, *Archives*).
//!
//! [`ArchiveSource`] opens an archive that lies on any [`Source`] (a local folder or a share)
//! and offers the files inside it through the same trait, so playback, the media probe and Save
//! work unchanged. Nothing is extracted to disk: reads go to the archive's parts on the source.
//!
//! - **Stored** entries map straight to offsets in the parts, across part boundaries: seeking
//!   is as fast as in a plain file.
//! - **Compressed** entries (Deflate in ZIP, and every entry of a `.tar.gz`) are decompressed
//!   while reading. A window of recent output, at most [`ArchiveOptions::buffer_bytes`] per
//!   reader, serves short seeks back; a seek before the window starts again from the
//!   beginning of the entry (or of the gzip stream).
//! - Entries that cannot be read stay listed, with the reason: encrypted ones without a
//!   password (issue #206) and unknown compression methods.
//! - **7z blocks** that are not stored are decoded from the block's start by `sevenz-rust2` on
//!   a thread of their own; the same window serves seeks back within it.
//!
//! Formats: ZIP and ZIP64, spanned (`.z01` … `.zip`) or cut into numbered pieces (`.zip.001`
//! …), also encrypted with ZipCrypto or WinZip AES (#215); tar, `.tar.gz` and `.tgz`; RAR 4 and 5, stored entries only, split (`.part1.rar` …,
//! `.rar` + `.r00` …) and encrypted (#203); 7z, also cut into `.7z.001` …, with copy, LZMA and
//! LZMA2, solid blocks and AES-256 (#204).

mod inflate;
mod layer;
mod parts;
mod rar;
mod seven;
mod tar;
mod zip;
mod zipcrypt;

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use bytes::Bytes;

use self::inflate::{StreamAt, Window};
pub use self::layer::{ARCHIVE_SEP, ArchiveLayer, archive_path, split_archive_path};
use self::parts::Parts;
pub use self::parts::{
    ArchiveFormat, ArchiveRole, ArchiveSet, archive_role, archive_set, missing_parts,
    next_part_name, set_files,
};
use crate::{Caps, Entry, Result, Source, VPath, VfsError};

/// Readers kept per compressed entry: playback and the media probe may read one file at once.
const READERS_PER_ENTRY: usize = 2;

#[derive(Clone)]
pub struct ArchiveOptions {
    /// Decompressed output kept per reader of a compressed entry, for seeks back.
    pub buffer_bytes: usize,
    /// The password of an encrypted archive. Without it, encrypted entries are listed as
    /// locked, and an archive with encrypted headers answers `Auth`; a wrong one answers `Auth`.
    pub password: Option<String>,
    /// Read only the first part's headers where the format allows it (RAR): scan depth Quick
    /// (issue #205). Files list with their full size, but reads past the first part fail.
    pub first_part_only: bool,
}

impl Default for ArchiveOptions {
    fn default() -> Self {
        Self {
            buffer_bytes: 64 << 20,
            password: None,
            first_part_only: false,
        }
    }
}

/// Why an archive cannot be read as a whole (issue #205), told from the error opening it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ArchiveProblem {
    /// Parts are missing or shorter than the headers say.
    Incomplete(String),
    /// A header is broken.
    Damaged(String),
    /// Encrypted, and no password (or a wrong one) was given.
    Locked(String),
}

impl ArchiveProblem {
    /// The problem an error opening an archive stands for; `None` for errors of the source
    /// (unreachable, a file that went away), which say nothing about the archive.
    pub fn of(e: &VfsError) -> Option<Self> {
        match e {
            VfsError::NotFound(m) => m
                .strip_prefix("parts of the archive: ")
                .map(|m| Self::Incomplete(m.to_string())),
            VfsError::Internal(m) => m
                .strip_prefix("damaged archive: ")
                .map(|m| Self::Damaged(m.to_string())),
            VfsError::Auth(m) => Some(Self::Locked(m.clone())),
            _ => None,
        }
    }
}

impl std::fmt::Debug for ArchiveOptions {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ArchiveOptions")
            .field("buffer_bytes", &self.buffer_bytes)
            .field("password", &self.password.as_ref().map(|_| "…"))
            .field("first_part_only", &self.first_part_only)
            .finish()
    }
}

/// Where an entry's bytes come from.
#[derive(Clone, Debug)]
pub(crate) enum Data {
    /// Stored: the entry's bytes start at this offset of the parts.
    Stored(u64),
    /// A ZIP entry whose data follows its local header (read when first needed).
    ZipLocal {
        header: u64,
        method: u16,
        csize: u64,
        /// Encrypted (issue #215): only when a password was given.
        crypt: Option<zipcrypt::Crypt>,
    },
    /// At this offset of the decompressed `.tar.gz` stream.
    InStream(u64),
    /// A stored RAR file: its pieces in the parts, maybe encrypted.
    Rar(Arc<rar::RarData>),
    /// A file in a 7z block that is decoded (compressed or encrypted): `start` in the block's
    /// output.
    Seven {
        set: Arc<seven::Set>,
        block: usize,
        start: u64,
    },
    Locked,
    Unsupported(String),
}

#[derive(Clone, Debug)]
pub(crate) struct Item {
    pub path: String,
    pub is_dir: bool,
    pub size: u64,
    pub mtime: i64,
    pub compressed: bool,
    pub encrypted: bool,
    pub data: Data,
}

/// An entry of an archive as the scanner and the media page see it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ArchiveEntry {
    pub path: VPath,
    pub size: u64,
    pub compressed: bool,
    pub encrypted: bool,
    /// Why the entry cannot be read, if it cannot.
    pub unsupported: Option<String>,
}

/// An archive path in canonical form (`/a/b`), or `None` for an empty name. `..` and `.` are
/// dropped: nothing is ever written, but paths stay inside the archive.
pub(crate) fn clean_path(name: &str) -> Option<String> {
    let segs: Vec<&str> = name
        .split(['/', '\\'])
        .filter(|s| !s.is_empty() && *s != "." && *s != "..")
        .collect();
    (!segs.is_empty()).then(|| format!("/{}", segs.join("/")))
}

pub struct ArchiveSource {
    parts: Arc<Parts>,
    format: ArchiveFormat,
    set: ArchiveSet,
    items: BTreeMap<String, Item>,
    dirs: BTreeSet<String>,
    options: ArchiveOptions,
    /// ZIP data offsets found from local headers.
    starts: Mutex<HashMap<String, u64>>,
    /// Encrypted ZIP entries whose password passed the check (issue #215).
    opened: Mutex<HashMap<String, Arc<zipcrypt::Opened>>>,
    /// Readers of compressed entries (the `.tar.gz` stream under the key "").
    windows: Mutex<HashMap<String, Vec<Window>>>,
}

impl ArchiveSource {
    /// Open the archive whose first part is `first` on `src`, finding its other parts in the
    /// same folder.
    pub async fn open(
        src: Arc<dyn Source>,
        first: &VPath,
        options: ArchiveOptions,
    ) -> Result<Self> {
        let dir = first.parent().unwrap_or_else(|| VPath::new("/"));
        let siblings = src.list(&dir).await?;
        let set = archive_set(first, &siblings)?;
        Self::open_set(src, set, options).await
    }

    /// Open an archive whose parts are already known.
    pub async fn open_set(
        src: Arc<dyn Source>,
        set: ArchiveSet,
        options: ArchiveOptions,
    ) -> Result<Self> {
        let parts = Arc::new(Parts::open(src, set.parts.clone()).await?);
        let list = match set.format {
            ArchiveFormat::Zip => {
                zip::read(&parts, set.spanned, options.password.is_some()).await?
            }
            ArchiveFormat::Tar => tar::read(parts.clone(), false).await?,
            ArchiveFormat::TarGz => tar::read(parts.clone(), true).await?,
            ArchiveFormat::SevenZ => seven::read(&parts, options.password.as_deref()).await?,
            ArchiveFormat::Rar => {
                rar::read(&parts, options.password.as_deref(), options.first_part_only).await?
            }
        };
        let mut items = BTreeMap::new();
        let mut dirs = BTreeSet::from(["/".to_string()]);
        for it in list {
            let mut p = VPath::new(it.path.clone());
            while let Some(parent) = p.parent() {
                dirs.insert(parent.as_str().to_string());
                p = parent;
            }
            if it.is_dir {
                dirs.insert(it.path.clone());
            } else {
                items.insert(it.path.clone(), it);
            }
        }
        let a = Self {
            parts,
            format: set.format,
            set,
            items,
            dirs,
            options,
            starts: Mutex::default(),
            opened: Mutex::default(),
            windows: Mutex::default(),
        };
        // ZIP checks passwords per entry: a wrong one is refused when opening, as for the other
        // formats, by checking the largest encrypted file.
        let largest = a
            .items
            .values()
            .filter(|it| matches!(it.data, Data::ZipLocal { crypt: Some(_), .. }))
            .max_by_key(|it| it.size);
        if let Some(it) = largest {
            a.zip_opened(it).await?;
        }
        Ok(a)
    }

    /// Where the data of a ZIP entry starts, from its local header (read once).
    async fn zip_start(&self, it: &Item, header: u64) -> Result<u64> {
        let known = self.starts.lock().unwrap().get(&it.path).copied();
        Ok(match known {
            Some(s) => s,
            None => {
                let s = zip::data_start(&self.parts, header).await?;
                self.starts.lock().unwrap().insert(it.path.clone(), s);
                s
            }
        })
    }

    /// An encrypted ZIP entry with its password checked (once).
    async fn zip_opened(&self, it: &Item) -> Result<Arc<zipcrypt::Opened>> {
        let Data::ZipLocal {
            header,
            csize,
            crypt: Some(crypt),
            ..
        } = it.data
        else {
            return Err(VfsError::Internal(format!("{} is not encrypted", it.path)));
        };
        if let Some(o) = self.opened.lock().unwrap().get(&it.path) {
            return Ok(o.clone());
        }
        let password = self.options.password.as_deref().unwrap_or_default();
        let start = self.zip_start(it, header).await?;
        let o = Arc::new(zipcrypt::open(&self.parts, start, csize, crypt, password).await?);
        self.opened
            .lock()
            .unwrap()
            .insert(it.path.clone(), o.clone());
        Ok(o)
    }

    pub fn format(&self) -> ArchiveFormat {
        self.format
    }

    /// The archive's parts, in order.
    pub fn parts(&self) -> &[VPath] {
        &self.set.parts
    }

    /// Every file in the archive, with what can and cannot be read.
    pub fn entries(&self) -> Vec<ArchiveEntry> {
        self.items
            .values()
            .map(|it| ArchiveEntry {
                path: VPath::new(it.path.clone()),
                size: it.size,
                compressed: it.compressed,
                encrypted: it.encrypted,
                unsupported: match &it.data {
                    Data::Locked => Some("encrypted".into()),
                    Data::Unsupported(why) => Some(why.clone()),
                    _ => None,
                },
            })
            .collect()
    }

    fn item(&self, path: &VPath) -> Result<&Item> {
        let key = clean_path(path.as_str()).unwrap_or_else(|| "/".into());
        self.items
            .get(&key)
            .ok_or_else(|| VfsError::NotFound(path.to_string()))
    }

    fn entry(&self, key: &str, is_dir: bool) -> Entry {
        let it = self.items.get(key);
        let path = VPath::new(key);
        Entry {
            name: path.file_name().to_string(),
            path,
            is_dir,
            size: it.map_or(0, |i| i.size),
            mtime: it.map_or(0, |i| i.mtime),
        }
    }

    /// Read decompressed bytes through a kept reader of `key` that can reach `off`, or a new one.
    async fn read_compressed(
        &self,
        key: &str,
        make: impl FnOnce() -> Window,
        off: u64,
        len: usize,
    ) -> Result<Vec<u8>> {
        let mut w = {
            let mut all = self.windows.lock().unwrap();
            let list = all.entry(key.to_string()).or_default();
            // The reader closest before `off`; else a new one.
            let best = list
                .iter()
                .enumerate()
                .filter(|(_, w)| w.reaches(off))
                .max_by_key(|(_, w)| w.end().min(off))
                .map(|(i, _)| i);
            match best {
                Some(i) => list.swap_remove(i),
                None => make(),
            }
        };
        let r = w.read(off, len, self.options.buffer_bytes).await;
        if r.is_ok() {
            let mut all = self.windows.lock().unwrap();
            let list = all.entry(key.to_string()).or_default();
            if list.len() >= READERS_PER_ENTRY {
                list.remove(0);
            }
            list.push(w);
        }
        r
    }
}

/// Whether the first bytes fit a video file's name: `None` where the format has no fixed start.
fn fits_container(name: &str, head: &[u8]) -> Option<bool> {
    let ext = name.rsplit_once('.')?.1.to_ascii_lowercase();
    Some(match ext.as_str() {
        "mkv" | "webm" | "mka" => head.starts_with(&[0x1a, 0x45, 0xdf, 0xa3]),
        "mp4" | "m4v" | "mov" => head.get(4..8) == Some(b"ftyp"),
        "avi" => head.starts_with(b"RIFF") && head.get(8..11) == Some(b"AVI"),
        "ts" => head.first() == Some(&0x47),
        "m2ts" | "mts" => head.get(4) == Some(&0x47),
        "mpg" | "mpeg" | "vob" => head.starts_with(&[0, 0, 1, 0xba]),
        _ => return None,
    })
}

/// Issue #206: whether `password` opens the archive whose parts are `set`. Formats with a
/// password check (RAR 5, encrypted RAR 4 and 7z headers, ZIP's largest encrypted file) refuse
/// a wrong one when opening; then the start of the largest encrypted file is read and must
/// decode, and for a video its first bytes must fit its container, since RAR 4 and 7z have no
/// check for file data alone and ZipCrypto's check is a single byte.
pub async fn password_opens(src: Arc<dyn Source>, set: ArchiveSet, password: &str) -> Result<bool> {
    let options = ArchiveOptions {
        password: Some(password.to_string()),
        buffer_bytes: 1 << 20,
        ..ArchiveOptions::default()
    };
    let a = match ArchiveSource::open_set(src, set, options).await {
        Ok(a) => a,
        Err(VfsError::Auth(_)) => return Ok(false),
        Err(e) => return Err(e),
    };
    let entries = a.entries();
    if entries
        .iter()
        .any(|e| e.unsupported.as_deref() == Some("encrypted"))
    {
        return Ok(false);
    }
    let Some(e) = entries
        .iter()
        .filter(|e| e.encrypted && e.unsupported.is_none() && e.size > 0)
        .max_by_key(|e| e.size)
    else {
        return Ok(true); // only the headers were encrypted, and they opened
    };
    match a.read_at(&e.path, 0, 4096).await {
        Ok(head) => Ok(fits_container(e.path.file_name(), &head).unwrap_or(true)),
        Err(VfsError::Auth(_) | VfsError::Internal(_)) => Ok(false),
        Err(e) => Err(e),
    }
}

#[async_trait]
impl Source for ArchiveSource {
    async fn list(&self, dir: &VPath) -> Result<Vec<Entry>> {
        let d = clean_path(dir.as_str()).unwrap_or_else(|| "/".into());
        if !self.dirs.contains(&d) {
            return Err(VfsError::NotFound(dir.to_string()));
        }
        let child = |p: &str| {
            let rest = if d == "/" {
                p.strip_prefix('/')
            } else {
                p.strip_prefix(&d).and_then(|r| r.strip_prefix('/'))
            };
            rest.is_some_and(|r| !r.is_empty() && !r.contains('/'))
        };
        let mut out: Vec<Entry> = self
            .dirs
            .iter()
            .filter(|p| child(p))
            .map(|p| self.entry(p, true))
            .chain(
                self.items
                    .keys()
                    .filter(|p| child(p))
                    .map(|p| self.entry(p, false)),
            )
            .collect();
        out.sort_by(|a, b| {
            b.is_dir
                .cmp(&a.is_dir)
                .then_with(|| crate::local::natord(&a.name, &b.name))
        });
        Ok(out)
    }

    async fn stat(&self, path: &VPath) -> Result<Entry> {
        let key = clean_path(path.as_str()).unwrap_or_else(|| "/".into());
        if self.dirs.contains(&key) {
            return Ok(self.entry(&key, true));
        }
        self.item(path)?;
        Ok(self.entry(&key, false))
    }

    async fn read_at(&self, path: &VPath, offset: u64, len: u32) -> Result<Bytes> {
        let it = self.item(path)?;
        if offset >= it.size {
            return Ok(Bytes::new());
        }
        let len = u64::from(len).min(it.size - offset) as usize;
        let bytes = match &it.data {
            Data::Stored(start) => self.parts.read_exact(start + offset, len).await?,
            Data::ZipLocal {
                method,
                crypt: Some(_),
                ..
            } => {
                let o = self.zip_opened(it).await?;
                if *method == 0 && o.seekable() {
                    let mut b = self.parts.read_exact(o.start + offset, len).await?;
                    o.decrypt_at(offset, &mut b);
                    b
                } else {
                    let at = StreamAt {
                        start: o.start,
                        len: Some(o.len),
                        gzip: false,
                    };
                    let parts = self.parts.clone();
                    let make = || Window::encrypted(parts, at, *method == 0, o.stream());
                    self.read_compressed(&it.path, make, offset, len).await?
                }
            }
            Data::ZipLocal {
                header,
                method,
                csize,
                crypt: None,
            } => {
                let start = self.zip_start(it, *header).await?;
                if *method == 0 {
                    self.parts.read_exact(start + offset, len).await?
                } else {
                    let at = StreamAt {
                        start,
                        len: Some(*csize),
                        gzip: false,
                    };
                    let parts = self.parts.clone();
                    self.read_compressed(&it.path, || Window::new(parts, at), offset, len)
                        .await?
                }
            }
            Data::InStream(start) => {
                let at = StreamAt {
                    start: 0,
                    len: None,
                    gzip: true,
                };
                let parts = self.parts.clone();
                self.read_compressed("", || Window::new(parts, at), start + offset, len)
                    .await?
            }
            Data::Seven { set, block, start } => {
                let make = || Window::seven(seven::BlockStream::new(set.clone(), *block));
                self.read_compressed(&format!("7z:{block}"), make, start + offset, len)
                    .await?
            }
            Data::Rar(r) => r.read(&self.parts, offset, len).await?,
            Data::Locked => {
                return Err(VfsError::Auth(format!(
                    "{path} is encrypted: a password is needed"
                )));
            }
            Data::Unsupported(why) => return Err(VfsError::Unsupported(format!("{path}: {why}"))),
        };
        if bytes.len() < len {
            return Err(parts::damaged("an entry ends early"));
        }
        Ok(Bytes::from(bytes))
    }

    fn capabilities(&self) -> Caps {
        Caps {
            range_reads: true,
            ..Caps::default()
        }
    }
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod rar_tests;

#[cfg(test)]
mod seven_tests;

#[cfg(test)]
mod zip_crypt_tests;
