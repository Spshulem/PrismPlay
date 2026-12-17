use reqwest::Client;
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};
use thiserror::Error;

use crate::models::{CatalogItem, ProviderId};

use super::{gfn_standard_headers, GFNEndpoints};

#[derive(Debug, Error)]
pub enum GfnCatalogError {
    #[error("unauthorized (HTTP 401): {0}")]
    Unauthorized(String),
    #[error("catalog request failed: {0}")]
    Network(String),
}

const BROWSE_QUERY: &str = r#"
query GetFilterBrowseResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $filters: AppFilterFields!) {
    apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, filters: $filters) {
        items {
            id title
            images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
            variants { id appStore gfn { status library { status selected lastPlayedDate } } }
        }
    }
}
"#;

const BROWSE_QUERY_MINIMAL: &str = r#"
query GetFilterBrowseResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $filters: AppFilterFields!) {
    apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, filters: $filters) {
        items {
            id title
            images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
            variants { id appStore gfn { status } }
        }
    }
}
"#;

const SEARCH_QUERY: &str = r#"
query GetSearchFilterResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $searchString: String!, $filters: AppFilterFields!) {
    apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, searchQuery: $searchString, filters: $filters) {
        items {
            id title
            images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
            variants { id appStore gfn { status library { status selected lastPlayedDate } } }
        }
    }
}
"#;

const SEARCH_QUERY_MINIMAL: &str = r#"
query GetSearchFilterResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $searchString: String!, $filters: AppFilterFields!) {
    apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, searchQuery: $searchString, filters: $filters) {
        items {
            id title
            images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
            variants { id appStore gfn { status } }
        }
    }
}
"#;

pub fn build_library_graphql_body(vpc_id: &str, fetch_count: usize) -> Value {
    json!({
        "query": BROWSE_QUERY,
        "variables": {
            "vpcId": vpc_id,
            "locale": "en_US",
            "sortString": "variants.gfn.library.lastPlayedDate:DESC,computedValues.libraryAddedDate:DESC,sortName:ASC",
            "fetchCount": fetch_count,
            "cursor": "",
            "filters": {
                "variants": {
                    "gfn": {
                        "library": {
                            "status": { "notEquals": "NOT_OWNED" }
                        }
                    }
                }
            }
        }
    })
}

pub fn build_browse_or_search_graphql_body(
    vpc_id: &str,
    query: Option<&str>,
    fetch_count: usize,
    minimal_variants: bool,
) -> Value {
    let trimmed = query.unwrap_or("").trim();
    let is_search = !trimmed.is_empty();
    let gql = if is_search {
        if minimal_variants {
            SEARCH_QUERY_MINIMAL
        } else {
            SEARCH_QUERY
        }
    } else if minimal_variants {
        BROWSE_QUERY_MINIMAL
    } else {
        BROWSE_QUERY
    };
    let mut vars = json!({
        "vpcId": vpc_id,
        "locale": "en_US",
        "sortString": if is_search { "itemMetadata.relevance:DESC,sortName:ASC" } else { "sortName:ASC" },
        "fetchCount": fetch_count,
        "cursor": "",
        "filters": {}
    });
    if is_search {
        vars["searchString"] = Value::String(trimmed.to_string());
    }
    json!({
        "query": gql,
        "variables": vars
    })
}

#[derive(Deserialize)]
#[serde(untagged)]
enum FlexibleId {
    Str(String),
    Int(i64),
    Float(f64),
}

