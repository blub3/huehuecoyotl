//! The headless core (SPEC 2, principle 2). Every feature except video output is reachable
//! from here, by the Qt shell through the `cxx` bridge and by the CLI harness directly.
//!
//! Contract (SPEC 8): no call blocks; each request carries an id and its answer arrives as an
//! [`Event`] on the sink; change events carry ids, not payloads; every request can be
//! cancelled; errors carry an [`ErrorKind`]; panics never escape a task.

mod archives;
mod artist_artwork;
mod books;
mod books_matching;
/// Issue #66: chapter navigation on a book's timeline, for the player (pure).
pub mod booktime {
    pub use huehuecoyotl_library::books::{end_of_chapter, next_chapter, previous_chapter};
}
pub mod diagnostics;
mod download;
mod extras;
mod imports;
mod kinds;
pub mod lang;
mod library;
mod managed;
mod matching;
mod music;
mod music_matching;
mod network;
mod open_artist;
mod playlists;
mod playqueue;
mod probe;
pub mod secrets;
mod shares;
mod tag_edit;
mod worker;

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, RwLock};

use huehuecoyotl_library::{DbError, Library, catalog, queries};
use huehuecoyotl_metadata::MetadataProvider;
use huehuecoyotl_metadata::music::MusicProvider;
use huehuecoyotl_vfs::{
    LocalSource, MediaKind, RemoteSource, Source, VPath, VfsError, find_sidecar_subtitles,
    media_kind,
};
use tokio::runtime::Runtime;
use tokio::sync::Notify;
use tokio::task::AbortHandle;

pub use download::{DownloadInfo, available_space, is_portal_path};
pub use huehuecoyotl_library::catalog::{CandidateRow, Detail, EpisodeRow, FileInfo, Summary};
pub use huehuecoyotl_library::copies::SaveInfo;
pub use network::{Discovered, NetworkSpec};
pub use queries::TrackPref;
use secrets::KeySource;

/// Issue #52: the `setting` key that holds when TMDB last accepted the key (Unix seconds).
const KEY_VALIDATED: &str = "tmdb_key_validated_at";
pub use worker::find_match;

