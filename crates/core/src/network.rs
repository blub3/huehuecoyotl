//! M3: network sources (SPEC 6). Libraries on SMB, NFS, WebDAV, FTP and SFTP shares, their passwords
//! in the OS keystore, one live connection per source, offline tracking, the folder picker of
//! the "add network share" dialog, playback through `coyotl://` URLs and LAN discovery.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use huehuecoyotl_library::catalog;
use huehuecoyotl_library::jobs;
use huehuecoyotl_vfs::{
    MediaKind, Protocol, RemoteConfig, RemoteSource, Source, VPath, VfsError,
    find_sidecar_subtitles, media_kind, remote,
};
use serde::Deserialize;

use crate::library::{enqueue_scan, library_list};
use crate::{
    CResult, Core, CoreError, ErrorKind, Event, FsEntry, Inner, Ticket, lang, queries, secrets,
    sidecar,
};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);

/// What the "add network share" dialog sends: where the share is, which folder inside it to use
/// as the library, and a display name. The password travels separately.
#[derive(Clone, Debug, Deserialize)]
pub struct NetworkSpec {
    #[serde(flatten)]
    pub cfg: RemoteConfig,
    /// Folder inside the share ("" or "/" = the whole share).
    #[serde(default)]
    pub path: String,
    #[serde(default)]
    pub name: String,
    /// `video` (default) or `music` (2.0, SPEC 6).
    #[serde(default)]
    pub content: String,
    /// Issue #198: the passphrase of the client certificate's key, kept in the keystore like the
    /// password and never in the settings.
    #[serde(default)]
    pub client_passphrase: String,
}

impl NetworkSpec {
    pub fn parse(json: &str) -> CResult<Self> {
        let mut s: Self = serde_json::from_str(json).map_err(|e| {
            CoreError::new(
                ErrorKind::Unsupported,
                format!("invalid share settings: {e}"),
            )
        })?;
        s.cfg.host = s.cfg.host.trim().to_string();
        s.cfg.share = s.cfg.share.trim().trim_matches(['/', '\\']).to_string();
        if s.cfg.protocol == Protocol::Nfs && !s.cfg.share.is_empty() {
            s.cfg.share = format!("/{}", s.cfg.share); // an export path
        }
        s.cfg.user = s.cfg.user.trim().to_string();
        // Issue #198: files left empty are none; a token is for WebDAV only.
        for f in [
            &mut s.cfg.client_cert,
            &mut s.cfg.client_key,
            &mut s.cfg.ca_file,
            &mut s.cfg.ssh_cert,
        ] {
            *f = f
                .take()
                .map(|p| p.trim().to_string())
                .filter(|p| !p.is_empty());
        }
        if s.cfg.client_cert.is_none() {
            s.cfg.client_key = None;
        }
        // Issue #200: an OpenSSH certificate goes with an SFTP key.
        if s.cfg.protocol != Protocol::Sftp || s.cfg.key_file.is_none() {
            s.cfg.ssh_cert = None;
        }
        s.cfg.client_passphrase = std::mem::take(&mut s.client_passphrase);
        if s.cfg.protocol != Protocol::Webdav {
            s.cfg.token = false;
        }
        if s.cfg.token {
            s.cfg.user = String::new();
        }
        if s.cfg.host.is_empty() {
            return Err(CoreError::new(
                ErrorKind::Unsupported,
                "Please enter a server name or address.",
            ));
        }
        // Issue #199: a bucket and an access key ID; the region as given, none when empty.
        if s.cfg.protocol == Protocol::S3 {
            s.cfg.region = s
                .cfg
                .region
                .take()
                .map(|r| r.trim().to_string())
                .filter(|r| !r.is_empty());
            if s.cfg.share.is_empty() {
                return Err(CoreError::new(
                    ErrorKind::Unsupported,
                    "Please enter the bucket.",
                ));
            }
            if s.cfg.user.is_empty() {
                return Err(CoreError::new(
                    ErrorKind::Unsupported,
                    "Please enter the access key ID.",
                ));
            }
        } else {
            s.cfg.region = None;
            s.cfg.path_style = false;
        }
        if s.cfg.protocol == Protocol::Smb && s.cfg.share.is_empty() {
            return Err(CoreError::new(
                ErrorKind::Unsupported,
                "Please enter the name of the share.",
            ));
        }
        let p = s.path.trim().trim_matches('/');
        s.path = if p.is_empty() {
            String::new()
        } else {
            format!("/{p}")
        };
        Ok(s)
    }

