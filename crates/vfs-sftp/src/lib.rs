//! SFTP for Huehuecoyotl (separate crate, see crates/vfs/Cargo.toml). Pure Rust: `russh` + `russh-sftp`, pure Rust on the ring backend (SPEC 6 names these as
//! the fallback when OpenDAL's SFTP does not fit; OpenDAL's needs the system `ssh` binary).
//!
//! Host keys: trust on first use. The first fingerprint is reported through
//! [`RemoteSource::host_key`] and stored with the source; a different key later is refused.
//!
//! Login with a password, or with a private key file (`RemoteConfig::key_file`, OpenSSH format:
//! Ed25519, ECDSA and RSA) whose passphrase is the `password`. RSA signs with `rsa-sha2-512` or
//! `rsa-sha2-256`, never `ssh-rsa` (SHA-1). Issue #200: an OpenSSH user certificate for the key
//! (`RemoteConfig::ssh_cert`, else `<key_file>-cert.pub` when there is one) is tried first, then
//! the key alone, as OpenSSH does.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex as StdMutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use bytes::Bytes;
use russh::client;
use russh::keys::{Certificate, HashAlg, PrivateKey, PrivateKeyWithHashAlg};
use russh_sftp::client::SftpSession;
use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};
use tokio::sync::Mutex;

use huehuecoyotl_vfs::remote::{RemoteConfig, RemoteSource, err, join, retryable, write_err};
use huehuecoyotl_vfs::{Caps, Chunks, Entry, Result, Source, VPath, VfsError};

struct Handler {
    expected: Option<String>,
    seen: Arc<StdMutex<Option<String>>>,
}

impl client::Handler for Handler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        key: &russh::keys::PublicKeyOrCertificate,
    ) -> std::result::Result<bool, Self::Error> {
        let fp = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        let ok = self.expected.as_ref().is_none_or(|e| *e == fp);
        *self.seen.lock().unwrap() = Some(fp);
        Ok(ok)
    }
}

struct Conn {
    _session: client::Handle<Handler>,
    sftp: SftpSession,
}

/// A file the user named; `~/` is the home folder.
fn expand(file: &str) -> PathBuf {
    match file.strip_prefix("~/") {
        Some(rest) => std::env::home_dir()
            .map(|h| h.join(rest))
            .unwrap_or_else(|| file.into()),
        None => file.into(),
    }
}

/// Read a private key file. Errors name the problem, never the passphrase.
fn load_key(file: &str, passphrase: &str) -> Result<PrivateKey> {
    let path = expand(file);
    let pass = (!passphrase.is_empty()).then_some(passphrase);
    russh::keys::load_secret_key(&path, pass).map_err(|e| match e {
        russh::keys::Error::KeyIsEncrypted => {
            VfsError::Auth("the key file needs its passphrase".into())
        }
        russh::keys::Error::IO(e) => {
            VfsError::NotFound(format!("the key file cannot be read: {e}"))
        }
        russh::keys::Error::UnsupportedKeyType { .. } => VfsError::Unsupported(
            "this key type is not supported; use an Ed25519, ECDSA or RSA key".into(),
        ),
        _ => VfsError::Auth("the key file could not be opened (wrong passphrase?)".into()),
    })
}

/// Issue #200: the certificate to log in with: the one chosen, else the one next to the key
/// (`id_ed25519-cert.pub`) when it exists.
pub fn cert_path(key_file: Option<&str>, chosen: Option<&str>) -> Option<PathBuf> {
    if let Some(c) = chosen.map(str::trim).filter(|c| !c.is_empty()) {
        return Some(expand(c));
    }
    let next = expand(&format!("{}-cert.pub", key_file?.trim()));
    next.is_file().then_some(next)
}

fn load_cert(path: &std::path::Path) -> Result<Certificate> {
    let text = std::fs::read_to_string(path)
        .map_err(|e| VfsError::NotFound(format!("the certificate cannot be read: {e}")))?;
    let cert = Certificate::from_openssh(text.trim()).map_err(|_| {
        VfsError::Unsupported("the file is not an OpenSSH certificate (…-cert.pub)".into())
    })?;
    if cert.cert_type() != russh::keys::ssh_key::certificate::CertType::User {
        return Err(VfsError::Unsupported(
            "this is a host certificate, not a user certificate".into(),
        ));
    }
    Ok(cert)
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// Why a certificate cannot be used now, if it cannot.
fn validity_problem(cert: &Certificate) -> Option<String> {
    let t = now();
    if t >= cert.valid_before() {
        Some(format!(
            "the certificate expired on {}",
            day(cert.valid_before())
        ))
    } else if t < cert.valid_after() {
        Some(format!(
            "the certificate is valid only from {}",
            day(cert.valid_after())
        ))
    } else {
        None
    }
}

/// A date in UTC, `2026-12-04`.
fn day(secs: u64) -> String {
    let days = (secs / 86_400) as i64;
    // Civil from days (Howard Hinnant's algorithm).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{d:02}")
}

/// What the pages show of an OpenSSH user certificate (issue #200).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SshCertInfo {
    /// The file, chosen or found next to the key.
    pub path: String,
    pub key_id: String,
    /// The user names it is valid for (none: any).
    pub principals: Vec<String>,
    /// Seconds since 1970 (`valid_before` is `u64::MAX` for "forever").
    pub valid_after: u64,
    pub valid_before: u64,
    /// The SHA-256 fingerprint of the CA that signed it.
    pub ca_fingerprint: String,
    /// Why it cannot be used: expired, not yet valid, not for this key.
    pub problem: Option<String>,
}

