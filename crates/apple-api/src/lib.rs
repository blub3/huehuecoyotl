use std::ffi::{CStr, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::ptr;
use std::sync::Arc;

use huehuecoyotl_core::{Core, Detail, Event, PlayerState, Summary, TrackPref};
pub use huehuecoyotl_stream::coyotl_stream_open;
use serde::{Deserialize, Serialize};

type EventCallback = extern "C" fn(*mut c_void, *const u8, usize);
type ReleaseCallback = extern "C" fn(*mut c_void);

struct EventReceiver {
    context: *mut c_void,
    emit: EventCallback,
    release: ReleaseCallback,
}

// The C caller gives the bridge a retained, thread-safe context. Only the supplied
// callbacks use it, and Arc keeps it alive until the last emitter has finished.
unsafe impl Send for EventReceiver {}
unsafe impl Sync for EventReceiver {}

impl Drop for EventReceiver {
    fn drop(&mut self) {
        (self.release)(self.context);
    }
}

impl EventReceiver {
    fn send(&self, message: Message) {
        if let Ok(bytes) = serde_json::to_vec(&message) {
            (self.emit)(self.context, bytes.as_ptr(), bytes.len());
        }
    }

    fn post(&self, event: Event) {
        let message = match event {
            Event::Libraries {
                request_id,
                libraries,
            } => Message::Sources {
                request_id,
                sources: libraries
                    .into_iter()
                    .map(|source| Source {
                        id: source.id,
                        name: source.name,
                        root: source.root,
                        kind: source.kind,
                        content: source.content,
                        files: source.files,
                        scanning: source.scanning,
                        online: source.online,
                        connecting: source.connecting,
                    })
                    .collect(),
            },
            Event::Page {
                request_id,
                total,
                offset,
                items,
            } => Message::Page {
                request_id,
                total,
                offset,
                items: items.into_iter().map(Item::from).collect(),
            },
            Event::Detail { request_id, detail } => Message::Detail {
                request_id,
                detail: Box::new(VideoDetail::from(*detail)),
            },
            Event::MusicDetail {
                request_id,
                kind,
                json,
            } if kind == "album" => {
                let Ok(album) = serde_json::from_str(&json) else {
                    return;
                };
                Message::AlbumDetail { request_id, album }
            }
            Event::MusicDetail {
                request_id,
                kind,
                json,
            } if kind == "artist" => {
                let Ok(artist) = serde_json::from_str(&json) else {
                    return;
                };
                Message::ArtistDetail { request_id, artist }
            }
            Event::MusicDetail {
                request_id,
                kind,
                json,
            } if kind == "artistArtwork" => match serde_json::from_str(&json) {
                Ok(artwork) => Message::ArtistArtwork {
                    request_id,
                    artwork,
                },
                Err(_) => Message::Error {
                    request_id,
                    message: "Invalid artist artwork response.".into(),
                },
            },
            Event::MusicDetail {
                request_id,
                kind,
                json,
            } if matches!(kind.as_str(), "visuals" | "playbackSidecar") => {
                let Ok(presentation) = serde_json::from_str(&json) else {
                    return;
                };
                Message::MusicPresentation {
                    request_id,
                    presentation,
                }
            }
            Event::MusicDetail {
                request_id,
                kind,
                json,
            } if matches!(
                kind.as_str(),
                "book" | "person" | "series" | "bookTicket" | "bookCandidates" | "continueSeries"
            ) =>
            {
                match serde_json::from_str(&json) {
                    Ok(data) => match kind.as_str() {
                        "book" => Message::BookDetail {
                            request_id,
                            book: data,
                        },
                        "person" | "series" => Message::BookGroup {
                            request_id,
                            book_group: data,
                        },
                        "bookTicket" => Message::BookTicket {
                            request_id,
                            book_ticket: data,
                        },
                        "bookCandidates" => Message::BookCandidates {
                            request_id,
                            book_candidates: data,
                        },
                        _ => Message::ContinueSeries {
                            request_id,
                            item_id: data["bookId"].as_i64().unwrap_or(0),
                        },
                    },
                    Err(_) => Message::Error {
                        request_id,
                        message: "The library returned an invalid audiobook response.".into(),
                    },
                }
            }
            Event::MusicOnline { request_id, online } => {
                Message::AudioMetadata { request_id, online }
            }
            Event::MusicKeys { request_id, json } => match serde_json::from_str(&json) {
                Ok(music_keys) => Message::MusicKeys {
                    request_id,
                    music_keys,
                },
                Err(_) => Message::Error {
                    request_id,
                    message: "The library returned an invalid artist metadata response.".into(),
                },
            },
            Event::QueueChanged { request_id, json } => {
                let Ok(music_queue) = serde_json::from_str(&json) else {
                    return;
                };
                Message::MusicQueue {
                    request_id,
                    music_queue,
                }
            }
            Event::MusicTickets { json } => {
                let Ok(music_tickets) = serde_json::from_str(&json) else {
                    return;
                };
                Message::MusicTickets { music_tickets }
            }
            Event::Episodes {
                request_id,
                total,
                offset,
                items,
            } => Message::Episodes {
                request_id,
                total,
                offset,
                items: items
                    .into_iter()
                    .map(|episode| Item {
                        can_save: episode.save.saveable > 0,
                        export_file: export_file(&episode.files),
                        ..episode.item.into()
                    })
                    .collect(),
            },
            Event::Playback { request_id, ticket } => Message::Playback {
                request_id,
                item_id: (ticket.item_id != 0).then_some(ticket.item_id),
                path: (!ticket.is_network).then(|| ticket.url.clone()),
                stream_url: ticket.is_network.then_some(ticket.url),
                title: ticket.title,
                tracked: ticket.item_id != 0,
                subtitles: ticket
                    .subtitles
                    .into_iter()
                    .map(|subtitle| PlaybackSubtitle {
                        path: subtitle.url,
                        language: subtitle.lang,
                        forced: subtitle.forced,
                    })
                    .collect(),
                track_preferences: TrackPreferences {
                    audio_lang: ticket.prefs.audio_lang,
                    sub_lang: ticket.prefs.sub_lang,
                    sub_off: ticket.prefs.sub_off,
                },
                audio_languages: ticket.audio_langs,
                subtitle_languages: ticket.sub_langs,
                ticket: ticket.ticket,
                resume_ms: ticket.resume_ms,
            },
            Event::Folder {
                request_id,
                path,
                parent,
                entries,
            } => Message::NetworkFolder {
                request_id,
                path,
                parent,
                entries: entries
                    .into_iter()
                    .map(|entry| NetworkEntry {
                        name: entry.name,
                        path: entry.path,
                        is_dir: entry.is_dir,
                        is_video: entry.is_video,
                        size: entry.size,
                    })
                    .collect(),
            },
            Event::ContinueWatching { request_id, items } => Message::ContinueWatching {
                request_id,
                recent: items
                    .into_iter()
                    .map(|item| Recent {
                        id: item.item_id,
                        title: item.title,
                        path: item.path,
                        poster: item.poster,
                        backdrop: item.backdrop,
                        position_ms: item.position_ms,
                        duration_ms: item.duration_ms,
                    })
                    .collect(),
            },
            Event::ScanState {
                source_id,
                running,
                message,
            } => Message::Scan {
                source_id,
                running,
                message,
            },
            Event::LibraryChanged { .. } => Message::Changed,
            Event::ItemChanged { item_id } => Message::WatchStateChanged { item_id },
            Event::Downloads {
                request_id,
                items,
                used_bytes,
                storage_dir,
            } => Message::Downloads {
                request_id,
                used_bytes,
                storage_dir,
                downloads: items
                    .into_iter()
                    .map(|item| LibraryDownload {
                        id: item.id,
                        kind: item.kind,
                        item_id: item.item_id,
                        item_kind: item.item_kind,
                        file_id: item.file_id,
                        title: item.title,
                        path: item.path,
                        state: item.state,
                        bytes_done: item.bytes_done,
                        size: item.size,
                        error: item.error,
                    })
                    .collect(),
            },
            Event::DownloadProgress { .. } => Message::DownloadsChanged,
            Event::ExportConflict { request_id, paths } => {
                Message::ExportConflict { request_id, paths }
            }
            Event::SaveState {
                request_id,
                item_id,
                info,
            } => Message::OfflineGroupState {
                request_id,
                item_id,
                offline_group_state: info.into(),
            },
            Event::KeyStatus {
                request_id,
                has_key,
                from_env,
                message,
                state,
                ..
            } => Message::KeyStatus {
                request_id,
                has_key,
                from_env,
                message,
                key_state: state,
            },
            Event::MusicDetail {
                request_id,
                kind,
                json,
            } => {
                if kind == "musicReview" {
                    return self.send(
                        match serde_json::from_str::<Vec<serde_json::Value>>(&json) {
                            Ok(review_albums) => Message::MusicReview {
                                request_id,
                                review_albums,
                            },
                            Err(_) => Message::Error {
                                request_id,
                                message: "The library returned an invalid MusicBrainz review list."
                                    .into(),
                            },
                        },
                    );
                }
                if kind == "matching" {
                    let row = serde_json::from_str::<serde_json::Value>(&json)
                        .ok()
                        .and_then(|status| {
                            status["libraries"]
                                .as_array()?
                                .iter()
                                .find(|row| row["library"] == "music")
                                .cloned()
                        });
                    return self.send(match row {
                        Some(music_matching) => Message::MusicMatchingStatus {
                            request_id,
                            music_matching,
                        },
                        None => Message::Error {
                            request_id,
                            message: "The library returned an invalid music matching status."
                                .into(),
                        },
                    });
                }
                if matches!(
                    kind.as_str(),
                    "mergeCandidates" | "mergePreview" | "artistMerged" | "artistMergeUndone"
                ) {
                    return self.send(match serde_json::from_str::<serde_json::Value>(&json) {
                        Ok(data) => Message::ArtistMerge {
                            request_id,
                            merge_reply: serde_json::json!({ "kind": kind, "data": data }),
                        },
                        Err(_) => Message::Error {
                            request_id,
                            message: "The library returned an invalid artist merge response."
                                .into(),
                        },
                    });
                }
                if matches!(
                    kind.as_str(),
                    "tagPlan" | "tagValues" | "tagPreview" | "tagResult"
                ) {
                    return self.send(match serde_json::from_str::<serde_json::Value>(&json) {
                        Ok(data) => Message::MusicTags {
                            request_id,
                            tag_reply: serde_json::json!({ "kind": kind, "data": data }),
                        },
                        Err(_) => Message::Error {
                            request_id,
                            message: "The library returned an invalid music tag response.".into(),
                        },
                    });
                }
                if matches!(kind.as_str(), "playlists" | "playlist" | "playlistSaved") {
                    return self.send(match serde_json::from_str::<serde_json::Value>(&json) {
                        Ok(data) if kind == "playlists" => Message::PlaylistList {
                            request_id,
                            playlists: data,
                        },
                        Ok(data) if kind == "playlist" => Message::PlaylistDetail {
                            request_id,
                            playlist: data,
                        },
                        Ok(data) => Message::PlaylistSaved {
                            request_id,
                            started: data["started"].as_u64().unwrap_or_default(),
                        },
                        Err(_) => Message::Error {
                            request_id,
                            message: "The library returned an invalid playlist response.".into(),
                        },
                    });
                }
                if matches!(kind.as_str(), "shares" | "shareFolders") {
                    return self.send(match serde_json::from_str(&json) {
                        Ok(data) if kind == "shares" => Message::ShareOverview {
                            request_id,
                            share_overview: data,
                        },
                        Ok(data) => Message::ShareFolders {
                            request_id,
                            share_folders: data,
                        },
                        Err(_) => Message::Error {
                            request_id,
                            message: "The library returned an invalid source response.".into(),
                        },
                    });
                }
                if kind == "shareSignIn" {
                    let reply: Result<SmbShareList, _> = serde_json::from_str(&json);
                    return self.send(match reply {
                        Ok(list) => Message::NetworkShares {
                            request_id,
                            shares: list.shares.into_iter().map(|share| share.name).collect(),
                        },
                        Err(_) => Message::Error {
                            request_id,
                            message: "The server did not return a share list. Enter the share name to connect.".into(),
                        },
                    });
                }
                let action = match kind.as_str() {
                    "matchCandidates" => MatchAction::Search,
                    "matchPreview" => MatchAction::Preview,
                    "matchChosen" => MatchAction::Choose,
                    "matchAgain" => MatchAction::Again,
                    _ => return,
                };
                match serde_json::from_str(&json) {
                    Ok(data) => Message::Matching {
                        request_id,
                        matching: MatchReply { action, data },
                    },
                    Err(_) => Message::Error {
                        request_id,
                        message: "The library returned an invalid match response.".into(),
                    },
                }
            }
            Event::Error {
                request_id,
                message,
                ..
            } => Message::Error {
                request_id,
                message,
            },
            _ => return,
        };
        self.send(message);
    }
}

#[derive(Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Message {
    Sources {
        request_id: u64,
        sources: Vec<Source>,
    },
    Page {
        request_id: u64,
        total: u32,
        offset: u32,
        items: Vec<Item>,
    },
    Detail {
        request_id: u64,
        detail: Box<VideoDetail>,
    },
    AlbumDetail {
        request_id: u64,
        album: serde_json::Value,
    },
    ArtistDetail {
        request_id: u64,
        artist: serde_json::Value,
    },
    ArtistArtwork {
        request_id: u64,
        artwork: serde_json::Value,
    },
    ArtistMerge {
        request_id: u64,
        merge_reply: serde_json::Value,
    },
    AudioMetadata {
        request_id: u64,
        online: bool,
    },
    MusicKeys {
        request_id: u64,
        music_keys: serde_json::Value,
    },
    MusicMatchingStatus {
        request_id: u64,
        music_matching: serde_json::Value,
    },
    MusicReview {
        request_id: u64,
        review_albums: Vec<serde_json::Value>,
    },
    BookDetail {
        request_id: u64,
        book: serde_json::Value,
    },
    BookGroup {
        request_id: u64,
        book_group: serde_json::Value,
    },
    BookTicket {
        request_id: u64,
        book_ticket: serde_json::Value,
    },
    BookCandidates {
        request_id: u64,
        book_candidates: serde_json::Value,
    },
    ContinueSeries {
        request_id: u64,
        item_id: i64,
    },
    PlaylistList {
        request_id: u64,
        playlists: serde_json::Value,
    },
    PlaylistDetail {
        request_id: u64,
        playlist: serde_json::Value,
    },
    PlaylistSaved {
        request_id: u64,
        started: u64,
    },
    MusicQueue {
        request_id: u64,
        music_queue: serde_json::Value,
    },
    MusicTickets {
        music_tickets: serde_json::Value,
    },
    MusicTags {
        request_id: u64,
        tag_reply: serde_json::Value,
    },
    Episodes {
        request_id: u64,
        total: u32,
        offset: u32,
        items: Vec<Item>,
    },
    Playback {
        request_id: u64,
        item_id: Option<i64>,
        path: Option<String>,
        stream_url: Option<String>,
        title: String,
        tracked: bool,
        subtitles: Vec<PlaybackSubtitle>,
        track_preferences: TrackPreferences,
        audio_languages: Vec<String>,
        subtitle_languages: Vec<String>,
        ticket: u64,
        resume_ms: u64,
    },
    NetworkFolder {
        request_id: u64,
        path: String,
        parent: String,
        entries: Vec<NetworkEntry>,
    },
    NetworkShares {
        request_id: u64,
        shares: Vec<String>,
    },
    ShareOverview {
        request_id: u64,
        share_overview: serde_json::Value,
    },
    ShareFolders {
        request_id: u64,
        share_folders: serde_json::Value,
    },
    ContinueWatching {
        request_id: u64,
        recent: Vec<Recent>,
    },
    Scan {
        source_id: i64,
        running: bool,
        message: String,
    },
    Changed,
    WatchStateChanged {
        item_id: i64,
    },
    MusicPresentation {
        request_id: u64,
        presentation: serde_json::Value,
    },
    Downloads {
        request_id: u64,
        downloads: Vec<LibraryDownload>,
        used_bytes: u64,
        storage_dir: String,
    },
    DownloadsChanged,
    ExportConflict {
        request_id: u64,
        paths: Vec<String>,
    },
    OfflineGroupState {
        request_id: u64,
        item_id: i64,
        offline_group_state: OfflineGroupState,
    },
    KeyStatus {
        request_id: u64,
        has_key: bool,
        from_env: bool,
        message: String,
        key_state: String,
    },
    Matching {
        request_id: u64,
        matching: MatchReply,
    },
    Error {
        request_id: u64,
        message: String,
    },
}

