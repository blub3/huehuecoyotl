//! Key-free artist enrichment for known Wikidata identities. Display only content
//! with a source and a license the app can represent.

use std::time::Duration;

use bytes::Bytes;
use reqwest::{Client, Response, Url};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::music::bounded_artwork;
use crate::musicbrainz::{Limiter, user_agent};
use crate::{MetaError, Result};

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Credit {
    pub source: String,
    pub author: String,
    pub license: String,
    pub license_url: String,
    pub changes: Option<String>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Biography {
    pub text: String,
    pub language: String,
    pub article: String,
    pub credit: Credit,
}

pub struct Portrait {
    pub data: Bytes,
    pub credit: Credit,
}

#[derive(Default)]
pub struct Artist {
    pub biography: Option<Biography>,
    pub portrait: Option<Portrait>,
}

pub struct Wikimedia {
    http: Client,
    limiter: Limiter,
}

impl Wikimedia {
    pub fn new(version: &str) -> Result<Self> {
        crate::tmdb::install_crypto_provider();
        let http = Client::builder()
            .user_agent(user_agent(version))
            .redirect(reqwest::redirect::Policy::none())
            .timeout(Duration::from_secs(20))
            .build()
            .map_err(network)?;
        Ok(Self {
            http,
            limiter: Limiter::new(Duration::from_millis(650)),
        })
    }

    async fn request(&self, url: &str, query: &[(&str, &str)]) -> Result<Response> {
        self.limiter.wait().await;
        let response = self
            .http
            .get(url)
            .query(query)
            .send()
            .await
            .map_err(network)?;
        match response.status().as_u16() {
            200 => Ok(response),
            404 => Err(MetaError::NotFound),
            429 | 503 => {
                let seconds = response
                    .headers()
                    .get("retry-after")
                    .and_then(|value| value.to_str().ok())
                    .and_then(|value| value.parse::<u64>().ok())
                    .unwrap_or(60)
                    .clamp(1, 86_400);
                self.limiter.delay(Duration::from_secs(seconds)).await;
                Err(MetaError::RateLimited(seconds))
            }
            status => Err(MetaError::Network(format!(
                "Wikimedia answered HTTP {status}"
            ))),
        }
    }

    async fn json(&self, url: &str, query: &[(&str, &str)]) -> Result<Value> {
        let response = self.request(url, query).await?;
        const LIMIT: usize = 2 * 1024 * 1024;
        let mut response = response;
        let mut data = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(network)? {
            if data.len() + chunk.len() > LIMIT {
                return Err(MetaError::Other(
                    "Wikimedia response exceeds the metadata size limit.".into(),
                ));
            }
            data.extend_from_slice(&chunk);
        }
        let value: Value =
            serde_json::from_slice(&data).map_err(|error| MetaError::Other(error.to_string()))?;
        if value.get("error").is_some() {
            return Err(MetaError::Other(
                "Wikimedia could not complete the request.".into(),
            ));
        }
        Ok(value)
    }

    pub async fn artist(&self, mbid: &str, qid: &str, language: &str) -> Result<Artist> {
        if !valid_mbid(mbid) || !valid_qid(qid) {
            return Ok(Artist::default());
        }
        let value = self
            .json(
                "https://www.wikidata.org/w/api.php",
                &[
                    ("action", "wbgetentities"),
                    ("ids", qid),
                    ("props", "claims|sitelinks"),
                    ("format", "json"),
                    ("formatversion", "2"),
                ],
            )
            .await?;
        let entity = &value["entities"][qid];
        if entity["id"] != qid || !matches_artist(entity, mbid) {
            return Ok(Artist::default());
        }

        let preferred = language
            .split(['-', '_'])
            .next()
            .unwrap_or("en")
            .to_ascii_lowercase();
        let mut biography = None;
        for locale in [preferred.as_str(), "en"] {
            if !(2..=3).contains(&locale.len()) || !locale.bytes().all(|c| c.is_ascii_lowercase()) {
                continue;
            }
            if let Some(title) = entity["sitelinks"][format!("{locale}wiki")]["title"].as_str() {
                biography = missing(self.biography(qid, locale, title).await)?.flatten();
                if biography.is_some() {
                    break;
                }
            }
            if preferred == "en" {
                break;
            }
        }

        let mut portrait = None;
        for name in claims(entity, "P18").take(3) {
            portrait = missing(self.portrait(name).await)?.flatten();
            if portrait.is_some() {
                break;
            }
        }
        Ok(Artist {
            biography,
            portrait,
        })
    }

    async fn biography(&self, qid: &str, locale: &str, title: &str) -> Result<Option<Biography>> {
        let host = format!("{locale}.wikipedia.org");
        let value = self
            .json(
                &format!("https://{host}/w/api.php"),
                &[
                    ("action", "query"),
                    ("format", "json"),
                    ("formatversion", "2"),
                    ("redirects", "1"),
                    ("titles", title),
                    ("prop", "extracts|info|pageprops"),
                    ("inprop", "url"),
                    ("exintro", "1"),
                    ("explaintext", "1"),
                    ("meta", "siteinfo"),
                    ("siprop", "rightsinfo"),
                ],
            )
            .await?;
        Ok(parse_biography(&value, qid, &host, locale))
    }

    async fn portrait(&self, name: &str) -> Result<Option<Portrait>> {
        let title = format!("File:{name}");
        let value = self
            .json(
                "https://commons.wikimedia.org/w/api.php",
                &[
                    ("action", "query"),
                    ("format", "json"),
                    ("formatversion", "2"),
                    ("titles", &title),
                    ("redirects", "1"),
                    ("prop", "imageinfo"),
                    ("iiprop", "url|mime|extmetadata"),
                ],
            )
            .await?;
        let Some((image, credit)) = parse_portrait(&value) else {
            return Ok(None);
        };
        let response = self.request(image.as_str(), &[]).await?;
        Ok(Some(Portrait {
            data: bounded_artwork(response).await?,
            credit,
        }))
    }
}

fn missing<T>(result: Result<T>) -> Result<Option<T>> {
    match result {
        Ok(value) => Ok(Some(value)),
        Err(MetaError::NotFound) => Ok(None),
        Err(error) => Err(error),
    }
}

fn network(error: reqwest::Error) -> MetaError {
    MetaError::Network(error.without_url().to_string())
}

pub(crate) fn valid_mbid(id: &str) -> bool {
    id.len() == 36
        && id.bytes().enumerate().all(|(index, ch)| {
            if matches!(index, 8 | 13 | 18 | 23) {
                ch == b'-'
            } else {
                ch.is_ascii_hexdigit()
            }
        })
}

fn valid_qid(id: &str) -> bool {
    let Some(number) = id.strip_prefix('Q') else {
        return false;
    };
    !number.is_empty() && number.len() <= 16 && number.bytes().all(|ch| ch.is_ascii_digit())
}

pub(crate) fn qid_from_url(url: &str) -> Option<String> {
    let url = Url::parse(url).ok()?;
    if !matches!(url.scheme(), "https" | "http") || url.host_str()? != "www.wikidata.org" {
        return None;
    }
    let id = url
        .path()
        .strip_prefix("/wiki/")
        .or_else(|| url.path().strip_prefix("/entity/"))?;
    valid_qid(id).then(|| id.to_owned())
}

fn claims<'a>(entity: &'a Value, property: &str) -> impl Iterator<Item = &'a str> {
    entity["claims"][property]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|claim| claim["rank"] != "deprecated")
        .filter_map(|claim| claim["mainsnak"]["datavalue"]["value"].as_str())
}

