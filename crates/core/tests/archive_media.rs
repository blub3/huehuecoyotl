//! Issue #225 end to end: an audiobook and an album packed in archives on this computer. The
//! book plays its files through `coyotl://` URLs and gets the cover from inside its archive;
//! the album's tags are read for Edit tags…, which leaves files inside archives as they are.

use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, unbounded};
use huehuecoyotl_core::{Core, Event};
use huehuecoyotl_library::rusqlite::Connection;
use huehuecoyotl_stream::{MpvStreamCbInfo, coyotl_stream_open};
use serde_json::{Value, json};

fn ffmpeg(args: &[&str], out: &Path) -> bool {
    std::fs::create_dir_all(out.parent().unwrap()).unwrap();
    Command::new("ffmpeg")
        .args(["-nostdin", "-loglevel", "error", "-y"])
        .args(args)
        .arg(out)
        .status()
        .is_ok_and(|s| s.success())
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

fn read_all(url: &str) -> Vec<u8> {
    let uri = std::ffi::CString::new(url).unwrap();
    let mut info = MpvStreamCbInfo {
        cookie: std::ptr::null_mut(),
        read_fn: None,
        seek_fn: None,
        size_fn: None,
        close_fn: None,
        cancel_fn: None,
    };
    assert_eq!(
        unsafe { coyotl_stream_open(std::ptr::null_mut(), uri.as_ptr() as *mut _, &mut info) },
        0,
        "open {url}"
    );
    let (read, close) = (info.read_fn.unwrap(), info.close_fn.unwrap());
    let mut out = Vec::new();
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        let n = unsafe { read(info.cookie, buf.as_mut_ptr().cast(), buf.len() as u64) };
        assert!(n >= 0, "read error");
        if n == 0 {
            break;
        }
        out.extend_from_slice(&buf[..n as usize]);
    }
    unsafe { close(info.cookie) };
    out
}

fn answer(rx: &Receiver<Event>, id: u64) -> (String, Value) {
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        match rx
            .recv_timeout(deadline.saturating_duration_since(Instant::now()))
            .expect("no answer")
        {
            Event::MusicDetail {
                request_id,
                kind,
                json,
            } if request_id == id => {
                return (kind.to_string(), serde_json::from_str(&json).unwrap());
            }
            Event::Error {
                request_id,
                message,
                ..
            } if request_id == id => panic!("{id}: {message}"),
            _ => {}
        }
    }
}

fn wait_row(db: &Path, sql: &str) -> i64 {
    let deadline = Instant::now() + Duration::from_secs(40);
    loop {
        if let Ok(c) = Connection::open(db)
            && let Ok(id) = c.query_row(sql, [], |r| r.get(0))
        {
            return id;
        }
        assert!(Instant::now() < deadline, "not there: {sql}");
        std::thread::sleep(Duration::from_millis(100));
    }
}

