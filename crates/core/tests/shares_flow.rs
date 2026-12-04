//! Issue #118: network shares through the public core API. Without servers: a share's password
//! moves from its folders' old keystore entries to the share's own at start-up (the in-memory
//! keystore of this process; the real one is never used). With the test servers (tests/servers,
//! `COYOTL_TEST_SERVERS=1`): two folders of one SMB share, added one after the other, become one
//! share with one password; removing a folder keeps the password; removing the share removes it.
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, unbounded};
use huehuecoyotl_core::{Core, Event, secrets};
use huehuecoyotl_library::rusqlite::Connection;
use serde_json::Value;

/// The tests share this process's in-memory keystore, and every library numbers its shares from
/// 1, so they run one at a time.
static SERIAL: std::sync::Mutex<()> = std::sync::Mutex::new(());

fn serial() -> std::sync::MutexGuard<'static, ()> {
    let guard = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
    // Never the real keystore: the test's in-memory one, before anything touches it.
    // SAFETY: set while holding the lock, before this test opens a core.
    unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
    // What an earlier test left in the keystore.
    for i in 1..=8 {
        secrets::delete_secrets(&format!("share:{i}"));
        secrets::delete_password(&format!("source:{i}"));
    }
    guard
}

fn open(data: &std::path::Path) -> (Core, Receiver<Event>) {
    // SAFETY: set before any thread of this test process reads the environment.
    unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
    let (tx, rx) = unbounded();
    let core = Core::open(data, "en-US", move |e| {
        let _ = tx.send(e);
    })
    .unwrap();
    (core, rx)
}

fn answer(rx: &Receiver<Event>, id: u64) -> Event {
    let deadline = Instant::now() + Duration::from_secs(60);
    while let Ok(e) = rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        match &e {
            Event::MusicDetail { request_id, .. }
            | Event::Error { request_id, .. }
            | Event::Libraries { request_id, .. }
                if *request_id == id =>
            {
                return e;
            }
            _ => {}
        }
    }
    panic!("no answer to {id}");
}

fn shares(core: &Core, rx: &Receiver<Event>, id: u64) -> Value {
    core.shares(id);
    match answer(rx, id) {
        Event::MusicDetail { json, .. } => serde_json::from_str(&json).unwrap(),
        e => panic!("{e:?}"),
    }
}

#[test]
fn passwords_move_to_the_share() {
    let _serial = serial();
    let d = tempfile::tempdir().unwrap();
    let data = d.path().join("data");
    drop(open(&data));
    // A share with two folders from before shares: the newer folder's password wins.
    let c = Connection::open(data.join("library.db")).unwrap();
    c.execute_batch(
        r#"INSERT INTO share(id, kind, name, config_json, credential_ref)
             VALUES (1, 'smb', 'media on nas', '{"protocol":"smb","host":"nas","share":"media","user":"me"}', 'share:1');
           INSERT INTO source(id, kind, name, config_json, root, content, share_id, credential_ref) VALUES
             (2, 'smb', 'Movies', '{}', '/Movies', 'video', 1, 'share:1'),
             (3, 'smb', 'Shows', '{}', '/Shows', 'video', 1, 'share:1');"#,
    )
    .unwrap();
    drop(c);
    secrets::store_password("source:2", "old-pass").unwrap();
    secrets::store_password("source:3", "new-pass").unwrap();
    let (core, rx) = open(&data);
    // The start-up has run once a request is answered after it.
    let v = shares(&core, &rx, 1);
    assert_eq!(v["shares"][0]["folders"].as_array().unwrap().len(), 2);
    let deadline = Instant::now() + Duration::from_secs(10);
    while secrets::load_password("share:1").is_empty() {
        assert!(Instant::now() < deadline, "password moved");
        std::thread::sleep(Duration::from_millis(50));
    }
    assert_eq!(secrets::load_password("share:1"), "new-pass");
    assert_eq!(
        secrets::load_password("source:3"),
        "",
        "the same password's old entry goes"
    );
    assert_eq!(
        secrets::load_password("source:2"),
        "old-pass",
        "a different one is kept until the share's works"
    );
}