#[derive(Clone, Debug, PartialEq)]
pub struct LibraryInfo {
    pub id: i64,
    /// `local`, `smb`, `nfs`, `webdav`, `ftp`, `sftp`.
    pub kind: String,
    pub name: String,
    /// Local folder, or a display URL without credentials (`smb://nas/media/Movies`).
    pub root: String,
    /// Network sources: false after the server cannot be reached or rejects sign-in.
    pub online: bool,
    /// A saved network source has not yet been reached in this session.
    pub connecting: bool,
    pub files: i64,
    pub last_scan_ms: i64,
    pub scanning: bool,
    /// `video` or `music` (2.0).
    pub content: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ReviewItem {
    pub item: Summary,
    pub candidates: Vec<CandidateRow>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ErrorKind {
    Auth,
    Unreachable,
    NotFound,
    Unsupported,
    Internal,
    /// Not enough free space on the drive a copy is written to (issue #3).
    NoSpace,
}

#[derive(Debug, thiserror::Error)]
#[error("{message}")]
pub struct CoreError {
    pub kind: ErrorKind,
    pub message: String,
}

impl CoreError {
    fn new(kind: ErrorKind, message: impl Into<String>) -> Self {
        Self {
            kind,
            message: message.into(),
        }
    }
}

impl From<VfsError> for CoreError {
    fn from(e: VfsError) -> Self {
        let kind = match e {
            VfsError::Auth(_) => ErrorKind::Auth,
            VfsError::Unreachable(_) => ErrorKind::Unreachable,
            VfsError::NotFound(_) => ErrorKind::NotFound,
            VfsError::Unsupported(_) => ErrorKind::Unsupported,
            VfsError::Internal(_) => ErrorKind::Internal,
            // Issue #151: until callers present them, reported as an unsupported action.
            VfsError::ReadOnly(_) | VfsError::Changed(_) => ErrorKind::Unsupported,
        };
        Self::new(kind, e.to_string())
    }
}

impl From<DbError> for CoreError {
    fn from(e: DbError) -> Self {
        Self::new(ErrorKind::Internal, e.to_string())
    }
}

type CResult<T> = Result<T, CoreError>;

/// Player states (SPEC 5.5). The numeric values cross the bridge.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PlayerState {
    Idle = 0,
    Opening = 1,
    Buffering = 2,
    Playing = 3,
    Paused = 4,
    Ended = 5,
    Error = 6,
}

impl PlayerState {
    pub fn from_u8(v: u8) -> Self {
        match v {
            1 => Self::Opening,
            2 => Self::Buffering,
            3 => Self::Playing,
            4 => Self::Paused,
            5 => Self::Ended,
            6 => Self::Error,
            _ => Self::Idle,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct FsEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub is_video: bool,
    pub size: u64,
    pub progress: f32,
    pub watched: bool,
}

/// A sidecar subtitle found next to the video.
#[derive(Clone, Debug, PartialEq, Default)]
pub struct Subtitle {
    pub url: String,
    /// Normalised language code (639-2/B), empty if the file name has none.
    pub lang: String,
    pub forced: bool,
}

#[derive(Clone, Debug, PartialEq, Default)]
pub struct Ticket {
    pub ticket: u64,
    pub item_id: i64,
    pub title: String,
    /// What mpv opens: a local path for local files, a `coyotl://` URL for network sources.
    pub url: String,
    pub is_network: bool,
    pub resume_ms: u64,
    pub subtitles: Vec<Subtitle>,
    pub prefs: TrackPref,
    /// Every spelling of the preferred languages, ready for mpv's alang/slang.
    pub audio_langs: Vec<String>,
    pub sub_langs: Vec<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct RecentItem {
    pub item_id: i64,
    pub title: String,
    pub path: String,
    pub poster: String,
    pub backdrop: String,
    pub position_ms: u64,
    pub duration_ms: u64,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    Folder {
        request_id: u64,
        path: String,
        parent: String,
        entries: Vec<FsEntry>,
    },
    Playback {
        request_id: u64,
        ticket: Ticket,
    },
    ContinueWatching {
        request_id: u64,
        items: Vec<RecentItem>,
    },
    /// Something about this item changed (play state, metadata). Re-query what you show.
    ItemChanged {
        item_id: i64,
    },
    /// One page of items (browse, search, recently added).
    Page {
        request_id: u64,
        total: u32,
        offset: u32,
        items: Vec<Summary>,
    },
    /// Issue #48: a page of a season's episodes (`Core::season_episodes`).
    Episodes {
        request_id: u64,
        total: u32,
        offset: u32,
        items: Vec<EpisodeRow>,
    },
    Detail {
        request_id: u64,
        detail: Box<Detail>,
    },
    Libraries {
        request_id: u64,
        libraries: Vec<LibraryInfo>,
    },
    Review {
        request_id: u64,
        items: Vec<ReviewItem>,
    },
    Candidates {
        request_id: u64,
        item_id: i64,
        candidates: Vec<CandidateRow>,
    },
    ScanState {
        source_id: i64,
        running: bool,
        message: String,
    },
    /// The library changed in bulk (scan or metadata). Grids re-query. Debounced.
    LibraryChanged {
        queued: i64,
        failed: i64,
    },
    /// File servers found on the local network.
    Discovered {
        request_id: u64,
        devices: Vec<Discovered>,
    },
    /// Issue #10: an album's or artist's page (`kind`: album, artist) as JSON
    /// (`huehuecoyotl_library::music::AlbumDetail`, `ArtistDetail`).
    MusicDetail {
        request_id: u64,
        kind: String,
        json: String,
    },
    /// Issue #11: whether music information is looked up online (MusicBrainz, Cover Art Archive).
    /// Issue #8: the play queue changed (JSON: count, position, shuffle, repeat, offset,
    /// entries).
    QueueChanged {
        request_id: u64,
        json: String,
    },
    /// Issue #8: what the music player loads (see `playqueue`).
    MusicTickets {
        json: String,
    },
    /// Issue #12: which optional music providers have a key (JSON: `fanarttv`, `theaudiodb` →
    /// none | keystore | session | rejected; `message`). Never the key.
    MusicKeys {
        request_id: u64,
        json: String,
    },
    MusicOnline {
        request_id: u64,
        online: bool,
    },
    KeyStatus {
        request_id: u64,
        has_key: bool,
        from_env: bool,
        message: String,
        /// Issue #52: keystore, environment, session, none or unavailable (secrets::key_state).
        state: String,
        /// When TMDB last accepted the key (Unix seconds, 0: never).
        validated_at: i64,
    },
    Error {
        request_id: u64,
        kind: ErrorKind,
        message: String,
    },
    /// The state of an item's saved copies (issue #4).
    SaveState {
        request_id: u64,
        item_id: i64,
        info: huehuecoyotl_library::copies::SaveInfo,
    },
    /// "Save as…" (issue #5) would overwrite these files; nothing was started.
    ExportConflict {
        request_id: u64,
        paths: Vec<String>,
    },
    /// Saved copies and exports (issue #3), with the space saved copies use.
    Downloads {
        request_id: u64,
        items: Vec<DownloadInfo>,
        used_bytes: u64,
        storage_dir: String,
    },
    /// One copied file moved on (at most twice a second while it runs), changed state
    /// (queued, running, paused, done, failed, outdated) or was removed (`removed`).
    /// `main_id` is the row the Downloads screen shows; subtitles and parts count towards it.
    DownloadProgress {
        id: i64,
        main_id: i64,
        item_id: i64,
        /// saved | export (issue #48: tiles show only saved copies' progress).
        kind: String,
        state: String,
        bytes_done: u64,
        size: u64,
        error_kind: String,
        error: String,
    },
}

pub trait EventSink: Send + Sync + 'static {
    fn post(&self, event: Event);
}

impl<F: Fn(Event) + Send + Sync + 'static> EventSink for F {
    fn post(&self, event: Event) {
        self(event)
    }
}

struct Inner {
    lib: Library,
    local: LocalSource,
    sink: Box<dyn EventSink>,
    tasks: Mutex<HashMap<u64, AbortHandle>>,
    tickets: Mutex<HashMap<u64, i64>>,
    /// The library file a ticket plays (issue #33: what mpv reports during playback fills in
    /// the file's technical details when the probe could not).
    ticket_files: Mutex<HashMap<u64, i64>>,
    // Direct playback before a folder is added to the catalog. Negative stream IDs
    // are reserved for these tickets.
    transient_streams: Mutex<HashMap<u64, Arc<dyn Source>>>,
    data_dir: PathBuf,
    /// BCP-47 UI language for metadata ("de-DE").
    language: String,
    provider: RwLock<Option<Arc<dyn MetadataProvider>>>,
    /// Issue #11: MusicBrainz and the Cover Art Archive; one client, so one rate limiter.
    music: RwLock<Arc<dyn MusicProvider>>,
    /// Issue #67: Open Library, or a test's provider.
    books: RwLock<Arc<dyn huehuecoyotl_metadata::books::BookProvider>>,
    key_source: Mutex<Option<KeySource>>,
    /// Issue #52: whether a keystore that keeps secrets is available (else why not), the time
    /// TMDB last accepted the key, and whether the start-up has looked for the key yet.
    keystore: Mutex<Result<(), String>>,
    key_validated_at: AtomicI64,
    key_loaded: tokio::sync::watch::Sender<bool>,
    /// Wakes the job workers: new work, a new key.
    wake: Notify,
    changed: AtomicBool,
    scanning: Mutex<HashSet<i64>>,
    /// Live connections of network sources, by source id.
    remotes: Mutex<HashMap<i64, Arc<dyn RemoteSource>>>,
    empty_share_remotes: Mutex<HashMap<i64, Arc<dyn RemoteSource>>>,
    /// Issue #205: each folder's source with its archives readable (`archives.rs`).
    archive_layers: Mutex<HashMap<i64, Arc<huehuecoyotl_vfs::ArchiveLayer>>>,
    offline: Mutex<HashSet<i64>>,
    /// Issue #150: why the library's move is paused, while it is.
    library_move_error: Mutex<Option<String>>,
    /// Issue #157: sources that refused a tag write, shown as read-only until the app restarts.
    read_only_sources: Mutex<HashSet<i64>>,
    tag_writes: tokio::sync::Mutex<()>,
    /// The "add network share" dialog's connection: (settings key, source).
    probe: Mutex<Option<(String, Arc<dyn RemoteSource>)>>,
    /// Issue #149: the last merge by hand, undoable for a short while.
    merge_undo: Mutex<Option<(huehuecoyotl_library::artists::Undo, std::time::Instant)>>,
    /// Read priorities per source (issue #3): playback before downloads and probes.
    gates: Mutex<HashMap<i64, Arc<download::Gate>>>,
    /// Pause and cancel of the copies that are running, by `local_copy` id.
    downloads: Mutex<HashMap<i64, Arc<download::Ctl>>>,
    /// Serialize copy commands because a show, season, and episode can address the same copies.
    download_commands: tokio::sync::Mutex<()>,
    /// macOS exports may replace only the destination the user confirmed.
    #[cfg(target_os = "macos")]
    export_replacements: Mutex<HashMap<i64, std::fs::Metadata>>,
    /// Issue #8: the play queue's task, its ticket numbers, and the tickets whose track was
    /// counted as played.
    queue_tx: Mutex<Option<tokio::sync::mpsc::UnboundedSender<(u64, playqueue::Op)>>>,
    music_ticket: AtomicU64,
    music_preload: bool,
    counted: Mutex<HashSet<u64>>,
    /// Issue #12: TheAudioDB and Fanart.tv, when the user entered keys.
    extras: RwLock<extras::Extras>,
    wikimedia: Option<huehuecoyotl_metadata::wikimedia::Wikimedia>,
    online_music_changed: tokio::sync::watch::Sender<()>,
    extras_loaded: tokio::sync::OnceCell<()>,
    artwork_download: tokio::sync::Mutex<()>,
}

impl Inner {
    fn provider(&self) -> Option<Arc<dyn MetadataProvider>> {
        self.provider.read().unwrap().clone()
    }

