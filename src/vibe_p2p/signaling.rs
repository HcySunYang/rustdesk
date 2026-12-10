use hbb_common::{
    anyhow::{anyhow, bail},
    config::{self, Config, LocalConfig},
    futures_util::{SinkExt, StreamExt},
    log,
    rand::{self, Rng},
    tokio::{
        self,
        net::TcpStream,
        sync::{mpsc, Notify},
        time,
    },
    verifier, ResultType,
};
use lazy_static::lazy_static;
use serde::{Deserialize, Serialize};
use std::{
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio_tungstenite::{
    connect_async_tls_with_config,
    tungstenite::{
        client::IntoClientRequest,
        http::{header, HeaderValue, Request},
        protocol::{Message as WsMessage, WebSocketConfig},
    },
    Connector, MaybeTlsStream, WebSocketStream,
};
use url::Url;
use uuid::Uuid;

#[cfg(not(target_os = "ios"))]
use crate::server::ServerPtr;

pub const SIGNAL_PROTOCOL_VERSION: u8 = 1;
pub const SIGNAL_ROLE_HOST: &str = "host";
pub const SIGNAL_ROLE_CLIENT: &str = "client";
pub const MAX_SIGNAL_BYTES: usize = 16 * 1024;
pub const MAX_TRICKLE_ICE_PER_SESSION: usize = 64;
const SIGNAL_CONNECT_TIMEOUT: Duration = Duration::from_secs(8);
const SIGNAL_PING_INTERVAL: Duration = Duration::from_secs(45);
const SIGNAL_IDLE_RECHECK: Duration = Duration::from_secs(5);
#[cfg(not(target_os = "ios"))]
const SIGNAL_SUPERSEDED_YIELD: Duration = Duration::from_secs(10);
#[cfg(not(target_os = "ios"))]
const WS_CLOSE_SUPERSEDED: u16 = 4409;
const SIGNAL_OUTBOUND_QUEUE: usize = 128;

lazy_static! {
    static ref SERVICE_STATE_NOTIFY: Notify = Notify::new();
}

/// Wakes the controlled-side WSS signaling loop immediately when `RendezvousMediator::restart()`
/// runs (e.g., when the user toggles `stop-service = Y` or updates server/proxy settings).
pub fn notify_service_state_changed() {
    SERVICE_STATE_NOTIFY.notify_waiters();
}

pub fn is_controlled_service_disabled() -> bool {
    config::is_outgoing_only()
        || config::option2bool("stop-service", &Config::get_option("stop-service"))
        || Config::is_proxy()
}

pub type SignalWsStream = WebSocketStream<MaybeTlsStream<TcpStream>>;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SignalEnvelope {
    pub v: u8,
    #[serde(rename = "type")]
    pub msg_type: String,
    pub trace_id: String,
    pub from_device: String,
    pub to_device: String,
    pub ts_ms: u64,
    #[serde(default)]
    pub payload: serde_json::Value,
}

impl SignalEnvelope {
    pub fn new(
        msg_type: impl Into<String>,
        trace_id: impl Into<String>,
        from_device: impl Into<String>,
        to_device: impl Into<String>,
        payload: serde_json::Value,
    ) -> Self {
        Self {
            v: SIGNAL_PROTOCOL_VERSION,
            msg_type: msg_type.into(),
            trace_id: trace_id.into(),
            from_device: from_device.into(),
            to_device: to_device.into(),
            ts_ms: now_ms(),
            payload,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq, Eq)]
pub struct UpnpMappedPayload {
    pub ip: String,
    pub port: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq, Eq)]
pub struct NatProfilePayload {
    pub udp_nat: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub port_stride: Option<i32>,
    pub ipv6_ready: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub upnp_mapped: Option<UpnpMappedPayload>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub external_ipv4s: Vec<String>,
    #[serde(default)]
    pub lan_candidates: Vec<String>,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::ZERO)
        .as_millis() as u64
}

/// Converts an `https://` API base URL into `wss://<host>[:port]/api/vr/signal` (fail-closed on non-HTTPS).
pub fn api_url_to_signal_ws_url(api_server: &str) -> Option<String> {
    let trimmed = api_server.trim();
    if trimmed.is_empty() {
        return None;
    }
    let parsed = Url::parse(trimmed).ok()?;
    if parsed.scheme() != "https" {
        return None;
    }
    let host = parsed.host_str()?;
    if host.is_empty() {
        return None;
    }
    match parsed.port() {
        Some(port) => Some(format!("wss://{host}:{port}/api/vr/signal")),
        None => Some(format!("wss://{host}/api/vr/signal")),
    }
}

