//! 7z (issue #204) with `sevenz-rust2` (Apache-2.0, pure Rust): copy, LZMA, LZMA2, the BCJ and
//! Delta filters, solid blocks, AES-256 for data and headers.
//!
//! The crate reads blocking, from `Read + Seek`; [`SyncParts`] gives it the parts and runs the
//! source's reads on the runtime. Headers are parsed on a blocking thread. A file in a block
//! of one copy coder is read straight from the parts, like a stored ZIP entry. Other blocks are
//! decoded from their start on a thread of their own, which hands the output in chunks to a
//! [`Window`](super::inflate::Window): in a solid block a seek back decodes the block again
//! from its start.

use std::collections::HashMap;
use std::io::{Read, Seek, SeekFrom};
use std::sync::{Arc, Mutex};

use sevenz_rust2::{Archive, BlockDecoder, EncoderMethod, Password, SIGNATURE_HEADER_SIZE};
use tokio::runtime::Handle;

use super::parts::{Parts, damaged, incomplete};
use super::{Data, Item, clean_path};
use crate::{Result, VfsError};

const SIGNATURE: &[u8] = b"7z\xbc\xaf\x27\x1c";
/// Output handed over per chunk, and chunks waiting at most.
const CHUNK: usize = 1 << 20;
const AHEAD: usize = 4;

/// The methods the reader decodes; others are listed as not supported.
const KNOWN: &[&[u8]] = &[
    EncoderMethod::ID_COPY,
    EncoderMethod::ID_LZMA,
    EncoderMethod::ID_LZMA2,
    EncoderMethod::ID_AES256_SHA256,
    EncoderMethod::ID_DELTA,
    EncoderMethod::ID_BCJ_X86,
    EncoderMethod::ID_BCJ_ARM,
    EncoderMethod::ID_BCJ_ARM64,
    EncoderMethod::ID_BCJ_ARM_THUMB,
    EncoderMethod::ID_BCJ_PPC,
    EncoderMethod::ID_BCJ_IA64,
    EncoderMethod::ID_BCJ_SPARC,
    EncoderMethod::ID_BCJ_RISCV,
];

/// A parsed 7z archive, kept for decoding its blocks.
pub(crate) struct Set {
    archive: Archive,
    password: Password,
    parts: Arc<Parts>,
}

impl std::fmt::Debug for Set {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Set")
            .field("blocks", &self.archive.blocks.len())
            .finish()
    }
}

/// The parts as `Read + Seek`, for the crate, on a thread outside the runtime. A failing read
/// of the source is kept, so its kind (unreachable, gone) is not lost in an I/O error.
struct SyncParts {
    parts: Arc<Parts>,
    pos: u64,
    rt: Handle,
    failed: Arc<Mutex<Option<VfsError>>>,
}

impl Read for SyncParts {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = buf.len().min(CHUNK);
        match self.rt.block_on(self.parts.read(self.pos, n)) {
            Ok(b) => {
                buf[..b.len()].copy_from_slice(&b);
                self.pos += b.len() as u64;
                Ok(b.len())
            }
            Err(e) => {
                let msg = e.to_string();
                *self.failed.lock().unwrap() = Some(e);
                Err(std::io::Error::other(msg))
            }
        }
    }
}

impl Seek for SyncParts {
    fn seek(&mut self, to: SeekFrom) -> std::io::Result<u64> {
        let total = self.parts.total() as i128;
        let p = match to {
            SeekFrom::Start(p) => p as i128,
            SeekFrom::Current(d) => self.pos as i128 + d as i128,
            SeekFrom::End(d) => total + d as i128,
        };
        if p < 0 {
            return Err(std::io::Error::other("seek before the start"));
        }
        self.pos = p as u64;
        Ok(self.pos)
    }
}

/// The error a 7z failure stands for: the source's own when a read failed.
fn error(e: sevenz_rust2::Error, failed: &Mutex<Option<VfsError>>) -> VfsError {
    if let Some(v) = failed.lock().unwrap().take() {
        return v;
    }
    use sevenz_rust2::Error as E;
    match e {
        E::PasswordRequired => {
            VfsError::Auth("the archive is encrypted: a password is needed".into())
        }
        E::MaybeBadPassword(_) => super::rar::wrong_password(),
        E::UnsupportedCompressionMethod(m) => VfsError::Unsupported(format!("7z method {m}")),
        E::Unsupported(m) => VfsError::Unsupported(format!("7z: {m}")),
        e => damaged(&e.to_string()),
    }
}

fn method_name(id: &[u8]) -> String {
    id.iter().map(|b| format!("{b:02x}")).collect()
}

