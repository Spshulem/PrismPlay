use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

pub const DEFAULT_FEEDBACK_ENDPOINT: &str = "https://www.contextlimit.llc/api/prismplay/feedback";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FeedbackCategory {
    #[serde(rename = "bug_report")]
    BugReport,
    #[serde(rename = "streaming_issue")]
    StreamingIssue,
    #[serde(rename = "feature_request")]
    FeatureRequest,
    #[serde(rename = "controller_input")]
    ControllerInput,
    #[serde(rename = "general")]
    General,
}

impl FeedbackCategory {
    pub fn title(self) -> &'static str {
        match self {
            Self::BugReport => "Bug Report",
            Self::StreamingIssue => "Streaming Quality",
            Self::FeatureRequest => "Feature Idea",
            Self::ControllerInput => "Controller & Input",
            Self::General => "General Feedback",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FeedbackDiagnostics {
    pub app_version: String,
    pub platform: String,
    pub os_version: String,
    pub quality_summary: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FeedbackSubmission {
    pub category: FeedbackCategory,
    pub message: String,
    pub reporter_name: Option<String>,
    pub contact_email: Option<String>,
    pub related_service: Option<String>,
    pub diagnostics: Option<FeedbackDiagnostics>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FeedbackResult {
    pub ok: bool,
    pub status: u16,
    pub detail: String,
}

impl FeedbackSubmission {
    pub fn validate(&self) -> Result<(), String> {
        let msg = self.message.trim();
        if msg.len() < 3 {
            return Err("Please enter at least 3 characters of feedback.".into());
        }
        if let Some(email) = self.contact_email.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            if !email.contains('@') || !email.contains('.') {
                return Err("Please enter a valid contact email or leave it blank.".into());
            }
        }
        Ok(())
    }

    pub fn encode_payload(&self) -> Value {
        let mut obj = serde_json::Map::new();
        let cat_val = serde_json::to_value(self.category).unwrap_or(json!("general"));
        obj.insert("category".into(), cat_val);
        obj.insert("priority".into(), json!("medium"));
        obj.insert("message".into(), json!(self.message.trim()));
        obj.insert(
            "subject".into(),
            json!(format!("[PrismPlay Feedback] {}", self.category.title())),
        );

        if let Some(name) = self.reporter_name.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            obj.insert("name".into(), json!(name));
        }
        if let Some(email) = self.contact_email.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            obj.insert("email".into(), json!(email));
        }
        if let Some(svc) = self.related_service.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            obj.insert("relatedService".into(), json!(svc));
        }
        if let Some(diag) = &self.diagnostics {
            if !diag.platform.trim().is_empty() {
                obj.insert("platform".into(), json!(diag.platform.trim()));
            }
            if !diag.app_version.trim().is_empty() {
                obj.insert("appVersion".into(), json!(diag.app_version.trim()));
            }
            if !diag.os_version.trim().is_empty() {
                obj.insert("osVersion".into(), json!(diag.os_version.trim()));
            }
            if !diag.quality_summary.trim().is_empty() {
                obj.insert("qualitySummary".into(), json!(diag.quality_summary.trim()));
            }
        }
        Value::Object(obj)
    }
}

pub async fn submit_feedback(
    client: &Client,
    endpoint: Option<&str>,
    submission: &FeedbackSubmission,
) -> Result<FeedbackResult, String> {
    submission.validate()?;
    let url = endpoint.unwrap_or(DEFAULT_FEEDBACK_ENDPOINT);
    let payload = submission.encode_payload();
    let resp = client
        .post(url)
        .header("Content-Type", "application/json")
        .json(&payload)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = resp.status().as_u16();
    let text = resp.text().await.unwrap_or_default();
    Ok(FeedbackResult {
        ok: (200..300).contains(&status),
        status,
        detail: text,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn feedback_validation_and_payload_encoding() {
        let short = FeedbackSubmission {
            category: FeedbackCategory::BugReport,
            message: "hi".into(),
            reporter_name: None,
            contact_email: None,
            related_service: None,
            diagnostics: None,
        };
        assert!(short.validate().is_err());

        let valid = FeedbackSubmission {
            category: FeedbackCategory::StreamingIssue,
            message: "  120Hz works great on Steam Deck!  ".into(),
            reporter_name: Some("  Spencer ".into()),
            contact_email: Some("   ".into()),
            related_service: Some("GeForce NOW".into()),
            diagnostics: Some(FeedbackDiagnostics {
                app_version: "1.0.0".into(),
                platform: "Linux (Steam Deck)".into(),
                os_version: "SteamOS 3.6".into(),
                quality_summary: "1280x800 @ 90Hz HEVC".into(),
            }),
        };
        assert!(valid.validate().is_ok());
        let json = valid.encode_payload();
        assert_eq!(json["category"], "streaming_issue");
        assert_eq!(json["message"], "120Hz works great on Steam Deck!");
        assert_eq!(json["name"], "Spencer");
        assert!(json.get("email").is_none());
        assert_eq!(json["platform"], "Linux (Steam Deck)");
    }
}