/// Builds an authenticated WSS Upgrade request using HTTP headers ONLY (never URL query params).
#[cfg(test)]
pub fn build_signal_request(
    ws_url: &str,
    access_token: &str,
    device_id: &str,
) -> ResultType<Request<()>> {
    build_signal_request_with_role(ws_url, access_token, device_id, SIGNAL_ROLE_HOST)
}

pub fn build_signal_request_with_role(
    ws_url: &str,
    access_token: &str,
    device_id: &str,
    role: &str,
) -> ResultType<Request<()>> {
    let ws_url = ws_url.trim();
    if !ws_url.starts_with("wss://") {
        bail!("signal URL must use strict wss:// scheme");
    }
    if ws_url.contains('?') || ws_url.contains('#') {
        bail!("signal URL must not carry query or fragment parameters");
    }
    let token = access_token.trim();
    let dev_id = device_id.trim();
    if token.is_empty() || dev_id.is_empty() {
        bail!("signal auth requires non-empty access_token and device_id");
    }
    if role != SIGNAL_ROLE_HOST && role != SIGNAL_ROLE_CLIENT {
        bail!("invalid signal role: {role}");
    }

    let mut req = ws_url
        .into_client_request()
        .map_err(|e| anyhow!("invalid signal websocket request: {e}"))?;
    let auth_val = HeaderValue::from_str(&format!("Bearer {token}"))
        .map_err(|_| anyhow!("invalid characters in signal access_token header"))?;
    let dev_val = HeaderValue::from_str(dev_id)
        .map_err(|_| anyhow!("invalid characters in signal device_id header"))?;
    let role_val = HeaderValue::from_str(role)
        .map_err(|_| anyhow!("invalid characters in signal role header"))?;
    req.headers_mut().insert(header::AUTHORIZATION, auth_val);
    req.headers_mut().insert("X-VR-Device-Id", dev_val);
    req.headers_mut().insert("X-VR-Signal-Role", role_val);
    Ok(req)
}

pub fn encode_envelope(env: &SignalEnvelope) -> ResultType<String> {
    let json = serde_json::to_string(env)?;
    if json.len() > MAX_SIGNAL_BYTES {
        bail!("signal envelope exceeds {} byte limit", MAX_SIGNAL_BYTES);
    }
    Ok(json)
}

pub fn decode_envelope(raw: &str) -> ResultType<SignalEnvelope> {
    if raw.len() > MAX_SIGNAL_BYTES {
        bail!("incoming signal envelope exceeds {} byte limit", MAX_SIGNAL_BYTES);
    }
    let env: SignalEnvelope = serde_json::from_str(raw)?;
    if env.v != SIGNAL_PROTOCOL_VERSION {
        bail!("unsupported signal protocol version: {}", env.v);
    }
    if env.msg_type.is_empty() {
        bail!("signal envelope missing type");
    }
    Ok(env)
}

/// Reconnect backoff schedule: 1s -> 2s -> 5s -> 15s -> 30s with +/-20% jitter (`jitter_unit` in [-1.0, 1.0]).
pub fn reconnect_backoff_ms(attempt: u32, jitter_unit: f64) -> u64 {
    const STEPS_MS: [u64; 5] = [1_000, 2_000, 5_000, 15_000, 30_000];
    let base = STEPS_MS[(attempt as usize).min(STEPS_MS.len() - 1)] as f64;
    let clamped = jitter_unit.clamp(-1.0, 1.0);
    let factor = 1.0 + 0.2 * clamped;
    (base * factor).round().max(100.0) as u64
}

pub async fn connect_signal_ws(
    ws_url: &str,
    access_token: &str,
    device_id: &str,
    role: &str,
) -> ResultType<SignalWsStream> {
    let req = build_signal_request_with_role(ws_url, access_token, device_id, role)?;
    let tls_cfg = verifier::client_config(false)?;
    let mut ws_cfg = WebSocketConfig::default();
    ws_cfg.max_message_size = Some(MAX_SIGNAL_BYTES);
    ws_cfg.max_frame_size = Some(MAX_SIGNAL_BYTES);

    let (ws_stream, _resp) = time::timeout(
        SIGNAL_CONNECT_TIMEOUT,
        connect_async_tls_with_config(
            req,
            Some(ws_cfg),
            false,
            Some(Connector::Rustls(Arc::new(tls_cfg))),
        ),
    )
    .await
    .map_err(|_| anyhow!("signal WSS connect timeout"))?
    .map_err(|e| anyhow!("signal WSS connect failed: {e}"))?;
    Ok(ws_stream)
}