/// The entries of a 7z archive.
pub(crate) async fn read(parts: &Arc<Parts>, password: Option<&str>) -> Result<Vec<Item>> {
    let h = parts.read_exact(0, SIGNATURE_HEADER_SIZE as usize).await?;
    if !h.starts_with(SIGNATURE) {
        return Err(damaged("not a 7z archive"));
    }
    let le = |at: usize| u64::from_le_bytes(h[at..at + 8].try_into().unwrap());
    let header_end = SIGNATURE_HEADER_SIZE
        .saturating_add(le(12))
        .saturating_add(le(20));
    if header_end > parts.total() {
        return Err(incomplete("the last part is missing or short"));
    }
    let failed = Arc::new(Mutex::new(None));
    let mut src = SyncParts {
        parts: parts.clone(),
        pos: 0,
        rt: Handle::current(),
        failed: failed.clone(),
    };
    let pw = password.map_or_else(Password::empty, Password::new);
    let pw2 = pw.clone();
    let parsed = tokio::task::spawn_blocking(move || Archive::read(&mut src, &pw2))
        .await
        .map_err(|e| VfsError::Internal(e.to_string()))?;
    let archive = match parsed {
        Ok(a) => a,
        // A wrong password for encrypted headers reads as a broken header.
        Err(e) if password.is_some() && failed.lock().unwrap().is_none() => {
            return Err(match error(e, &failed) {
                VfsError::Internal(_) => super::rar::wrong_password(),
                other => other,
            });
        }
        Err(e) => return Err(error(e, &failed)),
    };
    let set = Arc::new(Set {
        archive,
        password: pw,
        parts: parts.clone(),
    });
    let a = &set.archive;
    let mut at: HashMap<usize, u64> = HashMap::new();
    let mut items = Vec::new();
    for (i, f) in a.files.iter().enumerate() {
        let Some(path) = clean_path(&f.name) else {
            continue;
        };
        let mtime = if f.has_last_modified_date {
            std::time::SystemTime::from(f.last_modified_date)
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |d| d.as_secs() as i64)
        } else {
            0
        };
        let mut item = Item {
            path,
            is_dir: f.is_directory,
            size: if f.is_directory { 0 } else { f.size },
            mtime,
            compressed: false,
            encrypted: false,
            data: Data::Stored(0),
        };
        let block = a.stream_map.file_block_index.get(i).copied().flatten();
        if let (Some(b), true, false) = (block, f.has_stream, f.is_directory) {
            let start = *at.entry(b).or_default();
            at.insert(b, start + f.size);
            let coders = &a.blocks[b].coders;
            let ids: Vec<&[u8]> = coders.iter().map(|c| c.encoder_method_id()).collect();
            item.encrypted = ids.contains(&EncoderMethod::ID_AES256_SHA256);
            item.compressed = ids != [EncoderMethod::ID_COPY];
            item.data = if let Some(odd) = ids.iter().find(|id| !KNOWN.contains(id)) {
                Data::Unsupported(format!("7z method {}", method_name(odd)))
            } else if !item.compressed {
                let pack = a.stream_map.block_first_pack_stream_index()[b];
                Data::Stored(
                    SIGNATURE_HEADER_SIZE
                        + a.pack_pos()
                        + a.stream_map.pack_stream_offsets()[pack]
                        + start,
                )
            } else if item.encrypted && password.is_none() {
                Data::Locked
            } else {
                Data::Seven {
                    set: set.clone(),
                    block: b,
                    start,
                }
            };
        }
        items.push(item);
    }
    Ok(items)
}

/// A block decoded from its start on a thread of its own, in chunks.
pub(crate) struct BlockStream {
    rx: tokio::sync::mpsc::Receiver<Result<Vec<u8>>>,
}

impl BlockStream {
    pub(crate) fn new(set: Arc<Set>, block: usize) -> Self {
        let (tx, rx) = tokio::sync::mpsc::channel(AHEAD);
        let rt = Handle::current();
        std::thread::spawn(move || {
            let failed = Arc::new(Mutex::new(None));
            let mut src = SyncParts {
                parts: set.parts.clone(),
                pos: 0,
                rt,
                failed: failed.clone(),
            };
            let dec = BlockDecoder::new(1, block, &set.archive, &set.password, &mut src);
            let mut gone = false;
            let r = dec.for_each_entries(&mut |_, rd| {
                loop {
                    let mut buf = vec![0u8; CHUNK];
                    let mut n = 0;
                    while n < CHUNK {
                        match rd.read(&mut buf[n..])? {
                            0 => break,
                            k => n += k,
                        }
                    }
                    if n == 0 {
                        return Ok(true);
                    }
                    buf.truncate(n);
                    // The reader was dropped: nobody wants the rest.
                    if tx.blocking_send(Ok(buf)).is_err() {
                        gone = true;
                        return Ok(false);
                    }
                }
            });
            if let Err(e) = r
                && !gone
            {
                let _ = tx.blocking_send(Err(error(e, &failed)));
            }
        });
        Self { rx }
    }

    pub(crate) async fn next_chunk(&mut self) -> Result<Option<Vec<u8>>> {
        match self.rx.recv().await {
            Some(Ok(c)) => Ok(Some(c)),
            Some(Err(e)) => Err(e),
            None => Ok(None),
        }
    }
}
