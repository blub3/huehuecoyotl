use std::ffi::{CStr, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::ptr;
use std::sync::Arc;

use huehuecoyotl_core::{Core, Event};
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
                    .filter(|source| source.kind == "local")
                    .map(|source| Source {
                        id: source.id,
                        name: source.name,
                        root: source.root,
                        files: source.files,
                        scanning: source.scanning,
                        online: source.online,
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
                items: items
                    .into_iter()
                    .map(|item| Item {
                        id: item.id,
                        title: item.title,
                        year: item.year,
                        on_disk: item.on_disk,
                    })
                    .collect(),
            },
            Event::Playback { request_id, ticket } => Message::Playback {
                request_id,
                path: (!ticket.is_network).then_some(ticket.url),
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
    Playback {
        request_id: u64,
        path: Option<String>,
    },
    Scan {
        source_id: i64,
        running: bool,
        message: String,
    },
    Changed,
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
    files: i64,
    scanning: bool,
    online: bool,
}

#[derive(Serialize)]
struct Item {
    id: i64,
    title: String,
    year: Option<i64>,
    on_disk: bool,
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
    },
    Play {
        id: u64,
        item_id: i64,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum BrowseKind {
    Movie,
    Show,
}

impl Request {
    fn submit(self, core: &Core) {
        match self {
            Self::Sources { id } => core.libraries(id),
            Self::AddFolder { id, path } => core.add_library(id, &path, "video"),
            Self::RemoveFolder { id, source_id } => core.remove_library(id, source_id),
            Self::Rescan { source_id } => core.rescan(source_id),
            Self::Browse { id, kind, offset } => {
                let kind = match kind {
                    BrowseKind::Movie => "movie",
                    BrowseKind::Show => "show",
                };
                core.browse_items(id, kind, 0, "title", "", offset, 100);
            }
            Self::Play { id, item_id } => core.open_item(id, item_id),
        }
    }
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
        Core::open(Path::new(directory), language, move |event| {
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

        fn event(&self, matches: impl Fn(&Value) -> bool) -> Value {
            let deadline = Instant::now() + Duration::from_secs(15);
            loop {
                let event = self
                    .events
                    .recv_timeout(deadline.saturating_duration_since(Instant::now()))
                    .expect("library event");
                assert_ne!(event["type"], "error", "{event}");
                if matches(&event) {
                    return event;
                }
            }
        }
    }

    impl Drop for TestLibrary {
        fn drop(&mut self) {
            unsafe { coyotl_apple_close(self.core) };
        }
    }

    #[test]
    fn scans_linux_catalog_and_opens_local_items() {
        // This is the only test in the process. Set this before starting core threads.
        unsafe { std::env::set_var("COYOTL_DISABLE_KEYSTORE", "1") };
        let fixture = tempfile::tempdir().unwrap();
        let data = fixture.path().join("data");
        let root = fixture.path().join("library");
        let episodes = root.join("Northern Lights/Season 1");
        fs::create_dir_all(&episodes).unwrap();
        let movie = root.join("Night Garden (2021).mp4");
        fs::write(&movie, b"synthetic movie").unwrap();
        fs::write(
            episodes.join("Northern Lights S01E01.mp4"),
            b"synthetic episode",
        )
        .unwrap();

        let library = TestLibrary::open(&data);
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

        library.send(json!({
            "type": "play", "id": 4, "item_id": movie_page["items"][0]["id"]
        }));
        let ticket = library.event(|event| event["request_id"] == 4);
        assert_eq!(ticket["path"], movie.to_str().unwrap());
        drop(library);

        let reopened = TestLibrary::open(&data);
        reopened.send(json!({"type": "sources", "id": 5}));
        let sources = reopened.event(|event| event["request_id"] == 5);
        assert_eq!(sources["sources"][0]["id"], source_id);

        reopened.send(json!({"type": "remove_folder", "id": 6, "source_id": source_id}));
        let removed = reopened.event(|event| event["request_id"] == 6);
        assert_eq!(removed["sources"], json!([]));
        assert!(movie.is_file());
    }
}
