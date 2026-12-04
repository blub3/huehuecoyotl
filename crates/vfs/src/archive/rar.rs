//! RAR 4 and RAR 5, stored entries only (issue #203; maintainer decision on #194: there is no
//! pure-Rust RAR decompressor and the UnRAR licence is not OSI-approved). Read from the
//! published format descriptions ("RAR 5.0 archive format" and the RAR 4.x technote).
//!
//! - Split sets: every part has its own headers; a file cut across parts has a header in each,
//!   and its data is the pieces in order.
//! - Encryption: RAR 5 uses AES-256 with PBKDF2-HMAC-SHA256 and a password check value; RAR 4
//!   (RAR 3.x onwards) AES-128 with its SHA-1 key derivation. Both for file data and for
//!   encrypted headers (`-hp`). CBC needs only the previous block, so encrypted stored files
//!   can be read at any offset.
//! - Known limit: RAR 4 derives the key with a SHA-1 that changes its own input for data of
//!   64 bytes and more, so passwords of 28 characters and more may not open RAR 4 archives.

use std::collections::HashMap;
use std::sync::Arc;

use aes::cipher::{BlockCipherDecrypt, KeyInit};
use hmac::{Hmac, Mac};
use sha1::Sha1;
use sha2::{Digest, Sha256};

use super::parts::{Parts, damaged, incomplete};
use super::zip::dos_time;
use super::{Data, Item, clean_path};
use crate::{Result, VfsError};

const SIG4: &[u8] = b"Rar!\x1a\x07\x00";
const SIG5: &[u8] = b"Rar!\x1a\x07\x01\x00";
/// RAR 5 headers are at most 2 MB; RAR 4 headers at most 64 KB.
const MAX_HEADER: u64 = 2 << 20;
/// Iterations are 2^count; larger counts are refused as damage rather than tried for hours.
const MAX_KDF_COUNT: u8 = 24;

pub(crate) fn wrong_password() -> VfsError {
    VfsError::Auth("wrong password for the archive".into())
}
fn needs_password() -> VfsError {
    VfsError::Auth("the archive is encrypted: a password is needed".into())
}

// ---------------------------------------------------------------- AES-CBC

#[derive(Clone)]
pub(crate) enum Key {
    A128(Box<aes::Aes128>),
    A256(Box<aes::Aes256>),
}

impl std::fmt::Debug for Key {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Key(..)") // never the key itself
    }
}

impl Key {
    fn new(key: &[u8]) -> Self {
        if key.len() == 16 {
            Key::A128(Box::new(aes::Aes128::new_from_slice(key).unwrap()))
        } else {
            Key::A256(Box::new(aes::Aes256::new_from_slice(key).unwrap()))
        }
    }

    /// Decrypt whole blocks in CBC mode; `prev` is the IV or the block before `data`.
    pub(crate) fn cbc_decrypt(&self, prev: &[u8; 16], data: &mut [u8]) {
        let mut prev = *prev;
        let (blocks, _) = data.as_chunks_mut::<16>();
        for chunk in blocks {
            let c = *chunk;
            let mut b = aes::Block::from(c);
            match self {
                Key::A128(k) => k.decrypt_block(&mut b),
                Key::A256(k) => k.decrypt_block(&mut b),
            }
            for (o, (p, v)) in chunk.iter_mut().zip(prev.iter().zip(b.iter())) {
                *o = p ^ v;
            }
            prev = c;
        }
    }
}

/// Encrypted data of a stored entry: its key and the IV of its first block.
#[derive(Clone, Debug)]
pub(crate) struct Cipher {
    pub key: Key,
    pub iv: [u8; 16],
}

// ---------------------------------------------------------------- key derivation

