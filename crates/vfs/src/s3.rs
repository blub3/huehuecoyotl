//! S3-compatible storage (issue #199, SPEC 6): AWS, MinIO, Garage, Ceph and NAS gateways.
//!
//! A share is a bucket on an endpoint (`host`, `port`, `tls`; 443 with HTTPS), with an optional
//! prefix as its base folder (`share` is `bucket/prefix`), a region (`us-east-1` when none is
//! given) and path-style or virtual-hosted addressing. The access key ID is the share's user;
//! the secret key is its password, kept in the keystore and never logged.
//!
//! Folders are `/`-delimited prefixes (`ListObjectsV2`); reads are ranged `GET`s, so seeking works
//! as on WebDAV. Writing (issue #151): a `PUT` up to [`PART_SIZE`], a multipart upload above it;
//! a folder is a zero-byte `name/` object; a rename is a copy and a delete, so it is not atomic
//! (see [`crate::write`]). Requests are signed with AWS Signature V4 ([`sigv4`]) on reqwest and
//! rustls, with the server-certificate trust and client certificates of issues #197 and #198.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use bytes::{Bytes, BytesMut};
use quick_xml::Reader;
use quick_xml::events::Event;
use reqwest::{Method, StatusCode, Url};

use crate::remote::{RemoteConfig, RemoteSource, rel};
use crate::{Caps, Chunks, Entry, Result, Source, VPath, VfsError};

/// Uploads larger than this go in parts of this size (S3 allows 5 MB to 5 GB per part).
/// The hidden marker that keeps an empty folder where `name/` cannot (see `create_dir`).
const KEEP: &str = ".keep";

pub const PART_SIZE: usize = 64 * 1024 * 1024;
/// Objects larger than this are copied in parts (`UploadPartCopy`): S3 copies at most 5 GB at
/// once.
const COPY_LIMIT: u64 = 5 * 1024 * 1024 * 1024;
const COPY_PART: u64 = 512 * 1024 * 1024;
/// The region when the share names none; most S3-compatible servers accept any.
pub const DEFAULT_REGION: &str = "us-east-1";

pub struct S3Source {
    cfg: RemoteConfig,
    http: reqwest::Client,
    bucket: String,
    /// The base folder's prefix: "" or `Movies/`.
    base: String,
    region: String,
}

/// An object or a folder in a listing: (name below the listed prefix, is folder, size, mtime).
type Listed = (String, bool, u64, i64);

impl S3Source {
    pub fn new(cfg: RemoteConfig) -> Result<Self> {
        crate::tls::install_provider();
        let share = cfg.share.trim_matches('/');
        let (bucket, prefix) = share.split_once('/').unwrap_or((share, ""));
        if bucket.is_empty() {
            return Err(VfsError::Unsupported("no bucket given".into()));
        }
        let prefix = prefix.trim_matches('/');
        let base = if prefix.is_empty() {
            String::new()
        } else {
            format!("{prefix}/")
        };
        let mut builder = reqwest::Client::builder();
        if cfg.tls {
            let config = crate::tls::client_config(&cfg)?;
            builder = builder.tls_backend_preconfigured((*config).clone());
        }
        let http = builder
            .user_agent(concat!("Huehuecoyotl/", env!("CARGO_PKG_VERSION")))
            .connect_timeout(Duration::from_secs(8))
            .timeout(Duration::from_secs(60))
            .pool_idle_timeout(Duration::from_secs(60))
            .build()
            .map_err(|e| VfsError::Internal(e.to_string()))?;
        let region = cfg
            .region
            .as_deref()
            .map(str::trim)
            .filter(|r| !r.is_empty())
            .unwrap_or(DEFAULT_REGION)
            .to_string();
        Ok(Self {
            bucket: bucket.to_string(),
            base,
            region,
            cfg,
            http,
        })
    }

    /// The object key of a path.
    fn key(&self, path: &VPath) -> String {
        format!("{}{}", self.base, rel(path))
    }

    /// The prefix that lists a folder: `base` + its path + `/` (only `base` at the top).
    fn dir_prefix(&self, dir: &VPath) -> String {
        let r = rel(dir).trim_end_matches('/');
        if r.is_empty() {
            self.base.clone()
        } else {
            format!("{}{r}/", self.base)
        }
    }

    /// `host[:port]` as the Host header carries it (no port when it is the scheme's own).
    fn authority(&self, bucket_host: bool) -> String {
        let host = if bucket_host {
            format!("{}.{}", self.bucket, self.cfg.host)
        } else {
            self.cfg.host.clone()
        };
        let default = if self.cfg.tls { 443 } else { 80 };
        match self.cfg.port() {
            p if p == default => host,
            p => format!("{host}:{p}"),
        }
    }

    /// Where a request goes: (URL, Host header, canonical path, canonical query), path-style
    /// (`host/bucket/key`) or virtual-hosted (`bucket.host/key`).
    fn target(
        &self,
        key: Option<&str>,
        query: &[(&str, String)],
    ) -> (String, String, String, String) {
        let virtual_host = !self.cfg.path_style;
        let authority = self.authority(virtual_host);
        let mut path = String::new();
        if !virtual_host {
            path.push('/');
            path.push_str(&sigv4::encode(&self.bucket, false));
        }
        path.push('/');
        if let Some(k) = key {
            path.push_str(&sigv4::encode(k, true));
        }
        let canonical_query = sigv4::canonical_query(query);
        let scheme = if self.cfg.tls { "https" } else { "http" };
        let mut url = format!("{scheme}://{authority}{path}");
        if !canonical_query.is_empty() {
            url.push('?');
            url.push_str(&canonical_query);
        }
        (url, authority, path, canonical_query)
    }

