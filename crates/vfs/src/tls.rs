//! Server certificates for FTPS and WebDAV over HTTPS (issue #197).
//!
//! A certificate is checked by the system (rustls-platform-verifier, as reqwest does), with the
//! share's own CA certificate file added when it has one. One that does not pass, as the
//! self-signed certificates of many NAS, is refused, and what it shows (fingerprint, subject,
//! issuer, validity, why it failed) is kept by server so the Sign in step can show it. The user
//! may trust it for this share only: its SHA-256 fingerprint is stored on the share
//! ([`RemoteConfig::cert_fingerprint`]) and accepted from then on. A different certificate
//! later is refused with a clear message, unless the system trusts it.
//!
//! Issue #198: a share may also log in with a client certificate (mutual TLS), from a PEM file
//! with its key or a PKCS#12 file; its passphrase lives in the keystore like the password. When
//! the server refuses it, asks for one the share does not have, or the file cannot be read, the
//! reason is kept the same way for Sign in and Edit share ([`take_auth_refusal`]).

use std::collections::HashMap;
use std::sync::Mutex;

use serde::Serialize;
use sha2::{Digest, Sha256};

/// Why a certificate was not accepted.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum CertIssue {
    /// Self-signed or signed by an authority the system does not know.
    UnknownIssuer,
    Expired,
    NotYetValid,
    /// Issued for another name than the server's.
    WrongName,
    /// A certificate was trusted for this share, and the server now shows another.
    Changed,
    Other,
}

/// A certificate the server presented and that was not accepted.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CertProblem {
    pub issue: CertIssue,
    /// SHA-256 of the certificate, `AB:CD:…`.
    pub fingerprint: String,
    pub subject: String,
    pub issuer: String,
    /// Seconds since the Unix epoch (0 when unreadable).
    pub not_before: i64,
    pub not_after: i64,
    /// The verifier's own words, for the log and as a fallback.
    pub detail: String,
}

impl CertProblem {
    /// The message of the error a refused connection answers.
    pub fn message(&self) -> String {
        match self.issue {
            CertIssue::Changed => format!(
                "the server's certificate changed since it was trusted ({}); the connection was refused",
                self.fingerprint
            ),
            _ => format!("the server's certificate is not trusted: {}", self.detail),
        }
    }
}

/// The last refused certificate per server (`host:port`).
static REFUSED: Mutex<Option<HashMap<String, CertProblem>>> = Mutex::new(None);

fn key(host: &str, port: u16) -> String {
    format!("{}:{port}", host.to_ascii_lowercase())
}

fn remember(host: &str, port: u16, p: CertProblem) {
    REFUSED
        .lock()
        .unwrap()
        .get_or_insert_with(HashMap::new)
        .insert(key(host, port), p);
}

/// The certificate refused at this server by the last connection, taken (once).
pub fn take_refused(host: &str, port: u16) -> Option<CertProblem> {
    REFUSED.lock().unwrap().as_mut()?.remove(&key(host, port))
}

/// The certificate refused at this server by the last connection, left for the Sign in step.
pub fn refused(host: &str, port: u16) -> Option<CertProblem> {
    REFUSED
        .lock()
        .unwrap()
        .as_ref()?
        .get(&key(host, port))
        .cloned()
}

/// Before connecting: what an earlier connection was refused does not count.
pub fn forget_refused(host: &str, port: u16) {
    let k = key(host, port);
    if let Some(m) = REFUSED.lock().unwrap().as_mut() {
        m.remove(&k);
    }
    if let Some(m) = AUTH_REFUSED.lock().unwrap().as_mut() {
        m.remove(&k);
    }
    if let Some(m) = ASKED.lock().unwrap().as_mut() {
        m.remove(&k);
    }
}

// ---- client certificates and tokens (issue #198) ------------------------------------------------

/// Why a login with a client certificate or an access token did not work.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum AuthRefusal {
    /// The server refused the share's client certificate.
    ClientCertificate,
    /// The server asks for a client certificate and the share has none.
    ClientCertificateMissing,
    /// The certificate's key needs a passphrase, and none was given.
    PassphraseNeeded,
    /// The passphrase does not open the certificate's key.
    PassphraseWrong,
    /// The certificate file cannot be read or used (the detail says why).
    CertificateFile,
    /// The server refused the WebDAV access token.
    Token,
}

