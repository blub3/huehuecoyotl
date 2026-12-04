//! 7z archives (issue #204) written in the test with `sevenz-rust2`'s writer, and, where 7-Zip
//! is installed, by 7-Zip itself, read back through `ArchiveSource`.

use std::io::Cursor;
use std::path::Path;
use std::sync::Arc;

use sevenz_rust2::encoder_options::AesEncoderOptions;
use sevenz_rust2::{
    ArchiveEntry as Entry7, ArchiveWriter, EncoderConfiguration, EncoderMethod, Password,
    SourceReader,
};

use super::*;
use crate::LocalSource;

const PW: &str = "kojote-7z!";

/// Bytes that compress somewhat and differ everywhere.
fn sample(len: usize, seed: u32) -> Vec<u8> {
    let mut x = seed.wrapping_mul(2_654_435_761).wrapping_add(1);
    (0..len)
        .map(|i| {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            if i % 3 == 0 {
                (x & 0xff) as u8
            } else {
                (i % 61) as u8
            }
        })
        .collect()
}

fn files() -> Vec<(&'static str, Vec<u8>)> {
    vec![
        ("Film (2019)/film.mkv", sample(700_000, 1)),
        ("Film (2019)/film.nfo", b"Hallo".to_vec()),
        ("Film (2019)/sample.mkv", sample(90_001, 2)),
    ]
}

/// A 7z of `files`: solid (one block) or one block per file, with these methods.
fn write7z(
    files: &[(&str, Vec<u8>)],
    methods: Vec<EncoderConfiguration>,
    solid: bool,
    hide: bool,
) -> Vec<u8> {
    let mut w = ArchiveWriter::new(Cursor::new(Vec::new())).unwrap();
    w.set_content_methods(methods);
    w.set_encrypt_header(hide);
    if solid {
        let entries = files.iter().map(|(n, _)| Entry7::new_file(n)).collect();
        let readers = files
            .iter()
            .map(|(_, d)| SourceReader::from(Cursor::new(d.clone())))
            .collect();
        w.push_archive_entries(entries, readers).unwrap();
    } else {
        for (n, d) in files {
            w.push_archive_entry(Entry7::new_file(n), Some(Cursor::new(d.clone())))
                .unwrap();
        }
    }
    w.finish().unwrap().into_inner()
}

fn aes() -> EncoderConfiguration {
    AesEncoderOptions::new(Password::new(PW)).into()
}

/// Write `bytes` as `name`, or cut into `name.001` … of `piece` bytes. Returns the first part.
fn put(dir: &Path, name: &str, bytes: &[u8], piece: Option<usize>) -> VPath {
    match piece {
        None => {
            std::fs::write(dir.join(name), bytes).unwrap();
            VPath::new(dir.join(name).to_string_lossy())
        }
        Some(n) => {
            for (i, c) in bytes.chunks(n).enumerate() {
                std::fs::write(dir.join(format!("{name}.{:03}", i + 1)), c).unwrap();
            }
            VPath::new(dir.join(format!("{name}.001")).to_string_lossy())
        }
    }
}

async fn open(first: &VPath, password: Option<&str>) -> Result<ArchiveSource> {
    let o = ArchiveOptions {
        password: password.map(String::from),
        buffer_bytes: 256 << 10,
        ..ArchiveOptions::default()
    };
    ArchiveSource::open(Arc::new(LocalSource), first, o).await
}

/// Every file whole, in odd steps, then reads that seek back and forth.
async fn check(src: &ArchiveSource, fs: &[(&str, Vec<u8>)]) {
    for (name, data) in fs {
        let p = VPath::new(format!("/{name}"));
        assert_eq!(
            src.stat(&p).await.unwrap().size,
            data.len() as u64,
            "{name}"
        );
        let mut got = Vec::new();
        while got.len() < data.len() {
            got.extend_from_slice(&src.read_at(&p, got.len() as u64, 65_537).await.unwrap());
        }
        assert!(got == *data, "{name} whole");
        for off in [600_000u64, 3, 400_000, 1, 650_000, 0] {
            if off < data.len() as u64 {
                let b = src.read_at(&p, off, 5000).await.unwrap();
                let end = (off as usize + 5000).min(data.len());
                assert!(b[..] == data[off as usize..end], "{name} at {off}");
            }
        }
    }
}

#[tokio::test]
async fn stored_split_and_compressed() {
    let fs = files();
    // Stored, one block per file, in pieces: offsets straight into the parts.
    let d = tempfile::tempdir().unwrap();
    let bytes = write7z(&fs, vec![EncoderMethod::COPY.into()], false, false);
    let first = put(d.path(), "film.7z", &bytes, Some(300_000));
    let src = open(&first, None).await.unwrap();
    assert_eq!(
        (src.format(), src.parts().len()),
        (ArchiveFormat::SevenZ, 3)
    );
    let film = src
        .entries()
        .into_iter()
        .find(|e| e.path.as_str() == "/Film (2019)/film.mkv")
        .unwrap();
    assert!(!film.compressed && film.unsupported.is_none());
    check(&src, &fs).await;

    // LZMA2, solid: one block decoded from its start; LZMA, one block per file.
    for (method, solid) in [(EncoderMethod::LZMA2, true), (EncoderMethod::LZMA, false)] {
        let d = tempfile::tempdir().unwrap();
        let bytes = write7z(&fs, vec![method.into()], solid, false);
        let src = open(&put(d.path(), "c.7z", &bytes, None), None)
            .await
            .unwrap();
        assert!(src.entries().iter().all(|e| e.compressed));
        check(&src, &fs).await;
    }
}

