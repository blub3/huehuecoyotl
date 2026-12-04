//! Network sources (SPEC 6). Every protocol implements [`Source`]; nothing above this module
//! knows which protocol it talks to. Paths are `/`-rooted inside the share, export or base path.
//!
//! Each backend keeps one connection and reconnects transparently: an operation that fails
//! with a transport error drops the connection, reconnects once and retries. Longer outages are
//! the caller's business (the stream layer backs off; the scanner reports the source offline).

use std::sync::Arc;

use serde::{Deserialize, Serialize};

use crate::{Result, Source, VPath, VfsError};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Protocol {
    Smb,
    Nfs,
    Webdav,
    Sftp,
    Ftp,
    /// Issue #199: S3-compatible storage.
    S3,
}

impl Protocol {
    pub fn parse(s: &str) -> Option<Self> {
        Some(match s.to_ascii_lowercase().as_str() {
            "smb" | "cifs" => Self::Smb,
            "nfs" => Self::Nfs,
            "webdav" | "dav" | "davs" | "http" | "https" => Self::Webdav,
            "sftp" | "ssh" => Self::Sftp,
            "ftp" => Self::Ftp,
            "s3" => Self::S3,
            _ => return None,
        })
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Smb => "smb",
            Self::Nfs => "nfs",
            Self::Webdav => "webdav",
            Self::Sftp => "sftp",
            Self::Ftp => "ftp",
            Self::S3 => "s3",
        }
    }
    pub fn default_port(self, tls: bool) -> u16 {
        match self {
            Self::Smb => 445,
            Self::Nfs => 2049,
            Self::Webdav if tls => 443,
            Self::Webdav => 80,
            Self::Sftp => 22,
            Self::Ftp => 21,
            Self::S3 if tls => 443,
            Self::S3 => 80,
        }
    }
}

/// How to reach a network source. Stored as JSON in `source.config_json`, except the password,
/// which lives in the OS keystore and is filled in at runtime.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteConfig {
    pub protocol: Protocol,
    pub host: String,
    #[serde(default)]
    pub port: Option<u16>,
    /// SMB: the share name. NFS: the export path. WebDAV, SFTP, FTP: a base path ("" = root).
    /// S3: the bucket, then the base folder's prefix (`media/Movies`).
    #[serde(default)]
    pub share: String,
    #[serde(default)]
    pub user: String,
    #[serde(skip)]
    pub password: String,
    /// WebDAV and S3 over HTTPS; FTP: FTPS (issue #197), explicit unless `implicit_tls`.
    #[serde(default)]
    pub tls: bool,
    /// FTPS: implicit (TLS from the first byte, port 990) instead of explicit (`AUTH TLS`).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub implicit_tls: bool,
    /// Issue #197: the SHA-256 fingerprint of a server certificate trusted for this share although
    /// the system does not trust it (FTPS, WebDAV over HTTPS).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cert_fingerprint: Option<String>,
    /// Issue #197: a CA certificate file (PEM) that signs the server's certificate.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ca_file: Option<String>,
    /// SFTP host key fingerprint, recorded on first connection (trust on first use).
    #[serde(default)]
    pub host_key: Option<String>,
    /// SFTP: a private key file (OpenSSH format) to log in with instead of a password; the
    /// `password` field then holds the key's passphrase, if it has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub key_file: Option<String>,
    /// Issue #200, SFTP: an OpenSSH user certificate for the key (`id_ed25519-cert.pub`). None:
    /// the one next to the key file (`<key_file>-cert.pub`) when there is one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ssh_cert: Option<String>,
    /// Issue #198, FTPS and WebDAV: a client certificate (mutual TLS), a PEM file with its key or
    /// a PKCS#12 file (`.p12`, `.pfx`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub client_cert: Option<String>,
    /// The client certificate's key, when a PEM certificate keeps it in a file of its own.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub client_key: Option<String>,
    /// The passphrase of the client certificate's key; in the keystore (`<credential>:cert`),
    /// filled in at runtime like the password.
    #[serde(skip)]
    pub client_passphrase: String,
    /// Issue #198, WebDAV: `password` holds an access token, sent as `Authorization: Bearer`.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub token: bool,
    /// Issue #199, S3: the region requests are signed for (`us-east-1` when none).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub region: Option<String>,
    /// S3: path-style addressing (`host/bucket/key`, most servers but AWS) instead of
    /// virtual-hosted (`bucket.host/key`).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub path_style: bool,
}

impl RemoteConfig {
    pub fn port(&self) -> u16 {
        self.port.unwrap_or_else(|| {
            if self.protocol == Protocol::Ftp && self.tls && self.implicit_tls {
                990
            } else {
                self.protocol.default_port(self.tls)
            }
        })
    }

    /// A display URL without credentials, e.g. `smb://nas/media`.
    pub fn display_url(&self) -> String {
        let port = self.port.map(|p| format!(":{p}")).unwrap_or_default();
        let scheme = match (self.protocol, self.tls) {
            (Protocol::Webdav, true) => "https",
            (Protocol::Webdav, false) => "http",
            (Protocol::Ftp, true) => "ftps",
            (p, _) => p.as_str(),
        };
        let share = self.share.trim_matches('/');
        format!("{scheme}://{}{port}/{share}", self.host)
    }
}

