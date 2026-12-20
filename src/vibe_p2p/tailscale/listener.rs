use base::config::keys;
use hbb_common::{
    anyhow::bail,
    config::{Config, LocalConfig},
    log,
    rand::{self, RngCore},
    sodiumoxide::crypto::sign,
    tokio::{
        self,
        net::UdpSocket,
        sync::{watch, OwnedSemaphorePermit, Semaphore},
        time,
    },
    ResultType, Stream,
};
use lazy_static::lazy_static;
use std::{
    collections::{HashMap, HashSet},
    future::Future,
    net::{IpAddr, SocketAddr},
    path::PathBuf,
    pin::Pin,
    sync::{
        atomic::{AtomicU16, Ordering},
        Arc, Mutex as StdMutex, RwLock,
    },
    time::{Duration, Instant, SystemTime},
};

use super::{
    config::{load_config, parse_config_json, VibeTailscaleConfig, VibeTailscalePolicy},
    direct::{
        complete_controlled_vrts1_session, decode_hello, device_id_hash, encode_accept,
        encode_derp_region, local_vrts_caps, negotiate_tailscale_kcp_options, ts_path_to_wire,
        VrtsAccept, VRTS_CAP_MANUAL_TOFU, VRTS_CAP_UPGRADE_MODE, VRTS_HELLO_MIN_LEN,
        VRTS_KIND_DISCOVER_REQ,
    },
    discover::{
        decode_discover_req, encode_discover_rsp, local_os_code, mask_device_id,
        pk_fingerprint_8b, VrtsDiscoverRsp,
    },
    probe::{
        classify_peer_info, collect_local_tailscale_utun_ips, global_tailscale_cache,
        has_tailscale_installation_markers, is_tailscale_ip, lookup_peer_by_ip, mask_tailscale_ip,
        TailscalePeerPath, TailscaleStatusSnapshot,
    },
};
use crate::{
    kcp_stream::KcpStream,
    server::{ConnectionMeta, ServerPtr},
    vibe_p2p::{punch::ct_eq, signaling, upgrade},
};

pub const MAX_REQ_PER_SEC_PER_IP: u32 = 10;
pub const MAX_TRACKED_RATE_LIMIT_IPS: usize = 1024;
pub const MAX_IN_FLIGHT_HANDSHAKES: usize = 16;

const LISTENER_RECHECK_INTERVAL: Duration = Duration::from_secs(5);
const LISTENER_TASK_SHUTDOWN_TIMEOUT: Duration = Duration::from_millis(150);
const VRTS_GO_TIMEOUT: Duration = Duration::from_secs(3);
const VRTS_KCP_ACCEPT_TIMEOUT: Duration = Duration::from_secs(5);

static ACTIVE_LISTENING_PORT: AtomicU16 = AtomicU16::new(0);

lazy_static! {
    static ref LISTENER_STATE_WATCH: (watch::Sender<u64>, watch::Receiver<u64>) =
        watch::channel(0u64);
    static ref LATEST_SERVER_TS_CONFIG: RwLock<Option<VibeTailscaleConfig>> = RwLock::new(None);
}

pub fn active_listening_port() -> Option<u16> {
    let port = ACTIVE_LISTENING_PORT.load(Ordering::Acquire);
    (port >= 1024).then_some(port)
}