    /// Send a signed request for `key` (`None`: the bucket itself).
    async fn send(
        &self,
        method: Method,
        key: Option<&str>,
        query: &[(&str, String)],
        headers: &[(&str, String)],
        body: Option<Bytes>,
        timeout: Option<Duration>,
    ) -> Result<reqwest::Response> {
        let (url, authority, path, canonical_query) = self.target(key, query);
        let url =
            Url::parse(&url).map_err(|e| VfsError::Unsupported(format!("invalid address: {e}")))?;
        let payload = sigv4::hex_sha256(body.as_deref().unwrap_or(&[]));
        let date = sigv4::amz_date(SystemTime::now());
        let mut signed: Vec<(String, String)> = vec![
            ("host".into(), authority),
            ("x-amz-content-sha256".into(), payload.clone()),
            ("x-amz-date".into(), date.clone()),
        ];
        for (k, v) in headers {
            signed.push((k.to_ascii_lowercase(), v.clone()));
        }
        let auth = sigv4::Signer {
            access_key: &self.cfg.user,
            secret_key: &self.cfg.password,
            region: &self.region,
            service: "s3",
        }
        .authorization(
            method.as_str(),
            &path,
            &canonical_query,
            &signed,
            &payload,
            &date,
        );
        let rb_method = method.clone();
        let mut rb = self
            .http
            .request(method, url)
            .header("x-amz-content-sha256", payload)
            .header("x-amz-date", date)
            .header("Authorization", auth);
        for (k, v) in headers {
            rb = rb.header(*k, v);
        }
        // S3 wants the length of every upload, also an empty one.
        if matches!(rb_method, Method::PUT | Method::POST) {
            let len = body.as_ref().map_or(0, Bytes::len);
            rb = rb.header(reqwest::header::CONTENT_LENGTH, len);
        }
        if let Some(b) = body {
            rb = rb.body(b);
        }
        if let Some(t) = timeout {
            rb = rb.timeout(t);
        }
        rb.send().await.map_err(|e| self.transport(e))
    }

    /// A failed request: a refused certificate says so (issues #197, #198), else by its kind.
    fn transport(&self, e: reqwest::Error) -> VfsError {
        if self.cfg.tls {
            if e.is_connect()
                && let Some(p) = crate::tls::refused(&self.cfg.host, self.cfg.port())
            {
                return VfsError::Auth(p.message());
            }
            let mut text = String::new();
            let mut cause: Option<&dyn std::error::Error> = std::error::Error::source(&e);
            while let Some(c) = cause {
                text.push_str(": ");
                text.push_str(&c.to_string());
                cause = c.source();
            }
            if let Some(refused) = crate::tls::client_cert_refusal(
                &self.cfg.host,
                self.cfg.port(),
                self.cfg.client_cert.is_some(),
                &text,
            ) {
                return refused;
            }
        }
        let unreachable = e.is_connect() || e.is_timeout() || e.is_request();
        let msg = e.without_url().to_string();
        if unreachable {
            VfsError::Unreachable(msg)
        } else {
            crate::remote::err(msg)
        }
    }

    /// An error answer, read from its XML (`<Code>`, `<Message>`). `writing`: a refusal is
    /// read-only, not a login problem.
    async fn failed(
        &self,
        resp: reqwest::Response,
        what: &str,
        path: &str,
        writing: bool,
    ) -> VfsError {
        let status = resp.status();
        let body = resp.text().await.unwrap_or_default();
        let code = xml_text(&body, "Code").unwrap_or_default();
        let message = xml_text(&body, "Message").unwrap_or_default();
        failure(status, &code, &message, what, path, &self.bucket, writing)
    }

    /// One page of a listing below `prefix`, with `/` as delimiter unless `deep`.
    async fn list_page(
        &self,
        prefix: &str,
        token: Option<&str>,
        max: Option<u32>,
        deep: bool,
    ) -> Result<(Vec<Listed>, Option<String>)> {
        // Keys come URL-encoded, so any name survives the XML (rclone encodes them always).
        let mut q: Vec<(&str, String)> = vec![
            ("list-type", "2".into()),
            ("prefix", prefix.into()),
            ("encoding-type", "url".into()),
        ];
        if !deep {
            q.push(("delimiter", "/".into()));
        }
        if let Some(t) = token {
            q.push(("continuation-token", t.into()));
        }
        if let Some(m) = max {
            q.push(("max-keys", m.to_string()));
        }
        let resp = self.send(Method::GET, None, &q, &[], None, None).await?;
        if !resp.status().is_success() {
            return Err(self.failed(resp, "listing", prefix, false).await);
        }
        let xml = resp.text().await.map_err(|e| self.transport(e))?;
        parse_list(&xml, prefix)
    }

