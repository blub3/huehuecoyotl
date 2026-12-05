//! Issue #206 end to end: encrypted 7z archives and a ZipCrypto ZIP (issue #215) in a folder
//! on this computer are Locked after the scan; adding passwords (a wrong one, then the right one) opens them without a manual
//! rescan, the password is remembered, removing it asks with the items it opened and locks them
//! again, and adding it again opens them again.

use std::io::Cursor;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, unbounded};
use huehuecoyotl_core::{Core, Event};
use huehuecoyotl_stream::{MpvStreamCbInfo, coyotl_stream_open};
use serde_json::{Value, json};
use sevenz_rust2::encoder_options::AesEncoderOptions;
use sevenz_rust2::{ArchiveEntry, ArchiveWriter, EncoderMethod, Password};

const RIGHT: &str = "kojote-2026";

fn movie(seed: u8) -> Vec<u8> {
    // A Matroska start, so the password check sees a video.
    let mut v = vec![0x1a, 0x45, 0xdf, 0xa3];
    v.extend((0..200_000u32).map(|i| (i as u8).wrapping_mul(seed)));
    v
}

/// An AES-256 + LZMA2 7z of one file; `hide` encrypts the headers too.
fn encrypted(name: &str, data: &[u8], hide: bool) -> Vec<u8> {
    let mut w = ArchiveWriter::new(Cursor::new(Vec::new())).unwrap();
    w.set_content_methods(vec![
        AesEncoderOptions::new(Password::new(RIGHT)).into(),
        EncoderMethod::LZMA2.into(),
    ]);
    w.set_encrypt_header(hide);
    w.push_archive_entry(
        ArchiveEntry::new_file(name),
        Some(Cursor::new(data.to_vec())),
    )
    .unwrap();
    w.finish().unwrap().into_inner()
}

/// One byte of CRC-32 (on the register as it is, as ZipCrypto's keys use it).
fn crc_step(c: u32, b: u8) -> u32 {
    let mut c = c ^ u32::from(b);
    for _ in 0..8 {
        c = if c & 1 != 0 {
            0xEDB8_8320 ^ (c >> 1)
        } else {
            c >> 1
        };
    }
    c
}

fn crc32(data: &[u8]) -> u32 {
    !data.iter().fold(!0u32, |c, &b| crc_step(c, b))
}

/// A ZIP of one stored file, encrypted with ZipCrypto (APPNOTE 6.1).
fn zipcrypto(name: &str, data: &[u8]) -> Vec<u8> {
    let crc = crc32(data);
    let mut k = [0x1234_5678u32, 0x2345_6789, 0x3456_7890];
    let update = |k: &mut [u32; 3], b: u8| {
        k[0] = crc_step(k[0], b);
        k[1] = k[1]
            .wrapping_add(k[0] & 0xff)
            .wrapping_mul(134_775_813)
            .wrapping_add(1);
        k[2] = crc_step(k[2], (k[1] >> 24) as u8);
    };
    for b in RIGHT.bytes() {
        update(&mut k, b);
    }
    let mut body: Vec<u8> = (0..11u8).map(|i| i.wrapping_mul(29)).collect();
    body.push((crc >> 24) as u8);
    body.extend_from_slice(data);
    for b in &mut body {
        let t = (k[2] | 2) & 0xffff;
        let p = *b;
        *b ^= ((t * (t ^ 1)) >> 8) as u8;
        update(&mut k, p);
    }
    let fields = |v: &mut Vec<u8>| {
        v.extend_from_slice(&[1, 0, 0, 0, 0, 0, 0, 0x58]); // flags 1, stored, time, date
        v.extend_from_slice(&crc.to_le_bytes());
        v.extend_from_slice(&(body.len() as u32).to_le_bytes());
        v.extend_from_slice(&(data.len() as u32).to_le_bytes());
        v.extend_from_slice(&(name.len() as u16).to_le_bytes());
        v.extend_from_slice(&[0, 0]);
    };
    let mut out = vec![0x50, 0x4b, 3, 4, 20, 0];
    fields(&mut out);
    out.extend_from_slice(name.as_bytes());
    out.extend_from_slice(&body);
    let cd_at = out.len() as u32;
    let mut cd = vec![0x50, 0x4b, 1, 2, 20, 0, 20, 0];
    fields(&mut cd);
    cd.extend_from_slice(&[0; 14]); // comment, disk, attributes, local header at 0
    cd.extend_from_slice(name.as_bytes());
    out.extend_from_slice(&cd);
    out.extend_from_slice(&[0x50, 0x4b, 5, 6, 0, 0, 0, 0, 1, 0, 1, 0]);
    out.extend_from_slice(&(cd.len() as u32).to_le_bytes());
    out.extend_from_slice(&cd_at.to_le_bytes());
    out.extend_from_slice(&[0, 0]);
    out
}