fn matches_artist(entity: &Value, mbid: &str) -> bool {
    claims(entity, "P434").all(|id| id.eq_ignore_ascii_case(mbid))
}

fn source_url(value: &str, host: &str, path: &str) -> Option<Url> {
    let url = Url::parse(value).ok()?;
    (url.scheme() == "https"
        && url.host_str() == Some(host)
        && url.username().is_empty()
        && url.password().is_none()
        && url.port().is_none()
        && url.path().starts_with(path))
    .then_some(url)
}

fn parse_biography(value: &Value, qid: &str, host: &str, locale: &str) -> Option<Biography> {
    let page = &value["query"]["pages"][0];
    let props = &page["pageprops"];
    if props["wikibase_item"] != qid || props.get("disambiguation").is_some() {
        return None;
    }
    let article = source_url(page["canonicalurl"].as_str()?, host, "/wiki/")?;
    let revision = page["lastrevid"].as_u64()?;
    let mut source = article.clone();
    source
        .query_pairs_mut()
        .clear()
        .append_pair("oldid", &revision.to_string());
    let rights = value["query"]["rightsinfo"]["url"].as_str()?;
    let (license, license_url) = commons_license(rights)?;
    if !license.starts_with("CC BY-SA ") {
        return None;
    }
    let intro = page["extract"].as_str()?.trim();
    if intro.is_empty() {
        return None;
    }
    let text = intro.lines().find(|line| !line.trim().is_empty())?.trim();
    let preview: String = text.chars().take(1500).collect();
    let changes = (preview.len() != intro.len()).then(|| "Excerpt shortened".into());
    Some(Biography {
        text: preview,
        language: locale.into(),
        article: article.into(),
        credit: Credit {
            source: source.into(),
            author: "Wikipedia contributors".into(),
            license,
            license_url,
            changes,
        },
    })
}

