//! Files inside archives as paths of the source that holds them (issue #205).
//!
//! The library stores a file inside an archive as the archive's path, `//`, and the path inside
//! it: `/Movies/Alien.part1.rar//Alien (1979)/Alien.mkv`. [`ArchiveLayer`] wraps a source and
//! answers such paths from the archive, opening it once and keeping it open for later reads;
//! every other path goes to the source unchanged.

use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use bytes::Bytes;

use super::{ArchiveOptions, ArchiveRole, ArchiveSource, archive_role};
use crate::{Caps, Chunks, Entry, Result, Source, VPath, VfsError};

/// Between the archive's path and the path inside it.
pub const ARCHIVE_SEP: &str = "//";

/// Archives kept open per layer.
const KEEP_OPEN: usize = 8;

/// The path of a file inside an archive: `archive` + `//` + `inner` (`inner` without its
/// leading `/`).
pub fn archive_path(archive: &VPath, inner: &VPath) -> VPath {
    VPath::new(format!(
        "{}{ARCHIVE_SEP}{}",
        archive.as_str().trim_end_matches('/'),
        inner.as_str().trim_start_matches('/')
    ))
}

/// Split a path into the archive and the path inside it, if it points into an archive. Only a
/// `//` after the name of a file an archive opens by counts, so a doubled slash elsewhere is
/// left alone. A path that ends right after the archive's name and one `/` (what
/// [`VPath::parent`] gives for a file at the archive's top) is its top folder.
pub fn split_archive_path(path: &VPath) -> Option<(VPath, VPath)> {
    let s = path.as_str();
    let opens = |a: &str| {
        !a.is_empty()
            && matches!(
                archive_role(VPath::new(a).file_name()),
                ArchiveRole::First(_)
            )
    };
    let mut from = 0;
    while let Some(i) = s[from..].find(ARCHIVE_SEP).map(|i| i + from) {
        if opens(&s[..i]) {
            let inner = s[i + ARCHIVE_SEP.len()..].trim_end_matches('/');
            return Some((VPath::new(&s[..i]), VPath::new(format!("/{inner}"))));
        }
        from = i + 1;
    }
    let top = s.strip_suffix('/')?;
    opens(top).then(|| (VPath::new(top), VPath::new("/")))
}

/// A source whose archives can be read into (see the module documentation).
pub struct ArchiveLayer {
    src: Arc<dyn Source>,
    options: ArchiveOptions,
    /// Open archives, the most recently used last.
    open: Mutex<Vec<(VPath, Arc<ArchiveSource>)>>,
    /// Issue #206: the passwords of encrypted archives, by the file they open by.
    passwords: Mutex<std::collections::HashMap<VPath, String>>,
    /// One archive is opened at a time, so readers arriving together share one opening.
    opening: tokio::sync::Mutex<()>,
}

impl ArchiveLayer {
    pub fn new(src: Arc<dyn Source>, options: ArchiveOptions) -> Self {
        Self {
            src,
            options,
            open: Mutex::default(),
            passwords: Mutex::default(),
            opening: tokio::sync::Mutex::new(()),
        }
    }

    /// The source under the layer.
    pub fn inner(&self) -> &Arc<dyn Source> {
        &self.src
    }

    fn cached(&self, archive: &VPath) -> Option<Arc<ArchiveSource>> {
        let mut open = self.open.lock().unwrap();
        let i = open.iter().position(|(p, _)| p == archive)?;
        let hit = open.remove(i);
        let a = hit.1.clone();
        open.push(hit);
        Some(a)
    }

    /// The archive opened by `first`, opened now or earlier.
    pub async fn archive(&self, first: &VPath) -> Result<Arc<ArchiveSource>> {
        if let Some(a) = self.cached(first) {
            return Ok(a);
        }
        let _one = self.opening.lock().await;
        if let Some(a) = self.cached(first) {
            return Ok(a);
        }
        let mut options = self.options.clone();
        if let Some(pw) = self.passwords.lock().unwrap().get(first) {
            options.password = Some(pw.clone());
        }
        let a = Arc::new(ArchiveSource::open(self.src.clone(), first, options).await?);
        let mut open = self.open.lock().unwrap();
        if open.len() >= KEEP_OPEN {
            open.remove(0);
        }
        open.push((first.clone(), a.clone()));
        Ok(a)
    }