    async fn head(&self, key: &str) -> Result<Option<(u64, i64)>> {
        let resp = self
            .send(Method::HEAD, Some(key), &[], &[], None, None)
            .await?;
        match resp.status() {
            s if s.is_success() => {
                let h = resp.headers();
                let size = h
                    .get(reqwest::header::CONTENT_LENGTH)
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(0);
                let mtime = h
                    .get(reqwest::header::LAST_MODIFIED)
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| httpdate::parse_http_date(v).ok())
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map_or(0, |d| d.as_secs() as i64);
                Ok(Some((size, mtime)))
            }
            StatusCode::NOT_FOUND => Ok(None),
            StatusCode::FORBIDDEN | StatusCode::UNAUTHORIZED => Err(VfsError::Auth(format!(
                "HTTP {} for {key}; check the access key ID and secret key",
                resp.status()
            ))),
            s => Err(VfsError::Internal(format!("HEAD answered HTTP {s}"))),
        }
    }

    /// Whether anything lies below a folder's prefix.
    async fn dir_exists(&self, prefix: &str) -> Result<bool> {
        let (items, _) = self.list_page(prefix, None, Some(1), false).await?;
        Ok(!items.is_empty() || self.head(prefix).await?.is_some())
    }

    async fn put_object(&self, key: &str, body: Bytes, path: &VPath) -> Result<()> {
        let resp = self
            .send(
                Method::PUT,
                Some(key),
                &[],
                &[],
                Some(body),
                Some(Duration::from_secs(3600)),
            )
            .await?;
        if resp.status().is_success() {
            Ok(())
        } else {
            Err(self.failed(resp, "PUT", path.as_str(), true).await)
        }
    }

    async fn delete_object(&self, key: &str, path: &str) -> Result<()> {
        let resp = self
            .send(Method::DELETE, Some(key), &[], &[], None, None)
            .await?;
        if resp.status().is_success() || resp.status() == StatusCode::NOT_FOUND {
            Ok(())
        } else {
            Err(self.failed(resp, "DELETE", path, true).await)
        }
    }

    /// A multipart upload: started, its parts, then completed or aborted.
    async fn multipart_start(&self, key: &str, path: &VPath) -> Result<String> {
        let resp = self
            .send(
                Method::POST,
                Some(key),
                &[("uploads", String::new())],
                &[],
                None,
                None,
            )
            .await?;
        if !resp.status().is_success() {
            return Err(self
                .failed(resp, "starting the upload", path.as_str(), true)
                .await);
        }
        let xml = resp.text().await.map_err(|e| self.transport(e))?;
        xml_text(&xml, "UploadId")
            .ok_or_else(|| VfsError::Internal("the server gave no upload ID".into()))
    }

    async fn multipart_part(
        &self,
        key: &str,
        upload: &str,
        number: usize,
        body: Option<Bytes>,
        copy: Option<(String, String)>,
        path: &VPath,
    ) -> Result<String> {
        let q = [
            ("partNumber", number.to_string()),
            ("uploadId", upload.to_string()),
        ];
        let headers: Vec<(&str, String)> = match copy {
            Some((source, range)) => vec![
                ("x-amz-copy-source", source),
                ("x-amz-copy-source-range", range),
            ],
            None => Vec::new(),
        };
        let copying = !headers.is_empty();
        let resp = self
            .send(
                Method::PUT,
                Some(key),
                &q,
                &headers,
                body,
                Some(Duration::from_secs(3600)),
            )
            .await?;
        if !resp.status().is_success() {
            return Err(self
                .failed(resp, "uploading a part", path.as_str(), true)
                .await);
        }
        let header_etag = resp
            .headers()
            .get(reqwest::header::ETAG)
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let etag = if copying {
            let xml = resp.text().await.map_err(|e| self.transport(e))?;
            xml_text(&xml, "ETag").or(header_etag)
        } else {
            header_etag
        };
        etag.ok_or_else(|| VfsError::Internal("the server gave no part ETag".into()))
    }

    async fn multipart_complete(
        &self,
        key: &str,
        upload: &str,
        etags: &[String],
        path: &VPath,
    ) -> Result<()> {
        let mut xml = String::from("<CompleteMultipartUpload>");
        for (i, e) in etags.iter().enumerate() {
            xml.push_str(&format!(
                "<Part><PartNumber>{}</PartNumber><ETag>{}</ETag></Part>",
                i + 1,
                xml_escape(e)
            ));
        }
        xml.push_str("</CompleteMultipartUpload>");
        let resp = self
            .send(
                Method::POST,
                Some(key),
                &[("uploadId", upload.to_string())],
                &[("content-type", "application/xml".into())],
                Some(Bytes::from(xml)),
                Some(Duration::from_secs(3600)),
            )
            .await?;
        if !resp.status().is_success() {
            return Err(self
                .failed(resp, "completing the upload", path.as_str(), true)
                .await);
        }
        // A completion can fail with "200 OK" and an error in its body.
        let body = resp.text().await.map_err(|e| self.transport(e))?;
        if body.contains("<Error>") {
            let code = xml_text(&body, "Code").unwrap_or_default();
            return Err(VfsError::Internal(format!(
                "completing the upload of {path}: {code}"
            )));
        }
        Ok(())
    }

    async fn multipart_abort(&self, key: &str, upload: &str) {
        let _ = self
            .send(
                Method::DELETE,
                Some(key),
                &[("uploadId", upload.to_string())],
                &[],
                None,
                None,
            )
            .await;
    }

    /// Copy an object within the bucket, in parts above [`COPY_LIMIT`].
    async fn copy(&self, from: &str, to: &str, size: u64, path: &VPath) -> Result<()> {
        let source = format!(
            "/{}/{}",
            sigv4::encode(&self.bucket, false),
            sigv4::encode(from, true)
        );
        if size <= COPY_LIMIT {
            let resp = self
                .send(
                    Method::PUT,
                    Some(to),
                    &[],
                    &[("x-amz-copy-source", source)],
                    None,
                    Some(Duration::from_secs(3600)),
                )
                .await?;
            if !resp.status().is_success() {
                return Err(self.failed(resp, "copying", path.as_str(), true).await);
            }
            let body = resp.text().await.map_err(|e| self.transport(e))?;
            if body.contains("<Error>") {
                let code = xml_text(&body, "Code").unwrap_or_default();
                return Err(VfsError::Internal(format!("copying {path}: {code}")));
            }
            return Ok(());
        }
        let upload = self.multipart_start(to, path).await?;
        let parts = async {
            let mut etags = Vec::new();
            let mut at = 0;
            while at < size {
                let end = (at + COPY_PART).min(size) - 1;
                let range = format!("bytes={at}-{end}");
                etags.push(
                    self.multipart_part(
                        to,
                        &upload,
                        etags.len() + 1,
                        None,
                        Some((source.clone(), range)),
                        path,
                    )
                    .await?,
                );
                at = end + 1;
            }
            self.multipart_complete(to, &upload, &etags, path).await
        }
        .await;
        if parts.is_err() {
            self.multipart_abort(to, &upload).await;
        }
        parts
    }
}

