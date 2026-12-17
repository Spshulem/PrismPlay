use directories::ProjectDirs;
use serde::{de::DeserializeOwned, Serialize};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::PathBuf;

use crate::gfn::auth::GfnSessionTokens;
use crate::models::{PersistedAppState, StreamQualityConfig};
use crate::xbox::XboxAccount;

#[derive(Debug, Clone)]
pub struct LocalStore {
    root: PathBuf,
}

impl LocalStore {
    pub fn default_store() -> std::io::Result<Self> {
        let root = if let Some(dirs) = ProjectDirs::from("com", "spencershulem", "PrismPlay") {
            dirs.config_dir().to_path_buf()
        } else {
            std::env::temp_dir().join("prismplay-config")
        };
        fs::create_dir_all(&root)?;
        Ok(Self { root })
    }

    fn state_path(&self) -> PathBuf {
        self.root.join("app_state.json")
    }

    fn cred_path(&self, key: &str) -> PathBuf {
        let hash = Sha256::digest(key.as_bytes());
        let hex: String = hash.iter().map(|b| format!("{b:02x}")).collect();
        self.root.join("credentials").join(format!("{hex}.json"))
    }

    pub fn load_state(&self) -> PersistedAppState {
        let mut state: PersistedAppState = self.read_json(&self.state_path()).unwrap_or_default();
        if state.quality == StreamQualityConfig::default()
            && (std::env::var("SteamDeck").as_deref() == Ok("1")
                || std::env::var("GAMESCOPE_WAYLAND_DISPLAY").is_ok())
        {
            state.quality = StreamQualityConfig::steam_deck_preset();
        }
        state
    }

    pub fn save_state(&self, state: &PersistedAppState) -> std::io::Result<()> {
        self.write_json(&self.state_path(), state, false)
    }

    pub fn load_gfn_tokens(&self) -> Option<GfnSessionTokens> {
        self.read_json(&self.cred_path("gfn.session.v1"))
    }

    pub fn save_gfn_tokens(&self, tokens: &GfnSessionTokens) -> std::io::Result<()> {
        self.write_json(&self.cred_path("gfn.session.v1"), tokens, true)
    }

    pub fn delete_gfn_tokens(&self) -> std::io::Result<()> {
        let path = self.cred_path("gfn.session.v1");
        if path.exists() {
            fs::remove_file(path)?;
        }
        Ok(())
    }

    pub fn load_xbox_account(&self) -> Option<XboxAccount> {
        self.read_json(&self.cred_path("xbox.account.v1"))
    }

    pub fn save_xbox_account(&self, account: &XboxAccount) -> std::io::Result<()> {
        self.write_json(&self.cred_path("xbox.account.v1"), account, true)
    }

    pub fn delete_xbox_account(&self) -> std::io::Result<()> {
        let path = self.cred_path("xbox.account.v1");
        if path.exists() {
            fs::remove_file(path)?;
        }
        Ok(())
    }

    pub fn device_id(&self) -> String {
        let path = self.root.join("device_id.txt");
        if let Ok(existing) = fs::read_to_string(&path) {
            let trimmed = existing.trim();
            if !trimmed.is_empty() {
                return trimmed.to_string();
            }
        }
        let id = uuid::Uuid::new_v4().to_string();
        let _ = fs::create_dir_all(&self.root);
        let _ = fs::write(&path, &id);
        id
    }

    fn read_json<T: DeserializeOwned>(&self, path: &PathBuf) -> Option<T> {
        let data = fs::read(path).ok()?;
        serde_json::from_slice(&data).ok()
    }

    fn write_json<T: Serialize>(
        &self,
        path: &PathBuf,
        value: &T,
        secret: bool,
    ) -> std::io::Result<()> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let data = serde_json::to_vec_pretty(value)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
        fs::write(path, data)?;
        #[cfg(unix)]
        if secret {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
        }
        let _ = secret;
        Ok(())
    }
}