    /// The configuration as stored in `source.config_json` (never with the password).
    pub fn config_json(&self) -> String {
        serde_json::to_string(&self.cfg).unwrap_or_default()
    }
}

/// Display URL of a stored network source, e.g. `smb://nas/media/Movies`.
pub(crate) fn display_url(kind: &str, config_json: &str, root: &str) -> String {
    if kind == "local" {
        return root.to_string();
    }
    match serde_json::from_str::<RemoteConfig>(config_json) {
        Ok(c) => format!("{}{}", c.display_url().trim_end_matches('/'), root),
        Err(_) => format!("{kind}://?"),
    }
}

/// The password and, for a client certificate, its passphrase, from the keystore (issue #198).
pub(crate) async fn load_secrets(cfg: &mut RemoteConfig, reference: String) -> CResult<()> {
    load_secrets_with_access(cfg, reference, secrets::KeychainAccess::Silent, None).await
}

pub(crate) async fn load_secrets_with_access(
    cfg: &mut RemoteConfig,
    reference: String,
    access: secrets::KeychainAccess,
    password: Option<String>,
) -> CResult<()> {
    if cfg.protocol == Protocol::Nfs {
        return Ok(());
    }
    let cert = cfg.client_cert.is_some();
    let (password, passphrase) = tokio::task::spawn_blocking(move || {
        let read = |reference: &str| {
            let result = secrets::load_password_with_access(reference, access);
            if cfg!(target_os = "macos") {
                result.map_err(|_| {
                    CoreError::new(ErrorKind::Auth, "Saved sign-in needs Keychain access. Use “Use Saved Sign-In…” in Sources or update the share’s password.")
                })
            } else {
                Ok(result.unwrap_or_default())
            }
        };
        let pass = if cert {
            read(&secrets::cert_ref(&reference))?
        } else {
            String::new()
        };
        let password = match password {
            Some(password) => password,
            None => read(&reference)?,
        };
        Ok::<_, CoreError>((password, pass))
    })
    .await
    .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))??;
    cfg.password = password;
    cfg.client_passphrase = passphrase;
    Ok(())
}

/// Store the passphrase of a share's client certificate next to its password (issue #198).
pub(crate) async fn store_passphrase(reference: String, passphrase: String) {
    let stored = tokio::task::spawn_blocking(move || {
        secrets::store_password(&secrets::cert_ref(&reference), &passphrase)
    })
    .await
    .unwrap_or(Ok(()));
    if let Err(w) = stored {
        tracing::warn!("{w}");
    }
}

fn timeout_err() -> CoreError {
    CoreError::new(ErrorKind::Unreachable, "The server did not answer in time.")
}

/// Issue #118: connect with these settings (the password included).
pub(crate) async fn connect_config(cfg: RemoteConfig) -> CResult<Arc<dyn RemoteSource>> {
    connect(cfg).await
}

async fn connect(cfg: RemoteConfig) -> CResult<Arc<dyn RemoteSource>> {
    let attempt = async move {
        match cfg.protocol {
            // SFTP lives in its own crate (russh), which the vfs crate cannot depend on.
            Protocol::Sftp => huehuecoyotl_vfs_sftp::connect(cfg).await,
            _ => remote::connect(cfg).await,
        }
    };
    match tokio::time::timeout(CONNECT_TIMEOUT, attempt).await {
        Ok(r) => Ok(r?),
        Err(_) => Err(timeout_err()),
    }
}

