//! RAR 4 and 5 archives written by a small test writer from the format descriptions (no RAR
//! program is needed), read back through `ArchiveSource`. Where 7-Zip is installed,
//! `written_archives_agree_with_7zip` has it test and extract the same archives, so the writer,
//! and with it the reader, are checked against an independent implementation.

use std::path::Path;
use std::sync::Arc;

use aes::cipher::{BlockCipherEncrypt, KeyInit};
use sha2::{Digest, Sha256};

use super::rar::{rar4_key, rar5_keys};
use super::*;
use crate::LocalSource;

const PW: &str = "kojote-2026!";

fn sample(len: usize, seed: u32) -> Vec<u8> {
    let mut x = seed.wrapping_mul(2_654_435_761).wrapping_add(7);
    (0..len)
        .map(|_| {
            x = x.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (x >> 16) as u8
        })
        .collect()
}

fn crc(b: &[u8]) -> u32 {
    let mut c = flate2::Crc::new();
    c.update(b);
    c.sum()
}

fn cbc_encrypt(key: &[u8], iv: &[u8; 16], data: &[u8]) -> Vec<u8> {
    let mut out = data.to_vec();
    out.resize(data.len().div_ceil(16) * 16, 0);
    let mut prev = *iv;
    let (blocks, _) = out.as_chunks_mut::<16>();
    for chunk in blocks {
        let mut b = [0u8; 16];
        for i in 0..16 {
            b[i] = chunk[i] ^ prev[i];
        }
        let mut blk = aes::Block::from(b);
        if key.len() == 16 {
            aes::Aes128::new_from_slice(key)
                .unwrap()
                .encrypt_block(&mut blk);
        } else {
            aes::Aes256::new_from_slice(key)
                .unwrap()
                .encrypt_block(&mut blk);
        }
        chunk.copy_from_slice(&blk);
        prev.copy_from_slice(chunk);
    }
    out
}

pub(super) struct File {
    pub name: String,
    pub data: Vec<u8>,
    pub dir: bool,
}

pub(super) fn file(name: &str, data: Vec<u8>) -> File {
    File {
        name: name.into(),
        data,
        dir: false,
    }
}

/// How the writer lays an archive out.
#[derive(Clone, Copy)]
pub(super) struct Opts {
    /// Encrypt file data with `PW`.
    pub encrypt: bool,
    /// Encrypt the headers too (`-hp`).
    pub headers: bool,
    /// At most this many data bytes per part; files are cut across parts.
    pub per_part: usize,
}

/// One file piece in one part: its file, its packed bytes, and whether it continues.
struct Piece<'a> {
    f: &'a File,
    packed: Vec<u8>,
    before: bool,
    after: bool,
}

/// Pack each file (encrypted if asked, by `pack`) and cut the packed bytes over parts.
fn layout<'a>(
    files: &'a [File],
    per_part: usize,
    pack: impl Fn(&File) -> Vec<u8>,
) -> Vec<Vec<Piece<'a>>> {
    let mut parts: Vec<Vec<Piece>> = vec![Vec::new()];
    let mut used = 0usize;
    for f in files {
        let packed = pack(f);
        let mut at = 0usize;
        loop {
            let room = per_part - used;
            let take = room.min(packed.len() - at);
            let last = at + take == packed.len();
            parts.last_mut().unwrap().push(Piece {
                f,
                packed: packed[at..at + take].to_vec(),
                before: at > 0,
                after: !last,
            });
            used += take;
            at += take;
            if last {
                break;
            }
            parts.push(Vec::new());
            used = 0;
        }
    }
    parts
}

// ---------------------------------------------------------------- RAR 5 writer

fn vint(mut v: u64) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let b = (v & 0x7f) as u8;
        v >>= 7;
        if v == 0 {
            out.push(b);
            return out;
        }
        out.push(b | 0x80);
    }
}

const COUNT: u8 = 5; // 2^5 PBKDF2 rounds keep the tests fast; RAR itself uses 15