/// Connect to a network source and check that its root can be listed.
#[allow(unreachable_code)] // with no backend features every protocol is "not built in"
pub async fn connect(cfg: RemoteConfig) -> Result<Arc<dyn RemoteSource>> {
    let src: Arc<dyn RemoteSource> = match cfg.protocol {
        #[cfg(feature = "smb")]
        Protocol::Smb => Arc::new(crate::smb::SmbSource::new(cfg)),
        #[cfg(feature = "nfs")]
        Protocol::Nfs => Arc::new(crate::nfs::NfsSource::new(cfg)),
        #[cfg(feature = "webdav")]
        Protocol::Webdav => Arc::new(crate::webdav::WebdavSource::new(cfg)?),
        #[cfg(feature = "ftp")]
        Protocol::Ftp => Arc::new(crate::ftp::FtpSource::new(cfg)),
        #[cfg(feature = "s3")]
        Protocol::S3 => Arc::new(crate::s3::S3Source::new(cfg)?),
        #[allow(unreachable_patterns)]
        p => {
            return Err(VfsError::Unsupported(format!(
                "{} support is not built in",
                p.as_str()
            )));
        }
    };
    src.list(&VPath::new("/")).await?;
    Ok(src)
}

/// A network [`Source`] that may learn something worth persisting while connecting.
pub trait RemoteSource: Source {
    /// SFTP: the server's host key fingerprint seen on connection (to store for next time).
    fn host_key(&self) -> Option<String> {
        None
    }
}

/// `"/Movies/Alien (1979)"` -> `"Movies/Alien (1979)"`.
pub fn rel(path: &VPath) -> &str {
    path.as_str().trim_start_matches('/')
}

/// Join a base path and a source path into an absolute server path with `/` separators.
pub fn join(base: &str, path: &VPath) -> String {
    let base = base.trim_matches('/');
    let p = rel(path);
    match (base.is_empty(), p.is_empty()) {
        (true, true) => "/".into(),
        (true, false) => format!("/{p}"),
        (false, true) => format!("/{base}"),
        (false, false) => format!("/{base}/{p}"),
    }
}

/// Map an error message from a protocol library to a category, for libraries without typed
/// errors. Server status names are matched in upper case.
pub fn classify(msg: &str) -> fn(String) -> VfsError {
    // "STATUS_LOGON_FAILURE" and "Logon Failure" alike.
    let m = msg.to_ascii_uppercase().replace('_', " ");
    let any = |keys: &[&str]| keys.iter().any(|k| m.contains(k));
    if any(&[
        "READ-ONLY",
        "READ ONLY",
        "READONLY",
        "ROFS",
        "WRITE PROTECTED",
        "MEDIA WRITE",
    ]) {
        VfsError::ReadOnly
    } else if any(&[
        "LOGON FAILURE",
        "ACCESS DENIED",
        "AUTHENTICATION",
        "PERMISSION",
        "401",
        "530 ",
        "NOT LOGGED",
        "LOGIN",
        "WRONG PASSWORD",
        "AUTH",
    ]) {
        VfsError::Auth
    } else if any(&[
        "NOT FOUND",
        "NO SUCH",
        "NOENT",
        "404",
        "550 ",
        "DOES NOT EXIST",
        "BAD NETWORK NAME",
        "OBJECT NAME",
    ]) {
        VfsError::NotFound
    } else if any(&[
        "CONNECT",
        "REFUSED",
        "TIMED OUT",
        "TIMEOUT",
        "RESET",
        "BROKEN PIPE",
        "UNREACHABLE",
        // A switched-off NAS: the network answers that the host is gone (EHOSTUNREACH).
        "NO ROUTE",
        "HOST IS DOWN",
        "EOF",
        "DISCONNECT",
        "CLOSED",
        "NETWORK",
    ]) {
        VfsError::Unreachable
    } else {
        VfsError::Internal
    }
}

pub fn err(msg: impl std::fmt::Display) -> VfsError {
    let s = msg.to_string();
    classify(&s)(s)
}

/// A refusal while writing: the user may read here but not change anything.
pub fn write_err(e: VfsError) -> VfsError {
    match e {
        VfsError::Auth(m) => VfsError::ReadOnly(m),
        e => e,
    }
}

/// Worth reconnecting for: the connection itself failed, not the request.
pub fn retryable(e: &VfsError) -> bool {
    matches!(e, VfsError::Unreachable(_) | VfsError::Internal(_))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_switched_off_server_is_unreachable() {
        for m in [
            "Transport error: IO Error: No route to host (os error 113)",
            "Host is down (os error 112)",
            "Connection refused",
        ] {
            assert!(matches!(err(m), VfsError::Unreachable(_)), "{m}");
        }
    }

    #[test]
    fn paths_and_urls() {
        assert_eq!(join("", &VPath::new("/")), "/");
        assert_eq!(
            join("/media/", &VPath::new("/Movies/A.mkv")),
            "/media/Movies/A.mkv"
        );
        assert_eq!(join("media", &VPath::new("/")), "/media");
        let c = RemoteConfig {
            protocol: Protocol::Webdav,
            host: "nas".into(),
            port: Some(5006),
            share: "/video/".into(),
            user: "u".into(),
            password: "secret".into(),
            tls: true,
            host_key: None,
            key_file: None,
            ssh_cert: None,
            client_cert: None,
            client_key: None,
            client_passphrase: String::new(),
            token: false,
            region: None,
            path_style: false,
            implicit_tls: false,
            cert_fingerprint: None,
            ca_file: None,
        };
        assert_eq!(c.display_url(), "https://nas:5006/video");
        let json = serde_json::to_string(&c).unwrap();
        assert!(!json.contains("secret"), "passwords never serialise");
        assert!(matches!(
            classify("STATUS_LOGON_FAILURE")("x".into()),
            VfsError::Auth(_)
        ));
        assert!(matches!(
            classify("550 No such file")("x".into()),
            VfsError::NotFound(_)
        ));
        assert!(matches!(
            classify("Connection refused")("x".into()),
            VfsError::Unreachable(_)
        ));
    }
}
