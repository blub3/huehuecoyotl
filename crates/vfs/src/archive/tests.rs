//! Archives built in the test itself, read back through `ArchiveSource` on the local source.

use std::io::Write;
use std::path::Path;
use std::sync::Arc;

use flate2::Compression;
use flate2::write::{DeflateEncoder, GzEncoder};

use super::*;
use crate::LocalSource;

/// Bytes that compress somewhat and differ everywhere.
pub(super) fn sample(len: usize, seed: u32) -> Vec<u8> {
    let mut x = seed.wrapping_mul(2_654_435_761).wrapping_add(1);
    (0..len)
        .map(|i| {
            x = x.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            if i % 7 < 3 {
                (i / 7) as u8
            } else {
                (x >> 16) as u8
            }
        })
        .collect()
}

fn crc(data: &[u8]) -> u32 {
    let mut c = flate2::Crc::new();
    c.update(data);
    c.sum()
}

/// How [`ZipW`] encrypts an entry (issue #215).
#[derive(Clone, Copy)]
pub(super) enum Enc<'a> {
    None,
    ZipCrypto(&'a str),
    /// Password, strength (1 to 3), AE version (1 or 2).
    Aes(&'a str, u8, u16),
}

/// A minimal ZIP writer: stored or Deflate entries, optionally ZIP64 records, optionally
/// spanned over parts of `split` bytes (offsets then count per part).
pub(super) struct ZipW {
    out: Vec<u8>,
    cd: Vec<u8>,
    count: u16,
    zip64: bool,
    split: Option<u64>,
}

impl ZipW {
    pub(super) fn new(zip64: bool, split: Option<u64>) -> Self {
        Self {
            out: Vec::new(),
            cd: Vec::new(),
            count: 0,
            zip64,
            split,
        }
    }
    fn at(&self, off: u64) -> (u16, u64) {
        match self.split {
            Some(s) => ((off / s) as u16, off % s),
            None => (0, off),
        }
    }
    pub(super) fn add(&mut self, name: &str, data: &[u8], method: u16, flags: u16) {
        self.add_enc(name, data, method, flags, Enc::None);
    }
    pub(super) fn add_enc(&mut self, name: &str, data: &[u8], method: u16, flags: u16, enc: Enc) {
        use super::zipcrypt::{ZipKeys, aes_keys};
        use hmac::Mac;
        const TIME: u16 = 0x6000; // 12:00
        let mut body = if method == 8 {
            let mut e = DeflateEncoder::new(Vec::new(), Compression::default());
            e.write_all(data).unwrap();
            e.finish().unwrap()
        } else {
            data.to_vec()
        };
        let (mut flags, mut field_method, mut field_crc) = (flags, method, crc(data));
        let mut aes_extra = Vec::new();
        match enc {
            Enc::None => {}
            Enc::ZipCrypto(pw) => {
                flags |= 1;
                let mut head: Vec<u8> = (0..12u8).map(|i| i.wrapping_mul(37) ^ 0x5a).collect();
                head[11] = if flags & 8 != 0 {
                    (TIME >> 8) as u8
                } else {
                    (field_crc >> 24) as u8
                };
                head.extend_from_slice(&body);
                ZipKeys::new(pw.as_bytes()).encrypt(&mut head);
                body = head;
            }
            Enc::Aes(pw, strength, version) => {
                flags |= 1;
                let key_len = 8 + 8 * usize::from(strength);
                let salt: Vec<u8> = (0..key_len as u8 / 2).map(|i| i ^ 0xa5).collect();
                let (key, mut mac, check) = aes_keys(pw, &salt, key_len);
                key.ctr(0, &mut body);
                mac.update(&body);
                let code = mac.finalize().into_bytes();
                let mut all = salt;
                all.extend_from_slice(&check);
                all.extend_from_slice(&body);
                all.extend_from_slice(&code[..10]);
                body = all;
                aes_extra.extend_from_slice(&0x9901u16.to_le_bytes());
                aes_extra.extend_from_slice(&7u16.to_le_bytes());
                aes_extra.extend_from_slice(&version.to_le_bytes());
                aes_extra.extend_from_slice(b"AE");
                aes_extra.push(strength);
                aes_extra.extend_from_slice(&method.to_le_bytes());
                field_method = 99;
                if version == 2 {
                    field_crc = 0;
                }
            }
        }
        let (disk, rel) = self.at(self.out.len() as u64);
        let wide = |v: u64| if self.zip64 { 0xFFFF_FFFFu32 } else { v as u32 };
        let mut z64 = Vec::new();
        if self.zip64 {
            z64.extend_from_slice(&1u16.to_le_bytes());
            z64.extend_from_slice(&24u16.to_le_bytes());
            z64.extend_from_slice(&(data.len() as u64).to_le_bytes());
            z64.extend_from_slice(&(body.len() as u64).to_le_bytes());
            z64.extend_from_slice(&rel.to_le_bytes());
        }
        z64.extend_from_slice(&aes_extra);
        let common = |v: &mut Vec<u8>| {
            v.extend_from_slice(&flags.to_le_bytes());
            v.extend_from_slice(&field_method.to_le_bytes());
            v.extend_from_slice(&TIME.to_le_bytes());
            v.extend_from_slice(&(((2024 - 1980) << 9) | (5 << 5) | 1u16).to_le_bytes());
            v.extend_from_slice(&field_crc.to_le_bytes());
            v.extend_from_slice(&wide(body.len() as u64).to_le_bytes());
            v.extend_from_slice(&wide(data.len() as u64).to_le_bytes());
            v.extend_from_slice(&(name.len() as u16).to_le_bytes());
        };
        // Local header.
        self.out.extend_from_slice(&0x0403_4b50u32.to_le_bytes());
        self.out.extend_from_slice(&45u16.to_le_bytes());
        common(&mut self.out);
        self.out
            .extend_from_slice(&(z64.len() as u16).to_le_bytes());
        self.out.extend_from_slice(name.as_bytes());
        self.out.extend_from_slice(&z64);
        self.out.extend_from_slice(&body);
        // Central entry.
        self.cd.extend_from_slice(&0x0201_4b50u32.to_le_bytes());
        self.cd.extend_from_slice(&45u16.to_le_bytes());
        self.cd.extend_from_slice(&45u16.to_le_bytes());
        common(&mut self.cd);
        self.cd.extend_from_slice(&(z64.len() as u16).to_le_bytes());
        self.cd.extend_from_slice(&0u16.to_le_bytes()); // comment
        self.cd.extend_from_slice(&disk.to_le_bytes());
        self.cd.extend_from_slice(&[0; 6]); // attributes
        self.cd.extend_from_slice(&wide(rel).to_le_bytes());
        self.cd.extend_from_slice(name.as_bytes());
        self.cd.extend_from_slice(&z64);
        self.count += 1;
    }
    pub(super) fn finish(mut self) -> Vec<u8> {
        let cd_start = self.out.len() as u64;
        let (cd_disk, cd_rel) = self.at(cd_start);
        let cd = std::mem::take(&mut self.cd);
        self.out.extend_from_slice(&cd);
        if self.zip64 {
            let rec = self.out.len() as u64;
            let (rec_disk, rec_rel) = self.at(rec);
            let last = self.at(rec + 56 + 20 + 22).0;
            self.out.extend_from_slice(&0x0606_4b50u32.to_le_bytes());
            self.out.extend_from_slice(&44u64.to_le_bytes());
            self.out.extend_from_slice(&[45, 0, 45, 0]);
            self.out.extend_from_slice(&u32::from(last).to_le_bytes());
            self.out
                .extend_from_slice(&u32::from(cd_disk).to_le_bytes());
            self.out
                .extend_from_slice(&u64::from(self.count).to_le_bytes());
            self.out
                .extend_from_slice(&u64::from(self.count).to_le_bytes());
            self.out.extend_from_slice(&(cd.len() as u64).to_le_bytes());
            self.out.extend_from_slice(&cd_rel.to_le_bytes());
            self.out.extend_from_slice(&0x0706_4b50u32.to_le_bytes());
            self.out
                .extend_from_slice(&u32::from(rec_disk).to_le_bytes());
            self.out.extend_from_slice(&rec_rel.to_le_bytes());
            self.out
                .extend_from_slice(&u32::from(last + 1).to_le_bytes());
        }
        let last = self.at(self.out.len() as u64 + 21).0;
        let ff = |v: u32, w: bool| if w { 0xFFFF_FFFF } else { v };
        self.out.extend_from_slice(&0x0605_4b50u32.to_le_bytes());
        self.out.extend_from_slice(&last.to_le_bytes());
        self.out.extend_from_slice(&cd_disk.to_le_bytes());
        self.out.extend_from_slice(&self.count.to_le_bytes());
        self.out.extend_from_slice(&self.count.to_le_bytes());
        self.out
            .extend_from_slice(&ff(cd.len() as u32, self.zip64).to_le_bytes());
        self.out
            .extend_from_slice(&ff(cd_rel as u32, self.zip64).to_le_bytes());
        self.out.extend_from_slice(&0u16.to_le_bytes());
        self.out
    }
}

/// A tar header block with a correct checksum.
fn tar_header(name: &str, size: u64, kind: u8, prefix: &str) -> Vec<u8> {
    let mut h = vec![0u8; 512];
    h[..name.len()].copy_from_slice(name.as_bytes());
    h[100..107].copy_from_slice(b"0000644");
    h[124..135].copy_from_slice(format!("{size:011o}").as_bytes());
    h[136..147].copy_from_slice(format!("{:011o}", 1_700_000_000u64).as_bytes());
    h[156] = kind;
    h[257..263].copy_from_slice(b"ustar\0");
    h[263..265].copy_from_slice(b"00");
    h[345..345 + prefix.len()].copy_from_slice(prefix.as_bytes());
    h[148..156].copy_from_slice(b"        ");
    let sum: u32 = h.iter().map(|&b| u32::from(b)).sum();
    h[148..155].copy_from_slice(format!("{sum:06o}\0").as_bytes());
    h
}

fn tar_entry(out: &mut Vec<u8>, name: &str, data: &[u8], kind: u8, prefix: &str) {
    out.extend_from_slice(&tar_header(name, data.len() as u64, kind, prefix));
    out.extend_from_slice(data);
    out.resize(out.len().div_ceil(512) * 512, 0);
}

pub(super) fn write(dir: &Path, name: &str, data: &[u8]) -> VPath {
    std::fs::write(dir.join(name), data).unwrap();
    VPath::new(dir.join(name).to_string_lossy())
}

pub(super) async fn open(first: &VPath, buffer: usize) -> Result<ArchiveSource> {
    ArchiveSource::open(
        Arc::new(LocalSource),
        first,
        ArchiveOptions {
            buffer_bytes: buffer,
            ..ArchiveOptions::default()
        },
    )
    .await
}

/// Read `path` from `src` at these offsets and compare with `want`.
pub(super) async fn check_reads(
    src: &ArchiveSource,
    path: &str,
    want: &[u8],
    reads: &[(u64, u32)],
) {
    for &(off, len) in reads {
        let got = src.read_at(&VPath::new(path), off, len).await.unwrap();
        let end = (off as usize + len as usize).min(want.len());
        assert_eq!(&got[..], &want[off as usize..end], "{path} at {off}+{len}");
    }
}

/// Read the whole file in chunks of `step`.
pub(super) async fn read_all(src: &ArchiveSource, path: &str, step: u32) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let b = src
            .read_at(&VPath::new(path), out.len() as u64, step)
            .await
            .unwrap();
        if b.is_empty() {
            return out;
        }
        out.extend_from_slice(&b);
    }
}