impl AuthRefusal {
    /// The message of the error the connection answers.
    pub fn message(self) -> &'static str {
        match self {
            Self::ClientCertificate => "the server refused the client certificate",
            Self::ClientCertificateMissing => "the server asks for a client certificate",
            Self::PassphraseNeeded => "the client certificate's key needs its passphrase",
            Self::PassphraseWrong => "the passphrase does not open the client certificate's key",
            Self::CertificateFile => "the client certificate cannot be used",
            Self::Token => "the server refused the access token",
        }
    }
}

/// The last login refusal per server (`host:port`), with a detail for the log.
static AUTH_REFUSED: Mutex<Option<HashMap<String, (AuthRefusal, String)>>> = Mutex::new(None);
/// Servers that asked for a client certificate in their last handshake.
static ASKED: Mutex<Option<std::collections::HashSet<String>>> = Mutex::new(None);

/// Record why a login was refused; answers the error to return.
pub fn refuse_auth(host: &str, port: u16, why: AuthRefusal, detail: &str) -> crate::VfsError {
    tracing::warn!(server = %host, "login refused: {}: {detail}", why.message());
    AUTH_REFUSED
        .lock()
        .unwrap()
        .get_or_insert_with(HashMap::new)
        .insert(key(host, port), (why, detail.to_string()));
    let msg = if detail.is_empty() {
        why.message().to_string()
    } else {
        format!("{}: {detail}", why.message())
    };
    crate::VfsError::Auth(msg)
}

/// Why the last connection to this server was refused at login, taken (once).
pub fn take_auth_refusal(host: &str, port: u16) -> Option<(AuthRefusal, String)> {
    AUTH_REFUSED
        .lock()
        .unwrap()
        .as_mut()?
        .remove(&key(host, port))
}

fn asked(host: &str, port: u16) -> bool {
    ASKED
        .lock()
        .unwrap()
        .as_ref()
        .is_some_and(|s| s.contains(&key(host, port)))
}

/// A TLS error that means the server did not accept the client's certificate (or that it has
/// none): a certificate alert, or a failed handshake after the server asked for one. The error's
/// text is all the protocol libraries pass on. Records the refusal and answers the error.
pub(crate) fn client_cert_refusal(
    host: &str,
    port: u16,
    has_cert: bool,
    text: &str,
) -> Option<crate::VfsError> {
    let alert = text.split("received fatal alert: ").nth(1).map(|a| {
        a.split(|c: char| !c.is_ascii_alphanumeric())
            .next()
            .unwrap_or("")
    })?;
    let about_cert = matches!(
        alert,
        "CertificateRequired"
            | "BadCertificate"
            | "UnsupportedCertificate"
            | "CertificateRevoked"
            | "CertificateExpired"
            | "CertificateUnknown"
            | "UnknownCA"
            | "AccessDenied"
            | "DecryptError"
    ) || (alert == "HandshakeFailure" && asked(host, port));
    if !about_cert {
        return None;
    }
    let why = if has_cert {
        AuthRefusal::ClientCertificate
    } else {
        AuthRefusal::ClientCertificateMissing
    };
    Some(refuse_auth(host, port, why, alert))
}

/// What a client certificate says, shown after choosing it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ClientCertInfo {
    pub subject: String,
    pub issuer: String,
    pub not_before: i64,
    pub not_after: i64,
    pub fingerprint: String,
}

/// SHA-256 of a DER certificate as `AB:CD:…`.
pub fn fingerprint(der: &[u8]) -> String {
    Sha256::digest(der)
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect::<Vec<_>>()
        .join(":")
}

/// Two fingerprints are the same, whatever their case and separators.
pub fn same_fingerprint(a: &str, b: &str) -> bool {
    let norm = |s: &str| {
        s.chars()
            .filter(char::is_ascii_hexdigit)
            .map(|c| c.to_ascii_uppercase())
            .collect::<String>()
    };
    let (a, b) = (norm(a), norm(b));
    !a.is_empty() && a == b
}

// ---- reading what a certificate says (DER, just enough) ----------------------------------------

/// One DER element: (tag, contents, rest).
fn element(b: &[u8]) -> Option<(u8, &[u8], &[u8])> {
    let (&tag, b) = b.split_first()?;
    let (&first, mut b) = b.split_first()?;
    let len = if first < 0x80 {
        first as usize
    } else {
        let n = (first & 0x7f) as usize;
        if n == 0 || n > 4 || b.len() < n {
            return None;
        }
        let mut len = 0usize;
        for &x in &b[..n] {
            len = (len << 8) | x as usize;
        }
        b = &b[n..];
        len
    };
    if b.len() < len {
        return None;
    }
    Some((tag, &b[..len], &b[len..]))
}

