//! Issue #205 end to end: a folder on this computer with a video inside a split archive and a
//! damaged archive. The scan finds the video, playback streams it from the archive's parts
//! through a `coyotl://` URL, and the Sources page names the damaged archive.

use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, unbounded};
use huehuecoyotl_core::{Core, Event};
use huehuecoyotl_stream::{MpvStreamCbInfo, coyotl_stream_open};

fn wait_for(rx: &Receiver<Event>, what: &str, mut f: impl FnMut(&Event) -> bool) -> Event {
    let deadline = Instant::now() + Duration::from_secs(20);
    while let Ok(e) = rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        if f(&e) {
            return e;
        }
    }
    panic!("timed out waiting for {what}");
}

/// A ustar archive of these files.
fn tar(files: &[(&str, &[u8])]) -> Vec<u8> {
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

#[test]
fn videos_in_archives_play_and_problems_show() {
    // SAFETY: set before any thread of this test process reads the environment.
    unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
    let d = tempfile::tempdir().unwrap();
    let media = d.path().join("media");
    std::fs::create_dir_all(&media).unwrap();
    let movie: Vec<u8> = (0..400_000u32).map(|i| (i * 13 % 241) as u8).collect();
    let set = tar(&[("Heat (1995)/Heat.1995.1080p.mkv", &movie)]);
    for (i, c) in set.chunks(150_000).enumerate() {
        std::fs::write(media.join(format!("Heat (1995).tar.{:03}", i + 1)), c).unwrap();
    }
    let mut broken = tar(&[("Thief.1981.mkv", b"x")]);
    broken[0] = b'X';
    std::fs::write(media.join("Thief (1981).tar"), broken).unwrap();

    let (tx, rx) = unbounded();
    let core = Core::open(&d.path().join("data"), "en-US", move |e| {
        let _ = tx.send(e);
    })
    .unwrap();
    core.add_library(1, &media.to_string_lossy(), "video");
    wait_for(&rx, "scan end", |e| {
        matches!(e, Event::ScanState { running: false, .. })
    });

    core.browse_items(2, "movie", 0, "title", "", 0, 50);
    let Event::Page { items, .. } = wait_for(&rx, "page", |e| {
        matches!(e, Event::Page { request_id: 2, .. })
    }) else {
        unreachable!()
    };
    assert_eq!(items.len(), 1, "{items:?}");
    assert_eq!(items[0].title, "Heat");

    core.open_item(3, items[0].id);
    let ev = wait_for(&rx, "ticket", |e| {
        matches!(
            e,
            Event::Playback { request_id: 3, .. } | Event::Error { request_id: 3, .. }
        )
    });
    let Event::Playback { ticket, .. } = ev else {
        panic!("{ev:?}")
    };
    assert!(ticket.is_network, "streamed, not opened by mpv itself");
    assert!(ticket.url.starts_with("coyotl://"), "{}", ticket.url);
    assert!(
        ticket
            .url
            .ends_with("/Heat%20(1995).tar.001//Heat%20(1995)/Heat.1995.1080p.mkv"),
        "{}",
        ticket.url
    );
    assert!(read_all(&ticket.url) == movie, "streamed bytes differ");

    // "Save as…" writes the movie itself, not the archive's parts.
    let dest = d.path().join("out/Heat.mkv");
    std::fs::create_dir_all(dest.parent().unwrap()).unwrap();
    core.export_item(5, items[0].id, 0, &dest.to_string_lossy(), false);
    let ev = wait_for(&rx, "export", |e| {
        matches!(
            e,
            Event::Downloads { request_id: 5, .. } | Event::Error { request_id: 5, .. }
        )
    });
    let Event::Downloads { items: rows, .. } = ev else {
        panic!("{ev:?}")
    };
    let id = rows
        .iter()
        .find(|r| r.kind == "export")
        .expect("export row")
        .id;
    let end = Instant::now() + Duration::from_secs(20);
    let mut req = 100;
    loop {
        assert!(Instant::now() < end, "export did not finish");
        req += 1;
        core.downloads(req);
        let Event::Downloads { items: rows, .. } = wait_for(
            &rx,
            "list",
            |e| matches!(e, Event::Downloads { request_id, .. } if *request_id == req),
        ) else {
            unreachable!()
        };
        let r = rows.iter().find(|r| r.id == id).unwrap();
        assert_ne!(r.state, "failed", "{r:?}");
        if r.state == "done" {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    assert!(std::fs::read(&dest).unwrap() == movie, "saved bytes differ");
    let saved: Vec<_> = std::fs::read_dir(dest.parent().unwrap())
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(saved, ["Heat.mkv"], "no archive parts");

    core.shares(4);
    let Event::MusicDetail { json, .. } = wait_for(&rx, "overview", |e| {
        matches!(e, Event::MusicDetail { request_id: 4, .. })
    }) else {
        unreachable!()
    };
    let v: serde_json::Value = serde_json::from_str(&json).unwrap();
    let archives = &v["local"][0]["archives"];
    assert_eq!(archives.as_array().map(Vec::len), Some(1), "{v}");
    assert_eq!(archives[0]["path"], "Thief (1981).tar");
    assert_eq!(archives[0]["state"], "damaged");
}