/// Returns the most recent `VibeTailscaleConfig` observed from disk by the controlled `--server`
/// listener loop (`None` in UI-only processes where `run_controlled_tailscale_listener` does not
/// run). Enables `punch.rs` to read up-to-date server policy/port with zero disk I/O.
pub fn latest_server_config() -> Option<VibeTailscaleConfig> {
    LATEST_SERVER_TS_CONFIG
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

fn store_latest_server_config(cfg: &VibeTailscaleConfig) {
    *LATEST_SERVER_TS_CONFIG
        .write()
        .unwrap_or_else(|e| e.into_inner()) = Some(cfg.clone());
}

pub fn notify_listener_state_changed() {
    LISTENER_STATE_WATCH
        .0
        .send_modify(|seq| *seq = seq.wrapping_add(1));
}

fn subscribe_listener_state_changes() -> watch::Receiver<u64> {
    LISTENER_STATE_WATCH.0.subscribe()
}

/// Strictly enforces minimum network exposure for production listening sockets:
/// ONLY verified Tailscale `utun` IPs (`100.64.0.0/10` or `fd7a:115c:a1e0::/48`) are permitted.
/// Unspecified (`0.0.0.0`, `[::]`), loopback, and physical LAN/WAN IPs are ALWAYS rejected.
pub fn validate_listener_bind_ip(ip: IpAddr) -> bool {
    is_tailscale_ip(ip) && !ip.is_unspecified() && !ip.is_loopback()
}

async fn bind_production_listener_socket(ip: IpAddr, port: u16) -> ResultType<UdpSocket> {
    if !validate_listener_bind_ip(ip) {
        bail!("refusing to bind VRTS1 listener on non-Tailscale IP");
    }
    if port < 1024 {
        bail!("refusing to bind VRTS1 listener on privileged port {port}");
    }
    Ok(UdpSocket::bind(SocketAddr::new(ip, port)).await?)
}

async fn bind_production_session_socket(local_ip: IpAddr) -> ResultType<UdpSocket> {
    if !validate_listener_bind_ip(local_ip) {
        bail!("refusing to bind VRTS1 session socket on non-Tailscale IP");
    }
    Ok(UdpSocket::bind(SocketAddr::new(local_ip, 0)).await?)
}

#[derive(Debug)]
pub struct PerIpRateLimiter {
    max_per_sec: u32,
    max_entries: usize,
    windows: HashMap<IpAddr, (Instant, u32)>,
}

impl PerIpRateLimiter {
    pub fn new(max_per_sec: u32, max_entries: usize) -> Self {
        Self {
            max_per_sec: max_per_sec.max(1),
            max_entries: max_entries.max(1),
            windows: HashMap::new(),
        }
    }

    pub fn allow(&mut self, ip: IpAddr, now: Instant) -> bool {
        if let Some((start, count)) = self.windows.get_mut(&ip) {
            if now.saturating_duration_since(*start) >= Duration::from_secs(1) {
                *start = now;
                *count = 1;
                return true;
            }
            if *count < self.max_per_sec {
                *count += 1;
                return true;
            }
            return false;
        }

        if self.windows.len() >= self.max_entries {
            self.windows
                .retain(|_, (start, _)| now.saturating_duration_since(*start) < Duration::from_secs(2));
        }
        if self.windows.len() >= self.max_entries {
            if let Some(oldest_ip) = self
                .windows
                .iter()
                .min_by_key(|(_, (start, _))| *start)
                .map(|(k, _)| *k)
            {
                self.windows.remove(&oldest_ip);
            }
        }
        self.windows.insert(ip, (now, 1));
        true
    }
}

fn observe_ts_path_from_snapshot(
    snapshot: Option<&TailscaleStatusSnapshot>,
    from_ip: IpAddr,
) -> (u8, [u8; 4]) {
    let Some(snap) = snapshot else {
        return (0, [0u8; 4]);
    };
    let Some(peer) = lookup_peer_by_ip(snap, from_ip) else {
        return (0, [0u8; 4]);
    };
    let path = classify_peer_info(peer);
    let derp_code = if path == TailscalePeerPath::Derp {
        encode_derp_region(&peer.relay)
    } else {
        [0u8; 4]
    };
    (ts_path_to_wire(path), derp_code)
}

fn spawn_background_status_refresh_if_stale() {
    if global_tailscale_cache().cached().is_none() {
        tokio::spawn(async {
            let _ = global_tailscale_cache().get_or_probe().await;
        });
    }
}

fn lookup_observed_ts_path(from_ip: IpAddr) -> (u8, [u8; 4]) {
    if is_tailscale_ip(from_ip) {
        spawn_background_status_refresh_if_stale();
    }
    let snap = global_tailscale_cache().snapshot_stale_ok();
    observe_ts_path_from_snapshot(snap.as_ref(), from_ip)
}

type SessionHandlerFn = Arc<
    dyn Fn(Stream, KcpStream, SocketAddr) -> Pin<Box<dyn Future<Output = ()> + Send>>
        + Send
        + Sync,
>;

type SocketBinderFn = Arc<
    dyn Fn(SocketAddr) -> Pin<Box<dyn Future<Output = ResultType<UdpSocket>> + Send>>
        + Send
        + Sync,
>;

#[derive(Clone)]
struct ListenerDispatchConfig {
    local_peer_id: String,
    local_device_name: String,
    host_sign_pk: [u8; 32],
    enable_tailnet_discovery: bool,
    rate_limiter: Arc<StdMutex<PerIpRateLimiter>>,
    in_flight: Arc<Semaphore>,
    bind_session_socket: SocketBinderFn,
    session_handler: SessionHandlerFn,
    upgrade_handler: SessionHandlerFn,
}

struct BoundListenerHandle {
    addr: SocketAddr,
    stop_tx: watch::Sender<bool>,
    join: tokio::task::JoinHandle<()>,
}

async fn stop_listener_handle(handle: BoundListenerHandle) {
    let _ = handle.stop_tx.send(true);
    let mut join = handle.join;
    if time::timeout(LISTENER_TASK_SHUTDOWN_TIMEOUT, &mut join)
        .await
        .is_err()
    {
        join.abort();
        let _ = join.await;
    }
}

fn spawn_bound_listener_loop(
    socket: UdpSocket,
    bound_addr: SocketAddr,
    cfg: ListenerDispatchConfig,
) -> BoundListenerHandle {
    let (stop_tx, mut stop_rx) = watch::channel(false);
    let local_id_hash = device_id_hash(&cfg.local_peer_id);

    let join = tokio::spawn(async move {
        let mut buf = [0u8; 640];
        loop {
            tokio::select! {
                changed = stop_rx.changed() => {
                    if changed.is_err() || *stop_rx.borrow() {
                        break;
                    }
                }
                res = socket.recv_from(&mut buf) => {
                    let (n, from) = match res {
                        Ok(pair) => pair,
                        Err(err) => {
                            log::trace!("VRTS1 listener recv_from error: {err}");
                            if *stop_rx.borrow() {
                                break;
                            }
                            continue;
                        }
                    };

                    // Anti-amplification gate: reject short datagrams before any work.
                    if n < VRTS_HELLO_MIN_LEN {
                        continue;
                    }

                    // Per-source-IP rate limit (<= 10 req/s, bounded IP map).
                    let allowed = {
                        let mut rl = cfg
                            .rate_limiter
                            .lock()
                            .unwrap_or_else(|e| e.into_inner());
                        rl.allow(from.ip(), Instant::now())
                    };
                    if !allowed {
                        log::trace!(
                            "VRTS1 rate-limited packet from {}",
                            mask_tailscale_ip(from.ip())
                        );
                        continue;
                    }

                    // Controlled same-Tailnet discovery (`spec.md §4.3(4)`): stateless single-packet
                    // response strictly smaller than the 256B request, zero sensitive metadata.
                    if buf[5] == VRTS_KIND_DISCOVER_REQ {
                        if cfg.enable_tailnet_discovery {
                            if let Some(req) = decode_discover_req(&buf[..n]) {
                                let rsp = encode_discover_rsp(&VrtsDiscoverRsp {
                                    echo_nonce: req.nonce,
                                    device_id_hash: local_id_hash,
                                    pk_fingerprint_8b: pk_fingerprint_8b(&cfg.host_sign_pk),
                                    accepting_incoming: !signaling::is_controlled_service_disabled(),
                                    os_code: local_os_code(),
                                    device_id_masked: mask_device_id(&cfg.local_peer_id),
                                    device_name: cfg.local_device_name.clone(),
                                    vibe_version: crate::VERSION.to_owned(),
                                });
                                let _ = socket.send_to(&rsp, from).await;
                            }
                        }
                        continue;
                    }

                    let Some(hello) = decode_hello(&buf[..n]) else {
                        continue;
                    };

                    let hash_ok = ct_eq(&hello.target_device_id_hash, &local_id_hash)
                        || (hello.target_device_id_hash == [0u8; 16]
                            && (hello.client_caps & VRTS_CAP_MANUAL_TOFU) != 0);
                    if !hash_ok {
                        log::trace!("VRTS1 dropped HELLO with mismatched target_device_id_hash");
                        continue;
                    }

                    let Ok(permit) = cfg.in_flight.clone().try_acquire_owned() else {
                        log::trace!("VRTS1 in-flight handshake cap reached ({MAX_IN_FLIGHT_HANDSHAKES})");
                        continue;
                    };

                    let dispatch_cfg = cfg.clone();
                    let local_bound_ip = bound_addr.ip();
                    tokio::spawn(async move {
                        handle_accepted_vrts1_hello(
                            dispatch_cfg,
                            permit,
                            local_bound_ip,
                            from,
                            hello.client_nonce,
                            hello.client_caps,
                        )
                        .await;
                    });
                }
            }
        }
        // `socket` drops right here when the loop exits, releasing the UDP FD immediately.
    });

    BoundListenerHandle {
        addr: bound_addr,
        stop_tx,
        join,
    }
}

async fn handle_accepted_vrts1_hello(
    cfg: ListenerDispatchConfig,
    permit: OwnedSemaphorePermit,
    local_bound_ip: IpAddr,
    client_addr: SocketAddr,
    client_nonce: [u8; 16],
    client_caps: u32,
) {
    let session_sock = match (cfg.bind_session_socket)(SocketAddr::new(local_bound_ip, 0)).await {
        Ok(s) => Arc::new(s),
        Err(err) => {
            log::trace!("VRTS1 failed to bind ephemeral session socket: {err}");
            drop(permit);
            return;
        }
    };
    let Ok(session_local) = session_sock.local_addr() else {
        drop(permit);
        return;
    };
    let session_port = session_local.port();
    if session_port < 1024 {
        drop(permit);
        return;
    }

    let mut server_nonce = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut server_nonce);
    let (obs_path, derp_code) = lookup_observed_ts_path(client_addr.ip());
    let server_caps = local_vrts_caps(true, false);
    let accept_bytes = encode_accept(&VrtsAccept {
        echo_client_nonce: client_nonce,
        server_nonce,
        session_port,
        host_observed_ts_path: obs_path,
        derp_region_code: derp_code,
        server_caps,
        host_sign_pk: cfg.host_sign_pk,
    });
    let kcp_opts = negotiate_tailscale_kcp_options(client_caps, server_caps);

    let kcp_res = complete_controlled_vrts1_session(
        session_sock,
        client_addr,
        server_nonce,
        accept_bytes,
        kcp_opts,
        VRTS_GO_TIMEOUT,
        VRTS_KCP_ACCEPT_TIMEOUT,
    )
    .await;

    // Release in-flight handshake permit as soon as VRTS1+KCP accept completes or fails.
    drop(permit);

    match kcp_res {
        Ok((kcp, stream)) => {
            if (client_caps & VRTS_CAP_UPGRADE_MODE) != 0 {
                log::info!(
                    "vibe_p2p controlled accepted Stage 2 hot-swap transport=P2P/TS fec={} fast_input={} video_udp={}",
                    kcp_opts.fec_enabled,
                    kcp_opts.fast_input_enabled,
                    kcp_opts.video_udp_enabled
                );
                (cfg.upgrade_handler)(stream, kcp, client_addr).await;
            } else {
                log::info!(
                    "vibe_p2p controlled accepted transport=P2P/TS fec={} fast_input={} video_udp={}",
                    kcp_opts.fec_enabled,
                    kcp_opts.fast_input_enabled,
                    kcp_opts.video_udp_enabled
                );
                (cfg.session_handler)(stream, kcp, client_addr).await;
            }
        }
        Err(err) => {
            log::trace!("VRTS1 controlled handshake did not complete: {err}");
        }
    }
}

