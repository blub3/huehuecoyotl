//! Encrypted ZIP (issue #215): archives written in the test, and by the `zip` and `7z` tools
//! where they are installed, read back with the right, a wrong and no password.

use std::path::Path;
use std::sync::Arc;

use super::tests::{Enc, ZipW, check_reads, read_all, sample, write};
use super::*;
use crate::LocalSource;

const PW: &str = "Kojote-Ä-2026";
/// 7-Zip refuses passwords that are not ASCII for ZIP.
const CLI_PW: &str = "Kojote-2026";

async fn open_with(first: &VPath, password: Option<&str>) -> Result<ArchiveSource> {
    ArchiveSource::open(
        Arc::new(LocalSource),
        first,
        ArchiveOptions {
            buffer_bytes: 1 << 20,
            password: password.map(str::to_string),
            ..ArchiveOptions::default()
        },
    )
    .await
}

fn set_of(first: &VPath) -> ArchiveSet {
    let dir = first.parent().unwrap();
    let siblings: Vec<Entry> = std::fs::read_dir(dir.as_str())
        .unwrap()
        .map(|e| {
            let e = e.unwrap();
            let path = VPath::new(e.path().to_string_lossy());
            Entry {
                name: e.file_name().to_string_lossy().into_owned(),
                path,
                is_dir: false,
                size: e.metadata().unwrap().len(),
                mtime: 0,
            }
        })
        .collect();
    archive_set(first, &siblings).unwrap()
}

async fn opens(first: &VPath, password: &str) -> bool {
    password_opens(Arc::new(LocalSource), set_of(first), password)
        .await
        .unwrap()
}

/// A Matroska start, so the password check sees a video.
fn movie(len: usize, seed: u32) -> Vec<u8> {
    let mut v = vec![0x1a, 0x45, 0xdf, 0xa3];
    v.extend(sample(len - 4, seed));
    v
}

#[tokio::test]
async fn every_kind_with_right_wrong_and_no_password() {
    let d = tempfile::tempdir().unwrap();
    let files: Vec<(&str, Vec<u8>, u16, u16, Enc)> = vec![
        ("zc-stored.mkv", movie(300_000, 1), 0, 0, Enc::ZipCrypto(PW)),
        (
            "zc-deflate.txt",
            sample(200_000, 2),
            8,
            0,
            Enc::ZipCrypto(PW),
        ),
        // A data descriptor: the check byte is the time's.
        ("zc-desc.bin", sample(5_000, 3), 8, 8, Enc::ZipCrypto(PW)),
        ("aes128.bin", sample(70_000, 4), 0, 0, Enc::Aes(PW, 1, 2)),
        ("aes192.txt", sample(150_000, 5), 8, 0, Enc::Aes(PW, 2, 1)),
        ("aes256.mkv", movie(900_000, 6), 0, 0, Enc::Aes(PW, 3, 2)),
        (
            "aes256-deflate.txt",
            sample(260_000, 7),
            8,
            0,
            Enc::Aes(PW, 3, 1),
        ),
        ("plain.txt", b"not encrypted".to_vec(), 0, 0, Enc::None),
    ];
    let mut z = ZipW::new(false, None);
    for (name, data, method, flags, enc) in &files {
        z.add_enc(name, data, *method, *flags, *enc);
    }
    let first = write(d.path(), "locked.zip", &z.finish());

    // No password: listed, locked, refused with Auth.
    let src = open_with(&first, None).await.unwrap();
    for e in src.entries() {
        let plain = e.path.as_str() == "/plain.txt";
        assert_eq!(e.encrypted, !plain, "{}", e.path);
        assert_eq!(
            e.unsupported.as_deref(),
            (!plain).then_some("encrypted"),
            "{}",
            e.path
        );
    }
    assert!(matches!(
        src.read_at(&VPath::new("/aes256.mkv"), 0, 4).await,
        Err(VfsError::Auth(_))
    ));

    // A wrong password: refused when opening.
    let err = open_with(&first, Some("falsch")).await.err().unwrap();
    assert!(matches!(err, VfsError::Auth(_)), "{err}");

    // The right one: every file reads back, whole and at offsets.
    let src = open_with(&first, Some(PW)).await.unwrap();
    assert!(src.entries().iter().all(|e| e.unsupported.is_none()));
    for (name, data, ..) in &files {
        let path = format!("/{name}");
        assert!(read_all(&src, &path, 65_536).await == *data, "{name}");
        let n = data.len() as u64;
        check_reads(
            &src,
            &path,
            data,
            &[(n / 2, 1000), (3, 17), (n - 5, 100), (n / 3, 40_000)],
        )
        .await;
    }
    assert!(opens(&first, PW).await);
    assert!(!opens(&first, "falsch").await);
}

