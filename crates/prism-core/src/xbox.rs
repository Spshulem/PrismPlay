use reqwest::Client;
use serde::{Deserialize, Serialize};
use thiserror::Error;

pub struct XboxEndpoints;

impl XboxEndpoints {
    pub const MICROSOFT_CLIENT_ID: &'static str = "1f907974-e22b-4810-a9de-d9647380c97e";
    pub const SCOPE: &'static str = "xboxlive.signin openid profile offline_access";
    pub const DEVICE_CODE_URL: &'static str =
        "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode";
    pub const TOKEN_URL: &'static str =
        "https://login.microsoftonline.com/consumers/oauth2/v2.0/token";
    pub const USER_AUTH_URL: &'static str = "https://user.auth.xboxlive.com/user/authenticate";
    pub const XSTS_AUTH_URL: &'static str = "https://xsts.auth.xboxlive.com/xsts/authorize";
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum XboxOffering {
    Xhome,
    Xgpuweb,
    Xgpuwebf2p,
}

impl XboxOffering {
    pub fn slug(self) -> &'static str {
        match self {
            Self::Xhome => "xhome",
            Self::Xgpuweb => "xgpuweb",
            Self::Xgpuwebf2p => "xgpuwebf2p",
        }
    }

    pub fn login_url(self) -> String {
        format!("https://{}.gssv-play-prod.xboxlive.com/v2/login/user", self.slug())
    }
}

#[derive(Debug, Error)]
pub enum XboxAuthError {
    #[error("Xbox auth request failed: {0}")]
    Http(String),
    #[error("authorization still pending")]
    Pending,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceCodePrompt {
    pub device_code: String,
    pub user_code: String,
    pub verification_uri: String,
    pub expires_in: i64,
    pub interval: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct XboxAccount {
    pub xuid: String,
    pub gamertag: String,
    pub access_token: String,
    pub refresh_token: Option<String>,
    pub expires_at_unix: i64,
}

pub async fn start_device_code_sign_in(client: &Client) -> Result<DeviceCodePrompt, XboxAuthError> {
    let params = [
        ("client_id", XboxEndpoints::MICROSOFT_CLIENT_ID),
        ("scope", XboxEndpoints::SCOPE),
        ("response_type", "device_code"),
    ];
    let resp = client
        .post(XboxEndpoints::DEVICE_CODE_URL)
        .form(&params)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    if !resp.status().is_success() {
        return Err(XboxAuthError::Http(format!("HTTP {}", resp.status())));
    }
    resp.json::<DeviceCodePrompt>()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))
}

pub async fn poll_device_code_sign_in(
    client: &Client,
    device_code: &str,
) -> Result<XboxAccount, XboxAuthError> {
    #[derive(Deserialize)]
    struct TokenResp {
        access_token: Option<String>,
        refresh_token: Option<String>,
        expires_in: Option<i64>,
        error: Option<String>,
    }

    let params = [
        ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
        ("client_id", XboxEndpoints::MICROSOFT_CLIENT_ID),
        ("device_code", device_code),
    ];
    let resp = client
        .post(XboxEndpoints::TOKEN_URL)
        .form(&params)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    let body: TokenResp = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    if body.error.as_deref() == Some("authorization_pending") {
        return Err(XboxAuthError::Pending);
    }
    if let Some(err) = body.error {
        return Err(XboxAuthError::Http(err));
    }

    let access_token = body
        .access_token
        .ok_or_else(|| XboxAuthError::Http("Missing access_token".into()))?;
    let now = chrono::Utc::now().timestamp();

    Ok(XboxAccount {
        xuid: String::new(),
        gamertag: "Xbox Player".into(),
        access_token,
        refresh_token: body.refresh_token,
        expires_at_unix: now + body.expires_in.unwrap_or(3600),
    })
}