/// RAR 5: PBKDF2-HMAC-SHA256 with 2^count iterations gives the key; 16 and 32 iterations more
/// give the checksum key and the password check value (folded to 8 bytes).
pub(crate) fn rar5_keys(password: &str, salt: &[u8], count: u8) -> ([u8; 32], [u8; 8]) {
    let n = 1u32 << count;
    let mac = Hmac::<Sha256>::new_from_slice(password.as_bytes()).unwrap();
    let mut m = mac.clone();
    m.update(salt);
    m.update(&[0, 0, 0, 1]);
    let mut u: [u8; 32] = m.finalize().into_bytes().into();
    let mut f = u;
    let mut key = [0u8; 32];
    for i in 1..=n + 32 {
        if i == n {
            key = f;
        }
        if i == n + 32 {
            break;
        }
        let mut m = mac.clone();
        m.update(&u);
        u = m.finalize().into_bytes().into();
        for (a, b) in f.iter_mut().zip(u.iter()) {
            *a ^= b;
        }
    }
    let mut check = [0u8; 8];
    for (i, b) in f.iter().enumerate() {
        check[i % 8] ^= b;
    }
    (key, check)
}

/// RAR 3.x and 4.x: 2^18 rounds of SHA-1 over the UTF-16LE password, the salt and the round
/// number; the IV is taken from sixteen intermediate digests.
pub(crate) fn rar4_key(password: &str, salt: &[u8]) -> ([u8; 16], [u8; 16]) {
    const ROUNDS: u32 = 0x40000;
    let mut raw: Vec<u8> = password.encode_utf16().flat_map(u16::to_le_bytes).collect();
    raw.extend_from_slice(salt);
    let mut h = Sha1::new();
    let mut iv = [0u8; 16];
    for i in 0..ROUNDS {
        h.update(&raw);
        h.update([i as u8, (i >> 8) as u8, (i >> 16) as u8]);
        if i % (ROUNDS / 16) == 0 {
            let d = h.clone().finalize();
            iv[(i / (ROUNDS / 16)) as usize] = d[19];
        }
    }
    let d = h.finalize();
    let mut key = [0u8; 16];
    for w in 0..4 {
        for j in 0..4 {
            key[w * 4 + j] = d[w * 4 + 3 - j];
        }
    }
    (key, iv)
}

/// A RAR 5 key and its password check value.
type Rar5Key = ([u8; 32], [u8; 8]);

/// Keys derived once per archive (every part of a set repeats the same salt).
#[derive(Default)]
struct Keys {
    rar5: HashMap<(Vec<u8>, u8), Rar5Key>,
    rar4: HashMap<Vec<u8>, ([u8; 16], [u8; 16])>,
}

impl Keys {
    fn rar5(&mut self, pw: &str, salt: &[u8], count: u8) -> Result<([u8; 32], [u8; 8])> {
        if count > MAX_KDF_COUNT {
            return Err(damaged("the key derivation count is out of range"));
        }
        Ok(*self
            .rar5
            .entry((salt.to_vec(), count))
            .or_insert_with(|| rar5_keys(pw, salt, count)))
    }
    fn rar4(&mut self, pw: &str, salt: &[u8]) -> ([u8; 16], [u8; 16]) {
        *self
            .rar4
            .entry(salt.to_vec())
            .or_insert_with(|| rar4_key(pw, salt))
    }
}

// ---------------------------------------------------------------- byte cursor

fn crc32(b: &[u8]) -> u32 {
    let mut c = flate2::Crc::new();
    c.update(b);
    c.sum()
}

struct Cur<'a> {
    b: &'a [u8],
    i: usize,
}

impl<'a> Cur<'a> {
    fn new(b: &'a [u8]) -> Self {
        Self { b, i: 0 }
    }
    fn take(&mut self, n: usize) -> Result<&'a [u8]> {
        let s = self
            .b
            .get(self.i..self.i + n)
            .ok_or_else(|| damaged("a header is cut off"))?;
        self.i += n;
        Ok(s)
    }
    fn u8(&mut self) -> Result<u8> {
        Ok(self.take(1)?[0])
    }
    fn u16(&mut self) -> Result<u16> {
        Ok(u16::from_le_bytes(self.take(2)?.try_into().unwrap()))
    }
    fn u32(&mut self) -> Result<u32> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    /// RAR 5 variable-length integer: 7 bits a byte, low bits first.
    fn vint(&mut self) -> Result<u64> {
        let mut v = 0u64;
        for k in 0..10 {
            let b = self.u8()?;
            v |= u64::from(b & 0x7f) << (7 * k);
            if b & 0x80 == 0 {
                return Ok(v);
            }
        }
        Err(damaged("a number in a header is too long"))
    }
}

