//! Issue #225: music and audiobook folders look into archives as video folders do (issue #205).
//! Tagged tones packed into tar sets (one split into pieces), a tag-less album named after its
//! archive, a locked RAR set, and an audiobook with its `metadata.opf` and cover in an archive.
//! An archive that did not change is not opened again.
mod common;

use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use async_trait::async_trait;
use bytes::Bytes;
use huehuecoyotl_library::archives::State;
use huehuecoyotl_library::{Library, rusqlite};
use huehuecoyotl_scanner::audiobooks::scan_audiobook_source;
use huehuecoyotl_scanner::music::{Cover, scan_music_source};
use huehuecoyotl_vfs::{
    ArchiveLayer, ArchiveOptions, Caps, Entry, LocalSource, Source, VPath, archive::ARCHIVE_SEP,
};

/// The local disk, counting reads of archive parts.
struct Counting {
    reads: AtomicU64,
}

impl Counting {
    fn take(&self) -> u64 {
        self.reads.swap(0, Ordering::SeqCst)
    }
}

#[async_trait]
impl Source for Counting {
    async fn list(&self, dir: &VPath) -> huehuecoyotl_vfs::Result<Vec<Entry>> {
        LocalSource.list(dir).await
    }
    async fn stat(&self, path: &VPath) -> huehuecoyotl_vfs::Result<Entry> {
        LocalSource.stat(path).await
    }
    async fn read_at(
        &self,
        path: &VPath,
        offset: u64,
        len: u32,
    ) -> huehuecoyotl_vfs::Result<Bytes> {
        let name = path.file_name();
        if name.contains(".tar") || name.contains(".rar") {
            self.reads.fetch_add(1, Ordering::SeqCst);
        }
        LocalSource.read_at(path, offset, len).await
    }
    fn capabilities(&self) -> Caps {
        LocalSource.capabilities()
    }
}

/// A ustar archive of these files.
fn tar(files: &[(&str, Vec<u8>)]) -> Vec<u8> {
    let mut out = Vec::new();
    for (name, data) in files {
        let mut h = vec![0u8; 512];
        h[..name.len()].copy_from_slice(name.as_bytes());
        h[100..108].copy_from_slice(b"0000644\0");
        h[124..136].copy_from_slice(format!("{:011o}\0", data.len()).as_bytes());
        h[136..148].copy_from_slice(b"14000000000\0");
        h[148..156].copy_from_slice(b"        ");
        h[156] = b'0';
        h[257..263].copy_from_slice(b"ustar\0");
        h[263..265].copy_from_slice(b"00");
        let sum: u32 = h.iter().map(|&b| u32::from(b)).sum();
        h[148..156].copy_from_slice(format!("{sum:06o}\0 ").as_bytes());
        out.extend_from_slice(&h);
        out.extend_from_slice(data);
        out.resize(out.len().div_ceil(512) * 512, 0);
    }
    out.resize(out.len() + 1024, 0);
    out
}

/// Pack these files of `staging` (relative names) into `dest`.
fn pack(staging: &Path, names: &[&str], dest: &Path) -> Vec<u8> {
    let files: Vec<(&str, Vec<u8>)> = names
        .iter()
        .map(|n| (*n, std::fs::read(staging.join(n)).unwrap()))
        .collect();
    let bytes = tar(&files);
    std::fs::create_dir_all(dest.parent().unwrap()).unwrap();
    std::fs::write(dest, &bytes).unwrap();
    bytes
}

fn flac(dir: &Path, rel: &str, tags: &[(&str, &str)]) {
    common::tone(dir, rel, &["-c:a", "flac"], 44100, 0.5, tags, None);
}

fn mp3(dir: &Path, rel: &str, tags: &[(&str, &str)]) {
    common::tone(
        dir,
        rel,
        &["-c:a", "libmp3lame", "-b:a", "64k"],
        22_050,
        1.0,
        tags,
        None,
    );
}

async fn q(lib: &Library, sql: &'static str) -> Vec<String> {
    lib.read(move |c| {
        let mut st = c.prepare(sql)?;
        let rows = st.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<Vec<String>>>()?)
    })
    .await
    .unwrap()
}

async fn library(d: &Path, root: &Path, content: &str) -> Library {
    let lib = Library::open(&d.join("library.db")).unwrap();
    let (root, content) = (root.to_string_lossy().to_string(), content.to_string());
    lib.write(move |c| {
        c.execute(
            "INSERT INTO source(id, kind, name, root, content) VALUES (2, 'local', 'Shelf', ?1, ?2)",
            [root, content],
        )?;
        Ok(())
    })
    .await
    .unwrap();
    lib
}