#[derive(Serialize)]
struct Source {
    id: i64,
    name: String,
    root: String,
    kind: String,
    content: String,
    files: i64,
    scanning: bool,
    online: bool,
    connecting: bool,
}

#[derive(Deserialize)]
struct SmbShareList {
    shares: Vec<SmbShare>,
}

#[derive(Deserialize)]
struct SmbShare {
    name: String,
}

#[derive(Serialize)]
struct PlaybackSubtitle {
    path: String,
    language: String,
    forced: bool,
}

#[derive(Deserialize, Serialize)]
struct TrackPreferences {
    audio_lang: String,
    sub_lang: String,
    sub_off: bool,
}

#[derive(Serialize)]
struct NetworkEntry {
    name: String,
    path: String,
    is_dir: bool,
    is_video: bool,
    size: u64,
}

#[derive(Serialize)]
struct Item {
    id: i64,
    kind: String,
    title: String,
    subtitle: String,
    parent_id: Option<i64>,
    albums: i64,
    hires_albums: i64,
    artist: String,
    duration_ms: i64,
    format: String,
    plays: i64,
    year: Option<i64>,
    season_no: Option<i64>,
    episode_no: Option<i64>,
    poster: String,
    overview: String,
    runtime_min: Option<u32>,
    progress: f32,
    on_disk: bool,
    watched: bool,
    unwatched: i64,
    saved: bool,
    can_save: bool,
    export_file: Option<ExportFile>,
}