// ---------------------------------------------------------------- the set

/// What the parts of a set say about each other.
struct Volume {
    /// More parts follow this one.
    more: bool,
}

/// A file as its pieces are collected across parts.
struct Pending {
    item: Item,
    segs: Vec<(u64, u64)>,
    cipher: Option<Cipher>,
    stored: bool,
    locked: Option<String>,
}

#[derive(Default)]
struct Collect {
    done: Vec<Pending>,
    open: Option<Pending>,
}

impl Collect {
    /// A file piece. `before`: continues a file of the previous part.
    fn piece(&mut self, before: bool, after: bool, p: Pending) -> Result<()> {
        if before {
            let Some(cur) = self.open.as_mut() else {
                return Err(damaged("a file continues from a part that is missing"));
            };
            if cur.item.path != p.item.path {
                return Err(damaged("a file continues under another name"));
            }
            cur.segs.extend(p.segs);
        } else {
            if let Some(cur) = self.open.take() {
                self.done.push(cur);
            }
            self.open = Some(p);
        }
        if !after && let Some(cur) = self.open.take() {
            self.done.push(cur);
        }
        Ok(())
    }

    fn finish(mut self) -> Vec<Item> {
        if let Some(cur) = self.open.take() {
            // The set ends inside this file: what is there is listed, reads past it fail.
            self.done.push(Pending {
                locked: Some("a part of the archive is missing".into()),
                ..cur
            });
        }
        self.done
            .into_iter()
            .map(|p| {
                let mut item = p.item;
                item.data = if item.is_dir {
                    Data::Stored(0)
                } else if let Some(why) = p.locked {
                    if why == "encrypted" {
                        Data::Locked
                    } else {
                        Data::Unsupported(why)
                    }
                } else if !p.stored {
                    Data::Unsupported("compressed RAR".into())
                } else {
                    Data::Rar(Arc::new(RarData {
                        segs: p.segs,
                        cipher: p.cipher,
                    }))
                };
                item
            })
            .collect()
    }
}

/// Where a stored file's bytes lie: pieces of the parts in order, maybe encrypted.
#[derive(Debug)]
pub(crate) struct RarData {
    pub segs: Vec<(u64, u64)>,
    pub cipher: Option<Cipher>,
}

impl RarData {
    fn packed(&self) -> u64 {
        self.segs.iter().map(|s| s.1).sum()
    }

    /// `len` bytes of the packed stream at `off`.
    async fn raw(&self, parts: &Parts, mut off: u64, len: usize) -> Result<Vec<u8>> {
        let mut out = Vec::with_capacity(len);
        for &(start, n) in &self.segs {
            if out.len() == len {
                break;
            }
            if off >= n {
                off -= n;
                continue;
            }
            let take = ((n - off) as usize).min(len - out.len());
            out.extend_from_slice(&parts.read_exact(start + off, take).await?);
            off = 0;
        }
        if out.len() < len {
            return Err(damaged("an entry ends early"));
        }
        Ok(out)
    }

    pub(crate) async fn read(&self, parts: &Parts, off: u64, len: usize) -> Result<Vec<u8>> {
        let Some(c) = &self.cipher else {
            return self.raw(parts, off, len).await;
        };
        let first = off / 16 * 16;
        let end = (off + len as u64).div_ceil(16) * 16;
        if end > self.packed() {
            return Err(damaged("an encrypted entry ends early"));
        }
        let (prev, mut data) = if first == 0 {
            (c.iv, self.raw(parts, 0, end as usize).await?)
        } else {
            let mut b = self
                .raw(parts, first - 16, (end - first + 16) as usize)
                .await?;
            let p: [u8; 16] = b[..16].try_into().unwrap();
            b.drain(..16);
            (p, b)
        };
        c.key.cbc_decrypt(&prev, &mut data);
        let from = (off - first) as usize;
        Ok(data[from..from + len].to_vec())
    }
}