/// Describe the certificate a share would use: `None` when there is none.
pub fn describe_cert(key_file: Option<&str>, chosen: Option<&str>) -> Result<Option<SshCertInfo>> {
    let Some(path) = cert_path(key_file, chosen) else {
        return Ok(None);
    };
    let cert = load_cert(&path)?;
    let mut problem = validity_problem(&cert);
    if problem.is_none()
        && let Some(key) = key_file.map(str::trim).filter(|k| !k.is_empty())
    {
        // The public half is enough, and needs no passphrase.
        let public = expand(&format!("{key}.pub"));
        if let Ok(text) = std::fs::read_to_string(&public)
            && let Ok(pk) = russh::keys::ssh_key::PublicKey::from_openssh(text.trim())
            && pk.key_data() != cert.public_key()
        {
            problem = Some("the certificate is not for this key".into());
        }
    }
    Ok(Some(SshCertInfo {
        path: path.to_string_lossy().into_owned(),
        key_id: cert.key_id().to_string(),
        principals: cert.valid_principals().to_vec(),
        valid_after: cert.valid_after(),
        valid_before: cert.valid_before(),
        ca_fingerprint: cert
            .signature_key()
            .fingerprint(HashAlg::Sha256)
            .to_string(),
        problem,
    }))
}

/// Signs a certificate login with the key in hand. russh's own certificate login names an RSA
/// certificate `ssh-rsa-cert-v01@openssh.com` (SHA-1), which OpenSSH 8.8 and later refuse; this
/// signs with the SHA-2 hash it is asked for, so the login names `rsa-sha2-*-cert-v01`.
struct KeySigner(Arc<PrivateKey>);

/// Why the key in hand could not sign (or the session went away meanwhile).
#[derive(Debug)]
struct SignFailed(String);

impl From<russh::SendError> for SignFailed {
    fn from(_: russh::SendError) -> Self {
        Self("the connection closed".into())
    }
}

impl russh::Signer for KeySigner {
    type Error = SignFailed;

    fn auth_sign(
        &mut self,
        _key: &russh::keys::agent::AgentIdentity,
        hash_alg: Option<HashAlg>,
        mut data: Vec<u8>,
    ) -> impl std::future::Future<Output = std::result::Result<Vec<u8>, Self::Error>> + Send {
        use russh::keys::ssh_key::encoding::Encode;
        use signature::Signer;
        let sig: signature::Result<russh::keys::ssh_key::Signature> = match self.0.key_data() {
            russh::keys::ssh_key::private::KeypairData::Rsa(rsa) => {
                (rsa, hash_alg.or(Some(HashAlg::Sha512))).try_sign(&data)
            }
            other => other.try_sign(&data),
        };
        let signed = sig
            .map_err(|e| SignFailed(format!("the key could not sign: {e}")))
            .and_then(|sig| {
                sig.encode_prefixed(&mut data)
                    .map_err(|e| SignFailed(format!("the signature could not be encoded: {e}")))
            })
            .map(|()| data);
        async move { signed }
    }
}