/// An S3 error answer as a [`VfsError`].
fn failure(
    status: StatusCode,
    code: &str,
    message: &str,
    what: &str,
    path: &str,
    bucket: &str,
    writing: bool,
) -> VfsError {
    let detail = if message.is_empty() {
        format!("HTTP {status} {code}")
    } else {
        format!("{message} ({code})")
    };
    match (status, code) {
        (_, "SignatureDoesNotMatch") => VfsError::Auth(format!(
            "the secret key does not match the access key ID: {detail}"
        )),
        (_, "InvalidAccessKeyId") => VfsError::Auth(format!(
            "the server does not know this access key ID: {detail}"
        )),
        (_, "NoSuchBucket") => VfsError::NotFound(format!("bucket {bucket}: {detail}")),
        (_, "NoSuchKey") | (StatusCode::NOT_FOUND, _) => VfsError::NotFound(path.to_string()),
        (StatusCode::FORBIDDEN, _) | (StatusCode::METHOD_NOT_ALLOWED, _) if writing => {
            VfsError::ReadOnly(format!("{path}: {detail}"))
        }
        (StatusCode::FORBIDDEN | StatusCode::UNAUTHORIZED, _) => VfsError::Auth(detail),
        _ => VfsError::Internal(format!("{what} {path}: {detail}")),
    }
}

/// The text an event adds: text, or an entity (`&amp;`, `&#233;`), which quick-xml hands over
/// as an event of its own.
fn text_of(ev: &Event) -> Option<String> {
    match ev {
        Event::Text(t) => Some(
            quick_xml::escape::unescape(t.as_ref())
                .map_or_else(|_| t.as_ref().to_string(), |c| c.into_owned()),
        ),
        Event::CData(t) => Some(t.as_ref().to_string()),
        Event::GeneralRef(r) => match r.resolve_char_ref() {
            Ok(Some(c)) => Some(c.to_string()),
            _ => quick_xml::escape::resolve_predefined_entity(r.as_ref()).map(str::to_string),
        },
        _ => None,
    }
}

/// The text of the first `<name>` element.
fn xml_text(xml: &str, name: &str) -> Option<String> {
    let mut r = Reader::from_str(xml);
    let mut text: Option<String> = None;
    loop {
        let ev = r.read_event().ok()?;
        match &ev {
            Event::Start(e) if text.is_none() && e.local_name().as_ref() == name => {
                text = Some(String::new())
            }
            Event::End(_) if text.is_some() => return text,
            Event::Eof => return None,
            _ => {
                if let (Some(t), Some(more)) = (text.as_mut(), text_of(&ev)) {
                    t.push_str(&more);
                }
            }
        }
    }
}

fn xml_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

/// The objects and folders of a `ListObjectsV2` answer, with their names below `prefix`, and
/// the token of the next page.
fn parse_list(xml: &str, prefix: &str) -> Result<(Vec<Listed>, Option<String>)> {
    let mut r = Reader::from_str(xml);
    let mut out = Vec::new();
    let mut next = None;
    let mut truncated = false;
    let mut encoded = false;
    // (key as sent, is folder, size, mtime)
    let mut raw: Vec<(String, bool, u64, i64)> = Vec::new();
    let mut stack: Vec<String> = Vec::new();
    let (mut key, mut sizes, mut times) = (String::new(), String::new(), String::new());
    loop {
        let ev = r
            .read_event()
            .map_err(|e| VfsError::Internal(format!("S3 listing XML: {e}")))?;
        match &ev {
            Event::Start(e) => {
                let name = e.local_name().as_ref().to_string();
                if name == "Contents" || name == "CommonPrefixes" {
                    key.clear();
                    sizes.clear();
                    times.clear();
                }
                stack.push(name);
            }
            Event::Text(_) | Event::GeneralRef(_) | Event::CData(_) => {
                let text = text_of(&ev).unwrap_or_default();
                let parent = stack.len().checked_sub(2).map(|i| stack[i].as_str());
                match (parent, stack.last().map(String::as_str)) {
                    (Some("Contents") | Some("CommonPrefixes"), Some("Key") | Some("Prefix")) => {
                        key.push_str(&text);
                    }
                    (Some("Contents"), Some("Size")) => sizes.push_str(&text),
                    (Some("Contents"), Some("LastModified")) => times.push_str(&text),
                    (_, Some("NextContinuationToken")) => {
                        next.get_or_insert_with(String::new).push_str(&text)
                    }
                    (_, Some("IsTruncated")) => truncated = text.trim() == "true",
                    (_, Some("EncodingType")) => encoded = text.trim() == "url",
                    _ => {}
                }
            }
            Event::End(e) => {
                let name = e.local_name();
                let is_dir = name.as_ref() == "CommonPrefixes";
                if name.as_ref() == "Contents" || is_dir {
                    let size = sizes.trim().parse().unwrap_or(0);
                    raw.push((key.clone(), is_dir, size, iso_time(times.trim())));
                }
                stack.pop();
            }
            Event::Eof => break,
            _ => {}
        }
    }
    for (key, is_dir, size, mtime) in raw {
        let key = if encoded { url_decode(&key) } else { key };
        let Some(below) = key.strip_prefix(prefix) else {
            continue;
        };
        let below = below.trim_end_matches('/');
        // The folder's own marker is not an entry of it.
        if !below.is_empty() {
            out.push((below.to_string(), is_dir || key.ends_with('/'), size, mtime));
        }
    }
    let next = if truncated { next } else { None };
    Ok((out, next))
}