impl Inner {
    /// The live connection of network source `id`, connecting on first use. Marks the source
    /// offline or online as a side effect.
    pub(crate) async fn remote_source(self: &Arc<Self>, id: i64) -> CResult<Arc<dyn RemoteSource>> {
        if let Some(s) = self.remotes.lock().unwrap().get(&id) {
            return Ok(s.clone());
        }
        let row = self
            .lib
            .read(move |c| catalog::source(c, id))
            .await?
            .ok_or_else(|| CoreError::new(ErrorKind::NotFound, format!("source {id}")))?;
        // Issue #118: the folders of a share use one connection.
        if let Some(share) = row.share_id {
            let siblings = self
                .lib
                .read(move |c| huehuecoyotl_library::shares::folder_ids(c, share))
                .await?;
            if let Some(s) = self.share_connection(&siblings) {
                self.remotes.lock().unwrap().insert(id, s.clone());
                self.set_online(id, true);
                return Ok(s);
            }
        }
        let mut cfg: RemoteConfig = serde_json::from_str(&row.config_json).map_err(|e| {
            CoreError::new(ErrorKind::Internal, format!("source {id} settings: {e}"))
        })?;
        if let Some(r) = row.credential_ref.clone()
            && let Err(error) = load_secrets(&mut cfg, r).await
        {
            self.set_online(id, false);
            return Err(error);
        }
        let had_key = cfg.host_key.is_some();
        let res = connect(cfg.clone()).await;
        let src = match res {
            Ok(s) => s,
            Err(e) => {
                if matches!(e.kind, ErrorKind::Unreachable | ErrorKind::Auth) {
                    self.set_online(id, false);
                }
                return Err(e);
            }
        };
        // Trust on first use: remember the host key so a different server is refused later.
        if let (false, Some(k)) = (had_key, src.host_key()) {
            cfg.host_key = Some(k);
            let json = serde_json::to_string(&cfg).unwrap_or_default();
            let _ = self
                .lib
                .write(move |c| catalog::set_source_config(c, id, &json))
                .await;
        }
        self.remotes.lock().unwrap().insert(id, src.clone());
        self.set_online(id, true);
        // Issue #118: the share's own password worked: its folders' old entries can go.
        if let Some(share) = row.share_id
            && !cfg.password.is_empty()
        {
            self.share_connected(share).await;
        }
        Ok(src)
    }

    pub(crate) fn set_online(&self, id: i64, online: bool) {
        let changed = {
            let mut off = self.offline.lock().unwrap();
            if online {
                off.remove(&id)
            } else {
                off.insert(id)
            }
        };
        if changed {
            tracing::info!(source_id = id, online, "network source state changed");
            if !online {
                self.remotes.lock().unwrap().remove(&id);
                self.forget_archives(id);
            }
            // The Sources page re-reads its list on ScanState.
            self.sink.post(Event::ScanState {
                source_id: id,
                running: false,
                message: if online {
                    String::new()
                } else {
                    "The server cannot be reached.".into()
                },
            });
        }
    }

    pub(crate) fn forget_source(&self, id: i64) {
        self.remotes.lock().unwrap().remove(&id);
        self.offline.lock().unwrap().remove(&id);
    }

    /// The connection the dialog's folder picker uses, reused while the settings stay the same.
    pub(crate) async fn probe(
        &self,
        spec: &NetworkSpec,
        password: &str,
    ) -> CResult<Arc<dyn RemoteSource>> {
        let key = format!(
            "{}\u{0}{password}\u{0}{}",
            spec.config_json(),
            spec.cfg.client_passphrase
        );
        if let Some((k, s)) = self.probe.lock().unwrap().as_ref()
            && *k == key
        {
            return Ok(s.clone());
        }
        let mut cfg = spec.cfg.clone();
        cfg.password = password.to_string();
        let s = connect(cfg).await?;
        *self.probe.lock().unwrap() = Some((key, s.clone()));
        Ok(s)
    }
}