    fn set_provider(
        self: &Arc<Self>,
        p: Option<Arc<dyn MetadataProvider>>,
        src: Option<KeySource>,
    ) {
        let has = p.is_some();
        *self.provider.write().unwrap() = p;
        *self.key_source.lock().unwrap() = src;
        if has {
            let me = self.clone();
            tokio::spawn(async move {
                let _ = me
                    .lib
                    .write(|c| huehuecoyotl_library::jobs::wake(c, worker::META_KINDS))
                    .await;
                me.wake.notify_waiters();
            });
        }
    }

    /// TMDB said 401: drop the key so the UI asks for a new one.
    fn key_rejected(self: &Arc<Self>) {
        tracing::warn!("TMDB rejected the API key");
        *self.provider.write().unwrap() = None;
        self.sink
            .post(self.key_status_event(0, "TMDB rejected the stored API key.".into()));
    }

    fn key_status_event(&self, request_id: u64, message: String) -> Event {
        let has_key = self.provider().is_some();
        let src = if has_key {
            *self.key_source.lock().unwrap()
        } else {
            None
        };
        let keystore = self.keystore.lock().unwrap().clone();
        Event::KeyStatus {
            request_id,
            has_key,
            from_env: src == Some(KeySource::Environment),
            message,
            state: secrets::key_state(src, &keystore).to_string(),
            validated_at: self.key_validated_at.load(Ordering::Relaxed),
        }
    }

    /// Issue #52: TMDB accepted the key now (or, with `at` 0, the key is gone).
    async fn set_key_validated(self: &Arc<Self>, at: i64) {
        self.key_validated_at.store(at, Ordering::Relaxed);
        let value = (at > 0).then(|| at.to_string());
        let _ = self
            .lib
            .write(move |c| {
                huehuecoyotl_library::copies::set_setting(c, KEY_VALIDATED, value.as_deref())
            })
            .await;
    }

    /// Issue #52: look for the TMDB key once at start-up (before anything else waits on the
    /// network) and tell the UI what was found. Status requests wait for this.
    async fn load_key(self: &Arc<Self>) {
        let at = self
            .lib
            .read(|c| huehuecoyotl_library::copies::setting(c, KEY_VALIDATED))
            .await
            .ok()
            .flatten()
            .and_then(|v| v.parse().ok())
            .unwrap_or(0);
        self.key_validated_at.store(at, Ordering::Relaxed);
        let (load, keystore) = tokio::task::spawn_blocking(|| {
            let keystore = if std::env::var_os("COYOTL_DISABLE_KEYSTORE").is_some() {
                Ok(())
            } else {
                secrets::keystore_status()
            };
            (secrets::load_tmdb_key(), keystore)
        })
        .await
        .unwrap_or((secrets::KeyLoad::Absent, Ok(())));
        *self.keystore.lock().unwrap() = match &load {
            secrets::KeyLoad::Unavailable(why) => Err(why.clone()),
            _ => keystore,
        };
        if let secrets::KeyLoad::Found(key, src) = load {
            match huehuecoyotl_metadata::tmdb::Tmdb::new(key, self.language.clone()) {
                // A provider set meanwhile (tests, the CLI) wins over the keystore.
                Ok(t) if self.provider().is_none() => {
                    self.set_provider(Some(Arc::new(t)), Some(src))
                }
                Ok(_) => {}
                Err(e) => tracing::error!("TMDB client: {e}"),
            }
        }
        tracing::info!(
            state = secrets::key_state(
                *self.key_source.lock().unwrap(),
                &self.keystore.lock().unwrap()
            ),
            "TMDB key looked up"
        );
        self.key_loaded.send_replace(true);
        self.sink.post(self.key_status_event(0, String::new()));
    }

    /// Post a debounced LibraryChanged so grids re-query at most a few times per second.
    fn mark_changed(self: &Arc<Self>) {
        if self.changed.swap(true, Ordering::AcqRel) {
            return;
        }
        let me = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(std::time::Duration::from_millis(700)).await;
            me.changed.store(false, Ordering::Release);
            // Without a metadata key only scans can run; do not report waiting metadata work.
            let st = if me.provider().is_some() {
                me.lib.read(huehuecoyotl_library::jobs::stats).await
            } else {
                me.lib
                    .read(|c| huehuecoyotl_library::jobs::stats_for(c, worker::SCAN_KINDS))
                    .await
            }
            .unwrap_or_default();
            me.sink.post(Event::LibraryChanged {
                queued: st.queued + st.running,
                failed: st.failed,
            });
        });
    }
}

pub struct Core {
    rt: Runtime,
    inner: Arc<Inner>,
    next_ticket: AtomicU64,
}

