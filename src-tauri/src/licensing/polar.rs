//! Polar's customer-portal license-key endpoints. They need no access token,
//! just the organization ID. No Polar-Version header either: Polar retires a
//! pinned version after about nine months and then answers 404 to everything.

use std::fmt;
use std::pin::Pin;
use std::time::Duration;

use serde_json::{Map, Value};

pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// Why a key couldn't be added or checked. Only `Unreachable` leaves a stored
/// key alone; the rest mean Polar looked at the key and said no.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LicenseError {
    /// Polar said no, in its own words.
    Rejected(String),
    /// Polar's words. The UI adds a Manage Activations button.
    ActivationLimitReached(String),
    UnknownKey,
    NotForViaduct,
    /// A Safari key: it unlocks nothing Viaduct converts to here.
    NotForFirefox,
    AlreadyAdded,
    /// No answer, or one Viaduct can't read.
    Unreachable,
}

impl fmt::Display for LicenseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Rejected(message) | Self::ActivationLimitReached(message) => f.write_str(message),
            Self::UnknownKey => {
                f.write_str("That key wasn't found. Copy it again from your purchase email.")
            }
            Self::NotForViaduct => f.write_str("That key is for a different app."),
            Self::NotForFirefox => f.write_str(
                "That key unlocks Safari, which only Viaduct for Mac converts to. A Firefox or Mixed key works here.",
            ),
            Self::AlreadyAdded => f.write_str("That key is already on this computer."),
            Self::Unreachable => f.write_str(
                "Couldn't reach the license server. Check your connection and try again.",
            ),
        }
    }
}

impl std::error::Error for LicenseError {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolarActivation {
    pub activation_id: String,
    pub benefit_id: String,
}

pub trait PolarLicensing: Send + Sync {
    fn activate<'a>(
        &'a self,
        key: &'a str,
        label: &'a str,
    ) -> BoxFuture<'a, Result<PolarActivation, LicenseError>>;

    /// Returns the key's benefit ID.
    fn validate<'a>(
        &'a self,
        key: &'a str,
        activation_id: Option<&'a str>,
    ) -> BoxFuture<'a, Result<String, LicenseError>>;

    fn deactivate<'a>(
        &'a self,
        key: &'a str,
        activation_id: &'a str,
    ) -> BoxFuture<'a, Result<(), LicenseError>>;
}

pub const BASE_URL: &str = "https://api.polar.sh/v1/customer-portal/license-keys/";

pub struct PolarClient {
    organization_id: String,
    base_url: String,
    http: reqwest::Client,
}

impl PolarClient {
    pub fn new(organization_id: impl Into<String>, base_url: impl Into<String>) -> Self {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(60))
            .build()
            .unwrap_or_default();
        Self {
            organization_id: organization_id.into(),
            base_url: base_url.into(),
            http,
        }
    }

    pub fn live() -> Self {
        Self::new(super::config::ORGANIZATION_ID, BASE_URL)
    }

    async fn post(
        &self,
        endpoint: &str,
        fields: &[(&str, &str)],
        success: u16,
    ) -> Result<Vec<u8>, LicenseError> {
        // A build without an organization has nothing to ask.
        if self.organization_id.is_empty() {
            return Err(LicenseError::Unreachable);
        }
        let mut body = Map::new();
        for (name, value) in fields {
            body.insert((*name).to_string(), Value::String((*value).to_string()));
        }
        body.insert(
            "organization_id".into(),
            Value::String(self.organization_id.clone()),
        );

        let url = format!("{}/{endpoint}", self.base_url.trim_end_matches('/'));
        let response = self
            .http
            .post(url)
            .header(reqwest::header::ACCEPT, "application/json")
            .json(&body)
            .send()
            .await
            .map_err(|_| LicenseError::Unreachable)?;
        let status = response.status().as_u16();
        let data = response
            .bytes()
            .await
            .map_err(|_| LicenseError::Unreachable)?;
        if status != success {
            return Err(error(status, &data));
        }
        Ok(data.to_vec())
    }
}

impl PolarLicensing for PolarClient {
    fn activate<'a>(
        &'a self,
        key: &'a str,
        label: &'a str,
    ) -> BoxFuture<'a, Result<PolarActivation, LicenseError>> {
        Box::pin(async move {
            let body = self
                .post("activate", &[("key", key), ("label", label)], 200)
                .await?;
            activation(&body)
        })
    }

    fn validate<'a>(
        &'a self,
        key: &'a str,
        activation_id: Option<&'a str>,
    ) -> BoxFuture<'a, Result<String, LicenseError>> {
        Box::pin(async move {
            let mut fields = vec![("key", key)];
            if let Some(id) = activation_id {
                fields.push(("activation_id", id));
            }
            let body = self.post("validate", &fields, 200).await?;
            benefit_id(&body)
        })
    }

    fn deactivate<'a>(
        &'a self,
        key: &'a str,
        activation_id: &'a str,
    ) -> BoxFuture<'a, Result<(), LicenseError>> {
        Box::pin(async move {
            self.post(
                "deactivate",
                &[("key", key), ("activation_id", activation_id)],
                204,
            )
            .await
            .map(|_| ())
        })
    }
}