fn wait_for(rx: &Receiver<Event>, what: &str, mut f: impl FnMut(&Event) -> bool) -> Event {
    let deadline = Instant::now() + Duration::from_secs(60);
    while let Ok(e) = rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        if f(&e) {
            return e;
        }
    }
    panic!("timed out waiting for {what}");
}

struct T {
    core: Core,
    rx: Receiver<Event>,
    req: u64,
}

impl T {
    fn call(&mut self, action: &str, args: Value) -> Value {
        self.req += 1;
        let id = self.req;
        self.core.library_call(id, action, &args.to_string());
        match wait_for(
            &self.rx,
            action,
            |e| matches!(e, Event::MusicDetail { request_id, .. } | Event::Error { request_id, .. } if *request_id == id),
        ) {
            Event::MusicDetail { json, .. } => serde_json::from_str(&json).unwrap(),
            e => panic!("{action}: {e:?}"),
        }
    }

    fn movies(&mut self) -> Vec<(i64, String)> {
        self.req += 1;
        let id = self.req;
        self.core.browse_items(id, "movie", 0, "title", "", 0, 50);
        let Event::Page { items, .. } = wait_for(
            &self.rx,
            "page",
            |e| matches!(e, Event::Page { request_id, .. } if *request_id == id),
        ) else {
            unreachable!()
        };
        items.into_iter().map(|i| (i.id, i.title)).collect()
    }