fn crypt_fields(salt: &[u8; 16], iv: Option<&[u8; 16]>) -> Vec<u8> {
    let (_, check) = rar5_keys(PW, salt, COUNT);
    let mut r = vint(0);
    r.extend(vint(1)); // check value present
    r.push(COUNT);
    r.extend_from_slice(salt);
    if let Some(iv) = iv {
        r.extend_from_slice(iv);
    }
    r.extend_from_slice(&check);
    r.extend_from_slice(&Sha256::digest(check)[..4]);
    r
}

fn rar5_header(
    kind: u64,
    flags: u64,
    fields: &[u8],
    extra: &[u8],
    data: Option<u64>,
    hkey: Option<&[u8; 32]>,
    n: &mut u8,
) -> Vec<u8> {
    let mut body = vint(kind);
    let f = flags | if extra.is_empty() { 0 } else { 1 } | if data.is_some() { 2 } else { 0 };
    body.extend(vint(f));
    if !extra.is_empty() {
        body.extend(vint(extra.len() as u64));
    }
    if let Some(d) = data {
        body.extend(vint(d));
    }
    body.extend_from_slice(fields);
    body.extend_from_slice(extra);
    let mut h = vint(body.len() as u64);
    h.extend(body);
    let mut out = crc(&h).to_le_bytes().to_vec();
    out.extend(h);
    match hkey {
        None => out,
        Some(k) => {
            *n += 1;
            let iv = [*n; 16];
            let mut e = iv.to_vec();
            e.extend(cbc_encrypt(k, &iv, &out));
            e
        }
    }
}

pub(super) fn write_rar5(dir: &Path, base: &str, files: &[File], o: Opts) -> Vec<String> {
    let fsalt = [3u8; 16];
    let fiv = [9u8; 16];
    let hsalt = [5u8; 16];
    let (fkey, _) = rar5_keys(PW, &fsalt, COUNT);
    let (hkey, _) = rar5_keys(PW, &hsalt, COUNT);
    let hkey = o.headers.then_some(&hkey);
    let parts = layout(files, o.per_part, |f| {
        if o.encrypt && !f.dir {
            cbc_encrypt(&fkey, &fiv, &f.data)
        } else {
            f.data.clone()
        }
    });
    let n = parts.len();
    let mut names = Vec::new();
    let mut ivn = 0u8;
    for (v, pieces) in parts.iter().enumerate() {
        let mut out = b"Rar!\x1a\x07\x01\x00".to_vec();
        if o.headers {
            out.extend(rar5_header(
                4,
                0,
                &crypt_fields(&hsalt, None),
                &[],
                None,
                None,
                &mut ivn,
            ));
        }
        let mut main = vint(if n > 1 {
            1 | if v > 0 { 2 } else { 0 }
        } else {
            0
        });
        if v > 0 {
            main.extend(vint(v as u64));
        }
        out.extend(rar5_header(1, 0, &main, &[], None, hkey, &mut ivn));
        for p in pieces {
            let f = p.f;
            let mut fields = vint(if f.dir { 1 } else { 0 } | 2 | 4);
            fields.extend(vint(f.data.len() as u64));
            fields.extend(vint(0x20));
            fields.extend_from_slice(&1_700_000_000u32.to_le_bytes());
            let c = if p.after {
                crc(&p.packed)
            } else {
                crc(&f.data)
            };
            fields.extend_from_slice(&c.to_le_bytes());
            fields.extend(vint(0)); // stored
            fields.extend(vint(1)); // Unix
            fields.extend(vint(f.name.len() as u64));
            fields.extend_from_slice(f.name.as_bytes());
            let mut extra = Vec::new();
            if o.encrypt && !f.dir {
                let rec = crypt_fields(&fsalt, Some(&fiv));
                let mut r = vint(1);
                r.extend(rec);
                extra.extend(vint(r.len() as u64));
                extra.extend(r);
            }
            let flags = if p.before { 8 } else { 0 } | if p.after { 0x10 } else { 0 };
            out.extend(rar5_header(
                2,
                flags,
                &fields,
                &extra,
                Some(p.packed.len() as u64),
                hkey,
                &mut ivn,
            ));
            out.extend_from_slice(&p.packed);
        }
        out.extend(rar5_header(
            5,
            0,
            &vint(if v + 1 < n { 1 } else { 0 }),
            &[],
            None,
            hkey,
            &mut ivn,
        ));
        let name = if n > 1 {
            format!("{base}.part{}.rar", v + 1)
        } else {
            format!("{base}.rar")
        };
        std::fs::write(dir.join(&name), out).unwrap();
        names.push(name);
    }
    names
}