/// The entries of a RAR set (RAR 4 or 5, told by the first part's signature). `first_only`
/// reads the first part's headers only (scan depth Quick, issue #205): files then list with
/// their full size, but reads past the first part fail.
pub(crate) async fn read(
    parts: &Parts,
    password: Option<&str>,
    first_only: bool,
) -> Result<Vec<Item>> {
    let sig = parts.read(0, 8).await?;
    let mut keys = Keys::default();
    let mut c = Collect::default();
    let mut last = Volume { more: false };
    for v in 0..parts.count() {
        let start = parts.start_of(v)?;
        let end = parts.start_of(v + 1).unwrap_or_else(|_| parts.total());
        let at = Span { v, start, end };
        last = if sig.starts_with(SIG5) {
            rar5_volume(parts, at, password, &mut keys, &mut c).await?
        } else if sig.starts_with(SIG4) {
            rar4_volume(parts, at, password, &mut keys, &mut c).await?
        } else {
            return Err(damaged("not a RAR archive"));
        };
        if !last.more || first_only {
            break;
        }
    }
    // A set ends inside a file also where old RAR 4 parts have no end header to say so.
    if !first_only && (last.more || c.open.is_some()) {
        return Err(incomplete(&format!(
            "part {} is missing",
            parts.count() + 1
        )));
    }
    Ok(c.finish())
}

/// One part's place in the stream: its number (from 0), start and end.
#[derive(Clone, Copy)]
struct Span {
    v: usize,
    start: u64,
    end: u64,
}

impl Span {
    /// A file's data in this part must end inside it.
    fn holds(&self, data_end: u64) -> Result<()> {
        if data_end > self.end {
            return Err(incomplete(&format!(
                "part {} is shorter than its headers say",
                self.v + 1
            )));
        }
        Ok(())
    }
}

// ---------------------------------------------------------------- RAR 5

/// A RAR 5 header, decrypted if need be, and where its data area starts.
struct Header5 {
    body: Vec<u8>,
    data: u64,
}

async fn header5(parts: &Parts, pos: u64, key: Option<&Key>) -> Result<Header5> {
    let (raw, data_at) = match key {
        None => {
            let b = parts.read(pos, 14).await?;
            let mut cur = Cur::new(&b[4.min(b.len())..]);
            let size = cur.vint()?;
            let total = 4 + cur.i as u64 + size;
            if size == 0 || total > MAX_HEADER {
                return Err(damaged("a header has a wrong size"));
            }
            (parts.read_exact(pos, total as usize).await?, pos + total)
        }
        Some(k) => {
            let iv: [u8; 16] = parts.read_exact(pos, 16).await?.try_into().unwrap();
            let mut first = parts.read_exact(pos + 16, 16).await?;
            k.cbc_decrypt(&iv, &mut first);
            let mut cur = Cur::new(&first[4..]);
            let size = cur.vint().map_err(|_| wrong_password())?;
            let total = 4 + cur.i as u64 + size;
            if size == 0 || total > MAX_HEADER {
                return Err(wrong_password());
            }
            let padded = total.div_ceil(16) * 16;
            let mut all = parts.read_exact(pos + 16, padded as usize).await?;
            k.cbc_decrypt(&iv, &mut all);
            all.truncate(total as usize);
            (all, pos + 16 + padded)
        }
    };
    let want = u32::from_le_bytes(raw[..4].try_into().unwrap());
    if crc32(&raw[4..]) != want {
        return Err(if key.is_some() {
            wrong_password()
        } else {
            damaged("a header's checksum is wrong")
        });
    }
    let mut cur = Cur::new(&raw[4..]);
    cur.vint()?;
    Ok(Header5 {
        body: raw[4 + cur.i..].to_vec(),
        data: data_at,
    })
}

/// The encryption fields of RAR 5 (archive header or file record): (count, salt, iv or
/// nothing, check value).
/// KDF count, salt, IV (file records only) and the password check value, if valid.
type CryptFields = (u8, Vec<u8>, Option<[u8; 16]>, Option<[u8; 8]>);