/// A key of a listing with `encoding-type=url`: `+` is a space, `%XX` a byte.
fn url_decode(s: &str) -> String {
    percent_encoding::percent_decode_str(&s.replace('+', " "))
        .decode_utf8_lossy()
        .into_owned()
}

/// `2026-11-11T04:42:31.000Z` as seconds since the Unix epoch (0 when unreadable).
fn iso_time(s: &str) -> i64 {
    let n = |a: usize, b: usize| -> Option<i64> { s.get(a..b)?.parse().ok() };
    let read = || -> Option<i64> {
        let days = sigv4::days_from_civil(n(0, 4)?, n(5, 7)?, n(8, 10)?);
        Some(days * 86_400 + n(11, 13)? * 3600 + n(14, 16)? * 60 + n(17, 19)?)
    };
    read().unwrap_or(0)
}

#[async_trait]
impl Source for S3Source {
    async fn list(&self, dir: &VPath) -> Result<Vec<Entry>> {
        let prefix = self.dir_prefix(dir);
        let mut out: Vec<Entry> = Vec::new();
        let mut token: Option<String> = None;
        loop {
            let (items, next) = self
                .list_page(&prefix, token.as_deref(), None, false)
                .await?;
            for (name, is_dir, size, mtime) in items {
                if name.contains('/') || name.starts_with('.') {
                    continue;
                }
                // A folder with a marker object shows up twice.
                if out.iter().any(|e| e.name == name && e.is_dir == is_dir) {
                    continue;
                }
                out.push(Entry {
                    path: dir.join(&name),
                    name,
                    is_dir,
                    size: if is_dir { 0 } else { size },
                    mtime,
                });
            }
            match next {
                Some(t) => token = Some(t),
                None => break,
            }
        }
        if out.is_empty() && !rel(dir).is_empty() && !self.dir_exists(&prefix).await? {
            return Err(VfsError::NotFound(dir.to_string()));
        }
        Ok(out)
    }

    async fn stat(&self, path: &VPath) -> Result<Entry> {
        let entry = |is_dir, size, mtime| Entry {
            path: path.clone(),
            name: path.file_name().to_string(),
            is_dir,
            size,
            mtime,
        };
        if rel(path).is_empty() {
            return Ok(entry(true, 0, 0));
        }
        if let Some((size, mtime)) = self.head(&self.key(path)).await? {
            return Ok(entry(false, size, mtime));
        }
        if self.dir_exists(&self.dir_prefix(path)).await? {
            return Ok(entry(true, 0, 0));
        }
        Err(VfsError::NotFound(path.to_string()))
    }

    async fn size_of(&self, path: &VPath) -> Result<u64> {
        self.head(&self.key(path))
            .await?
            .map(|(size, _)| size)
            .ok_or_else(|| VfsError::NotFound(path.to_string()))
    }

    async fn read_at(&self, path: &VPath, offset: u64, len: u32) -> Result<Bytes> {
        if len == 0 {
            return Ok(Bytes::new());
        }
        let end = offset + u64::from(len) - 1;
        let resp = self
            .send(
                Method::GET,
                Some(&self.key(path)),
                &[],
                &[("range", format!("bytes={offset}-{end}"))],
                None,
                None,
            )
            .await?;
        // Some servers (rclone) answer a range with 200 and a Content-Range.
        let ranged = resp.headers().contains_key(reqwest::header::CONTENT_RANGE);
        match resp.status() {
            StatusCode::PARTIAL_CONTENT => resp.bytes().await.map_err(|e| self.transport(e)),
            StatusCode::OK if ranged => resp.bytes().await.map_err(|e| self.transport(e)),
            StatusCode::RANGE_NOT_SATISFIABLE => Ok(Bytes::new()),
            StatusCode::OK if offset == 0 => {
                let b = resp.bytes().await.map_err(|e| self.transport(e))?;
                Ok(b.slice(..b.len().min(len as usize)))
            }
            StatusCode::OK => Err(VfsError::Unsupported(
                "the S3 server does not support range requests".into(),
            )),
            _ => Err(self.failed(resp, "GET", path.as_str(), false).await),
        }
    }