/// "CN=…, O=…" of a Name (only the parts people recognise).
fn name(b: &[u8]) -> String {
    let mut parts = Vec::new();
    let mut rest = b;
    while let Some((0x31, set, more)) = element(rest) {
        rest = more;
        let mut s = set;
        while let Some((0x30, atv, more)) = element(s) {
            s = more;
            let Some((0x06, oid, value)) = element(atv) else {
                continue;
            };
            let label = match oid {
                [0x55, 0x04, 0x03] => "CN",
                [0x55, 0x04, 0x0a] => "O",
                [0x55, 0x04, 0x0b] => "OU",
                _ => continue,
            };
            if let Some((_, v, _)) = element(value) {
                parts.push(format!("{label}={}", String::from_utf8_lossy(v)));
            }
        }
    }
    parts.join(", ")
}

/// UTCTime or GeneralizedTime as seconds since the Unix epoch.
fn time(tag: u8, v: &[u8]) -> i64 {
    let s = String::from_utf8_lossy(v);
    let s = s.trim_end_matches('Z');
    let (year, rest) = match tag {
        0x17 if s.len() >= 12 => {
            let yy: i64 = s[..2].parse().unwrap_or(0);
            (if yy < 50 { 2000 + yy } else { 1900 + yy }, &s[2..])
        }
        0x18 if s.len() >= 14 => (s[..4].parse().unwrap_or(1970), &s[4..]),
        _ => return 0,
    };
    let n = |i: usize| -> i64 { rest.get(i..i + 2).and_then(|x| x.parse().ok()).unwrap_or(0) };
    let (m, d, hh, mm, ss) = (n(0), n(2), n(4), n(6), n(8));
    // Days from the civil date (Howard Hinnant's algorithm).
    let y = if m <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    days * 86_400 + hh * 3600 + mm * 60 + ss
}

/// Subject, issuer and validity of a DER certificate.
pub fn describe(der: &[u8]) -> (String, String, i64, i64) {
    let read = || -> Option<(String, String, i64, i64)> {
        let (_, cert, _) = element(der)?;
        let (_, tbs, _) = element(cert)?;
        let mut r = tbs;
        let (tag, _, more) = element(r)?;
        if tag == 0xa0 {
            r = more; // version
        }
        let (_, _, r) = element(r)?; // serial number
        let (_, _, r) = element(r)?; // signature algorithm
        let (_, issuer, r) = element(r)?;
        let (_, validity, r) = element(r)?;
        let (_, subject, _) = element(r)?;
        let (t1, from, v) = element(validity)?;
        let (t2, until, _) = element(v)?;
        Some((name(subject), name(issuer), time(t1, from), time(t2, until)))
    };
    read().unwrap_or_default()
}

// ---- the verifier --------------------------------------------------------------------------------

#[cfg(any(feature = "webdav", feature = "ftp", feature = "s3"))]
pub(crate) use verify::client_config;
#[cfg(any(feature = "webdav", feature = "ftp", feature = "s3"))]
pub use verify::describe_client_cert;

/// Install the ring provider as the process default, once (reqwest needs one).
#[cfg(any(feature = "webdav", feature = "ftp", feature = "s3"))]
pub(crate) fn install_provider() {
    let _ = verify::provider();
}

#[cfg(any(feature = "webdav", feature = "ftp", feature = "s3"))]
mod verify {
    use std::sync::{Arc, Once};

    use rustls::client::ResolvesClientCert;
    use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
    use rustls::crypto::{CryptoProvider, verify_tls12_signature, verify_tls13_signature};
    use rustls::pki_types::pem::PemObject;
    use rustls::pki_types::{
        CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime,
    };
    use rustls::sign::CertifiedKey;
    use rustls::{CertificateError, ClientConfig, DigitallySignedStruct, SignatureScheme};

    use super::{
        AuthRefusal, CertIssue, CertProblem, ClientCertInfo, describe, fingerprint, remember,
        same_fingerprint,
    };
    use crate::remote::RemoteConfig;
    use crate::{Result, VfsError};

    pub(crate) fn provider() -> Arc<CryptoProvider> {
        static ONCE: Once = Once::new();
        ONCE.call_once(|| {
            let _ = rustls::crypto::ring::default_provider().install_default();
        });
        Arc::new(rustls::crypto::ring::default_provider())
    }