/// Log to `<data_dir>/logs/coyotl.log`, rotated at 5 MiB with three old files kept (and to
/// stderr instead when `COYOTL_LOG_STDERR` is set). Safe to call more than once; only the first
/// call installs the subscriber.
pub fn init_logging(data_dir: &Path) {
    static ONCE: OnceLock<()> = OnceLock::new();
    ONCE.get_or_init(|| {
        let file = diagnostics::RotatingFile::open(&data_dir.join("logs"));
        let filter = tracing_subscriber::EnvFilter::try_from_env("COYOTL_LOG")
            .unwrap_or_else(|_| "info".into());
        let builder = tracing_subscriber::fmt()
            .with_env_filter(filter)
            .with_ansi(false);
        let _ = match (file, std::env::var_os("COYOTL_LOG_STDERR")) {
            (Ok(f), None) => builder.with_writer(Mutex::new(f)).try_init(),
            _ => builder.with_writer(std::io::stderr).try_init(),
        };
    });
}

impl Core {
    /// Open the core. `language` is the UI language as a BCP-47 tag ("de-DE"); metadata is
    /// requested in it with an English fallback.
    pub fn open(data_dir: &Path, language: &str, sink: impl EventSink) -> CResult<Self> {
        Self::open_with_music_preload(data_dir, language, sink, true)
    }

    /// Players that load each track individually can disable the gapless follower ticket.
    pub fn open_with_music_preload(
        data_dir: &Path,
        language: &str,
        sink: impl EventSink,
        music_preload: bool,
    ) -> CResult<Self> {
        Self::open_with_artist_sources(data_dir, language, sink, music_preload, false)
    }

    /// The Store channel uses key-free artist providers and ignores legacy provider credentials.
    pub fn open_app_store(data_dir: &Path, language: &str, sink: impl EventSink) -> CResult<Self> {
        Self::open_with_artist_sources(data_dir, language, sink, true, true)
    }