/// Log in with a key: its certificate first when there is one, then the key alone.
async fn key_login(
    session: &mut client::Handle<Handler>,
    cfg: &RemoteConfig,
    file: &str,
) -> Result<()> {
    let key = Arc::new(load_key(file, &cfg.password)?);
    let mut cert_problem = None;
    if let Some(path) = cert_path(Some(file), cfg.ssh_cert.as_deref()) {
        let cert = load_cert(&path)?;
        if let Some(p) = validity_problem(&cert) {
            cert_problem = Some(p);
        } else if cert.public_key() != key.public_key().key_data() {
            cert_problem = Some("the certificate is not for this key".to_string());
        } else {
            let auth = if key.algorithm().is_rsa() {
                let hash = match session.best_supported_rsa_hash().await.map_err(err)? {
                    Some(Some(h)) => h,
                    _ => HashAlg::Sha512,
                };
                session
                    .authenticate_certificate_with(
                        &cfg.user,
                        cert,
                        Some(hash),
                        &mut KeySigner(key.clone()),
                    )
                    .await
                    .map_err(|SignFailed(why)| VfsError::Auth(why))?
            } else {
                session
                    .authenticate_openssh_cert(&cfg.user, key.clone(), cert)
                    .await
                    .map_err(err)?
            };
            if auth.success() {
                return Ok(());
            }
            cert_problem = Some("the server did not accept the certificate".to_string());
        }
    }
    // RSA: SHA-512 or SHA-256 as the server offers them; a server that names only SHA-1 is
    // refused. One that names none (no RFC 8308 extension) gets SHA-256, which every OpenSSH
    // since 7.2 accepts.
    let hash = if key.algorithm().is_rsa() {
        match session.best_supported_rsa_hash().await.map_err(err)? {
            Some(Some(h)) => Some(h),
            Some(None) => {
                return Err(VfsError::Unsupported(
                    "the server signs RSA keys only with SHA-1 (ssh-rsa), which is not used; \
                     use an Ed25519 or ECDSA key, or update the server"
                        .into(),
                ));
            }
            None => Some(HashAlg::Sha256),
        }
    } else {
        None
    };
    let auth = session
        .authenticate_publickey(&cfg.user, PrivateKeyWithHashAlg::new(key, hash))
        .await
        .map_err(err)?;
    if auth.success() {
        return Ok(());
    }
    Err(VfsError::Auth(match cert_problem {
        Some(p) => format!("SFTP login with the key failed: {p}"),
        None => "SFTP login with the key file failed".into(),
    }))
}

/// Connect and check that the root can be listed (the SFTP counterpart of
/// `huehuecoyotl_vfs::remote::connect`, which cannot depend on this crate).
pub async fn connect(cfg: RemoteConfig) -> Result<Arc<dyn RemoteSource>> {
    let src = Arc::new(SftpSource::new(cfg));
    src.list(&VPath::new("/")).await?;
    Ok(src)
}

pub struct SftpSource {
    cfg: RemoteConfig,
    conn: Mutex<Option<Arc<Conn>>>,
    files: Mutex<HashMap<String, Arc<Mutex<russh_sftp::client::fs::File>>>>,
    seen_key: Arc<StdMutex<Option<String>>>,
}

impl SftpSource {
    pub fn new(cfg: RemoteConfig) -> Self {
        Self {
            cfg,
            conn: Mutex::new(None),
            files: Mutex::new(HashMap::new()),
            seen_key: Arc::default(),
        }
    }

    async fn conn(&self) -> Result<Arc<Conn>> {
        let mut g = self.conn.lock().await;
        if let Some(c) = g.as_ref() {
            return Ok(c.clone());
        }
        let config = Arc::new(client::Config {
            inactivity_timeout: Some(Duration::from_secs(300)),
            ..Default::default()
        });
        let handler = Handler {
            expected: self.cfg.host_key.clone(),
            seen: self.seen_key.clone(),
        };
        let mut session = client::connect(config, (self.cfg.host.as_str(), self.cfg.port()), handler).await.map_err(|e| {
            if self.cfg.host_key.is_some() && matches!(e, russh::Error::UnknownKey) {
                VfsError::Auth("the server's host key changed; remove and re-add the source if this is expected".into())
            } else {
                err(e)
            }
        })?;
        match &self.cfg.key_file {
            Some(file) => key_login(&mut session, &self.cfg, file).await?,
            None => {
                let auth = session
                    .authenticate_password(&self.cfg.user, &self.cfg.password)
                    .await
                    .map_err(err)?;
                if !auth.success() {
                    return Err(VfsError::Auth("SFTP login failed".into()));
                }
            }
        }
        let channel = session.channel_open_session().await.map_err(err)?;
        channel.request_subsystem(true, "sftp").await.map_err(err)?;
        let sftp = SftpSession::new(channel.into_stream()).await.map_err(err)?;
        let c = Arc::new(Conn {
            _session: session,
            sftp,
        });
        *g = Some(c.clone());
        Ok(c)
    }

    async fn reset(&self) {
        self.conn.lock().await.take();
        self.files.lock().await.clear();
    }

    fn server_path(&self, p: &VPath) -> String {
        join(&self.cfg.share, p)
    }

    async fn list_once(&self, dir: &VPath) -> Result<Vec<Entry>> {
        let c = self.conn().await?;
        let rd = c.sftp.read_dir(self.server_path(dir)).await.map_err(err)?;
        let mut out = Vec::new();
        for e in rd {
            let name = e.file_name();
            if name == "." || name == ".." || name.starts_with('.') {
                continue;
            }
            let m = e.metadata();
            let is_dir = m.is_dir();
            let mtime = m
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map_or(0, |d| d.as_secs() as i64);
            out.push(Entry {
                path: dir.join(&name),
                name,
                is_dir,
                size: if is_dir { 0 } else { m.len() },
                mtime,
            });
        }
        Ok(out)
    }

