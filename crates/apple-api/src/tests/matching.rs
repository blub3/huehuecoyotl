use super::{Arc, Duration, Instant, Path, TestLibrary, Value, json, mpsc};
use async_trait::async_trait;
use bytes::Bytes;
use huehuecoyotl_metadata::{
    Candidate, Details, EpisodeDetails, MediaType, MetaError, MetadataProvider, Result,
    SeasonDetails, SeasonRef,
};
use std::sync::Mutex;

struct FakeTmdb {
    seasons: Vec<(u16, u16)>,
    old_movie_started: mpsc::Sender<()>,
    release_old_movie: Mutex<mpsc::Receiver<()>>,
}

fn candidate(id: i64, title: &str) -> Candidate {
    Candidate {
        id,
        title: title.into(),
        year: Some(2021),
        poster_path: Some("/fixture.jpg".into()),
        ..Default::default()
    }
}

#[async_trait]
impl MetadataProvider for FakeTmdb {
    async fn validate(&self) -> Result<()> {
        Ok(())
    }

    async fn search(
        &self,
        kind: MediaType,
        title: &str,
        year: Option<u16>,
    ) -> Result<Vec<Candidate>> {
        Ok(match (kind, title, year) {
            (MediaType::Movie, "Controlled Movie", Some(2021)) => vec![
                candidate(101, "Original Movie Match"),
                candidate(102, "Corrected Movie"),
            ],
            (MediaType::Show, "Controlled Show", _) => vec![
                candidate(201, "Original Show Match"),
                candidate(202, "Corrected Show"),
            ],
            _ => vec![],
        })
    }

    async fn details(&self, kind: MediaType, id: i64) -> Result<Details> {
        let title = match (kind, id) {
            (MediaType::Movie, 101) => {
                let _ = self.old_movie_started.send(());
                self.release_old_movie
                    .lock()
                    .unwrap()
                    .recv_timeout(Duration::from_secs(8))
                    .map_err(|error| MetaError::Other(error.to_string()))?;
                "Original Movie Match"
            }
            (MediaType::Movie, 102) => "Corrected Movie",
            (MediaType::Show, 201) => "Original Show Match",
            (MediaType::Show, 202) => "Corrected Show",
            (MediaType::Show, 203) => "Movie Reclassified as Show",
            _ => return Err(MetaError::NotFound),
        };
        Ok(Details {
            id,
            title: title.into(),
            year: Some(2021),
            overview: format!("Metadata for {title}"),
            seasons: if kind == MediaType::Show {
                self.seasons
                    .iter()
                    .map(|&(season_no, count)| SeasonRef {
                        season_no,
                        name: format!("Season {season_no}"),
                        // The corrected match lacks the last episode of its first season.
                        episode_count: if id == 202 && season_no == self.seasons[0].0 {
                            count - 1
                        } else {
                            count
                        },
                        ..Default::default()
                    })
                    .collect()
            } else {
                vec![]
            },
            ..Default::default()
        })
    }

    async fn season(&self, show: i64, season_no: u16) -> Result<SeasonDetails> {
        if show == 203 {
            return Err(MetaError::NotFound);
        }
        let count = self
            .seasons
            .iter()
            .find_map(|&(no, count)| (no == season_no).then_some(count))
            .ok_or(MetaError::NotFound)?;
        let count = if show == 202 && season_no == self.seasons[0].0 {
            count - 1
        } else {
            count
        };
        Ok(SeasonDetails {
            season_no,
            episodes: (1..=count)
                .map(|episode_no| EpisodeDetails {
                    episode_no,
                    title: format!("Episode {episode_no}"),
                    ..Default::default()
                })
                .collect(),
            ..Default::default()
        })
    }

    async fn image(&self, _path: &str, _size: &str) -> Result<Bytes> {
        Err(MetaError::NotFound)
    }

    async fn find_imdb(&self, id: &str) -> Result<Vec<(MediaType, Candidate)>> {
        Ok(if id == "tt1234567" {
            vec![(MediaType::Show, candidate(202, "Corrected Show"))]
        } else {
            vec![]
        })
    }
}

struct MatchTest {
    library: TestLibrary,
    request_id: u64,
}

impl MatchTest {
    fn request(&mut self, kind: &str, mut input: Value) -> Value {
        self.request_id += 1;
        input["type"] = json!(kind);
        input["id"] = json!(self.request_id);
        self.library.send(input);
        self.library
            .event(|event| event["request_id"] == self.request_id)
    }

    fn matching(&mut self, kind: &str, input: Value, action: &str) -> Value {
        let event = self.request(kind, input);
        assert_eq!(event["matching"]["action"], action);
        event["matching"]["data"].clone()
    }

