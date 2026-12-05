//! Protocol conformance suite (SPEC 6, Testing): the same checks against every backend,
//! compared byte for byte with the fixture files, plus wrong credentials, missing paths,
//! unreachable hosts and connections dropped mid-stream.
//!
//! Needs the test servers: `tests/servers/up.sh`, then
//! `COYOTL_TEST_SERVERS=1 cargo test -p huehuecoyotl-vfs --test conformance`.
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use bytes::Bytes;
use huehuecoyotl_vfs::tls::{self, AuthRefusal};
use huehuecoyotl_vfs::{Expected, safe_write};
use huehuecoyotl_vfs::{Protocol, RemoteConfig, VPath, VfsError, remote};
use tokio::io::copy_bidirectional;
use tokio::net::{TcpListener, TcpStream};

#[path = "common/archive_share.rs"]
mod archive_share;

const MOVIE: &str = "/Movies/Alien (1979)/Alien.1979.1080p.mkv";

fn enabled() -> bool {
    std::env::var_os("COYOTL_TEST_SERVERS").is_some()
}

fn fixtures() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../tests/servers/fixtures")
}

fn cfg(protocol: Protocol) -> RemoteConfig {
    let (host, port, share) = match protocol {
        Protocol::Smb => ("172.29.0.10", None, "media"),
        Protocol::Nfs => ("172.29.0.11", None, "media"),
        Protocol::Webdav => ("172.29.0.12", Some(8080), ""),
        Protocol::Ftp => ("172.29.0.12", None, ""),
        Protocol::Sftp => ("172.29.0.12", Some(2022), ""),
        Protocol::S3 => ("172.29.0.13", Some(9000), "media"),
    };
    RemoteConfig {
        protocol,
        host: host.into(),
        port,
        share: share.into(),
        user: if protocol == Protocol::Nfs {
            String::new()
        } else {
            "coyotl".into()
        },
        password: if protocol == Protocol::S3 {
            "coyotl-secret".into()
        } else {
            "coyotl-test".into()
        },
        tls: false,
        host_key: None,
        key_file: None,
        ssh_cert: None,
        client_cert: None,
        client_key: None,
        client_passphrase: String::new(),
        token: false,
        region: None,
        path_style: protocol == Protocol::S3,
        implicit_tls: false,
        cert_fingerprint: None,
        ca_file: None,
    }
}

async fn check(protocol: Protocol) {
    check_cfg(cfg(protocol), protocol.as_str()).await;
}

async fn check_cfg(config: RemoteConfig, name: &str) {
    let protocol = config.protocol;
    let reference = std::fs::read(fixtures().join(MOVIE.trim_start_matches('/')))
        .expect("fixtures: run tests/servers/up.sh");
    let src = remote::connect(config.clone())
        .await
        .unwrap_or_else(|e| panic!("{name}: connect: {e}"));

    // Listing
    let root = src.list(&VPath::new("/")).await.unwrap();
    let mut names: Vec<_> = root.iter().map(|e| (e.name.as_str(), e.is_dir)).collect();
    names.sort();
    assert_eq!(
        names,
        [("Movies", true), ("Shows", true), ("notes.txt", false)],
        "{name}: root listing"
    );
    let dir = src.list(&VPath::new("/Movies/Alien (1979)")).await.unwrap();
    let movie = dir
        .iter()
        .find(|e| e.name == "Alien.1979.1080p.mkv")
        .unwrap_or_else(|| panic!("{name}: movie missing in {dir:?}"));
    assert_eq!(
        movie.size,
        reference.len() as u64,
        "{name}: size in listing"
    );
    assert_eq!(movie.path.as_str(), MOVIE);
    assert!(movie.mtime > 1_600_000_000, "{name}: mtime {}", movie.mtime);

    // Stat
    let st = src.stat(&VPath::new(MOVIE)).await.unwrap();
    assert_eq!(
        (st.size, st.is_dir),
        (reference.len() as u64, false),
        "{name}: stat"
    );

    // Ranged reads: start, middle, across the end, past the end
    for (off, len) in [
        (0u64, 4096u32),
        (1_000_003, 65_536),
        (reference.len() as u64 - 100, 4096),
    ] {
        let b = src.read_at(&VPath::new(MOVIE), off, len).await.unwrap();
        let end = (off as usize + len as usize).min(reference.len());
        assert!(
            b[..] == reference[off as usize..end],
            "{name}: read {off}+{len}"
        );
    }
    let past = src
        .read_at(&VPath::new(MOVIE), reference.len() as u64 + 10, 100)
        .await
        .unwrap();
    assert!(past.is_empty(), "{name}: read past EOF");

    // Sequential read of the whole file in player-sized pieces
    let mut got = Vec::new();
    let mut off = 0u64;
    loop {
        let b = src
            .read_at(&VPath::new(MOVIE), off, 256 * 1024)
            .await
            .unwrap();
        if b.is_empty() {
            break;
        }
        off += b.len() as u64;
        got.extend_from_slice(&b);
    }
    assert!(got == reference, "{name}: sequential read differs");

    // Errors are typed
    let missing = src.list(&VPath::new("/Nope")).await.unwrap_err();
    assert!(
        matches!(missing, VfsError::NotFound(_)),
        "{name}: missing folder gave {missing:?}"
    );
    // A share that logs in with its client certificate alone has no password to get wrong.
    if protocol != Protocol::Nfs && (!config.user.is_empty() || config.token) {
        let mut bad = config.clone();
        bad.password = "wrong".into();
        let e = remote::connect(bad)
            .await
            .err()
            .expect("wrong password accepted");
        assert!(
            matches!(e, VfsError::Auth(_)),
            "{name}: wrong password gave {e:?}"
        );
    }
}