fn local_config_file_path() -> Option<PathBuf> {
    let base = Config::file();
    let stem = base.file_stem()?.to_str()?;
    let ext = base.extension().and_then(|e| e.to_str()).unwrap_or("toml");
    Some(base.with_file_name(format!("{stem}_local.{ext}")))
}

async fn read_local_config_mtime() -> Option<SystemTime> {
    let path = local_config_file_path()?;
    tokio::fs::metadata(path).await.ok()?.modified().ok()
}

/// Decides whether the controlled listener should arm its 5s cross-process config recheck timer:
/// - `false` when service is disabled (`service_rx` wakes us immediately on restart),
/// - `false` when Tailscale is NOT installed and no listener is active (0 idle timers/disk I/O;
///   `SCDynamicStore` `utun[0-9]+` wakes `net_rx` immediately if Tailscale starts later),
/// - `true` when active or Tailscale is installed so cross-process `off -> auto` / port changes
///   recover reliably via lightweight `mtime` stat check.
pub(crate) fn should_arm_recheck_timer(
    has_active: bool,
    service_disabled: bool,
    has_ts_markers: bool,
) -> bool {
    if service_disabled {
        return false;
    }
    has_active || has_ts_markers
}

async fn load_tailscale_config_for_server() -> VibeTailscaleConfig {
    let file_val = tokio::task::spawn_blocking(|| {
        LocalConfig::get_option_from_file(keys::OPTION_VIBE_TAILSCALE_CONFIG_JSON)
    })
    .await
    .unwrap_or_default();
    let cfg = if !file_val.is_empty() {
        parse_config_json(&file_val)
    } else {
        load_config()
    };
    store_latest_server_config(&cfg);
    cfg
}

fn read_local_ed25519_pk() -> Option<[u8; 32]> {
    let (_sk, pk) = Config::get_key_pair();
    if pk.len() != sign::PUBLICKEYBYTES {
        return None;
    }
    let arr: [u8; 32] = pk.try_into().ok()?;
    if arr.iter().all(|&b| b == 0) {
        return None;
    }
    Some(arr)
}

struct DesiredListenerState {
    addrs: Vec<SocketAddr>,
    local_peer_id: String,
    local_device_name: String,
    host_sign_pk: [u8; 32],
    enable_tailnet_discovery: bool,
}

async fn compute_production_desired_state(
    cfg: &VibeTailscaleConfig,
) -> Option<DesiredListenerState> {
    if signaling::is_controlled_service_disabled() {
        return None;
    }
    if cfg.policy_enum() == VibeTailscalePolicy::Off {
        return None;
    }
    let local_peer_id = Config::get_id();
    if local_peer_id.trim().is_empty() {
        return None;
    }
    let host_sign_pk = read_local_ed25519_pk()?;
    let ips = tokio::task::spawn_blocking(collect_local_tailscale_utun_ips)
        .await
        .unwrap_or_default();
    let addrs: Vec<SocketAddr> = ips
        .into_iter()
        .filter(|ip| validate_listener_bind_ip(*ip))
        .filter(|ip| ip.is_ipv4() || cfg.prefer_ipv6_fallback)
        .map(|ip| SocketAddr::new(ip, cfg.listen_port))
        .collect();
    if addrs.is_empty() {
        return None;
    }
    Some(DesiredListenerState {
        addrs,
        local_peer_id,
        local_device_name: crate::hostname(),
        host_sign_pk,
        enable_tailnet_discovery: cfg.enable_tailnet_discovery,
    })
}

async fn reconcile_listeners<F, Fut>(
    active: &mut Vec<BoundListenerHandle>,
    active_key: &mut Option<(String, [u8; 32], bool)>,
    desired: Option<DesiredListenerState>,
    rate_limiter: &Arc<StdMutex<PerIpRateLimiter>>,
    in_flight: &Arc<Semaphore>,
    bind_listener: F,
    bind_session: &SocketBinderFn,
    session_handler: &SessionHandlerFn,
    upgrade_handler: &SessionHandlerFn,
) -> Option<u16>
where
    F: Fn(SocketAddr) -> Fut,
    Fut: Future<Output = ResultType<UdpSocket>>,
{
    let Some(target) = desired else {
        let old = std::mem::take(active);
        for handle in old {
            stop_listener_handle(handle).await;
        }
        *active_key = None;
        return None;
    };

    let identity_changed = active_key.as_ref()
        != Some(&(
            target.local_peer_id.clone(),
            target.host_sign_pk,
            target.enable_tailnet_discovery,
        ));
    if identity_changed {
        let old = std::mem::take(active);
        for handle in old {
            stop_listener_handle(handle).await;
        }
    }

    let desired_set: HashSet<SocketAddr> = target.addrs.iter().copied().collect();
    let mut kept = Vec::with_capacity(active.len());
    let mut to_stop = Vec::new();
    for handle in active.drain(..) {
        if desired_set.contains(&handle.addr) {
            kept.push(handle);
        } else {
            to_stop.push(handle);
        }
    }
    *active = kept;
    for handle in to_stop {
        stop_listener_handle(handle).await;
    }

    let existing_set: HashSet<SocketAddr> = active.iter().map(|h| h.addr).collect();
    let dispatch_cfg = ListenerDispatchConfig {
        local_peer_id: target.local_peer_id.clone(),
        local_device_name: target.local_device_name.clone(),
        host_sign_pk: target.host_sign_pk,
        enable_tailnet_discovery: target.enable_tailnet_discovery,
        rate_limiter: rate_limiter.clone(),
        in_flight: in_flight.clone(),
        bind_session_socket: bind_session.clone(),
        session_handler: session_handler.clone(),
        upgrade_handler: upgrade_handler.clone(),
    };

    for addr in target.addrs {
        if existing_set.contains(&addr) {
            continue;
        }
        match bind_listener(addr).await {
            Ok(sock) => {
                let bound_addr = sock.local_addr().unwrap_or(addr);
                log::info!(
                    "vibe_p2p tailscale VRTS1 listener bound on {}:{}",
                    mask_tailscale_ip(bound_addr.ip()),
                    bound_addr.port()
                );
                active.push(spawn_bound_listener_loop(
                    sock,
                    bound_addr,
                    dispatch_cfg.clone(),
                ));
            }
            Err(err) => {
                log::warn!(
                    "vibe_p2p tailscale VRTS1 failed to bind {}:{}: {}",
                    mask_tailscale_ip(addr.ip()),
                    addr.port(),
                    err
                );
            }
        }
    }

    if active.is_empty() {
        *active_key = None;
        None
    } else {
        *active_key = Some((
            target.local_peer_id,
            target.host_sign_pk,
            target.enable_tailnet_discovery,
        ));
        active.first().map(|h| h.addr.port())
    }
}

