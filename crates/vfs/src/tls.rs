//! Server certificates for FTPS and WebDAV over HTTPS (issue #197).
//!
//! A certificate is checked by the system (rustls-platform-verifier, as reqwest does), with the
//! share's own CA certificate file added when it has one. One that does not pass, as the
//! self-signed certificates of many NAS, is refused, and what it shows (fingerprint, subject,
//! issuer, validity, why it failed) is kept by server so the Sign in step can show it. The user
//! may trust it for this share only: its SHA-256 fingerprint is stored on the share
//! ([`RemoteConfig::cert_fingerprint`]) and accepted from then on. A different certificate
//! later is refused with a clear message, unless the system trusts it.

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
    if let Some(m) = REFUSED.lock().unwrap().as_mut() {
        m.remove(&key(host, port));
    }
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

#[cfg(any(feature = "webdav", feature = "ftp"))]
pub(crate) use verify::client_config;

#[cfg(any(feature = "webdav", feature = "ftp"))]
mod verify {
    use std::sync::{Arc, Once};

    use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
    use rustls::crypto::{CryptoProvider, verify_tls12_signature, verify_tls13_signature};
    use rustls::pki_types::pem::PemObject;
    use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
    use rustls::{CertificateError, ClientConfig, DigitallySignedStruct, SignatureScheme};

    use super::{CertIssue, CertProblem, describe, fingerprint, remember, same_fingerprint};
    use crate::remote::RemoteConfig;
    use crate::{Result, VfsError};

    pub(super) fn provider() -> Arc<CryptoProvider> {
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

    /// The TLS settings of a share: the system's certificates, the share's CA file, and the
    /// certificate trusted for it.
    pub(crate) fn client_config(cfg: &RemoteConfig) -> Result<Arc<ClientConfig>> {
        let provider = provider();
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
            .with_no_client_auth();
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