/// Issue #151: the writable share of each protocol.
fn writable(protocol: Protocol) -> RemoteConfig {
    let mut c = cfg(protocol);
    match protocol {
        Protocol::Smb => c.share = "write".into(),
        Protocol::Nfs => c.share = "write".into(),
        Protocol::Webdav => c.port = Some(8081),
        Protocol::Ftp => c.port = Some(2121),
        Protocol::Sftp => c.port = Some(2023),
        Protocol::S3 => {
            c.port = Some(9001);
            c.share = "write".into();
        }
    }
    c
}

async fn chunks(parts: Vec<huehuecoyotl_vfs::Result<Bytes>>) -> huehuecoyotl_vfs::Chunks {
    let (tx, rx) = tokio::sync::mpsc::channel(parts.len().max(1));
    for p in parts {
        tx.send(p).await.unwrap();
    }
    rx
}

async fn read_all(src: &dyn huehuecoyotl_vfs::Source, p: &VPath) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let b = src.read_at(p, out.len() as u64, 1 << 20).await.unwrap();
        if b.is_empty() {
            return out;
        }
        out.extend_from_slice(&b);
    }
}

async fn check_writes(protocol: Protocol) {
    let mut read_only = cfg(protocol);
    if protocol == Protocol::S3 {
        // A key without write rights (nginx in front of the read-only S3 server).
        read_only.host = "172.29.0.12".into();
        read_only.port = Some(9002);
    }
    check_writes_cfg(writable(protocol), read_only, protocol.as_str()).await;
}