    fn open_with_artist_sources(
        data_dir: &Path,
        language: &str,
        sink: impl EventSink,
        music_preload: bool,
        store: bool,
    ) -> CResult<Self> {
        init_logging(data_dir);
        let lib = Library::open(&data_dir.join("library.db"))?;
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("coyotl-core")
            .enable_all()
            .build()
            .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))?;
        tracing::info!(version = env!("CARGO_PKG_VERSION"), data_dir = %data_dir.display(), "core opened");
        rt.block_on(lib.write(huehuecoyotl_library::music::reconcile_file_collaborations))?;
        let wikimedia = if store {
            rt.block_on(lib.write(open_artist::initialize))?;
            Some(
                huehuecoyotl_metadata::wikimedia::Wikimedia::new(env!("CARGO_PKG_VERSION"))
                    .map_err(|error| CoreError::new(ErrorKind::Internal, error.to_string()))?,
            )
        } else {
            None
        };
        let inner = Arc::new(Inner {
            lib,
            local: LocalSource,
            sink: Box::new(sink),
            tasks: Mutex::default(),
            tickets: Mutex::default(),
            ticket_files: Mutex::default(),
            transient_streams: Mutex::default(),
            data_dir: data_dir.to_path_buf(),
            language: if language.is_empty() {
                "en-US".into()
            } else {
                language.to_string()
            },
            provider: RwLock::new(None),
            music: RwLock::new(Arc::new(
                huehuecoyotl_metadata::musicbrainz::MusicBrainz::new(env!("CARGO_PKG_VERSION"))
                    .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))?,
            )),
            books: RwLock::new(Arc::new(
                huehuecoyotl_metadata::openlibrary::OpenLibrary::new(env!("CARGO_PKG_VERSION"))
                    .map_err(|e| CoreError::new(ErrorKind::Internal, e.to_string()))?,
            )),
            key_source: Mutex::new(None),
            keystore: Mutex::new(Ok(())),
            key_validated_at: AtomicI64::new(0),
            key_loaded: tokio::sync::watch::channel(false).0,
            wake: Notify::new(),
            changed: AtomicBool::new(false),
            scanning: Mutex::default(),
            remotes: Mutex::default(),
            empty_share_remotes: Mutex::default(),
            archive_layers: Mutex::default(),
            offline: Mutex::default(),
            library_move_error: Mutex::default(),
            read_only_sources: Mutex::default(),
            tag_writes: tokio::sync::Mutex::default(),
            probe: Mutex::default(),
            merge_undo: Mutex::default(),
            gates: Mutex::default(),
            downloads: Mutex::default(),
            download_commands: tokio::sync::Mutex::default(),
            #[cfg(target_os = "macos")]
            export_replacements: Mutex::default(),
            queue_tx: Mutex::default(),
            music_ticket: AtomicU64::new(playqueue::FIRST_MUSIC_TICKET),
            music_preload,
            counted: Mutex::default(),
            extras: RwLock::default(),
            wikimedia,
            online_music_changed: tokio::sync::watch::channel(()).0,
            extras_loaded: tokio::sync::OnceCell::new(),
            artwork_download: tokio::sync::Mutex::new(()),
        });
        // mpv's demuxer threads open coyotl:// URLs through this (SPEC 5.3).
        let weak = Arc::downgrade(&inner);
        huehuecoyotl_stream::set_resolver(Arc::new(move |id| {
            let inner = weak
                .upgrade()
                .ok_or_else(|| VfsError::Internal("core closed".into()))?;
            if id < 0 {
                return inner
                    .transient_streams
                    .lock()
                    .unwrap()
                    .get(&id.unsigned_abs())
                    .cloned()
                    .ok_or_else(|| VfsError::NotFound("the playback connection closed".into()));
            }
            // Issue #205: through the folder's archive layer, so files inside archives play,
            // also from folders on this computer.
            huehuecoyotl_stream::block_on(inner.archive_source(id))
                .map(|s| {
                    Arc::new(download::Prioritised::playback(s, inner.gate(id))) as Arc<dyn Source>
                })
                .map_err(|e| match e.kind {
                    ErrorKind::Auth => VfsError::Auth(e.message),
                    ErrorKind::Unreachable => VfsError::Unreachable(e.message),
                    ErrorKind::NotFound => VfsError::NotFound(e.message),
                    ErrorKind::Unsupported => VfsError::Unsupported(e.message),
                    ErrorKind::Internal | ErrorKind::NoSpace => VfsError::Internal(e.message),
                })
        }));
        // Offline copies: clean up after the last session (exports are forgotten) and queue
        // unfinished ones, before the first request can list them.
        rt.block_on(download::startup(&inner));
        let start = inner.clone();
        rt.spawn(async move {
            start.load_key().await;
            start.load_music_keys().await;
            // Artists not looked up at the optional providers yet (only with a key).
            extras::enqueue_artists(&start, &[]).await;
            // Crash-safe queue: running jobs from a previous session run again.
            let _ = start
                .lib
                .write(|c| huehuecoyotl_library::jobs::recover(c))
                .await;
            // Technical details of files not analysed yet (low priority, its own worker).
            probe::enqueue_unprobed(&start).await;
            // Larger grid thumbnails for libraries from before they existed (offline).
            worker::enqueue_tiers(
                &start,
                huehuecoyotl_library::jobs::priority::BACKGROUND,
                "tiers",
            )
            .await;
            // Catch up with changes made while the app was closed.
            if let Ok(libs) = start
                .lib
                .read(huehuecoyotl_library::catalog::libraries)
                .await
            {
                for l in libs {
                    library::enqueue_scan(
                        &start,
                        l.id,
                        huehuecoyotl_library::jobs::priority::BACKGROUND,
                    )
                    .await;
                }
            }
            // Issue #118: passwords of folders from before shares move to their share first.
            shares::move_passwords(&start).await;
            worker::spawn_workers(&start);
            // Issue #148: matched artists without MusicBrainz's spelling yet.
            music_matching::enqueue_artist_names(&start).await;
            // Issue #92: a library rematch waiting from the last session.
            matching::kick(&start).await;
            download::spawn_worker(&start);
            network::spawn_reconnect(&start);
        });
        Ok(Self {
            rt,
            inner,
            next_ticket: AtomicU64::new(1),
        })
    }

    /// Spawn a request. Its result (or error, including a panic) is posted to the sink,
    /// unless it was cancelled.
    fn spawn<F, Fut>(&self, request_id: u64, f: F)
    where
        F: FnOnce(Arc<Inner>) -> Fut,
        Fut: std::future::Future<Output = CResult<Event>> + Send + 'static,
    {
        let inner = self.inner.clone();
        let work = self.rt.spawn(f(inner.clone()));
        inner
            .tasks
            .lock()
            .unwrap()
            .insert(request_id, work.abort_handle());
        self.rt.spawn(async move {
            let res = work.await;
            inner.tasks.lock().unwrap().remove(&request_id);
            let ev = match res {
                Ok(Ok(ev)) => ev,
                Ok(Err(e)) => Event::Error {
                    request_id,
                    kind: e.kind,
                    message: e.message,
                },
                Err(j) if j.is_cancelled() => return,
                Err(j) => {
                    tracing::error!(request_id, "request panicked: {j}");
                    Event::Error {
                        request_id,
                        kind: ErrorKind::Internal,
                        message: "internal error".into(),
                    }
                }
            };
            inner.sink.post(ev);
        });
    }

    pub fn cancel(&self, request_id: u64) {
        if let Some(h) = self.inner.tasks.lock().unwrap().remove(&request_id) {
            h.abort();
        }
    }

    /// List a folder; an empty path lists the starting places (home, drives, mounts).
    pub fn browse(&self, request_id: u64, path: &str) {
        let path = path.to_string();
        self.spawn(request_id, move |inner| async move {
            if path.is_empty() {
                let entries = LocalSource::places()
                    .into_iter()
                    .map(|e| FsEntry {
                        name: e.name,
                        path: e.path.to_string(),
                        is_dir: true,
                        is_video: false,
                        size: 0,
                        progress: 0.0,
                        watched: false,
                    })
                    .collect();
                return Ok(Event::Folder {
                    request_id,
                    path,
                    parent: String::new(),
                    entries,
                });
            }
            let dir = VPath::new(&path);
            let listing = inner.local.list(&dir).await?;
            let dir_str = dir.to_string();
            let states = inner
                .lib
                .read(move |c| queries::local_states_in_dir(c, &dir_str))
                .await?;
            let entries = listing
                .into_iter()
                .filter(|e| e.is_dir || media_kind(&e.name) == MediaKind::Video)
                .map(|e| {
                    let st = states.get(e.path.as_str());
                    FsEntry {
                        progress: st.map_or(0.0, |s| s.progress()),
                        watched: st.is_some_and(|s| s.watched),
                        is_video: !e.is_dir,
                        name: e.name,
                        path: e.path.to_string(),
                        is_dir: e.is_dir,
                        size: e.size,
                    }
                })
                .collect();
            let parent = match dir.parent() {
                Some(p) if p != dir => p.to_string(),
                _ => String::new(),
            };
            Ok(Event::Folder {
                request_id,
                path: dir.to_string(),
                parent,
                entries,
            })
        });
    }

    /// Prepare a local file for playback: register it, find sidecar subtitles, and return
    /// the resume point and track preferences in a ticket.
    pub fn open_path(&self, request_id: u64, path: &str) {
        let path = path.to_string();
        let ticket_id = self.next_ticket.fetch_add(1, Ordering::Relaxed);
        self.spawn(request_id, move |inner| async move {
            let ticket = prepare_local(&inner, &path, ticket_id).await?;
            Ok(Event::Playback { request_id, ticket })
        });
    }

    /// Prepare a known item for playback. Shows and seasons play their next-up episode.
    /// Issue #34: play one version (file) of a movie or episode.
    pub fn open_item_file(&self, request_id: u64, item_id: i64, file_id: i64) {
        self.open_files(request_id, item_id, Some(file_id));
    }

    pub fn open_item(&self, request_id: u64, item_id: i64) {
        self.open_files(request_id, item_id, None);
    }

    fn open_files(&self, request_id: u64, item_id: i64, only: Option<i64>) {
        let ticket_id = self.next_ticket.fetch_add(1, Ordering::Relaxed);
        self.spawn(request_id, move |inner| async move {
            let ticket = prepare_item(&inner, item_id, only, ticket_id).await?;
            Ok(Event::Playback { request_id, ticket })
        });
    }

    /// Record playback progress for a ticket. Fire-and-forget; writes stay in call order.
    pub fn report_progress(
        &self,
        ticket: u64,
        position_ms: u64,
        duration_ms: u64,
        state: PlayerState,
    ) {
        let Some(item_id) = self.inner.tickets.lock().unwrap().get(&ticket).copied() else {
            tracing::warn!(ticket, "progress for unknown ticket");
            return;
        };
        if duration_ms == 0 && state != PlayerState::Ended {
            return; // nothing meaningful to store yet
        }
        let ended = state == PlayerState::Ended;
        // Issue #34: a known version keeps its own position when it is another cut.
        let file = self
            .inner
            .ticket_files
            .lock()
            .unwrap()
            .get(&ticket)
            .copied();
        // Queued from here, in call order, onto the single writer.
        let fut = self.inner.lib.submit(move |c| match file {
            Some(f) => {
                queries::save_version_progress(c, item_id, f, position_ms, duration_ms, ended)
            }
            None => queries::save_progress(c, item_id, position_ms, duration_ms, ended),
        });
        let sink_inner = self.inner.clone();
        self.rt.spawn(async move {
            match fut.await {
                Ok(_) => sink_inner.sink.post(Event::ItemChanged { item_id }),
                Err(e) => tracing::error!(item_id, "saving progress failed: {e}"),
            }
        });
        if ended {
            self.inner.tickets.lock().unwrap().remove(&ticket);
        }
    }

    /// Releases the bookkeeping for a player that has closed or skipped a ticket.
    pub fn release_playback_ticket(&self, ticket: u64) {
        self.inner.tickets.lock().unwrap().remove(&ticket);
        self.inner.ticket_files.lock().unwrap().remove(&ticket);
        let _rt = self.rt.enter();
        self.inner.transient_streams.lock().unwrap().remove(&ticket);
    }

    /// Wait for writes already submitted to the catalog, including the last
    /// playback checkpoint. Call from outside the core's runtime.
    pub fn flush_catalog(&self) -> CResult<()> {
        self.rt.block_on(self.inner.lib.write(|_| Ok(())))?;
        Ok(())
    }

    /// What mpv reports about the playing file (issue #33 fallback): stored as the file's
    /// technical details when it has none, or only an error or older mpv data.
    pub fn report_media_info(&self, ticket: u64, mpv_json: &str) {
        let Some(file_id) = self
            .inner
            .ticket_files
            .lock()
            .unwrap()
            .get(&ticket)
            .copied()
        else {
            return;
        };
        let Ok(v) = serde_json::from_str::<serde_json::Value>(mpv_json) else {
            return;
        };
        let inner = self.inner.clone();
        self.rt.spawn(async move {
            let r = inner
                .lib
                .write(move |c| {
                    let current = catalog::probe_json(c, file_id)?.and_then(|j| {
                        serde_json::from_str::<huehuecoyotl_probe::ProbeInfo>(&j).ok()
                    });
                    let replace = current.is_none_or(|p| p.error.is_some() || p.source == "mpv");
                    if !replace {
                        return Ok(None);
                    }
                    let info = huehuecoyotl_probe::from_mpv(&v);
                    let json = serde_json::to_string(&info).unwrap_or_default();
                    catalog::set_probe(c, file_id, &json)
                })
                .await;
            match r {
                Ok(Some(item_id)) => inner.sink.post(Event::ItemChanged { item_id }),
                Ok(None) => {}
                Err(e) => tracing::error!(file_id, "storing media info failed: {e}"),
            }
        });
    }

    pub fn set_track_pref(&self, ticket: u64, mut pref: TrackPref) {
        pref.audio_lang = lang::normalize(&pref.audio_lang);
        pref.sub_lang = lang::normalize(&pref.sub_lang);
        let Some(item_id) = self.inner.tickets.lock().unwrap().get(&ticket).copied() else {
            return;
        };
        let fut = self
            .inner
            .lib
            .submit(move |c| queries::set_track_pref(c, item_id, &pref));
        self.rt.spawn(async move {
            if let Err(e) = fut.await {
                tracing::error!(item_id, "saving track preference failed: {e}");
            }
        });
    }

    pub fn continue_watching(&self, request_id: u64, limit: u32) {
        self.spawn(request_id, move |inner| async move {
            let rows = inner
                .lib
                .read(move |c| queries::continue_watching(c, limit))
                .await?;
            let items = rows
                .into_iter()
                .map(|r| RecentItem {
                    item_id: r.item_id,
                    title: r.title,
                    path: r.path,
                    poster: r.poster,
                    backdrop: r.backdrop,
                    position_ms: r.state.position_ms,
                    duration_ms: r.state.duration_ms,
                })
                .collect();
            Ok(Event::ContinueWatching { request_id, items })
        });
    }

    /// Mark an item watched or unwatched; shows and seasons apply to all their episodes.
    pub fn set_watched(&self, item_id: i64, watched: bool) {
        let inner = self.inner.clone();
        let update = worker::set_watched_tree(&inner, item_id, watched);
        self.rt.spawn(async move {
            match update.await {
                Ok(()) => {
                    inner.sink.post(Event::ItemChanged { item_id });
                    inner.mark_changed();
                }
                Err(e) => tracing::error!(item_id, "set_watched failed: {e}"),
            }
        });
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        tracing::info!("core shutting down");
        // Network connections close from tasks on this runtime; drop them while it runs.
        let _rt = self.rt.enter();
        self.inner.archive_layers.lock().unwrap().clear();
        self.inner.remotes.lock().unwrap().clear();
        self.inner.transient_streams.lock().unwrap().clear();
        self.inner.probe.lock().unwrap().take();
    }
}