#[tokio::test]
async fn zip_stored_and_deflate() {
    let d = tempfile::tempdir().unwrap();
    let movie = sample(700_000, 1);
    let notes = "Grüße aus dem Archiv".as_bytes().to_vec();
    let mut z = ZipW::new(false, None);
    z.add("Film (2019)/", b"", 0, 0x800);
    z.add("Film (2019)/film.mkv", &movie, 0, 0x800);
    z.add("Film (2019)/notes/Grüße.txt", &notes, 8, 0x800);
    z.add("../outside.txt", b"x", 0, 0);
    let first = write(d.path(), "film.zip", &z.finish());

    let src = open(&first, 64 << 10).await.unwrap();
    assert_eq!(src.format(), ArchiveFormat::Zip);
    let root: Vec<_> = src
        .list(&VPath::new("/"))
        .await
        .unwrap()
        .into_iter()
        .map(|e| (e.name, e.is_dir))
        .collect();
    assert_eq!(
        root,
        [
            ("Film (2019)".to_string(), true),
            ("outside.txt".to_string(), false)
        ],
        "`..` stays inside"
    );
    let inner: Vec<_> = src
        .list(&VPath::new("/Film (2019)"))
        .await
        .unwrap()
        .into_iter()
        .map(|e| e.name)
        .collect();
    assert_eq!(inner, ["notes", "film.mkv"]);
    let st = src
        .stat(&VPath::new("/Film (2019)/film.mkv"))
        .await
        .unwrap();
    assert_eq!(st.size, movie.len() as u64);
    assert_eq!(st.mtime, 1_714_564_800, "2024-05-01 12:00");

    check_reads(
        &src,
        "/Film (2019)/film.mkv",
        &movie,
        &[(0, 4), (699_990, 100), (123_456, 70_000)],
    )
    .await;
    assert_eq!(
        read_all(&src, "/Film (2019)/notes/Grüße.txt", 5).await,
        notes
    );
    let e = src.entries();
    assert!(
        e.iter()
            .any(|e| e.path.as_str() == "/Film (2019)/notes/Grüße.txt"
                && e.compressed
                && e.unsupported.is_none())
    );
    assert!(matches!(
        src.read_at(&VPath::new("/nope"), 0, 1).await,
        Err(VfsError::NotFound(_))
    ));
}