fn rar_fixture(dest: &Path) {
    let here = Path::new(env!("CARGO_MANIFEST_DIR")).join("../vfs/tests/fixtures/rar");
    std::fs::create_dir_all(dest).unwrap();
    for n in 1..=3 {
        let name = format!("heat.part{n}.rar");
        std::fs::copy(here.join(&name), dest.join(&name)).unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn albums_inside_archives() {
    if !common::ffmpeg() {
        eprintln!("skipped: ffmpeg is not installed");
        return;
    }
    let d = tempfile::tempdir().unwrap();
    let (stage, m) = (d.path().join("stage"), d.path().join("music"));
    // A tagged album with its cover in one tar.
    for (n, title) in [(1, "Opening"), (2, "Closing")] {
        flac(
            &stage,
            &format!("Packed/0{n} {title}.flac"),
            &[
                ("title", title),
                ("artist", "Tar Band"),
                ("album_artist", "Tar Band"),
                ("album", "Packed Album"),
                ("track", &n.to_string()),
            ],
        );
    }
    common::png(&stage.join("Packed/cover.png"), [200, 30, 30]);
    pack(
        &stage,
        &[
            "Packed/01 Opening.flac",
            "Packed/02 Closing.flac",
            "Packed/cover.png",
        ],
        &m.join("Tar Band/Packed Album.tar"),
    );
    // A tag-less album: its archive names it, cut into pieces.
    flac(&stage, "Quiet/01 First Song.flac", &[]);
    flac(&stage, "Quiet/02 Second Song.flac", &[]);
    let set = tar(&[
        (
            "01 First Song.flac",
            std::fs::read(stage.join("Quiet/01 First Song.flac")).unwrap(),
        ),
        (
            "02 Second Song.flac",
            std::fs::read(stage.join("Quiet/02 Second Song.flac")).unwrap(),
        ),
    ]);
    let dir = m.join("Some Artist");
    std::fs::create_dir_all(&dir).unwrap();
    let piece = set.len().div_ceil(3);
    for (i, c) in set.chunks(piece).enumerate() {
        std::fs::write(dir.join(format!("Quiet Album.tar.{:03}", i + 1)), c).unwrap();
    }
    // A locked set: its names are hidden too.
    rar_fixture(&m.join("Locked"));

    let lib = library(d.path(), &m, "music").await;
    let share = Arc::new(Counting {
        reads: AtomicU64::new(0),
    });
    let src: Arc<dyn Source> = share.clone();
    let root = VPath::new(m.to_string_lossy());
    let r = scan_music_source(&lib, &src, 2, &root).await.unwrap();
    assert_eq!(
        (r.files_seen, r.added, r.archives, r.archives_attention),
        (4, 4, 3, 1)
    );
    assert!(share.take() > 0);
    assert_eq!(
        q(&lib, "SELECT path FROM file ORDER BY path").await,
        [
            "Some Artist/Quiet Album.tar.001//01 First Song.flac",
            "Some Artist/Quiet Album.tar.001//02 Second Song.flac",
            "Tar Band/Packed Album.tar//Packed/01 Opening.flac",
            "Tar Band/Packed Album.tar//Packed/02 Closing.flac",
        ]
    );
    assert_eq!(
        q(
            &lib,
            "SELECT a.title || ' / ' || p.title FROM item a JOIN item p ON p.id = a.parent_id WHERE a.kind = 'album' ORDER BY a.title"
        )
        .await,
        ["Packed Album / Tar Band", "Quiet Album / Some Artist"]
    );
    assert_eq!(
        q(
            &lib,
            "SELECT title FROM item WHERE kind = 'track' ORDER BY title"
        )
        .await,
        ["Closing", "First Song", "Opening", "Second Song"]
    );
    // The cover inside the archive is the album's, read through an archive layer.
    let covers: Vec<&VPath> = r
        .covers
        .iter()
        .filter_map(|(_, c)| match c {
            Cover::Sidecar(p) => Some(p),
            Cover::Embedded(_) => None,
        })
        .collect();
    assert_eq!(covers.len(), 1);
    assert!(
        covers[0]
            .as_str()
            .ends_with("Packed Album.tar//Packed/cover.png")
    );
    let layer = ArchiveLayer::new(src.clone(), ArchiveOptions::default());
    let png = layer.read_at(covers[0], 0, 8).await.unwrap();
    assert_eq!(&png[1..4], b"PNG");
    let rows = lib
        .read(|c| huehuecoyotl_library::archives::of_source(c, 2))
        .await
        .unwrap();
    assert_eq!(rows["Locked/heat.part1.rar"].state, State::Locked);
    assert_eq!(rows["Some Artist/Quiet Album.tar.001"].parts, 3);
    share.take();

    // Nothing changed: no archive is opened again, and the tracks stay.
    let r = scan_music_source(&lib, &src, 2, &root).await.unwrap();
    assert_eq!((r.added, r.removed, r.archives_attention), (0, 0, 1));
    assert_eq!(share.take(), 0, "unchanged archives are not read again");
    assert_eq!(q(&lib, "SELECT path FROM file").await.len(), 4);

    // An archive that goes: its tracks and album go with it.
    std::fs::remove_file(m.join("Tar Band/Packed Album.tar")).unwrap();
    let r = scan_music_source(&lib, &src, 2, &root).await.unwrap();
    assert_eq!(r.removed, 2);
    assert!(
        q(&lib, "SELECT path FROM file")
            .await
            .iter()
            .all(|p| !p.contains("Packed"))
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn audiobooks_inside_archives() {
    if !common::ffmpeg() {
        eprintln!("skipped: ffmpeg is not installed");
        return;
    }
    let d = tempfile::tempdir().unwrap();
    let (stage, b) = (d.path().join("stage"), d.path().join("books"));
    for n in 1..=2 {
        mp3(
            &stage,
            &format!("Packed Book/0{n}.mp3"),
            &[("track", &n.to_string())],
        );
    }
    std::fs::write(
        stage.join("Packed Book/metadata.opf"),
        r#"<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata>
    <dc:title>The Packed Title</dc:title>
    <dc:creator opf:role="aut">Opf Author</dc:creator>
  </metadata>
</package>"#,
    )
    .unwrap();
    common::png(&stage.join("Packed Book/cover.png"), [10, 90, 200]);
    pack(
        &stage,
        &[
            "Packed Book/01.mp3",
            "Packed Book/02.mp3",
            "Packed Book/metadata.opf",
            "Packed Book/cover.png",
        ],
        &b.join("Folder Author/Packed Book.tar"),
    );
    // A tag-less book directly in its archive: the archive's name gives title and author.
    mp3(&stage, "Flat/Track.mp3", &[]);
    pack(
        &stage.join("Flat"),
        &["Track.mp3"],
        &b.join("Flat Title - Flat Author.tar"),
    );
    // Archive passwords are for what the folder plays: here a locked set needs attention.
    rar_fixture(&b.join("Locked"));

    let lib = library(d.path(), &b, "audiobooks").await;
    let share = Arc::new(Counting {
        reads: AtomicU64::new(0),
    });
    let src: Arc<dyn Source> = share.clone();
    let root = VPath::new(b.to_string_lossy());
    let r = scan_audiobook_source(&lib, &src, 2, &root).await.unwrap();
    assert_eq!(
        (
            r.files_seen,
            r.books,
            r.read,
            r.archives,
            r.archives_attention
        ),
        (3, 2, 2, 3, 1)
    );
    let listed = q(
        &lib,
        "SELECT i.title || ' | ' || coalesce((SELECT group_concat(p.title, ', ') FROM book_credit c JOIN item p ON p.id = c.person_id WHERE c.book_id = i.id AND c.role = 'author'), '')
         || ' | ' || (SELECT count(*) FROM book_file f WHERE f.book_id = i.id)
         FROM item i JOIN book b ON b.item_id = i.id ORDER BY i.title",
    )
    .await;
    assert_eq!(
        listed,
        [
            "Flat Title | Flat Author | 1",
            "The Packed Title | Opf Author | 2"
        ]
    );
    let covers: Vec<String> = r
        .covers
        .iter()
        .filter_map(|(_, c)| match c {
            Cover::Sidecar(p) => Some(p.as_str().to_string()),
            Cover::Embedded(_) => None,
        })
        .collect();
    assert_eq!(covers.len(), 1);
    assert!(covers[0].contains(ARCHIVE_SEP) && covers[0].ends_with("cover.png"));
    share.take();

    // Nothing changed: no book is read again and no archive opened.
    let r = scan_audiobook_source(&lib, &src, 2, &root).await.unwrap();
    assert_eq!((r.books, r.read, r.removed), (2, 0, 0));
    assert_eq!(share.take(), 0, "unchanged archives are not read again");
}