async fn prepare_local(inner: &Arc<Inner>, path: &str, ticket_id: u64) -> CResult<Ticket> {
    let vp = VPath::new(path);
    let entry = inner.local.stat(&vp).await?;
    if entry.is_dir {
        return Err(CoreError::new(
            ErrorKind::Unsupported,
            format!("{path} is a folder"),
        ));
    }
    let siblings = match vp.parent() {
        Some(dir) => inner.local.list(&dir).await.unwrap_or_default(),
        None => vec![],
    };
    let subtitles = find_sidecar_subtitles(&entry.name, &siblings)
        .into_iter()
        .map(|e| sidecar(&entry.name, &e.name, e.path.to_string()))
        .collect();
    let (p, size, mtime) = (vp.to_string(), entry.size, entry.mtime);
    let p2 = p.clone();
    let in_library = inner
        .lib
        .read(move |c| huehuecoyotl_library::catalog::library_item_for_path(c, &p2))
        .await?;
    let item_id = match in_library {
        Some(id) => id,
        None => {
            inner
                .lib
                .write(move |c| queries::ensure_local_video(c, &p, size, mtime))
                .await?
        }
    };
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
        .read(move |c| huehuecoyotl_library::catalog::file_for_path(c, None, &p3))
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
        url: vp.to_string(),
        is_network: false,
        resume_ms,
        subtitles,
        audio_langs: lang::variants(&prefs.audio_lang),
        sub_langs: lang::variants(&prefs.sub_lang),
        prefs,
    })
}

