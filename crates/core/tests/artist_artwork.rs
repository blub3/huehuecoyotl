use std::io::Cursor;
use std::path::Path;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, unbounded};
use huehuecoyotl_core::{Core, Event};
use huehuecoyotl_library::rusqlite::Connection;
use serde_json::Value;

fn reply(rx: &Receiver<Event>, id: u64) -> Result<Value, String> {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        match rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
            Ok(Event::MusicDetail {
                request_id,
                kind,
                json,
            }) if request_id == id && kind == "artistArtwork" => {
                return Ok(serde_json::from_str(&json).unwrap());
            }
            Ok(Event::Error {
                request_id,
                message,
                ..
            }) if request_id == id => return Err(message),
            Ok(_) => {}
            Err(error) => panic!("Artwork request {id}: {error}"),
        }
    }
}

fn open(path: &Path) -> (Core, Receiver<Event>) {
    let (tx, rx) = unbounded();
    let core = Core::open(path, "en-US", move |event| {
        let _ = tx.send(event);
    })
    .unwrap();
    (core, rx)
}

#[test]
fn selected_cover_survives_relaunch_rescan_and_match_changes() {
    let directory = tempfile::tempdir().unwrap();
    let cache = directory.path().join("artwork/2");
    std::fs::create_dir_all(&cache).unwrap();
    let source = cache.join("poster.png");
    let mut bytes = Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(image::RgbImage::new(120, 120))
        .write_to(&mut bytes, image::ImageFormat::Png)
        .unwrap();
    let bytes = bytes.into_inner();
    std::fs::write(&source, &bytes).unwrap();
    let (core, rx) = open(directory.path());
    let db = Connection::open(directory.path().join("library.db")).unwrap();
    db.pragma_update(None, "foreign_keys", true).unwrap();
    db.execute_batch(
        "INSERT INTO item(id,kind,title,group_key) VALUES (10,'artist','Artist A','artist:a');
         INSERT INTO item(id,kind,title,parent_id) VALUES (2,'album','Album A',10);
         INSERT INTO external_id(item_id,provider,kind,value) VALUES (10,'musicbrainz','artist','artist-a');",
    )
    .unwrap();
    for role in ["poster", "poster_grid"] {
        db.execute(
            "INSERT INTO artwork(item_id,role,local_path,width,height) VALUES (2,?1,?2,120,120)",
            (role, source.to_str().unwrap()),
        )
        .unwrap();
    }
    core.artist_artwork(1, 10, false);
    let initial = reply(&rx, 1).unwrap();
    let collection = &initial["collection"];
    assert_eq!(collection["choice"]["mode"], "automatic");
    let covers = collection["pictures"].as_array().unwrap();
    assert_eq!(covers.len(), 1);
    assert_eq!(covers[0]["kind"], "cover");
    let cover_id = covers[0]["id"].as_str().unwrap();
    let subject = collection["subject"].as_str().unwrap().to_owned();

    core.artist_background(
        2,
        10,
        subject.clone(),
        "manual".into(),
        Some(cover_id.into()),
        0.3,
    );
    let selected = reply(&rx, 2).unwrap();
    let selection = selected["collection"]["choice"]["pictureId"]
        .as_str()
        .unwrap();
    let pictures = selected["collection"]["pictures"].as_array().unwrap();
    assert_eq!(
        pictures.len(),
        1,
        "the saved copy replaces the cached tier in the gallery"
    );
    assert_eq!(pictures[0]["id"], selection);
    assert_eq!(
        std::fs::read(pictures[0]["path"].as_str().unwrap()).unwrap(),
        bytes
    );

    db.execute("DELETE FROM item WHERE id = 2", []).unwrap();
    std::fs::remove_file(source).unwrap();
    drop(core);
    let (core, rx) = open(directory.path());
    core.artist_artwork(3, 10, true);
    let restored = reply(&rx, 3).unwrap();
    assert_eq!(restored["collection"]["choice"]["position"], 0.3);
    assert_eq!(restored["collection"]["choice"]["pictureId"], selection);
    let restored = &restored["collection"]["pictures"][0];
    assert_eq!(restored["album"], "Album A");
    assert_eq!(
        std::fs::read(restored["path"].as_str().unwrap()).unwrap(),
        bytes
    );

    db.execute(
        "UPDATE external_id SET value='artist-b' WHERE item_id=10",
        [],
    )
    .unwrap();
    core.artist_background(4, 10, subject.clone(), "off".into(), None, 0.5);
    assert!(reply(&rx, 4).is_err());
    core.artist_artwork(5, 10, false);
    let other = reply(&rx, 5).unwrap();
    assert_eq!(other["collection"]["choice"]["mode"], "automatic");
    assert_eq!(other["collection"]["pictures"].as_array().unwrap().len(), 0);

    db.execute(
        "UPDATE external_id SET value='artist-a' WHERE item_id=10",
        [],
    )
    .unwrap();
    core.artist_artwork(6, 10, false);
    assert_eq!(
        reply(&rx, 6).unwrap()["collection"]["choice"]["pictureId"],
        selection
    );
    core.artist_background(7, 10, subject.clone(), "off".into(), None, 0.5);
    assert_eq!(
        reply(&rx, 7).unwrap()["collection"]["choice"]["mode"],
        "off"
    );
    core.artist_background(8, 10, subject, "automatic".into(), None, 0.5);
    assert_eq!(
        reply(&rx, 8).unwrap()["collection"]["choice"]["mode"],
        "automatic"
    );
}