impl FlexibleId {
    fn as_string(&self) -> String {
        match self {
            Self::Str(s) => s.clone(),
            Self::Int(i) => i.to_string(),
            Self::Float(f) => format!("{}", *f as i64),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct GqlLibraryInfo {
    status: Option<String>,
    selected: Option<bool>,
    last_played_date: Option<String>,
}

#[derive(Deserialize)]
struct GqlGfnInfo {
    library: Option<GqlLibraryInfo>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct GqlVariant {
    id: Option<FlexibleId>,
    app_store: Option<String>,
    gfn: Option<GqlGfnInfo>,
}

#[derive(Deserialize)]
#[allow(non_snake_case)]
struct GqlImages {
    GAME_BOX_ART: Option<String>,
    TV_BANNER: Option<String>,
    HERO_IMAGE: Option<String>,
}

#[derive(Deserialize)]
struct GqlItem {
    id: Option<FlexibleId>,
    title: Option<String>,
    images: Option<GqlImages>,
    variants: Option<Vec<GqlVariant>>,
}

#[derive(Deserialize)]
struct GqlApps {
    items: Option<Vec<GqlItem>>,
}

#[derive(Deserialize)]
struct GqlData {
    apps: Option<GqlApps>,
}

#[derive(Deserialize)]
struct GqlRoot {
    data: Option<GqlData>,
}

fn is_variant_in_library(v: &GqlVariant) -> bool {
    let Some(lib) = v.gfn.as_ref().and_then(|g| g.library.as_ref()) else {
        return false;
    };
    if lib.selected == Some(true) {
        return true;
    }
    matches!(
        lib.status.as_deref(),
        Some("IN_LIBRARY" | "MANUAL" | "PLATFORM_SYNC")
    )
}

pub fn parse_graphql_catalog(bytes: &[u8]) -> Vec<CatalogItem> {
    let Ok(decoded) = serde_json::from_slice::<GqlRoot>(bytes) else {
        return Vec::new();
    };
    let items = decoded
        .data
        .and_then(|d| d.apps)
        .and_then(|a| a.items)
        .unwrap_or_default();

    items
        .into_iter()
        .filter_map(|entry| {
            let id = entry.id?.as_string();
            if id.is_empty() {
                return None;
            }
            let title = entry.title?;
            let variants = entry.variants.unwrap_or_default();
            let primary = variants
                .iter()
                .find(|v| {
                    v.gfn
                        .as_ref()
                        .and_then(|g| g.library.as_ref())
                        .and_then(|l| l.last_played_date.as_deref())
                        .is_some_and(|s| !s.is_empty())
                })
                .or_else(|| {
                    variants.iter().find(|v| {
                        v.gfn
                            .as_ref()
                            .and_then(|g| g.library.as_ref())
                            .and_then(|l| l.selected)
                            == Some(true)
                    })
                })
                .or_else(|| variants.iter().find(|v| is_variant_in_library(v)))
                .or_else(|| variants.first());

            let storefront = primary.and_then(|v| v.app_store.clone());
            let launch_app_id = primary
                .and_then(|v| v.id.as_ref())
                .map(|fid| fid.as_string())
                .unwrap_or_else(|| id.clone());

            let in_library = variants.iter().any(is_variant_in_library);
            let last_played_date = variants
                .iter()
                .filter_map(|v| {
                    v.gfn
                        .as_ref()
                        .and_then(|g| g.library.as_ref())
                        .and_then(|l| l.last_played_date.clone())
                })
                .filter(|s| !s.is_empty())
                .max();

            let mut metadata = BTreeMap::new();
            metadata.insert("launchAppId".into(), launch_app_id);
            if in_library {
                metadata.insert("gfnInLibrary".into(), "true".into());
            }
            if let Some(last_played) = last_played_date {
                metadata.insert("gfnLastPlayedDate".into(), last_played);
            }

            let raw_art = entry.images.and_then(|img| {
                img.GAME_BOX_ART
                    .or(img.TV_BANNER)
                    .or(img.HERO_IMAGE)
            });
            let artwork_url = raw_art.and_then(|raw| {
                if raw.is_empty() {
                    None
                } else if raw.contains("img.nvidiagrid.net") && !raw.contains(";w=") {
                    Some(format!("{raw};f=webp;w=360"))
                } else {
                    Some(raw)
                }
            });

            Some(CatalogItem {
                id,
                provider_id: ProviderId::GeforceNow,
                title,
                subtitle: storefront.clone().unwrap_or_else(|| "Cloud PC".into()),
                artwork_url,
                storefront,
                is_console_target: false,
                supports_hdr: true,
                supports_120hz: true,
                metadata,
            })
        })
        .collect()
}

pub fn merge_and_prioritize_catalog(
    library_items: Vec<CatalogItem>,
    browse_items: Vec<CatalogItem>,
    is_search: bool,
) -> Vec<CatalogItem> {
    if is_search {
        let mut indexed: Vec<(usize, CatalogItem)> = browse_items.into_iter().enumerate().collect();
        indexed.sort_by(|a, b| {
            let a_played = a.1.metadata.get("gfnLastPlayedDate").map(|s| s.as_str()).unwrap_or("");
            let b_played = b.1.metadata.get("gfnLastPlayedDate").map(|s| s.as_str()).unwrap_or("");
            if !a_played.is_empty() || !b_played.is_empty() {
                if a_played != b_played {
                    return b_played.cmp(a_played);
                }
            }
            let a_lib = a.1.metadata.get("gfnInLibrary").map(|s| s == "true").unwrap_or(false);
            let b_lib = b.1.metadata.get("gfnInLibrary").map(|s| s == "true").unwrap_or(false);
            if a_lib != b_lib {
                return b_lib.cmp(&a_lib);
            }
            a.0.cmp(&b.0)
        });
        return indexed.into_iter().map(|(_, item)| item).collect();
    }

    if library_items.is_empty() {
        return browse_items;
    }
    let mut seen = HashSet::new();
    let mut combined = Vec::with_capacity(library_items.len() + browse_items.len());
    for item in library_items {
        if seen.insert(item.id.clone()) {
            combined.push(item);
        }
    }
    for item in browse_items {
        if seen.insert(item.id.clone()) {
            combined.push(item);
        }
    }
    combined
}

async fn post_graphql(
    client: &Client,
    token: &str,
    device_id: &str,
    body: &Value,
) -> Result<(u16, Vec<u8>), GfnCatalogError> {
    let mut req = client.post(GFNEndpoints::GRAPHQL_ENDPOINT);
    for (k, v) in gfn_standard_headers(
        token,
        GFNEndpoints::GFN_CLIENT_ID,
        device_id,
        true,
        "NVIDIA-CLASSIC",
    ) {
        req = req.header(&k, &v);
    }
    let resp = req
        .header("Accept", "application/json, text/plain, */*")
        .json(body)
        .send()
        .await
        .map_err(|e| GfnCatalogError::Network(e.to_string()))?;
    let status = resp.status().as_u16();
    let bytes = resp
        .bytes()
        .await
        .map_err(|e| GfnCatalogError::Network(e.to_string()))?
        .to_vec();
    if status == 401 {
        let snippet = String::from_utf8_lossy(&bytes);
        return Err(GfnCatalogError::Unauthorized(
            snippet.chars().take(140).collect(),
        ));
    }
    Ok((status, bytes))
}

pub async fn fetch_catalog(
    client: &Client,
    token: &str,
    device_id: &str,
    vpc_id: &str,
    query: Option<&str>,
) -> Result<Vec<CatalogItem>, GfnCatalogError> {
    let trimmed = query.unwrap_or("").trim();
    let mut library_items = Vec::new();
    if trimmed.is_empty() {
        let lib_body = build_library_graphql_body(vpc_id, 120);
        match post_graphql(client, token, device_id, &lib_body).await {
            Ok((200, bytes)) => {
                library_items = parse_graphql_catalog(&bytes);
            }
            Err(err @ GfnCatalogError::Unauthorized(_)) => return Err(err),
            _ => {}
        }
    }

    for minimal in [false, true] {
        let body = build_browse_or_search_graphql_body(vpc_id, Some(trimmed), 120, minimal);
        let (code, bytes) = post_graphql(client, token, device_id, &body).await?;
        if code == 200 {
            let parsed = parse_graphql_catalog(&bytes);
            if !parsed.is_empty() {
                return Ok(merge_and_prioritize_catalog(
                    library_items,
                    parsed,
                    !trimmed.is_empty(),
                ));
            }
            let has_errors = serde_json::from_slice::<Value>(&bytes)
                .ok()
                .and_then(|v| v.get("errors").and_then(|e| e.as_array()).map(|a| !a.is_empty()))
                .unwrap_or(false);
            if !has_errors {
                return Ok(library_items);
            }
        }
    }

    if !library_items.is_empty() {
        return Ok(library_items);
    }

    // Public catalog fallback
    let resp = client
        .get(GFNEndpoints::PUBLIC_CATALOG_ENDPOINT)
        .send()
        .await
        .map_err(|e| GfnCatalogError::Network(e.to_string()))?;
    if !resp.status().is_success() {
        return Err(GfnCatalogError::Network(format!(
            "Public catalog fallback failed (HTTP {})",
            resp.status()
        )));
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct PublicItem {
        id: Option<FlexibleId>,
        title: Option<String>,
        store: Option<String>,
    }
    let pub_items: Vec<PublicItem> = resp
        .json()
        .await
        .map_err(|e| GfnCatalogError::Network(e.to_string()))?;
    Ok(pub_items
        .into_iter()
        .filter_map(|p| {
            let id = p.id?.as_string();
            let title = p.title?;
            if !trimmed.is_empty()
                && !title.to_lowercase().contains(&trimmed.to_lowercase())
            {
                return None;
            }
            let mut metadata = BTreeMap::new();
            metadata.insert("launchAppId".into(), id.clone());
            Some(CatalogItem {
                id,
                provider_id: ProviderId::GeforceNow,
                title,
                subtitle: p.store.clone().unwrap_or_else(|| "GeForce NOW".into()),
                artwork_url: None,
                storefront: p.store,
                is_console_target: false,
                supports_hdr: true,
                supports_120hz: true,
                metadata,
            })
        })
        .take(120)
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn library_query_filter_sort_and_last_played_parsing() {
        let body = build_library_graphql_body("NP-SJC-01", 50);
        let query = body["query"].as_str().unwrap();
        assert!(query.contains("lastPlayedDate"));
        assert_eq!(
            body["variables"]["sortString"].as_str().unwrap(),
            "variants.gfn.library.lastPlayedDate:DESC,computedValues.libraryAddedDate:DESC,sortName:ASC"
        );
        assert_eq!(
            body["variables"]["filters"]["variants"]["gfn"]["library"]["status"]["notEquals"]
                .as_str()
                .unwrap(),
            "NOT_OWNED"
        );

        let sample = br#"{
          "data": {
            "apps": {
              "items": [
                {
                  "id": "game-played",
                  "title": "Cyberpunk 2077",
                  "images": { "GAME_BOX_ART": "https://img.nvidiagrid.net/boxart.jpg" },
                  "variants": [
                    { "id": "var-epic", "appStore": "EPIC", "gfn": { "status": "AVAILABLE", "library": { "status": "NOT_OWNED", "selected": false } } },
                    { "id": "var-steam-played", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "IN_LIBRARY", "selected": false, "lastPlayedDate": "2026-12-10T18:30:00Z" } } },
                    { "id": "var-gog-selected", "appStore": "GOG", "gfn": { "status": "AVAILABLE", "library": { "status": "IN_LIBRARY", "selected": true } } }
                  ]
                },
                {
                  "id": "game-sync",
                  "title": "Hades II",
                  "variants": [
                    { "id": "var-hades", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "PLATFORM_SYNC", "selected": false } } }
                  ]
                },
                {
                  "id": "game-unowned",
                  "title": "Unowned Store Title",
                  "variants": [
                    { "id": "var-unowned", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "NOT_OWNED", "selected": false } } }
                  ]
                }
              ]
            }
          }
        }"#;

        let parsed = parse_graphql_catalog(sample);
        assert_eq!(parsed.len(), 3);
        assert_eq!(parsed[0].metadata.get("launchAppId").unwrap(), "var-steam-played");
        assert_eq!(parsed[0].metadata.get("gfnInLibrary").unwrap(), "true");
        assert_eq!(
            parsed[0].metadata.get("gfnLastPlayedDate").unwrap(),
            "2026-12-10T18:30:00Z"
        );
        assert_eq!(
            parsed[0].artwork_url.as_deref(),
            Some("https://img.nvidiagrid.net/boxart.jpg;f=webp;w=360")
        );
        assert_eq!(parsed[1].metadata.get("gfnInLibrary").unwrap(), "true");
        assert!(parsed[1].metadata.get("gfnLastPlayedDate").is_none());
        assert!(parsed[2].metadata.get("gfnInLibrary").is_none());
    }
}
