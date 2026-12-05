//! Issue #194: a split RAR 5 set, stored, with encrypted data and headers, on a share. It is
//! uploaded, then read through the archive reader with seeks across its parts, refused without
//! its password, and reported as incomplete without its middle part. Used by the conformance
//! suites of `huehuecoyotl-vfs` and `huehuecoyotl-vfs-sftp`.
//!
//! The parts in `tests/fixtures/rar` come from the RAR test writer in
//! `src/archive/rar_tests.rs`; its `share_fixtures_are_current` keeps them in step.

use std::path::Path;
use std::sync::Arc;

use bytes::Bytes;
use huehuecoyotl_vfs::{ArchiveOptions, ArchiveProblem, ArchiveSource, Source, VPath, safe_write};

/// The made-up password of the fixture set.
pub const PASSWORD: &str = "kojote-2026!";
pub const PARTS: [&str; 3] = ["heat.part1.rar", "heat.part2.rar", "heat.part3.rar"];
pub const MOVIE: &str = "/Heat (1995)/Heat.1995.1080p.mkv";

/// The movie's bytes, made as the writer made them (`sample(100_000, 11)`).
pub fn movie() -> Vec<u8> {
    let mut x = 11u32.wrapping_mul(2_654_435_761).wrapping_add(7);
    (0..100_000)
        .map(|_| {
            x = x.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (x >> 16) as u8
        })
        .collect()
}

fn fixtures() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../vfs/tests/fixtures/rar")
}

fn with_password(password: Option<&str>) -> ArchiveOptions {
    ArchiveOptions {
        password: password.map(String::from),
        ..ArchiveOptions::default()
    }
}

pub async fn check(src: Arc<dyn Source>, name: &str) {
    let dir = VPath::new(format!("/t-rar-{name}-{}", std::process::id()));
    src.create_dir(&dir)
        .await
        .unwrap_or_else(|e| panic!("{name}: create folder: {e}"));
    for part in PARTS {
        let bytes = std::fs::read(fixtures().join(part)).expect("fixture RAR parts");
        let (tx, rx) = tokio::sync::mpsc::channel(1);
        tx.send(Ok(Bytes::from(bytes))).await.unwrap();
        drop(tx);
        safe_write(&*src, &dir.join(part), rx, None)
            .await
            .unwrap_or_else(|e| panic!("{name}: upload {part}: {e}"));
    }
    let first = dir.join(PARTS[0]);

    let archive = ArchiveSource::open(src.clone(), &first, with_password(Some(PASSWORD)))
        .await
        .unwrap_or_else(|e| panic!("{name}: open: {e}"));
    assert_eq!(archive.parts().len(), 3, "{name}: parts");
    let path = VPath::new(MOVIE);
    let want = movie();
    assert_eq!(
        archive.stat(&path).await.unwrap().size,
        want.len() as u64,
        "{name}: size"
    );
    // The whole file in odd steps, then seeks forward and back across the part boundaries.
    let mut got = Vec::new();
    while got.len() < want.len() {
        let b = archive
            .read_at(&path, got.len() as u64, 7_777)
            .await
            .unwrap();
        assert!(!b.is_empty(), "{name}: short read at {}", got.len());
        got.extend_from_slice(&b);
    }
    assert!(got == want, "{name}: content");
    for off in [99_000u64, 39_990, 0, 80_123, 40_001, 5, 79_999] {
        let b = archive.read_at(&path, off, 64).await.unwrap();
        let end = (off as usize + 64).min(want.len());
        assert!(b[..] == want[off as usize..end], "{name}: seek to {off}");
    }

    // Without the password the encrypted headers keep everything locked.
    let e = ArchiveSource::open(src.clone(), &first, with_password(None))
        .await
        .err()
        .unwrap_or_else(|| panic!("{name}: opened without the password"));
    assert!(
        matches!(ArchiveProblem::of(&e), Some(ArchiveProblem::Locked(_))),
        "{name}: {e}"
    );

    // Without its middle part the set is incomplete and names that part.
    src.remove(&dir.join(PARTS[1])).await.unwrap();
    let e = ArchiveSource::open(src.clone(), &first, with_password(Some(PASSWORD)))
        .await
        .err()
        .unwrap_or_else(|| panic!("{name}: opened with a part missing"));
    match ArchiveProblem::of(&e) {
        Some(ArchiveProblem::Incomplete(m)) => {
            assert!(m.contains("part 2"), "{name}: {m}")
        }
        other => panic!("{name}: {e} gave {other:?}"),
    }

    for part in [PARTS[0], PARTS[2]] {
        src.remove(&dir.join(part)).await.unwrap();
    }
    src.remove_dir(&dir).await.unwrap();
}