impl From<Summary> for Item {
    fn from(item: Summary) -> Self {
        Self {
            id: item.id,
            kind: item.kind,
            title: item.title,
            subtitle: item.subtitle,
            parent_id: item.parent_id,
            albums: item.albums,
            hires_albums: item.hires_albums,
            artist: item.artist,
            duration_ms: item.duration_ms,
            format: item.format,
            plays: item.plays,
            year: item.year,
            season_no: item.season_no,
            episode_no: item.episode_no,
            poster: item.poster,
            overview: item.overview,
            runtime_min: item.runtime_min,
            progress: item.progress,
            on_disk: item.on_disk,
            watched: item.watched,
            unwatched: item.unwatched,
            saved: item.saved,
            can_save: false,
            export_file: None,
        }
    }
}

#[derive(Serialize)]
struct VideoDetail {
    item: Item,
    original_title: String,
    rating: Option<f64>,
    runtime_min: Option<i64>,
    genres: Vec<String>,
    cast: Vec<String>,
    poster: String,
    backdrop: String,
    files: Vec<VideoFile>,
    last_file_id: i64,
    parent_title: String,
    seasons: Vec<Item>,
    next_up: Option<Item>,
}

impl From<Detail> for VideoDetail {
    fn from(detail: Detail) -> Self {
        let metadata: serde_json::Value =
            serde_json::from_str(&detail.meta_json).unwrap_or_default();
        let names = |key: &str| {
            metadata[key]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|value| value.as_str().map(str::to_owned))
                .collect()
        };
        let seasons = if detail.item.kind == "show" {
            detail.children.into_iter().map(Item::from).collect()
        } else {
            Vec::new()
        };
        Self {
            item: Item {
                can_save: detail.save.saveable > 0,
                export_file: export_file(&detail.files),
                ..detail.item.into()
            },
            original_title: detail.original_title,
            rating: detail.rating,
            runtime_min: detail.runtime_min,
            genres: names("genres"),
            cast: names("cast"),
            poster: detail.poster_full,
            backdrop: detail.backdrop,
            files: detail.files.iter().map(VideoFile::from).collect(),
            last_file_id: detail.last_file_id,
            parent_title: detail.parent_title,
            seasons,
            next_up: detail.next_up.map(Item::from),
        }
    }
}

#[derive(Serialize)]
struct VideoFile {
    export: ExportFile,
    format: String,
    codec: String,
    width: Option<u64>,
    height: Option<u64>,
    hdr: String,
    edition: String,
    source_name: String,
    source_kind: String,
    size: i64,
    position_ms: u64,
    online: bool,
    saved: bool,
    probe: Option<serde_json::Value>,
}

impl From<&huehuecoyotl_core::FileInfo> for VideoFile {
    fn from(file: &huehuecoyotl_core::FileInfo) -> Self {
        let probe: serde_json::Value = serde_json::from_str(&file.probe_json).unwrap_or_default();
        let video = &probe["video"][0];
        let text = |value: &serde_json::Value| value.as_str().unwrap_or_default().to_owned();
        Self {
            export: ExportFile::from(file),
            format: text(&probe["container"]),
            codec: text(&video["codec"]),
            width: video["width"].as_u64(),
            height: video["height"].as_u64(),
            hdr: text(&video["hdr"]),
            edition: file.edition.clone(),
            source_name: file.source_name.clone(),
            source_kind: file.source_kind.clone(),
            size: file.size,
            position_ms: file.position_ms,
            online: file.online,
            saved: file.saved,
            probe: probe.is_object().then_some(probe),
        }
    }
}

#[derive(Serialize)]
struct ExportFile {
    id: i64,
    name: String,
}

fn export_file(files: &[huehuecoyotl_core::FileInfo]) -> Option<ExportFile> {
    files
        .iter()
        .find(|file| file.saved)
        .or_else(|| files.first())
        .map(ExportFile::from)
}

impl From<&huehuecoyotl_core::FileInfo> for ExportFile {
    fn from(file: &huehuecoyotl_core::FileInfo) -> Self {
        Self {
            id: file.id,
            name: file
                .path
                .rsplit('/')
                .next()
                .unwrap_or(&file.path)
                .to_owned(),
        }
    }
}

#[derive(Serialize)]
struct LibraryDownload {
    id: i64,
    kind: String,
    item_id: i64,
    item_kind: String,
    file_id: i64,
    title: String,
    path: String,
    state: String,
    bytes_done: u64,
    size: u64,
    error: String,
}

#[derive(Serialize)]
struct OfflineGroupState {
    state: Option<String>,
    saved: i64,
    saveable: i64,
    bytes_done: u64,
    size: u64,
    error: String,
}

impl From<huehuecoyotl_core::SaveInfo> for OfflineGroupState {
    fn from(info: huehuecoyotl_core::SaveInfo) -> Self {
        Self {
            state: (info.state != "none").then_some(info.state),
            saved: info.saved,
            saveable: info.saveable,
            bytes_done: info.bytes_done,
            size: info.size,
            error: info.error,
        }
    }
}

#[derive(Serialize)]
struct Recent {
    id: i64,
    title: String,
    path: String,
    poster: String,
    backdrop: String,
    position_ms: u64,
    duration_ms: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "snake_case")]
enum MatchAction {
    Search,
    Preview,
    Choose,
    Again,
}