// ---------------------------------------------------------------- RAR 4 writer

fn rar4_block(kind: u8, flags: u16, fields: &[u8], hkey: Option<&[u8; 8]>) -> Vec<u8> {
    let size = (7 + fields.len()) as u16;
    let mut h = vec![0, 0, kind];
    h.extend_from_slice(&flags.to_le_bytes());
    h.extend_from_slice(&size.to_le_bytes());
    h.extend_from_slice(fields);
    let c = (crc(&h[2..]) & 0xffff) as u16;
    h[..2].copy_from_slice(&c.to_le_bytes());
    match hkey {
        None => h,
        Some(salt) => {
            let (key, iv) = rar4_key(PW, salt);
            let mut out = salt.to_vec();
            out.extend(cbc_encrypt(&key, &iv, &h));
            out
        }
    }
}

/// RAR 4 Unicode name: ASCII part, a zero, high byte 0, then 16-bit characters.
fn rar4_unicode(name: &str) -> Vec<u8> {
    let mut raw: Vec<u8> = name
        .chars()
        .map(|c| if c.is_ascii() { c as u8 } else { b'_' })
        .collect();
    raw.push(0);
    raw.push(0);
    let chars: Vec<u16> = name.encode_utf16().collect();
    for g in chars.chunks(4) {
        raw.push((0xAAu8 >> (2 * (4 - g.len()))) << (2 * (4 - g.len())));
        for ch in g {
            raw.extend_from_slice(&ch.to_le_bytes());
        }
    }
    raw
}

/// RAR 4 sets use the old names: `base.rar`, `base.r00`, `base.r01` …
pub(super) fn write_rar4(dir: &Path, base: &str, files: &[File], o: Opts) -> Vec<String> {
    let fsalt = [4u8; 8];
    let hsalt = [6u8; 8];
    let (fkey, fiv) = rar4_key(PW, &fsalt);
    let hkey = o.headers.then_some(&hsalt);
    let parts = layout(files, o.per_part, |f| {
        if o.encrypt && !f.dir {
            cbc_encrypt(&fkey, &fiv, &f.data)
        } else {
            f.data.clone()
        }
    });
    let n = parts.len();
    let mut names = Vec::new();
    for (v, pieces) in parts.iter().enumerate() {
        let mut out = b"Rar!\x1a\x07\x00".to_vec();
        let mflags = if n > 1 { 1 } else { 0 }
            | if o.headers { 0x80 } else { 0 }
            | if v == 0 { 0x100 } else { 0 };
        out.extend(rar4_block(0x73, mflags, &[0; 6], None));
        for p in pieces {
            let f = p.f;
            let unicode = !f.name.is_ascii();
            let name = if unicode {
                rar4_unicode(&f.name)
            } else {
                f.name.clone().into_bytes()
            };
            let enc = o.encrypt && !f.dir;
            let mut flags = 0x8000u16;
            flags |= if p.before { 1 } else { 0 } | if p.after { 2 } else { 0 };
            if enc {
                flags |= 4 | 0x400;
            }
            if unicode {
                flags |= 0x200;
            }
            if f.dir {
                flags |= 0xe0;
            }
            let mut fl = (p.packed.len() as u32).to_le_bytes().to_vec();
            fl.extend_from_slice(&(f.data.len() as u32).to_le_bytes());
            fl.push(3); // Unix
            let c = if p.after {
                crc(&p.packed)
            } else {
                crc(&f.data)
            };
            fl.extend_from_slice(&c.to_le_bytes());
            let date = ((2024u32 - 1980) << 9) | (5 << 5) | 1;
            fl.extend_from_slice(&((date << 16) | (12 << 11)).to_le_bytes());
            fl.push(29);
            fl.push(0x30);
            fl.extend_from_slice(&(name.len() as u16).to_le_bytes());
            fl.extend_from_slice(&(if f.dir { 0x41ED } else { 0x81A4u32 }).to_le_bytes());
            fl.extend_from_slice(&name);
            if enc {
                fl.extend_from_slice(&fsalt);
            }
            out.extend(rar4_block(0x74, flags, &fl, hkey));
            out.extend_from_slice(&p.packed);
        }
        out.extend(rar4_block(0x7b, if v + 1 < n { 1 } else { 0 }, &[], hkey));
        let name = if v == 0 {
            format!("{base}.rar")
        } else {
            format!("{base}.r{:02}", v - 1)
        };
        std::fs::write(dir.join(&name), out).unwrap();
        names.push(name);
    }
    names
}

