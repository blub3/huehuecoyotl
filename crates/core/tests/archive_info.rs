//! Issue #207 end to end: the media page asks how an item's archive is stored. A stored 7z cut
//! into three pieces names its parts with their sizes and says the file is stored; a compressed
//! 7z says compressed; a file outside archives is not in one; Check again queues a scan that
//! opens the archive again.

use std::io::Cursor;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, unbounded};
use huehuecoyotl_core::{Core, Event};
use serde_json::{Value, json};
use sevenz_rust2::{ArchiveEntry, ArchiveWriter, EncoderMethod};

fn movie(seed: u8) -> Vec<u8> {
    let mut v = vec![0x1a, 0x45, 0xdf, 0xa3];
    v.extend((0..300_000u32).map(|i| (i as u8).wrapping_mul(seed)));
    v
}

fn seven(name: &str, data: &[u8], method: EncoderMethod) -> Vec<u8> {
    let mut w = ArchiveWriter::new(Cursor::new(Vec::new())).unwrap();
    w.set_content_methods(vec![method.into()]);
    w.push_archive_entry(
        ArchiveEntry::new_file(name),
        Some(Cursor::new(data.to_vec())),
    )
    .unwrap();
    w.finish().unwrap().into_inner()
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

#[test]
fn archive_info_for_the_media_page() {
    // SAFETY: set before any thread of this test process reads the environment.
    unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
    let d = tempfile::tempdir().unwrap();
    let media = d.path().join("media");
    std::fs::create_dir_all(&media).unwrap();
    let heat = seven("Heat (1995)/Heat.mkv", &movie(7), EncoderMethod::COPY);
    let mut sizes = Vec::new();
    for (i, c) in heat.chunks(120_000).enumerate() {
        std::fs::write(media.join(format!("Heat (1995).7z.{:03}", i + 1)), c).unwrap();
        sizes.push(c.len() as u64);
    }
    assert_eq!(sizes.len(), 3);
    std::fs::write(
        media.join("Ronin (1998).7z"),
        seven("Ronin (1998)/Ronin.mkv", &movie(3), EncoderMethod::LZMA2),
    )
    .unwrap();
    std::fs::write(media.join("Alien (1979).mkv"), movie(5)).unwrap();

    let (tx, rx) = unbounded();
    let core = Core::open(&d.path().join("data"), "en-US", move |e| {
        let _ = tx.send(e);
    })
    .unwrap();
    core.add_library(1, &media.to_string_lossy(), "video");
    wait_for(&rx, "scan end", |e| {
        matches!(e, Event::ScanState { running: false, .. })
    });

    let mut req = 100;
    let mut files = std::collections::HashMap::new();
    req += 1;
    core.browse_items(req, "movie", 0, "title", "", 0, 50);
    let Event::Page { items, .. } = wait_for(&rx, "page", |e| matches!(e, Event::Page { .. }))
    else {
        unreachable!()
    };
    assert_eq!(items.len(), 3);
    for it in items {
        req += 1;
        let r = req;
        core.item_detail(r, it.id);
        let Event::Detail { detail, .. } = wait_for(
            &rx,
            "detail",
            |e| matches!(e, Event::Detail { request_id, .. } if *request_id == r),
        ) else {
            unreachable!()
        };
        files.insert(it.title.clone(), detail.files[0].id);
    }
    let mut call = |action: &str, args: Value| -> Value {
        req += 1;
        let r = req;
        core.library_call(r, action, &args.to_string());
        match wait_for(
            &rx,
            action,
            |e| matches!(e, Event::MusicDetail { request_id, .. } | Event::Error { request_id, .. } if *request_id == r),
        ) {
            Event::MusicDetail { kind, json, .. } => {
                assert_eq!(kind, "archiveInfo");
                serde_json::from_str(&json).unwrap()
            }
            e => panic!("{action}: {e:?}"),
        }
    };

    let v = call("archiveInfo", json!({ "fileId": files["Heat"] }));
    assert_eq!(v["inArchive"], true);
    assert_eq!(v["name"], "Heat (1995).7z.001");
    assert_eq!(
        (v["state"].as_str(), v["partCount"].as_u64()),
        (Some("ok"), Some(3))
    );
    let parts = v["parts"].as_array().expect("parts listed");
    let names: Vec<&str> = parts.iter().map(|p| p["name"].as_str().unwrap()).collect();
    assert_eq!(
        names,
        [
            "Heat (1995).7z.001",
            "Heat (1995).7z.002",
            "Heat (1995).7z.003"
        ]
    );
    let got: Vec<u64> = parts.iter().map(|p| p["size"].as_u64().unwrap()).collect();
    assert_eq!(got, sizes);
    assert_eq!(
        (v["stored"].as_bool(), v["encrypted"].as_bool()),
        (Some(true), Some(false))
    );
    assert!(v["checkedAt"].as_i64().unwrap() > 0);
    assert_eq!(v["missing"], json!([]));

    let v = call("archiveInfo", json!({ "fileId": files["Ronin"] }));
    assert_eq!(
        (v["partCount"].as_u64(), v["stored"].as_bool()),
        (Some(1), Some(false))
    );

    let v = call("archiveInfo", json!({ "fileId": files["Alien"] }));
    assert_eq!(v["inArchive"], false);

    // Check again queues a scan of the folder.
    let v = call("archiveRecheck", json!({ "fileId": files["Heat"] }));
    assert_eq!(v["checking"], true);
    wait_for(&rx, "rescan", |e| {
        matches!(e, Event::ScanState { running: false, .. })
    });
    let v = call("archiveInfo", json!({ "fileId": files["Heat"] }));
    assert_eq!(v["state"], "ok");
}