#[tokio::test]
async fn encrypted_entries_and_headers() {
    let fs = files();
    let methods = || vec![aes(), EncoderMethod::LZMA2.into()];
    // Entries only: listed without a password, read with it.
    let d = tempfile::tempdir().unwrap();
    let first = put(
        d.path(),
        "e.7z",
        &write7z(&fs, methods(), true, false),
        None,
    );
    let src = open(&first, None).await.unwrap();
    let e = &src.entries()[0];
    assert!(e.encrypted);
    assert_eq!(e.unsupported.as_deref(), Some("encrypted"));
    assert!(matches!(
        src.read_at(&e.path, 0, 10).await,
        Err(VfsError::Auth(_))
    ));
    check(&open(&first, Some(PW)).await.unwrap(), &fs).await;
    let wrong = open(&first, Some("nope")).await.unwrap();
    let r = wrong
        .read_at(&VPath::new("/Film (2019)/film.mkv"), 0, 100)
        .await;
    assert!(matches!(r, Err(VfsError::Auth(_))), "{r:?}");

    // Encrypted headers: nothing is listed without the right password.
    let d = tempfile::tempdir().unwrap();
    let first = put(
        d.path(),
        "h.7z",
        &write7z(&fs, methods(), false, true),
        Some(250_000),
    );
    let e = open(&first, None).await.err().unwrap();
    assert!(
        matches!(ArchiveProblem::of(&e), Some(ArchiveProblem::Locked(_))),
        "{e}"
    );
    let e = open(&first, Some("nope")).await.err().unwrap();
    assert!(matches!(e, VfsError::Auth(_)), "{e}");
    check(&open(&first, Some(PW)).await.unwrap(), &fs).await;
}

#[tokio::test]
async fn missing_last_piece_and_damage() {
    let fs = files();
    let d = tempfile::tempdir().unwrap();
    let bytes = write7z(&fs, vec![EncoderMethod::COPY.into()], false, false);
    let first = put(d.path(), "m.7z", &bytes, Some(300_000));
    std::fs::remove_file(d.path().join("m.7z.003")).unwrap();
    let e = open(&first, None).await.err().unwrap();
    assert!(
        matches!(ArchiveProblem::of(&e), Some(ArchiveProblem::Incomplete(_))),
        "{e}"
    );

    let mut bad = bytes.clone();
    let n = bad.len();
    bad[n - 20] ^= 0xff; // inside the header at the end: its CRC no longer matches
    let e = open(&put(d.path(), "b.7z", &bad, None), None)
        .await
        .err()
        .unwrap();
    assert!(
        matches!(ArchiveProblem::of(&e), Some(ArchiveProblem::Damaged(_))),
        "{e}"
    );
}

/// Archives made by 7-Zip itself: stored and split, solid LZMA2, and with encrypted headers.
/// Skipped where 7-Zip is not installed.
#[tokio::test]
async fn archives_from_7zip() {
    let Some(exe) = ["7z", "7zz", "7za"].into_iter().find(|e| {
        std::process::Command::new(e)
            .arg("i")
            .output()
            .is_ok_and(|o| o.status.success())
    }) else {
        eprintln!("7-Zip is not installed: skipped");
        return;
    };
    let fs = files();
    let input = tempfile::tempdir().unwrap();
    for (n, data) in &fs {
        let p = input.path().join(n);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, data).unwrap();
    }
    for (name, args, pw) in [
        ("stored.7z", vec!["-mx0", "-v300k"], None),
        ("solid.7z", vec!["-m0=lzma2", "-ms=on"], None),
        ("hidden.7z", vec!["-mhe=on", &*format!("-p{PW}")], Some(PW)),
    ] {
        let out = tempfile::tempdir().unwrap();
        let st = std::process::Command::new(exe)
            .current_dir(input.path())
            .arg("a")
            .arg(out.path().join(name))
            .args(&args)
            .arg("Film (2019)")
            .output()
            .unwrap();
        assert!(
            st.status.success(),
            "{name}: {}",
            String::from_utf8_lossy(&st.stderr)
        );
        let first = if out.path().join(format!("{name}.001")).exists() {
            VPath::new(out.path().join(format!("{name}.001")).to_string_lossy())
        } else {
            VPath::new(out.path().join(name).to_string_lossy())
        };
        let src = open(&first, pw)
            .await
            .unwrap_or_else(|e| panic!("{name}: {e}"));
        check(&src, &fs).await;
    }
}

/// Issue #206: the layer opens an archive with the password set for it, and forgets it again.
#[tokio::test]
async fn layer_uses_its_password() {
    let fs = files();
    let d = tempfile::tempdir().unwrap();
    let first = put(
        d.path(),
        "h.7z",
        &write7z(&fs, vec![aes(), EncoderMethod::LZMA2.into()], false, true),
        None,
    );
    let layer = ArchiveLayer::new(Arc::new(LocalSource), ArchiveOptions::default());
    let film = archive_path(&first, &VPath::new("/Film (2019)/film.mkv"));
    assert!(layer.stat(&film).await.is_err());
    layer.set_password(&first, Some(PW.into()));
    let b = layer.read_at(&film, 0, 1000).await.unwrap();
    assert!(b[..] == fs[0].1[..1000]);
    layer.set_password(&first, None);
    assert!(layer.stat(&film).await.is_err());
}