#[test]
fn two_folders_one_share() {
    let _serial = serial();
    if std::env::var_os("COYOTL_TEST_SERVERS").is_none() {
        eprintln!("skipped: set COYOTL_TEST_SERVERS=1 with tests/servers running");
        return;
    }
    let d = tempfile::tempdir().unwrap();
    let (core, rx) = open(&d.path().join("data"));
    let spec = r#"{"protocol":"smb","host":"172.29.0.10","share":"media","user":"coyotl","path":"/Movies"}"#;
    core.add_network_library(1, spec, "coyotl-test");
    assert!(matches!(answer(&rx, 1), Event::Libraries { .. }));
    // The same server and share, written in capitals, joins the share.
    let spec2 = r#"{"protocol":"smb","host":"172.29.0.10","share":"MEDIA","user":"coyotl","path":"/Shows","name":"Shows"}"#;
    core.add_network_library(2, spec2, "coyotl-test");
    assert!(matches!(answer(&rx, 2), Event::Libraries { .. }));
    let v = shares(&core, &rx, 3);
    let list = v["shares"].as_array().unwrap();
    assert_eq!(list.len(), 1, "{v}");
    let share = list[0]["id"].as_i64().unwrap();
    let folders = list[0]["folders"].as_array().unwrap();
    assert_eq!(folders.len(), 2);
    assert_eq!(
        secrets::load_password(&format!("share:{share}")),
        "coyotl-test"
    );

    // Issue #120: browsing the share shows both folders as in the library, with a guess; a new
    // share's settings browse the same way, and a folder inside an added one says so.
    core.share_browse(40, &format!(r#"{{"share":{share}}}"#), "", "/");
    let b = match answer(&rx, 40) {
        Event::MusicDetail { kind, json, .. } if kind == "shareFolders" => {
            serde_json::from_str::<Value>(&json).unwrap()
        }
        e => panic!("{e:?}"),
    };
    let names: Vec<_> = b["folders"]
        .as_array()
        .unwrap()
        .iter()
        .map(|f| f["name"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["Movies", "Shows"], "{b}");
    for f in b["folders"].as_array().unwrap() {
        assert_eq!(f["guess"], "video", "{f}");
        assert_eq!(f["inLibrary"], serde_json::json!(["video"]), "{f}");
        assert!(f["looked"].as_bool().unwrap());
    }
    assert_eq!(b["folders"][0]["videos"], 1);
    core.share_browse(41, spec, "coyotl-test", "/Shows");
    let b = match answer(&rx, 41) {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };
    assert_eq!(
        b["share"], share,
        "a new share's settings find the share in the library"
    );
    assert_eq!(b["parent"], "/");
    assert_eq!(b["folders"][0]["name"], "Firefly");
    assert_eq!(b["folders"][0]["inside"], "Shows", "{b}");
    assert_eq!(b["folders"][0]["videos"], 2);

    // Adding a folder that is not there fails; adding one twice adds nothing.
    core.share_add_folders(4, share, r#"[{"path":"/Nothing","content":"video"}]"#);
    assert!(matches!(answer(&rx, 4), Event::Error { .. }));
    core.share_add_folders(5, share, r#"[{"path":"/Movies","content":"video"}]"#);
    answer(&rx, 5);
    assert_eq!(
        shares(&core, &rx, 6)["shares"][0]["folders"]
            .as_array()
            .unwrap()
            .len(),
        2
    );

    // Removing a folder keeps the share's password; removing the share takes it along.
    let first = folders[0]["sourceId"].as_i64().unwrap();
    core.remove_library(7, first);
    answer(&rx, 7);
    assert_eq!(
        secrets::load_password(&format!("share:{share}")),
        "coyotl-test"
    );
    core.share_remove(8, share);
    let v = match answer(&rx, 8) {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };
    assert!(v["shares"].as_array().unwrap().is_empty());
    assert_eq!(secrets::load_password(&format!("share:{share}")), "");
}

/// Issue #121 against the test servers: signing in to the SMB server lists its shares; a share
/// is created with its first folders in one call; signing in again finds it; a create whose
/// folders fail keeps neither a share nor a password.
#[test]
fn add_a_share_in_steps() {
    let _serial = serial();
    if std::env::var_os("COYOTL_TEST_SERVERS").is_none() {
        eprintln!("skipped: set COYOTL_TEST_SERVERS=1 with tests/servers running");
        return;
    }
    let d = tempfile::tempdir().unwrap();
    let (core, rx) = open(&d.path().join("data"));
    let detail = |e: Event| match e {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };
    let server = r#"{"protocol":"smb","host":"172.29.0.10","user":"coyotl"}"#;
    core.share_sign_in(1, server, "wrong");
    assert!(matches!(answer(&rx, 1), Event::Error { .. }));
    core.share_sign_in(2, server, "coyotl-test");
    let v = detail(answer(&rx, 2));
    assert_eq!(
        v["shares"],
        serde_json::json!([
            { "name": "media", "existing": null },
            { "name": "write", "existing": null },
            { "name": "write-ro", "existing": null }
        ])
    );

    // A failing folder keeps nothing.
    let spec = r#"{"protocol":"smb","host":"172.29.0.10","share":"media","user":"coyotl"}"#;
    core.share_create(
        3,
        spec,
        "coyotl-test",
        r#"[{"path":"/Nothing","content":"video"}]"#,
    );
    assert!(matches!(answer(&rx, 3), Event::Error { .. }));
    assert!(
        shares(&core, &rx, 4)["shares"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    assert_eq!(secrets::load_password("share:1"), "");

    core.share_sign_in(5, spec, "coyotl-test");
    let v = detail(answer(&rx, 5));
    assert_eq!(v["connected"], true);
    assert_eq!(v["folders"], 2);
    assert!(v["existing"].is_null());
    core.share_create(
        6,
        spec,
        "coyotl-test",
        r#"[{"path":"/Movies","content":"video"},{"path":"/Shows","content":"video"}]"#,
    );
    let v = detail(answer(&rx, 6));
    let list = v["shares"].as_array().unwrap();
    assert_eq!(list.len(), 1, "{v}");
    assert_eq!(list[0]["folders"].as_array().unwrap().len(), 2);
    let id = list[0]["id"].as_i64().unwrap();
    assert_eq!(
        secrets::load_password(&format!("share:{id}")),
        "coyotl-test"
    );

    core.share_sign_in(7, server, "coyotl-test");
    assert_eq!(detail(answer(&rx, 7))["shares"][0]["existing"], id);
    core.share_sign_in(8, spec, "coyotl-test");
    assert_eq!(detail(answer(&rx, 8))["existing"], id);
}

/// Issue #122 against the test servers: a share's address changes and its folder, items and
/// watched state stay; a wrong password keeps the old one; folders missing at the new place are
/// named and nothing is saved; a share changed to another's settings takes over its folders;
/// changing a folder's type moves its items.
#[test]
fn edit_a_share() {
    let _serial = serial();
    if std::env::var_os("COYOTL_TEST_SERVERS").is_none() {
        eprintln!("skipped: set COYOTL_TEST_SERVERS=1 with tests/servers running");
        return;
    }
    let d = tempfile::tempdir().unwrap();
    let (core, rx) = open(&d.path().join("data"));
    let detail = |e: Event| match e {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };
    let scanned = |source: i64| {
        let end = Instant::now() + Duration::from_secs(60);
        while Instant::now() < end {
            if let Ok(Event::ScanState {
                running: false,
                source_id,
                ..
            }) = rx.recv_timeout(Duration::from_millis(200))
                && source_id == source
            {
                return;
            }
        }
        panic!("no scan of {source}");
    };
    let movies = |id: u64| {
        core.browse_items(id, "movie", 0, "title", "", 0, 50);
        let end = Instant::now() + Duration::from_secs(30);
        while Instant::now() < end {
            if let Ok(Event::Page {
                request_id, items, ..
            }) = rx.recv_timeout(Duration::from_millis(200))
                && request_id == id
            {
                return items;
            }
        }
        panic!("no page");
    };

    let plain = r#"{"protocol":"smb","host":"172.29.0.10","share":"media","user":"coyotl"}"#;
    let port =
        r#"{"protocol":"smb","host":"172.29.0.10","port":445,"share":"media","user":"coyotl"}"#;
    core.add_network_library(
        1,
        &plain.replace('}', r#","path":"/Movies"}"#),
        "coyotl-test",
    );
    let Event::Libraries { libraries, .. } = answer(&rx, 1) else {
        panic!()
    };
    let folder = libraries[0].id;
    scanned(folder);
    let items = movies(2);
    assert_eq!(items.len(), 1);
    let movie = items[0].id;
    core.set_watched(movie, true);
    let share = shares(&core, &rx, 3)["shares"][0]["id"].as_i64().unwrap();
    let pass = || secrets::load_password(&format!("share:{share}"));

    // A wrong password: an error, the old password stays.
    core.share_edit(4, share, port, "wrong", true);
    assert!(matches!(answer(&rx, 4), Event::Error { .. }));
    assert_eq!(pass(), "coyotl-test");

    // Folders missing at the new place: named, nothing saved.
    let dav = r#"{"protocol":"webdav","host":"172.29.0.12","port":8080,"share":"/Shows","user":"coyotl"}"#;
    core.share_edit(5, share, dav, "", true);
    let v = detail(answer(&rx, 5));
    assert_eq!(v["ok"], false);
    assert_eq!(v["saved"], false);
    assert_eq!(v["missing"].as_array().unwrap().len(), 1, "{v}");
    assert_eq!(shares(&core, &rx, 6)["shares"][0]["protocol"], "smb");

    // A test, then the new address saved: the same folder, the movie still watched.
    core.share_edit(7, share, port, "", false);
    let v = detail(answer(&rx, 7));
    assert_eq!(
        (v["ok"].as_bool(), v["saved"].as_bool()),
        (Some(true), Some(false)),
        "{v}"
    );
    core.share_edit(8, share, port, "", true);
    assert_eq!(detail(answer(&rx, 8))["saved"], true);
    let v = shares(&core, &rx, 9);
    assert_eq!(v["shares"][0]["port"], 445);
    assert_eq!(v["shares"][0]["folders"][0]["sourceId"], folder);
    let items = movies(10);
    assert_eq!(items[0].id, movie);
    assert!(items[0].watched);
    assert_eq!(pass(), "coyotl-test");

    // A second share of the same server without the port; changing the first back joins them.
    core.add_network_library(
        11,
        &plain.replace('}', r#","path":"/Shows","name":"Shows"}"#),
        "coyotl-test",
    );
    answer(&rx, 11);
    let v = shares(&core, &rx, 12);
    assert_eq!(v["shares"].as_array().unwrap().len(), 2, "{v}");
    let other = v["shares"]
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["id"] != share)
        .unwrap()["id"]
        .as_i64()
        .unwrap();
    core.share_edit(13, share, plain, "", true);
    let v = detail(answer(&rx, 13));
    assert_eq!(v["joins"]["id"], other, "{v}");
    let v = shares(&core, &rx, 14);
    let list = v["shares"].as_array().unwrap();
    assert_eq!(list.len(), 1, "{v}");
    assert_eq!(list[0]["id"], share);
    assert_eq!(list[0]["folders"].as_array().unwrap().len(), 2);
    assert_eq!(secrets::load_password(&format!("share:{other}")), "");

    // Movies holds music now: its movie goes, the folder is scanned as music.
    core.share_folder_content(15, folder, "music");
    let v = detail(answer(&rx, 15));
    let f = v["shares"][0]["folders"]
        .as_array()
        .unwrap()
        .iter()
        .find(|f| f["root"] == "/Movies")
        .unwrap()
        .clone();
    assert_eq!(f["content"], "music");
    assert_ne!(f["sourceId"], folder);
    scanned(f["sourceId"].as_i64().unwrap());
    assert!(movies(16).is_empty());
}

/// Issue #197 against the test servers: an FTPS share whose certificate is self-signed. Signing
/// in shows the certificate; trusted by its fingerprint, the share is added, scanned and plays
/// with seeking, also after the core is opened again. Edit share refuses a changed certificate
/// and shows it again when the trust is forgotten.
#[test]
fn ftps_share_with_a_trusted_certificate() {
    use huehuecoyotl_stream::{MpvStreamCbInfo, coyotl_stream_open};
    let _serial = serial();
    if std::env::var_os("COYOTL_TEST_SERVERS").is_none() {
        eprintln!("skipped: set COYOTL_TEST_SERVERS=1 with tests/servers running");
        return;
    }
    let d = tempfile::tempdir().unwrap();
    let data = d.path().join("data");
    let (core, rx) = open(&data);
    let detail = |e: Event| match e {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };
    let spec = serde_json::json!({
        "protocol": "ftp", "host": "172.29.0.12", "port": 2190, "user": "coyotl", "tls": true,
    });
    core.share_sign_in(1, &spec.to_string(), "coyotl-test");
    let v = detail(answer(&rx, 1));
    let cert = &v["certificate"];
    assert_eq!(cert["issue"], "unknownIssuer", "{v}");
    assert!(cert["subject"].as_str().unwrap().contains("CN=coyotl-test"));
    assert!(cert["notAfter"].as_i64().unwrap() > cert["notBefore"].as_i64().unwrap());
    let fp = cert["fingerprint"].as_str().unwrap().to_string();

    let mut trusted = spec.clone();
    trusted["cert_fingerprint"] = fp.clone().into();
    core.share_sign_in(2, &trusted.to_string(), "coyotl-test");
    let v = detail(answer(&rx, 2));
    assert_eq!(v["connected"], true, "{v}");
    core.share_create(
        3,
        &trusted.to_string(),
        "coyotl-test",
        r#"[{"path":"/Movies","content":"video"}]"#,
    );
    let v = detail(answer(&rx, 3));
    let share = &v["shares"][0];
    assert_eq!(share["certFingerprint"], fp.as_str());
    assert_eq!(share["tls"], true);
    assert_eq!(share["url"], "ftps://172.29.0.12:2190/");
    let id = share["id"].as_i64().unwrap();
    drop(core);

    // Opened again: the stored trust still holds; the movie is scanned and plays with seeking.
    let (core, rx) = open(&data);
    let reference = std::fs::read(
        std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../tests/servers/fixtures/Movies/Alien (1979)/Alien.1979.1080p.mkv"),
    )
    .unwrap();
    let end = Instant::now() + Duration::from_secs(60);
    let item = loop {
        core.browse_items(10, "movie", 0, "title", "", 0, 50);
        let page = loop {
            if let Ok(Event::Page {
                request_id: 10,
                items,
                ..
            }) = rx.recv_timeout(Duration::from_millis(200))
            {
                break items;
            }
            assert!(Instant::now() < end, "no page");
        };
        if let Some(i) = page.first() {
            break i.id;
        }
        assert!(Instant::now() < end, "not scanned");
        std::thread::sleep(Duration::from_millis(300));
    };
    core.open_item(11, item);
    let url = loop {
        match rx.recv_timeout(Duration::from_secs(30)).expect("ticket") {
            Event::Playback {
                request_id: 11,
                ticket,
            } => break ticket.url,
            Event::Error { request_id: 11, .. } => panic!("no playback"),
            _ => {}
        }
    };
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
    let (read, seek, close) = (
        info.read_fn.unwrap(),
        info.seek_fn.unwrap(),
        info.close_fn.unwrap(),
    );
    let mut buf = vec![0u8; 4096];
    for at in [2_000_000u64, 17, 3_000_000] {
        assert_eq!(unsafe { seek(info.cookie, at as i64) }, at as i64);
        let n = unsafe { read(info.cookie, buf.as_mut_ptr().cast(), 4096) } as usize;
        assert!(n > 0);
        assert!(
            buf[..n] == reference[at as usize..at as usize + n],
            "at {at}"
        );
    }
    unsafe { close(info.cookie) };

    // Edit share: a different trusted fingerprint is a changed certificate, refused.
    let mut other = trusted.clone();
    other["cert_fingerprint"] = "00:11:22".into();
    core.share_edit(12, id, &other.to_string(), "", false);
    let v = detail(answer(&rx, 12));
    assert_eq!(v["certificate"]["issue"], "changed", "{v}");
    assert_eq!(v["certificate"]["fingerprint"], fp.as_str());
    // Forgotten: shown again to trust.
    let mut forgotten = trusted.clone();
    forgotten["cert_fingerprint"] = Value::Null;
    core.share_edit(13, id, &forgotten.to_string(), "", false);
    let v = detail(answer(&rx, 13));
    assert_eq!(v["certificate"]["issue"], "unknownIssuer", "{v}");
    assert_eq!(v["saved"], false);
}

/// Issue #198: an FTPS share that logs in with a PKCS#12 client certificate and a WebDAV share
/// with an access token, through the core: what is refused and why, the passphrase and token
/// kept in the keystore (not in the settings), used again after the core is opened again, and
/// never in the diagnostics export.
#[test]
fn client_certificate_and_token_shares() {
    let _serial = serial();
    if std::env::var_os("COYOTL_TEST_SERVERS").is_none() {
        eprintln!("skipped: set COYOTL_TEST_SERVERS=1 with tests/servers running");
        return;
    }
    let certs =
        std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../tests/servers/certs");
    let path = |n: &str| certs.join(n).to_string_lossy().into_owned();
    let d = tempfile::tempdir().unwrap();
    let data = d.path().join("data");
    let (core, rx) = open(&data);
    let detail = |e: Event| match e {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };

    // The certificate file, described: its passphrase is needed, then it says who it is.
    let args = serde_json::json!({ "cert": path("client.p12") });
    core.library_call(1, "clientCertificate", &args.to_string());
    assert_eq!(detail(answer(&rx, 1))["refused"], "passphraseNeeded");
    let args = serde_json::json!({ "cert": path("client.p12"), "passphrase": "coyotl-cert" });
    core.library_call(2, "clientCertificate", &args.to_string());
    let v = detail(answer(&rx, 2));
    assert!(
        v["subject"].as_str().unwrap().contains("CN=coyotl-client"),
        "{v}"
    );
    assert!(v["notAfter"].as_i64().unwrap() > 1_700_000_000);

    // FTPS that requires a client certificate: first the server's own certificate to trust.
    let mut spec = serde_json::json!({
        "protocol": "ftp", "host": "172.29.0.12", "port": 2193, "user": "coyotl", "tls": true,
    });
    core.share_sign_in(3, &spec.to_string(), "coyotl-test");
    let fp = detail(answer(&rx, 3))["certificate"]["fingerprint"].clone();
    spec["cert_fingerprint"] = fp;
    core.share_sign_in(4, &spec.to_string(), "coyotl-test");
    assert_eq!(
        detail(answer(&rx, 4))["refused"],
        "clientCertificateMissing"
    );
    spec["client_cert"] = path("client.p12").into();
    core.share_sign_in(5, &spec.to_string(), "coyotl-test");
    assert_eq!(detail(answer(&rx, 5))["refused"], "passphraseNeeded");
    spec["client_passphrase"] = "nope".into();
    core.share_sign_in(6, &spec.to_string(), "coyotl-test");
    assert_eq!(detail(answer(&rx, 6))["refused"], "passphraseWrong");
    spec["client_passphrase"] = "coyotl-cert".into();
    core.share_sign_in(7, &spec.to_string(), "coyotl-test");
    assert_eq!(detail(answer(&rx, 7))["connected"], true);
    core.share_create(
        8,
        &spec.to_string(),
        "coyotl-test",
        r#"[{"path":"/Movies","content":"video"}]"#,
    );
    let v = detail(answer(&rx, 8));
    let ftps = v["shares"][0].clone();
    assert_eq!(ftps["clientCert"], path("client.p12").as_str(), "{v}");
    let ftps_id = ftps["id"].as_i64().unwrap();

    // WebDAV with an access token instead of a password.
    let dav = serde_json::json!({
        "protocol": "webdav", "host": "172.29.0.12", "port": 8082, "token": true,
    });
    core.share_sign_in(9, &dav.to_string(), "not-the-token");
    assert_eq!(detail(answer(&rx, 9))["refused"], "token");
    core.share_sign_in(10, &dav.to_string(), "coyotl-token");
    assert_eq!(detail(answer(&rx, 10))["connected"], true);
    core.share_create(
        11,
        &dav.to_string(),
        "coyotl-token",
        r#"[{"path":"/Shows","content":"video"}]"#,
    );
    let v = detail(answer(&rx, 11));
    let dav_share = v["shares"]
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["protocol"] == "webdav")
        .unwrap()
        .clone();
    assert_eq!(dav_share["token"], true);
    let dav_id = dav_share["id"].as_i64().unwrap();
    drop(core);

    // Opened again: nothing secret is in the settings; the keystore's passphrase and token work.
    let db = Connection::open(data.join("library.db")).unwrap();
    let configs: Vec<String> = db
        .prepare("SELECT config_json FROM share")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    for c in &configs {
        assert!(
            !c.contains("coyotl-cert") && !c.contains("coyotl-token"),
            "{c}"
        );
    }
    let (core, rx) = open(&data);
    let mut stored = spec.clone();
    stored.as_object_mut().unwrap().remove("client_passphrase");
    core.share_edit(12, ftps_id, &stored.to_string(), "", false);
    assert_eq!(detail(answer(&rx, 12))["ok"], true);
    core.share_edit(13, dav_id, &dav.to_string(), "", false);
    assert_eq!(detail(answer(&rx, 13))["ok"], true);
    let args = serde_json::json!({ "cert": path("client.p12"), "share": ftps_id });
    core.library_call(14, "clientCertificate", &args.to_string());
    assert!(detail(answer(&rx, 14))["subject"].is_string());

    // Edit share: a certificate the server does not know is refused, and says so.
    let mut stranger = stored.clone();
    stranger["client_cert"] = path("stranger.pem").into();
    stranger["client_key"] = path("stranger.key").into();
    core.share_edit(15, ftps_id, &stranger.to_string(), "", false);
    let v = detail(answer(&rx, 15));
    assert_eq!(v["refused"], "clientCertificate", "{v}");
    assert_eq!(v["saved"], false);

    // The diagnostics export names neither the token, the passphrase nor the files.
    let out = d.path().join("diagnostics.txt");
    core.export_diagnostics(&out, "test").unwrap();
    let text = std::fs::read_to_string(&out).unwrap();
    for secret in ["coyotl-token", "coyotl-cert", "client.p12"] {
        assert!(!text.contains(secret), "{secret} in the diagnostics");
    }
}

/// Issue #199: an S3 share through the core. A wrong secret key is an error that says so; the
/// right one signs in, the share keeps its bucket, region and addressing, and the secret key is
/// in neither the settings nor the diagnostics export.
#[test]
fn s3_share() {
    let _serial = serial();
    if std::env::var_os("COYOTL_TEST_SERVERS").is_none() {
        eprintln!("skipped: set COYOTL_TEST_SERVERS=1 with tests/servers running");
        return;
    }
    let d = tempfile::tempdir().unwrap();
    let data = d.path().join("data");
    let (core, rx) = open(&data);
    let detail = |e: Event| match e {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };
    let spec = serde_json::json!({
        "protocol": "s3", "host": "172.29.0.13", "port": 9000, "share": "media",
        "user": "coyotl", "region": " eu-test-1 ", "path_style": true,
    });
    core.share_sign_in(1, &spec.to_string(), "not-the-secret");
    match answer(&rx, 1) {
        Event::Error { message, .. } => assert!(message.contains("secret key"), "{message}"),
        e => panic!("{e:?}"),
    }
    let mut no_bucket = spec.clone();
    no_bucket["share"] = "".into();
    core.share_sign_in(2, &no_bucket.to_string(), "coyotl-secret");
    assert!(matches!(answer(&rx, 2), Event::Error { .. }));
    core.share_sign_in(3, &spec.to_string(), "coyotl-secret");
    let v = detail(answer(&rx, 3));
    assert_eq!(v["connected"], true, "{v}");
    assert_eq!(v["folders"], 2, "{v}");
    core.share_create(
        4,
        &spec.to_string(),
        "coyotl-secret",
        r#"[{"path":"/Movies","content":"video"}]"#,
    );
    let v = detail(answer(&rx, 4));
    let s3 = v["shares"][0].clone();
    assert_eq!(s3["protocol"], "s3", "{v}");
    assert_eq!(s3["region"], "eu-test-1");
    assert_eq!(s3["pathStyle"], true);
    assert_eq!(s3["url"], "s3://172.29.0.13:9000/media");
    drop(core);

    let db = Connection::open(data.join("library.db")).unwrap();
    let config: String = db
        .query_row("SELECT config_json FROM share", [], |r| r.get(0))
        .unwrap();
    assert!(!config.contains("coyotl-secret"), "{config}");
    let (core, _rx) = open(&data);
    let out = d.path().join("diagnostics.txt");
    core.export_diagnostics(&out, "test").unwrap();
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(!text.contains("coyotl-secret"));
}

/// Issue #200: SFTP with an OpenSSH user certificate through the core, against a server that
/// accepts nothing else: the certificate next to the key described and used, a chosen one kept
/// with the share, an expired one said clearly; and an RSA key.
#[test]
fn sftp_certificates_and_rsa() {
    let _serial = serial();
    if std::env::var_os("COYOTL_TEST_SERVERS").is_none() {
        eprintln!("skipped: set COYOTL_TEST_SERVERS=1 with tests/servers running");
        return;
    }
    let keys =
        std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../tests/servers/keys");
    let path = |n: &str| keys.join(n).to_string_lossy().into_owned();
    let d = tempfile::tempdir().unwrap();
    let (core, rx) = open(&d.path().join("data"));
    let detail = |e: Event| match e {
        Event::MusicDetail { json, .. } => serde_json::from_str::<Value>(&json).unwrap(),
        e => panic!("{e:?}"),
    };

    // Described: found next to the key, with its principals and validity.
    let args = serde_json::json!({ "key": path("id_ed25519") });
    core.library_call(1, "sshCertificate", &args.to_string());
    let v = detail(answer(&rx, 1));
    assert_eq!(v["principals"], serde_json::json!(["coyotl"]), "{v}");
    assert_eq!(v["keyId"], "coyotl-test");
    assert!(v["path"].as_str().unwrap().ends_with("id_ed25519-cert.pub"));
    assert!(v["problem"].is_null());
    let args = serde_json::json!({ "key": path("id_ed25519_pass") });
    core.library_call(2, "sshCertificate", &args.to_string());
    assert_eq!(detail(answer(&rx, 2))["none"], true);
    let args = serde_json::json!({ "key": path("id_ed25519_old") });
    core.library_call(3, "sshCertificate", &args.to_string());
    let v = detail(answer(&rx, 3));
    assert!(v["problem"].as_str().unwrap().contains("expired"), "{v}");

    // Signing in: an expired certificate is an error that says so; a valid one works.
    let spec = |key: &str, cert: Option<&str>| {
        serde_json::json!({
            "protocol": "sftp", "host": "172.29.0.12", "port": 2024, "share": "/media",
            "user": "coyotl", "key_file": path(key), "ssh_cert": cert.map(path),
        })
    };
    core.share_sign_in(4, &spec("id_ed25519_old", None).to_string(), "");
    match answer(&rx, 4) {
        Event::Error { message, .. } => assert!(message.contains("expired"), "{message}"),
        e => panic!("{e:?}"),
    }
    let chosen = spec("id_ed25519", Some("id_ed25519-cert.pub"));
    core.share_sign_in(5, &chosen.to_string(), "");
    let v = detail(answer(&rx, 5));
    assert_eq!(v["connected"], true, "{v}");
    core.share_create(
        6,
        &chosen.to_string(),
        "",
        r#"[{"path":"/Movies","content":"video"}]"#,
    );
    let v = detail(answer(&rx, 6));
    assert_eq!(
        v["shares"][0]["sshCert"],
        path("id_ed25519-cert.pub"),
        "{v}"
    );

    // An RSA key on a server that takes keys.
    let mut rsa = spec("id_rsa", None);
    rsa["port"] = 2025.into();
    core.share_sign_in(7, &rsa.to_string(), "");
    assert_eq!(detail(answer(&rx, 7))["connected"], true);
}