#[tokio::test]
async fn deflate_seeks_within_a_small_buffer() {
    let d = tempfile::tempdir().unwrap();
    let data = sample(1_500_000, 2);
    let mut z = ZipW::new(false, None);
    z.add("a.mkv", &data, 8, 0);
    let first = write(d.path(), "a.zip", &z.finish());
    let src = open(&first, 32 << 10).await.unwrap();
    assert_eq!(read_all(&src, "/a.mkv", 65_536).await, data);
    // Forward, back within the window, back before it (starts again), far forward.
    check_reads(
        &src,
        "/a.mkv",
        &data,
        &[
            (10, 1000),
            (500, 100),
            (900_000, 5000),
            (905_000, 10),
            (899_000, 2000),
            (20, 30),
            (1_499_990, 100),
        ],
    )
    .await;
}

#[tokio::test]
async fn zip64_records() {
    let d = tempfile::tempdir().unwrap();
    let data = sample(200_000, 3);
    let mut z = ZipW::new(true, None);
    z.add("big.mkv", &data, 0, 0);
    z.add("small.txt", b"hello", 8, 0);
    let first = write(d.path(), "big.zip", &z.finish());
    let src = open(&first, 1 << 20).await.unwrap();
    assert_eq!(
        src.stat(&VPath::new("/big.mkv")).await.unwrap().size,
        200_000
    );
    check_reads(&src, "/big.mkv", &data, &[(0, 10), (199_000, 5000)]).await;
    assert_eq!(read_all(&src, "/small.txt", 64).await, b"hello");
}