#[test]
fn books_and_albums_inside_archives() {
    // SAFETY: set before any thread of this test process reads the environment.
    unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
    let d = tempfile::tempdir().unwrap();
    let stage = d.path().join("stage");
    let tone = |rel: &str, codec: &[&str], tags: &[&str]| -> Option<Vec<u8>> {
        let out = stage.join(rel);
        let mut args = vec!["-f", "lavfi", "-i", "sine=duration=2"];
        args.extend_from_slice(codec);
        for t in tags {
            args.extend_from_slice(&["-metadata", t]);
        }
        ffmpeg(&args, &out).then(|| std::fs::read(&out).unwrap())
    };
    let mp3 = ["-c:a", "libmp3lame", "-b:a", "32k"];
    let Some(one) = tone("01.mp3", &mp3, &[]) else {
        eprintln!("skipped: ffmpeg is not installed");
        return;
    };
    let two = tone("02.mp3", &mp3, &[]).unwrap();
    let cover = stage.join("cover.png");
    assert!(ffmpeg(
        &[
            "-f",
            "lavfi",
            "-i",
            "color=c=0x3366cc:s=64x64",
            "-frames:v",
            "1"
        ],
        &cover
    ));
    let cover = std::fs::read(cover).unwrap();
    let books = d.path().join("books/Writer");
    std::fs::create_dir_all(&books).unwrap();
    std::fs::write(
        books.join("Packed Tale.tar"),
        tar(&[
            ("01.mp3", one.clone()),
            ("02.mp3", two.clone()),
            ("cover.png", cover),
        ]),
    )
    .unwrap();
    let tags = ["album=Packed", "artist=Tar Band", "album_artist=Tar Band"];
    let song = |n: u32| {
        tone(
            &format!("s{n}.flac"),
            &["-c:a", "flac"],
            &[
                tags.as_slice(),
                &[&format!("title=Song {n}"), &format!("track={n}")],
            ]
            .concat(),
        )
        .unwrap()
    };
    let music = d.path().join("music/Tar Band");
    std::fs::create_dir_all(&music).unwrap();
    std::fs::write(
        music.join("Packed.tar"),
        tar(&[("01.flac", song(1)), ("02.flac", song(2))]),
    )
    .unwrap();

    let data = d.path().join("data");
    let db = data.join("library.db");
    let (tx, rx) = unbounded();
    let core = Core::open(&data, "en-US", move |e| {
        let _ = tx.send(e);
    })
    .unwrap();
    core.set_music_online(1, false);
    core.add_library(2, &d.path().join("books").to_string_lossy(), "audiobooks");
    core.add_library(3, &d.path().join("music").to_string_lossy(), "music");

    // The book: named after its archive, playing through the stream, with its cover.
    let book = wait_row(
        &db,
        "SELECT i.id FROM item i JOIN book b ON b.item_id = i.id WHERE i.title = 'Packed Tale'
           AND (SELECT count(*) FROM book_file f WHERE f.book_id = i.id) = 2",
    );
    core.book_play(10, book, -1);
    let (kind, t) = answer(&rx, 10);
    assert_eq!(kind, "bookTicket");
    let files = t["files"].as_array().unwrap();
    assert_eq!(files.len(), 2, "{t}");
    for (f, bytes) in files.iter().zip([&one, &two]) {
        let url = f["url"].as_str().unwrap();
        assert!(url.starts_with("coyotl://"), "{url}");
        assert!(url.contains("Packed%20Tale.tar//"), "{url}");
        assert!(read_all(url) == *bytes, "streamed bytes differ");
    }
    wait_row(
        &db,
        &format!("SELECT item_id FROM artwork WHERE item_id = {book} AND role = 'poster'"),
    );

    // The album: its tags are read through the archive; Edit tags… changes none of its files.
    let album = wait_row(
        &db,
        "SELECT id FROM item WHERE kind = 'album' AND title = 'Packed'
           AND (SELECT count(*) FROM file WHERE path LIKE '%.tar//%.flac') = 2",
    );
    let edit = json!({ "scope": "album", "id": album, "changes": { "album": "Unpacked" } });
    core.library_call(20, "tagPreview", &edit.to_string());
    let (_, pv) = answer(&rx, 20);
    assert_eq!(
        (
            &pv["files"],
            &pv["willChange"],
            &pv["inArchive"],
            &pv["offline"]
        ),
        (&json!(2), &json!(0), &json!(2), &json!(0)),
        "{pv}"
    );
    let before = std::fs::read(music.join("Packed.tar")).unwrap();
    core.library_call(21, "tagWrite", &edit.to_string());
    let (_, r) = answer(&rx, 21);
    assert_eq!(r["updated"], 0, "{r}");
    let failed = r["failed"].as_array().unwrap();
    assert_eq!(failed.len(), 2, "{r}");
    assert!(failed.iter().all(|f| f["reason"] == "archive"), "{r}");
    assert_eq!(
        std::fs::read(music.join("Packed.tar")).unwrap(),
        before,
        "the archive is left as it was"
    );
}