    #[derive(Debug)]
    struct Verifier {
        system: rustls_platform_verifier::Verifier,
        pinned: Option<String>,
        host: String,
        port: u16,
        provider: Arc<CryptoProvider>,
    }

    fn issue(e: &rustls::Error) -> CertIssue {
        match e {
            rustls::Error::InvalidCertificate(c) => match c {
                CertificateError::UnknownIssuer | CertificateError::BadSignature => {
                    CertIssue::UnknownIssuer
                }
                CertificateError::Expired | CertificateError::ExpiredContext { .. } => {
                    CertIssue::Expired
                }
                CertificateError::NotValidYet | CertificateError::NotValidYetContext { .. } => {
                    CertIssue::NotYetValid
                }
                CertificateError::NotValidForName
                | CertificateError::NotValidForNameContext { .. } => CertIssue::WrongName,
                // A self-signed certificate marked as a CA (openssl's default, and many NAS):
                // webpki's own error, only readable from its name.
                CertificateError::Other(o)
                    if format!("{o:?}").contains("CaUsedAsEndEntity")
                        || format!("{o:?}").contains("UnknownIssuer") =>
                {
                    CertIssue::UnknownIssuer
                }
                _ => CertIssue::Other,
            },
            _ => CertIssue::Other,
        }
    }

    impl ServerCertVerifier for Verifier {
        fn verify_server_cert(
            &self,
            end_entity: &CertificateDer<'_>,
            intermediates: &[CertificateDer<'_>],
            server_name: &ServerName<'_>,
            ocsp: &[u8],
            now: UnixTime,
        ) -> std::result::Result<ServerCertVerified, rustls::Error> {
            let system =
                self.system
                    .verify_server_cert(end_entity, intermediates, server_name, ocsp, now);
            let e = match system {
                Ok(v) => {
                    super::forget_refused(&self.host, self.port);
                    return Ok(v);
                }
                Err(e) => e,
            };
            let fp = fingerprint(end_entity);
            if self
                .pinned
                .as_deref()
                .is_some_and(|p| same_fingerprint(p, &fp))
            {
                super::forget_refused(&self.host, self.port);
                return Ok(ServerCertVerified::assertion());
            }
            let (subject, issuer, not_before, not_after) = describe(end_entity);
            let problem = CertProblem {
                issue: if self.pinned.is_some() {
                    CertIssue::Changed
                } else {
                    issue(&e)
                },
                fingerprint: fp,
                subject,
                issuer,
                not_before,
                not_after,
                detail: e.to_string(),
            };
            tracing::warn!(server = %self.host, fingerprint = %problem.fingerprint, "certificate refused: {}", problem.detail);
            remember(&self.host, self.port, problem);
            Err(e)
        }

        fn verify_tls12_signature(
            &self,
            message: &[u8],
            cert: &CertificateDer<'_>,
            dss: &DigitallySignedStruct,
        ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
            verify_tls12_signature(
                message,
                cert,
                dss,
                &self.provider.signature_verification_algorithms,
            )
        }

        fn verify_tls13_signature(
            &self,
            message: &[u8],
            cert: &CertificateDer<'_>,
            dss: &DigitallySignedStruct,
        ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
            verify_tls13_signature(
                message,
                cert,
                dss,
                &self.provider.signature_verification_algorithms,
            )
        }

        fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
            self.provider
                .signature_verification_algorithms
                .supported_schemes()
        }
    }

    /// A client certificate chain with its key (issue #198): a PKCS#12 file (`.p12`, `.pfx`), or
    /// PEM with the key in the same file or in `key_file`. The key may be encrypted (PKCS#8, as
    /// OpenSSL writes it today); `passphrase` opens it.
    pub(crate) fn load_identity(
        cert_file: &str,
        key_file: Option<&str>,
        passphrase: &str,
    ) -> std::result::Result<
        (Vec<CertificateDer<'static>>, PrivateKeyDer<'static>),
        (AuthRefusal, String),
    > {
        let file = |what: &str, path: &str| {
            std::fs::read(path)
                .map_err(|e| (AuthRefusal::CertificateFile, format!("{what} {path}: {e}")))
        };
        let data = file("certificate file", cert_file)?;
        let pem = data.windows(11).any(|w| w == b"-----BEGIN ");
        if !pem {
            return pkcs12(&data, passphrase);
        }
        let certs: Vec<CertificateDer<'static>> = CertificateDer::pem_slice_iter(&data)
            .filter_map(|c| c.ok())
            .collect();
        if certs.is_empty() {
            return Err((
                AuthRefusal::CertificateFile,
                "the file holds no certificate".into(),
            ));
        }
        let key_data = match key_file.map(str::trim).filter(|k| !k.is_empty()) {
            Some(k) => file("key file", k)?,
            None => data,
        };
        Ok((certs, pem_key(&key_data, passphrase)?))
    }