#[tokio::test]
async fn spanned_zip_across_parts() {
    let d = tempfile::tempdir().unwrap();
    let data = sample(300_000, 4);
    let split = 100_000u64;
    let mut z = ZipW::new(false, Some(split));
    z.add("movie.mkv", &data, 0, 0);
    let bytes = z.finish();
    let chunks: Vec<_> = bytes.chunks(split as usize).collect();
    let n = chunks.len();
    for (i, c) in chunks.iter().enumerate() {
        let name = if i + 1 == n {
            "movie.zip".to_string()
        } else {
            format!("movie.z{:02}", i + 1)
        };
        write(d.path(), &name, c);
    }
    let first = VPath::new(d.path().join("movie.zip").to_string_lossy());
    let src = open(&first, 1 << 20).await.unwrap();
    assert_eq!(src.parts().len(), n);
    check_reads(
        &src,
        "/movie.mkv",
        &data,
        &[(0, 10), (99_900, 300), (199_950, 100_050)],
    )
    .await;

    std::fs::remove_file(d.path().join("movie.z02")).unwrap();
    let err = open(&first, 1 << 20)
        .await
        .err()
        .expect("a missing part is reported");
    assert!(matches!(err, VfsError::NotFound(_)), "{err}");
}

#[tokio::test]
async fn numbered_pieces() {
    let d = tempfile::tempdir().unwrap();
    let data = sample(250_000, 5);
    let mut z = ZipW::new(false, None);
    z.add("clip.mkv", &data, 0, 0);
    let bytes = z.finish();
    for (i, c) in bytes.chunks(90_000).enumerate() {
        write(d.path(), &format!("clip.zip.{:03}", i + 1), c);
    }
    let first = VPath::new(d.path().join("clip.zip.001").to_string_lossy());
    let src = open(&first, 1 << 20).await.unwrap();
    assert_eq!(src.parts().len(), 3);
    check_reads(&src, "/clip.mkv", &data, &[(89_000, 3000), (0, 250_000)]).await;
}