/// Resolve an existing catalog folder or the temporary connection from the share form.
async fn direct_source(
    inner: &Arc<Inner>,
    source_id: Option<i64>,
    spec_json: &str,
    password: &str,
    path: &str,
) -> CResult<(Arc<dyn Source>, VPath, VPath)> {
    let root = if let Some(id) = source_id {
        let row = inner.lib.read(move |c| catalog::source(c, id)).await?;
        let row = row.filter(|r| r.kind != "local").ok_or_else(|| {
            CoreError::new(
                ErrorKind::NotFound,
                "The network folder is no longer in the library.",
            )
        })?;
        VPath::new(format!(
            "/{}",
            row.root.unwrap_or_default().trim_matches('/')
        ))
    } else {
        VPath::new("/")
    };
    let requested = if path.is_empty() {
        root.clone()
    } else {
        VPath::new(path.trim_end_matches('/'))
    };
    let requested = if requested.as_str().is_empty() {
        VPath::new("/")
    } else {
        requested
    };
    let p = requested.as_str();
    if !p.starts_with('/')
        || p.split('/').any(|part| matches!(part, "." | ".."))
        || (root.as_str() != "/"
            && requested != root
            && !p
                .strip_prefix(root.as_str())
                .is_some_and(|s| s.starts_with('/')))
    {
        return Err(CoreError::new(
            ErrorKind::Unsupported,
            "Choose a path inside the network folder.",
        ));
    }

    let source: Arc<dyn Source> = if let Some(id) = source_id {
        inner.archive_source(id).await?
    } else {
        let spec = NetworkSpec::parse(spec_json)?;
        inner.probe(&spec, password).await?
    };
    Ok((source, requested, root))
}

fn network_entries(listing: Vec<huehuecoyotl_vfs::Entry>, include_audio: bool) -> Vec<FsEntry> {
    let mut entries: Vec<FsEntry> = listing
        .into_iter()
        .filter_map(|e| {
            let kind = media_kind(&e.name);
            (e.is_dir || kind == MediaKind::Video || (include_audio && kind == MediaKind::Audio))
                .then_some(FsEntry {
                    is_video: !e.is_dir && kind == MediaKind::Video,
                    name: e.name,
                    path: e.path.to_string(),
                    is_dir: e.is_dir,
                    size: e.size,
                    progress: 0.0,
                    watched: false,
                })
        })
        .collect();
    entries.sort_by_cached_key(|e| (!e.is_dir, e.name.to_lowercase()));
    entries
}

/// Every minute, try to reach network sources that are offline; once one answers again it is
/// marked online and rescanned, so changes made meanwhile show up.
pub(crate) fn spawn_reconnect(inner: &Arc<Inner>) {
    let weak = Arc::downgrade(inner);
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(Duration::from_secs(60)).await;
            let Some(inner) = weak.upgrade() else { return };
            let ids: Vec<i64> = inner.offline.lock().unwrap().iter().copied().collect();
            for id in ids {
                if inner.remote_source(id).await.is_ok() {
                    enqueue_scan(&inner, id, jobs::priority::BACKGROUND).await;
                }
            }
        }
    });
}