    /// Poll until the movies are these titles.
    fn until_movies(&mut self, want: &[&str]) -> Vec<(i64, String)> {
        let end = Instant::now() + Duration::from_secs(90);
        loop {
            let m = self.movies();
            let mut titles: Vec<&str> = m.iter().map(|(_, t)| t.as_str()).collect();
            titles.sort();
            if titles == want {
                return m;
            }
            assert!(Instant::now() < end, "movies {titles:?}, want {want:?}");
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    fn locked(&mut self) -> usize {
        self.req += 1;
        let id = self.req;
        self.core.shares(id);
        let Event::MusicDetail { json, .. } = wait_for(
            &self.rx,
            "overview",
            |e| matches!(e, Event::MusicDetail { request_id, .. } if *request_id == id),
        ) else {
            unreachable!()
        };
        let v: Value = serde_json::from_str(&json).unwrap();
        v["local"][0]["archives"]
            .as_array()
            .map_or(0, |a| a.iter().filter(|a| a["state"] == "locked").count())
    }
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
        0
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

#[test]
fn passwords_open_locked_archives() {
    // SAFETY: set before any thread of this test process reads the environment.
    unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
    let d = tempfile::tempdir().unwrap();
    let media = d.path().join("media");
    std::fs::create_dir_all(&media).unwrap();
    let heat = movie(7);
    std::fs::write(
        media.join("Heat (1995).7z"),
        encrypted("Heat (1995)/Heat.mkv", &heat, true),
    )
    .unwrap();
    std::fs::write(
        media.join("Ronin (1998).7z"),
        encrypted("Ronin (1998)/Ronin.mkv", &movie(3), false),
    )
    .unwrap();
    let collateral = movie(5);
    std::fs::write(
        media.join("Collateral (2004).zip"),
        zipcrypto("Collateral (2004)/Collateral.mkv", &collateral),
    )
    .unwrap();

    let (tx, rx) = unbounded();
    let core = Core::open(&d.path().join("data"), "en-US", move |e| {
        let _ = tx.send(e);
    })
    .unwrap();
    let mut t = T { core, rx, req: 100 };
    t.core.add_library(1, &media.to_string_lossy(), "video");
    wait_for(&t.rx, "scan end", |e| {
        matches!(e, Event::ScanState { running: false, .. })
    });
    // Encrypted headers hide Heat; Ronin's and Collateral's files are listed but cannot play
    // yet.
    assert_eq!(t.locked(), 3);
    t.until_movies(&["Collateral", "Ronin"]);

    let v = t.call("archives", json!({}));
    assert_eq!(v["passwords"], json!([]));
    assert_eq!(
        (
            v["bufferMb"].as_u64(),
            v["scanDepth"].as_str(),
            v["skipDamaged"].as_bool()
        ),
        (Some(64), Some("thorough"), Some(true))
    );

    // A wrong password, then the right one: matched in the background, no rescan by hand.
    t.call(
        "archivePasswordAdd",
        json!({ "label": "old", "password": "nope" }),
    );
    let v = t.call(
        "archivePasswordAdd",
        json!({ "label": "mine", "password": RIGHT }),
    );
    assert_eq!(v["passwords"].as_array().unwrap().len(), 2);
    assert!(
        v.to_string().find(RIGHT).is_none(),
        "passwords are not listed"
    );
    let movies = t.until_movies(&["Collateral", "Heat", "Ronin"]);
    let end = Instant::now() + Duration::from_secs(60);
    while t.locked() > 0 {
        assert!(Instant::now() < end, "still locked");
        std::thread::sleep(Duration::from_millis(200));
    }
    let v = t.call("archives", json!({}));
    let mine = v["passwords"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["label"] == "mine")
        .unwrap()
        .clone();
    let old = v["passwords"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["label"] == "old")
        .unwrap()
        .clone();
    assert_eq!(
        (mine["opens"].as_u64(), old["opens"].as_u64()),
        (Some(3), Some(0))
    );
    let mine_id = mine["id"].as_i64().unwrap();
    let shown = t.call("archivePassword", json!({ "id": mine_id }));
    assert_eq!(shown["password"], RIGHT);

    // Heat plays from the encrypted archive.
    let heat_id = movies.iter().find(|(_, n)| n == "Heat").unwrap().0;
    t.req += 1;
    let rid = t.req;
    t.core.open_item(rid, heat_id);
    let ev = wait_for(
        &t.rx,
        "ticket",
        |e| matches!(e, Event::Playback { request_id, .. } | Event::Error { request_id, .. } if *request_id == rid),
    );
    let Event::Playback { ticket, .. } = ev else {
        panic!("{ev:?}")
    };
    assert!(read_all(&ticket.url) == heat, "decrypted bytes differ");

    // And Collateral from the encrypted ZIP.
    let id = movies.iter().find(|(_, n)| n == "Collateral").unwrap().0;
    t.req += 1;
    let rid = t.req;
    t.core.open_item(rid, id);
    let ev = wait_for(
        &t.rx,
        "ticket",
        |e| matches!(e, Event::Playback { request_id, .. } | Event::Error { request_id, .. } if *request_id == rid),
    );
    let Event::Playback { ticket, .. } = ev else {
        panic!("{ev:?}")
    };
    assert!(
        read_all(&ticket.url) == collateral,
        "decrypted ZIP bytes differ"
    );

    // Removing it names what can no longer play, then locks the archives again.
    let p = t.call("archivePasswordRemovePreview", json!({ "id": mine_id }));
    assert_eq!(p["items"], json!(["Collateral", "Heat", "Ronin"]));
    t.call("archivePasswordRemove", json!({ "id": mine_id }));
    t.until_movies(&["Collateral", "Ronin"]);
    let end = Instant::now() + Duration::from_secs(60);
    while t.locked() < 3 {
        assert!(Instant::now() < end, "not locked again");
        std::thread::sleep(Duration::from_millis(200));
    }

    // Adding it again retries every locked archive.
    t.call(
        "archivePasswordAdd",
        json!({ "label": "again", "password": RIGHT }),
    );
    t.until_movies(&["Collateral", "Heat", "Ronin"]);

    // Issue #194: the password is in no file of the data folder, and the diagnostics export
    // hides it even where a log line carried it.
    let data = d.path().join("data");
    for f in walk(&data) {
        let text = String::from_utf8_lossy(&std::fs::read(&f).unwrap()).into_owned();
        assert!(!text.contains(RIGHT), "the password is in {}", f.display());
    }
    std::fs::create_dir_all(data.join("logs")).unwrap();
    std::fs::write(
        data.join("logs/coyotl.log"),
        format!("a line that should never be: password {RIGHT}\n"),
    )
    .unwrap();
    let export = d.path().join("diagnostics.txt");
    t.core.export_diagnostics(&export, "test").unwrap();
    let text = std::fs::read_to_string(&export).unwrap();
    assert!(!text.contains(RIGHT), "the password is in the export");
    assert!(text.contains("password <archive-password-"), "{text}");

    // The options.
    let v = t.call(
        "archiveSettings",
        json!({ "bufferMb": 128, "scanDepth": "quick", "skipDamaged": false }),
    );
    assert_eq!(
        (
            v["bufferMb"].as_u64(),
            v["scanDepth"].as_str(),
            v["skipDamaged"].as_bool()
        ),
        (Some(128), Some("quick"), Some(false))
    );
    t.req += 1;
    let rid = t.req;
    t.core.library_call(
        rid,
        "archiveSettings",
        &json!({ "bufferMb": 8 }).to_string(),
    );
    wait_for(
        &t.rx,
        "refused",
        |e| matches!(e, Event::Error { request_id, .. } if *request_id == rid),
    );
}

/// Every file under `dir`.
fn walk(dir: &std::path::Path) -> Vec<std::path::PathBuf> {
    let mut out = Vec::new();
    for e in std::fs::read_dir(dir).unwrap().flatten() {
        let p = e.path();
        if p.is_dir() {
            out.extend(walk(&p));
        } else {
            out.push(p);
        }
    }
    out
}