#[tokio::test]
async fn encrypted_and_unknown_entries_stay_listed() {
    let d = tempfile::tempdir().unwrap();
    let mut z = ZipW::new(false, None);
    z.add("locked.mkv", b"secret bytes", 0, 1);
    z.add("odd.bin", b"bzip2 bytes", 12, 0);
    let first = write(d.path(), "mixed.zip", &z.finish());
    let src = open(&first, 1 << 20).await.unwrap();
    let e = src.entries();
    assert_eq!(e[0].unsupported.as_deref(), Some("encrypted"));
    assert!(e[0].encrypted);
    assert_eq!(e[1].unsupported.as_deref(), Some("bzip2 compression"));
    assert!(matches!(
        src.read_at(&VPath::new("/locked.mkv"), 0, 4).await,
        Err(VfsError::Auth(_))
    ));
    assert!(matches!(
        src.read_at(&VPath::new("/odd.bin"), 0, 4).await,
        Err(VfsError::Unsupported(_))
    ));
}

#[tokio::test]
async fn damaged_archives_are_errors() {
    let d = tempfile::tempdir().unwrap();
    let mut z = ZipW::new(false, None);
    z.add("a.mkv", &sample(5000, 6), 0, 0);
    let bytes = z.finish();
    let first = write(d.path(), "cut.zip", &bytes[..bytes.len() - 30]);
    assert!(open(&first, 1 << 20).await.is_err(), "no directory");
    let first = write(d.path(), "junk.zip", &sample(4000, 7));
    assert!(open(&first, 1 << 20).await.is_err());

    let mut t = Vec::new();
    tar_entry(&mut t, "a.mkv", b"data", b'0', "");
    t[150] ^= 1; // the checksum field
    let first = write(d.path(), "bad.tar", &t);
    assert!(open(&first, 1 << 20).await.is_err(), "a broken tar header");
}

/// One pax record, "len key=value\n", whose length counts itself.
fn pax_record(key: &str, value: &str) -> Vec<u8> {
    let body = format!(" {key}={value}\n");
    let mut n = body.len() + 1;
    while format!("{n}{body}").len() != n {
        n += 1;
    }
    format!("{n}{body}").into_bytes()
}

fn sample_tar(movie: &[u8]) -> Vec<u8> {
    let long = format!("{}/very long name.mkv", "deep folder".repeat(10));
    let mut t = Vec::new();
    tar_entry(&mut t, "Show/", b"", b'5', "");
    tar_entry(&mut t, "S01E01.mkv", movie, b'0', "Show/Season 1");
    tar_entry(
        &mut t,
        "././@LongLink",
        format!("{long}\0").as_bytes(),
        b'L',
        "",
    );
    tar_entry(&mut t, "truncated", b"long", b'0', "");
    tar_entry(
        &mut t,
        "PaxHeaders/x",
        &pax_record("path", "Show/pax name ü.mkv"),
        b'x',
        "",
    );
    tar_entry(&mut t, "short", b"pax", b'0', "");
    tar_entry(&mut t, "Show/link", b"", b'2', "");
    t.extend_from_slice(&[0; 1024]);
    t
}

#[tokio::test]
async fn tar_names_and_reads() {
    let d = tempfile::tempdir().unwrap();
    let movie = sample(400_000, 8);
    let first = write(d.path(), "show.tar", &sample_tar(&movie));
    let src = open(&first, 1 << 20).await.unwrap();
    let names: Vec<_> = src
        .entries()
        .into_iter()
        .map(|e| e.path.to_string())
        .collect();
    let long = format!("/{}/very long name.mkv", "deep folder".repeat(10));
    assert_eq!(
        names,
        [
            "/Show/Season 1/S01E01.mkv",
            "/Show/pax name ü.mkv",
            long.as_str()
        ]
    );
    assert_eq!(
        src.stat(&VPath::new("/Show/Season 1/S01E01.mkv"))
            .await
            .unwrap()
            .mtime,
        1_700_000_000
    );
    check_reads(
        &src,
        "/Show/Season 1/S01E01.mkv",
        &movie,
        &[(0, 100), (399_000, 2000)],
    )
    .await;
    assert_eq!(read_all(&src, "/Show/pax name ü.mkv", 2).await, b"pax");
    assert!(!src.entries()[0].compressed);
}