#[tokio::test]
async fn zipcrypto_only_archive() {
    // ZipCrypto checks one byte: a wrong password that passes it still fails the video check.
    let d = tempfile::tempdir().unwrap();
    let data = movie(120_000, 8);
    let mut z = ZipW::new(false, None);
    z.add_enc("film.mkv", &data, 8, 0, Enc::ZipCrypto(PW));
    let first = write(d.path(), "film.zip", &z.finish());
    assert!(opens(&first, PW).await);
    let wrong = (0..2000)
        .map(|i| format!("wrong-{i}"))
        .filter(|pw| {
            let mut k = super::zipcrypt::ZipKeys::new(pw.as_bytes());
            let raw = std::fs::read(d.path().join("film.zip")).unwrap();
            let mut h = raw[30 + 8..30 + 8 + 12].to_vec();
            k.decrypt(&mut h);
            h[11] == (crc_of(&data) >> 24) as u8
        })
        .take(3)
        .collect::<Vec<_>>();
    assert!(
        !wrong.is_empty(),
        "some wrong password passes the check byte"
    );
    for pw in wrong {
        assert!(!opens(&first, &pw).await, "{pw} must not open");
    }
}

fn crc_of(data: &[u8]) -> u32 {
    let mut c = flate2::Crc::new();
    c.update(data);
    c.sum()
}

#[tokio::test]
async fn aes_authentication_code_is_checked() {
    let d = tempfile::tempdir().unwrap();
    let data = sample(50_000, 9);
    let mut z = ZipW::new(false, None);
    z.add_enc("a.txt", &data, 8, 0, Enc::Aes(PW, 3, 2));
    let mut bytes = z.finish();
    // The code is the last 10 bytes of the entry's data, just before the central directory.
    let cd = bytes
        .windows(4)
        .position(|w| w == 0x0201_4b50u32.to_le_bytes())
        .unwrap();
    bytes[cd - 1] ^= 1;
    let first = write(d.path(), "a.zip", &bytes);
    let src = open_with(&first, Some(PW)).await.unwrap();
    let mut off = 0u64;
    let err = loop {
        match src.read_at(&VPath::new("/a.txt"), off, 8192).await {
            Ok(b) if b.is_empty() => panic!("the damaged code went unnoticed"),
            Ok(b) => off += b.len() as u64,
            Err(e) => break e,
        }
    };
    assert!(
        matches!(&err, VfsError::Internal(m) if m.contains("fails its check")),
        "{err}"
    );
}

