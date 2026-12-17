use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use rand::RngCore;
use reqwest::Client;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use thiserror::Error;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::time::{timeout, Duration};
use url::Url;

use super::GFNEndpoints;

#[derive(Debug, Error)]
pub enum GfnAuthError {
    #[error("failed to bind loopback OAuth port")]
    LoopbackUnavailable,
    #[error("OAuth request timed out or returned invalid callback")]
    CallbackFailed(String),
    #[error("HTTP auth request failed: {0}")]
    Http(String),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GfnLoginProvider {
    pub idp_id: String,
    pub code: String,
    pub display_name: String,
    pub streaming_service_url: String,
    pub priority: i32,
}

impl Default for GfnLoginProvider {
    fn default() -> Self {
        Self {
            idp_id: GFNEndpoints::DEFAULT_IDP_ID.into(),
            code: "NVIDIA".into(),
            display_name: "NVIDIA".into(),
            streaming_service_url: GFNEndpoints::DEFAULT_STREAMING_URL.into(),
            priority: 1,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GfnSessionTokens {
    pub access_token: String,
    pub refresh_token: Option<String>,
    pub id_token: Option<String>,
    pub expires_at_unix: i64,
    pub id_token_expires_at_unix: Option<i64>,
    pub client_token: Option<String>,
    pub streaming_base_url: String,
    pub display_name: String,
    pub membership_tier: String,
    pub user_id: String,
    pub auth_client_id: Option<String>,
    pub idp_id: Option<String>,
}

impl GfnSessionTokens {
    pub fn service_token(&self) -> &str {
        self.id_token
            .as_deref()
            .filter(|t| !t.is_empty())
            .unwrap_or(&self.access_token)
    }

    pub fn is_expired(&self, now_unix: i64) -> bool {
        let effective_exp = self.id_token_expires_at_unix.unwrap_or(self.expires_at_unix);
        now_unix >= effective_exp.saturating_sub(60)
    }
}

#[derive(Debug, Clone)]
pub struct PkcePair {
    pub verifier: String,
    pub challenge: String,
}

pub fn generate_pkce() -> PkcePair {
    let mut bytes = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut bytes);
    let verifier = URL_SAFE_NO_PAD.encode(bytes);
    let digest = Sha256::digest(verifier.as_bytes());
    let challenge = URL_SAFE_NO_PAD.encode(digest);
    PkcePair {
        verifier,
        challenge,
    }
}

pub fn parse_jwt_expiry(token: &str) -> Option<i64> {
    let mut parts = token.split('.');
    let _header = parts.next()?;
    let payload_b64 = parts.next()?;
    let decoded = URL_SAFE_NO_PAD.decode(payload_b64).ok()?;
    let val: serde_json::Value = serde_json::from_slice(&decoded).ok()?;
    val.get("exp").and_then(|e| e.as_i64())
}

pub fn build_authorize_url(
    redirect_uri: &str,
    pkce: &PkcePair,
    state: &str,
    nonce: &str,
    idp_id: &str,
    client_id: &str,
) -> Result<String, GfnAuthError> {
    let mut url = Url::parse(GFNEndpoints::AUTH_ENDPOINT)
        .map_err(|e| GfnAuthError::CallbackFailed(e.to_string()))?;
    url.query_pairs_mut()
        .append_pair("response_type", "code")
        .append_pair("client_id", client_id)
        .append_pair("redirect_uri", redirect_uri)
        .append_pair("scope", GFNEndpoints::SCOPES)
        .append_pair("state", state)
        .append_pair("nonce", nonce)
        .append_pair("code_challenge", &pkce.challenge)
        .append_pair("code_challenge_method", "S256")
        .append_pair("idp_id", idp_id)
        .append_pair("prompt", "select_account");
    Ok(url.to_string())
}

pub fn parse_service_urls(json_bytes: &[u8]) -> Vec<GfnLoginProvider> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Item {
        idp_id: Option<String>,
        code: Option<String>,
        display_name: Option<String>,
        streaming_service_url: Option<String>,
        priority: Option<i32>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Root {
        login_providers: Option<Vec<Item>>,
    }

    let mut providers: Vec<GfnLoginProvider> = serde_json::from_slice::<Root>(json_bytes)
        .ok()
        .and_then(|r| r.login_providers)
        .unwrap_or_default()
        .into_iter()
        .filter_map(|p| {
            let idp_id = p.idp_id?;
            let url_raw = p.streaming_service_url?;
            let streaming_service_url = if url_raw.ends_with('/') {
                url_raw
            } else {
                format!("{url_raw}/")
            };
            Some(GfnLoginProvider {
                idp_id,
                code: p.code.unwrap_or_else(|| "NVIDIA".into()),
                display_name: p.display_name.unwrap_or_else(|| "NVIDIA".into()),
                streaming_service_url,
                priority: p.priority.unwrap_or(0),
            })
        })
        .collect();

    if !providers
        .iter()
        .any(|p| p.idp_id == GFNEndpoints::DEFAULT_IDP_ID)
    {
        providers.insert(0, GfnLoginProvider::default());
    }
    providers.sort_by_key(|p| {
        if p.idp_id == GFNEndpoints::DEFAULT_IDP_ID {
            -1
        } else {
            p.priority
        }
    });
    providers
}

pub async fn bind_loopback_listener() -> Result<(TcpListener, u16), GfnAuthError> {
    for port in GFNEndpoints::LOOPBACK_PORTS {
        if let Ok(listener) = TcpListener::bind(("127.0.0.1", port)).await {
            return Ok((listener, port));
        }
    }
    Err(GfnAuthError::LoopbackUnavailable)
}

pub async fn await_loopback_code(
    listener: TcpListener,
    expected_state: &str,
) -> Result<String, GfnAuthError> {
    let accept_res = timeout(Duration::from_secs(300), listener.accept())
        .await
        .map_err(|_| GfnAuthError::CallbackFailed("Timed out waiting for login".into()))?
        .map_err(|e| GfnAuthError::CallbackFailed(e.to_string()))?;

    let (mut socket, _) = accept_res;
    let mut buf = vec![0u8; 4096];
    let n = socket
        .read(&mut buf)
        .await
        .map_err(|e| GfnAuthError::CallbackFailed(e.to_string()))?;
    let req_line = String::from_utf8_lossy(&buf[..n])
        .lines()
        .next()
        .unwrap_or("")
        .to_string();

    let path = req_line.split_whitespace().nth(1).unwrap_or("/");
    let parsed = Url::parse(&format!("http://localhost{path}"))
        .map_err(|e| GfnAuthError::CallbackFailed(e.to_string()))?;

    let mut code = None;
    let mut state = None;
    for (k, v) in parsed.query_pairs() {
        if k == "code" {
            code = Some(v.to_string());
        } else if k == "state" {
            state = Some(v.to_string());
        }
    }

    let html = "<!doctype html><html><body style=\"font-family:sans-serif;background:#0e1116;color:#f5f7fa;padding:40px;text-align:center\"><h2>PrismPlay Connected</h2><p>You can close this tab and return to PrismPlay.</p></body></html>";
    let resp = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{html}",
        html.len()
    );
    let _ = socket.write_all(resp.as_bytes()).await;

    if state.as_deref() != Some(expected_state) {
        return Err(GfnAuthError::CallbackFailed("OAuth state mismatch".into()));
    }
    code.ok_or_else(|| GfnAuthError::CallbackFailed("Missing authorization code".into()))
}

pub async fn exchange_code_for_tokens(
    client: &Client,
    code: &str,
    redirect_uri: &str,
    verifier: &str,
    streaming_base_url: &str,
    client_id: &str,
    idp_id: &str,
) -> Result<GfnSessionTokens, GfnAuthError> {
    #[derive(Deserialize)]
    struct TokenResp {
        access_token: String,
        refresh_token: Option<String>,
        id_token: Option<String>,
        expires_in: Option<i64>,
    }

    let form = [
        ("grant_type", "authorization_code"),
        ("code", code),
        ("redirect_uri", redirect_uri),
        ("client_id", client_id),
        ("code_verifier", verifier),
    ];

    let resp = client
        .post(GFNEndpoints::TOKEN_ENDPOINT)
        .form(&form)
        .send()
        .await
        .map_err(|e| GfnAuthError::Http(e.to_string()))?;

    if !resp.status().is_success() {
        let code = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(GfnAuthError::Http(format!("HTTP {code}: {text}")));
    }

    let tok: TokenResp = resp
        .json()
        .await
        .map_err(|e| GfnAuthError::Http(e.to_string()))?;
    let now = chrono::Utc::now().timestamp();
    let expires_at_unix = now + tok.expires_in.unwrap_or(3600);
    let id_token_expires_at_unix = tok.id_token.as_deref().and_then(parse_jwt_expiry);

    Ok(GfnSessionTokens {
        access_token: tok.access_token,
        refresh_token: tok.refresh_token,
        id_token: tok.id_token,
        expires_at_unix,
        id_token_expires_at_unix,
        client_token: None,
        streaming_base_url: streaming_base_url.into(),
        display_name: "NVIDIA Member".into(),
        membership_tier: "GeForce NOW".into(),
        user_id: String::new(),
        auth_client_id: Some(client_id.into()),
        idp_id: Some(idp_id.into()),
    })
}

pub fn adopt_portal_token(
    jwt: &str,
    existing: Option<&GfnSessionTokens>,
) -> Option<GfnSessionTokens> {
    let trimmed = jwt.trim();
    if trimmed.is_empty() {
        return existing.cloned();
    }
    let exp = parse_jwt_expiry(trimmed).unwrap_or_else(|| chrono::Utc::now().timestamp() + 3600);
    if let Some(prev) = existing {
        if prev.refresh_token.is_some() && !prev.is_expired(chrono::Utc::now().timestamp()) {
            return Some(prev.clone());
        }
    }
    Some(GfnSessionTokens {
        access_token: trimmed.into(),
        refresh_token: None,
        id_token: Some(trimmed.into()),
        expires_at_unix: exp,
        id_token_expires_at_unix: Some(exp),
        client_token: None,
        streaming_base_url: GFNEndpoints::DEFAULT_STREAMING_URL.into(),
        display_name: "Portal Session".into(),
        membership_tier: "GeForce NOW".into(),
        user_id: String::new(),
        auth_client_id: Some(GFNEndpoints::CLIENT_ID.into()),
        idp_id: Some(GFNEndpoints::DEFAULT_IDP_ID.into()),
    })
}