/// Prepare a file on a network source, or inside an archive, for playback.
pub(crate) async fn prepare_remote(
    inner: &Arc<Inner>,
    source_id: i64,
    path: &str,
    ticket_id: u64,
) -> CResult<Ticket> {
    // Issue #205: also a file inside an archive, on a share or on this computer.
    let src = inner.archive_source(source_id).await?;
    let vp = VPath::new(path);
    let entry = match src.stat(&vp).await {
        Err(VfsError::Unreachable(m)) => {
            inner.set_online(source_id, false);
            return Err(CoreError::new(ErrorKind::Unreachable, m));
        }
        r => r?,
    };
    let siblings = match vp.parent() {
        Some(dir) => src.list(&dir).await.unwrap_or_default(),
        None => vec![],
    };
    let subtitles = find_sidecar_subtitles(&entry.name, &siblings)
        .into_iter()
        .map(|e| {
            sidecar(
                &entry.name,
                &e.name,
                huehuecoyotl_stream::url(source_id, &e.path),
            )
        })
        .collect();
    let p = vp.to_string();
    let item_id = inner
        .lib
        .read(move |c| catalog::item_for_source_path(c, source_id, &p))
        .await?
        .ok_or_else(|| {
            CoreError::new(ErrorKind::NotFound, format!("{path} is not in the library"))
        })?;
    let (title, state, prefs) = inner
        .lib
        .read(move |c| {
            Ok((
                queries::item_title(c, item_id)?,
                queries::playstate(c, item_id)?,
                queries::track_pref(c, item_id)?,
            ))
        })
        .await?;
    inner.tickets.lock().unwrap().insert(ticket_id, item_id);
    let p3 = vp.to_string();
    if let Ok(Some(file)) = inner
        .lib
        .read(move |c| catalog::file_for_path(c, Some(source_id), &p3))
        .await
    {
        inner.ticket_files.lock().unwrap().insert(ticket_id, file);
    }
    // Issue #34: a version of another cut resumes from its own position.
    let file = inner.ticket_files.lock().unwrap().get(&ticket_id).copied();
    let resume_ms = match file {
        Some(f) => inner
            .lib
            .read(move |c| {
                let dur = catalog::file_duration_ms(c, f)?;
                queries::resume_for(c, item_id, f, dur)
            })
            .await
            .unwrap_or(if state.watched { 0 } else { state.position_ms }),
        None => {
            if state.watched {
                0
            } else {
                state.position_ms
            }
        }
    };
    Ok(Ticket {
        ticket: ticket_id,
        item_id,
        title: title.unwrap_or_else(|| entry.name.clone()),
        url: huehuecoyotl_stream::url(source_id, &vp),
        is_network: true,
        resume_ms,
        subtitles,
        audio_langs: lang::variants(&prefs.audio_lang),
        sub_langs: lang::variants(&prefs.sub_lang),
        prefs,
    })
}

/// A file server found on the local network.
#[derive(Clone, Debug, PartialEq)]
pub struct Discovered {
    pub name: String,
    pub protocol: String,
    pub host: String,
    pub port: u16,
    /// WebDAV over HTTPS.
    pub tls: bool,
}

const SERVICES: &[(&str, Protocol)] = &[
    ("_smb._tcp.local.", Protocol::Smb),
    ("_nfs._tcp.local.", Protocol::Nfs),
    ("_webdav._tcp.local.", Protocol::Webdav),
    ("_webdavs._tcp.local.", Protocol::Webdav),
    ("_ftp._tcp.local.", Protocol::Ftp),
    ("_sftp-ssh._tcp.local.", Protocol::Sftp),
];

/// Browse mDNS/DNS-SD for `secs` seconds. Blocking: run with `spawn_blocking`.
fn discover_blocking(secs: u64) -> Result<Vec<Discovered>, String> {
    use mdns_sd::{ServiceDaemon, ServiceEvent};
    let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
    let mut rxs = Vec::new();
    for (ty, p) in SERVICES {
        match daemon.browse(ty) {
            Ok(rx) => rxs.push((rx, *p)),
            Err(e) => tracing::warn!("mDNS browse {ty}: {e}"),
        }
    }
    let deadline = std::time::Instant::now() + Duration::from_secs(secs);
    let mut found: HashMap<(String, String), Discovered> = HashMap::new();
    while std::time::Instant::now() < deadline {
        let mut idle = true;
        for (rx, p) in &rxs {
            while let Ok(ev) = rx.try_recv() {
                idle = false;
                if let ServiceEvent::ServiceResolved(info) = ev {
                    let host = info
                        .get_addresses_v4()
                        .into_iter()
                        .next()
                        .map(|a| a.to_string())
                        .unwrap_or_else(|| info.get_hostname().trim_end_matches('.').to_string());
                    let name = info
                        .get_fullname()
                        .split("._")
                        .next()
                        .unwrap_or_default()
                        .to_string();
                    let tls = info.ty_domain.starts_with("_webdavs");
                    // One entry per announced service, even with several addresses.
                    found
                        .entry((
                            p.as_str().to_string() + if tls { "s" } else { "" },
                            name.clone(),
                        ))
                        .or_insert(Discovered {
                            name,
                            protocol: p.as_str().into(),
                            host,
                            port: info.get_port(),
                            tls,
                        });
                }
            }
        }
        if idle {
            std::thread::sleep(Duration::from_millis(100));
        }
    }
    let _ = daemon.shutdown();
    let mut v: Vec<_> = found.into_values().collect();
    v.sort_by(|a, b| (&a.name, &a.protocol).cmp(&(&b.name, &b.protocol)));
    Ok(v)
}