fn crypt5(cur: &mut Cur, with_iv: bool) -> Result<CryptFields> {
    if cur.vint()? != 0 {
        return Err(VfsError::Unsupported("an unknown RAR encryption".into()));
    }
    let flags = cur.vint()?;
    let count = cur.u8()?;
    let salt = cur.take(16)?.to_vec();
    let iv = if with_iv {
        Some(cur.take(16)?.try_into().unwrap())
    } else {
        None
    };
    let check = if flags & 1 != 0 {
        let c = cur.take(12)?;
        let sum = Sha256::digest(&c[..8]);
        (sum[..4] == c[8..12]).then(|| c[..8].try_into().unwrap())
    } else {
        None
    };
    Ok((count, salt, iv, check))
}

async fn rar5_volume(
    parts: &Parts,
    span @ Span { start, end, .. }: Span,
    password: Option<&str>,
    keys: &mut Keys,
    c: &mut Collect,
) -> Result<Volume> {
    if !parts.read_exact(start, 8).await?.starts_with(SIG5) {
        return Err(damaged("a part is not a RAR 5 archive"));
    }
    let mut pos = start + 8;
    let mut hkey: Option<Key> = None;
    while pos < end {
        let h = header5(parts, pos, hkey.as_ref()).await?;
        let mut cur = Cur::new(&h.body);
        let kind = cur.vint()?;
        let flags = cur.vint()?;
        let extra = if flags & 1 != 0 { cur.vint()? } else { 0 };
        let data = if flags & 2 != 0 { cur.vint()? } else { 0 };
        let extra_at = h
            .body
            .len()
            .checked_sub(extra as usize)
            .ok_or_else(|| damaged("a header's extra area is too large"))?;
        let next = h.data + data;
        span.holds(next)?;
        match kind {
            4 => {
                // Archive encryption: every header after this one is encrypted.
                let (count, salt, _, check) = crypt5(&mut cur, false)?;
                let pw = password.ok_or_else(needs_password)?;
                let (key, got) = keys.rar5(pw, &salt, count)?;
                if check.is_some_and(|ch| ch != got) {
                    return Err(wrong_password());
                }
                hkey = Some(Key::new(&key));
            }
            2 => {
                let fflags = cur.vint()?;
                let size = cur.vint()?;
                cur.vint()?; // attributes
                let mtime = if fflags & 2 != 0 {
                    i64::from(cur.u32()?)
                } else {
                    0
                };
                if fflags & 4 != 0 {
                    cur.u32()?;
                }
                let comp = cur.vint()?;
                cur.vint()?; // host OS
                let nlen = cur.vint()? as usize;
                let name = String::from_utf8_lossy(cur.take(nlen)?).into_owned();
                let mut cipher = None;
                let mut locked = None;
                let mut x = Cur::new(&h.body[extra_at..]);
                while x.i < x.b.len() {
                    let size = x.vint()? as usize;
                    let rec_end = x.i + size;
                    let rtype = x.vint()?;
                    if rtype == 1 {
                        let mut r = Cur::new(x.b.get(x.i..rec_end).unwrap_or(&[]));
                        let (count, salt, iv, check) = crypt5(&mut r, true)?;
                        match password {
                            None => locked = Some("encrypted".to_string()),
                            Some(pw) => {
                                let (key, got) = keys.rar5(pw, &salt, count)?;
                                if check.is_some_and(|ch| ch != got) {
                                    locked = Some("encrypted".into()); // a wrong password
                                } else {
                                    cipher = Some(Cipher {
                                        key: Key::new(&key),
                                        iv: iv.unwrap(),
                                    });
                                }
                            }
                        }
                    }
                    x.i = rec_end;
                }
                let is_dir = fflags & 1 != 0;
                if let Some(path) = clean_path(&name) {
                    let p = Pending {
                        item: Item {
                            path,
                            is_dir,
                            size: if is_dir { 0 } else { size },
                            mtime,
                            compressed: (comp >> 7) & 7 != 0,
                            encrypted: cipher.is_some() || locked.is_some(),
                            data: Data::Stored(0),
                        },
                        segs: vec![(h.data, data)],
                        cipher,
                        stored: (comp >> 7) & 7 == 0,
                        locked,
                    };
                    c.piece(flags & 8 != 0, flags & 0x10 != 0, p)?;
                }
            }
            5 => {
                let eflags = cur.vint()?;
                return Ok(Volume {
                    more: eflags & 1 != 0,
                });
            }
            _ => {} // main header, service headers (comments, recovery data)
        }
        pos = next;
    }
    Err(damaged("a part ends without its end header"))
}