// ---------------------------------------------------------------- tests

fn files() -> Vec<File> {
    vec![
        File {
            name: "Film (2019)".into(),
            data: Vec::new(),
            dir: true,
        },
        file("Film (2019)/film.mkv", sample(300_000, 1)),
        file("Film (2019)/Grüße.nfo", b"Hallo".to_vec()),
        file("Film (2019)/sample.mkv", sample(40_001, 2)),
    ]
}

async fn open(dir: &Path, first: &str, password: Option<&str>) -> Result<ArchiveSource> {
    let p = VPath::new(dir.join(first).to_string_lossy());
    let o = ArchiveOptions {
        password: password.map(String::from),
        ..ArchiveOptions::default()
    };
    ArchiveSource::open(Arc::new(LocalSource), &p, o).await
}

async fn check_all(src: &ArchiveSource, fs: &[File]) {
    for f in fs.iter().filter(|f| !f.dir) {
        let p = VPath::new(format!("/{}", f.name));
        assert_eq!(
            src.stat(&p).await.unwrap().size,
            f.data.len() as u64,
            "{}",
            f.name
        );
        // Whole, in odd steps, and at offsets that are not block-aligned.
        let mut got = Vec::new();
        while got.len() < f.data.len() {
            got.extend_from_slice(&src.read_at(&p, got.len() as u64, 65_537).await.unwrap());
        }
        assert_eq!(got, f.data, "{}", f.name);
        for off in [1u64, 15, 16, 17, 99_999, 150_000] {
            if off < f.data.len() as u64 {
                let b = src.read_at(&p, off, 33).await.unwrap();
                let end = (off as usize + 33).min(f.data.len());
                assert_eq!(&b[..], &f.data[off as usize..end], "{} at {off}", f.name);
            }
        }
    }
}

/// Issue #194: the RAR set the share conformance suites upload (`tests/fixtures/rar`, read by
/// `tests/common/archive_share.rs`): stored, in three parts, with encrypted data and headers.
/// `COYOTL_WRITE_FIXTURES=1` writes it again.
#[test]
fn share_fixtures_are_current() {
    let d = tempfile::tempdir().unwrap();
    let fs = vec![file("Heat (1995)/Heat.1995.1080p.mkv", sample(100_000, 11))];
    let o = Opts {
        encrypt: true,
        headers: true,
        per_part: 40_000,
    };
    let names = write_rar5(d.path(), "heat", &fs, o);
    assert_eq!(
        names,
        ["heat.part1.rar", "heat.part2.rar", "heat.part3.rar"]
    );
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/rar");
    if std::env::var_os("COYOTL_WRITE_FIXTURES").is_some() {
        std::fs::create_dir_all(&dir).unwrap();
        for n in &names {
            std::fs::copy(d.path().join(n), dir.join(n)).unwrap();
        }
    }
    for n in &names {
        let fresh = std::fs::read(d.path().join(n)).unwrap();
        let kept = std::fs::read(dir.join(n)).unwrap_or_default();
        assert!(
            fresh == kept,
            "{n} differs from the writer's: run with COYOTL_WRITE_FIXTURES=1"
        );
    }
}