impl Core {
    /// Forget the temporary browser connection when its credentials are no longer in use.
    pub fn disconnect_network_browser(&self) {
        let _rt = self.rt.enter();
        self.inner.probe.lock().unwrap().take();
    }

    /// Browse audio, video and folders in a new connection or a saved network folder.
    pub fn browse_direct_network(
        &self,
        request_id: u64,
        source_id: Option<i64>,
        spec_json: &str,
        password: &str,
        path: &str,
    ) {
        let (spec_json, password, path) =
            (spec_json.to_owned(), password.to_owned(), path.to_owned());
        self.spawn(request_id, move |inner| async move {
            let (source, dir, root) =
                direct_source(&inner, source_id, &spec_json, &password, &path).await?;
            let listing = tokio::time::timeout(CONNECT_TIMEOUT, source.list(&dir))
                .await
                .map_err(|_| timeout_err())
                .and_then(|result| result.map_err(CoreError::from));
            if let (Some(id), Err(error)) = (source_id, &listing)
                && matches!(error.kind, ErrorKind::Unreachable | ErrorKind::Auth)
            {
                inner.set_online(id, false);
            }
            let parent = dir
                .parent()
                .filter(|_| dir != root)
                .map(|p| p.to_string())
                .unwrap_or_default();
            Ok(Event::Folder {
                request_id,
                path: dir.to_string(),
                parent,
                entries: network_entries(listing?, true),
            })
        });
    }

    /// Play a file selected in the network browser. A scanned file uses the usual catalog ticket;
    /// the temporary ticket otherwise holds the live connection without creating a catalog entry.
    pub fn open_direct_network(
        &self,
        request_id: u64,
        source_id: Option<i64>,
        spec_json: &str,
        password: &str,
        path: &str,
    ) {
        let ticket_id = self
            .next_ticket
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let (spec_json, password, path) =
            (spec_json.to_owned(), password.to_owned(), path.to_owned());
        self.spawn(request_id, move |inner| async move {
            let (source, path, _) =
                direct_source(&inner, source_id, &spec_json, &password, &path).await?;
            if let Some(id) = source_id {
                let p = path.to_string();
                if inner
                    .lib
                    .read(move |c| catalog::item_for_source_path(c, id, &p))
                    .await?
                    .is_some()
                {
                    let ticket = prepare_remote(&inner, id, path.as_str(), ticket_id).await?;
                    return Ok(Event::Playback { request_id, ticket });
                }
            }
            let entry = tokio::time::timeout(CONNECT_TIMEOUT, source.stat(&path))
                .await
                .map_err(|_| timeout_err())??;
            if entry.is_dir
                || !matches!(media_kind(&entry.name), MediaKind::Video | MediaKind::Audio)
            {
                return Err(CoreError::new(
                    ErrorKind::Unsupported,
                    "Choose an audio or video file.",
                ));
            }
            let stream_id = -i64::try_from(ticket_id).map_err(|_| {
                CoreError::new(ErrorKind::Internal, "Could not create a playback ticket.")
            })?;
            let siblings = match path.parent() {
                Some(dir) => tokio::time::timeout(CONNECT_TIMEOUT, source.list(&dir))
                    .await
                    .ok()
                    .and_then(Result::ok)
                    .unwrap_or_default(),
                None => vec![],
            };
            let subtitles = find_sidecar_subtitles(&entry.name, &siblings)
                .into_iter()
                .map(|e| {
                    sidecar(
                        &entry.name,
                        &e.name,
                        huehuecoyotl_stream::url(stream_id, &e.path),
                    )
                })
                .collect();
            inner
                .transient_streams
                .lock()
                .unwrap()
                .insert(ticket_id, source);
            Ok(Event::Playback {
                request_id,
                ticket: Ticket {
                    ticket: ticket_id,
                    title: entry.name,
                    url: huehuecoyotl_stream::url(stream_id, &path),
                    is_network: true,
                    subtitles,
                    ..Default::default()
                },
            })
        });
    }