    fn scan(&mut self, path: &Path) -> i64 {
        let event = self.request("add_folder", json!({"path": path}));
        let id = event["sources"]
            .as_array()
            .unwrap()
            .iter()
            .find(|source| source["root"] == path.to_str().unwrap())
            .unwrap()["id"]
            .as_i64()
            .unwrap();
        self.wait_for_scan(id);
        id
    }

    fn wait_for_scan(&self, id: i64) {
        self.library.event(|event| {
            event["type"] == "scan" && event["running"] == false && event["source_id"] == id
        });
    }

    fn detail(&mut self, item: i64) -> Value {
        self.request("detail", json!({"item_id": item}))["detail"].clone()
    }

    fn wait_for_title(&mut self, item: i64, title: &str) -> Value {
        let deadline = Instant::now() + Duration::from_secs(8);
        loop {
            let detail = self.detail(item);
            if detail["item"]["title"] == title {
                return detail;
            }
            assert!(Instant::now() < deadline, "timed out waiting for {title}");
            std::thread::sleep(Duration::from_millis(40));
        }
    }

    fn choose(&mut self, item: i64, choice: Value) -> i64 {
        self.matching(
            "match_choose",
            json!({"item_id": item, "choice": choice}),
            "choose",
        )["newItemId"]
            .as_i64()
            .unwrap()
    }
}