fn parse_portrait(value: &Value) -> Option<(Url, Credit)> {
    let info = &value["query"]["pages"][0]["imageinfo"][0];
    if !matches!(
        info["mime"].as_str()?,
        "image/jpeg" | "image/png" | "image/webp"
    ) {
        return None;
    }
    let meta = &info["extmetadata"];
    let field = |key| {
        meta[key]["value"]
            .as_str()
            .map(str::trim)
            .filter(|s| !s.is_empty())
    };
    // Commons commonly puts the standard Creative Commons license template
    // and the Flickr review in Permission. A custom permission note without
    // a recognized template needs review rather than automatic display.
    if field("Restrictions").is_some()
        || field("Permission").is_some_and(|notice| !notice.contains("licensetpl_link"))
    {
        return None;
    }
    let author = credit_text(field("Attribution").or_else(|| field("Artist"))?)?;
    let (license, license_url) = commons_license(field("LicenseUrl")?)?;
    let source = source_url(
        info["descriptionurl"].as_str()?,
        "commons.wikimedia.org",
        "/wiki/File:",
    )?;
    let mut image = source_url(
        info["url"].as_str()?,
        "upload.wikimedia.org",
        "/wikipedia/commons/",
    )?;
    image.set_query(None);
    let changes = field("Categories")
        .and_then(|categories| {
            categories.split('|').find_map(|category| match category {
                "Extracted images" => Some("Extracted from another Commons file"),
                "Retouched pictures" => Some("Retouched source image"),
                _ => None,
            })
        })
        .map(str::to_owned);
    Some((
        image,
        Credit {
            source: source.into(),
            author,
            license,
            license_url,
            changes,
        },
    ))
}

/// Render author metadata as plain text only. Reject unknown or incomplete entities and
/// credits with requested wording we cannot safely reconstruct.
fn credit_text(html: &str) -> Option<String> {
    if html.len() > 2048 {
        return None;
    }
    let mut text = String::new();
    let mut tag = false;
    for ch in html.chars() {
        match ch {
            '<' => tag = true,
            '>' => {
                tag = false;
                text.push(' ');
            }
            _ if !tag => text.push(ch),
            _ => {}
        }
    }
    let text = text
        .replace("&amp;", "&")
        .replace("&nbsp;", " ")
        .replace("&#160;", " ")
        .replace("&#39;", "'")
        .replace("&quot;", "\"");
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ");
    (!tag && !text.is_empty() && !text.contains("&#")).then_some(text)
}