    /// SFTP: the host key fingerprint of the server the dialog last connected to ("" for other
    /// protocols or before connecting), for the user to check before adding the library.
    pub fn network_host_key(&self) -> String {
        self.inner
            .probe
            .lock()
            .unwrap()
            .as_ref()
            .and_then(|(_, s)| s.host_key())
            .unwrap_or_default()
    }

    /// List a folder of a share that is not a library yet (the dialog's folder picker; listing
    /// "/" doubles as the connection test). Answers with a Folder event of sub-folders and
    /// videos, or a typed Error (wrong password, unreachable, no such share).
    pub fn browse_network(&self, request_id: u64, spec_json: &str, password: &str, path: &str) {
        let (spec_json, password, path) = (
            spec_json.to_string(),
            password.to_string(),
            path.to_string(),
        );
        self.spawn(request_id, move |inner| async move {
            let spec = NetworkSpec::parse(&spec_json)?;
            let src = inner.probe(&spec, &password).await?;
            let dir = VPath::new(if path.is_empty() { "/" } else { &path });
            let listing = match src.list(&dir).await {
                Ok(l) => l,
                Err(e) => {
                    inner.probe.lock().unwrap().take();
                    return Err(e.into());
                }
            };
            let parent = match dir.parent() {
                Some(p) if p != dir => p.to_string(),
                _ => String::new(),
            };
            Ok(Event::Folder {
                request_id,
                path: dir.to_string(),
                parent,
                entries: network_entries(listing, false),
            })
        });
    }

    /// Add a folder on a network share as a library: test the connection, store the password
    /// in the keystore, scan.
    pub fn add_network_library(&self, request_id: u64, spec_json: &str, password: &str) {
        let (spec_json, password) = (spec_json.to_string(), password.to_string());
        self.spawn(request_id, move |inner| async move {
            let spec = NetworkSpec::parse(&spec_json)?;
            let src = inner.probe(&spec, &password).await?;
            let root = VPath::new(if spec.path.is_empty() {
                "/"
            } else {
                &spec.path
            });
            let st = src.stat(&root).await?;
            if !st.is_dir {
                return Err(CoreError::new(
                    ErrorKind::Unsupported,
                    format!("{root} is not a folder"),
                ));
            }
            let mut cfg = spec.cfg.clone();
            if cfg.host_key.is_none() {
                cfg.host_key = src.host_key();
            }
            let json = serde_json::to_string(&cfg).unwrap_or_default();
            let name = if spec.name.trim().is_empty() {
                let last = spec.path.rsplit('/').find(|s| !s.is_empty());
                match last {
                    Some(l) => format!("{l} on {}", cfg.host),
                    None if !cfg.share.is_empty() => {
                        format!("{} on {}", cfg.share.trim_matches('/'), cfg.host)
                    }
                    None => cfg.host.clone(),
                }
            } else {
                spec.name.trim().to_string()
            };
            let (kind, root_s) = (cfg.protocol.as_str().to_string(), spec.path.clone());
            let content = crate::library::content_type(&spec.content);
            // Issue #118: the folder joins the share of these settings (created when new).
            let (share, id) = inner
                .lib
                .write(move |c| {
                    let (share, _) = huehuecoyotl_library::shares::find_or_create(c, &kind, &json)?;
                    let (id, _) = huehuecoyotl_library::shares::add_folder(
                        c, share, &root_s, content, &name,
                    )?;
                    Ok((share, id))
                })
                .await?;
            // The password that just worked is the share's.
            let reference = huehuecoyotl_library::shares::credential_ref(share);
            let warning =
                tokio::task::spawn_blocking(move || secrets::store_password(&reference, &password))
                    .await
                    .unwrap_or(Ok(()));
            if let Err(w) = warning {
                tracing::warn!("{w}");
            }
            if !spec.cfg.client_passphrase.is_empty() {
                let reference = huehuecoyotl_library::shares::credential_ref(share);
                store_passphrase(reference, spec.cfg.client_passphrase.clone()).await;
            }
            inner.remotes.lock().unwrap().insert(id, src);
            inner.probe.lock().unwrap().take();
            enqueue_scan(&inner, id, jobs::priority::USER).await;
            Ok(Event::Libraries {
                request_id,
                libraries: library_list(&inner).await?,
            })
        });
    }

