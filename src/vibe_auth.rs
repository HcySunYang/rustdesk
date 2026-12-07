use base::config::keys;
use hbb_common::{
    config::{Config, LocalConfig},
    log,
    tokio::{self, time::Duration},
};
use serde::{Deserialize, Serialize};

const CONNECT_TICKET_PREFIX: &[u8] = b"vr-tkt-v1:";
const CONNECT_TICKET_MIN_LEN: usize = 16;
const CONNECT_TICKET_MAX_LEN: usize = 128;
const TICKET_HTTP_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Serialize)]
struct IssueTicketRequest<'a> {
    source_id: &'a str,
    target_id: &'a str,
}

#[derive(Deserialize)]
struct IssueTicketResponse {
    ticket: String,
}

#[derive(Serialize)]
struct VerifyTicketRequest<'a> {
    ticket: &'a str,
    source_id: &'a str,
    target_id: &'a str,
}

#[derive(Deserialize)]
struct VerifyTicketResponse {
    ok: bool,
}

fn is_valid_ticket_str(ticket: &str) -> bool {
    let len = ticket.len();
    (CONNECT_TICKET_MIN_LEN..=CONNECT_TICKET_MAX_LEN).contains(&len)
        && ticket
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

pub fn encode_connect_ticket(ticket: &str) -> Option<Vec<u8>> {
    if !is_valid_ticket_str(ticket) {
        return None;
    }
    let mut out = Vec::with_capacity(CONNECT_TICKET_PREFIX.len() + ticket.len());
    out.extend_from_slice(CONNECT_TICKET_PREFIX);
    out.extend_from_slice(ticket.as_bytes());
    Some(out)
}

pub fn decode_connect_ticket(password_bytes: &[u8]) -> Option<String> {
    let rest = password_bytes.strip_prefix(CONNECT_TICKET_PREFIX)?;
    let ticket = std::str::from_utf8(rest).ok()?;
    if !is_valid_ticket_str(ticket) {
        return None;
    }
    Some(ticket.to_owned())
}

fn resolve_https_api_server() -> Option<String> {
    let api_server = crate::get_api_server(
        Config::get_option(keys::OPTION_API_SERVER),
        Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER),
    );
    if api_server.starts_with("https://") {
        Some(api_server)
    } else {
        None
    }
}

/// Requests a short-lived one-time same-account connect ticket from `vr/api`.
/// Returns `None` on any precondition miss or network failure so callers cleanly
/// fall back to RustDesk's standard password / manual-accept flow.
pub async fn try_fetch_connect_ticket(target_id: &str) -> Option<Vec<u8>> {
    if target_id.is_empty() || crate::common::is_direct_ip_access(target_id) {
        return None;
    }
    let api_server = resolve_https_api_server()?;
    let my_id = Config::get_id();
    if my_id.is_empty() || my_id == target_id {
        return None;
    }
    let access_token = LocalConfig::get_option("access_token");
    if access_token.is_empty() {
        return None;
    }

    let url = format!("{}/api/vr/connect-ticket", api_server);
    let body = IssueTicketRequest {
        source_id: &my_id,
        target_id,
    };
    let req = async {
        let client = crate::hbbs_http::create_http_client_async_with_url_strict(&url)
            .await
            .map_err(|e| format!("strict client: {e}"))?;
        let resp = client
            .post(&url)
            .bearer_auth(&access_token)
            .timeout(TICKET_HTTP_TIMEOUT)
            .json(&body)
            .send()
            .await
            .map_err(|e| format!("request: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!("status={}", resp.status()));
        }
        let parsed = resp
            .json::<IssueTicketResponse>()
            .await
            .map_err(|e| format!("parse: {e}"))?;
        Ok::<String, String>(parsed.ticket)
    };

    match tokio::time::timeout(TICKET_HTTP_TIMEOUT, req).await {
        Ok(Ok(ticket)) => encode_connect_ticket(&ticket),
        Ok(Err(reason)) => {
            log::debug!(
                "Same-account connect ticket unavailable for target={} ({})",
                target_id,
                reason
            );
            None
        }
        Err(_) => {
            log::debug!(
                "Same-account connect ticket timed out for target={}",
                target_id
            );
            None
        }
    }
}

/// Verifies and consumes a one-time same-account connect ticket with `vr/api`
/// using the controlled host's own logged-in Bearer token (fail-closed).
pub async fn verify_connect_ticket(ticket: &str, source_id: &str, target_id: &str) -> bool {
    if !is_valid_ticket_str(ticket)
        || source_id.is_empty()
        || target_id.is_empty()
        || source_id == target_id
    {
        return false;
    }
    let Some(api_server) = resolve_https_api_server() else {
        return false;
    };

    // Read from disk off the Tokio runtime so standalone `--server` / LaunchAgent
    // processes always reflect the latest login/logout state immediately.
    let access_token = match tokio::task::spawn_blocking(|| {
        LocalConfig::get_option_from_file("access_token")
    })
    .await
    {
        Ok(token) => token,
        Err(err) => {
            log::warn!("Failed to read local access_token for ticket verification: {err}");
            return false;
        }
    };
    if access_token.is_empty() {
        return false;
    }

    let url = format!("{}/api/vr/verify-ticket", api_server);
    let body = VerifyTicketRequest {
        ticket,
        source_id,
        target_id,
    };
    let req = async {
        let client = crate::hbbs_http::create_http_client_async_with_url_strict(&url)
            .await
            .map_err(|e| format!("strict client: {e}"))?;
        let resp = client
            .post(&url)
            .bearer_auth(&access_token)
            .timeout(TICKET_HTTP_TIMEOUT)
            .json(&body)
            .send()
            .await
            .map_err(|e| format!("request: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!("status={}", resp.status()));
        }
        let parsed = resp
            .json::<VerifyTicketResponse>()
            .await
            .map_err(|e| format!("parse: {e}"))?;
        Ok::<bool, String>(parsed.ok)
    };

    match tokio::time::timeout(TICKET_HTTP_TIMEOUT, req).await {
        Ok(Ok(ok)) => ok,
        Ok(Err(reason)) => {
            log::info!(
                "Same-account ticket rejected for source={} ({})",
                source_id,
                reason
            );
            false
        }
        Err(_) => {
            log::warn!(
                "Same-account ticket verify timed out for source={}",
                source_id
            );
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encode_decode_connect_ticket_roundtrip_and_validation() {
        let valid = "AbCdEfGh12345678_-ZzYyXxWw001122";
        let encoded = encode_connect_ticket(valid).expect("valid ticket must encode");
        assert!(encoded.starts_with(CONNECT_TICKET_PREFIX));
        assert_eq!(decode_connect_ticket(&encoded).as_deref(), Some(valid));

        // Plain password hashes (32 raw bytes without prefix) must never decode as tickets.
        assert_eq!(decode_connect_ticket(&[0x42u8; 32]), None);
        assert_eq!(decode_connect_ticket(b""), None);
        assert_eq!(decode_connect_ticket(b"vr-tkt-v1:short"), None);
        assert_eq!(
            decode_connect_ticket(b"vr-tkt-v1:invalid whitespace 123456"),
            None
        );
        assert!(encode_connect_ticket("too-short").is_none());
        assert!(encode_connect_ticket(&"a".repeat(129)).is_none());
    }
}