/// Long-lived controlled-side `VRTS1` UDP listener spawned independently of `vr/api` and `hbbs`.
/// Strictly binds only verified local Tailscale `utun` IPs and drops all sockets in `< 200 ms`
/// on `stop-service = Y`, `is_outgoing_only()`, proxy mode, or `policy == off`.
pub async fn run_controlled_tailscale_listener(server: ServerPtr) {
    upgrade::ensure_network_change_monitor_started();

    let mut net_rx = upgrade::subscribe_network_changes();
    let mut service_rx = signaling::subscribe_service_state_changes();
    let mut listener_rx = subscribe_listener_state_changes();
    let _ = net_rx.borrow_and_update();
    let _ = service_rx.borrow_and_update();
    let _ = listener_rx.borrow_and_update();

    let rate_limiter = Arc::new(StdMutex::new(PerIpRateLimiter::new(
        MAX_REQ_PER_SEC_PER_IP,
        MAX_TRACKED_RATE_LIMIT_IPS,
    )));
    let in_flight = Arc::new(Semaphore::new(MAX_IN_FLIGHT_HANDSHAKES));

    let bind_session: SocketBinderFn = Arc::new(|addr: SocketAddr| {
        Box::pin(async move { bind_production_session_socket(addr.ip()).await })
    });
    let session_handler: SessionHandlerFn = Arc::new(move |stream, kcp, client_addr| {
        let srv = server.clone();
        Box::pin(async move {
            if let Err(err) = crate::server::create_tcp_connection_with_kcp(
                srv,
                stream,
                Some(kcp),
                client_addr,
                true,
                ConnectionMeta::default(),
            )
            .await
            {
                log::debug!("VRTS1 controlled session ended: {err}");
            }
        })
    });
    let upgrade_handler: SessionHandlerFn = Arc::new(|stream, kcp, _client_addr| {
        Box::pin(async move {
            if let Err(err) = upgrade::handle_controlled_hot_swap(stream, Some(kcp)).await {
                log::debug!("VRTS1 Stage 2 hot-swap did not complete: {err}");
            }
        })
    });

    let mut active: Vec<BoundListenerHandle> = Vec::new();
    let mut active_key: Option<(String, [u8; 32], bool)> = None;
    let mut last_cfg_mtime: Option<SystemTime> = None;
    let mut cached_cfg: Option<VibeTailscaleConfig> = None;
    let mut force_reload_cfg = true;
    let mut ts_markers_seen = has_tailscale_installation_markers();

    'outer: loop {
        let service_disabled = signaling::is_controlled_service_disabled();
        let cfg = if force_reload_cfg || cached_cfg.is_none() {
            last_cfg_mtime = read_local_config_mtime().await;
            let loaded = load_tailscale_config_for_server().await;
            cached_cfg = Some(loaded.clone());
            force_reload_cfg = false;
            loaded
        } else {
            cached_cfg.clone().unwrap_or_default()
        };

        let desired = if service_disabled {
            None
        } else {
            compute_production_desired_state(&cfg).await
        };
        let port = reconcile_listeners(
            &mut active,
            &mut active_key,
            desired,
            &rate_limiter,
            &in_flight,
            |addr| bind_production_listener_socket(addr.ip(), addr.port()),
            &bind_session,
            &session_handler,
            &upgrade_handler,
        )
        .await;
        ACTIVE_LISTENING_PORT.store(port.unwrap_or(0), Ordering::Release);
        if !active.is_empty() {
            ts_markers_seen = true;
            spawn_background_status_refresh_if_stale();
        } else if !ts_markers_seen {
            ts_markers_seen = has_tailscale_installation_markers();
        }

        let arm_recheck =
            should_arm_recheck_timer(!active.is_empty(), service_disabled, ts_markers_seen);

        loop {
            tokio::select! {
                res = service_rx.changed() => {
                    if res.is_err() {
                        break 'outer;
                    }
                    let _ = service_rx.borrow_and_update();
                    force_reload_cfg = true;
                    break;
                }
                res = listener_rx.changed() => {
                    if res.is_err() {
                        break 'outer;
                    }
                    let _ = listener_rx.borrow_and_update();
                    force_reload_cfg = true;
                    break;
                }
                res = net_rx.changed() => {
                    if res.is_err() {
                        break 'outer;
                    }
                    let _ = net_rx.borrow_and_update();
                    // Trigger background refresh of Tailscale status cache on OS network transitions.
                    global_tailscale_cache().mark_stale();
                    if !active.is_empty() {
                        spawn_background_status_refresh_if_stale();
                    }
                    force_reload_cfg = true;
                    break;
                }
                _ = time::sleep(LISTENER_RECHECK_INTERVAL), if arm_recheck => {
                    // Lightweight stat-only check: when `policy == off` and the local config
                    // file mtime is unchanged, skip TOML parsing and interface enumeration.
                    let current_mtime = read_local_config_mtime().await;
                    let mtime_changed = current_mtime != last_cfg_mtime;
                    if mtime_changed {
                        force_reload_cfg = true;
                        break;
                    }
                    if active.is_empty() && cfg.policy_enum() == VibeTailscalePolicy::Off {
                        continue;
                    }
                    if !active.is_empty() {
                        // Already bound and config file untouched; stay quiet until an event
                        // (`net_rx`/`service_rx`/`listener_rx`) or config mtime change arrives.
                        continue;
                    }
                    // Installed & policy != Off, yet not currently bound (e.g. Tailscale just
                    // started or a transient bind error occurred): retry reconcile.
                    break;
                }
            }
        }
    }

    for handle in active {
        stop_listener_handle(handle).await;
    }
    ACTIVE_LISTENING_PORT.store(0, Ordering::Release);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vibe_p2p::tailscale::{
        cache::TailscalePeerCache,
        direct::{
            dial_vrts1_and_secure_for_test, encode_hello, TailscaleAuthMode, TailscaleDirectError,
            TofuPendingRegistry, VrtsHello, VRTS_DEFAULT_CAPS,
        },
    };
    use base::message_proto::{message, Message, TestDelay};
    use hbb_common::protobuf::Message as _;
    use std::net::{Ipv4Addr, Ipv6Addr};
    use std::sync::atomic::AtomicBool;

    async fn bind_loopback_socket_for_test(addr: SocketAddr) -> ResultType<UdpSocket> {
        if !addr.ip().is_loopback() {
            bail!("test binder only permits loopback IPs");
        }
        Ok(UdpSocket::bind(addr).await?)
    }

    #[test]
    fn observe_ts_path_from_snapshot_maps_direct_peer_relay_derp_and_unknown() {
        use crate::vibe_p2p::tailscale::probe::{DetectionTier, TailscalePeerInfo};

        let direct_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 11));
        let peer_relay_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 12));
        let derp_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 13));
        let unknown_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 14));
        let offline_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 15));
        let missing_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 99));

        let snapshot = TailscaleStatusSnapshot {
            installed: true,
            running: true,
            backend_state: "Running".to_owned(),
            detection_tier: DetectionTier::LocalApiStandalone,
            self_id: "self".to_owned(),
            self_dns_name: "host.ts.net.".to_owned(),
            self_ips: vec![IpAddr::V4(Ipv4Addr::new(100, 64, 0, 1))],
            tailnet_name: "example".to_owned(),
            magic_dns_suffix: "ts.net".to_owned(),
            peers: vec![
                TailscalePeerInfo {
                    id: "p1".to_owned(),
                    host_name: "direct-peer".to_owned(),
                    dns_name: String::new(),
                    tailscale_ips: vec![direct_ip],
                    online: true,
                    active: true,
                    cur_addr: "198.51.100.11:41641".to_owned(),
                    peer_relay: String::new(),
                    relay: "hkg".to_owned(),
                    os: "macOS".to_owned(),
                },
                TailscalePeerInfo {
                    id: "p2".to_owned(),
                    host_name: "peer-relay-peer".to_owned(),
                    dns_name: String::new(),
                    tailscale_ips: vec![peer_relay_ip],
                    online: true,
                    active: true,
                    cur_addr: String::new(),
                    peer_relay: "198.51.100.12:41641".to_owned(),
                    relay: "hkg".to_owned(),
                    os: "macOS".to_owned(),
                },
                TailscalePeerInfo {
                    id: "p3".to_owned(),
                    host_name: "derp-peer".to_owned(),
                    dns_name: String::new(),
                    tailscale_ips: vec![derp_ip],
                    online: true,
                    active: false,
                    cur_addr: String::new(),
                    peer_relay: String::new(),
                    relay: "hkg".to_owned(),
                    os: "iOS".to_owned(),
                },
                TailscalePeerInfo {
                    id: "p4".to_owned(),
                    host_name: "unknown-peer".to_owned(),
                    dns_name: String::new(),
                    tailscale_ips: vec![unknown_ip],
                    online: true,
                    active: false,
                    cur_addr: String::new(),
                    peer_relay: String::new(),
                    relay: String::new(),
                    os: "macOS".to_owned(),
                },
                TailscalePeerInfo {
                    id: "p5".to_owned(),
                    host_name: "offline-peer".to_owned(),
                    dns_name: String::new(),
                    tailscale_ips: vec![offline_ip],
                    online: false,
                    active: false,
                    cur_addr: "198.51.100.15:41641".to_owned(),
                    peer_relay: String::new(),
                    relay: "hkg".to_owned(),
                    os: "macOS".to_owned(),
                },
            ],
            probed_at: Instant::now(),
        };

        assert_eq!(observe_ts_path_from_snapshot(None, direct_ip), (0, [0; 4]));
        assert_eq!(
            observe_ts_path_from_snapshot(Some(&snapshot), direct_ip),
            (1, [0; 4])
        );
        assert_eq!(
            observe_ts_path_from_snapshot(Some(&snapshot), peer_relay_ip),
            (2, [0; 4])
        );
        assert_eq!(
            observe_ts_path_from_snapshot(Some(&snapshot), derp_ip),
            (3, *b"hkg\0")
        );
        assert_eq!(
            observe_ts_path_from_snapshot(Some(&snapshot), unknown_ip),
            (0, [0; 4])
        );
        assert_eq!(
            observe_ts_path_from_snapshot(Some(&snapshot), offline_ip),
            (0, [0; 4])
        );
        assert_eq!(
            observe_ts_path_from_snapshot(Some(&snapshot), missing_ip),
            (0, [0; 4])
        );
    }

    #[test]
    fn validate_listener_bind_ip_rejects_non_tailscale_and_wildcards() {
        assert!(!validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::UNSPECIFIED)));
        assert!(!validate_listener_bind_ip(IpAddr::V6(Ipv6Addr::UNSPECIFIED)));
        assert!(!validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::LOCALHOST)));
        assert!(!validate_listener_bind_ip(IpAddr::V6(Ipv6Addr::LOCALHOST)));
        assert!(!validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::new(
            192, 168, 1, 10
        ))));
        assert!(!validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::new(
            10, 0, 0, 5
        ))));
        assert!(!validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::new(
            172, 16, 0, 1
        ))));
        assert!(!validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::new(
            100, 63, 255, 255
        ))));
        assert!(!validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::new(
            100, 128, 0, 1
        ))));

        assert!(validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::new(
            100, 64, 0, 1
        ))));
        assert!(validate_listener_bind_ip(IpAddr::V4(Ipv4Addr::new(
            100, 127, 255, 254
        ))));
        assert!(validate_listener_bind_ip(IpAddr::V6(Ipv6Addr::new(
            0xfd7a, 0x115c, 0xa1e0, 0, 0, 0, 0, 0x10
        ))));
    }

    #[tokio::test]
    async fn production_bind_helpers_refuse_wildcard_and_loopback() {
        assert!(
            bind_production_listener_socket(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 21120)
                .await
                .is_err()
        );
        assert!(
            bind_production_listener_socket(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 21120)
                .await
                .is_err()
        );
        assert!(
            bind_production_listener_socket(IpAddr::V4(Ipv4Addr::LOCALHOST), 21120)
                .await
                .is_err()
        );
        assert!(
            bind_production_session_socket(IpAddr::V4(Ipv4Addr::UNSPECIFIED))
                .await
                .is_err()
        );
    }

    #[test]
    fn per_ip_rate_limiter_blocks_bursts_above_10_and_bounds_table() {
        let mut rl = PerIpRateLimiter::new(MAX_REQ_PER_SEC_PER_IP, 64);
        let t0 = Instant::now();
        let ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 99));

        for _ in 0..MAX_REQ_PER_SEC_PER_IP {
            assert!(rl.allow(ip, t0));
        }
        // 11th request in same 1-second window MUST be rejected.
        assert!(!rl.allow(ip, t0 + Duration::from_millis(200)));
        // After 1 second window resets.
        assert!(rl.allow(ip, t0 + Duration::from_millis(1_050)));

        // Verify map stays bounded at max_entries (64).
        for i in 0..200u16 {
            let synth = IpAddr::V4(Ipv4Addr::new(100, 64, (i / 250) as u8, (i % 250) as u8));
            let _ = rl.allow(synth, t0 + Duration::from_millis(1_100));
        }
        assert!(rl.windows.len() <= 64);
    }

    #[tokio::test]
    async fn listener_rejects_wrong_device_id_hash_and_enforces_in_flight_cap() {
        let (host_pk, host_sk) = sign::gen_keypair();
        let host_id = "900888001";
        let sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = sock.local_addr().unwrap();

        let rate_limiter = Arc::new(StdMutex::new(PerIpRateLimiter::new(100, 64)));
        let in_flight = Arc::new(Semaphore::new(MAX_IN_FLIGHT_HANDSHAKES));
        let bind_session: SocketBinderFn = Arc::new(|addr| {
            Box::pin(async move { bind_loopback_socket_for_test(addr).await })
        });
        let session_handler: SessionHandlerFn = Arc::new(|_stream, _kcp, _addr| {
            Box::pin(async {})
        });
        let upgrade_handler = session_handler.clone();
        let handle = spawn_bound_listener_loop(
            sock,
            listen_addr,
            ListenerDispatchConfig {
                local_peer_id: host_id.to_owned(),
                local_device_name: "Test-Mac".to_owned(),
                host_sign_pk: host_pk.0,
                enable_tailnet_discovery: true,
                rate_limiter,
                in_flight: in_flight.clone(),
                bind_session_socket: bind_session,
                session_handler,
                upgrade_handler,
            },
        );

        // 1. Wrong device_id_hash MUST be silently dropped (no VRTS1_ACCEPT).
        let probe_sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let wrong_hello = encode_hello(&VrtsHello {
            client_nonce: [0x11; 16],
            target_device_id_hash: device_id_hash("999999999"),
            client_caps: VRTS_DEFAULT_CAPS,
        });
        probe_sock.send_to(&wrong_hello, listen_addr).await.unwrap();
        let mut buf = [0u8; 256];
        assert!(
            time::timeout(Duration::from_millis(120), probe_sock.recv_from(&mut buf))
                .await
                .is_err(),
            "wrong device_id_hash must receive zero response"
        );

        // 2. Short (<128 B) packet MUST be silently dropped.
        probe_sock
            .send_to(&wrong_hello[..64], listen_addr)
            .await
            .unwrap();
        assert!(
            time::timeout(Duration::from_millis(100), probe_sock.recv_from(&mut buf))
                .await
                .is_err()
        );

        // 3. Exhausting all 16 in-flight permits blocks new handshakes cleanly.
        let mut held_permits = Vec::new();
        for _ in 0..MAX_IN_FLIGHT_HANDSHAKES {
            held_permits.push(in_flight.clone().try_acquire_owned().unwrap());
        }
        assert!(in_flight.clone().try_acquire_owned().is_err());

        let valid_hello = encode_hello(&VrtsHello {
            client_nonce: [0x22; 16],
            target_device_id_hash: device_id_hash(host_id),
            client_caps: VRTS_DEFAULT_CAPS,
        });
        probe_sock.send_to(&valid_hello, listen_addr).await.unwrap();
        assert!(
            time::timeout(Duration::from_millis(120), probe_sock.recv_from(&mut buf))
                .await
                .is_err(),
            "saturated in-flight semaphore must drop extra HELLOs"
        );
        drop(held_permits);
        let _ = host_sk;

        stop_listener_handle(handle).await;
    }

    #[tokio::test]
    async fn listener_loopback_e2e_and_fast_socket_release_on_service_disable() {
        let (host_pk, host_sk) = sign::gen_keypair();
        let host_id = "900888002";

        // Reserve a free ephemeral loopback port, then drop the probe socket so the listener binds it.
        let probe = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = probe.local_addr().unwrap();
        drop(probe);

        let disabled = Arc::new(AtomicBool::new(false));
        let disabled_loop = disabled.clone();
        let (trigger_tx, mut trigger_rx) = watch::channel(0u64);
        let (stopped_tx, stopped_rx) = tokio::sync::oneshot::channel::<Duration>();
        let (ready_tx, ready_rx) = tokio::sync::oneshot::channel::<u16>();

        let host_sk_for_handler = host_sk.clone();
        let controller_task = tokio::spawn(async move {
            let rate_limiter = Arc::new(StdMutex::new(PerIpRateLimiter::new(
                MAX_REQ_PER_SEC_PER_IP,
                MAX_TRACKED_RATE_LIMIT_IPS,
            )));
            let in_flight = Arc::new(Semaphore::new(MAX_IN_FLIGHT_HANDSHAKES));
            let bind_session: SocketBinderFn = Arc::new(|addr| {
                Box::pin(async move { bind_loopback_socket_for_test(addr).await })
            });
            let session_handler: SessionHandlerFn = Arc::new(move |mut stream, kcp, _addr| {
                let sk = host_sk_for_handler.clone();
                Box::pin(async move {
                    use crate::vibe_p2p::tailscale::direct::tests::run_test_host_identity_handshake;
                    if run_test_host_identity_handshake(&mut stream, &kcp, host_id, &sk)
                        .await
                        .is_ok()
                        && stream.is_secured()
                    {
                        if let Some(Ok(bytes)) = stream.next_timeout(2_000).await {
                            if let Ok(msg) = Message::parse_from_bytes(&bytes) {
                                if matches!(msg.union, Some(message::Union::TestDelay(td)) if td.time == 3003)
                                {
                                    let mut pong = Message::new();
                                    pong.set_test_delay(TestDelay {
                                        time: 4004,
                                        ..Default::default()
                                    });
                                    let _ = stream.send(&pong).await;
                                    time::sleep(Duration::from_millis(60)).await;
                                }
                            }
                        }
                    }
                })
            });

            let mut active = Vec::new();
            let mut active_key = None;
            let mut ready_tx = Some(ready_tx);
            let mut stopped_tx = Some(stopped_tx);

            loop {
                let start = Instant::now();
                let desired = if disabled_loop.load(Ordering::SeqCst) {
                    None
                } else {
                    Some(DesiredListenerState {
                        addrs: vec![listen_addr],
                        local_peer_id: host_id.to_owned(),
                        local_device_name: "Test-Mac".to_owned(),
                        host_sign_pk: host_pk.0,
                        enable_tailnet_discovery: true,
                    })
                };
                let port = reconcile_listeners(
                    &mut active,
                    &mut active_key,
                    desired,
                    &rate_limiter,
                    &in_flight,
                    bind_loopback_socket_for_test,
                    &bind_session,
                    &session_handler,
                    &session_handler,
                )
                .await;

                if let Some(p) = port {
                    if let Some(tx) = ready_tx.take() {
                        let _ = tx.send(p);
                    }
                } else if disabled_loop.load(Ordering::SeqCst) {
                    if let Some(tx) = stopped_tx.take() {
                        let _ = tx.send(start.elapsed());
                    }
                    break;
                }

                if trigger_rx.changed().await.is_err() {
                    break;
                }
                let _ = trigger_rx.borrow_and_update();
            }
        });

        let bound_port = time::timeout(Duration::from_secs(2), ready_rx)
            .await
            .expect("listener ready")
            .unwrap();
        assert_eq!(bound_port, listen_addr.port());

        // End-to-end dial through the running listener + E2EE bidirectional message!
        let cache = TailscalePeerCache::new_in_memory();
        let tofu = TofuPendingRegistry::new();
        let mut conn = dial_vrts1_and_secure_for_test(
            listen_addr,
            TailscaleAuthMode::Pinned {
                expected_peer_id: host_id.to_owned(),
                pinned_pk: host_pk.0,
            },
            true,
            Duration::from_secs(3),
            &cache,
            &tofu,
        )
        .await
        .expect("dial through listener");
        assert!(conn.stream.is_secured());
        let mut ping = Message::new();
        ping.set_test_delay(TestDelay {
            time: 3003,
            ..Default::default()
        });
        conn.stream.send(&ping).await.unwrap();
        let rsp = conn.stream.next_timeout(2_000).await.unwrap().unwrap();
        let parsed_rsp = Message::parse_from_bytes(&rsp).unwrap();
        assert!(matches!(
            parsed_rsp.union,
            Some(message::Union::TestDelay(td)) if td.time == 4004
        ));

        // Trigger service disable (simulating stop-service = Y) and measure release latency!
        let disable_started = Instant::now();
        disabled.store(true, Ordering::SeqCst);
        trigger_tx.send(1).unwrap();

        let _reconcile_dur = time::timeout(Duration::from_millis(200), stopped_rx)
            .await
            .expect("listener MUST release sockets in < 200 ms")
            .unwrap();
        let total_elapsed = disable_started.elapsed();
        assert!(
            total_elapsed < Duration::from_millis(200),
            "socket release took {:?} (>= 200ms)",
            total_elapsed
        );

        // Immediately re-binding the exact same loopback port proves 0 leaked UDP FDs!
        let rebound = UdpSocket::bind(listen_addr)
            .await
            .expect("same UDP port must be immediately re-bindable after stop (0 FD leak)");
        drop(rebound);

        // Dialing after stop MUST time out cleanly.
        let after_stop = dial_vrts1_and_secure_for_test(
            listen_addr,
            TailscaleAuthMode::Pinned {
                expected_peer_id: host_id.to_owned(),
                pinned_pk: host_pk.0,
            },
            true,
            Duration::from_millis(250),
            &cache,
            &tofu,
        )
        .await;
        assert!(matches!(after_stop, Err(TailscaleDirectError::Timeout(_))));

        controller_task.await.unwrap();
    }

    #[test]
    fn should_arm_recheck_timer_guards_uninstalled_and_disabled_states() {
        // Not installed and not active -> 0 background timers.
        assert!(!should_arm_recheck_timer(false, false, false));
        // Service disabled -> 0 background timers regardless of Tailscale installation.
        assert!(!should_arm_recheck_timer(false, true, true));
        assert!(!should_arm_recheck_timer(true, true, true));
        // Installed (even when currently inactive, e.g. policy=off) -> armed for mtime recovery.
        assert!(should_arm_recheck_timer(false, false, true));
        // Active listener -> armed for cross-process mtime detection.
        assert!(should_arm_recheck_timer(true, false, true));
        assert!(should_arm_recheck_timer(true, false, false));
    }

    #[tokio::test]
    async fn reconcile_listeners_recovers_after_disable_and_reenable() {
        let (host_pk, _host_sk) = sign::gen_keypair();
        let host_id = "900888009";

        let probe = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = probe.local_addr().unwrap();
        drop(probe);

        let rate_limiter = Arc::new(StdMutex::new(PerIpRateLimiter::new(
            MAX_REQ_PER_SEC_PER_IP,
            MAX_TRACKED_RATE_LIMIT_IPS,
        )));
        let in_flight = Arc::new(Semaphore::new(MAX_IN_FLIGHT_HANDSHAKES));
        let bind_session: SocketBinderFn = Arc::new(|addr| {
            Box::pin(async move { bind_loopback_socket_for_test(addr).await })
        });
        let session_handler: SessionHandlerFn =
            Arc::new(|_stream, _kcp, _addr| Box::pin(async {}));

        let mut active = Vec::new();
        let mut active_key = None;

        // 1. Initial bind (`Some`).
        let p1 = reconcile_listeners(
            &mut active,
            &mut active_key,
            Some(DesiredListenerState {
                addrs: vec![listen_addr],
                local_peer_id: host_id.to_owned(),
                local_device_name: "Test-Mac".to_owned(),
                host_sign_pk: host_pk.0,
                enable_tailnet_discovery: true,
            }),
            &rate_limiter,
            &in_flight,
            bind_loopback_socket_for_test,
            &bind_session,
            &session_handler,
            &session_handler,
        )
        .await;
        assert_eq!(p1, Some(listen_addr.port()));
        assert_eq!(active.len(), 1);

        // 2. Policy -> `off` (`None`): releases socket cleanly.
        let p2 = reconcile_listeners(
            &mut active,
            &mut active_key,
            None,
            &rate_limiter,
            &in_flight,
            bind_loopback_socket_for_test,
            &bind_session,
            &session_handler,
            &session_handler,
        )
        .await;
        assert_eq!(p2, None);
        assert!(active.is_empty());

        // 3. Policy -> `auto` (`Some`): re-binds the exact port cleanly!
        let p3 = reconcile_listeners(
            &mut active,
            &mut active_key,
            Some(DesiredListenerState {
                addrs: vec![listen_addr],
                local_peer_id: host_id.to_owned(),
                local_device_name: "Test-Mac".to_owned(),
                host_sign_pk: host_pk.0,
                enable_tailnet_discovery: true,
            }),
            &rate_limiter,
            &in_flight,
            bind_loopback_socket_for_test,
            &bind_session,
            &session_handler,
            &session_handler,
        )
        .await;
        assert_eq!(p3, Some(listen_addr.port()));
        assert_eq!(active.len(), 1);

        // Clean up.
        let _ = reconcile_listeners(
            &mut active,
            &mut active_key,
            None,
            &rate_limiter,
            &in_flight,
            bind_loopback_socket_for_test,
            &bind_session,
            &session_handler,
            &session_handler,
        )
        .await;
    }

    #[tokio::test]
    async fn stage2_vrts1_upgrade_mode_hot_swap_commits_to_registry() {
        use crate::vibe_p2p::{
            tailscale::direct::{
                dial_vrts1_for_hot_swap_for_test, tests::run_test_host_identity_handshake,
            },
            upgrade::{
                compute_hot_swap_bind_key, handle_controlled_hot_swap_with_registry,
                run_controller_quality_gate_for_relay, run_controller_switch_handshake_checked,
                secure_connection_with_expected_pk, HotSwapRegistry,
            },
        };

        let (host_pk, host_sk) = sign::gen_keypair();
        let host_id = "900888777";
        let controller_id = "100200300";
        let session_id = 42u64;
        let salt = "test-salt";
        let challenge = "test-challenge";
        let bind_key =
            compute_hot_swap_bind_key(controller_id, host_id, session_id, salt, challenge);

        let registry = Arc::new(HotSwapRegistry::new());
        let (mut swap_rx, _reg_guard) =
            registry.register(controller_id.to_owned(), session_id, bind_key);

        let sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = sock.local_addr().unwrap();

        let rate_limiter = Arc::new(StdMutex::new(PerIpRateLimiter::new(100, 64)));
        let in_flight = Arc::new(Semaphore::new(MAX_IN_FLIGHT_HANDSHAKES));
        let bind_session: SocketBinderFn = Arc::new(|addr| {
            Box::pin(async move { bind_loopback_socket_for_test(addr).await })
        });
        let session_called = Arc::new(AtomicBool::new(false));
        let session_called_flag = session_called.clone();
        let session_handler: SessionHandlerFn = Arc::new(move |_stream, _kcp, _addr| {
            let flag = session_called_flag.clone();
            Box::pin(async move {
                flag.store(true, Ordering::SeqCst);
            })
        });

        let reg_for_upgrade = registry.clone();
        let sk_for_upgrade = host_sk.clone();
        let upgrade_handler: SessionHandlerFn = Arc::new(move |mut stream, kcp, _addr| {
            let reg = reg_for_upgrade.clone();
            let sk = sk_for_upgrade.clone();
            Box::pin(async move {
                run_test_host_identity_handshake(&mut stream, &kcp, host_id, &sk)
                    .await
                    .expect("test host identity handshake");
                handle_controlled_hot_swap_with_registry(&reg, stream, Some(kcp), false)
                    .await
                    .expect("controlled VRTS1 -> VRP2 hot-swap");
            })
        });

        let handle = spawn_bound_listener_loop(
            sock,
            listen_addr,
            ListenerDispatchConfig {
                local_peer_id: host_id.to_owned(),
                local_device_name: "Test-Mac".to_owned(),
                host_sign_pk: host_pk.0,
                enable_tailnet_discovery: true,
                rate_limiter,
                in_flight,
                bind_session_socket: bind_session,
                session_handler,
                upgrade_handler,
            },
        );

        // Wrong pinned key MUST fail fast before VRP2!
        let wrong_pk = [0x5Au8; 32];
        let wrong_err = dial_vrts1_for_hot_swap_for_test(
            listen_addr,
            host_id,
            &wrong_pk,
            true,
            Duration::from_secs(2),
        )
        .await
        .err()
        .expect("wrong pinned pk must fail");
        assert!(matches!(
            wrong_err,
            TailscaleDirectError::PublicKeyChanged { .. }
        ));

        // Controller dials VRTS1 in upgrade mode -> E2EE -> 3-packet quality gate -> VRP2 3-way commit.
        let mut ts = dial_vrts1_for_hot_swap_for_test(
            listen_addr,
            host_id,
            &host_pk.0,
            true,
            Duration::from_secs(3),
        )
        .await
        .expect("dial_vrts1_for_hot_swap_for_test");

        let fast_key =
            secure_connection_with_expected_pk(host_id, &host_pk.0, &mut ts.stream)
                .await
                .expect("Stage 2 E2EE");
        assert!(ts.stream.is_secured());
        let p2p_rtt = run_controller_quality_gate_for_relay(&mut ts.stream, 80, false)
            .await
            .expect("Stage 2 quality gate");
        assert!(p2p_rtt < 500);
        run_controller_switch_handshake_checked(
            &mut ts.stream,
            controller_id,
            session_id,
            1,
            &bind_key,
            Duration::from_secs(1),
            || false,
        )
        .await
        .expect("VRP2 3-way commit");
        if let Some(ref km) = fast_key {
            ts.kcp.arm_fast_input(km, true);
            ts.kcp.arm_video_channel(km, true);
        }

        // Controlled HotSwapRegistry receives committed encrypted transport!
        let mut inbound = time::timeout(Duration::from_secs(3), swap_rx.recv())
            .await
            .expect("swap_rx timeout")
            .expect("swap_rx closed");
        assert_eq!(inbound.epoch, 1);
        assert!(inbound.stream.is_secured());
        assert!(inbound.kcp.is_some());
        assert!(
            !session_called.load(Ordering::SeqCst),
            "VRTS_CAP_UPGRADE_MODE must dispatch to upgrade_handler, not session_handler"
        );

        // Verify bidirectional encrypted message exchange over the hot-swapped KcpStream.
        let mut ping = Message::new();
        ping.set_test_delay(TestDelay {
            time: 778899,
            from_client: true,
            ..Default::default()
        });
        ts.stream.send(&ping).await.expect("client send");
        let host_rx = time::timeout(Duration::from_secs(2), inbound.stream.next())
            .await
            .expect("host recv timeout")
            .expect("host eof")
            .expect("host recv err");
        let parsed = Message::parse_from_bytes(&host_rx).expect("parse TestDelay");
        assert!(matches!(
            parsed.union,
            Some(message::Union::TestDelay(td)) if td.time == 778899
        ));

        stop_listener_handle(handle).await;
    }

    #[tokio::test]
    async fn listener_handles_vrts1_discover_req_and_respects_discovery_toggle() {
        use crate::vibe_p2p::tailscale::discover::{
            decode_discover_rsp, encode_discover_req, format_pk_fingerprint_8b,
            probe_targets_on_socket, DiscoverTarget, VrtsDiscoverReq, VRTS_DISCOVER_REQ_LEN,
        };
        use crate::vibe_p2p::tailscale::probe::TailscalePeerInfo;

        let host_id = "888777666";
        let (host_pk, _host_sk) = sign::gen_keypair();
        let sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = sock.local_addr().unwrap();

        let rate_limiter = Arc::new(StdMutex::new(PerIpRateLimiter::new(
            MAX_REQ_PER_SEC_PER_IP,
            MAX_TRACKED_RATE_LIMIT_IPS,
        )));
        let in_flight = Arc::new(Semaphore::new(MAX_IN_FLIGHT_HANDSHAKES));
        let bind_session: SocketBinderFn = Arc::new(|addr: SocketAddr| {
            Box::pin(async move { bind_loopback_socket_for_test(addr).await })
        });
        let noop_handler: SessionHandlerFn = Arc::new(|_s, _k, _a| Box::pin(async {}));

        let handle = spawn_bound_listener_loop(
            sock,
            listen_addr,
            ListenerDispatchConfig {
                local_peer_id: host_id.to_owned(),
                local_device_name: "Studio-M4-Pro".to_owned(),
                host_sign_pk: host_pk.0,
                enable_tailnet_discovery: true,
                rate_limiter: rate_limiter.clone(),
                in_flight: in_flight.clone(),
                bind_session_socket: bind_session.clone(),
                session_handler: noop_handler.clone(),
                upgrade_handler: noop_handler.clone(),
            },
        );

        // 1. Short malformed DISCOVER_REQ (< 256 B) is dropped silently.
        let scanner = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let valid_req = encode_discover_req(&VrtsDiscoverReq { nonce: [0x24u8; 16] });
        scanner
            .send_to(&valid_req[..VRTS_DISCOVER_REQ_LEN - 1], listen_addr)
            .await
            .unwrap();
        let mut buf = [0u8; 512];
        assert!(
            time::timeout(Duration::from_millis(100), scanner.recv_from(&mut buf))
                .await
                .is_err(),
            "short DISCOVER_REQ must be ignored"
        );

        // 2. Full end-to-end discovery probe via `probe_targets_on_socket`.
        let target = DiscoverTarget {
            ip: listen_addr.ip(),
            port: listen_addr.port(),
            peer_info: TailscalePeerInfo {
                id: "node-host".to_owned(),
                host_name: "fallback-name".to_owned(),
                dns_name: "studio.example.ts.net.".to_owned(),
                tailscale_ips: vec![listen_addr.ip()],
                online: true,
                active: true,
                cur_addr: "198.51.100.50:41641".to_owned(),
                peer_relay: String::new(),
                relay: "hkg".to_owned(),
                os: "macOS".to_owned(),
            },
        };
        let found = probe_targets_on_socket(
            &scanner,
            &[target],
            Some(device_id_hash("111222333")),
            Duration::from_millis(400),
        )
        .await;
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].device_name, "Studio-M4-Pro");
        assert_eq!(found[0].device_id_masked, "888***666");
        assert_eq!(found[0].vibe_version, crate::VERSION);
        assert_eq!(found[0].os, "macos");
        assert_eq!(
            found[0].pk_fingerprint,
            format_pk_fingerprint_8b(&pk_fingerprint_8b(&host_pk.0))
        );

        // Also check raw response size < request size (anti-amplification) and non-consumption of permits.
        scanner.send_to(&valid_req, listen_addr).await.unwrap();
        let (n, _) = time::timeout(Duration::from_millis(300), scanner.recv_from(&mut buf))
            .await
            .expect("raw discover rsp timeout")
            .expect("raw discover rsp recv");
        assert!(n < valid_req.len());
        let decoded = decode_discover_rsp(&buf[..n]).expect("valid discover rsp");
        assert_eq!(decoded.echo_nonce, [0x24u8; 16]);
        assert_eq!(in_flight.available_permits(), MAX_IN_FLIGHT_HANDSHAKES);

        stop_listener_handle(handle).await;

        // 3. When `enable_tailnet_discovery == false`, DISCOVER_REQ receives zero response.
        let sock2 = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let addr2 = sock2.local_addr().unwrap();
        let handle2 = spawn_bound_listener_loop(
            sock2,
            addr2,
            ListenerDispatchConfig {
                local_peer_id: host_id.to_owned(),
                local_device_name: "Studio-M4-Pro".to_owned(),
                host_sign_pk: host_pk.0,
                enable_tailnet_discovery: false,
                rate_limiter,
                in_flight,
                bind_session_socket: bind_session,
                session_handler: noop_handler.clone(),
                upgrade_handler: noop_handler,
            },
        );
        scanner.send_to(&valid_req, addr2).await.unwrap();
        assert!(
            time::timeout(Duration::from_millis(120), scanner.recv_from(&mut buf))
                .await
                .is_err(),
            "disabled discovery must not reply to DISCOVER_REQ"
        );
        stop_listener_handle(handle2).await;
    }
}