// ---------------------------------------------------------------- RAR 4

/// RAR 4 Unicode names: the ASCII name, a zero, then the names' high bytes in a small code.
fn rar4_name(raw: &[u8], unicode: bool) -> String {
    if !unicode {
        return raw.iter().map(|&b| b as char).collect();
    }
    let Some(z) = raw.iter().position(|&b| b == 0) else {
        return String::from_utf8_lossy(raw).into_owned();
    };
    let (name, enc) = (&raw[..z], &raw[z + 1..]);
    let mut out: Vec<u16> = Vec::new();
    let Some(&high) = enc.first() else {
        return String::from_utf8_lossy(name).into_owned();
    };
    let (mut i, mut flags, mut bits) = (1usize, 0u8, 0u8);
    let at = |k: usize| enc.get(k).copied().unwrap_or(0);
    while i < enc.len() {
        if bits == 0 {
            flags = at(i);
            i += 1;
            bits = 8;
        }
        match flags >> 6 {
            0 => {
                out.push(u16::from(at(i)));
                i += 1;
            }
            1 => {
                out.push(u16::from(at(i)) | (u16::from(high) << 8));
                i += 1;
            }
            2 => {
                out.push(u16::from(at(i)) | (u16::from(at(i + 1)) << 8));
                i += 2;
            }
            _ => {
                let mut len = at(i);
                i += 1;
                if len & 0x80 != 0 {
                    let corr = at(i);
                    i += 1;
                    len = (len & 0x7f) + 2;
                    for _ in 0..len {
                        let b = name.get(out.len()).copied().unwrap_or(0);
                        out.push(u16::from(b.wrapping_add(corr)) | (u16::from(high) << 8));
                    }
                } else {
                    for _ in 0..len + 2 {
                        out.push(u16::from(name.get(out.len()).copied().unwrap_or(0)));
                    }
                }
            }
        }
        flags <<= 2;
        bits -= 2;
    }
    String::from_utf16_lossy(&out)
}