pub(super) fn verify(movie_root: &Path, show_root: &Path, season_count: usize, episode_count: u64) {
    let data = tempfile::tempdir().unwrap();
    let mut test = MatchTest {
        library: TestLibrary::open(data.path()),
        request_id: 0,
    };
    let movie_source = test.scan(movie_root);
    let show_source = (show_root != movie_root).then(|| test.scan(show_root));
    let movie = test.request("browse", json!({"kind": "movie", "offset": 0}))["items"][0]["id"]
        .as_i64()
        .unwrap();
    let show = test.request("browse", json!({"kind": "show", "offset": 0}))["items"][0]["id"]
        .as_i64()
        .unwrap();
    let original_show = test.detail(show);
    let seasons = original_show["seasons"].as_array().unwrap();
    assert_eq!(seasons.len(), season_count);
    let season_sizes: Vec<(u16, u16)> = seasons
        .iter()
        .map(|season| {
            let page = test.request(
                "episodes",
                json!({"season_id": season["id"], "offset": 0, "limit": 40}),
            );
            (
                season["season_no"].as_u64().unwrap() as u16,
                page["total"].as_u64().unwrap() as u16,
            )
        })
        .collect();
    assert_eq!(
        season_sizes
            .iter()
            .map(|&(_, count)| u64::from(count))
            .sum::<u64>(),
        episode_count
    );
    let episode = original_show["next_up"]["id"].as_i64().unwrap();
    let movie_path = test.request("play", json!({"item_id": movie}))["path"].clone();
    let play = test.request("play", json!({"item_id": episode}));
    let episode_path = play["path"].clone();
    for (path, root) in [(&movie_path, movie_root), (&episode_path, show_root)] {
        let path = Path::new(path.as_str().unwrap());
        assert!(path.starts_with(root) && path.is_file());
    }
    test.library.send(json!({
        "type": "progress", "ticket": play["ticket"], "position_ms": 42_000,
        "duration_ms": 100_000, "state": "paused"
    }));
    test.library.flush();

    let (started_tx, started_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let provider = Arc::new(FakeTmdb {
        seasons: season_sizes.clone(),
        old_movie_started: started_tx,
        release_old_movie: Mutex::new(release_rx),
    });
    unsafe { &*test.library.core }.set_provider(provider);

    let movie_search = test.matching(
        "match_search",
        json!({"item_id": movie, "kind": "movie", "text": "Controlled Movie", "year": 2021}),
        "search",
    );
    assert_eq!(movie_search["candidates"].as_array().unwrap().len(), 2);
    assert_eq!(
        test.choose(movie, json!({"id": "101", "kind": "movie"})),
        movie
    );
    started_rx
        .recv_timeout(Duration::from_secs(8))
        .expect("old details in flight");

    let new_movie = test.matching(
        "match_search",
        json!({"item_id": movie, "kind": "movie", "text": "https://www.themoviedb.org/movie/102"}),
        "search",
    );
    assert_eq!(new_movie["current"]["tmdbId"], 101);
    assert_eq!(new_movie["candidates"][0]["id"], "102");
    let preview = test.matching(
        "match_preview",
        json!({"item_id": movie, "choice": {"id": "102", "kind": "movie"}}),
        "preview",
    );
    assert_eq!(preview["change"], "none");
    assert_eq!(
        test.choose(movie, json!({"id": "102", "kind": "movie"})),
        movie
    );
    release_tx.send(()).unwrap();
    test.wait_for_title(movie, "Corrected Movie");
    assert_eq!(
        test.request("play", json!({"item_id": movie}))["path"],
        movie_path
    );

    let show_search = test.matching(
        "match_search",
        json!({"item_id": show, "kind": "show", "text": "Controlled Show"}),
        "search",
    );
    assert!(
        show_search["candidates"]
            .as_array()
            .unwrap()
            .iter()
            .any(|entry| entry["id"] == "201")
    );
    assert_eq!(
        test.choose(show, json!({"id": "201", "kind": "show"})),
        show
    );
    test.wait_for_title(show, "Original Show Match");
    let new_show = test.matching(
        "match_search",
        json!({"item_id": show, "kind": "show", "text": "tt1234567"}),
        "search",
    );
    assert_eq!(new_show["current"]["tmdbId"], 201);
    assert_eq!(new_show["candidates"][0]["id"], "202");
    let preview = test.matching(
        "match_preview",
        json!({"item_id": show, "choice": {"id": "202", "kind": "show"}}),
        "preview",
    );
    let (first_season, last_episode) = season_sizes[0];
    assert_eq!(
        preview["missing"],
        json!([format!("S{first_season:02}E{last_episode:02}")])
    );
    assert_eq!(
        test.choose(show, json!({"id": "202", "kind": "show"})),
        show
    );
    let detail = test.wait_for_title(show, "Corrected Show");
    let corrected_seasons = detail["seasons"].as_array().unwrap();
    assert_eq!(corrected_seasons.len(), season_count);
    let available: u64 = corrected_seasons
        .iter()
        .map(|season| {
            let page = test.request(
                "episodes",
                json!({"season_id": season["id"], "offset": 0, "limit": 40}),
            );
            page["items"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|episode| episode["on_disk"] == true)
                .count() as u64
        })
        .sum();
    assert_eq!(available, episode_count);
    let resumed = test.request("play", json!({"item_id": episode}));
    assert_eq!(resumed["path"], episode_path);
    let history = test.request("continue_watching", json!({}));
    assert!(
        history["recent"]
            .as_array()
            .unwrap()
            .iter()
            .any(|entry| { entry["id"] == episode && entry["position_ms"] == 42_000 })
    );

    for source in std::iter::once(movie_source).chain(show_source) {
        test.library
            .send(json!({"type": "rescan", "source_id": source}));
        test.wait_for_scan(source);
    }
    let kept = test.matching(
        "match_search",
        json!({"item_id": movie, "kind": "movie", "text": "Controlled Movie", "year": 2021}),
        "search",
    );
    assert_eq!(kept["current"]["tmdbId"], 102);
    assert_eq!(kept["current"]["locked"], true);
    assert!(
        kept["candidates"]
            .as_array()
            .unwrap()
            .iter()
            .any(|item| item["id"] == "102" && item["current"] == true)
    );
    let kept_show = test.matching(
        "match_search",
        json!({"item_id": show, "kind": "show", "text": "Controlled Show"}),
        "search",
    );
    assert_eq!(kept_show["current"]["tmdbId"], 202);
    assert_eq!(kept_show["current"]["locked"], true);
    let again = test.matching("match_again", json!({"item_id": movie}), "again");
    assert_eq!(again["result"], "notFound");
    let unchanged = test.matching(
        "match_search",
        json!({"item_id": movie, "kind": "movie", "text": "Controlled Movie", "year": 2021}),
        "search",
    );
    assert_eq!(unchanged["current"]["locked"], true);
    assert_eq!(unchanged["current"]["tmdbId"], 102);

    if show_root == movie_root {
        let preview = test.matching(
            "match_preview",
            json!({"item_id": movie, "choice": {"id": "203", "kind": "show"}}),
            "preview",
        );
        assert_eq!(preview["change"], "toShow");
        let file = &preview["files"][0];
        assert_eq!(file["fixed"], true);
        let converted = test.choose(
            movie,
            json!({
                "id": "203", "kind": "show",
                "files": [{"file_id": file["fileId"], "season": 1, "episode": 1}]
            }),
        );
        assert_eq!(test.detail(converted)["item"]["kind"], "show");
        assert_eq!(
            test.request("play", json!({"item_id": converted}))["path"],
            movie_path
        );
    }
}

pub(super) fn verify_afp() {
    let (Some(movie), Some(show)) = (
        std::env::var_os("COYOTL_TEST_AFP_MOVIE_FOLDER"),
        std::env::var_os("COYOTL_TEST_AFP_SHOW_FOLDER"),
    ) else {
        return;
    };
    verify(Path::new(&movie), Path::new(&show), 4, 40);
    println!(
        "AFP movie and show rematches passed with a test TMDB provider; four seasons and 40 episodes stayed available."
    );
}