fn commons_license(url: &str) -> Option<(String, String)> {
    let url = Url::parse(url).ok()?;
    if !matches!(url.scheme(), "http" | "https")
        || url.host_str() != Some("creativecommons.org")
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port().is_some()
    {
        return None;
    }
    let mut segments: Vec<_> = url.path().trim_end_matches('/').split('/').collect();
    if segments
        .last()
        .is_some_and(|part| *part == "deed" || part.starts_with("deed."))
    {
        segments.pop();
    }
    let (path, label) = match segments[..] {
        [
            "",
            "licenses",
            kind @ ("by" | "by-sa"),
            version @ ("2.0" | "2.5" | "3.0" | "4.0"),
        ] => (
            format!("/licenses/{kind}/{version}/"),
            format!("CC {} {version}", kind.to_ascii_uppercase()),
        ),
        ["", "publicdomain", "zero", "1.0"] => ("/publicdomain/zero/1.0/".into(), "CC0 1.0".into()),
        _ => return None,
    };
    Some((label, format!("https://creativecommons.org{path}")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const MBID: &str = "11111111-2222-4333-8444-555555555555";

    #[test]
    fn only_a_wikidata_identity_and_non_conflicting_reverse_id_are_accepted() {
        assert_eq!(
            qid_from_url("https://www.wikidata.org/wiki/Q42").as_deref(),
            Some("Q42")
        );
        assert!(qid_from_url("https://www.wikidata.org.example.com/wiki/Q42").is_none());
        assert!(qid_from_url("https://www.wikidata.org/wiki/Q42/elsewhere").is_none());
        assert!(valid_mbid(MBID));
        assert!(!valid_mbid("../artist"));
        let entity = |id| {
            json!({"claims": {"P434": [
                {"mainsnak": {"datavalue": {"value": id}}}
            ]}})
        };
        assert!(matches_artist(&entity(MBID), MBID));
        assert!(!matches_artist(&entity("another artist"), MBID));
    }

    #[test]
    fn biography_requires_matching_page_and_retains_revision_and_license() {
        let mut raw = json!({"query": {
            "rightsinfo": {"url":"https://creativecommons.org/licenses/by-sa/4.0/deed.en"},
            "pages": [{
                "canonicalurl":"https://en.wikipedia.org/wiki/Example",
                "lastrevid":4321,
                "pageprops": {"wikibase_item":"Q42"},
                "extract":"First paragraph.\nSecond paragraph."
            }]
        }});
        let bio = parse_biography(&raw, "Q42", "en.wikipedia.org", "en").unwrap();
        assert_eq!(bio.text, "First paragraph.");
        assert_eq!(
            bio.credit.source,
            "https://en.wikipedia.org/wiki/Example?oldid=4321"
        );
        assert_eq!(bio.credit.license, "CC BY-SA 4.0");
        assert!(bio.credit.changes.is_some());
        assert!(parse_biography(&raw, "Q44", "en.wikipedia.org", "en").is_none());
        raw["query"]["pages"][0]["pageprops"]["disambiguation"] = json!("");
        assert!(parse_biography(&raw, "Q42", "en.wikipedia.org", "en").is_none());
    }

    #[test]
    fn portraits_require_attribution_and_an_allowed_host_and_license() {
        let mut raw = json!({"query":{"pages":[{"imageinfo":[{
            "mime":"image/jpeg",
            "url":"https://upload.wikimedia.org/wikipedia/commons/example.jpg?track=1",
            "descriptionurl":"https://commons.wikimedia.org/wiki/File:Example.jpg",
            "extmetadata":{
                "Artist":{"value":"<a href='https://example.org'>Example Artist</a>"},
                "LicenseUrl":{"value":"https://creativecommons.org/licenses/by/2.0/"}
            }
        }]}]}});
        let (image, credit) = parse_portrait(&raw).unwrap();
        assert_eq!(
            image.as_str(),
            "https://upload.wikimedia.org/wikipedia/commons/example.jpg"
        );
        assert_eq!(credit.author, "Example Artist");
        assert_eq!(credit.license, "CC BY 2.0");
        assert_eq!(credit.changes, None);
        raw["query"]["pages"][0]["imageinfo"][0]["extmetadata"]["Categories"] =
            json!({"value":"Self-published work|Extracted images|Example"});
        assert_eq!(
            parse_portrait(&raw).unwrap().1.changes.as_deref(),
            Some("Extracted from another Commons file")
        );
        raw["query"]["pages"][0]["imageinfo"][0]["extmetadata"]["Restrictions"] =
            json!({"value":"non-free"});
        assert!(parse_portrait(&raw).is_none());
        assert!(commons_license("https://creativecommons.org/licenses/by-nc/4.0/").is_none());
        assert!(
            source_url(
                "https://upload.wikimedia.org:8443/wikipedia/commons/a",
                "upload.wikimedia.org",
                "/wikipedia/commons/"
            )
            .is_none()
        );
    }
}