#[tokio::test]
async fn rar5_stored_split_encrypted() {
    let fs = files();
    for (encrypt, headers) in [(false, false), (true, false), (true, true)] {
        let d = tempfile::tempdir().unwrap();
        let o = Opts {
            encrypt,
            headers,
            per_part: 120_000,
        };
        let names = write_rar5(d.path(), "film", &fs, o);
        assert_eq!(names.len(), 3, "the film is cut over parts");
        assert_eq!(names[1], "film.part2.rar");
        let src = open(d.path(), &names[0], Some(PW)).await.unwrap();
        assert_eq!(src.format(), ArchiveFormat::Rar);
        assert_eq!(src.parts().len(), 3);
        check_all(&src, &fs).await;
        assert_eq!(
            src.stat(&VPath::new("/Film (2019)/film.mkv"))
                .await
                .unwrap()
                .mtime,
            1_700_000_000
        );
        assert_eq!(src.entries().iter().all(|e| e.encrypted), encrypt);

        // Without the password: listed but locked, or nothing at all with encrypted headers.
        match open(d.path(), &names[0], None).await {
            Ok(src) => {
                assert!(encrypt && !headers || !encrypt);
                let e = &src.entries()[0];
                assert_eq!(e.unsupported.is_some(), encrypt);
            }
            Err(e) => assert!(headers && matches!(e, VfsError::Auth(_)), "{e}"),
        }
        if encrypt {
            let wrong = open(d.path(), &names[0], Some("nope")).await;
            match wrong {
                Ok(src) => assert!(
                    !headers && src.entries()[0].unsupported.is_some(),
                    "the check value refuses it"
                ),
                Err(e) => assert!(headers && matches!(e, VfsError::Auth(_)), "{e}"),
            }
        }
    }
}

#[tokio::test]
async fn rar4_stored_split_encrypted() {
    let fs = files();
    for (encrypt, headers) in [(false, false), (true, false), (true, true)] {
        let d = tempfile::tempdir().unwrap();
        let o = Opts {
            encrypt,
            headers,
            per_part: 120_000,
        };
        let names = write_rar4(d.path(), "film", &fs, o);
        assert_eq!(names[1], "film.r00");
        let src = open(d.path(), &names[0], Some(PW)).await.unwrap();
        assert_eq!(src.parts().len(), names.len());
        check_all(&src, &fs).await;
        assert!(
            src.entries()
                .iter()
                .any(|e| e.path.as_str() == "/Film (2019)/Grüße.nfo")
        );
        if headers {
            let e = open(d.path(), &names[0], Some("nope"))
                .await
                .err()
                .expect("wrong password");
            assert!(matches!(e, VfsError::Auth(_)), "{e}");
        }
    }
}

#[tokio::test]
async fn missing_and_compressed_parts() {
    let d = tempfile::tempdir().unwrap();
    let names = write_rar5(
        d.path(),
        "film",
        &files(),
        Opts {
            encrypt: false,
            headers: false,
            per_part: 120_000,
        },
    );
    std::fs::remove_file(d.path().join(names.last().unwrap())).unwrap();
    let e = open(d.path(), &names[0], None)
        .await
        .err()
        .expect("the last part is missing");
    assert!(matches!(e, VfsError::NotFound(_)), "{e}");

    // A compressed entry (method 1 in the compression field) is listed, not read.
    let d = tempfile::tempdir().unwrap();
    let names = write_rar5(
        d.path(),
        "c",
        &[file("a.mkv", b"0123456789".to_vec())],
        Opts {
            encrypt: false,
            headers: false,
            per_part: 1 << 20,
        },
    );
    let path = d.path().join(&names[0]);
    let mut b = std::fs::read(&path).unwrap();
    // Find the file header's compression field (stored = 0) after the CRC and set method 1.
    let at = b.windows(5).position(|w| w == b"a.mkv").unwrap() - 3; // ..., comp, host, len, name
    assert_eq!(b[at], 0);
    b[at] = 0x80; // method 1 is the value 0x80, a two-byte vint: 0x80 0x01
    b.insert(at + 1, 0x01);
    // Fix the header's size and CRC.
    let start = 8; // after the signature
    let main_len = 4 + 1 + b[start + 4] as usize;
    let h = start + main_len;
    b[h + 4] += 1;
    let size = b[h + 4] as usize;
    let c = crc(&b[h + 4..h + 5 + size]);
    b[h..h + 4].copy_from_slice(&c.to_le_bytes());
    std::fs::write(&path, b).unwrap();
    let src = open(d.path(), &names[0], None).await.unwrap();
    assert_eq!(
        src.entries()[0].unsupported.as_deref(),
        Some("compressed RAR")
    );
    assert!(matches!(
        src.read_at(&VPath::new("/a.mkv"), 0, 4).await,
        Err(VfsError::Unsupported(_))
    ));
}