#[derive(Serialize)]
struct MatchReply {
    action: MatchAction,
    data: serde_json::Value,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum MatchKind {
    Movie,
    Show,
    Release,
    Artist,
    Recording,
}

#[derive(Deserialize, Serialize)]
struct MatchChoice {
    id: String,
    kind: MatchKind,
    #[serde(rename = "reviewRevision")]
    review_revision: Option<i64>,
    #[serde(default)]
    files: Vec<MatchFile>,
}

#[derive(Deserialize, Serialize)]
struct MatchFile {
    #[serde(rename(serialize = "fileId"))]
    file_id: i64,
    season: Option<i64>,
    episode: Option<i64>,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Request {
    Sources {
        id: u64,
    },
    AddFolder {
        id: u64,
        path: String,
        #[serde(default)]
        content: FolderContent,
    },
    RemoveFolder {
        id: u64,
        source_id: i64,
    },
    Rescan {
        source_id: i64,
    },
    Browse {
        id: u64,
        kind: BrowseKind,
        offset: u32,
        #[serde(default)]
        sort: BrowseSort,
        #[serde(default)]
        filter: String,
        #[serde(default)]
        text: String,
    },
    Search {
        id: u64,
        kind: BrowseKind,
        text: String,
    },
    Detail {
        id: u64,
        item_id: i64,
    },
    AlbumDetail {
        id: u64,
        item_id: i64,
        version_id: Option<i64>,
    },
    ArtistDetail {
        id: u64,
        item_id: i64,
    },
    ArtistArtwork {
        id: u64,
        item_id: i64,
        #[serde(default)]
        refresh_artwork: bool,
    },
    PrepareArtistPicture {
        id: u64,
        item_id: i64,
        artwork_subject: String,
        picture_id: String,
    },
    SetArtistBackground {
        id: u64,
        item_id: i64,
        artwork_subject: String,
        background_mode: String,
        picture_id: Option<String>,
        focal_position: f64,
    },
    CancelRequest {
        id: u64,
    },
    SetArtistName {
        id: u64,
        item_id: i64,
        name_choice: String,
        name: String,
    },
    ArtistMergeCandidates {
        id: u64,
        item_id: i64,
        text: String,
    },
    ArtistMergePreview {
        id: u64,
        keep: i64,
        drop: i64,
    },
    ArtistMerge {
        id: u64,
        keep: i64,
        drop: i64,
    },
    ArtistMergeUndo {
        id: u64,
    },
    PrepareAudioMetadata {
        id: u64,
    },
    SetAudioMetadata {
        id: u64,
        online: bool,
    },
    MusicKeys {
        id: u64,
    },
    SetMusicKey {
        id: u64,
        provider: String,
        key: String,
    },
    AuthorizeMusicKey {
        id: u64,
        provider: String,
    },
    MusicMatchingStatus {
        id: u64,
    },
    MusicReview {
        id: u64,
    },
    StartMusicRematch {
        id: u64,
        all: bool,
        include_locked: bool,
    },
    StopMusicRematch {
        id: u64,
    },
    BookDetail {
        id: u64,
        item_id: i64,
    },
    BookPlay {
        id: u64,
        item_id: i64,
        position_ms: Option<i64>,
    },
    BookProgress {
        item_id: i64,
        position_ms: i64,
    },
    BookSpeed {
        item_id: i64,
        speed: f64,
    },
    BookFinished {
        id: u64,
        item_id: i64,
        watched: bool,
    },
    BookSearch {
        id: u64,
        item_id: i64,
        text: String,
        author: String,
    },
    BookMatch {
        id: u64,
        item_id: i64,
        work: String,
    },
    ContinueSeries {
        id: u64,
        item_id: i64,
    },
    PlaylistList {
        id: u64,
    },
    PlaylistDetail {
        id: u64,
        key: String,
    },
    PlaylistCreate {
        id: u64,
        name: String,
        #[serde(default)]
        items: Vec<i64>,
        version_id: Option<i64>,
    },
    PlaylistRename {
        id: u64,
        playlist_id: i64,
        name: String,
    },
    PlaylistDelete {
        id: u64,
        playlist_id: i64,
    },
    PlaylistAdd {
        id: u64,
        playlist_id: i64,
        items: Vec<i64>,
        version_id: Option<i64>,
    },
    PlaylistMove {
        id: u64,
        playlist_id: i64,
        position: u32,
        to: i32,
    },
    PlaylistPlay {
        id: u64,
        key: String,
        #[serde(default)]
        position: u32,
        #[serde(default)]
        shuffle: bool,
        start_track_id: Option<i64>,
        file_id: Option<i64>,
    },
    PlaylistSave {
        id: u64,
        key: String,
    },
    PlayMusic {
        id: u64,
        item_id: i64,
        #[serde(default)]
        start_track_id: i64,
        #[serde(default)]
        version_id: i64,
        file_id: Option<i64>,
    },
    PlayTracks {
        id: u64,
        #[serde(default)]
        sort: BrowseSort,
        #[serde(default)]
        filter: String,
        #[serde(default)]
        text: String,
        #[serde(default)]
        start_track_id: i64,
    },
    AdvanceMusic {
        ticket: u64,
    },
    MusicQueueState {
        id: u64,
    },
    MusicTags {
        id: u64,
        tag_request: MusicTagRequest,
    },
    MusicQueueMode {
        id: u64,
        shuffle: bool,
        repeat_mode: String,
    },
    InsertMusic {
        id: u64,
        item_id: i64,
        next: bool,
        #[serde(default)]
        version_id: i64,
    },
    MoveMusic {
        id: u64,
        from: u32,
        to: u32,
    },
    RemoveMusic {
        id: u64,
        position: u32,
    },
    JumpMusic {
        id: u64,
        position: u32,
    },
    ClearMusic {
        id: u64,
    },
    ResumeMusic {
        id: u64,
        #[serde(default)]
        after_end: bool,
    },
    StepMusic {
        id: u64,
        #[serde(default)]
        previous: bool,
        #[serde(default)]
        position_ms: u64,
    },
    TrackVisuals {
        id: u64,
        item_id: i64,
        file_id: i64,
    },
    MusicPlaybackSidecar {
        id: u64,
        item_id: i64,
        file_id: i64,
        cover: bool,
    },
    FinishMusic {
        id: u64,
        ticket: u64,
    },
    MusicProgress {
        ticket: u64,
        position_ms: u64,
        duration_ms: u64,
    },
    Episodes {
        id: u64,
        season_id: i64,
        offset: u32,
        limit: u32,
    },
    KeyStatus {
        id: u64,
    },
    AuthorizeTmdbKey {
        id: u64,
    },
    SetTmdbKey {
        id: u64,
        key: String,
    },
    ClearTmdbKey {
        id: u64,
    },
    MatchSearch {
        id: u64,
        item_id: i64,
        text: String,
        year: Option<u16>,
        kind: Option<MatchKind>,
        artist: Option<String>,
    },
    MatchPreview {
        id: u64,
        item_id: i64,
        choice: MatchChoice,
    },
    MatchChoose {
        id: u64,
        item_id: i64,
        choice: MatchChoice,
    },
    MatchAgain {
        id: u64,
        item_id: i64,
        unlock: Option<bool>,
    },
    Play {
        id: u64,
        item_id: i64,
        file_id: Option<i64>,
    },
    Downloads {
        id: u64,
    },
    #[serde(alias = "export_file")]
    ExportItem {
        id: u64,
        item_id: i64,
        #[serde(default)]
        file_id: i64,
        path: String,
        replacing: Option<Vec<String>>,
        #[serde(default)]
        overwrite: bool,
    },
    SetOfflineStorage {
        id: u64,
        path: String,
    },
    ClearOfflineStorage {
        id: u64,
    },
    SaveOffline {
        id: u64,
        item_id: i64,
        #[serde(default)]
        file_id: i64,
    },
    OfflineGroupState {
        id: u64,
        item_id: i64,
    },
    PauseOfflineGroup {
        item_id: i64,
    },
    ResumeOfflineGroup {
        item_id: i64,
    },
    DeleteOfflineGroup {
        id: u64,
        item_id: i64,
    },
    PauseDownload {
        download_id: i64,
    },
    ResumeDownload {
        download_id: i64,
    },
    DeleteDownload {
        id: u64,
        download_id: i64,
    },
    FollowingEpisode {
        id: u64,
        item_id: i64,
    },
    OpenPath {
        id: u64,
        path: String,
    },
    BrowseNetwork {
        id: u64,
        source_id: Option<i64>,
        spec: Option<serde_json::Value>,
        #[serde(default)]
        password: String,
        path: String,
    },
    OpenNetwork {
        id: u64,
        source_id: Option<i64>,
        spec: Option<serde_json::Value>,
        #[serde(default)]
        password: String,
        path: String,
    },
    AddNetworkFolder {
        id: u64,
        spec: serde_json::Value,
        #[serde(default)]
        password: String,
    },
    ShareOverview {
        id: u64,
    },
    ShareBrowse {
        id: u64,
        share_id: i64,
        path: String,
    },
    ShareCreate {
        id: u64,
        spec: serde_json::Value,
        #[serde(default)]
        password: String,
        share_folder: serde_json::Value,
    },
    ShareAddFolder {
        id: u64,
        share_id: i64,
        share_folder: serde_json::Value,
    },
    ShareRemove {
        id: u64,
        share_id: i64,
    },
    ShareUpdatePassword {
        id: u64,
        share_id: i64,
        password: String,
    },
    ShareAuthorize {
        id: u64,
        share_id: i64,
    },
    ListSmbShares {
        id: u64,
        spec: serde_json::Value,
        #[serde(default)]
        password: String,
    },
    DisconnectNetwork {
        id: Option<u64>,
    },
    ContinueWatching {
        id: u64,
    },
    SetWatched {
        item_id: i64,
        watched: bool,
    },
    SetTrackPreferences {
        ticket: u64,
        track_preferences: TrackPreferences,
    },
    Progress {
        ticket: u64,
        position_ms: u64,
        duration_ms: u64,
        state: ProgressState,
    },
    ReleaseTicket {
        ticket: u64,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum ProgressState {
    Playing,
    Paused,
    Ended,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum BrowseKind {
    Movie,
    Show,
    Episode,
    Album,
    Artist,
    Track,
    Audiobook,
    Author,
    Narrator,
    BookSeries,
}

impl BrowseKind {
    fn as_str(&self) -> &'static str {
        match self {
            Self::Movie => "movie",
            Self::Show => "show",
            Self::Episode => "episode",
            Self::Album => "album",
            Self::Artist => "artist",
            Self::Track => "track",
            Self::Audiobook => "audiobook",
            Self::Author | Self::Narrator => "person",
            Self::BookSeries => "book_series",
        }
    }

    fn filter(&self, user_filter: &str) -> String {
        match self {
            Self::Author => "author".into(),
            Self::Narrator => "narrator".into(),
            _ => user_filter.to_owned(),
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "snake_case")]
enum FolderContent {
    #[default]
    Video,
    Music,
    Audiobooks,
}

impl FolderContent {
    fn as_str(&self) -> &'static str {
        match self {
            Self::Video => "video",
            Self::Music => "music",
            Self::Audiobooks => "audiobooks",
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "snake_case")]
enum BrowseSort {
    #[default]
    Title,
    Added,
    Year,
    Artist,
    Album,
    Duration,
    Quality,
    Plays,
}

impl BrowseSort {
    fn as_str(&self) -> &'static str {
        match self {
            Self::Title => "title",
            Self::Added => "added",
            Self::Year => "year",
            Self::Artist => "artist",
            Self::Album => "album",
            Self::Duration => "duration",
            Self::Quality => "quality",
            Self::Plays => "plays",
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum MusicTagAction {
    Plan,
    Values,
    Preview,
    Write,
}

#[derive(Deserialize)]
struct MusicTagRequest {
    action: MusicTagAction,
    item: Option<i64>,
    scope: Option<String>,
    scope_id: Option<i64>,
    changes: Option<serde_json::Value>,
    write_ids: Option<bool>,
    targets: Option<Vec<MusicTagTarget>>,
    writable_sources: Option<Vec<i64>>,
}

#[derive(Deserialize, Serialize)]
struct MusicTagTarget {
    #[serde(rename(serialize = "fileId"))]
    file_id: i64,
    file: String,
    size: i64,
    mtime: i64,
}

impl MusicTagRequest {
    fn submit(self, core: &Core, id: u64) {
        let action = match self.action {
            MusicTagAction::Plan => "tagPlan",
            MusicTagAction::Values => "tagValues",
            MusicTagAction::Preview => "tagPreview",
            MusicTagAction::Write => "tagWrite",
        };
        let args = serde_json::json!({
            "item": self.item,
            "scope": self.scope,
            "id": self.scope_id,
            "changes": self.changes,
            "writeIds": self.write_ids,
            "targets": self.targets,
            "writableSources": self.writable_sources,
            "nativeFolderAccess": true,
        });
        core.library_call(id, action, &args.to_string());
    }
}

impl Request {
    fn submit(self, core: &Core) {
        match self {
            Self::Sources { id } => core.libraries(id),
            Self::AddFolder { id, path, content } => core.add_library(id, &path, content.as_str()),
            Self::RemoveFolder { id, source_id } => core.remove_library(id, source_id),
            Self::Rescan { source_id } => core.rescan(source_id),
            Self::Browse {
                id,
                kind,
                offset,
                sort,
                filter,
                text,
            } => core.browse_videos(
                id,
                kind.as_str(),
                sort.as_str(),
                &kind.filter(&filter),
                offset,
                text,
            ),
            Self::Search { id, kind, text } => core.search(id, &text, kind.as_str()),
            Self::Detail { id, item_id } => core.item_detail(id, item_id),
            Self::AlbumDetail {
                id,
                item_id,
                version_id,
            } => core.album_detail(id, item_id, version_id.unwrap_or(0), "quality"),
            Self::ArtistDetail { id, item_id } => core.artist_detail(id, item_id),
            Self::ArtistArtwork {
                id,
                item_id,
                refresh_artwork,
            } => core.artist_artwork(id, item_id, refresh_artwork),
            Self::PrepareArtistPicture {
                id,
                item_id,
                artwork_subject,
                picture_id,
            } => core.artist_artwork_picture(id, item_id, artwork_subject, picture_id),
            Self::SetArtistBackground {
                id,
                item_id,
                artwork_subject,
                background_mode,
                picture_id,
                focal_position,
            } => core.artist_background(
                id,
                item_id,
                artwork_subject,
                background_mode,
                picture_id,
                focal_position,
            ),
            Self::CancelRequest { id } => core.cancel(id),
            Self::SetArtistName {
                id,
                item_id,
                name_choice,
                name,
            } => {
                core.set_artist_name(id, item_id, &name_choice, &name);
            }
            Self::ArtistMergeCandidates { id, item_id, text } => {
                core.artist_merge_candidates(id, item_id, &text);
            }
            Self::ArtistMergePreview { id, keep, drop } => {
                core.artist_merge_preview(id, keep, drop);
            }
            Self::ArtistMerge { id, keep, drop } => core.artist_merge(id, keep, drop),
            Self::ArtistMergeUndo { id } => core.artist_merge_undo(id),
            Self::PrepareAudioMetadata { id } => core.prepare_online_choice(id),
            Self::SetAudioMetadata { id, online } => core.set_music_online(id, online),
            Self::MusicKeys { id } => core.music_keys(id),
            Self::SetMusicKey { id, provider, key } => core.set_music_key(id, &provider, &key),
            Self::AuthorizeMusicKey { id, provider } => core.authorize_music_key(id, &provider),
            Self::MusicMatchingStatus { id } => core.matching_status(id),
            Self::MusicReview { id } => core.music_review(id),
            Self::StartMusicRematch {
                id,
                all,
                include_locked,
            } => {
                core.rematch_library(id, "music", all, include_locked);
            }
            Self::StopMusicRematch { id } => core.rematch_stop(id, "music"),
            Self::BookDetail { id, item_id } => core.book_detail(id, item_id),
            Self::BookPlay {
                id,
                item_id,
                position_ms,
            } => core.book_play(id, item_id, position_ms.unwrap_or(-1)),
            Self::BookProgress {
                item_id,
                position_ms,
            } => core.book_progress(item_id, position_ms),
            Self::BookSpeed { item_id, speed } => core.book_set_speed(item_id, speed),
            Self::BookFinished {
                id,
                item_id,
                watched,
            } => core.book_mark_finished(id, item_id, watched),
            Self::BookSearch {
                id,
                item_id,
                text,
                author,
            } => core.search_book(id, item_id, &text, &author),
            Self::BookMatch { id, item_id, work } => core.choose_book_match(id, item_id, &work),
            Self::ContinueSeries { id, item_id } => core.continue_series(id, item_id),
            Self::PlaylistList { id } => core.playlists(id),
            Self::PlaylistDetail { id, key } => core.playlist_detail(id, &key, 5000),
            Self::PlaylistCreate {
                id,
                name,
                items,
                version_id,
            } => {
                core.playlist_create(id, &name, items, version_id.unwrap_or(0));
            }
            Self::PlaylistRename {
                id,
                playlist_id,
                name,
            } => core.playlist_rename(id, playlist_id, &name),
            Self::PlaylistDelete { id, playlist_id } => core.playlist_delete(id, playlist_id),
            Self::PlaylistAdd {
                id,
                playlist_id,
                items,
                version_id,
            } => {
                core.playlist_add(id, playlist_id, items, version_id.unwrap_or(0));
            }
            Self::PlaylistMove {
                id,
                playlist_id,
                position,
                to,
            } => core.playlist_move(id, playlist_id, position, to),
            Self::PlaylistPlay {
                id,
                key,
                position,
                shuffle,
                start_track_id,
                file_id,
            } => {
                if let Some(track) = start_track_id {
                    core.queue_play_playlist_entry(id, &key, position, (track, file_id));
                } else {
                    core.queue_play_playlist(id, &key, position, shuffle);
                }
            }
            Self::PlaylistSave { id, key } => core.playlist_save(id, &key),
            Self::PlayMusic {
                id,
                item_id,
                start_track_id,
                version_id,
                file_id,
            } => {
                if start_track_id > 0 {
                    core.queue_play_track_row(id, item_id, start_track_id, version_id, file_id);
                } else {
                    core.queue_play(id, vec![item_id], 0, false, version_id, "quality");
                }
            }
            Self::PlayTracks {
                id,
                sort,
                filter,
                text,
                start_track_id,
            } => {
                core.queue_play_matching_tracks(id, sort.as_str(), &filter, text, start_track_id);
            }
            Self::AdvanceMusic { ticket } => core.queue_advanced(ticket),
            Self::MusicQueueState { id } => core.queue_state(id),
            Self::MusicTags { id, tag_request } => tag_request.submit(core, id),
            Self::MusicQueueMode {
                id,
                shuffle,
                repeat_mode,
            } => core.queue_set_mode(id, shuffle, &repeat_mode),
            Self::InsertMusic {
                id,
                item_id,
                next,
                version_id,
            } => core.queue_insert(id, vec![item_id], next, version_id, "quality"),
            Self::MoveMusic { id, from, to } => core.queue_move(id, from, to),
            Self::RemoveMusic { id, position } => core.queue_remove(id, position),
            Self::JumpMusic { id, position } => core.queue_jump(id, position),
            Self::ClearMusic { id } => core.queue_clear(id),
            Self::ResumeMusic { id, after_end } => core.queue_resume(id, after_end),
            Self::StepMusic {
                id,
                previous,
                position_ms,
            } => core.queue_step(id, if previous { -1 } else { 1 }, position_ms),
            Self::TrackVisuals {
                id,
                item_id,
                file_id,
            } => core.track_visuals(id, item_id, file_id),
            Self::MusicPlaybackSidecar {
                id,
                item_id,
                file_id,
                cover,
            } => core.music_playback_sidecar(id, item_id, file_id, cover),
            Self::FinishMusic { id, ticket } => core.queue_finish(id, ticket),
            Self::MusicProgress {
                ticket,
                position_ms,
                duration_ms,
            } => {
                core.music_progress(ticket, position_ms, duration_ms);
            }
            Self::Episodes {
                id,
                season_id,
                offset,
                limit,
            } => core.season_episodes(id, season_id, offset, limit),
            Self::KeyStatus { id } => core.key_status(id),
            Self::AuthorizeTmdbKey { id } => core.authorize_tmdb_key(id),
            Self::SetTmdbKey { id, key } => core.set_tmdb_key(id, &key),
            Self::ClearTmdbKey { id } => core.clear_tmdb_key(id),
            Self::MatchSearch {
                id,
                item_id,
                text,
                year,
                kind,
                artist,
            } => {
                let query = serde_json::json!({
                    "text": text, "year": year, "kind": kind, "artist": artist,
                });
                core.match_search(id, item_id, &query.to_string());
            }
            Self::MatchPreview {
                id,
                item_id,
                choice,
            } => {
                core.match_preview(id, item_id, &serde_json::json!(choice).to_string());
            }
            Self::MatchChoose {
                id,
                item_id,
                choice,
            } => {
                core.match_choose(id, item_id, &serde_json::json!(choice).to_string());
            }
            // Existing video clients omit unlock after the user has confirmed the rematch.
            Self::MatchAgain {
                id,
                item_id,
                unlock,
            } => core.match_again(id, item_id, unlock.unwrap_or(true)),
            Self::Play {
                id,
                item_id,
                file_id,
            } => {
                let _ = core.flush_catalog();
                if let Some(file_id) = file_id {
                    core.open_item_file(id, item_id, file_id);
                } else {
                    core.open_item(id, item_id);
                }
            }
            Self::Downloads { id } => core.downloads(id),
            Self::ExportItem {
                id,
                item_id,
                file_id,
                path,
                replacing,
                overwrite,
            } => {
                if let Some(paths) = replacing {
                    core.export_item_replacing(id, item_id, file_id, &path, paths);
                } else {
                    core.export_item(id, item_id, file_id, &path, overwrite);
                }
            }
            Self::SetOfflineStorage { id, path } => core.set_storage_dir(id, &path),
            Self::ClearOfflineStorage { id } => core.delete_all_saved(id),
            Self::SaveOffline {
                id,
                item_id,
                file_id,
            } => core.save_item(id, item_id, file_id),
            Self::OfflineGroupState { id, item_id } => core.save_state(id, item_id),
            Self::PauseOfflineGroup { item_id } => core.pause_saved_item(item_id),
            Self::ResumeOfflineGroup { item_id } => core.resume_saved_item(item_id),
            Self::DeleteOfflineGroup { id, item_id } => core.delete_saved_item(id, item_id),
            Self::PauseDownload { download_id } => core.pause_download(download_id),
            Self::ResumeDownload { download_id } => core.resume_download(download_id),
            Self::DeleteDownload { id, download_id } => core.delete_download(id, download_id),
            Self::FollowingEpisode { id, item_id } => core.following_episode(id, item_id),
            Self::OpenPath { id, path } => {
                let _ = core.flush_catalog();
                core.open_path(id, &path);
            }
            Self::BrowseNetwork {
                id,
                source_id,
                spec,
                password,
                path,
            } => {
                core.browse_direct_network(
                    id,
                    source_id,
                    &spec.unwrap_or_default().to_string(),
                    &password,
                    &path,
                );
            }
            Self::OpenNetwork {
                id,
                source_id,
                spec,
                password,
                path,
            } => {
                let _ = core.flush_catalog();
                core.open_direct_network(
                    id,
                    source_id,
                    &spec.unwrap_or_default().to_string(),
                    &password,
                    &path,
                );
            }
            Self::AddNetworkFolder { id, spec, password } => {
                core.add_network_library(id, &spec.to_string(), &password);
            }
            Self::ShareOverview { id } => core.shares(id),
            Self::ShareBrowse { id, share_id, path } => {
                core.share_browse(
                    id,
                    &serde_json::json!({ "share": share_id }).to_string(),
                    "",
                    &path,
                );
            }
            Self::ShareCreate {
                id,
                spec,
                password,
                share_folder,
            } => core.share_create(
                id,
                &spec.to_string(),
                &password,
                &serde_json::json!([share_folder]).to_string(),
            ),
            Self::ShareAddFolder {
                id,
                share_id,
                share_folder,
            } => {
                core.share_add_folders(
                    id,
                    share_id,
                    &serde_json::json!([share_folder]).to_string(),
                );
            }
            Self::ShareRemove { id, share_id } => core.share_remove(id, share_id),
            Self::ShareUpdatePassword {
                id,
                share_id,
                password,
            } => {
                core.share_update_password(id, share_id, &password);
            }
            Self::ShareAuthorize { id, share_id } => core.share_authorize(id, share_id),
            Self::ListSmbShares { id, spec, password } => {
                let server = serde_json::json!({
                    "protocol": "smb",
                    "host": spec.get("host"),
                    "port": spec.get("port"),
                    "user": spec.get("user").and_then(serde_json::Value::as_str).unwrap_or_default(),
                });
                core.share_sign_in(id, &server.to_string(), &password);
            }
            Self::DisconnectNetwork { id } => {
                if let Some(id) = id {
                    core.cancel(id);
                }
                core.disconnect_network_browser();
            }
            Self::ContinueWatching { id } => core.continue_watching(id, 20),
            Self::SetWatched { item_id, watched } => core.set_watched(item_id, watched),
            Self::SetTrackPreferences {
                ticket,
                track_preferences,
            } => core.set_track_pref(
                ticket,
                TrackPref {
                    audio_lang: track_preferences.audio_lang,
                    sub_lang: track_preferences.sub_lang,
                    sub_off: track_preferences.sub_off,
                },
            ),
            Self::Progress {
                ticket,
                position_ms,
                duration_ms,
                state,
            } => {
                let state = match state {
                    ProgressState::Playing => PlayerState::Playing,
                    ProgressState::Paused => PlayerState::Paused,
                    ProgressState::Ended => PlayerState::Ended,
                };
                core.report_progress(ticket, position_ms, duration_ms, state);
            }
            Self::ReleaseTicket { ticket } => core.release_playback_ticket(ticket),
        }
    }
}

/// # Safety
/// The pointer must be live and this call must be serialized with requests.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn coyotl_apple_flush(core: *mut Core) -> bool {
    catch_unwind(AssertUnwindSafe(|| {
        unsafe { &*core }.flush_catalog().is_ok()
    }))
    .unwrap_or(false)
}

/// # Safety
/// Paths and language are valid C strings during the call. The context transfers
/// to the bridge, even on failure. The callbacks must tolerate concurrent calls,
/// and must copy event bytes before returning.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn coyotl_apple_open(
    directory: *const c_char,
    language: *const c_char,
    context: *mut c_void,
    emit: EventCallback,
    release: ReleaseCallback,
) -> *mut Core {
    let receiver = Arc::new(EventReceiver {
        context,
        emit,
        release,
    });
    let open = catch_unwind(AssertUnwindSafe(|| {
        let directory = unsafe { CStr::from_ptr(directory) }.to_str();
        let language = unsafe { CStr::from_ptr(language) }.to_str();
        let (Ok(directory), Ok(language)) = (directory, language) else {
            return Err("The library path or language is not valid UTF-8.".to_owned());
        };
        let events = Arc::clone(&receiver);
        #[cfg(feature = "mac-app-store")]
        let open = Core::open_app_store;
        #[cfg(not(feature = "mac-app-store"))]
        let open = Core::open;
        open(Path::new(directory), language, move |event| {
            events.post(event)
        })
        .map_err(|error| error.message)
    }));
    let message = match open {
        Ok(Ok(core)) => return Box::into_raw(Box::new(core)),
        Ok(Err(message)) => message,
        Err(_) => "The library could not start.".into(),
    };
    receiver.send(Message::Error {
        request_id: 0,
        message,
    });
    ptr::null_mut()
}

/// # Safety
/// `core` comes from a successful open and is still live. The request is a
/// valid C string for the duration of this call. Calls are serialized by the client.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn coyotl_apple_request(core: *mut Core, request: *const c_char) -> bool {
    catch_unwind(AssertUnwindSafe(|| {
        let bytes = unsafe { CStr::from_ptr(request) }.to_bytes();
        let Ok(request) = serde_json::from_slice::<Request>(bytes) else {
            return false;
        };
        request.submit(unsafe { &*core });
        true
    }))
    .unwrap_or(false)
}

/// # Safety
/// The pointer must be live and must never be used after closing.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn coyotl_apple_close(core: *mut Core) {
    let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(core) })));
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};
    use std::ffi::CString;
    use std::fs;
    use std::sync::mpsc::{self, Receiver, Sender};
    use std::time::{Duration, Instant};

    mod matching;

    extern "C" fn receive(context: *mut c_void, bytes: *const u8, count: usize) {
        let sender = unsafe { &*context.cast::<Sender<Value>>() };
        let bytes = unsafe { std::slice::from_raw_parts(bytes, count) };
        if let Ok(value) = serde_json::from_slice(bytes) {
            let _ = sender.send(value);
        }
    }

    extern "C" fn release(context: *mut c_void) {
        drop(unsafe { Box::from_raw(context.cast::<Sender<Value>>()) });
    }

    struct TestLibrary {
        core: *mut Core,
        events: Receiver<Value>,
    }

    impl TestLibrary {
        fn open(path: &Path) -> Self {
            let path = CString::new(path.to_str().unwrap()).unwrap();
            let (sender, events) = mpsc::channel::<Value>();
            let context = Box::into_raw(Box::new(sender)).cast();
            let core = unsafe {
                coyotl_apple_open(path.as_ptr(), c"en".as_ptr(), context, receive, release)
            };
            assert!(
                !core.is_null(),
                "core failed to open: {:?}",
                events.try_recv()
            );
            Self { core, events }
        }

        fn send(&self, value: Value) {
            let request = CString::new(value.to_string()).unwrap();
            assert!(unsafe { coyotl_apple_request(self.core, request.as_ptr()) });
        }

        fn flush(&self) {
            assert!(unsafe { coyotl_apple_flush(self.core) });
        }

        fn event(&self, matches: impl Fn(&Value) -> bool) -> Value {
            self.event_with_outcome(matches, false)
        }

        fn event_with_outcome(
            &self,
            matches: impl Fn(&Value) -> bool,
            expect_error: bool,
        ) -> Value {
            let deadline = Instant::now() + Duration::from_secs(15);
            loop {
                let event = self
                    .events
                    .recv_timeout(deadline.saturating_duration_since(Instant::now()))
                    .expect("library event");
                if matches(&event) {
                    assert_eq!(event["type"] == "error", expect_error, "{event}");
                    return event;
                }
                assert_ne!(event["type"], "error", "{event}");
            }
        }
    }

    impl Drop for TestLibrary {
        fn drop(&mut self) {
            unsafe { coyotl_apple_close(self.core) };
        }
    }

    #[test]
    fn browses_linux_catalog_details_and_restores_playback_state() {
        // This is the only test in the process. Set this before starting core threads.
        unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
        let fixture = tempfile::tempdir().unwrap();
        let data = fixture.path().join("data");
        let root = fixture.path().join("library");
        let episodes = root.join("Northern Lights/Season 1");
        fs::create_dir_all(&episodes).unwrap();
        let movie = root.join("Night Garden (2021).mp4");
        fs::write(&movie, b"synthetic movie").unwrap();
        let sidecar = root.join("Night Garden (2021).de.forced.srt");
        fs::write(&sidecar, b"1\n00:00:00,000 --> 00:00:02,000\nA sample\n").unwrap();
        fs::write(
            episodes.join("Northern Lights S01E01.mp4"),
            b"synthetic episode",
        )
        .unwrap();
        fs::write(
            episodes.join("Northern Lights S01E02.mp4"),
            b"synthetic episode",
        )
        .unwrap();
        let season_two = root.join("Northern Lights/Season 2");
        fs::create_dir_all(&season_two).unwrap();
        fs::write(
            season_two.join("Northern Lights S02E01.mp4"),
            b"synthetic episode",
        )
        .unwrap();

        let library = TestLibrary::open(&data);
        library.send(json!({"type": "music_keys", "id": 201}));
        let artist_providers = library.event(|event| event["request_id"] == 201);
        assert_eq!(artist_providers["type"], "music_keys");
        assert_eq!(
            artist_providers["music_keys"],
            json!({"theaudiodb": "none", "fanarttv": "none", "message": ""})
        );
        library.send(json!({"type": "authorize_music_key", "id": 202, "provider": "theaudiodb"}));
        let store = cfg!(feature = "mac-app-store");
        let absent_key = library.event_with_outcome(|event| event["request_id"] == 202, store);
        library
            .send(json!({"type": "set_music_key", "id": 203, "provider": "fanarttv", "key": ""}));
        let cleared_key = library.event_with_outcome(|event| event["request_id"] == 203, store);
        if store {
            for event in [absent_key, cleared_key] {
                assert_eq!(
                    event["message"],
                    "This build uses key-free artist metadata."
                );
            }
        } else {
            assert_eq!(absent_key["type"], "music_keys");
            assert_eq!(absent_key["music_keys"]["theaudiodb"], "none");
            assert_eq!(cleared_key["music_keys"]["fanarttv"], "none");
        }

        library.send(json!({"type": "add_folder", "id": 1, "path": root}));
        let added = library.event(|event| event["request_id"] == 1);
        let source_id = added["sources"][0]["id"].as_i64().unwrap();
        library.event(|event| event["type"] == "scan" && event["running"] == false);

        library.send(json!({"type": "browse", "id": 2, "kind": "movie", "offset": 0}));
        let movie_page = library.event(|event| event["request_id"] == 2);
        assert_eq!(movie_page["total"], 1);
        assert_eq!(movie_page["items"][0]["title"], "Night Garden");
        assert_eq!(movie_page["items"][0]["year"], 2021);

        library.send(json!({"type": "browse", "id": 3, "kind": "show", "offset": 0}));
        let show_page = library.event(|event| event["request_id"] == 3);
        assert_eq!(show_page["total"], 1);
        assert_eq!(show_page["items"][0]["title"], "Northern Lights");

        library.send(json!({"type": "search", "id": 28, "kind": "show", "text": "nort ligh"}));
        let found = library.event(|event| event["request_id"] == 28);
        assert_eq!(found["items"][0]["id"], show_page["items"][0]["id"]);
        library.send(json!({"type": "search", "id": 100, "kind": "episode", "text": "Episode"}));
        let episode_matches = library.event(|event| event["request_id"] == 100);
        assert_eq!(episode_matches["total"], 3);
        assert!(
            episode_matches["items"]
                .as_array()
                .unwrap()
                .iter()
                .all(|item| { item["kind"] == "episode" && item["subtitle"] == "Northern Lights" })
        );
        library.send(json!({
            "type": "browse", "id": 29, "kind": "movie", "offset": 0,
            "sort": "year", "filter": "unwatched", "text": "night gar"
        }));
        let matches = library.event(|event| event["request_id"] == 29);
        assert_eq!(matches["items"], movie_page["items"]);
        library.send(json!({
            "type": "browse", "id": 30, "kind": "movie", "offset": 0,
            "sort": "added", "filter": "saved", "text": "night"
        }));
        let saved = library.event(|event| event["request_id"] == 30);
        assert_eq!(saved["total"], 0);

        let movie_id = movie_page["items"][0]["id"].clone();
        library.send(json!({"type": "detail", "id": 20, "item_id": movie_id}));
        let movie_detail = library.event(|event| event["request_id"] == 20);
        assert_eq!(movie_detail["detail"]["item"]["kind"], "movie");
        assert_eq!(movie_detail["detail"]["item"]["year"], 2021);
        assert_eq!(movie_detail["detail"]["item"]["can_save"], false);
        let export_file = &movie_detail["detail"]["item"]["export_file"];
        assert_eq!(export_file["name"], "Night Garden (2021).mp4");
        let destination = fixture.path().join("Export.mp4");
        fs::write(&destination, b"keep this file").unwrap();
        library.send(json!({
            "type": "export_file", "id": 36, "item_id": movie_id,
            "file_id": export_file["id"], "path": destination
        }));
        let conflict = library.event(|event| event["request_id"] == 36);
        assert_eq!(conflict["type"], "export_conflict");
        assert_eq!(conflict["paths"], json!([destination]));
        assert_eq!(fs::read(&destination).unwrap(), b"keep this file");
        library.send(json!({"type": "downloads", "id": 31}));
        let downloads = library.event(|event| event["request_id"] == 31);
        assert_eq!(downloads["downloads"], json!([]));
        assert_eq!(downloads["used_bytes"], 0);
        assert_eq!(
            downloads["storage_dir"],
            data.join("Saved").to_str().unwrap()
        );
        let storage = fixture.path().join("offline");
        library.send(json!({"type": "set_offline_storage", "id": 33, "path": storage}));
        let changed = library.event(|event| event["request_id"] == 33);
        assert_eq!(changed["storage_dir"], storage.to_str().unwrap());
        library.send(json!({"type": "clear_offline_storage", "id": 34}));
        let cleared = library.event(|event| event["request_id"] == 34);
        assert_eq!(cleared["used_bytes"], 0);
        library.send(json!({"type": "set_offline_storage", "id": 35, "path": ""}));
        let reset = library.event(|event| event["request_id"] == 35);
        assert_eq!(reset["storage_dir"], downloads["storage_dir"]);

        library.send(json!({
            "type": "detail", "id": 21, "item_id": show_page["items"][0]["id"]
        }));
        let show_detail = library.event(|event| event["request_id"] == 21);
        let seasons = show_detail["detail"]["seasons"].as_array().unwrap();
        assert_eq!(seasons.len(), 2);
        assert_eq!(seasons[0]["season_no"], 1);
        assert_eq!(seasons[1]["season_no"], 2);
        library.send(json!({
            "type": "offline_group_state", "id": 32, "item_id": seasons[0]["id"]
        }));
        let offline = library.event(|event| event["request_id"] == 32);
        assert_eq!(offline["type"], "offline_group_state");
        assert_eq!(offline["item_id"], seasons[0]["id"]);
        assert_eq!(offline["offline_group_state"]["saveable"], 0);
        assert_eq!(offline["offline_group_state"]["state"], Value::Null);
        assert_eq!(show_detail["detail"]["next_up"]["episode_no"], 1);
        library.send(json!({
            "type": "episodes", "id": 22, "season_id": seasons[0]["id"], "offset": 1, "limit": 1
        }));
        let episodes = library.event(|event| event["request_id"] == 22);
        assert_eq!(episodes["total"], 2);
        assert_eq!(episodes["offset"], 1);
        assert_eq!(episodes["items"][0]["episode_no"], 2);
        library.send(json!({
            "type": "detail", "id": 23, "item_id": episodes["items"][0]["id"]
        }));
        let episode = library.event(|event| event["request_id"] == 23);
        assert_eq!(episode["detail"]["item"]["kind"], "episode");
        assert_eq!(episode["detail"]["parent_title"], "Northern Lights");

        library.send(json!({
            "type": "following_episode", "id": 25, "item_id": show_detail["detail"]["next_up"]["id"]
        }));
        let next = library.event(|event| event["request_id"] == 25);
        assert_eq!(next["items"][0]["id"], episode["detail"]["item"]["id"]);

        library.send(json!({
            "type": "following_episode", "id": 26, "item_id": next["items"][0]["id"]
        }));
        let next_season = library.event(|event| event["request_id"] == 26);
        assert_eq!(next_season["items"][0]["season_no"], 2);
        assert_eq!(next_season["items"][0]["episode_no"], 1);
        library.send(json!({
            "type": "following_episode", "id": 27, "item_id": next_season["items"][0]["id"]
        }));
        let last = library.event(|event| event["request_id"] == 27);
        assert_eq!(last["items"], json!([]));

        let export_folder = fixture.path().join("exported episodes");
        fs::create_dir(&export_folder).unwrap();
        let first = export_folder.join("Northern Lights S01E01.mp4");
        let second = export_folder.join("Northern Lights S01E02.mp4");
        fs::write(&first, b"existing first").unwrap();
        library.send(json!({
            "type": "export_item", "id": 41, "item_id": seasons[0]["id"], "path": export_folder
        }));
        let conflict = library.event(|event| event["request_id"] == 41);
        assert_eq!(conflict["type"], "export_conflict");
        assert_eq!(conflict["paths"], json!([first]));
        fs::write(&second, b"existing second").unwrap();
        library.send(json!({
            "type": "export_item", "id": 42, "item_id": show_page["items"][0]["id"],
            "path": export_folder, "replacing": [first]
        }));
        let conflict = library.event(|event| event["request_id"] == 42);
        assert_eq!(conflict["type"], "export_conflict");
        assert_eq!(conflict["paths"], json!([first, second]));
        assert_eq!(fs::read(&first).unwrap(), b"existing first");
        assert_eq!(fs::read(&second).unwrap(), b"existing second");
        assert_eq!(fs::read_dir(&export_folder).unwrap().count(), 2);

        library.send(json!({
            "type": "export_item", "id": 43, "item_id": show_page["items"][0]["id"],
            "path": export_folder, "replacing": [first, second]
        }));
        let exported = library.event(|event| event["request_id"] == 43);
        assert_eq!(exported["type"], "downloads");
        let rows = exported["downloads"].as_array().unwrap();
        assert_eq!(rows.len(), 3);
        assert!(rows.iter().all(|row| row["kind"] == "export"));
        assert_eq!(exported["used_bytes"], 0);

        let probe = json!({
            "container": "Matroska",
            "duration_ms": 5_700_000,
            "video": [{"codec": "hevc", "width": 3840, "height": 2160, "hdr": "HDR10"}],
            "audio": [{"codec": "aac", "commentary": true}],
            "subtitles": [{"format": "SRT", "forced": true, "sdh": true}]
        });
        let metadata = VideoDetail::from(Detail {
            meta_json: json!({"genres": ["Drama"], "cast": ["An Example"]}).to_string(),
            poster_full: "/catalog/poster.jpg".into(),
            runtime_min: Some(95),
            files: vec![
                huehuecoyotl_core::FileInfo {
                    probe_json: probe.to_string(),
                    ..Default::default()
                },
                huehuecoyotl_core::FileInfo {
                    probe_json: "{invalid".into(),
                    ..Default::default()
                },
            ],
            ..Default::default()
        });
        assert_eq!(metadata.genres, ["Drama"]);
        assert_eq!(metadata.cast, ["An Example"]);
        assert_eq!(metadata.poster, "/catalog/poster.jpg");
        assert_eq!(metadata.runtime_min, Some(95));
        assert_eq!(metadata.files[0].probe.as_ref(), Some(&probe));
        assert_eq!(metadata.files[0].width, Some(3840));
        assert!(metadata.files[1].probe.is_none());

        library.send(json!({
            "type": "play", "id": 4, "item_id": movie_id
        }));
        let ticket = library.event(|event| event["request_id"] == 4);
        assert_eq!(ticket["path"], movie.to_str().unwrap());
        assert_eq!(ticket["item_id"], movie_id);
        assert_eq!(
            ticket["subtitles"],
            json!([{"path": sidecar, "language": "ger", "forced": true}])
        );
        let playback_id = ticket["ticket"].clone();
        library.send(json!({
            "type": "set_track_preferences", "ticket": playback_id,
            "track_preferences": {"audio_lang": "en", "sub_lang": "", "sub_off": true}
        }));
        library.send(json!({
            "type": "progress", "ticket": playback_id, "position_ms": 29_000,
            "duration_ms": 100_000, "state": "paused"
        }));
        library.flush();
        library.send(json!({"type": "continue_watching", "id": 5}));
        let recent = library.event(|event| event["request_id"] == 5);
        assert_eq!(recent["recent"], json!([]));

        library.send(json!({
            "type": "progress", "ticket": playback_id, "position_ms": 42_000,
            "duration_ms": 100_000, "state": "paused"
        }));
        library.send(json!({"type": "release_ticket", "ticket": playback_id}));
        library.flush();
        drop(library);

        let reopened = TestLibrary::open(&data);
        reopened.send(json!({"type": "sources", "id": 6}));
        let sources = reopened.event(|event| event["request_id"] == 6);
        assert_eq!(sources["sources"][0]["id"], source_id);

        reopened.send(json!({"type": "play", "id": 24, "item_id": movie_id}));
        let playback = reopened.event(|event| event["request_id"] == 24);
        assert_eq!(
            playback["track_preferences"],
            json!({"audio_lang": "eng", "sub_lang": "", "sub_off": true})
        );
        assert!(
            playback["audio_languages"]
                .as_array()
                .unwrap()
                .contains(&json!("eng"))
        );
        assert_eq!(playback["subtitles"], ticket["subtitles"]);
        reopened.send(json!({"type": "release_ticket", "ticket": playback["ticket"]}));

        reopened.send(json!({"type": "continue_watching", "id": 7}));
        let recent = reopened.event(|event| event["request_id"] == 7);
        assert_eq!(recent["recent"][0]["id"], movie_id);
        assert_eq!(recent["recent"][0]["position_ms"], 42_000);

        reopened.send(json!({"type": "open_path", "id": 8, "path": movie}));
        let resume = reopened.event(|event| event["request_id"] == 8);
        assert_eq!(resume["resume_ms"], 42_000);
        reopened.send(json!({
            "type": "progress", "ticket": resume["ticket"], "position_ms": 92_000,
            "duration_ms": 100_000, "state": "playing"
        }));
        reopened.flush();
        reopened.send(json!({"type": "continue_watching", "id": 9}));
        let recent = reopened.event(|event| event["request_id"] == 9);
        assert_eq!(recent["recent"], json!([]));
        reopened.send(json!({"type": "browse", "id": 10, "kind": "movie", "offset": 0}));
        let watched = reopened.event(|event| event["request_id"] == 10);
        assert_eq!(watched["items"][0]["watched"], true);

        reopened.send(json!({"type": "set_watched", "item_id": movie_id, "watched": false}));
        reopened.flush();
        reopened.send(json!({"type": "browse", "id": 11, "kind": "movie", "offset": 0}));
        let unwatched = reopened.event(|event| event["request_id"] == 11);
        assert_eq!(unwatched["items"][0]["watched"], false);
        reopened.send(json!({"type": "play", "id": 12, "item_id": movie_id}));
        assert_eq!(
            reopened.event(|event| event["request_id"] == 12)["resume_ms"],
            0
        );

        reopened.send(json!({"type": "remove_folder", "id": 13, "source_id": source_id}));
        let removed = reopened.event(|event| event["request_id"] == 13);
        assert_eq!(removed["sources"], json!([]));
        assert!(movie.is_file());
        drop(reopened);

        matching::verify(&root, &root, 2, 3);
        matching::verify_afp();
    }
}