#[tokio::test]
async fn spanned_and_cut_encrypted_zips() {
    let d = tempfile::tempdir().unwrap();
    let a = movie(250_000, 10);
    let b = sample(180_000, 11);
    let split = 100_000u64;
    let mut z = ZipW::new(false, Some(split));
    z.add_enc("a.mkv", &a, 0, 0, Enc::Aes(PW, 3, 2));
    z.add_enc("b.txt", &b, 8, 0, Enc::ZipCrypto(PW));
    let bytes = z.finish();
    let chunks: Vec<_> = bytes.chunks(split as usize).collect();
    let n = chunks.len();
    for (i, c) in chunks.iter().enumerate() {
        let name = if i + 1 == n {
            "set.zip".to_string()
        } else {
            format!("set.z{:02}", i + 1)
        };
        write(d.path(), &name, c);
    }
    let first = VPath::new(d.path().join("set.zip").to_string_lossy());
    let src = open_with(&first, Some(PW)).await.unwrap();
    check_reads(&src, "/a.mkv", &a, &[(99_000, 3000), (0, 250_000)]).await;
    assert!(read_all(&src, "/b.txt", 30_000).await == b);
    assert!(opens(&first, PW).await);
    assert!(!opens(&first, "falsch").await);

    // The same archive cut into numbered pieces.
    let mut z = ZipW::new(false, None);
    z.add_enc("a.mkv", &a, 0, 0, Enc::Aes(PW, 1, 2));
    let e = tempfile::tempdir().unwrap();
    for (i, c) in z.finish().chunks(90_000).enumerate() {
        write(e.path(), &format!("cut.zip.{:03}", i + 1), c);
    }
    let first = VPath::new(e.path().join("cut.zip.001").to_string_lossy());
    let src = open_with(&first, Some(PW)).await.unwrap();
    check_reads(&src, "/a.mkv", &a, &[(89_990, 20), (0, 250_000)]).await;
}

/// Run a tool in `dir`; `false` when it is not installed.
fn tool(dir: &Path, cmd: &str, args: &[&str]) -> bool {
    match std::process::Command::new(cmd)
        .args(args)
        .current_dir(dir)
        .output()
    {
        Ok(o) => {
            assert!(
                o.status.success(),
                "{cmd}: {}",
                String::from_utf8_lossy(&o.stderr)
            );
            true
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            eprintln!("{cmd} not installed: skipped");
            false
        }
        Err(e) => panic!("{cmd}: {e}"),
    }
}

#[tokio::test]
async fn archives_written_by_zip_and_7z() {
    let d = tempfile::tempdir().unwrap();
    let data = movie(400_000, 12);
    std::fs::write(d.path().join("film.mkv"), &data).unwrap();
    // (archive, tool, arguments): ZipCrypto Deflate and stored, AES-256 Deflate, AES-128 stored.
    let cases: [(&str, &str, &[&str]); 5] = [
        (
            "zip-deflate.zip",
            "zip",
            &["-q", "-P", CLI_PW, "zip-deflate.zip", "film.mkv"],
        ),
        (
            "zip-stored.zip",
            "zip",
            &["-q", "-0", "-P", CLI_PW, "zip-stored.zip", "film.mkv"],
        ),
        (
            "7z-aes256.zip",
            "7z",
            &[
                "a",
                "-bd",
                "-tzip",
                "-mem=AES256",
                &format!("-p{CLI_PW}"),
                "7z-aes256.zip",
                "film.mkv",
            ],
        ),
        (
            "7z-aes128.zip",
            "7z",
            &[
                "a",
                "-bd",
                "-tzip",
                "-mx0",
                "-mem=AES128",
                &format!("-p{CLI_PW}"),
                "7z-aes128.zip",
                "film.mkv",
            ],
        ),
        (
            "7z-zipcrypto.zip",
            "7z",
            &[
                "a",
                "-bd",
                "-tzip",
                "-mem=ZipCrypto",
                &format!("-p{CLI_PW}"),
                "7z-zipcrypto.zip",
                "film.mkv",
            ],
        ),
    ];
    for (name, cmd, args) in cases {
        if !tool(d.path(), cmd, args) {
            continue;
        }
        let first = VPath::new(d.path().join(name).to_string_lossy());
        let src = open_with(&first, None).await.unwrap();
        assert_eq!(
            src.entries()[0].unsupported.as_deref(),
            Some("encrypted"),
            "{name}"
        );
        let src = open_with(&first, Some(CLI_PW)).await.unwrap();
        assert!(read_all(&src, "/film.mkv", 100_000).await == data, "{name}");
        check_reads(&src, "/film.mkv", &data, &[(200_000, 5000)]).await;
        assert!(opens(&first, CLI_PW).await, "{name}");
        assert!(!opens(&first, "falsch").await, "{name}");
    }
}