    /// Look for file servers on the local network for a few seconds.
    pub fn discover(&self, request_id: u64) {
        self.spawn(request_id, move |_inner| async move {
            let devices = tokio::task::spawn_blocking(|| discover_blocking(3))
                .await
                .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))?
                .map_err(|e| CoreError::new(ErrorKind::Unsupported, e))?;
            Ok(Event::Discovered {
                request_id,
                devices,
            })
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spec_parsing() {
        let s = NetworkSpec::parse(
            r#"{"protocol":"smb","host":" nas ","share":"/media/","user":"me","path":"Movies/"}"#,
        )
        .unwrap();
        assert_eq!(
            (s.cfg.host.as_str(), s.cfg.share.as_str(), s.path.as_str()),
            ("nas", "media", "/Movies")
        );
        assert!(!s.config_json().contains("password"));
        let n = NetworkSpec::parse(r#"{"protocol":"nfs","host":"h","share":"srv/media"}"#).unwrap();
        assert_eq!(n.cfg.share, "/srv/media");
        assert!(NetworkSpec::parse(r#"{"protocol":"smb","host":"h"}"#).is_err());
        assert!(NetworkSpec::parse(r#"{"protocol":"gopher","host":"h"}"#).is_err());
        // Issue #199: S3 needs a bucket and an access key ID; the region is trimmed.
        let s3 = NetworkSpec::parse(
            r#"{"protocol":"s3","host":"h","share":"/b/media/","user":"k","region":" r ","path_style":true}"#,
        )
        .unwrap();
        assert_eq!(
            (
                s3.cfg.share.as_str(),
                s3.cfg.region.as_deref(),
                s3.cfg.path_style
            ),
            ("b/media", Some("r"), true)
        );
        assert!(NetworkSpec::parse(r#"{"protocol":"s3","host":"h","user":"k"}"#).is_err());
        assert!(NetworkSpec::parse(r#"{"protocol":"s3","host":"h","share":"b"}"#).is_err());
        // Issue #200: an OpenSSH certificate only with an SFTP key.
        let sftp = NetworkSpec::parse(
            r#"{"protocol":"sftp","host":"h","key_file":"k","ssh_cert":" k-cert.pub "}"#,
        )
        .unwrap();
        assert_eq!(sftp.cfg.ssh_cert.as_deref(), Some("k-cert.pub"));
        let no_key =
            NetworkSpec::parse(r#"{"protocol":"sftp","host":"h","ssh_cert":"c"}"#).unwrap();
        assert_eq!(no_key.cfg.ssh_cert, None);
        let dav = NetworkSpec::parse(
            r#"{"protocol":"webdav","host":"h","region":"r","path_style":true}"#,
        )
        .unwrap();
        assert_eq!((dav.cfg.region, dav.cfg.path_style), (None, false));
        assert_eq!(
            display_url("smb", &s.config_json(), "/Movies"),
            "smb://nas/media/Movies"
        );
    }
}