#[tokio::test]
async fn tar_gz_in_two_members() {
    let d = tempfile::tempdir().unwrap();
    let movie = sample(900_000, 9);
    let t = sample_tar(&movie);
    let gz = |b: &[u8]| {
        let mut e = GzEncoder::new(Vec::new(), Compression::fast());
        e.write_all(b).unwrap();
        e.finish().unwrap()
    };
    let mut bytes = gz(&t[..300_000]);
    bytes.extend_from_slice(&gz(&t[300_000..]));
    let first = write(d.path(), "show.tgz", &bytes);
    let src = open(&first, 128 << 10).await.unwrap();
    assert_eq!(src.format(), ArchiveFormat::TarGz);
    assert!(src.entries()[0].compressed);
    check_reads(
        &src,
        "/Show/Season 1/S01E01.mkv",
        &movie,
        &[(0, 100), (500_000, 70_000), (10, 10), (899_000, 5000)],
    )
    .await;
    assert_eq!(read_all(&src, "/Show/pax name ü.mkv", 2).await, b"pax");
}

/// Issue #205: `archive//inner` paths are split only after a file an archive opens by.
#[test]
fn archive_paths() {
    let split =
        |p: &str| split_archive_path(&VPath::new(p)).map(|(a, i)| (a.to_string(), i.to_string()));
    assert_eq!(
        split("/m/Film.part1.rar//Film (2019)/film.mkv"),
        Some(("/m/Film.part1.rar".into(), "/Film (2019)/film.mkv".into()))
    );
    assert_eq!(
        split("/m/clip.zip.001//clip.mkv"),
        Some(("/m/clip.zip.001".into(), "/clip.mkv".into()))
    );
    assert_eq!(
        split("/m/a.zip/"),
        Some(("/m/a.zip".into(), "/".into())),
        "the parent of a top file"
    );
    assert_eq!(split("//m/a.mkv"), None);
    assert_eq!(split("/m//a.mkv"), None);
    assert_eq!(split("/m/a.mkv"), None);
    assert_eq!(
        split("/m/a.r00//x.mkv"),
        None,
        "a part that is not the first"
    );
    let p = archive_path(&VPath::new("/m/a.zip"), &VPath::new("/d/x.mkv"));
    assert_eq!(p.as_str(), "/m/a.zip//d/x.mkv");
    assert_eq!(p.parent().unwrap().as_str(), "/m/a.zip//d");
}

/// Issue #205: the layer reads into archives, passes other paths on, and writes nothing inside.
#[tokio::test]
async fn layer_reads_into_archives() {
    let d = tempfile::tempdir().unwrap();
    let data = sample(250_000, 9);
    let mut z = ZipW::new(false, None);
    z.add("Clip (2020)/clip.mkv", &data, 0, 0);
    z.add("top.srt", b"1\n", 0, 0);
    for (i, c) in z.finish().chunks(90_000).enumerate() {
        write(d.path(), &format!("clip.zip.{:03}", i + 1), c);
    }
    let plain = write(d.path(), "plain.mkv", b"plain");
    let first = VPath::new(d.path().join("clip.zip.001").to_string_lossy());
    let layer = ArchiveLayer::new(Arc::new(LocalSource), ArchiveOptions::default());
    let inner = archive_path(&first, &VPath::new("/Clip (2020)/clip.mkv"));
    let e = layer.stat(&inner).await.unwrap();
    assert_eq!((e.size, e.path.clone()), (250_000, inner.clone()));
    let got = layer.read_at(&inner, 89_000, 3000).await.unwrap();
    assert_eq!(&got[..], &data[89_000..92_000]);
    assert_eq!(layer.size_of(&inner).await.unwrap(), 250_000);
    let top = layer
        .list(&inner.parent().unwrap().parent().unwrap())
        .await
        .unwrap();
    let names: Vec<_> = top.iter().map(|e| e.path.to_string()).collect();
    assert_eq!(
        names,
        [
            archive_path(&first, &VPath::new("/Clip (2020)")).to_string(),
            archive_path(&first, &VPath::new("/top.srt")).to_string()
        ]
    );
    // The archive stays open: the same one answers the next read.
    let a = layer.archive(&first).await.unwrap();
    assert!(Arc::ptr_eq(&a, &layer.archive(&first).await.unwrap()));
    layer.forget(&first);
    assert!(!Arc::ptr_eq(&a, &layer.archive(&first).await.unwrap()));
    assert_eq!(&layer.read_at(&plain, 0, 5).await.unwrap()[..], b"plain");
    assert!(matches!(
        layer.remove(&inner).await,
        Err(VfsError::ReadOnly(_))
    ));
}