    async fn put(&self, path: &VPath, mut data: Chunks) -> Result<u64> {
        let key = self.key(path);
        let mut buf = BytesMut::new();
        let mut total = 0u64;
        let mut upload: Option<String> = None;
        let mut etags: Vec<String> = Vec::new();
        let result = async {
            while let Some(chunk) = data.recv().await {
                let chunk = chunk?;
                total += chunk.len() as u64;
                buf.extend_from_slice(&chunk);
                while buf.len() >= PART_SIZE {
                    if upload.is_none() {
                        upload = Some(self.multipart_start(&key, path).await?);
                    }
                    let part = buf.split_to(PART_SIZE).freeze();
                    let id = upload.as_deref().expect("started");
                    etags.push(
                        self.multipart_part(&key, id, etags.len() + 1, Some(part), None, path)
                            .await?,
                    );
                }
            }
            match upload.as_deref() {
                None => self.put_object(&key, buf.split().freeze(), path).await?,
                Some(id) => {
                    if !buf.is_empty() {
                        let last = buf.split().freeze();
                        etags.push(
                            self.multipart_part(&key, id, etags.len() + 1, Some(last), None, path)
                                .await?,
                        );
                    }
                    self.multipart_complete(&key, id, &etags, path).await?;
                }
            }
            Ok(total)
        }
        .await;
        if result.is_err()
            && let Some(id) = upload.as_deref()
        {
            self.multipart_abort(&key, id).await;
        }
        result
    }

    /// S3 has no folders: a folder exists while keys start with its prefix. An empty one is kept
    /// by the usual marker object `name/`. Servers that store objects as files (rclone's local
    /// backend) turn that marker into an empty file `name`, which then blocks the folder; there
    /// the marker goes inside as the hidden object `name/.keep` instead.
    async fn create_dir(&self, path: &VPath) -> Result<()> {
        let marker = self.dir_prefix(path);
        self.put_object(&marker, Bytes::new(), path).await?;
        let plain = marker.trim_end_matches('/');
        if self.head(plain).await?.is_some() {
            self.delete_object(plain, path.as_str()).await?;
            self.put_object(&format!("{marker}{KEEP}"), Bytes::new(), path)
                .await?;
        }
        Ok(())
    }

    /// A copy and a delete: not atomic on S3 (see [`crate::write`]).
    async fn rename(&self, from: &VPath, to: &VPath) -> Result<()> {
        let (src, dst) = (self.key(from), self.key(to));
        let size = self
            .head(&src)
            .await?
            .ok_or_else(|| VfsError::NotFound(from.to_string()))?
            .0;
        self.copy(&src, &dst, size, to).await?;
        self.delete_object(&src, from.as_str()).await
    }

    async fn remove(&self, path: &VPath) -> Result<()> {
        if self.head(&self.key(path)).await?.is_none() {
            return Err(VfsError::NotFound(path.to_string()));
        }
        self.delete_object(&self.key(path), path.as_str()).await
    }

    async fn remove_dir(&self, path: &VPath) -> Result<()> {
        let prefix = self.dir_prefix(path);
        let (items, _) = self.list_page(&prefix, None, Some(3), true).await?;
        if items
            .iter()
            .any(|(name, ..)| !name.is_empty() && name != KEEP)
        {
            return Err(VfsError::Unsupported(format!("{path} is not empty")));
        }
        // Whichever markers there are (a missing one is no error); a folder without one is
        // gone with its last file.
        for (name, ..) in &items {
            self.delete_object(&format!("{prefix}{name}"), path.as_str())
                .await?;
        }
        self.delete_object(&prefix, path.as_str()).await
    }

    fn capabilities(&self) -> Caps {
        Caps {
            range_reads: true,
            ..Default::default()
        }
    }
}

impl RemoteSource for S3Source {}

/// AWS Signature Version 4 (header signing), just what S3 needs.
pub mod sigv4 {
    use std::time::{SystemTime, UNIX_EPOCH};

    use hmac::{Hmac, KeyInit, Mac};
    use sha2::{Digest, Sha256};

    fn hex(b: &[u8]) -> String {
        b.iter().map(|x| format!("{x:02x}")).collect()
    }

    pub fn hex_sha256(data: &[u8]) -> String {
        hex(&Sha256::digest(data))
    }

    fn hmac(key: &[u8], data: &[u8]) -> Vec<u8> {
        let mut m = <Hmac<Sha256> as KeyInit>::new_from_slice(key).expect("any key length");
        m.update(data);
        m.finalize().into_bytes().to_vec()
    }