/// `read_only`: the same server's read-only share.
async fn check_writes_cfg(config: RemoteConfig, read_only: RemoteConfig, name: &str) {
    let protocol = config.protocol;
    let src = remote::connect(config)
        .await
        .unwrap_or_else(|e| panic!("{name}: connect: {e}"));
    let dir = VPath::new(format!("/t-{name}-{}", std::process::id()));
    src.create_dir(&dir)
        .await
        .unwrap_or_else(|e| panic!("{name}: create folder: {e}"));
    let sub = dir.join("Sub Folder");
    src.create_dir(&sub).await.unwrap();
    let file = sub.join("Tëst file (1).bin");

    // A new file, larger than one protocol block.
    let body: Vec<u8> = (0..3_000_000u32).map(|i| (i % 251) as u8).collect();
    let parts = body
        .chunks(700_000)
        .map(|c| Ok(Bytes::copy_from_slice(c)))
        .collect();
    let n = safe_write(&*src, &file, chunks(parts).await, None)
        .await
        .unwrap_or_else(|e| panic!("{name}: write: {e}"));
    assert_eq!(n, body.len() as u64, "{name}: bytes written");
    assert!(read_all(&*src, &file).await == body, "{name}: content");
    let st = src.stat(&file).await.unwrap();
    let x = Expected {
        size: st.size,
        mtime: st.mtime,
    };

    // An interrupted write leaves the old file and no temporary one.
    let broken = chunks(vec![
        Ok(Bytes::from_static(b"half of it")),
        Err(VfsError::Unreachable("cut".into())),
    ])
    .await;
    assert!(
        safe_write(&*src, &file, broken, Some(x)).await.is_err(),
        "{name}"
    );
    assert!(
        read_all(&*src, &file).await == body,
        "{name}: old file kept"
    );
    assert_eq!(
        src.list(&sub).await.unwrap().len(),
        1,
        "{name}: no leftovers"
    );
    let raw = hidden_entries(protocol, &sub).await;
    assert_eq!(raw, 0, "{name}: no temporary file left");

    // A file changed on the server is not overwritten.
    let stale = Expected {
        size: x.size + 1,
        ..x
    };
    let e = safe_write(
        &*src,
        &file,
        chunks(vec![Ok(Bytes::from_static(b"x"))]).await,
        Some(stale),
    )
    .await
    .unwrap_err();
    assert!(matches!(e, VfsError::Changed(_)), "{name}: gave {e:?}");

    // Replacing, renaming, removing.
    let new = safe_write(
        &*src,
        &file,
        chunks(vec![Ok(Bytes::from_static(b"new"))]).await,
        Some(x),
    )
    .await
    .unwrap_or_else(|e| panic!("{name}: replace: {e}"));
    assert_eq!(new, 3);
    assert_eq!(read_all(&*src, &file).await, b"new", "{name}: replaced");
    let moved = dir.join("moved.bin");
    src.rename(&file, &moved)
        .await
        .unwrap_or_else(|e| panic!("{name}: rename: {e}"));
    assert!(
        matches!(src.stat(&file).await, Err(VfsError::NotFound(_))),
        "{name}"
    );
    assert_eq!(read_all(&*src, &moved).await, b"new", "{name}: moved");
    huehuecoyotl_vfs::write::check_writable(&*src, &dir)
        .await
        .unwrap_or_else(|e| panic!("{name}: check: {e}"));
    src.remove(&moved)
        .await
        .unwrap_or_else(|e| panic!("{name}: remove: {e}"));
    src.remove_dir(&sub)
        .await
        .unwrap_or_else(|e| panic!("{name}: rmdir: {e}"));
    src.remove_dir(&dir)
        .await
        .unwrap_or_else(|e| panic!("{name}: rmdir: {e}"));

    // The read-only share says so, and nothing is written.
    let ro = remote::connect(read_only).await.unwrap();
    let e = huehuecoyotl_vfs::write::check_writable(&*ro, &VPath::new("/"))
        .await
        .unwrap_err();
    assert!(
        matches!(e, VfsError::ReadOnly(_)),
        "{name}: read-only share gave {e:?}"
    );
    let e = ro.create_dir(&VPath::new("/nope")).await.unwrap_err();
    assert!(
        matches!(e, VfsError::ReadOnly(_)),
        "{name}: read-only folder gave {e:?}"
    );
}

/// Hidden files in the writable folder on disk (listings skip them). Not the marker that keeps
/// an empty S3 folder on rclone (`.keep`).
async fn hidden_entries(protocol: Protocol, dir: &VPath) -> usize {
    // The NFS server keeps its writable export in a volume of its own (one file system cannot
    // be exported read-only and writable at once).
    if protocol == Protocol::Nfs {
        return 0;
    }
    let local = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/servers/writable")
        .join(dir.as_str().trim_start_matches('/'));
    std::fs::read_dir(local)
        .unwrap()
        .filter(|e| {
            let name = e.as_ref().unwrap().file_name();
            let name = name.to_string_lossy();
            name.starts_with('.') && !(protocol == Protocol::S3 && name == ".keep")
        })
        .count()
}