async fn rar4_volume(
    parts: &Parts,
    span @ Span { start, end, .. }: Span,
    password: Option<&str>,
    keys: &mut Keys,
    c: &mut Collect,
) -> Result<Volume> {
    if !parts.read_exact(start, 7).await?.starts_with(SIG4) {
        return Err(damaged("a part is not a RAR 4 archive"));
    }
    let mut pos = start + 7;
    let mut encrypted_headers = false;
    while pos < end {
        let (h, data_at) = if encrypted_headers {
            let pw = password.ok_or_else(needs_password)?;
            let salt = parts.read_exact(pos, 8).await?;
            let (key, iv) = keys.rar4(pw, &salt);
            let k = Key::new(&key);
            let mut first = parts.read_exact(pos + 8, 16).await?;
            k.cbc_decrypt(&iv, &mut first);
            let size = u64::from(u16::from_le_bytes([first[5], first[6]]));
            if size < 7 {
                return Err(wrong_password());
            }
            let padded = size.div_ceil(16) * 16;
            let mut all = parts.read_exact(pos + 8, padded as usize).await?;
            k.cbc_decrypt(&iv, &mut all);
            all.truncate(size as usize);
            (all, pos + 8 + padded)
        } else {
            let b = parts.read_exact(pos, 7).await?;
            let size = u64::from(u16::from_le_bytes([b[5], b[6]]));
            if size < 7 {
                return Err(damaged("a header has a wrong size"));
            }
            (parts.read_exact(pos, size as usize).await?, pos + size)
        };
        let want = u16::from_le_bytes([h[0], h[1]]);
        let kind = h[2];
        let flags = u16::from_le_bytes([h[3], h[4]]);
        if (crc32(&h[2..]) & 0xffff) as u16 != want && kind != 0x7b {
            return Err(if encrypted_headers {
                wrong_password()
            } else {
                damaged("a header's checksum is wrong")
            });
        }
        let mut cur = Cur::new(&h);
        cur.take(7)?;
        let mut add = if flags & 0x8000 != 0 {
            u64::from(cur.u32()?)
        } else {
            0
        };
        match kind {
            0x73 => encrypted_headers = flags & 0x80 != 0,
            0x74 => {
                cur.u32()?; // unpacked size, low
                let mut size = u64::from(Cur::new(&h[11..15]).u32()?);
                let _host = cur.u8()?;
                cur.u32()?; // CRC
                let ftime = cur.u32()?;
                let version = cur.u8()?;
                let method = cur.u8()?;
                let nlen = cur.u16()? as usize;
                cur.u32()?; // attributes
                if flags & 0x100 != 0 {
                    add |= u64::from(cur.u32()?) << 32;
                    size |= u64::from(cur.u32()?) << 32;
                }
                let name = rar4_name(cur.take(nlen)?, flags & 0x200 != 0);
                let salt = if flags & 0x400 != 0 {
                    Some(cur.take(8)?.to_vec())
                } else {
                    None
                };
                let is_dir = flags & 0xe0 == 0xe0;
                let mut cipher = None;
                let mut locked = None;
                if flags & 4 != 0 && !is_dir {
                    match (password, salt, version >= 29) {
                        (_, _, false) | (_, None, _) => {
                            locked = Some("RAR 2 encryption".to_string());
                        }
                        (None, _, _) => locked = Some("encrypted".into()),
                        (Some(pw), Some(s), true) => {
                            let (key, iv) = keys.rar4(pw, &s);
                            cipher = Some(Cipher {
                                key: Key::new(&key),
                                iv,
                            });
                        }
                    }
                }
                let mtime = dos_time((ftime >> 16) as u16, ftime as u16);
                if let Some(path) = clean_path(&name.replace('\\', "/")) {
                    let p = Pending {
                        item: Item {
                            path,
                            is_dir,
                            size: if is_dir { 0 } else { size },
                            mtime,
                            compressed: method != 0x30,
                            encrypted: flags & 4 != 0,
                            data: Data::Stored(0),
                        },
                        segs: vec![(data_at, add)],
                        cipher,
                        stored: method == 0x30,
                        locked,
                    };
                    c.piece(flags & 1 != 0, flags & 2 != 0, p)?;
                }
            }
            0x7b => {
                return Ok(Volume {
                    more: flags & 1 != 0,
                });
            }
            _ => {}
        }
        span.holds(data_at + add)?;
        pos = data_at + add;
    }
    // Old RAR versions end a part without an end header.
    Ok(Volume { more: false })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unicode_names() {
        // "Grüße.mkv": ASCII "Gr?e.mkv"-like part, then high byte 0 and 16-bit characters.
        let mut raw = b"Grusse.mkv\0".to_vec();
        raw.push(0); // high byte
        let chars: Vec<u16> = "Grüße.mkv".encode_utf16().collect();
        for group in chars.chunks(4) {
            raw.push(0xAAu8 >> (2 * (4 - group.len())) << (2 * (4 - group.len())));
            for ch in group {
                raw.extend_from_slice(&ch.to_le_bytes());
            }
        }
        assert_eq!(rar4_name(&raw, true), "Grüße.mkv");
        assert_eq!(rar4_name(b"plain.mkv", false), "plain.mkv");
    }

    #[test]
    fn rar5_check_value_is_stable() {
        let (k1, c1) = rar5_keys("secret", &[7; 16], 4);
        let (k2, c2) = rar5_keys("secret", &[7; 16], 4);
        let (_, c3) = rar5_keys("Secret", &[7; 16], 4);
        assert_eq!((k1, c1), (k2, c2));
        assert_ne!(c1, c3);
    }
}