    /// The password to open an archive with (issue #206); `None` forgets it. The archive is
    /// opened again at its next read.
    pub fn set_password(&self, first: &VPath, password: Option<String>) {
        {
            let mut pw = self.passwords.lock().unwrap();
            match password {
                Some(p) => pw.insert(first.clone(), p),
                None => pw.remove(first),
            };
        }
        self.forget(first);
    }

    /// Keep an archive opened elsewhere (the scan's), so it is not opened again.
    pub fn insert(&self, first: VPath, archive: Arc<ArchiveSource>) {
        let mut open = self.open.lock().unwrap();
        open.retain(|(p, _)| *p != first);
        if open.len() >= KEEP_OPEN {
            open.remove(0);
        }
        open.push((first, archive));
    }

    /// Open the archive again at the next read (its files changed).
    pub fn forget(&self, first: &VPath) {
        self.open.lock().unwrap().retain(|(p, _)| p != first);
    }

    pub fn forget_all(&self) {
        self.open.lock().unwrap().clear();
    }

    /// The archive and the path inside it, for a path into an archive.
    async fn inside(&self, path: &VPath) -> Result<Option<(Arc<ArchiveSource>, VPath)>> {
        match split_archive_path(path) {
            None => Ok(None),
            Some((archive, inner)) => Ok(Some((self.archive(&archive).await?, inner))),
        }
    }

    fn read_only(path: &VPath) -> Result<()> {
        match split_archive_path(path) {
            Some(_) => Err(VfsError::ReadOnly(format!("{path} is inside an archive"))),
            None => Ok(()),
        }
    }
}

/// An entry of an archive, with its path as the layer's.
fn outer(archive: &VPath, mut e: Entry) -> Entry {
    e.path = archive_path(archive, &e.path);
    e
}

#[async_trait]
impl Source for ArchiveLayer {
    async fn list(&self, dir: &VPath) -> Result<Vec<Entry>> {
        match split_archive_path(dir) {
            None => self.src.list(dir).await,
            Some((archive, inner)) => {
                let a = self.archive(&archive).await?;
                Ok(a.list(&inner)
                    .await?
                    .into_iter()
                    .map(|e| outer(&archive, e))
                    .collect())
            }
        }
    }

    async fn stat(&self, path: &VPath) -> Result<Entry> {
        match split_archive_path(path) {
            None => self.src.stat(path).await,
            Some((archive, inner)) => {
                let a = self.archive(&archive).await?;
                Ok(outer(&archive, a.stat(&inner).await?))
            }
        }
    }

    async fn read_at(&self, path: &VPath, offset: u64, len: u32) -> Result<Bytes> {
        match self.inside(path).await? {
            None => self.src.read_at(path, offset, len).await,
            Some((a, inner)) => a.read_at(&inner, offset, len).await,
        }
    }

    fn capabilities(&self) -> Caps {
        self.src.capabilities()
    }

    async fn size_of(&self, path: &VPath) -> Result<u64> {
        match self.inside(path).await? {
            None => self.src.size_of(path).await,
            Some((a, inner)) => Ok(a.stat(&inner).await?.size),
        }
    }

    async fn put(&self, path: &VPath, data: Chunks) -> Result<u64> {
        Self::read_only(path)?;
        self.src.put(path, data).await
    }

    async fn create_dir(&self, path: &VPath) -> Result<()> {
        Self::read_only(path)?;
        self.src.create_dir(path).await
    }

    async fn rename(&self, from: &VPath, to: &VPath) -> Result<()> {
        Self::read_only(from)?;
        Self::read_only(to)?;
        self.src.rename(from, to).await
    }

    async fn remove(&self, path: &VPath) -> Result<()> {
        Self::read_only(path)?;
        self.src.remove(path).await
    }

    async fn remove_dir(&self, path: &VPath) -> Result<()> {
        Self::read_only(path)?;
        self.src.remove_dir(path).await
    }
}