    /// URI-encode as SigV4 wants: unreserved characters stay, `/` stays when `keep_slash`.
    pub fn encode(s: &str, keep_slash: bool) -> String {
        let mut out = String::new();
        for b in s.bytes() {
            match b {
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                    out.push(b as char)
                }
                b'/' if keep_slash => out.push('/'),
                _ => out.push_str(&format!("%{b:02X}")),
            }
        }
        out
    }

    /// The canonical query string: names and values encoded, sorted by name, then value.
    pub fn canonical_query(query: &[(&str, String)]) -> String {
        let mut q: Vec<(String, String)> = query
            .iter()
            .map(|(k, v)| (encode(k, false), encode(v, false)))
            .collect();
        q.sort();
        q.iter()
            .map(|(k, v)| format!("{k}={v}"))
            .collect::<Vec<_>>()
            .join("&")
    }

    /// Days since 1970-01-01 of a civil date (Howard Hinnant's algorithm).
    pub fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
        let y = if m <= 2 { y - 1 } else { y };
        let era = y.div_euclid(400);
        let yoe = y - era * 400;
        let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        era * 146_097 + doe - 719_468
    }

    /// `20130524T000000Z` for a time.
    pub fn amz_date(t: SystemTime) -> String {
        let secs = t
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_secs() as i64);
        let (days, rest) = (secs.div_euclid(86_400), secs.rem_euclid(86_400));
        let z = days + 719_468;
        let era = z.div_euclid(146_097);
        let doe = z - era * 146_097;
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = if mp < 10 { mp + 3 } else { mp - 9 };
        let y = yoe + era * 400 + i64::from(m <= 2);
        format!(
            "{y:04}{m:02}{d:02}T{:02}{:02}{:02}Z",
            rest / 3600,
            rest % 3600 / 60,
            rest % 60
        )
    }

    pub struct Signer<'a> {
        pub access_key: &'a str,
        pub secret_key: &'a str,
        pub region: &'a str,
        pub service: &'a str,
    }

    impl Signer<'_> {
        /// The signing key of a day (`20130524`).
        pub fn signing_key(&self, day: &str) -> Vec<u8> {
            let k = hmac(
                format!("AWS4{}", self.secret_key).as_bytes(),
                day.as_bytes(),
            );
            let k = hmac(&k, self.region.as_bytes());
            let k = hmac(&k, self.service.as_bytes());
            hmac(&k, b"aws4_request")
        }

        /// The `Authorization` header for a request. `path` and `query` are as sent (already
        /// encoded); `headers` are every signed header, `host` included.
        pub fn authorization(
            &self,
            method: &str,
            path: &str,
            query: &str,
            headers: &[(String, String)],
            payload_hash: &str,
            date: &str,
        ) -> String {
            let mut h: Vec<(String, String)> = headers
                .iter()
                .map(|(k, v)| {
                    let v = v.split_whitespace().collect::<Vec<_>>().join(" ");
                    (k.to_ascii_lowercase(), v)
                })
                .collect();
            h.sort();
            let canonical_headers: String = h.iter().map(|(k, v)| format!("{k}:{v}\n")).collect();
            let signed = h
                .iter()
                .map(|(k, _)| k.as_str())
                .collect::<Vec<_>>()
                .join(";");
            let request =
                format!("{method}\n{path}\n{query}\n{canonical_headers}\n{signed}\n{payload_hash}");
            let day = &date[..8.min(date.len())];
            let scope = format!("{day}/{}/{}/aws4_request", self.region, self.service);
            let to_sign = format!(
                "AWS4-HMAC-SHA256\n{date}\n{scope}\n{}",
                hex_sha256(request.as_bytes())
            );
            let signature = hex(&hmac(&self.signing_key(day), to_sign.as_bytes()));
            format!(
                "AWS4-HMAC-SHA256 Credential={}/{scope}, SignedHeaders={signed}, Signature={signature}",
                self.access_key
            )
        }
    }
}

#[cfg(test)]
mod tests {
    use super::sigv4::*;
    use super::*;

    fn h(pairs: &[(&str, &str)]) -> Vec<(String, String)> {
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect()
    }

    fn signature(auth: &str) -> &str {
        auth.rsplit("Signature=").next().unwrap()
    }