/// Lightweight per-attempt WSS signaling session used by the controlling side during Stage 1.
/// Dropping the session cancels its background I/O pump and closes the socket cleanly.
pub struct SignalSession {
    tx: mpsc::Sender<SignalEnvelope>,
    rx: mpsc::Receiver<SignalEnvelope>,
    pump_handle: tokio::task::JoinHandle<()>,
}

impl SignalSession {
    pub async fn connect(
        ws_url: &str,
        access_token: &str,
        device_id: &str,
    ) -> ResultType<Self> {
        let ws = connect_signal_ws(ws_url, access_token, device_id, SIGNAL_ROLE_CLIENT).await?;
        let (mut sink, mut stream) = ws.split();
        let (out_tx, mut out_rx) = mpsc::channel::<SignalEnvelope>(SIGNAL_OUTBOUND_QUEUE);
        let (in_tx, in_rx) = mpsc::channel::<SignalEnvelope>(SIGNAL_OUTBOUND_QUEUE);

        let pump_handle = tokio::spawn(async move {
            loop {
                tokio::select! {
                    maybe_out = out_rx.recv() => {
                        let Some(env) = maybe_out else {
                            let _ = sink.close().await;
                            break;
                        };
                        match encode_envelope(&env) {
                            Ok(text) => {
                                if sink.send(WsMessage::Text(text.into())).await.is_err() {
                                    break;
                                }
                            }
                            Err(e) => {
                                log::debug!("vibe_p2p signal encode rejected: {e}");
                            }
                        }
                    }
                    maybe_in = stream.next() => {
                        match maybe_in {
                            Some(Ok(WsMessage::Text(text))) => {
                                if let Ok(env) = decode_envelope(text.as_str()) {
                                    if env.msg_type == "ping" {
                                        let pong = SignalEnvelope::new(
                                            "pong",
                                            env.trace_id,
                                            env.to_device,
                                            env.from_device,
                                            serde_json::json!({}),
                                        );
                                        if let Ok(t) = encode_envelope(&pong) {
                                            let _ = sink.send(WsMessage::Text(t.into())).await;
                                        }
                                    } else if in_tx.send(env).await.is_err() {
                                        break;
                                    }
                                }
                            }
                            Some(Ok(WsMessage::Ping(data))) => {
                                if sink.send(WsMessage::Pong(data)).await.is_err() {
                                    break;
                                }
                            }
                            Some(Ok(WsMessage::Pong(_))) => {}
                            Some(Ok(WsMessage::Close(_))) | Some(Err(_)) | None => break,
                            Some(Ok(_)) => {}
                        }
                    }
                }
            }
        });

        Ok(Self {
            tx: out_tx,
            rx: in_rx,
            pump_handle,
        })
    }

    pub fn sender(&self) -> mpsc::Sender<SignalEnvelope> {
        self.tx.clone()
    }

    pub async fn send(&self, env: SignalEnvelope) -> ResultType<()> {
        self.tx
            .send(env)
            .await
            .map_err(|_| anyhow!("signal session closed"))
    }

    pub async fn recv(&mut self) -> Option<SignalEnvelope> {
        self.rx.recv().await
    }
}

impl Drop for SignalSession {
    fn drop(&mut self) {
        self.pump_handle.abort();
    }
}

#[cfg(not(target_os = "ios"))]
async fn read_local_access_token_from_disk() -> String {
    tokio::task::spawn_blocking(|| LocalConfig::get_option_from_file("access_token"))
        .await
        .unwrap_or_default()
        .trim()
        .to_owned()
}