/// Prepare an item for playback: shows and seasons play their next-up episode; files on this
/// computer first, then saved copies, then network files (issue #4, #34: `only` one version).
/// Issue #8: the play queue prepares its tracks the same way.
pub(crate) async fn prepare_item(
    inner: &Arc<Inner>,
    item_id: i64,
    only: Option<i64>,
    ticket_id: u64,
) -> CResult<Ticket> {
    let files = inner
        .lib
        .read(move |c| {
            let mut id = item_id;
            if let Some(d) = huehuecoyotl_library::catalog::detail(c, item_id)?
                && let Some(n) = d.next_up
            {
                id = n.id;
            }
            let mut files = huehuecoyotl_library::catalog::playable_files(c, id)?;
            if let Some(f) = only {
                files.retain(|p| p.file_id == f);
            }
            // Issue #4: a complete, current saved copy plays instead of the network file.
            let mut out = Vec::new();
            for f in files {
                let saved = if !f.is_network {
                    None
                } else {
                    huehuecoyotl_library::copies::usable_path(c, f.file_id)?
                };
                out.push((f, saved, id));
            }
            // Files on this computer first, then saved copies, then network files.
            out.sort_by_key(|(f, saved, _)| (f.is_network, saved.is_none()));
            Ok(out)
        })
        .await?;
    let mut last = CoreError::new(ErrorKind::NotFound, format!("item {item_id} has no file"));
    let mut ticket = None;
    for (f, saved, played) in files {
        // A source marked offline is tried anyway: the user asked, and it may be back.
        if let Some(path) = saved
            && let Ok(ticket) = prepare_copy(inner, &path, played, f.file_id, ticket_id).await
        {
            return Ok(ticket);
        }
        let r = if f.kind == "local"
            && huehuecoyotl_vfs::archive::split_archive_path(&VPath::new(&f.path)).is_none()
        {
            prepare_local(inner, &f.path, ticket_id).await
        } else {
            network::prepare_remote(inner, f.source_id, &f.path, ticket_id).await
        };
        match r {
            Ok(t) => {
                ticket = Some(t);
                break;
            }
            Err(e) => last = e,
        }
    }
    ticket.ok_or(last)
}

/// Prepare a saved copy (issue #4) of a library file: a local file, but the item, its watch
/// state and its version's resume position are the library file's.
async fn prepare_copy(
    inner: &Arc<Inner>,
    path: &str,
    item_id: i64,
    file_id: i64,
    ticket_id: u64,
) -> CResult<Ticket> {
    let vp = VPath::new(path);
    let entry = inner.local.stat(&vp).await?;
    let siblings = match vp.parent() {
        Some(dir) => inner.local.list(&dir).await.unwrap_or_default(),
        None => vec![],
    };
    let subtitles = find_sidecar_subtitles(&entry.name, &siblings)
        .into_iter()
        .map(|e| sidecar(&entry.name, &e.name, e.path.to_string()))
        .collect();
    let (title, state, prefs, resume) = inner
        .lib
        .read(move |c| {
            let dur = catalog::file_duration_ms(c, file_id)?;
            Ok((
                queries::item_title(c, item_id)?,
                queries::playstate(c, item_id)?,
                queries::track_pref(c, item_id)?,
                queries::resume_for(c, item_id, file_id, dur),
            ))
        })
        .await?;
    inner.tickets.lock().unwrap().insert(ticket_id, item_id);
    inner
        .ticket_files
        .lock()
        .unwrap()
        .insert(ticket_id, file_id);
    let fallback = if state.watched { 0 } else { state.position_ms };
    Ok(Ticket {
        ticket: ticket_id,
        item_id,
        title: title.unwrap_or_else(|| entry.name.clone()),
        url: vp.to_string(),
        is_network: false,
        resume_ms: resume.unwrap_or(fallback),
        subtitles,
        audio_langs: lang::variants(&prefs.audio_lang),
        sub_langs: lang::variants(&prefs.sub_lang),
        prefs,
    })
}