    async fn stat_once(&self, path: &VPath) -> Result<Entry> {
        let c = self.conn().await?;
        let m = c.sftp.metadata(self.server_path(path)).await.map_err(err)?;
        let mtime = m
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map_or(0, |d| d.as_secs() as i64);
        Ok(Entry {
            path: path.clone(),
            name: path.file_name().to_string(),
            is_dir: m.is_dir(),
            size: m.len(),
            mtime,
        })
    }

    async fn read_once(&self, path: &VPath, offset: u64, len: u32) -> Result<Bytes> {
        let key = path.to_string();
        // Bind first: a guard in a `match` scrutinee lives for the whole match and would
        // deadlock with the insert below.
        let cached = self.files.lock().await.get(&key).cloned();
        let file = match cached {
            Some(f) => f,
            None => {
                let c = self.conn().await?;
                let f = Arc::new(Mutex::new(
                    c.sftp.open(self.server_path(path)).await.map_err(err)?,
                ));
                let mut files = self.files.lock().await;
                if files.len() >= 8 {
                    files.clear();
                }
                files.insert(key, f.clone());
                f
            }
        };
        let mut f = file.lock().await;
        f.seek(std::io::SeekFrom::Start(offset))
            .await
            .map_err(err)?;
        let mut buf = vec![0u8; len as usize];
        let mut got = 0;
        while got < buf.len() {
            let n = f.read(&mut buf[got..]).await.map_err(err)?;
            if n == 0 {
                break;
            }
            got += n;
        }
        buf.truncate(got);
        Ok(Bytes::from(buf))
    }
}

#[async_trait]
impl Source for SftpSource {
    async fn list(&self, dir: &VPath) -> Result<Vec<Entry>> {
        match self.list_once(dir).await {
            Err(e) if retryable(&e) => {
                self.reset().await;
                self.list_once(dir).await
            }
            r => r,
        }
    }

    async fn stat(&self, path: &VPath) -> Result<Entry> {
        match self.stat_once(path).await {
            Err(e) if retryable(&e) => {
                self.reset().await;
                self.stat_once(path).await
            }
            r => r,
        }
    }

    async fn read_at(&self, path: &VPath, offset: u64, len: u32) -> Result<Bytes> {
        match self.read_once(path, offset, len).await {
            Err(e) if retryable(&e) => {
                self.reset().await;
                self.read_once(path, offset, len).await
            }
            r => r,
        }
    }

    async fn put(&self, path: &VPath, mut data: Chunks) -> Result<u64> {
        self.files.lock().await.remove(path.as_str());
        let c = self.conn().await?;
        let mut f = c
            .sftp
            .create(self.server_path(path))
            .await
            .map_err(|e| write_err(err(e)))?;
        let mut n = 0u64;
        while let Some(chunk) = data.recv().await {
            let chunk = chunk?;
            f.write_all(&chunk).await.map_err(|e| write_err(err(e)))?;
            n += chunk.len() as u64;
        }
        f.shutdown().await.map_err(|e| write_err(err(e)))?;
        Ok(n)
    }

    async fn create_dir(&self, path: &VPath) -> Result<()> {
        let c = self.conn().await?;
        c.sftp
            .create_dir(self.server_path(path))
            .await
            .map_err(|e| write_err(err(e)))
    }

    async fn rename(&self, from: &VPath, to: &VPath) -> Result<()> {
        {
            let mut files = self.files.lock().await;
            files.remove(from.as_str());
            files.remove(to.as_str());
        }
        let c = self.conn().await?;
        c.sftp
            .rename(self.server_path(from), self.server_path(to))
            .await
            .map_err(|e| write_err(err(e)))
    }

    async fn remove(&self, path: &VPath) -> Result<()> {
        self.files.lock().await.remove(path.as_str());
        let c = self.conn().await?;
        c.sftp
            .remove_file(self.server_path(path))
            .await
            .map_err(|e| write_err(err(e)))
    }

    async fn remove_dir(&self, path: &VPath) -> Result<()> {
        let c = self.conn().await?;
        c.sftp
            .remove_dir(self.server_path(path))
            .await
            .map_err(|e| write_err(err(e)))
    }

    fn capabilities(&self) -> Caps {
        Caps {
            range_reads: true,
            ..Default::default()
        }
    }
}

impl RemoteSource for SftpSource {
    fn host_key(&self) -> Option<String> {
        self.seen_key.lock().unwrap().clone()
    }
}