    /// The examples of the S3 documentation ("Signature Calculations for the Authorization
    /// Header: Transferring Payload in a Single Chunk").
    #[test]
    fn s3_documentation_examples() {
        let s = Signer {
            access_key: "AKIAIOSFODNN7EXAMPLE",
            secret_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            region: "us-east-1",
            service: "s3",
        };
        let empty = hex_sha256(b"");
        assert_eq!(
            empty,
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        // GET Object with a range.
        let auth = s.authorization(
            "GET",
            "/test.txt",
            "",
            &h(&[
                ("host", "examplebucket.s3.amazonaws.com"),
                ("range", "bytes=0-9"),
                ("x-amz-content-sha256", &empty),
                ("x-amz-date", "20130524T000000Z"),
            ]),
            &empty,
            "20130524T000000Z",
        );
        assert!(auth.starts_with(
            "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, \
             SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
        ));
        assert_eq!(
            signature(&auth),
            "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
        );
        // GET Bucket (list objects).
        let query = canonical_query(&[("max-keys", "2".into()), ("prefix", "J".into())]);
        assert_eq!(query, "max-keys=2&prefix=J");
        let auth = s.authorization(
            "GET",
            "/",
            &query,
            &h(&[
                ("host", "examplebucket.s3.amazonaws.com"),
                ("x-amz-content-sha256", &empty),
                ("x-amz-date", "20130524T000000Z"),
            ]),
            &empty,
            "20130524T000000Z",
        );
        assert_eq!(
            signature(&auth),
            "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"
        );
    }

    /// `get-vanilla` of the AWS Signature Version 4 test suite.
    #[test]
    fn aws_test_suite_get_vanilla() {
        let s = Signer {
            access_key: "AKIDEXAMPLE",
            secret_key: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            region: "us-east-1",
            service: "service",
        };
        let auth = s.authorization(
            "GET",
            "/",
            "",
            &h(&[
                ("host", "example.amazonaws.com"),
                ("x-amz-date", "20150830T123600Z"),
            ]),
            &hex_sha256(b""),
            "20150830T123600Z",
        );
        assert_eq!(
            auth,
            "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, \
             SignedHeaders=host;x-amz-date, \
             Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"
        );
    }

    /// The signing key example of the AWS documentation ("Deriving the signing key").
    #[test]
    fn signing_key() {
        let s = Signer {
            access_key: "",
            secret_key: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            region: "us-east-1",
            service: "iam",
        };
        let k: String = s
            .signing_key("20120215")
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        assert_eq!(
            k,
            "f4780e2d9f65fa895f9c67b32ce1baf0b0d8a43505a000a1a9e090d414db404d"
        );
    }

    #[test]
    fn encoding_dates_and_times() {
        assert_eq!(
            encode("Movies/Alien (1979)/a+b.mkv", true),
            "Movies/Alien%20%281979%29/a%2Bb.mkv"
        );
        assert_eq!(encode("a/b", false), "a%2Fb");
        assert_eq!(encode("é", true), "%C3%A9");
        assert_eq!(
            amz_date(UNIX_EPOCH + std::time::Duration::from_secs(1_369_353_600)),
            "20130524T000000Z"
        );
        assert_eq!(
            amz_date(UNIX_EPOCH + std::time::Duration::from_secs(1_440_938_160)),
            "20150830T123600Z"
        );
        assert_eq!(iso_time("2013-05-24T00:00:00.000Z"), 1_369_353_600);
        assert_eq!(iso_time("nonsense"), 0);
    }

    #[test]
    fn addressing() {
        let mut cfg: RemoteConfig = serde_json::from_str(
            r#"{"protocol":"s3","host":"s3.eu-central-1.amazonaws.com","share":"media/Movies","tls":true}"#,
        )
        .unwrap();
        let s = S3Source::new(cfg.clone()).unwrap();
        assert_eq!(
            (s.bucket.as_str(), s.base.as_str(), s.region.as_str()),
            ("media", "Movies/", "us-east-1")
        );
        assert_eq!(
            s.key(&VPath::new("/Alien (1979)/a.mkv")),
            "Movies/Alien (1979)/a.mkv"
        );
        assert_eq!(s.dir_prefix(&VPath::new("/")), "Movies/");
        let (url, host, path, query) = s.target(
            Some("Movies/Alien (1979)/a.mkv"),
            &[("partNumber", "1".into())],
        );
        assert_eq!(
            url,
            "https://media.s3.eu-central-1.amazonaws.com/Movies/Alien%20%281979%29/a.mkv?partNumber=1"
        );
        assert_eq!(
            (host.as_str(), path.as_str(), query.as_str()),
            (
                "media.s3.eu-central-1.amazonaws.com",
                "/Movies/Alien%20%281979%29/a.mkv",
                "partNumber=1"
            )
        );
        cfg.path_style = true;
        cfg.tls = false;
        cfg.port = Some(9000);
        cfg.region = Some("garage".into());
        let s = S3Source::new(cfg).unwrap();
        assert_eq!(s.region, "garage");
        let (url, host, ..) = s.target(
            None,
            &[("list-type", "2".into()), ("delimiter", "/".into())],
        );
        assert_eq!(
            url,
            "http://s3.eu-central-1.amazonaws.com:9000/media/?delimiter=%2F&list-type=2"
        );
        assert_eq!(host, "s3.eu-central-1.amazonaws.com:9000");
    }

    #[test]
    fn listings() {
        let xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <Name>media</Name><Prefix>Movies/</Prefix><IsTruncated>true</IsTruncated>
  <NextContinuationToken>tok&amp;en</NextContinuationToken>
  <Contents><Key>Movies/</Key><Size>0</Size><LastModified>2013-05-24T00:00:00.000Z</LastModified></Contents>
  <Contents><Key>Movies/Heat &amp; Dust.mkv</Key><Size>1234</Size><LastModified>2013-05-24T00:00:00.000Z</LastModified></Contents>
  <CommonPrefixes><Prefix>Movies/Alien (1979)/</Prefix></CommonPrefixes>
</ListBucketResult>"#;
        let (items, next) = parse_list(xml, "Movies/").unwrap();
        assert_eq!(next.as_deref(), Some("tok&en"));
        assert_eq!(
            items,
            vec![
                ("Heat & Dust.mkv".to_string(), false, 1234, 1_369_353_600),
                ("Alien (1979)".to_string(), true, 0, 0),
            ]
        );
        let err = r#"<Error><Code>SignatureDoesNotMatch</Code><Message>The request signature we calculated does not match</Message></Error>"#;
        assert_eq!(
            xml_text(err, "Code").as_deref(),
            Some("SignatureDoesNotMatch")
        );
        // URL-encoded keys (rclone's always; folders without their final `/`).
        let xml = r#"<ListBucketResult><Prefix>Movies%2F</Prefix>
  <Contents><Key>Movies/a%2Bb+c.mkv</Key><Size>5</Size></Contents>
  <CommonPrefixes><Prefix>Movies/Alien+%281979%29</Prefix></CommonPrefixes>
  <EncodingType>url</EncodingType></ListBucketResult>"#;
        let (items, next) = parse_list(xml, "Movies/").unwrap();
        assert_eq!(next, None);
        assert_eq!(
            items,
            vec![
                ("a+b c.mkv".to_string(), false, 5, 0),
                ("Alien (1979)".to_string(), true, 0, 0)
            ]
        );
        let e = failure(
            StatusCode::FORBIDDEN,
            "SignatureDoesNotMatch",
            "x",
            "GET",
            "/",
            "media",
            false,
        );
        assert!(matches!(e, VfsError::Auth(m) if m.contains("secret key")));
        let e = failure(
            StatusCode::FORBIDDEN,
            "AccessDenied",
            "x",
            "PUT",
            "/a",
            "media",
            true,
        );
        assert!(matches!(e, VfsError::ReadOnly(_)));
        let e = failure(
            StatusCode::NOT_FOUND,
            "NoSuchBucket",
            "x",
            "GET",
            "/",
            "media",
            false,
        );
        assert!(matches!(e, VfsError::NotFound(m) if m.contains("bucket media")));
    }
}