/// Long-lived controlled-side signaling daemon started from `RendezvousMediator::start_all()`.
#[cfg(not(target_os = "ios"))]
pub async fn run_controlled_signal_loop(server: ServerPtr) {
    super::upgrade::ensure_network_change_monitor_started();
    let responder = Arc::new(super::punch::ControlledResponder::new(server));

    // Debounced OS network-change listener on the long-lived service runtime: collapses
    // bursts of `SCDynamicStore` callbacks into one single-flight refresh of NAT + UPnP.
    let net_responder = responder.clone();
    let _net_watch_guard = super::punch::AbortOnDrop(tokio::spawn(async move {
        let mut net_rx = super::upgrade::subscribe_network_changes();
        loop {
            if net_rx.changed().await.is_err() {
                break;
            }
            time::sleep(super::upgrade::NETWORK_CHANGE_DEBOUNCE).await;
            let _ = net_rx.borrow_and_update();
            if is_controlled_service_disabled()
                || !super::is_vibe_p2p_enabled_for_server().await
            {
                continue;
            }
            net_responder.on_network_changed().await;
        }
    }));

    let mut attempt: u32 = 0;

    loop {
        if is_controlled_service_disabled() || !super::is_vibe_p2p_enabled_for_server().await {
            attempt = 0;
            let state_notified = SERVICE_STATE_NOTIFY.notified();
            tokio::select! {
                _ = state_notified => {}
                _ = time::sleep(SIGNAL_IDLE_RECHECK) => {}
            }
            continue;
        }

        let Some(ws_url) = super::resolve_signal_ws_url() else {
            attempt = 0;
            time::sleep(SIGNAL_IDLE_RECHECK).await;
            continue;
        };

        let my_id = Config::get_id();
        let access_token = read_local_access_token_from_disk().await;
        if my_id.is_empty() || access_token.is_empty() {
            attempt = 0;
            time::sleep(SIGNAL_IDLE_RECHECK).await;
            continue;
        }

        match connect_signal_ws(&ws_url, &access_token, &my_id, SIGNAL_ROLE_HOST).await {
            Ok(ws) => {
                log::info!("vibe_p2p controlled signal WSS connected");
                attempt = 0;
                // Warm NAT profile and UPnP mapping only after WSS connects (network/routing ready)
                // and off the accept loop so incoming offers are never delayed.
                let warm_responder = responder.clone();
                tokio::spawn(async move {
                    warm_responder.ensure_warm().await;
                });
                let superseded =
                    drive_controlled_ws(ws, &my_id, &access_token, responder.clone()).await;
                if superseded {
                    // Local UI process briefly claimed this device_id for an outgoing Stage 1
                    // handshake; yield long enough for Stage 1 to finish before reconnecting.
                    log::debug!(
                        "vibe_p2p controlled signal superseded (4409); yielding {}s",
                        SIGNAL_SUPERSEDED_YIELD.as_secs()
                    );
                    time::sleep(SIGNAL_SUPERSEDED_YIELD).await;
                }
            }
            Err(err) => {
                let jitter: f64 = rand::thread_rng().gen_range(-1.0..=1.0);
                let backoff = reconnect_backoff_ms(attempt, jitter);
                log::debug!(
                    "vibe_p2p controlled signal connect failed (attempt={}, retry_ms={}): {}",
                    attempt,
                    backoff,
                    err
                );
                attempt = attempt.saturating_add(1);
                time::sleep(Duration::from_millis(backoff)).await;
            }
        }
    }
}

