#[cfg(not(target_os = "ios"))]
use hbb_common::futures_util::Stream;
use hbb_common::{
    anyhow::{anyhow, bail},
    config::{self, Config, LocalConfig},
    futures_util::{Sink, SinkExt, StreamExt},
    log,
    rand::{self, Rng},
    tokio::{
        self,
        net::TcpStream,
        sync::{mpsc, watch, Notify},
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
pub const SIGNAL_WRITE_TIMEOUT: Duration = Duration::from_secs(10);
pub const SIGNAL_READ_TIMEOUT: Duration = Duration::from_secs(60);
const SIGNAL_CONNECT_TIMEOUT: Duration = Duration::from_secs(8);
const SIGNAL_CLOSE_TIMEOUT: Duration = Duration::from_secs(2);
#[cfg(not(target_os = "ios"))]
const SIGNAL_NETWORK_CHANGE_CLOSE_TIMEOUT: Duration = Duration::from_secs(1);
const SIGNAL_PING_INTERVAL: Duration = Duration::from_secs(45);
const SIGNAL_IDLE_RECHECK: Duration = Duration::from_secs(5);
#[cfg(not(target_os = "ios"))]
const SIGNAL_SUPERSEDED_YIELD: Duration = Duration::from_secs(10);
#[cfg(not(target_os = "ios"))]
const WS_CLOSE_SUPERSEDED: u16 = 4409;
const SIGNAL_OUTBOUND_QUEUE: usize = 128;

lazy_static! {
    static ref SERVICE_STATE_NOTIFY: Notify = Notify::new();
    static ref SERVICE_STATE_WATCH: (watch::Sender<u64>, watch::Receiver<u64>) =
        watch::channel(0u64);
}

/// Wakes the controlled-side WSS signaling loop and Tailscale listener immediately when
/// `RendezvousMediator::restart()` runs (e.g., when the user toggles `stop-service = Y` or
/// updates server/proxy settings).
pub fn notify_service_state_changed() {
    SERVICE_STATE_WATCH
        .0
        .send_modify(|seq| *seq = seq.wrapping_add(1));
    SERVICE_STATE_NOTIFY.notify_waiters();
}

#[allow(dead_code)]
pub fn subscribe_service_state_changes() -> watch::Receiver<u64> {
    SERVICE_STATE_WATCH.0.subscribe()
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
    #[serde(default)]
    pub ipv6_udp_reachable: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub upnp_mapped: Option<UpnpMappedPayload>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub external_ipv4s: Vec<String>,
    #[serde(default)]
    pub lan_candidates: Vec<String>,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tailscale_ips: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tailscale_port: Option<u16>,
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

async fn send_ws_with_timeout<S, E>(sink: &mut S, msg: WsMessage, timeout: Duration) -> bool
where
    S: Sink<WsMessage, Error = E> + Unpin,
{
    matches!(time::timeout(timeout, sink.send(msg)).await, Ok(Ok(())))
}

async fn close_ws_with_timeout<S, E>(sink: &mut S, timeout: Duration)
where
    S: Sink<WsMessage, Error = E> + Unpin,
{
    let _ = time::timeout(timeout, sink.close()).await;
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
                            close_ws_with_timeout(&mut sink, SIGNAL_CLOSE_TIMEOUT).await;
                            break;
                        };
                        match encode_envelope(&env) {
                            Ok(text) => {
                                if !send_ws_with_timeout(
                                    &mut sink,
                                    WsMessage::Text(text.into()),
                                    SIGNAL_WRITE_TIMEOUT,
                                )
                                .await
                                {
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
                                            if !send_ws_with_timeout(
                                                &mut sink,
                                                WsMessage::Text(t.into()),
                                                SIGNAL_WRITE_TIMEOUT,
                                            )
                                            .await
                                            {
                                                break;
                                            }
                                        }
                                    } else if in_tx.send(env).await.is_err() {
                                        break;
                                    }
                                }
                            }
                            Some(Ok(WsMessage::Ping(data))) => {
                                if !send_ws_with_timeout(
                                    &mut sink,
                                    WsMessage::Pong(data),
                                    SIGNAL_WRITE_TIMEOUT,
                                )
                                .await
                                {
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

#[cfg(not(target_os = "ios"))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ControlledWsExit {
    Disconnected,
    Superseded,
    NetworkChanged,
}

#[cfg(not(target_os = "ios"))]
trait ControlledWsCallbacks {
    fn is_disabled_sync(&self) -> bool;
    fn check_should_close(&self) -> impl std::future::Future<Output = bool> + Send;
    fn check_token_valid(&self) -> impl std::future::Future<Output = bool> + Send;
    fn on_signal(
        &self,
        env: SignalEnvelope,
        out_tx: mpsc::Sender<SignalEnvelope>,
    ) -> impl std::future::Future<Output = ()> + Send;
}

#[cfg(not(target_os = "ios"))]
struct ProdControlledWsCallbacks<'a> {
    connected_token: &'a str,
    responder: Arc<super::punch::ControlledResponder>,
}

#[cfg(not(target_os = "ios"))]
impl ControlledWsCallbacks for ProdControlledWsCallbacks<'_> {
    fn is_disabled_sync(&self) -> bool {
        is_controlled_service_disabled()
    }

    async fn check_should_close(&self) -> bool {
        is_controlled_service_disabled() || !super::is_vibe_p2p_enabled_for_server().await
    }

    async fn check_token_valid(&self) -> bool {
        let latest_token = read_local_access_token_from_disk().await;
        !latest_token.is_empty() && latest_token == self.connected_token
    }

    async fn on_signal(&self, env: SignalEnvelope, out_tx: mpsc::Sender<SignalEnvelope>) {
        self.responder.handle_incoming_signal(env, out_tx).await;
    }
}

#[cfg(not(target_os = "ios"))]
async fn wait_reconnect_backoff(
    backoff: Duration,
    service_notify: &Notify,
    net_rx: &mut watch::Receiver<u64>,
    debounce: Duration,
) -> bool {
    let state_notified = service_notify.notified();
    tokio::pin!(state_notified);
    state_notified.as_mut().enable();
    let net_wait = async {
        if !super::upgrade::wait_network_change_debounced(net_rx, debounce).await {
            std::future::pending::<()>().await;
        }
    };
    tokio::select! {
        _ = time::sleep(backoff) => false,
        _ = &mut state_notified => false,
        _ = net_wait => true,
    }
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

    let mut net_rx = super::upgrade::subscribe_network_changes();
    let _ = net_rx.borrow_and_update();
    let mut attempt: u32 = 0;

    loop {
        if is_controlled_service_disabled() || !super::is_vibe_p2p_enabled_for_server().await {
            attempt = 0;
            let state_notified = SERVICE_STATE_NOTIFY.notified();
            tokio::select! {
                _ = state_notified => {}
                _ = time::sleep(SIGNAL_IDLE_RECHECK) => {}
            }
            let _ = net_rx.borrow_and_update();
            continue;
        }

        let Some(ws_url) = super::resolve_signal_ws_url() else {
            attempt = 0;
            time::sleep(SIGNAL_IDLE_RECHECK).await;
            let _ = net_rx.borrow_and_update();
            continue;
        };

        let my_id = Config::get_id();
        let access_token = read_local_access_token_from_disk().await;
        if my_id.is_empty() || access_token.is_empty() {
            attempt = 0;
            time::sleep(SIGNAL_IDLE_RECHECK).await;
            let _ = net_rx.borrow_and_update();
            continue;
        }

        // Clear any wake/network events observed prior to starting this fresh dial so only
        // transitions occurring during or after connect trigger a reconnect.
        let _ = net_rx.borrow_and_update();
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
                match drive_controlled_ws(
                    ws,
                    &my_id,
                    &access_token,
                    responder.clone(),
                    &mut net_rx,
                )
                .await
                {
                    ControlledWsExit::Superseded => {
                        // Local UI process briefly claimed this device_id for an outgoing Stage 1
                        // handshake; yield long enough for Stage 1 to finish before reconnecting.
                        log::debug!(
                            "vibe_p2p controlled signal superseded (4409); yielding {}s",
                            SIGNAL_SUPERSEDED_YIELD.as_secs()
                        );
                        time::sleep(SIGNAL_SUPERSEDED_YIELD).await;
                    }
                    ControlledWsExit::NetworkChanged => {
                        log::info!(
                            "vibe_p2p controlled signal reconnecting immediately after wake/network change"
                        );
                        attempt = 0;
                    }
                    ControlledWsExit::Disconnected => {}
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
                if wait_reconnect_backoff(
                    Duration::from_millis(backoff),
                    &SERVICE_STATE_NOTIFY,
                    &mut net_rx,
                    super::upgrade::WAKE_RECONNECT_DEBOUNCE,
                )
                .await
                {
                    log::info!(
                        "vibe_p2p controlled signal resetting backoff after wake/network change"
                    );
                    attempt = 0;
                }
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
    net_rx: &mut watch::Receiver<u64>,
) -> ControlledWsExit {
    let (sink, stream) = ws.split();
    let (out_tx, out_rx) = mpsc::channel::<SignalEnvelope>(SIGNAL_OUTBOUND_QUEUE);
    let callbacks = ProdControlledWsCallbacks {
        connected_token,
        responder,
    };
    drive_ws_io_loop(
        sink,
        stream,
        my_id,
        out_tx,
        out_rx,
        net_rx,
        SIGNAL_PING_INTERVAL,
        SIGNAL_WRITE_TIMEOUT,
        SIGNAL_READ_TIMEOUT,
        super::upgrade::WAKE_RECONNECT_DEBOUNCE,
        &callbacks,
    )
    .await
}

#[cfg(not(target_os = "ios"))]
#[allow(clippy::too_many_arguments)]
async fn drive_ws_io_loop<S, SE, R, RE, C>(
    mut sink: S,
    mut stream: R,
    my_id: &str,
    out_tx: mpsc::Sender<SignalEnvelope>,
    mut out_rx: mpsc::Receiver<SignalEnvelope>,
    net_rx: &mut watch::Receiver<u64>,
    ping_interval_dur: Duration,
    write_timeout: Duration,
    read_timeout: Duration,
    wake_debounce: Duration,
    callbacks: &C,
) -> ControlledWsExit
where
    S: Sink<WsMessage, Error = SE> + Unpin,
    R: Stream<Item = Result<WsMessage, RE>> + Unpin,
    C: ControlledWsCallbacks + Sync,
{
    let mut ping_interval = time::interval(ping_interval_dur);
    ping_interval.set_missed_tick_behavior(time::MissedTickBehavior::Delay);
    ping_interval.tick().await; // consume immediate first tick

    let read_sleep = time::sleep_until(time::Instant::now() + read_timeout);
    tokio::pin!(read_sleep);

    // Pin outside the select loop so inbound frames arriving during the debounce window
    // never cancel the watch future after `changed()` has already marked the update seen.
    let net_change = super::upgrade::wait_network_change_debounced(net_rx, wake_debounce);
    tokio::pin!(net_change);
    let mut net_closed = false;

    loop {
        let state_notified = SERVICE_STATE_NOTIFY.notified();
        tokio::pin!(state_notified);
        state_notified.as_mut().enable();
        if callbacks.is_disabled_sync() {
            close_ws_with_timeout(&mut sink, SIGNAL_CLOSE_TIMEOUT).await;
            return ControlledWsExit::Disconnected;
        }
        tokio::select! {
            _ = &mut state_notified => {
                if callbacks.check_should_close().await {
                    log::info!("vibe_p2p controlled signal closing immediately on service state change");
                    close_ws_with_timeout(&mut sink, SIGNAL_CLOSE_TIMEOUT).await;
                    return ControlledWsExit::Disconnected;
                }
            }
            changed = &mut net_change, if !net_closed => {
                if changed {
                    log::info!("vibe_p2p controlled signal closing stale WSS on wake/network change");
                    close_ws_with_timeout(&mut sink, SIGNAL_NETWORK_CHANGE_CLOSE_TIMEOUT).await;
                    return ControlledWsExit::NetworkChanged;
                }
                net_closed = true;
            }
            _ = &mut read_sleep => {
                log::info!(
                    "vibe_p2p controlled signal WSS read timeout ({}s without inbound frames); reconnecting",
                    read_timeout.as_secs()
                );
                close_ws_with_timeout(&mut sink, SIGNAL_CLOSE_TIMEOUT).await;
                return ControlledWsExit::Disconnected;
            }
            _ = ping_interval.tick() => {
                // Re-check logout / stop-service / feature disable so we drop WSS promptly.
                if callbacks.check_should_close().await {
                    close_ws_with_timeout(&mut sink, SIGNAL_CLOSE_TIMEOUT).await;
                    return ControlledWsExit::Disconnected;
                }
                if !callbacks.check_token_valid().await {
                    log::info!("vibe_p2p controlled signal closing due to token change/logout");
                    close_ws_with_timeout(&mut sink, SIGNAL_CLOSE_TIMEOUT).await;
                    return ControlledWsExit::Disconnected;
                }
                let ping_trace = format!("cli-{}", Uuid::new_v4().simple());
                let ping = SignalEnvelope::new("ping", ping_trace, my_id, "server", serde_json::json!({}));
                if let Ok(text) = encode_envelope(&ping) {
                    if !send_ws_with_timeout(&mut sink, WsMessage::Text(text.into()), write_timeout).await {
                        log::debug!("vibe_p2p controlled signal WSS ping write failed/timed out");
                        return ControlledWsExit::Disconnected;
                    }
                }
            }
            maybe_out = out_rx.recv() => {
                let Some(env) = maybe_out else {
                    return ControlledWsExit::Disconnected;
                };
                match encode_envelope(&env) {
                    Ok(text) => {
                        if !send_ws_with_timeout(&mut sink, WsMessage::Text(text.into()), write_timeout).await {
                            log::debug!("vibe_p2p controlled signal WSS outbound write failed/timed out");
                            return ControlledWsExit::Disconnected;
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
                        read_sleep.as_mut().reset(time::Instant::now() + read_timeout);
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
                                if callbacks.is_disabled_sync() {
                                    log::info!("vibe_p2p controlled signal closing on incoming {} while service disabled", env.msg_type);
                                    close_ws_with_timeout(&mut sink, SIGNAL_CLOSE_TIMEOUT).await;
                                    return ControlledWsExit::Disconnected;
                                }
                                callbacks.on_signal(env, out_tx.clone()).await;
                            }
                            other => {
                                log::trace!("vibe_p2p controlled signal ignoring type={other}");
                            }
                        }
                    }
                    Some(Ok(WsMessage::Ping(data))) => {
                        read_sleep.as_mut().reset(time::Instant::now() + read_timeout);
                        if !send_ws_with_timeout(&mut sink, WsMessage::Pong(data), write_timeout).await {
                            log::debug!("vibe_p2p controlled signal WSS pong write failed/timed out");
                            return ControlledWsExit::Disconnected;
                        }
                    }
                    Some(Ok(WsMessage::Pong(_))) | Some(Ok(WsMessage::Binary(_))) => {
                        read_sleep.as_mut().reset(time::Instant::now() + read_timeout);
                    }
                    Some(Ok(WsMessage::Close(frame))) => {
                        let superseded = frame
                            .as_ref()
                            .is_some_and(|f| u16::from(f.code) == WS_CLOSE_SUPERSEDED);
                        log::debug!(
                            "vibe_p2p controlled signal WSS closed (superseded={superseded})"
                        );
                        return if superseded {
                            ControlledWsExit::Superseded
                        } else {
                            ControlledWsExit::Disconnected
                        };
                    }
                    Some(Err(_)) | None => {
                        log::debug!("vibe_p2p controlled signal WSS disconnected");
                        return ControlledWsExit::Disconnected;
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
        let mut watch_rx = subscribe_service_state_changes();
        let _ = watch_rx.borrow_and_update();
        let notified = SERVICE_STATE_NOTIFY.notified();
        tokio::pin!(notified);
        // Arm the waiter before firing notify_service_state_changed().
        notified.as_mut().enable();
        notify_service_state_changed();
        let res = time::timeout(Duration::from_millis(100), notified).await;
        assert!(res.is_ok(), "service state notification must wake waiters immediately");
        let watch_res = time::timeout(Duration::from_millis(100), watch_rx.changed()).await;
        assert!(
            watch_res.is_ok() && watch_res.unwrap().is_ok(),
            "service state watch subscriber must wake reliably"
        );
    }

    #[test]
    fn nat_profile_payload_tailscale_fields_backward_compatible() {
        // Legacy peer JSON without tailscale_ips / tailscale_port deserializes cleanly.
        let legacy_json = r#"{
            "udp_nat": "eim",
            "ipv6_ready": false,
            "lan_candidates": ["192.168.1.20:51234"],
            "capabilities": ["hot_swap_v1"]
        }"#;
        let parsed: NatProfilePayload = serde_json::from_str(legacy_json).unwrap();
        assert!(parsed.tailscale_ips.is_empty());
        assert_eq!(parsed.tailscale_port, None);
        assert!(!parsed.ipv6_udp_reachable);

        // Empty tailscale fields are omitted during serialization.
        let serialized_empty = serde_json::to_string(&parsed).unwrap();
        assert!(!serialized_empty.contains("tailscale_ips"));
        assert!(!serialized_empty.contains("tailscale_port"));

        // Populated tailscale + ipv6_udp_reachable fields round-trip cleanly.
        let with_ts = NatProfilePayload {
            udp_nat: "edm_rand".to_owned(),
            ipv6_ready: true,
            ipv6_udp_reachable: true,
            tailscale_ips: vec!["100.64.0.20".to_owned()],
            tailscale_port: Some(21120),
            ..Default::default()
        };
        let serialized_ts = serde_json::to_string(&with_ts).unwrap();
        assert!(serialized_ts.contains("tailscale_ips"));
        assert!(serialized_ts.contains("tailscale_port"));
        let roundtrip: NatProfilePayload = serde_json::from_str(&serialized_ts).unwrap();
        assert_eq!(roundtrip, with_ts);
    }

    #[cfg(not(target_os = "ios"))]
    mod io_loop_tests {
        use super::*;
        use std::{
            pin::Pin,
            sync::{
                atomic::{AtomicBool, Ordering},
                Mutex as StdMutex,
            },
            task::{Context, Poll},
        };

        struct DummyCallbacks;

        impl ControlledWsCallbacks for DummyCallbacks {
            fn is_disabled_sync(&self) -> bool {
                false
            }
            async fn check_should_close(&self) -> bool {
                false
            }
            async fn check_token_valid(&self) -> bool {
                true
            }
            async fn on_signal(&self, _env: SignalEnvelope, _out_tx: mpsc::Sender<SignalEnvelope>) {}
        }

        struct StallingSink;

        impl Sink<WsMessage> for StallingSink {
            type Error = std::io::Error;
            fn poll_ready(
                self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
            ) -> Poll<Result<(), Self::Error>> {
                Poll::Pending
            }
            fn start_send(self: Pin<&mut Self>, _item: WsMessage) -> Result<(), Self::Error> {
                Ok(())
            }
            fn poll_flush(
                self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
            ) -> Poll<Result<(), Self::Error>> {
                Poll::Pending
            }
            fn poll_close(
                self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
            ) -> Poll<Result<(), Self::Error>> {
                Poll::Pending
            }
        }

        struct RecordingSink {
            sent: Arc<StdMutex<Vec<WsMessage>>>,
            closed: Arc<AtomicBool>,
        }

        impl RecordingSink {
            fn new() -> (Self, Arc<StdMutex<Vec<WsMessage>>>, Arc<AtomicBool>) {
                let sent = Arc::new(StdMutex::new(Vec::new()));
                let closed = Arc::new(AtomicBool::new(false));
                (
                    Self {
                        sent: sent.clone(),
                        closed: closed.clone(),
                    },
                    sent,
                    closed,
                )
            }
        }

        impl Sink<WsMessage> for RecordingSink {
            type Error = std::io::Error;
            fn poll_ready(
                self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
            ) -> Poll<Result<(), Self::Error>> {
                Poll::Ready(Ok(()))
            }
            fn start_send(self: Pin<&mut Self>, item: WsMessage) -> Result<(), Self::Error> {
                self.sent.lock().unwrap().push(item);
                Ok(())
            }
            fn poll_flush(
                self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
            ) -> Poll<Result<(), Self::Error>> {
                Poll::Ready(Ok(()))
            }
            fn poll_close(
                self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
            ) -> Poll<Result<(), Self::Error>> {
                self.closed.store(true, Ordering::SeqCst);
                Poll::Ready(Ok(()))
            }
        }

        struct ChannelStream(mpsc::UnboundedReceiver<Result<WsMessage, std::io::Error>>);

        impl Stream for ChannelStream {
            type Item = Result<WsMessage, std::io::Error>;
            fn poll_next(
                mut self: Pin<&mut Self>,
                cx: &mut Context<'_>,
            ) -> Poll<Option<Self::Item>> {
                self.0.poll_recv(cx)
            }
        }

        #[tokio::test]
        async fn write_timeout_triggers_immediate_disconnect_when_sink_stalls() {
            let (_in_tx, in_rx) = mpsc::unbounded_channel();
            let (out_tx, out_rx) = mpsc::channel(8);
            let (_net_tx, mut net_rx) = watch::channel(0u64);
            let env = SignalEnvelope::new("pong", "t-1", "111", "222", serde_json::json!({}));
            out_tx.send(env).await.unwrap();

            let started = time::Instant::now();
            let exit = drive_ws_io_loop(
                StallingSink,
                ChannelStream(in_rx),
                "111",
                out_tx,
                out_rx,
                &mut net_rx,
                Duration::from_secs(30),
                Duration::from_millis(60),
                Duration::from_secs(30),
                Duration::from_millis(40),
                &DummyCallbacks,
            )
            .await;

            assert_eq!(exit, ControlledWsExit::Disconnected);
            assert!(
                started.elapsed() < Duration::from_millis(500),
                "stalled write should disconnect promptly at write_timeout, took {:?}",
                started.elapsed()
            );
        }

        #[tokio::test]
        async fn read_timeout_disconnects_silent_stream_even_with_outbound_pings_and_messages() {
            let (_in_tx, in_rx) = mpsc::unbounded_channel();
            let (out_tx, out_rx) = mpsc::channel(16);
            let (_net_tx, mut net_rx) = watch::channel(0u64);
            let (sink, sent, closed) = RecordingSink::new();

            let out_tx_spam = out_tx.clone();
            let spammer = tokio::spawn(async move {
                for i in 0..10 {
                    let env = SignalEnvelope::new(
                        "pong",
                        format!("t-{i}"),
                        "111",
                        "222",
                        serde_json::json!({}),
                    );
                    if out_tx_spam.send(env).await.is_err() {
                        break;
                    }
                    time::sleep(Duration::from_millis(20)).await;
                }
            });

            let started = time::Instant::now();
            let exit = drive_ws_io_loop(
                sink,
                ChannelStream(in_rx),
                "111",
                out_tx,
                out_rx,
                &mut net_rx,
                Duration::from_millis(30),
                Duration::from_millis(100),
                Duration::from_millis(130),
                Duration::from_millis(40),
                &DummyCallbacks,
            )
            .await;
            spammer.abort();

            assert_eq!(exit, ControlledWsExit::Disconnected);
            assert!(closed.load(Ordering::SeqCst), "read timeout must close sink");
            assert!(
                !sent.lock().unwrap().is_empty(),
                "outbound pings/messages should have been sent without masking read timeout"
            );
            assert!(
                started.elapsed() >= Duration::from_millis(110)
                    && started.elapsed() < Duration::from_millis(600),
                "expected read timeout disconnect around 130ms, took {:?}",
                started.elapsed()
            );
        }

        #[tokio::test]
        async fn incoming_pong_and_text_reset_read_deadline_and_keep_connection_alive() {
            let (in_tx, in_rx) = mpsc::unbounded_channel();
            let (out_tx, out_rx) = mpsc::channel(8);
            let (_net_tx, mut net_rx) = watch::channel(0u64);
            let (sink, _sent, _closed) = RecordingSink::new();

            let feeder = tokio::spawn(async move {
                // Keep sending alternating Pong & Text every 45ms for ~270ms (> 2x 120ms read_timeout).
                for i in 0..6 {
                    time::sleep(Duration::from_millis(45)).await;
                    let msg = if i % 2 == 0 {
                        WsMessage::Pong(vec![1, 2, 3].into())
                    } else {
                        let pong = SignalEnvelope::new(
                            "pong",
                            format!("p-{i}"),
                            "server",
                            "111",
                            serde_json::json!({}),
                        );
                        WsMessage::Text(encode_envelope(&pong).unwrap().into())
                    };
                    if in_tx.send(Ok(msg)).is_err() {
                        return;
                    }
                }
                time::sleep(Duration::from_millis(45)).await;
                let _ = in_tx.send(Ok(WsMessage::Close(None)));
            });

            let started = time::Instant::now();
            let exit = drive_ws_io_loop(
                sink,
                ChannelStream(in_rx),
                "111",
                out_tx,
                out_rx,
                &mut net_rx,
                Duration::from_secs(30),
                Duration::from_millis(100),
                Duration::from_millis(120),
                Duration::from_millis(40),
                &DummyCallbacks,
            )
            .await;
            feeder.await.unwrap();

            assert_eq!(exit, ControlledWsExit::Disconnected);
            assert!(
                started.elapsed() >= Duration::from_millis(260),
                "connection must remain alive across >2x read_timeout when Pong/Text arrive, elapsed={:?}",
                started.elapsed()
            );
        }

        #[tokio::test]
        async fn wake_burst_coalesces_and_interrupts_active_loop_and_backoff_sleep() {
            // 1. Active WSS loop: burst of wake/network notifications (even interleaved with an
            //    inbound Pong mid-debounce) must coalesce and return ControlledWsExit::NetworkChanged.
            let (in_tx, in_rx) = mpsc::unbounded_channel();
            let (out_tx, out_rx) = mpsc::channel(8);
            let (net_tx, mut net_rx) = watch::channel(0u64);
            let (sink, _sent, closed) = RecordingSink::new();

            let burst = tokio::spawn(async move {
                time::sleep(Duration::from_millis(15)).await;
                for i in 1..=6u64 {
                    net_tx.send(i).unwrap();
                    if i == 3 {
                        // Inbound frame mid-debounce must NOT cancel the pending debounce future.
                        let _ = in_tx.send(Ok(WsMessage::Pong(vec![].into())));
                    }
                    time::sleep(Duration::from_millis(5)).await;
                }
                (net_tx, in_tx)
            });

            let started = time::Instant::now();
            let exit = drive_ws_io_loop(
                sink,
                ChannelStream(in_rx),
                "111",
                out_tx,
                out_rx,
                &mut net_rx,
                Duration::from_secs(30),
                Duration::from_millis(100),
                Duration::from_secs(30),
                Duration::from_millis(60),
                &DummyCallbacks,
            )
            .await;
            let (net_tx, _in_tx) = burst.await.unwrap();

            assert_eq!(exit, ControlledWsExit::NetworkChanged);
            assert!(closed.load(Ordering::SeqCst));
            assert!(
                !net_rx.has_changed().unwrap(),
                "burst must be fully coalesced after NetworkChanged exit"
            );
            assert!(
                started.elapsed() < Duration::from_millis(500),
                "active loop must exit promptly on wake/network change, took {:?}",
                started.elapsed()
            );

            // 2. Backoff sleep: wake/network burst interrupts a 30s backoff sleep immediately.
            let backoff_started = time::Instant::now();
            let backoff_burst = tokio::spawn(async move {
                time::sleep(Duration::from_millis(15)).await;
                for i in 10..=14u64 {
                    net_tx.send(i).unwrap();
                    time::sleep(Duration::from_millis(4)).await;
                }
                net_tx
            });
            let local_notify = Notify::new();
            let woke_by_net = wait_reconnect_backoff(
                Duration::from_secs(30),
                &local_notify,
                &mut net_rx,
                Duration::from_millis(50),
            )
            .await;
            let _net_tx = backoff_burst.await.unwrap();

            assert!(woke_by_net, "wake/network burst must interrupt backoff sleep");
            assert!(!net_rx.has_changed().unwrap());
            assert!(
                backoff_started.elapsed() < Duration::from_millis(500),
                "backoff sleep was not interrupted promptly: {:?}",
                backoff_started.elapsed()
            );
        }
    }
}