/// `Movie.de.forced.srt` next to `Movie.mkv` -> German, forced.
fn sidecar(video: &str, sub: &str, url: String) -> Subtitle {
    let stem = video.rsplit_once('.').map_or(video, |(s, _)| s);
    let middle = sub.get(stem.len()..).unwrap_or("");
    let middle = middle.rsplit_once('.').map_or("", |(m, _)| m);
    let mut out = Subtitle {
        url,
        ..Default::default()
    };
    for tok in middle.split('.').filter(|t| !t.is_empty()) {
        let t = tok.to_ascii_lowercase();
        if t == "forced" {
            out.forced = true;
        } else if out.lang.is_empty() && lang::is_language(&t) {
            out.lang = lang::normalize(&t);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crossbeam_channel::{Receiver, unbounded};
    use std::time::Duration;

    fn core() -> (tempfile::TempDir, Core, Receiver<Event>) {
        // SAFETY: tests set this before opening a core; nothing reads it concurrently.
        unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
        let d = tempfile::tempdir().unwrap();
        let (tx, rx) = unbounded();
        let c = Core::open(&d.path().join("data"), "en-US", move |e| {
            let _ = tx.send(e);
        })
        .unwrap();
        (d, c, rx)
    }

    /// The next answer; the start-up's key lookup (issue #52) is not one.
    fn next(rx: &Receiver<Event>) -> Event {
        loop {
            match rx.recv_timeout(Duration::from_secs(5)).expect("event") {
                Event::KeyStatus { request_id: 0, .. } => continue,
                e => return e,
            }
        }
    }

    #[test]
    fn saves_network_mount_movie_and_plays_after_mount_disappears() {
        let (dir, core, rx) = core();
        let mount = dir.path().join("mount");
        std::fs::create_dir(&mount).unwrap();
        let original = mount.join("Offline Movie.mkv");
        std::fs::write(&original, b"offline movie fixture").unwrap();
        core.add_library(100, mount.to_str().unwrap(), "video");
        let source_id = loop {
            if let Event::ScanState {
                source_id,
                running: false,
                ..
            } = next(&rx)
            {
                break source_id;
            }
        };
        let path = original.to_string_lossy().into_owned();
        let item_id = core
            .rt
            .block_on(core.inner.lib.write(move |c| {
                huehuecoyotl_library::catalog::record_network_mount(c, source_id)?;
                huehuecoyotl_library::catalog::library_item_for_path(c, &path)
            }))
            .unwrap()
            .unwrap();

        core.save_item(101, item_id, 0);
        loop {
            match next(&rx) {
                Event::DownloadProgress {
                    id, main_id, state, ..
                } if id == main_id && state == "done" => break,
                Event::Error {
                    request_id: 101,
                    message,
                    ..
                } => panic!("{message}"),
                _ => {}
            }
        }
        std::fs::rename(&mount, dir.path().join("disconnected")).unwrap();
        core.open_item(102, item_id);
        let ticket = loop {
            match next(&rx) {
                Event::Playback {
                    request_id: 102,
                    ticket,
                } => break ticket,
                Event::Error {
                    request_id: 102,
                    message,
                    ..
                } => panic!("{message}"),
                _ => {}
            }
        };
        assert_eq!(ticket.item_id, item_id);
        assert!(!ticket.is_network);
        assert!(Path::new(&ticket.url).starts_with(dir.path().join("data/Saved")));
        assert_eq!(std::fs::read(ticket.url).unwrap(), b"offline movie fixture");
    }

    #[test]
    fn overlapping_show_and_season_saves_copy_each_episode_once() {
        use huehuecoyotl_library::{catalog, copies};

        let (dir, core, rx) = core();
        let mount = dir.path().join("mount");
        for (season, count) in [(1, 2), (2, 1)] {
            let folder = mount.join(format!("Offline Series/Season {season}"));
            std::fs::create_dir_all(&folder).unwrap();
            for episode in 1..=count {
                std::fs::write(
                    folder.join(format!("Offline Series S{season:02}E{episode:02}.mkv")),
                    b"episode fixture",
                )
                .unwrap();
            }
        }
        core.add_library(100, mount.to_str().unwrap(), "video");
        let source_id = loop {
            if let Event::ScanState {
                source_id,
                running: false,
                ..
            } = next(&rx)
            {
                break source_id;
            }
        };
        let (show, season) = core
            .rt
            .block_on(core.inner.lib.write(move |c| {
                catalog::record_network_mount(c, source_id)?;
                let show =
                    c.query_row("SELECT id FROM item WHERE kind = 'show'", [], |r| r.get(0))?;
                let season = c.query_row(
                    "SELECT id FROM item WHERE kind = 'season' AND season_no = 1",
                    [],
                    |r| r.get(0),
                )?;
                Ok((show, season))
            }))
            .unwrap();

        core.rt.block_on(async {
            let (season_result, show_result) = tokio::join!(
                download::save(&core.inner, season, 0),
                download::save(&core.inner, show, 0)
            );
            assert_eq!(season_result.unwrap().len() + show_result.unwrap().len(), 3);
        });
        let saved = core.rt.block_on(core.inner.lib.read(copies::all)).unwrap();
        assert_eq!(
            saved
                .into_iter()
                .filter(|copy| copy.main_id.is_none())
                .count(),
            3
        );
    }

    #[test]
    fn browse_play_resume_cycle() {
        let (d, core, rx) = core();
        let m = d.path().join("media");
        std::fs::create_dir_all(m.join("Extras")).unwrap();
        std::fs::write(m.join("Movie.mkv"), b"x").unwrap();
        std::fs::write(m.join("Movie.en.srt"), b"x").unwrap();
        std::fs::write(m.join("notes.txt"), b"x").unwrap();
        let mdir = VPath::new(m.to_string_lossy()).to_string();

        core.browse(1, &mdir);
        let Event::Folder {
            request_id: 1,
            entries,
            ..
        } = next(&rx)
        else {
            panic!()
        };
        let names: Vec<_> = entries.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(names, ["Extras", "Movie.mkv"]);

        let movie = format!("{mdir}/Movie.mkv");
        core.open_path(2, &movie);
        let Event::Playback {
            request_id: 2,
            ticket,
        } = next(&rx)
        else {
            panic!()
        };
        assert_eq!(ticket.resume_ms, 0);
        assert_eq!(ticket.title, "Movie");
        assert_eq!(
            ticket.subtitles,
            [Subtitle {
                url: format!("{mdir}/Movie.en.srt"),
                lang: "eng".into(),
                forced: false
            }]
        );

        core.report_progress(ticket.ticket, 300_000, 6_000_000, PlayerState::Paused);
        assert!(matches!(next(&rx), Event::ItemChanged { item_id } if item_id == ticket.item_id));
        core.set_track_pref(
            ticket.ticket,
            TrackPref {
                audio_lang: "en".into(),
                sub_lang: "deu".into(),
                sub_off: false,
            },
        );

        core.browse(3, &mdir);
        let Event::Folder { entries, .. } = next(&rx) else {
            panic!()
        };
        assert!((entries[1].progress - 0.05).abs() < 1e-6);

        core.continue_watching(4, 10);
        let Event::ContinueWatching { items, .. } = next(&rx) else {
            panic!()
        };
        assert_eq!(items[0].position_ms, 300_000);

        core.open_item(5, ticket.item_id);
        let Event::Playback { ticket: t2, .. } = next(&rx) else {
            panic!()
        };
        assert_eq!(t2.resume_ms, 300_000);
        assert_eq!(t2.prefs.sub_lang, "ger");
        assert_eq!(t2.audio_langs, ["eng", "en"]);
        assert_eq!(t2.sub_langs, ["ger", "deu", "de"]);
        assert_ne!(t2.ticket, ticket.ticket);

        core.report_progress(t2.ticket, 6_000_000, 6_000_000, PlayerState::Ended);
        next(&rx);
        core.open_path(6, &movie);
        let Event::Playback { ticket: t3, .. } = next(&rx) else {
            panic!()
        };
        assert_eq!(t3.resume_ms, 0, "watched items start from the beginning");
    }

    #[test]
    fn sidecar_names() {
        let s = sidecar("Movie.mkv", "Movie.de.forced.srt", "u".into());
        assert_eq!((s.lang.as_str(), s.forced), ("ger", true));
        let s = sidecar("Movie.mkv", "Movie.srt", "u".into());
        assert_eq!((s.lang.as_str(), s.forced), ("", false));
        let s = sidecar("Movie.mkv", "Movie.Director Commentary.eng.ass", "u".into());
        assert_eq!(s.lang, "eng");
    }

    #[test]
    fn errors_are_typed() {
        let (_d, core, rx) = core();
        core.open_path(7, "/definitely/not/here.mkv");
        assert!(matches!(
            next(&rx),
            Event::Error {
                request_id: 7,
                kind: ErrorKind::NotFound,
                ..
            }
        ));
        core.browse(8, "");
        assert!(matches!(next(&rx), Event::Folder { request_id: 8, .. }));
    }
}