fn object(body: &[u8]) -> Option<Map<String, Value>> {
    match serde_json::from_slice(body) {
        Ok(Value::Object(map)) => Some(map),
        _ => None,
    }
}

pub fn activation(body: &[u8]) -> Result<PolarActivation, LicenseError> {
    let json = object(body).ok_or(LicenseError::Unreachable)?;
    let id = json.get("id").and_then(Value::as_str);
    let benefit = json
        .get("license_key")
        .and_then(|key| key.get("benefit_id"))
        .and_then(Value::as_str);
    match (id, benefit) {
        (Some(id), Some(benefit)) => Ok(PolarActivation {
            activation_id: id.to_string(),
            benefit_id: benefit.to_string(),
        }),
        _ => Err(LicenseError::Unreachable),
    }
}

pub fn benefit_id(body: &[u8]) -> Result<String, LicenseError> {
    object(body)
        .and_then(|json| json.get("benefit_id")?.as_str().map(str::to_string))
        .ok_or(LicenseError::Unreachable)
}

/// Only Polar's own error bodies count as a no. Anything else (an outage, a
/// proxy's HTML page, a request Polar couldn't parse) keeps the key.
pub fn error(status: u16, body: &[u8]) -> LicenseError {
    let Some(json) = object(body) else {
        return LicenseError::Unreachable;
    };
    let (Some(kind), Some(detail)) = (
        json.get("error").and_then(Value::as_str),
        json.get("detail").and_then(Value::as_str),
    ) else {
        return LicenseError::Unreachable;
    };
    match (status, kind) {
        (403, "NotPermitted") => {
            if detail.to_lowercase().contains("limit") {
                LicenseError::ActivationLimitReached(detail.to_string())
            } else {
                LicenseError::Rejected(detail.to_string())
            }
        }
        // Polar's stock 404 detail, meaning there's no such key.
        (404, "ResourceNotFound") if detail == "Not found" => LicenseError::UnknownKey,
        (404, "ResourceNotFound") => LicenseError::Rejected(detail.to_string()),
        _ => LicenseError::Unreachable,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use mockito::Matcher;
    use serde_json::json;

    #[test]
    fn activation_reads_its_id_and_the_keys_benefit() {
        let body = br#"{"id":"act-1","license_key_id":"lk-1","label":"Mac","meta":{},"created_at":"2026-11-03T00:00:00Z","modified_at":null,"license_key":{"id":"lk-1","benefit_id":"b-sa","key":"K","status":"granted"}}"#;
        assert_eq!(
            activation(body),
            Ok(PolarActivation {
                activation_id: "act-1".into(),
                benefit_id: "b-sa".into()
            })
        );
    }

    #[test]
    fn validation_reads_the_benefit() {
        let body = br#"{"id":"lk-1","benefit_id":"b-ff","key":"K","status":"granted","activation":{"id":"act-1"}}"#;
        assert_eq!(benefit_id(body), Ok("b-ff".into()));
    }

    #[test]
    fn activation_limit_is_its_own_error() {
        assert_eq!(
            error(
                403,
                br#"{"error":"NotPermitted","detail":"License key activation limit already reached"}"#
            ),
            LicenseError::ActivationLimitReached(
                "License key activation limit already reached".into()
            )
        );
    }

    #[test]
    fn revoked_and_unknown_keys() {
        assert_eq!(
            error(
                403,
                br#"{"error":"NotPermitted","detail":"License key has expired."}"#
            ),
            LicenseError::Rejected("License key has expired.".into())
        );
        assert_eq!(
            error(
                404,
                br#"{"error":"ResourceNotFound","detail":"License key is no longer active."}"#
            ),
            LicenseError::Rejected("License key is no longer active.".into())
        );
        assert_eq!(
            error(404, br#"{"error":"ResourceNotFound","detail":"Not found"}"#),
            LicenseError::UnknownKey
        );
    }

    #[test]
    fn anything_unexpected_keeps_the_key() {
        assert_eq!(
            error(404, b"<html>Not Found</html>"),
            LicenseError::Unreachable
        );
        assert_eq!(error(503, b""), LicenseError::Unreachable);
        assert_eq!(
            error(
                422,
                br#"{"detail":[{"loc":["body","organization_id"],"msg":"invalid","type":"uuid_parsing"}]}"#
            ),
            LicenseError::Unreachable
        );
        assert_eq!(
            benefit_id(br#"{"benefit":"b-ff"}"#),
            Err(LicenseError::Unreachable)
        );
    }

    #[test]
    fn which_forbidden_answers_mean_no() {
        let cases: [(u16, &[u8], LicenseError); 3] = [
            (
                403,
                br#"{"error":"NotPermitted","detail":"Activation Limit reached"}"#,
                LicenseError::ActivationLimitReached("Activation Limit reached".into()),
            ),
            (
                403,
                br#"{"error":"Forbidden","detail":"You are not allowed to do this."}"#,
                LicenseError::Unreachable,
            ),
            (
                403,
                br#"{"detail":"Not authenticated"}"#,
                LicenseError::Unreachable,
            ),
        ];
        for (status, body, expected) in cases {
            assert_eq!(error(status, body), expected, "{status}");
        }
    }

    #[test]
    fn messages_match_the_mac_app() {
        assert_eq!(
            LicenseError::UnknownKey.to_string(),
            "That key wasn't found. Copy it again from your purchase email."
        );
        assert_eq!(
            LicenseError::Unreachable.to_string(),
            "Couldn't reach the license server. Check your connection and try again."
        );
        assert_eq!(
            LicenseError::Rejected("License key has expired.".into()).to_string(),
            "License key has expired."
        );
    }

    #[tokio::test]
    async fn activate_posts_the_key_label_and_organization() {
        let mut server = mockito::Server::new_async().await;
        let mock = server
            .mock("POST", "/activate")
            .match_header("content-type", "application/json")
            .match_body(Matcher::Json(json!({
                "key": "K", "label": "Desk", "organization_id": "org-1"
            })))
            .with_status(200)
            .with_body(r#"{"id":"act-1","license_key":{"benefit_id":"b-ff"}}"#)
            .create_async()
            .await;
        let client = PolarClient::new("org-1", format!("{}/", server.url()));
        assert_eq!(
            client.activate("K", "Desk").await,
            Ok(PolarActivation {
                activation_id: "act-1".into(),
                benefit_id: "b-ff".into()
            })
        );
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn validate_sends_the_activation_when_there_is_one() {
        let mut server = mockito::Server::new_async().await;
        let with = server
            .mock("POST", "/validate")
            .match_body(Matcher::Json(json!({
                "key": "K", "activation_id": "act-1", "organization_id": "org-1"
            })))
            .with_status(200)
            .with_body(r#"{"benefit_id":"b-mx"}"#)
            .create_async()
            .await;
        let without = server
            .mock("POST", "/validate")
            .match_body(Matcher::Json(
                json!({ "key": "K", "organization_id": "org-1" }),
            ))
            .with_status(200)
            .with_body(r#"{"benefit_id":"b-ff"}"#)
            .create_async()
            .await;
        let client = PolarClient::new("org-1", server.url());
        assert_eq!(client.validate("K", Some("act-1")).await, Ok("b-mx".into()));
        assert_eq!(client.validate("K", None).await, Ok("b-ff".into()));
        with.assert_async().await;
        without.assert_async().await;
    }

    #[tokio::test]
    async fn deactivate_expects_no_content() {
        let mut server = mockito::Server::new_async().await;
        server
            .mock("POST", "/deactivate")
            .match_body(Matcher::Json(json!({
                "key": "K", "activation_id": "act-1", "organization_id": "org-1"
            })))
            .with_status(204)
            .create_async()
            .await;
        let client = PolarClient::new("org-1", server.url());
        assert_eq!(client.deactivate("K", "act-1").await, Ok(()));
    }

    #[tokio::test]
    async fn polar_errors_come_through_mapped() {
        let mut server = mockito::Server::new_async().await;
        server
            .mock("POST", "/activate")
            .with_status(403)
            .with_body(r#"{"error":"NotPermitted","detail":"License key activation limit already reached"}"#)
            .create_async()
            .await;
        server
            .mock("POST", "/validate")
            .with_status(502)
            .with_body("<html>Bad Gateway</html>")
            .create_async()
            .await;
        let client = PolarClient::new("org-1", server.url());
        assert_eq!(
            client.activate("K", "Desk").await,
            Err(LicenseError::ActivationLimitReached(
                "License key activation limit already reached".into()
            ))
        );
        assert_eq!(
            client.validate("K", None).await,
            Err(LicenseError::Unreachable)
        );
    }

    #[tokio::test]
    async fn no_server_means_unreachable() {
        let client = PolarClient::new("org-1", "http://127.0.0.1:9");
        assert_eq!(
            client.validate("K", None).await,
            Err(LicenseError::Unreachable)
        );
    }

    #[tokio::test]
    async fn a_build_without_an_organization_asks_nobody() {
        let mut server = mockito::Server::new_async().await;
        let mock = server
            .mock("POST", Matcher::Any)
            .expect(0)
            .create_async()
            .await;
        let client = PolarClient::new("", server.url());
        assert_eq!(
            client.validate("K", None).await,
            Err(LicenseError::Unreachable)
        );
        mock.assert_async().await;
    }
}