    fn pkcs12(
        data: &[u8],
        passphrase: &str,
    ) -> std::result::Result<
        (Vec<CertificateDer<'static>>, PrivateKeyDer<'static>),
        (AuthRefusal, String),
    > {
        use p12_keystore::{KeyStore, Pkcs12ImportPolicy};
        let store = KeyStore::from_pkcs12(data, passphrase, Pkcs12ImportPolicy::Strict).map_err(
            |e| match e {
                p12_keystore::error::Error::MacError(_)
                | p12_keystore::error::Error::UnpadError
                    if passphrase.is_empty() =>
                {
                    (AuthRefusal::PassphraseNeeded, String::new())
                }
                p12_keystore::error::Error::MacError(_)
                | p12_keystore::error::Error::UnpadError => {
                    (AuthRefusal::PassphraseWrong, String::new())
                }
                e => (AuthRefusal::CertificateFile, format!("PKCS#12: {e}")),
            },
        )?;
        let (_, chain) = store.private_key_chain().ok_or((
            AuthRefusal::CertificateFile,
            "the PKCS#12 file holds no certificate with its key".to_string(),
        ))?;
        let certs = chain
            .certs()
            .iter()
            .map(|c| CertificateDer::from(c.as_der().to_vec()))
            .collect();
        let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(chain.key().as_der().to_vec()));
        Ok((certs, key))
    }

    fn pem_key(
        data: &[u8],
        passphrase: &str,
    ) -> std::result::Result<PrivateKeyDer<'static>, (AuthRefusal, String)> {
        if let Ok(k) = PrivateKeyDer::from_pem_slice(data) {
            return Ok(k);
        }
        let text = String::from_utf8_lossy(data);
        if text.contains("Proc-Type: 4,ENCRYPTED") {
            return Err((
                AuthRefusal::CertificateFile,
                "the key is encrypted in the old OpenSSL format; convert it with \
                 `openssl pkcs8 -topk8` or use a PKCS#12 file"
                    .into(),
            ));
        }
        let begin = "-----BEGIN ENCRYPTED PRIVATE KEY-----";
        let Some(at) = text.find(begin) else {
            return Err((
                AuthRefusal::CertificateFile,
                "no private key found; choose its key file".into(),
            ));
        };
        let end = "-----END ENCRYPTED PRIVATE KEY-----";
        let block = &text[at..text[at..]
            .find(end)
            .map_or(text.len(), |e| at + e + end.len())];
        if passphrase.is_empty() {
            return Err((AuthRefusal::PassphraseNeeded, String::new()));
        }
        let (_, doc) = pkcs8::der::Document::from_pem(block)
            .map_err(|e| (AuthRefusal::CertificateFile, format!("the key: {e}")))?;
        let info = pkcs8::EncryptedPrivateKeyInfoRef::try_from(doc.as_bytes())
            .map_err(|e| (AuthRefusal::CertificateFile, format!("the key: {e}")))?;
        let plain = info
            .decrypt(passphrase)
            .map_err(|_| (AuthRefusal::PassphraseWrong, String::new()))?;
        Ok(PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(
            plain.as_bytes().to_vec(),
        )))
    }

    /// The certificate and key of a client certificate, checked to belong together.
    pub(crate) fn certified_key(
        cert_file: &str,
        key_file: Option<&str>,
        passphrase: &str,
    ) -> std::result::Result<Arc<CertifiedKey>, (AuthRefusal, String)> {
        let (certs, key) = load_identity(cert_file, key_file, passphrase)?;
        CertifiedKey::from_der(certs, key, &provider())
            .map(Arc::new)
            .map_err(|e| {
                let why = match e {
                    rustls::Error::InconsistentKeys(_) => {
                        "the key does not belong to the certificate".to_string()
                    }
                    e => e.to_string(),
                };
                (AuthRefusal::CertificateFile, why)
            })
    }

    /// What a client certificate says (subject, issuer, validity), or why it cannot be used.
    pub fn describe_client_cert(
        cert_file: &str,
        key_file: Option<&str>,
        passphrase: &str,
    ) -> std::result::Result<ClientCertInfo, (AuthRefusal, String)> {
        let key = certified_key(cert_file, key_file, passphrase)?;
        let end = key.cert.first().ok_or((
            AuthRefusal::CertificateFile,
            "the file holds no certificate".to_string(),
        ))?;
        let (subject, issuer, not_before, not_after) = describe(end);
        Ok(ClientCertInfo {
            subject,
            issuer,
            not_before,
            not_after,
            fingerprint: fingerprint(end),
        })
    }

    /// Hands the share's client certificate to a server that asks, and notes that it asked.
    #[derive(Debug)]
    struct ClientCert {
        key: Option<Arc<CertifiedKey>>,
        server: String,
    }

    impl ResolvesClientCert for ClientCert {
        fn resolve(
            &self,
            _hints: &[&[u8]],
            _schemes: &[SignatureScheme],
        ) -> Option<Arc<CertifiedKey>> {
            super::ASKED
                .lock()
                .unwrap()
                .get_or_insert_with(Default::default)
                .insert(self.server.clone());
            self.key.clone()
        }

        fn has_certs(&self) -> bool {
            self.key.is_some()
        }
    }

    /// The TLS settings of a share: the system's certificates, the share's CA file, the
    /// certificate trusted for it, and its client certificate.
    pub(crate) fn client_config(cfg: &RemoteConfig) -> Result<Arc<ClientConfig>> {
        let provider = provider();
        let client = match cfg.client_cert.as_deref().map(str::trim) {
            Some(f) if !f.is_empty() => Some(
                certified_key(f, cfg.client_key.as_deref(), &cfg.client_passphrase).map_err(
                    |(why, detail)| super::refuse_auth(&cfg.host, cfg.port(), why, &detail),
                )?,
            ),
            _ => None,
        };
        let extra: Vec<CertificateDer<'static>> = match cfg.ca_file.as_deref() {
            Some(f) if !f.trim().is_empty() => CertificateDer::pem_file_iter(f.trim())
                .and_then(|it| it.collect::<std::result::Result<Vec<_>, _>>())
                .map_err(|e| {
                    VfsError::NotFound(format!("CA certificate file {}: {e}", f.trim()))
                })?,
            _ => Vec::new(),
        };
        if cfg.ca_file.as_deref().is_some_and(|f| !f.trim().is_empty()) && extra.is_empty() {
            return Err(VfsError::Unsupported(
                "the CA certificate file holds no certificate".into(),
            ));
        }
        let system = if extra.is_empty() {
            rustls_platform_verifier::Verifier::new(provider.clone())
        } else {
            rustls_platform_verifier::Verifier::new_with_extra_roots(extra, provider.clone())
        }
        .map_err(|e| VfsError::Internal(format!("certificate checks: {e}")))?;
        let verifier = Verifier {
            system,
            pinned: cfg.cert_fingerprint.clone(),
            host: cfg.host.clone(),
            port: cfg.port(),
            provider: provider.clone(),
        };
        let config = ClientConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .map_err(|e| VfsError::Internal(e.to_string()))?
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(verifier))
            .with_client_cert_resolver(Arc::new(ClientCert {
                key: client,
                server: super::key(&cfg.host, cfg.port()),
            }));
        Ok(Arc::new(config))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fingerprints_compare_loosely() {
        assert!(same_fingerprint("ab:cd:01", "ABCD01"));
        assert!(!same_fingerprint("ab:cd:01", "ab:cd:02"));
        assert!(!same_fingerprint("", ""));
        assert_eq!(fingerprint(b"x").len(), 32 * 3 - 1);
    }

    #[test]
    fn times() {
        assert_eq!(time(0x17, b"700101000000Z"), 0);
        assert_eq!(time(0x17, b"260101120000Z"), 1_767_268_800);
        assert_eq!(time(0x18, b"20500101000000Z"), 2_524_608_000);
    }

    #[test]
    fn refused_once() {
        remember(
            "NAS",
            990,
            CertProblem {
                issue: CertIssue::UnknownIssuer,
                fingerprint: "AA".into(),
                subject: String::new(),
                issuer: String::new(),
                not_before: 0,
                not_after: 0,
                detail: String::new(),
            },
        );
        assert!(take_refused("nas", 990).is_some());
        assert!(take_refused("nas", 990).is_none());
    }
}