macro_rules! write_tests {
    ($($test:ident: $p:expr,)*) => {$(
        #[tokio::test(flavor = "multi_thread")]
        async fn $test() {
            if enabled() {
                check_writes($p).await;
            }
        }
    )*};
}
write_tests! {
    smb_writes: Protocol::Smb,
    nfs_writes: Protocol::Nfs,
    webdav_writes: Protocol::Webdav,
    ftp_writes: Protocol::Ftp,
}

#[tokio::test(flavor = "multi_thread")]
async fn smb_conformance() {
    if enabled() {
        check(Protocol::Smb).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn nfs_conformance() {
    if enabled() {
        check(Protocol::Nfs).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn webdav_conformance() {
    if enabled() {
        check(Protocol::Webdav).await;
    }
}

// ---- S3 (issue #199) -----------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread")]
async fn s3_conformance() {
    if enabled() {
        check(Protocol::S3).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn s3_writes() {
    if enabled() {
        check_writes(Protocol::S3).await;
    }
}

/// A base folder (a prefix in the bucket), a missing bucket, and a wrong secret said clearly.
#[tokio::test(flavor = "multi_thread")]
async fn s3_prefix_bucket_and_secret() {
    if !enabled() {
        return;
    }
    let mut c = cfg(Protocol::S3);
    c.share = "media/Movies".into();
    let src = remote::connect(c)
        .await
        .expect("a prefix as the base folder");
    let names: Vec<String> = src
        .list(&VPath::new("/"))
        .await
        .unwrap()
        .into_iter()
        .map(|e| e.name)
        .collect();
    assert_eq!(names, vec!["Alien (1979)".to_string()]);
    let st = src.stat(&VPath::new("/Alien (1979)")).await.unwrap();
    assert!(st.is_dir);

    let mut c = cfg(Protocol::S3);
    c.share = "nope".into();
    let e = remote::connect(c).await.err().expect("a missing bucket");
    assert!(
        matches!(&e, VfsError::NotFound(m) if m.contains("bucket nope")),
        "{e:?}"
    );

    let mut c = cfg(Protocol::S3);
    c.password = "wrong".into();
    let e = remote::connect(c).await.err().expect("a wrong secret");
    assert!(
        matches!(&e, VfsError::Auth(m) if m.contains("secret key does not match")),
        "{e:?}"
    );
    assert!(
        !e.to_string().contains("wrong"),
        "the secret is never in the message"
    );
}

/// Above the part size a write is a multipart upload; a rename copies it.
#[tokio::test(flavor = "multi_thread")]
async fn s3_multipart_upload() {
    if !enabled() {
        return;
    }
    let src = remote::connect(writable(Protocol::S3)).await.unwrap();
    let dir = VPath::new(format!("/t-s3-multipart-{}", std::process::id()));
    src.create_dir(&dir).await.unwrap();
    let file = dir.join("big.bin");
    let size = huehuecoyotl_vfs::s3::PART_SIZE + 1_234_567;
    let body: Vec<u8> = (0..size as u32).map(|i| (i % 253) as u8).collect();
    let parts = body
        .chunks(4 << 20)
        .map(|c| Ok(Bytes::copy_from_slice(c)))
        .collect();
    let n = safe_write(&*src, &file, chunks(parts).await, None)
        .await
        .unwrap_or_else(|e| panic!("multipart: {e}"));
    assert_eq!(n, size as u64);
    assert_eq!(src.stat(&file).await.unwrap().size, size as u64);
    for at in [
        0u64,
        huehuecoyotl_vfs::s3::PART_SIZE as u64 - 10,
        size as u64 - 100,
    ] {
        let b = src.read_at(&file, at, 4096).await.unwrap();
        assert!(b[..] == body[at as usize..at as usize + b.len()], "at {at}");
    }
    src.remove(&file).await.unwrap();
    src.remove_dir(&dir).await.unwrap();
    assert!(matches!(src.stat(&dir).await, Err(VfsError::NotFound(_))));
}

#[tokio::test(flavor = "multi_thread")]
async fn s3_https_trust() {
    if enabled() {
        let mut c = cfg(Protocol::S3);
        c.tls = true;
        c.port = Some(9443);
        trusted_after_refusal(c, "s3 https").await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn ftp_conformance() {
    if enabled() {
        check(Protocol::Ftp).await;
    }
}

// ---- FTPS and WebDAV over HTTPS (issue #197) ----------------------------------------------------

fn certs() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../tests/servers/certs")
}

/// The SHA-256 fingerprint of a PEM certificate made by up.sh.
fn pem_fingerprint(name: &str) -> String {
    let pem = std::fs::read_to_string(certs().join(name)).expect("certs: run tests/servers/up.sh");
    let b64: String = pem.lines().filter(|l| !l.starts_with("-----")).collect();
    let der = base64_decode(&b64);
    huehuecoyotl_vfs::tls::fingerprint(&der)
}

fn base64_decode(s: &str) -> Vec<u8> {
    let val = |c: u8| match c {
        b'A'..=b'Z' => c - b'A',
        b'a'..=b'z' => c - b'a' + 26,
        b'0'..=b'9' => c - b'0' + 52,
        b'+' => 62,
        _ => 63,
    };
    let bytes: Vec<u8> = s.bytes().filter(|&c| c != b'=').map(val).collect();
    let mut out = Vec::new();
    for c in bytes.chunks(4) {
        let n = c.iter().fold(0u32, |n, &v| (n << 6) | v as u32) << (6 * (4 - c.len()));
        out.extend_from_slice(&n.to_be_bytes()[1..c.len()]);
    }
    out
}

fn ftps(port: u16, implicit: bool) -> RemoteConfig {
    let mut c = cfg(Protocol::Ftp);
    c.tls = true;
    c.implicit_tls = implicit;
    c.port = Some(port);
    c
}

/// A self-signed certificate is refused and described; trusted by its fingerprint, the share
/// passes the whole suite, also after the setting is stored and read again (a restart).
async fn trusted_after_refusal(c: RemoteConfig, name: &str) {
    let e = remote::connect(c.clone())
        .await
        .err()
        .unwrap_or_else(|| panic!("{name}: self-signed certificate accepted"));
    assert!(matches!(e, VfsError::Auth(_)), "{name}: gave {e:?}");
    let p = huehuecoyotl_vfs::tls::take_refused(&c.host, c.port())
        .unwrap_or_else(|| panic!("{name}: no certificate to show"));
    assert_eq!(
        p.issue,
        huehuecoyotl_vfs::tls::CertIssue::UnknownIssuer,
        "{name}: {}",
        p.detail
    );
    assert_eq!(p.fingerprint, pem_fingerprint("self.pem"), "{name}");
    assert!(
        p.subject.contains("CN=coyotl-test"),
        "{name}: {}",
        p.subject
    );
    assert!(
        p.not_after > p.not_before && p.not_before > 1_700_000_000,
        "{name}"
    );
    let mut trusted = c;
    trusted.cert_fingerprint = Some(p.fingerprint.clone());
    let stored = serde_json::to_string(&trusted).unwrap();
    let mut again: RemoteConfig = serde_json::from_str(&stored).unwrap();
    again.password = trusted.password.clone();
    assert_eq!(again.cert_fingerprint, trusted.cert_fingerprint);
    check_cfg(again, name).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn ftps_explicit_conformance() {
    if enabled() {
        trusted_after_refusal(ftps(2190, false), "ftps explicit").await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn ftps_implicit_conformance() {
    if enabled() {
        // The standard port of implicit FTPS.
        let mut c = ftps(990, true);
        c.port = None;
        assert_eq!(c.port(), 990);
        trusted_after_refusal(c, "ftps implicit").await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn webdav_https_trust() {
    if enabled() {
        let mut c = cfg(Protocol::Webdav);
        c.tls = true;
        c.port = Some(8443);
        trusted_after_refusal(c, "webdav https").await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn ftps_writes() {
    if enabled() {
        let fp = Some(pem_fingerprint("self.pem"));
        let mut c = ftps(2192, false);
        c.cert_fingerprint = fp.clone();
        let mut ro = ftps(2190, false);
        ro.cert_fingerprint = fp;
        check_writes_cfg(c, ro, "ftps").await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn ftps_changed_certificate_is_refused() {
    if enabled() {
        let mut c = ftps(2190, false);
        c.cert_fingerprint = Some(pem_fingerprint("other.pem"));
        let e = remote::connect(c.clone())
            .await
            .err()
            .expect("changed certificate accepted");
        assert!(
            matches!(&e, VfsError::Auth(m) if m.contains("changed")),
            "{e:?}"
        );
        let p = huehuecoyotl_vfs::tls::take_refused(&c.host, c.port()).expect("described");
        assert_eq!(p.issue, huehuecoyotl_vfs::tls::CertIssue::Changed);
        assert_eq!(p.fingerprint, pem_fingerprint("self.pem"));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn ftps_private_ca() {
    if enabled() {
        let mut c = ftps(2191, false);
        assert!(
            remote::connect(c.clone()).await.is_err(),
            "unknown CA accepted"
        );
        c.ca_file = Some(certs().join("ca.pem").to_string_lossy().into_owned());
        let src = remote::connect(c)
            .await
            .expect("CA file makes the server trusted");
        assert!(!src.list(&VPath::new("/")).await.unwrap().is_empty());
    }
}

// ---- client certificates and access tokens (issue #198) ----------------------------------------

fn cert_path(name: &str) -> Option<String> {
    Some(certs().join(name).to_string_lossy().into_owned())
}

/// A share with a client certificate (and its key file and passphrase, if any).
fn with_cert(mut c: RemoteConfig, cert: &str, key: Option<&str>, pass: &str) -> RemoteConfig {
    c.client_cert = cert_path(cert);
    c.client_key = key.and_then(cert_path);
    c.client_passphrase = pass.into();
    c
}

/// Connecting fails at login, for this reason.
async fn refused(c: RemoteConfig, why: AuthRefusal, name: &str) {
    tls::forget_refused(&c.host, c.port());
    let e = remote::connect(c.clone())
        .await
        .err()
        .unwrap_or_else(|| panic!("{name}: connected"));
    assert!(matches!(e, VfsError::Auth(_)), "{name}: gave {e:?}");
    let got = tls::take_auth_refusal(&c.host, c.port()).map(|(w, _)| w);
    assert_eq!(got, Some(why), "{name}: {e}");
}

/// Explicit FTPS that requires a client certificate signed by the client test CA.
fn ftps_mtls() -> RemoteConfig {
    let mut c = ftps(2193, false);
    c.cert_fingerprint = Some(pem_fingerprint("self.pem"));
    c
}

/// rclone's WebDAV over HTTPS that requires a client certificate, with no password.
fn webdav_mtls() -> RemoteConfig {
    let mut c = cfg(Protocol::Webdav);
    c.tls = true;
    c.port = Some(8444);
    c.user = String::new();
    c.password = String::new();
    c.cert_fingerprint = Some(pem_fingerprint("self.pem"));
    c
}

#[tokio::test(flavor = "multi_thread")]
async fn ftps_client_certificate() {
    if !enabled() {
        return;
    }
    let c = ftps_mtls();
    check_cfg(
        with_cert(c.clone(), "client.pem", Some("client.key"), ""),
        "ftps, client certificate",
    )
    .await;
    let p12 = with_cert(c.clone(), "client.p12", None, "coyotl-cert");
    let src = remote::connect(p12).await.expect("PKCS#12 certificate");
    assert!(!src.list(&VPath::new("/")).await.unwrap().is_empty());
    refused(
        c.clone(),
        AuthRefusal::ClientCertificateMissing,
        "ftps, no certificate",
    )
    .await;
    refused(
        with_cert(c.clone(), "stranger.pem", Some("stranger.key"), ""),
        AuthRefusal::ClientCertificate,
        "ftps, a certificate the server does not know",
    )
    .await;
    refused(
        with_cert(c.clone(), "client.p12", None, ""),
        AuthRefusal::PassphraseNeeded,
        "ftps, PKCS#12 without its passphrase",
    )
    .await;
    refused(
        with_cert(c, "client.p12", None, "nope"),
        AuthRefusal::PassphraseWrong,
        "ftps, PKCS#12 with a wrong passphrase",
    )
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn webdav_client_certificate() {
    if !enabled() {
        return;
    }
    let c = webdav_mtls();
    check_cfg(
        with_cert(
            c.clone(),
            "client.pem",
            Some("client-enc.key"),
            "coyotl-cert",
        ),
        "webdav, client certificate with an encrypted key",
    )
    .await;
    for (cert, pass) in [
        ("client-both.pem", ""),
        ("client-legacy.p12", "coyotl-cert"),
    ] {
        let src = remote::connect(with_cert(c.clone(), cert, None, pass))
            .await
            .unwrap_or_else(|e| panic!("{cert}: {e}"));
        assert!(!src.list(&VPath::new("/")).await.unwrap().is_empty());
    }
    refused(
        c.clone(),
        AuthRefusal::ClientCertificateMissing,
        "webdav, no certificate",
    )
    .await;
    refused(
        with_cert(c.clone(), "stranger.pem", Some("stranger.key"), ""),
        AuthRefusal::ClientCertificate,
        "webdav, a certificate the server does not know",
    )
    .await;
    refused(
        with_cert(c.clone(), "client.pem", Some("client-enc.key"), ""),
        AuthRefusal::PassphraseNeeded,
        "webdav, encrypted key without its passphrase",
    )
    .await;
    refused(
        with_cert(c, "client.pem", Some("client-enc.key"), "nope"),
        AuthRefusal::PassphraseWrong,
        "webdav, encrypted key with a wrong passphrase",
    )
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn webdav_access_token() {
    if !enabled() {
        return;
    }
    let mut c = cfg(Protocol::Webdav);
    c.port = Some(8082);
    c.user = String::new();
    c.token = true;
    c.password = "coyotl-token".into();
    // Stored and read again: the token flag stays, the token itself is never in the settings.
    let stored = serde_json::to_string(&c).unwrap();
    assert!(!stored.contains("coyotl-token"), "{stored}");
    let mut again: RemoteConfig = serde_json::from_str(&stored).unwrap();
    assert!(again.token);
    again.password = c.password.clone();
    check_cfg(again, "webdav, access token").await;
    c.password = "wrong".into();
    refused(c, AuthRefusal::Token, "webdav, wrong token").await;
}

#[test]
fn client_certificates_described() {
    if !certs().join("client.pem").exists() {
        return; // made by tests/servers/up.sh
    }
    let path = |n: &str| certs().join(n).to_string_lossy().into_owned();
    let info = tls::describe_client_cert(&path("client.p12"), None, "coyotl-cert").unwrap();
    assert!(
        info.subject.contains("CN=coyotl-client"),
        "{}",
        info.subject
    );
    assert!(
        info.issuer.contains("CN=Coyotl Client CA"),
        "{}",
        info.issuer
    );
    assert!(info.not_after > info.not_before && info.not_before > 1_700_000_000);
    let pem = tls::describe_client_cert(&path("client-both.pem"), None, "").unwrap();
    assert_eq!(pem.fingerprint, info.fingerprint);
    let (why, detail) =
        tls::describe_client_cert(&path("stranger.pem"), Some(&path("client.key")), "")
            .unwrap_err();
    assert_eq!(why, AuthRefusal::CertificateFile);
    assert!(detail.contains("does not belong"), "{detail}");
    let (why, _) = tls::describe_client_cert(&path("client.pem"), None, "").unwrap_err();
    assert_eq!(
        why,
        AuthRefusal::CertificateFile,
        "a certificate without its key"
    );
    let (why, _) = tls::describe_client_cert(&path("nope.pem"), None, "").unwrap_err();
    assert_eq!(why, AuthRefusal::CertificateFile);
}

#[tokio::test(flavor = "multi_thread")]
async fn unreachable_host_is_typed() {
    let mut c = cfg(Protocol::Webdav);
    c.host = "127.0.0.1".into();
    c.port = Some(9); // discard port: nothing listens
    let e = remote::connect(c)
        .await
        .err()
        .expect("connected to nothing");
    assert!(matches!(e, VfsError::Unreachable(_)), "{e:?}");
}

/// A TCP proxy whose connections can all be cut at once (a NAS rebooting, Wi-Fi dropping).
struct Proxy {
    port: u16,
    cut: Arc<AtomicBool>,
}

async fn proxy(target: &'static str) -> Proxy {
    let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = l.local_addr().unwrap().port();
    let cut = Arc::new(AtomicBool::new(false));
    let generation = Arc::new(std::sync::atomic::AtomicU64::new(0));
    let (c2, g2) = (cut.clone(), generation.clone());
    tokio::spawn(async move {
        loop {
            let Ok((mut inbound, _)) = l.accept().await else {
                return;
            };
            let (cut, gen_now) = (c2.clone(), g2.load(Ordering::SeqCst));
            let g = g2.clone();
            tokio::spawn(async move {
                let Ok(mut out) = TcpStream::connect(target).await else {
                    return;
                };
                tokio::select! {
                    _ = copy_bidirectional(&mut inbound, &mut out) => {}
                    _ = async {
                        while !cut.load(Ordering::SeqCst) || g.load(Ordering::SeqCst) != gen_now {
                            if g.load(Ordering::SeqCst) != gen_now { return; }
                            tokio::time::sleep(Duration::from_millis(20)).await;
                        }
                    } => {}
                }
            });
        }
    });
    // Cutting bumps the generation: existing connections die, new ones are accepted again.
    let (c3, g3) = (cut.clone(), generation.clone());
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(Duration::from_millis(10)).await;
            if c3.swap(false, Ordering::SeqCst) {
                g3.fetch_add(1, Ordering::SeqCst);
            }
        }
    });
    Proxy { port, cut }
}

async fn survives_dropped_connection(protocol: Protocol, target: &'static str) {
    let reference = std::fs::read(fixtures().join(MOVIE.trim_start_matches('/'))).unwrap();
    let p = proxy(target).await;
    let mut c = cfg(protocol);
    c.host = "127.0.0.1".into();
    c.port = Some(p.port);
    let src = remote::connect(c).await.unwrap();
    let a = src.read_at(&VPath::new(MOVIE), 0, 100_000).await.unwrap();
    assert!(a[..] == reference[..100_000]);
    p.cut.store(true, Ordering::SeqCst);
    tokio::time::sleep(Duration::from_millis(100)).await;
    // The backend reconnects once by itself.
    let b = src
        .read_at(&VPath::new(MOVIE), 100_000, 100_000)
        .await
        .unwrap_or_else(|e| panic!("{}: after drop: {e}", protocol.as_str()));
    assert!(
        b[..] == reference[100_000..200_000],
        "{}: data after reconnect",
        protocol.as_str()
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn smb_survives_dropped_connection() {
    if enabled() {
        survives_dropped_connection(Protocol::Smb, "172.29.0.10:445").await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn webdav_survives_dropped_connection() {
    if enabled() {
        survives_dropped_connection(Protocol::Webdav, "172.29.0.12:8080").await;
    }
}

// Issue #121: the shares an SMB server offers, without printers and hidden shares.
#[tokio::test]
async fn smb_lists_its_shares() {
    if !enabled() {
        return;
    }
    let mut c = cfg(Protocol::Smb);
    c.share = String::new();
    let shares = huehuecoyotl_vfs::smb_shares(&c).await.unwrap();
    assert_eq!(shares, ["media", "write", "write-ro"], "{shares:?}");
    c.password = "wrong".into();
    assert!(huehuecoyotl_vfs::smb_shares(&c).await.is_err());
}

/// Issue #194: a split, encrypted RAR set on each share, read without unpacking.
async fn check_archive(protocol: Protocol) {
    let src = remote::connect(writable(protocol))
        .await
        .unwrap_or_else(|e| panic!("{}: connect: {e}", protocol.as_str()));
    archive_share::check(src, protocol.as_str()).await;
}

#[tokio::test]
async fn smb_archive() {
    if enabled() {
        check_archive(Protocol::Smb).await;
    }
}

#[tokio::test]
async fn nfs_archive() {
    if enabled() {
        check_archive(Protocol::Nfs).await;
    }
}

#[tokio::test]
async fn webdav_archive() {
    if enabled() {
        check_archive(Protocol::Webdav).await;
    }
}

#[tokio::test]
async fn ftp_archive() {
    if enabled() {
        check_archive(Protocol::Ftp).await;
    }
}

#[tokio::test]
async fn s3_archive() {
    if enabled() {
        check_archive(Protocol::S3).await;
    }
}