#[cfg(not(target_os = "ios"))]
async fn drive_controlled_ws(
    ws: SignalWsStream,
    my_id: &str,
    connected_token: &str,
    responder: Arc<super::punch::ControlledResponder>,
) -> bool {
    let (mut sink, mut stream) = ws.split();
    let (out_tx, mut out_rx) = mpsc::channel::<SignalEnvelope>(SIGNAL_OUTBOUND_QUEUE);
    let mut ping_interval = time::interval(SIGNAL_PING_INTERVAL);
    ping_interval.tick().await; // consume immediate first tick

    loop {
        let state_notified = SERVICE_STATE_NOTIFY.notified();
        if is_controlled_service_disabled() {
            let _ = sink.close().await;
            return false;
        }
        tokio::select! {
            _ = state_notified => {
                if is_controlled_service_disabled()
                    || !super::is_vibe_p2p_enabled_for_server().await
                {
                    log::info!("vibe_p2p controlled signal closing immediately on service state change");
                    let _ = sink.close().await;
                    return false;
                }
            }
            _ = ping_interval.tick() => {
                // Re-check logout / stop-service / feature disable so we drop WSS promptly.
                if is_controlled_service_disabled()
                    || !super::is_vibe_p2p_enabled_for_server().await
                {
                    let _ = sink.close().await;
                    return false;
                }
                let latest_token = read_local_access_token_from_disk().await;
                if latest_token.is_empty() || latest_token != connected_token {
                    log::info!("vibe_p2p controlled signal closing due to token change/logout");
                    let _ = sink.close().await;
                    return false;
                }
                let ping_trace = format!("cli-{}", Uuid::new_v4().simple());
                let ping = SignalEnvelope::new("ping", ping_trace, my_id, "server", serde_json::json!({}));
                if let Ok(text) = encode_envelope(&ping) {
                    if sink.send(WsMessage::Text(text.into())).await.is_err() {
                        return false;
                    }
                }
            }
            maybe_out = out_rx.recv() => {
                let Some(env) = maybe_out else {
                    return false;
                };
                match encode_envelope(&env) {
                    Ok(text) => {
                        if sink.send(WsMessage::Text(text.into())).await.is_err() {
                            return false;
                        }
                    }
                    Err(e) => {
                        log::debug!("vibe_p2p controlled signal encode rejected: {e}");
                    }
                }
            }
            maybe_in = stream.next() => {
                match maybe_in {
                    Some(Ok(WsMessage::Text(text))) => {
                        let env = match decode_envelope(text.as_str()) {
                            Ok(env) => env,
                            Err(e) => {
                                log::trace!("vibe_p2p controlled signal dropped invalid msg: {e}");
                                continue;
                            }
                        };
                        match env.msg_type.as_str() {
                            "ping" => {
                                let trace_id = if env.trace_id.is_empty() {
                                    format!("pong-{}", Uuid::new_v4().simple())
                                } else {
                                    env.trace_id
                                };
                                let pong = SignalEnvelope::new(
                                    "pong",
                                    trace_id,
                                    my_id,
                                    env.from_device,
                                    serde_json::json!({}),
                                );
                                let _ = out_tx.try_send(pong);
                            }
                            "pong" => {}
                            "offer" | "ice" | "nat_profile" | "punch_plan" | "punch_sync" => {
                                if is_controlled_service_disabled() {
                                    log::info!("vibe_p2p controlled signal closing on incoming {} while service disabled", env.msg_type);
                                    let _ = sink.close().await;
                                    return false;
                                }
                                responder.handle_incoming_signal(env, out_tx.clone()).await;
                            }
                            other => {
                                log::trace!("vibe_p2p controlled signal ignoring type={other}");
                            }
                        }
                    }
                    Some(Ok(WsMessage::Ping(data))) => {
                        if sink.send(WsMessage::Pong(data)).await.is_err() {
                            return false;
                        }
                    }
                    Some(Ok(WsMessage::Pong(_))) => {}
                    Some(Ok(WsMessage::Close(frame))) => {
                        let superseded = frame
                            .as_ref()
                            .is_some_and(|f| u16::from(f.code) == WS_CLOSE_SUPERSEDED);
                        log::debug!(
                            "vibe_p2p controlled signal WSS closed (superseded={superseded})"
                        );
                        return superseded;
                    }
                    Some(Err(_)) | None => {
                        log::debug!("vibe_p2p controlled signal WSS disconnected");
                        return false;
                    }
                    Some(Ok(_)) => {}
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn api_url_to_signal_ws_url_validation() {
        assert_eq!(
            api_url_to_signal_ws_url("https://vr.example.com:9443"),
            Some("wss://vr.example.com:9443/api/vr/signal".to_owned())
        );
        assert_eq!(
            api_url_to_signal_ws_url("https://vr.example.com:9443/some/path?x=1"),
            Some("wss://vr.example.com:9443/api/vr/signal".to_owned())
        );
        assert_eq!(
            api_url_to_signal_ws_url("https://vr.example.com/"),
            Some("wss://vr.example.com/api/vr/signal".to_owned())
        );
        // Fail-closed on non-HTTPS schemes
        assert_eq!(api_url_to_signal_ws_url("http://vr.example.com:9443"), None);
        assert_eq!(api_url_to_signal_ws_url("ws://vr.example.com:9443"), None);
        assert_eq!(api_url_to_signal_ws_url(""), None);
    }

    #[test]
    fn build_signal_request_uses_headers_only_and_zero_query_params() {
        let req = build_signal_request(
            "wss://vr.example.com:9443/api/vr/signal",
            "tok_test_123",
            "123456789",
        )
        .unwrap();
        assert_eq!(req.uri().query(), None);
        assert_eq!(
            req.headers()
                .get(header::AUTHORIZATION)
                .and_then(|v| v.to_str().ok()),
            Some("Bearer tok_test_123")
        );
        assert_eq!(
            req.headers()
                .get("X-VR-Device-Id")
                .and_then(|v| v.to_str().ok()),
            Some("123456789")
        );
        assert_eq!(
            req.headers()
                .get("X-VR-Signal-Role")
                .and_then(|v| v.to_str().ok()),
            Some(SIGNAL_ROLE_HOST)
        );

        let cli_req = build_signal_request_with_role(
            "wss://vr.example.com:9443/api/vr/signal",
            "tok_test_123",
            "123456789",
            SIGNAL_ROLE_CLIENT,
        )
        .unwrap();
        assert_eq!(
            cli_req
                .headers()
                .get("X-VR-Signal-Role")
                .and_then(|v| v.to_str().ok()),
            Some(SIGNAL_ROLE_CLIENT)
        );
        assert!(build_signal_request_with_role(
            "wss://vr.example.com:9443/api/vr/signal",
            "tok_test_123",
            "123456789",
            "invalid",
        )
        .is_err());

        // Reject query strings and plaintext ws://
        assert!(build_signal_request(
            "wss://vr.example.com:9443/api/vr/signal?token=leak",
            "tok_test_123",
            "123456789",
        )
        .is_err());
        assert!(build_signal_request(
            "ws://vr.example.com:9443/api/vr/signal",
            "tok_test_123",
            "123456789",
        )
        .is_err());
        assert!(build_signal_request(
            "wss://vr.example.com:9443/api/vr/signal",
            "",
            "123456789",
        )
        .is_err());
    }

    #[test]
    fn signal_envelope_roundtrip_and_16kb_guard() {
        let env = SignalEnvelope::new(
            "offer",
            "trace-1",
            "111222333",
            "444555666",
            serde_json::json!({"session_key": "abc"}),
        );
        let encoded = encode_envelope(&env).unwrap();
        let decoded = decode_envelope(&encoded).unwrap();
        assert_eq!(decoded.v, 1);
        assert_eq!(decoded.msg_type, "offer");
        assert_eq!(decoded.trace_id, "trace-1");
        assert_eq!(decoded.from_device, "111222333");
        assert_eq!(decoded.to_device, "444555666");

        let huge = SignalEnvelope::new(
            "offer",
            "trace-2",
            "111",
            "222",
            serde_json::json!({"blob": "x".repeat(MAX_SIGNAL_BYTES + 1)}),
        );
        assert!(encode_envelope(&huge).is_err());
        let huge_raw = format!("{{\"v\":1,\"type\":\"offer\",\"trace_id\":\"t\",\"from_device\":\"1\",\"to_device\":\"2\",\"ts_ms\":1,\"payload\":\"{}\"}}", "x".repeat(MAX_SIGNAL_BYTES));
        assert!(decode_envelope(&huge_raw).is_err());
    }

    #[test]
    fn reconnect_backoff_bounds() {
        assert_eq!(reconnect_backoff_ms(0, 0.0), 1_000);
        assert_eq!(reconnect_backoff_ms(0, -1.0), 800);
        assert_eq!(reconnect_backoff_ms(0, 1.0), 1_200);
        assert_eq!(reconnect_backoff_ms(1, 0.0), 2_000);
        assert_eq!(reconnect_backoff_ms(2, 0.0), 5_000);
        assert_eq!(reconnect_backoff_ms(3, 0.0), 15_000);
        assert_eq!(reconnect_backoff_ms(4, 0.0), 30_000);
        assert_eq!(reconnect_backoff_ms(99, 1.0), 36_000);
        assert_eq!(reconnect_backoff_ms(99, -1.0), 24_000);
    }

    #[tokio::test]
    async fn service_state_notify_wakes_controlled_loop_immediately() {
        let notified = SERVICE_STATE_NOTIFY.notified();
        tokio::pin!(notified);
        // Arm the waiter before firing notify_service_state_changed().
        notified.as_mut().enable();
        notify_service_state_changed();
        let res = time::timeout(Duration::from_millis(100), notified).await;
        assert!(res.is_ok(), "service state notification must wake waiters immediately");
    }
}