/// Issue #205: missing and short parts make the set Incomplete; Quick reads only the first.
#[tokio::test]
async fn incomplete_sets_and_the_first_part_only() {
    let split = Opts {
        encrypt: false,
        headers: false,
        per_part: 120_000,
    };
    for rar5 in [true, false] {
        let d = tempfile::tempdir().unwrap();
        let names = if rar5 {
            write_rar5(d.path(), "film", &files(), split)
        } else {
            write_rar4(d.path(), "film", &files(), split)
        };
        assert!(names.len() >= 3, "{names:?}");

        // Quick: the first part's headers give every file that starts there, with its size.
        let first = VPath::new(d.path().join(&names[0]).to_string_lossy());
        let quick = ArchiveOptions {
            first_part_only: true,
            ..ArchiveOptions::default()
        };
        let src = ArchiveSource::open(Arc::new(LocalSource), &first, quick.clone())
            .await
            .unwrap();
        let film = src
            .entries()
            .into_iter()
            .find(|e| e.path.as_str() == "/Film (2019)/film.mkv")
            .unwrap();
        assert_eq!(film.size, 300_000);

        // A part shorter than its headers say.
        let mid = d.path().join(&names[1]);
        let b = std::fs::read(&mid).unwrap();
        std::fs::write(&mid, &b[..b.len() - 5000]).unwrap();
        let e = open(d.path(), &names[0], None).await.err().unwrap();
        assert_eq!(
            ArchiveProblem::of(&e),
            Some(ArchiveProblem::Incomplete(
                "part 2 is shorter than its headers say".into()
            )),
            "rar5 {rar5}: {e}"
        );
        std::fs::write(&mid, &b).unwrap();

        // The last part is missing: named by its number; Quick does not notice.
        std::fs::remove_file(d.path().join(names.last().unwrap())).unwrap();
        let e = open(d.path(), &names[0], None).await.err().unwrap();
        assert_eq!(
            ArchiveProblem::of(&e),
            Some(ArchiveProblem::Incomplete(format!(
                "part {} is missing",
                names.len()
            ))),
            "rar5 {rar5}: {e}"
        );
        assert!(
            ArchiveSource::open(Arc::new(LocalSource), &first, quick)
                .await
                .is_ok()
        );
    }
}

/// 7-Zip tests and extracts what the writer made; skipped where 7-Zip is not installed.
#[test]
fn written_archives_agree_with_7zip() {
    let Some(seven) = ["7zz", "7z"]
        .into_iter()
        .find(|c| std::process::Command::new(c).arg("i").output().is_ok())
    else {
        eprintln!("7-Zip not installed: skipped");
        return;
    };
    let fs = files();
    for v5 in [true, false] {
        for (encrypt, headers) in [(false, false), (true, false), (true, true)] {
            let d = tempfile::tempdir().unwrap();
            let o = Opts {
                encrypt,
                headers,
                per_part: 120_000,
            };
            let names = if v5 {
                write_rar5(d.path(), "film", &fs, o)
            } else {
                write_rar4(d.path(), "film", &fs, o)
            };
            let out = std::process::Command::new(seven)
                .current_dir(d.path())
                .args(["x", "-y", "-oout", &format!("-p{PW}"), &names[0]])
                .output()
                .unwrap();
            let log = String::from_utf8_lossy(&out.stdout).into_owned()
                + &String::from_utf8_lossy(&out.stderr);
            assert!(
                out.status.success(),
                "RAR{} enc={encrypt} hp={headers}: {log}",
                if v5 { 5 } else { 4 }
            );
            for f in fs.iter().filter(|f| !f.dir) {
                let got = std::fs::read(d.path().join("out").join(&f.name)).unwrap();
                assert_eq!(got, f.data, "RAR{} {}", if v5 { 5 } else { 4 }, f.name);
            }
        }
    }
}
