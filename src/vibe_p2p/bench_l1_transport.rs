use crate::{
    kcp_stream::{KcpStream, KcpTuningProfile, KcpVibeOptions},
    vibe_p2p::{
        fast_input::{is_vri1_packet, FastInputKeyMaterial},
        video_channel::VideoChannelInbound,
    },
};
use base::message_proto::{message, KeyEvent, Message, MouseEvent, TestDelay};
use hbb_common::{
    bytes::Bytes,
    sodiumoxide::crypto::secretbox,
    tokio::{
        self,
        net::UdpSocket,
        sync::{mpsc, oneshot},
        time::{self, Instant as TokioInstant},
    },
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, HashMap, VecDeque},
    net::SocketAddr,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc as std_mpsc, Arc, Mutex,
    },
    thread,
    time::{Duration, Instant},
};

const L1_SCHEMA_VERSION: u32 = 1;
const L1_DEFAULT_SEED: u64 = 0x5652_4C31_0001_2026;
const DEFAULT_BENCH_TRIALS: u32 = 3;
const FRAME_HEADER_MAGIC: &[u8; 4] = b"VRL1";
const WARMUP_MAGIC: &[u8; 4] = b"VRW1";
const WARMUP_ROUNDS: u8 = 3;
const WARMUP_PKT_LEN: usize = 64;
const FRAME_HEADER_LEN: usize = 20;
const FRAME_INTERVAL_US: u64 = 16_667;
// Coprime with FRAME_INTERVAL_US (gcd(16667, 17000) == 1, +333 us phase step per tick)
// so VRI1 sweeps [0, 16.67ms) uniformly ~3.5 times during the 3s scroll window instead of
// phase-locking against video frame generation.
const VRI1_INTERVAL_US: u64 = 17_000;
const FULL_WORKLOAD_FRAMES: usize = 360;
const FULL_SCROLL_START_US: u64 = 1_000_000;
const FULL_SCROLL_END_US: u64 = 4_000_000;
const DEFAULT_DRAIN_TIMEOUT: Duration = Duration::from_secs(12);

#[derive(Debug, Clone)]
struct SplitMix64 {
    state: u64,
}

impl SplitMix64 {
    fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn next_f64(&mut self) -> f64 {
        ((self.next_u64() >> 11) as f64) * (1.0 / ((1u64 << 53) as f64))
    }

    fn next_range_u32(&mut self, lo: u32, hi: u32) -> u32 {
        if lo >= hi {
            return lo;
        }
        let span = (hi - lo) as u64 + 1;
        lo + (self.next_u64() % span) as u32
    }

    fn next_range_usize(&mut self, lo: usize, hi: usize) -> usize {
        if lo >= hi {
            return lo;
        }
        let span = (hi - lo) as u64 + 1;
        lo + (self.next_u64() % span) as usize
    }
}

fn derive_sub_seed(base_seed: u64, tag: u64) -> u64 {
    let mut rng = SplitMix64::new(base_seed ^ tag.wrapping_mul(0xD6E8_FEB8_6659_FD93));
    rng.next_u64()
}

fn round3(v: f64) -> f64 {
    if !v.is_finite() {
        0.0
    } else {
        (v * 1000.0).round() / 1000.0
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum LossModel {
    None,
    Random {
        rate: f64,
    },
    GilbertElliott {
        target_rate: f64,
        min_burst: u32,
        max_burst: u32,
    },
}

#[derive(Debug, Clone)]
struct SimProfile {
    id: &'static str,
    seed_tag: u64,
    base_rtt_ms: u32,
    jitter_ms: u32,
    bandwidth_mbps: f64,
    queue_bytes: usize,
    loss_model: LossModel,
}

impl SimProfile {
    fn to_config_snapshot(&self) -> L1ProfileConfigSnapshot {
        let (loss_model, loss_rate_pct, burst_len_min, burst_len_max) = match self.loss_model {
            LossModel::None => ("none".to_owned(), 0.0, 0, 0),
            LossModel::Random { rate } => ("random".to_owned(), round3(rate * 100.0), 1, 1),
            LossModel::GilbertElliott {
                target_rate,
                min_burst,
                max_burst,
            } => (
                "gilbert_elliott".to_owned(),
                round3(target_rate * 100.0),
                min_burst,
                max_burst,
            ),
        };
        L1ProfileConfigSnapshot {
            base_rtt_ms: self.base_rtt_ms,
            jitter_ms: self.jitter_ms,
            bandwidth_mbps: round3(self.bandwidth_mbps),
            queue_bytes: self.queue_bytes,
            loss_model,
            loss_rate_pct,
            burst_len_min,
            burst_len_max,
        }
    }
}

fn canonical_profiles() -> Vec<SimProfile> {
    vec![
        SimProfile {
            id: "P0_LAN",
            seed_tag: 1,
            base_rtt_ms: 2,
            jitter_ms: 0,
            bandwidth_mbps: 100.0,
            queue_bytes: 4 * 1024 * 1024,
            loss_model: LossModel::None,
        },
        SimProfile {
            id: "P1_CrossNetGood",
            seed_tag: 2,
            base_rtt_ms: 70,
            jitter_ms: 10,
            bandwidth_mbps: 20.0,
            queue_bytes: 64 * 1024,
            loss_model: LossModel::Random { rate: 0.005 },
        },
        SimProfile {
            id: "P2_ScrollBurst",
            seed_tag: 3,
            base_rtt_ms: 110,
            jitter_ms: 20,
            bandwidth_mbps: 12.0,
            queue_bytes: 48 * 1024,
            loss_model: LossModel::GilbertElliott {
                target_rate: 0.02,
                min_burst: 2,
                max_burst: 4,
            },
        },
        SimProfile {
            id: "P3_PoorCrossNet",
            seed_tag: 4,
            base_rtt_ms: 150,
            jitter_ms: 30,
            bandwidth_mbps: 8.0,
            queue_bytes: 48 * 1024,
            loss_model: LossModel::Random { rate: 0.05 },
        },
    ]
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum EnqueueOutcome {
    DeliverAt(Instant),
    DroppedQueueTail,
    DroppedLinkLoss,
}

struct SimLink {
    rate_bytes_per_sec: f64,
    queue_bytes: usize,
    base_one_way_ms: f64,
    jitter_ms: f64,
    loss_model: LossModel,
    rng: SplitMix64,
    bad_remaining: u32,
    // Ensures >= 1 good packet separates consecutive Gilbert-Elliott bursts so every
    // observed burst strictly stays within `min_burst..=max_burst` with exact mean rate.
    ge_cooldown_good: bool,
    pending_tx: VecDeque<(Instant, usize)>,
    queued_bytes: usize,
    next_tx_free: Instant,
    last_delivery_at: Option<Instant>,
    dropped_queue_tail_packets: u64,
    dropped_random_or_ge_packets: u64,
}

impl SimLink {
    fn new(profile: &SimProfile, seed: u64, start_at: Instant) -> Self {
        Self {
            rate_bytes_per_sec: (profile.bandwidth_mbps * 1_000_000.0 / 8.0).max(1.0),
            queue_bytes: profile.queue_bytes,
            base_one_way_ms: profile.base_rtt_ms as f64 / 2.0,
            jitter_ms: profile.jitter_ms as f64,
            loss_model: profile.loss_model,
            rng: SplitMix64::new(seed),
            bad_remaining: 0,
            ge_cooldown_good: false,
            pending_tx: VecDeque::new(),
            queued_bytes: 0,
            next_tx_free: start_at,
            last_delivery_at: None,
            dropped_queue_tail_packets: 0,
            dropped_random_or_ge_packets: 0,
        }
    }

    fn drain_completed(&mut self, now: Instant) {
        while let Some(&(tx_finish_at, len)) = self.pending_tx.front() {
            if tx_finish_at <= now {
                self.pending_tx.pop_front();
                self.queued_bytes = self.queued_bytes.saturating_sub(len);
            } else {
                break;
            }
        }
    }

    fn should_drop_link_loss(&mut self) -> bool {
        match self.loss_model {
            LossModel::None => false,
            LossModel::Random { rate } => {
                if rate <= 0.0 {
                    false
                } else if rate >= 1.0 {
                    true
                } else {
                    self.rng.next_f64() < rate
                }
            }
            LossModel::GilbertElliott {
                target_rate,
                min_burst,
                max_burst,
            } => {
                if target_rate <= 0.0 {
                    return false;
                }
                if target_rate >= 1.0 {
                    return true;
                }
                let min_b = min_burst.max(1);
                let max_b = max_burst.max(min_b);
                if self.bad_remaining > 0 {
                    self.bad_remaining -= 1;
                    if self.bad_remaining == 0 {
                        self.ge_cooldown_good = true;
                    }
                    return true;
                }
                if self.ge_cooldown_good {
                    self.ge_cooldown_good = false;
                    return false;
                }
                // With 1 mandatory good packet separating bursts, expected good packets per cycle
                // is `1 + (1 - p) / p = 1 / p`, so `L / (1/p + L) = r` solves to
                // `p = r / (L * (1 - r))`, giving exact long-run rate `r` and strict burst bounds.
                let mean_burst = (min_b + max_b) as f64 / 2.0;
                let denom = mean_burst * (1.0 - target_rate);
                let p_enter_bad = if denom <= 0.0 {
                    1.0
                } else {
                    (target_rate / denom).clamp(0.0, 1.0)
                };
                if self.rng.next_f64() < p_enter_bad {
                    let burst = self.rng.next_range_u32(min_b, max_b);
                    if burst <= 1 {
                        self.ge_cooldown_good = true;
                    } else {
                        self.bad_remaining = burst - 1;
                    }
                    true
                } else {
                    false
                }
            }
        }
    }

    fn enqueue_at(&mut self, now: Instant, pkt_len: usize) -> EnqueueOutcome {
        self.drain_completed(now);

        if self.queued_bytes > 0 && self.queued_bytes.saturating_add(pkt_len) > self.queue_bytes {
            self.dropped_queue_tail_packets += 1;
            return EnqueueOutcome::DroppedQueueTail;
        }

        let start_tx = now.max(self.next_tx_free);
        let ser = Duration::from_secs_f64(pkt_len as f64 / self.rate_bytes_per_sec);
        let tx_finish_at = start_tx + ser;
        self.next_tx_free = tx_finish_at;
        self.pending_tx.push_back((tx_finish_at, pkt_len));
        self.queued_bytes = self.queued_bytes.saturating_add(pkt_len);

        if self.should_drop_link_loss() {
            self.dropped_random_or_ge_packets += 1;
            return EnqueueOutcome::DroppedLinkLoss;
        }

        let jitter_offset_ms = if self.jitter_ms > 0.0 {
            let u1 = self.rng.next_f64();
            let u2 = self.rng.next_f64();
            let u3 = self.rng.next_f64();
            ((u1 + u2 + u3) / 3.0 - 0.5) * self.jitter_ms
        } else {
            0.0
        };
        let prop_ms = (self.base_one_way_ms + jitter_offset_ms).max(0.0);
        let raw_delivery = tx_finish_at + Duration::from_secs_f64(prop_ms / 1000.0);
        let delivery_at = self
            .last_delivery_at
            .map_or(raw_delivery, |prev| raw_delivery.max(prev));
        self.last_delivery_at = Some(delivery_at);
        EnqueueOutcome::DeliverAt(delivery_at)
    }

    fn queued_bytes_at(&mut self, now: Instant) -> usize {
        self.drain_completed(now);
        self.queued_bytes
    }
}

#[derive(Default)]
struct SimProxyCounters {
    wire_bytes_downlink: AtomicU64,
    wire_bytes_uplink: AtomicU64,
    wire_bytes_vri1: AtomicU64,
    dropped_random_or_ge_packets: AtomicU64,
    dropped_queue_tail_packets: AtomicU64,
}

struct SimProxy {
    ep_server: Arc<UdpSocket>,
    ep_client: Arc<UdpSocket>,
    impairment_active: Arc<AtomicBool>,
    accounting_active: Arc<AtomicBool>,
    counters: Arc<SimProxyCounters>,
    stop_tx: Option<oneshot::Sender<()>>,
    thread: Option<thread::JoinHandle<()>>,
}

impl SimProxy {
    fn tune_socket_buffers(sock: &UdpSocket) {
        #[cfg(unix)]
        {
            use std::os::unix::io::AsRawFd;
            let fd = sock.as_raw_fd();
            for opt in [hbb_common::libc::SO_SNDBUF, hbb_common::libc::SO_RCVBUF] {
                for size in [4 * 1024 * 1024_i32, 2 * 1024 * 1024_i32, 1024 * 1024_i32] {
                    let rc = unsafe {
                        hbb_common::libc::setsockopt(
                            fd,
                            hbb_common::libc::SOL_SOCKET,
                            opt,
                            &size as *const hbb_common::libc::c_int
                                as *const hbb_common::libc::c_void,
                            std::mem::size_of::<hbb_common::libc::c_int>()
                                as hbb_common::libc::socklen_t,
                        )
                    };
                    if rc == 0 {
                        break;
                    }
                }
            }
        }
        #[cfg(not(unix))]
        {
            let _ = sock;
        }
    }

    async fn spawn(profile: &SimProfile, base_seed: u64) -> Self {
        let ep_server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let ep_client = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let ep_server_addr = ep_server.local_addr().unwrap();
        let ep_client_addr = ep_client.local_addr().unwrap();

        let impairment_active = Arc::new(AtomicBool::new(false));
        let accounting_active = Arc::new(AtomicBool::new(false));
        let counters = Arc::new(SimProxyCounters::default());
        let impairment_flag = impairment_active.clone();
        let accounting_flag = accounting_active.clone();
        let counters_task = counters.clone();
        let downlink_seed = derive_sub_seed(base_seed, profile.seed_tag * 10 + 1);
        let uplink_seed = derive_sub_seed(base_seed, profile.seed_tag * 10 + 2);
        let prof = profile.clone();

        let (addr_tx, addr_rx) = std_mpsc::sync_channel::<(SocketAddr, SocketAddr)>(1);
        let (stop_tx, mut stop_rx) = oneshot::channel::<()>();

        let thread = thread::Builder::new()
            .name(format!("vr-l1-proxy-{}", profile.id))
            .spawn(move || {
                let rt = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .expect("build L1 SimProxy current_thread runtime");

                rt.block_on(async move {
                    let proxy_server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
                    let proxy_client = UdpSocket::bind("127.0.0.1:0").await.unwrap();
                    Self::tune_socket_buffers(&proxy_server);
                    Self::tune_socket_buffers(&proxy_client);
                    proxy_server.connect(ep_server_addr).await.unwrap();
                    proxy_client.connect(ep_client_addr).await.unwrap();
                    let proxy_server_addr = proxy_server.local_addr().unwrap();
                    let proxy_client_addr = proxy_client.local_addr().unwrap();
                    if addr_tx
                        .send((proxy_server_addr, proxy_client_addr))
                        .is_err()
                    {
                        return;
                    }

                    let now0 = Instant::now();
                    let mut downlink = SimLink::new(&prof, downlink_seed, now0);
                    let mut uplink = SimLink::new(&prof, uplink_seed, now0);
                    let mut downlink_q: VecDeque<(Instant, Vec<u8>)> = VecDeque::new();
                    let mut uplink_q: VecDeque<(Instant, Vec<u8>)> = VecDeque::new();
                    let mut buf_s = vec![0u8; 2048];
                    let mut buf_c = vec![0u8; 2048];

                    async fn sleep_opt(deadline: Option<Instant>) {
                        if let Some(d) = deadline {
                            time::sleep_until(TokioInstant::from_std(d)).await;
                        } else {
                            std::future::pending::<()>().await;
                        }
                    }

                    async fn flush_due(q: &mut VecDeque<(Instant, Vec<u8>)>, dst: &UdpSocket) {
                        let now = Instant::now();
                        while let Some((delivery_at, _)) = q.front() {
                            if *delivery_at <= now {
                                if let Some((_, pkt)) = q.pop_front() {
                                    let _ = dst.send(&pkt).await;
                                }
                            } else {
                                break;
                            }
                        }
                    }

                    loop {
                        let dl_deadline = downlink_q.front().map(|(t, _)| *t);
                        let ul_deadline = uplink_q.front().map(|(t, _)| *t);

                        tokio::select! {
                            _ = &mut stop_rx => break,
                            res = proxy_server.recv(&mut buf_s) => {
                                let Ok(n) = res else { break };
                                let pkt = &buf_s[..n];
                                if !impairment_flag.load(Ordering::Acquire) {
                                    let _ = proxy_client.send(pkt).await;
                                    continue;
                                }
                                let record = accounting_flag.load(Ordering::Acquire);
                                if record {
                                    if is_vri1_packet(pkt) {
                                        counters_task
                                            .wire_bytes_vri1
                                            .fetch_add(n as u64, Ordering::Relaxed);
                                    } else {
                                        counters_task
                                            .wire_bytes_downlink
                                            .fetch_add(n as u64, Ordering::Relaxed);
                                    }
                                }
                                let now = Instant::now();
                                match downlink.enqueue_at(now, n) {
                                    EnqueueOutcome::DeliverAt(delivery_at) => {
                                        if delivery_at <= now && downlink_q.is_empty() {
                                            let _ = proxy_client.send(pkt).await;
                                        } else {
                                            downlink_q.push_back((delivery_at, pkt.to_vec()));
                                        }
                                    }
                                    EnqueueOutcome::DroppedQueueTail => {
                                        if record {
                                            counters_task
                                                .dropped_queue_tail_packets
                                                .fetch_add(1, Ordering::Relaxed);
                                        }
                                    }
                                    EnqueueOutcome::DroppedLinkLoss => {
                                        if record {
                                            counters_task
                                                .dropped_random_or_ge_packets
                                                .fetch_add(1, Ordering::Relaxed);
                                        }
                                    }
                                }
                                flush_due(&mut downlink_q, &proxy_client).await;
                            }
                            res = proxy_client.recv(&mut buf_c) => {
                                let Ok(n) = res else { break };
                                let pkt = &buf_c[..n];
                                if !impairment_flag.load(Ordering::Acquire) {
                                    let _ = proxy_server.send(pkt).await;
                                    continue;
                                }
                                let record = accounting_flag.load(Ordering::Acquire);
                                if record {
                                    if is_vri1_packet(pkt) {
                                        counters_task
                                            .wire_bytes_vri1
                                            .fetch_add(n as u64, Ordering::Relaxed);
                                    } else {
                                        counters_task
                                            .wire_bytes_uplink
                                            .fetch_add(n as u64, Ordering::Relaxed);
                                    }
                                }
                                let now = Instant::now();
                                match uplink.enqueue_at(now, n) {
                                    EnqueueOutcome::DeliverAt(delivery_at) => {
                                        if delivery_at <= now && uplink_q.is_empty() {
                                            let _ = proxy_server.send(pkt).await;
                                        } else {
                                            uplink_q.push_back((delivery_at, pkt.to_vec()));
                                        }
                                    }
                                    EnqueueOutcome::DroppedQueueTail => {
                                        if record {
                                            counters_task
                                                .dropped_queue_tail_packets
                                                .fetch_add(1, Ordering::Relaxed);
                                        }
                                    }
                                    EnqueueOutcome::DroppedLinkLoss => {
                                        if record {
                                            counters_task
                                                .dropped_random_or_ge_packets
                                                .fetch_add(1, Ordering::Relaxed);
                                        }
                                    }
                                }
                                flush_due(&mut uplink_q, &proxy_server).await;
                            }
                            _ = sleep_opt(dl_deadline), if dl_deadline.is_some() => {
                                flush_due(&mut downlink_q, &proxy_client).await;
                            }
                            _ = sleep_opt(ul_deadline), if ul_deadline.is_some() => {
                                flush_due(&mut uplink_q, &proxy_server).await;
                            }
                        }
                    }
                });
            })
            .expect("spawn L1 SimProxy thread");

        let (proxy_server_addr, proxy_client_addr) = tokio::task::spawn_blocking(move || {
            addr_rx.recv().expect("SimProxy local_addr channel")
        })
        .await
        .expect("join SimProxy addr_rx");

        ep_server.connect(proxy_server_addr).await.unwrap();
        ep_client.connect(proxy_client_addr).await.unwrap();

        Self {
            ep_server: Arc::new(ep_server),
            ep_client: Arc::new(ep_client),
            impairment_active,
            accounting_active,
            counters,
            stop_tx: Some(stop_tx),
            thread: Some(thread),
        }
    }

    fn enable_impairment(&self) {
        self.impairment_active.store(true, Ordering::Release);
    }

    fn reset_and_enable_accounting(&self) {
        self.counters.wire_bytes_downlink.store(0, Ordering::Relaxed);
        self.counters.wire_bytes_uplink.store(0, Ordering::Relaxed);
        self.counters.wire_bytes_vri1.store(0, Ordering::Relaxed);
        self.counters
            .dropped_random_or_ge_packets
            .store(0, Ordering::Relaxed);
        self.counters
            .dropped_queue_tail_packets
            .store(0, Ordering::Relaxed);
        self.accounting_active.store(true, Ordering::Release);
    }

    fn shutdown(mut self) {
        if let Some(tx) = self.stop_tx.take() {
            let _ = tx.send(());
        }
        if let Some(handle) = self.thread.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for SimProxy {
    fn drop(&mut self) {
        if let Some(tx) = self.stop_tx.take() {
            let _ = tx.send(());
        }
        if let Some(handle) = self.thread.take() {
            let _ = handle.join();
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FrameSpec {
    frame_id: u32,
    phase: u8,
    size_bytes: usize,
}

fn generate_canonical_workload(seed: u64) -> Vec<FrameSpec> {
    let mut rng = SplitMix64::new(derive_sub_seed(seed, 0x574F_524B));
    let mut frames = Vec::with_capacity(FULL_WORKLOAD_FRAMES);

    for idx in 0..FULL_WORKLOAD_FRAMES {
        let (phase, size_bytes) = if idx < 60 {
            let sz = if idx == 0 { 180 * 1024 } else { 5 * 1024 };
            (0u8, sz)
        } else if idx < 240 {
            let sz = if (idx - 60) % 4 == 0 {
                rng.next_range_usize(60 * 1024, 120 * 1024)
            } else {
                rng.next_range_usize(12 * 1024, 20 * 1024)
            };
            (1u8, sz)
        } else if idx < 300 {
            let sz = if idx == 240 || idx == 270 {
                220 * 1024
            } else {
                5 * 1024
            };
            (2u8, sz)
        } else {
            (3u8, 5 * 1024)
        };
        frames.push(FrameSpec {
            frame_id: idx as u32,
            phase,
            size_bytes,
        });
    }
    frames
}

fn encode_frame_payload(spec: FrameSpec, gen_offset_us: u64) -> Bytes {
    let len = spec.size_bytes.max(FRAME_HEADER_LEN);
    let fill = ((spec.frame_id as u8).wrapping_mul(31)).wrapping_add(spec.phase.wrapping_mul(17));
    let mut buf = vec![fill; len];
    buf[0..4].copy_from_slice(FRAME_HEADER_MAGIC);
    buf[4..8].copy_from_slice(&spec.frame_id.to_le_bytes());
    buf[8] = spec.phase;
    buf[9..12].copy_from_slice(&[0u8; 3]);
    buf[12..20].copy_from_slice(&gen_offset_us.to_le_bytes());
    Bytes::from(buf)
}

fn decode_frame_header(buf: &[u8]) -> Option<(u32, u8, u64)> {
    if buf.len() < FRAME_HEADER_LEN || &buf[0..4] != FRAME_HEADER_MAGIC {
        return None;
    }
    let frame_id = u32::from_le_bytes([buf[4], buf[5], buf[6], buf[7]]);
    let phase = buf[8];
    let gen_offset_us = u64::from_le_bytes([
        buf[12], buf[13], buf[14], buf[15], buf[16], buf[17], buf[18], buf[19],
    ]);
    Some((frame_id, phase, gen_offset_us))
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L1LatencySummary {
    p50: f64,
    p95: f64,
    p99: f64,
    max: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L1ProfileConfigSnapshot {
    base_rtt_ms: u32,
    jitter_ms: u32,
    bandwidth_mbps: f64,
    queue_bytes: usize,
    loss_model: String,
    loss_rate_pct: f64,
    burst_len_min: u32,
    burst_len_max: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L1MetricRange {
    min: f64,
    max: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L1TrialDispersion {
    frame_latency_p99_ms: L1MetricRange,
    max_freeze_ms: L1MetricRange,
    wire_to_video_ratio: Option<L1MetricRange>,
    vri1_p99_ms: Option<L1MetricRange>,
    frames_received_min: u64,
    frames_received_max: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L1ProfileReport {
    profile_id: String,
    trials: u32,
    config: L1ProfileConfigSnapshot,
    frame_latency_ms: L1LatencySummary,
    hitch_gt50ms_pct: f64,
    hitch_gt150ms_pct: f64,
    max_freeze_ms: f64,
    goodput_mbps: f64,
    wire_to_video_ratio: Option<f64>,
    vri1_p99_ms: Option<f64>,
    vri1_p50_ms: Option<f64>,
    vri1_sent: u64,
    vri1_received: u64,
    frames_sent: u64,
    frames_received: u64,
    video_payload_bytes_sent: u64,
    video_payload_bytes_received: u64,
    wire_bytes_downlink: u64,
    wire_bytes_uplink: u64,
    wire_bytes_vri1: u64,
    wire_bytes_total: u64,
    dropped_random_or_ge_packets: u64,
    dropped_queue_tail_packets: u64,
    fec_recovered_total: u64,
    fec_mode_final: String,
    trial_dispersion: L1TrialDispersion,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L1BenchmarkReport {
    schema_version: u32,
    layer: String,
    seed: u64,
    trials: u32,
    kcp_profile: String,
    fec_enabled: bool,
    fast_input_enabled: bool,
    profiles: BTreeMap<String, L1ProfileReport>,
}

fn percentile_sorted(sorted: &[f64], p: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    let clamped = p.clamp(0.0, 1.0);
    let idx = clamped * (sorted.len() - 1) as f64;
    let lo = idx.floor() as usize;
    let hi = idx.ceil() as usize;
    let frac = idx - lo as f64;
    let val = sorted[lo] * (1.0 - frac) + sorted[hi] * frac;
    round3(val)
}

fn summarize_latencies_opt(samples: &[f64]) -> Option<L1LatencySummary> {
    let mut clean: Vec<f64> = samples.iter().copied().filter(|v| v.is_finite()).collect();
    if clean.is_empty() {
        return None;
    }
    clean.sort_by(|a, b| a.total_cmp(b));
    Some(L1LatencySummary {
        p50: percentile_sorted(&clean, 0.50),
        p95: percentile_sorted(&clean, 0.95),
        p99: percentile_sorted(&clean, 0.99),
        max: round3(*clean.last().unwrap_or(&0.0)),
    })
}

fn summarize_latencies(samples: &[f64]) -> L1LatencySummary {
    summarize_latencies_opt(samples).unwrap_or(L1LatencySummary {
        p50: 0.0,
        p95: 0.0,
        p99: 0.0,
        max: 0.0,
    })
}

fn summarize_hitches(gaps_ms: &[f64]) -> (f64, f64, f64) {
    let clean: Vec<f64> = gaps_ms.iter().copied().filter(|v| v.is_finite()).collect();
    if clean.is_empty() {
        return (0.0, 0.0, 0.0);
    }
    let total = clean.len() as f64;
    let gt50 = clean.iter().filter(|&&g| g > 50.0).count() as f64;
    let gt150 = clean.iter().filter(|&&g| g > 150.0).count() as f64;
    let max_freeze = clean.iter().copied().fold(0.0_f64, f64::max);
    (
        round3(gt50 * 100.0 / total),
        round3(gt150 * 100.0 / total),
        round3(max_freeze),
    )
}

fn compute_wire_to_video_ratio(
    wire_bytes_downlink: u64,
    video_payload_bytes_received: u64,
) -> Option<f64> {
    if video_payload_bytes_received == 0 {
        None
    } else {
        Some(round3(
            wire_bytes_downlink as f64 / video_payload_bytes_received as f64,
        ))
    }
}

fn compute_goodput_mbps(video_payload_bytes_received: u64, transfer_secs: f64) -> f64 {
    if video_payload_bytes_received == 0 || !transfer_secs.is_finite() || transfer_secs <= 0.0 {
        0.0
    } else {
        round3((video_payload_bytes_received as f64 * 8.0) / (transfer_secs * 1_000_000.0))
    }
}

fn median_f64(vals: &[f64]) -> f64 {
    let mut sorted: Vec<f64> = vals.iter().copied().filter(|v| v.is_finite()).collect();
    if sorted.is_empty() {
        return 0.0;
    }
    sorted.sort_by(|a, b| a.total_cmp(b));
    let mid = sorted.len() / 2;
    if sorted.len() % 2 == 1 {
        round3(sorted[mid])
    } else {
        round3((sorted[mid - 1] + sorted[mid]) / 2.0)
    }
}

fn median_u64(vals: &[u64]) -> u64 {
    if vals.is_empty() {
        return 0;
    }
    let mut sorted = vals.to_vec();
    sorted.sort_unstable();
    let mid = sorted.len() / 2;
    if sorted.len() % 2 == 1 {
        sorted[mid]
    } else {
        let a = sorted[mid - 1];
        let b = sorted[mid];
        a + (b - a) / 2
    }
}

fn median_opt_f64(vals: &[Option<f64>]) -> Option<f64> {
    if vals.is_empty() {
        return None;
    }
    let mut clean = Vec::with_capacity(vals.len());
    for &v in vals {
        let x = v?;
        if !x.is_finite() {
            return None;
        }
        clean.push(x);
    }
    Some(median_f64(&clean))
}

fn range_f64(vals: &[f64]) -> L1MetricRange {
    let mut min_v = f64::INFINITY;
    let mut max_v = f64::NEG_INFINITY;
    for &v in vals {
        if v.is_finite() {
            if v < min_v {
                min_v = v;
            }
            if v > max_v {
                max_v = v;
            }
        }
    }
    if !min_v.is_finite() || !max_v.is_finite() {
        L1MetricRange { min: 0.0, max: 0.0 }
    } else {
        L1MetricRange {
            min: round3(min_v),
            max: round3(max_v),
        }
    }
}

fn range_opt_f64(vals: &[Option<f64>]) -> Option<L1MetricRange> {
    if vals.is_empty() {
        return None;
    }
    let mut clean = Vec::with_capacity(vals.len());
    for &v in vals {
        let x = v?;
        if !x.is_finite() {
            return None;
        }
        clean.push(x);
    }
    Some(range_f64(&clean))
}

fn aggregate_profile_trials(trials: &[L1ProfileReport]) -> L1ProfileReport {
    assert!(!trials.is_empty(), "aggregate_profile_trials requires >= 1 trial");
    let first = &trials[0];

    let p50s: Vec<f64> = trials.iter().map(|t| t.frame_latency_ms.p50).collect();
    let p95s: Vec<f64> = trials.iter().map(|t| t.frame_latency_ms.p95).collect();
    let p99s: Vec<f64> = trials.iter().map(|t| t.frame_latency_ms.p99).collect();
    let maxs: Vec<f64> = trials.iter().map(|t| t.frame_latency_ms.max).collect();
    let gt50s: Vec<f64> = trials.iter().map(|t| t.hitch_gt50ms_pct).collect();
    let gt150s: Vec<f64> = trials.iter().map(|t| t.hitch_gt150ms_pct).collect();
    let freezes: Vec<f64> = trials.iter().map(|t| t.max_freeze_ms).collect();
    let goodputs: Vec<f64> = trials.iter().map(|t| t.goodput_mbps).collect();
    let ratios: Vec<Option<f64>> = trials.iter().map(|t| t.wire_to_video_ratio).collect();
    let vri1_p99s: Vec<Option<f64>> = trials.iter().map(|t| t.vri1_p99_ms).collect();
    let vri1_p50s: Vec<Option<f64>> = trials.iter().map(|t| t.vri1_p50_ms).collect();

    let vri1_sents: Vec<u64> = trials.iter().map(|t| t.vri1_sent).collect();
    let vri1_recvs: Vec<u64> = trials.iter().map(|t| t.vri1_received).collect();
    let frames_sents: Vec<u64> = trials.iter().map(|t| t.frames_sent).collect();
    let frames_recvs: Vec<u64> = trials.iter().map(|t| t.frames_received).collect();
    let payload_sents: Vec<u64> = trials.iter().map(|t| t.video_payload_bytes_sent).collect();
    let payload_recvs: Vec<u64> = trials
        .iter()
        .map(|t| t.video_payload_bytes_received)
        .collect();
    let wire_dls: Vec<u64> = trials.iter().map(|t| t.wire_bytes_downlink).collect();
    let wire_uls: Vec<u64> = trials.iter().map(|t| t.wire_bytes_uplink).collect();
    let wire_vri1s: Vec<u64> = trials.iter().map(|t| t.wire_bytes_vri1).collect();
    let wire_totals: Vec<u64> = trials.iter().map(|t| t.wire_bytes_total).collect();
    let drop_links: Vec<u64> = trials
        .iter()
        .map(|t| t.dropped_random_or_ge_packets)
        .collect();
    let drop_tails: Vec<u64> = trials
        .iter()
        .map(|t| t.dropped_queue_tail_packets)
        .collect();
    let fec_recs: Vec<u64> = trials.iter().map(|t| t.fec_recovered_total).collect();

    let mut p99_order: Vec<usize> = (0..trials.len()).collect();
    p99_order.sort_by(|&a, &b| {
        trials[a]
            .frame_latency_ms
            .p99
            .total_cmp(&trials[b].frame_latency_ms.p99)
            .then_with(|| a.cmp(&b))
    });
    let fec_mode_final = trials[p99_order[p99_order.len() / 2]]
        .fec_mode_final
        .clone();

    let frames_received_min = frames_recvs.iter().copied().min().unwrap_or(0);
    let frames_received_max = frames_recvs.iter().copied().max().unwrap_or(0);

    L1ProfileReport {
        profile_id: first.profile_id.clone(),
        trials: trials.len() as u32,
        config: first.config.clone(),
        frame_latency_ms: L1LatencySummary {
            p50: median_f64(&p50s),
            p95: median_f64(&p95s),
            p99: median_f64(&p99s),
            max: median_f64(&maxs),
        },
        hitch_gt50ms_pct: median_f64(&gt50s),
        hitch_gt150ms_pct: median_f64(&gt150s),
        max_freeze_ms: median_f64(&freezes),
        goodput_mbps: median_f64(&goodputs),
        wire_to_video_ratio: median_opt_f64(&ratios),
        vri1_p99_ms: median_opt_f64(&vri1_p99s),
        vri1_p50_ms: median_opt_f64(&vri1_p50s),
        vri1_sent: median_u64(&vri1_sents),
        vri1_received: median_u64(&vri1_recvs),
        frames_sent: median_u64(&frames_sents),
        frames_received: median_u64(&frames_recvs),
        video_payload_bytes_sent: median_u64(&payload_sents),
        video_payload_bytes_received: median_u64(&payload_recvs),
        wire_bytes_downlink: median_u64(&wire_dls),
        wire_bytes_uplink: median_u64(&wire_uls),
        wire_bytes_vri1: median_u64(&wire_vri1s),
        wire_bytes_total: median_u64(&wire_totals),
        dropped_random_or_ge_packets: median_u64(&drop_links),
        dropped_queue_tail_packets: median_u64(&drop_tails),
        fec_recovered_total: median_u64(&fec_recs),
        fec_mode_final,
        trial_dispersion: L1TrialDispersion {
            frame_latency_p99_ms: range_f64(&p99s),
            max_freeze_ms: range_f64(&freezes),
            wire_to_video_ratio: range_opt_f64(&ratios),
            vri1_p99_ms: range_opt_f64(&vri1_p99s),
            frames_received_min,
            frames_received_max,
        },
    }
}

fn parse_bench_trials() -> u32 {
    std::env::var("VR_BENCH_TRIALS")
        .ok()
        .and_then(|raw| raw.trim().parse::<u32>().ok())
        .filter(|&n| n > 0)
        .map(|n| n.clamp(1, 15))
        .unwrap_or(DEFAULT_BENCH_TRIALS)
}

/// Closes right-censored undelivered frames, trailing blackout freeze, and dead-tail duration
/// when a profile times out with partial or zero delivery (`frames_received < expected_frames`).
/// No-op when all frames are delivered.
#[allow(clippy::too_many_arguments)]
fn apply_partial_delivery_censoring(
    bench_t0: Instant,
    end_at: Instant,
    expected_frames: usize,
    gen_offsets_us: &[Option<u64>],
    received_frame_ids: &[bool],
    last_recv_at: Option<Instant>,
    frame_latencies_ms: &mut Vec<f64>,
    inter_arrival_gaps_ms: &mut Vec<f64>,
) -> f64 {
    let delivered_count = received_frame_ids.iter().filter(|&&ok| ok).count();
    if delivered_count >= expected_frames {
        return last_recv_at
            .map(|end| end.saturating_duration_since(bench_t0).as_secs_f64())
            .unwrap_or(0.0);
    }

    let freeze_start = last_recv_at.unwrap_or(bench_t0);
    let trailing_freeze_ms = end_at
        .saturating_duration_since(freeze_start)
        .as_secs_f64()
        * 1000.0;
    inter_arrival_gaps_ms.push(trailing_freeze_ms);

    for idx in 0..expected_frames {
        if received_frame_ids.get(idx).copied().unwrap_or(false) {
            continue;
        }
        let gen_us = gen_offsets_us
            .get(idx)
            .copied()
            .flatten()
            .unwrap_or((idx as u64).saturating_mul(FRAME_INTERVAL_US));
        let gen_at = bench_t0 + Duration::from_micros(gen_us);
        let censored_ms = end_at.saturating_duration_since(gen_at).as_secs_f64() * 1000.0;
        frame_latencies_ms.push(censored_ms);
    }

    end_at.saturating_duration_since(bench_t0).as_secs_f64()
}

async fn run_profile(
    profile: &SimProfile,
    workload: &[FrameSpec],
    scroll_window_start_us: u64,
    scroll_window_end_us: u64,
    drain_timeout: Duration,
    seed: u64,
) -> L1ProfileReport {
    let proxy = SimProxy::spawn(profile, seed).await;
    let opts = KcpVibeOptions {
        fec_enabled: true,
        fast_input_enabled: true,
        video_udp_enabled: true,
        mtu_override: None,
    };

    let (accept_res, connect_res) = tokio::join!(
        KcpStream::accept_with_vibe_options(
            proxy.ep_server.clone(),
            Duration::from_secs(5),
            None,
            KcpTuningProfile::VibeP2p,
            opts,
        ),
        KcpStream::connect_with_vibe_options(
            proxy.ep_client.clone(),
            Duration::from_secs(5),
            KcpTuningProfile::VibeP2p,
            opts,
        ),
    );
    let (kcp_server_raw, mut stream_server) = accept_res.expect("L1 server KcpStream accept");
    let (kcp_client_raw, mut stream_client) = connect_res.expect("L1 client KcpStream connect");
    let kcp_server = Arc::new(kcp_server_raw);
    let kcp_client = Arc::new(kcp_client_raw);

    let key_mat = FastInputKeyMaterial::from_handshake(
        &secretbox::Key([0x56; 32]),
        &[0x4C; 32],
        &[0x31; 32],
    )
    .expect("valid VRI1 key material");
    kcp_client.arm_fast_input(&key_mat, true);
    kcp_server.arm_fast_input(&key_mat, false);
    kcp_client.arm_video_channel(&key_mat, true);
    kcp_server.arm_video_channel(&key_mat, false);
    let mut rx_client = kcp_client
        .take_fast_input_rx()
        .expect("client VRI1 receiver");
    let mut rx_server = kcp_server
        .take_fast_input_rx()
        .expect("server VRI1 receiver");
    let mut video_rx_client = kcp_client
        .take_video_rx()
        .expect("client VRV1 receiver");

    // Let KCP handshake ACKs clear loopback, then activate link impairment and run 3 small
    // ping/pong warmup rounds so KCP's rx_srtt/rx_rttval/rx_rto converge realistically before
    // Frame 0 (180 KB IDR) hits the shallow queue.
    time::sleep(Duration::from_millis(20)).await;
    proxy.enable_impairment();

    for round in 0..WARMUP_ROUNDS {
        let mut ping = vec![round; WARMUP_PKT_LEN];
        ping[0..4].copy_from_slice(WARMUP_MAGIC);
        stream_server
            .send_bytes(Bytes::from(ping))
            .await
            .expect("L1 warmup server send");
        let got_client = stream_client
            .next_timeout(2000)
            .await
            .expect("L1 warmup client timeout")
            .expect("L1 warmup client recv");
        assert!(
            got_client.len() >= 4 && &got_client[0..4] == WARMUP_MAGIC,
            "L1 warmup client magic mismatch"
        );

        let mut pong = vec![round.wrapping_add(0x80); WARMUP_PKT_LEN];
        pong[0..4].copy_from_slice(WARMUP_MAGIC);
        stream_client
            .send_bytes(Bytes::from(pong))
            .await
            .expect("L1 warmup client send");
        let got_server = stream_server
            .next_timeout(2000)
            .await
            .expect("L1 warmup server timeout")
            .expect("L1 warmup server recv");
        assert!(
            got_server.len() >= 4 && &got_server[0..4] == WARMUP_MAGIC,
            "L1 warmup server magic mismatch"
        );
    }

    time::sleep(Duration::from_millis(20)).await;
    proxy.reset_and_enable_accounting();
    let fec_recovered_base = kcp_client.take_interval_fec_stats().fec_recovered_total;
    let bench_t0 = Instant::now();
    let vri1_stop = Arc::new(AtomicBool::new(false));
    let pending_probes: Arc<Mutex<HashMap<i64, (Instant, bool)>>> =
        Arc::new(Mutex::new(HashMap::new()));
    let scroll_vri1_rtts: Arc<Mutex<Vec<f64>>> = Arc::new(Mutex::new(Vec::new()));
    let vri1_sent_scroll = Arc::new(AtomicU64::new(0));
    let vri1_recv_scroll = Arc::new(AtomicU64::new(0));

    // Server echoes TestDelay probes immediately over VRI1 and drains mouse/key traffic.
    let kcp_server_echo = kcp_server.clone();
    let vri1_echo_task = tokio::spawn(async move {
        while let Some(msg) = rx_server.recv().await {
            if matches!(msg.union, Some(message::Union::TestDelay(_))) {
                let _ = kcp_server_echo.try_send_fast_input(&msg);
            }
        }
    });

    // Client collects echoed TestDelay RTTs strictly attributing scroll-window samples.
    let probes_rx = pending_probes.clone();
    let rtts_rx = scroll_vri1_rtts.clone();
    let recv_scroll_cnt = vri1_recv_scroll.clone();
    let vri1_rx_task = tokio::spawn(async move {
        while let Some(msg) = rx_client.recv().await {
            if let Some(message::Union::TestDelay(td)) = msg.union {
                let entry = probes_rx
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .remove(&td.time);
                if let Some((sent_at, in_scroll)) = entry {
                    if in_scroll {
                        let rtt_ms =
                            Instant::now().saturating_duration_since(sent_at).as_secs_f64()
                                * 1000.0;
                        rtts_rx
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .push(rtt_ms);
                        recv_scroll_cnt.fetch_add(1, Ordering::Relaxed);
                    }
                }
            }
        }
    });

    // Client injects ~58.8 Hz (17ms coprime) mixed VRI1 traffic anchored to bench_t0.
    let kcp_client_tx = kcp_client.clone();
    let stop_tx = vri1_stop.clone();
    let probes_tx = pending_probes.clone();
    let sent_scroll_cnt = vri1_sent_scroll.clone();
    let vri1_tx_task = tokio::spawn(async move {
        let mut tick_idx: u64 = 0;
        let mut probe_id: i64 = 1;

        while !stop_tx.load(Ordering::Relaxed) {
            let target = bench_t0 + Duration::from_micros(tick_idx * VRI1_INTERVAL_US);
            time::sleep_until(TokioInstant::from_std(target)).await;
            if stop_tx.load(Ordering::Relaxed) {
                break;
            }
            let now = Instant::now();
            let elapsed_us = now.saturating_duration_since(bench_t0).as_micros() as u64;
            let in_scroll =
                elapsed_us >= scroll_window_start_us && elapsed_us < scroll_window_end_us;

            let id = probe_id;
            probe_id += 1;
            probes_tx
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .insert(id, (now, in_scroll));

            let mut td_msg = Message::new();
            td_msg.set_test_delay(TestDelay {
                time: id,
                last_delay: 0,
                ..Default::default()
            });
            if kcp_client_tx.try_send_fast_input(&td_msg).is_some() {
                if in_scroll {
                    sent_scroll_cnt.fetch_add(1, Ordering::Relaxed);
                }
            } else {
                probes_tx
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .remove(&id);
            }

            let mut mouse_msg = Message::new();
            mouse_msg.set_mouse_event(MouseEvent {
                mask: crate::common::input::MOUSE_TYPE_MOVE,
                x: ((tick_idx * 13) % 2560) as i32,
                y: ((tick_idx * 7) % 1600) as i32,
                ..Default::default()
            });
            let _ = kcp_client_tx.try_send_fast_input(&mouse_msg);

            if tick_idx % 6 == 0 {
                let mut key_msg = Message::new();
                key_msg.set_key_event(KeyEvent {
                    down: (tick_idx / 6) % 2 == 0,
                    press: false,
                    ..Default::default()
                });
                let _ = kcp_client_tx.try_send_fast_input(&key_msg);
            }
            tick_idx += 1;
        }
    });

    // Server 60 fps video producer anchored to bench_t0 -> unbounded channel -> KCP sender so
    // backpressure shows up directly in end-to-end `recv_at - gen_at` latency.
    let (frame_tx, mut frame_rx) = mpsc::unbounded_channel::<Bytes>();
    let workload_owned = workload.to_vec();
    let expected_frames = workload_owned.len();
    let frames_sent_total = expected_frames as u64;
    let video_payload_bytes_sent: u64 = workload_owned.iter().map(|f| f.size_bytes as u64).sum();
    let gen_done = Arc::new(AtomicBool::new(false));
    let gen_done_flag = gen_done.clone();
    let gen_offsets_us: Arc<Mutex<Vec<Option<u64>>>> =
        Arc::new(Mutex::new(vec![None; expected_frames]));
    let gen_offsets_tx = gen_offsets_us.clone();

    let producer_task = tokio::spawn(async move {
        for (idx, spec) in workload_owned.into_iter().enumerate() {
            let target = bench_t0 + Duration::from_micros((idx as u64) * FRAME_INTERVAL_US);
            time::sleep_until(TokioInstant::from_std(target)).await;
            let gen_offset_us = Instant::now()
                .saturating_duration_since(bench_t0)
                .as_micros() as u64;
            if let Some(slot) = gen_offsets_tx
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .get_mut(spec.frame_id as usize)
            {
                *slot = Some(gen_offset_us);
            }
            let payload = encode_frame_payload(spec, gen_offset_us);
            if frame_tx.send(payload).is_err() {
                break;
            }
        }
        gen_done_flag.store(true, Ordering::Release);
    });

    let kcp_server_video = kcp_server.clone();
    let sender_task = tokio::spawn(async move {
        let mut frame_idx: usize = 0;
        while let Some(frame) = frame_rx.recv().await {
            let is_key = frame_idx == 0 || frame_idx == 240 || frame_idx == 270;
            while !kcp_server_video.try_send_raw_video_frame(0, is_key, frame.clone()) {
                time::sleep(Duration::from_millis(1)).await;
            }
            frame_idx += 1;
        }
        stream_server
    });

    // Receiver reads all frames up to bounded drain deadline.
    let nominal_duration =
        Duration::from_micros(FRAME_INTERVAL_US.saturating_mul(expected_frames as u64));
    let mut hard_deadline = bench_t0 + nominal_duration + drain_timeout;
    let mut drain_deadline_armed = false;

    let mut frame_latencies_ms = Vec::with_capacity(expected_frames);
    let mut inter_arrival_gaps_ms = Vec::with_capacity(expected_frames);
    let mut received_frame_ids = vec![false; expected_frames];
    let mut prev_recv_at: Option<Instant> = None;
    let mut last_recv_at: Option<Instant> = None;
    let mut frames_received: u64 = 0;
    let mut video_payload_bytes_received: u64 = 0;

    while (frames_received as usize) < expected_frames {
        let now = Instant::now();
        if !drain_deadline_armed && gen_done.load(Ordering::Acquire) {
            drain_deadline_armed = true;
            hard_deadline = (now + drain_timeout).min(hard_deadline);
        }
        if now >= hard_deadline {
            break;
        }
        let wait_ms = hard_deadline
            .saturating_duration_since(now)
            .as_millis()
            .clamp(1, 500) as u64;
        match time::timeout(Duration::from_millis(wait_ms), video_rx_client.recv()).await {
            Ok(Some(VideoChannelInbound::Raw { payload: buf, .. })) => {
                let recv_at = Instant::now();
                let Some((frame_id, _phase, gen_offset_us)) = decode_frame_header(&buf) else {
                    continue;
                };
                if let Some(slot) = received_frame_ids.get_mut(frame_id as usize) {
                    *slot = true;
                }
                let gen_at = bench_t0 + Duration::from_micros(gen_offset_us);
                let latency_ms =
                    recv_at.saturating_duration_since(gen_at).as_secs_f64() * 1000.0;
                frame_latencies_ms.push(latency_ms);
                if let Some(prev) = prev_recv_at {
                    let gap_ms = recv_at.saturating_duration_since(prev).as_secs_f64() * 1000.0;
                    inter_arrival_gaps_ms.push(gap_ms);
                }
                prev_recv_at = Some(recv_at);
                last_recv_at = Some(recv_at);
                frames_received += 1;
                video_payload_bytes_received += buf.len() as u64;
            }
            Ok(Some(_)) => continue,
            Ok(None) => break,
            Err(_) => continue,
        }
    }
    let end_at = Instant::now();

    // Freeze the video/FEC/wire accounting window strictly at `end_at` before settling VRI1 echoes.
    producer_task.abort();
    sender_task.abort();
    vri1_stop.store(true, Ordering::Relaxed);

    let wire_bytes_downlink = proxy.counters.wire_bytes_downlink.load(Ordering::Relaxed);
    let wire_bytes_uplink = proxy.counters.wire_bytes_uplink.load(Ordering::Relaxed);
    let dropped_random_or_ge_packets = proxy
        .counters
        .dropped_random_or_ge_packets
        .load(Ordering::Relaxed);
    let dropped_queue_tail_packets = proxy
        .counters
        .dropped_queue_tail_packets
        .load(Ordering::Relaxed);
    let fec_stats = kcp_client.take_interval_fec_stats();
    let fec_recovered_total = fec_stats
        .fec_recovered_total
        .saturating_sub(fec_recovered_base);

    let settle_ms = (profile.base_rtt_ms as u64 + 60).min(300);
    time::sleep(Duration::from_millis(settle_ms)).await;

    let wire_bytes_vri1 = proxy.counters.wire_bytes_vri1.load(Ordering::Relaxed);
    vri1_tx_task.abort();
    vri1_rx_task.abort();
    vri1_echo_task.abort();
    proxy.shutdown();
    drop(stream_client);
    drop(kcp_client);
    drop(kcp_server);

    let wire_bytes_total = wire_bytes_downlink
        .saturating_add(wire_bytes_uplink)
        .saturating_add(wire_bytes_vri1);

    let recorded_gen_offsets = gen_offsets_us
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    let transfer_secs = apply_partial_delivery_censoring(
        bench_t0,
        end_at,
        expected_frames,
        &recorded_gen_offsets,
        &received_frame_ids,
        last_recv_at,
        &mut frame_latencies_ms,
        &mut inter_arrival_gaps_ms,
    );
    let frame_latency_ms = summarize_latencies(&frame_latencies_ms);
    let (hitch_gt50ms_pct, hitch_gt150ms_pct, max_freeze_ms) =
        summarize_hitches(&inter_arrival_gaps_ms);
    let goodput_mbps = compute_goodput_mbps(video_payload_bytes_received, transfer_secs);
    let wire_to_video_ratio =
        compute_wire_to_video_ratio(wire_bytes_downlink, video_payload_bytes_received);

    let vri1_summary = {
        let rtts = scroll_vri1_rtts
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        summarize_latencies_opt(&rtts)
    };
    let vri1_p99_ms = vri1_summary.as_ref().map(|s| s.p99);
    let vri1_p50_ms = vri1_summary.as_ref().map(|s| s.p50);

    let trial_dispersion = L1TrialDispersion {
        frame_latency_p99_ms: L1MetricRange {
            min: frame_latency_ms.p99,
            max: frame_latency_ms.p99,
        },
        max_freeze_ms: L1MetricRange {
            min: max_freeze_ms,
            max: max_freeze_ms,
        },
        wire_to_video_ratio: wire_to_video_ratio.map(|v| L1MetricRange { min: v, max: v }),
        vri1_p99_ms: vri1_p99_ms.map(|v| L1MetricRange { min: v, max: v }),
        frames_received_min: frames_received,
        frames_received_max: frames_received,
    };

    L1ProfileReport {
        profile_id: profile.id.to_owned(),
        trials: 1,
        config: profile.to_config_snapshot(),
        frame_latency_ms,
        hitch_gt50ms_pct,
        hitch_gt150ms_pct,
        max_freeze_ms,
        goodput_mbps,
        wire_to_video_ratio,
        vri1_p99_ms,
        vri1_p50_ms,
        vri1_sent: vri1_sent_scroll.load(Ordering::Relaxed),
        vri1_received: vri1_recv_scroll.load(Ordering::Relaxed),
        frames_sent: frames_sent_total,
        frames_received,
        video_payload_bytes_sent,
        video_payload_bytes_received,
        wire_bytes_downlink,
        wire_bytes_uplink,
        wire_bytes_vri1,
        wire_bytes_total,
        dropped_random_or_ge_packets,
        dropped_queue_tail_packets,
        fec_recovered_total,
        fec_mode_final: fec_stats.fec_mode,
        trial_dispersion,
    }
}

fn build_report(
    seed: u64,
    trials: u32,
    profiles: BTreeMap<String, L1ProfileReport>,
) -> L1BenchmarkReport {
    L1BenchmarkReport {
        schema_version: L1_SCHEMA_VERSION,
        layer: "l1_transport".to_owned(),
        seed,
        trials,
        kcp_profile: "VibeP2p".to_owned(),
        fec_enabled: true,
        fast_input_enabled: true,
        profiles,
    }
}

#[test]
fn l1_sim_link_shallow_queue_tail_drop_and_drain() {
    let profile = SimProfile {
        id: "P2_ScrollBurst",
        seed_tag: 3,
        base_rtt_ms: 110,
        jitter_ms: 0,
        bandwidth_mbps: 12.0,
        queue_bytes: 48 * 1024,
        loss_model: LossModel::None,
    };
    let t0 = Instant::now();
    let mut link = SimLink::new(&profile, derive_sub_seed(L1_DEFAULT_SEED, 100), t0);

    // Push a 204 KB burst (170 x 1200B) instantaneously at t0 into 12 Mbps / 48 KB queue.
    const PKT_LEN: usize = 1200;
    const TOTAL_PKTS: usize = 170;
    let mut accepted = 0usize;
    let mut last_delivery = t0;
    for _ in 0..TOTAL_PKTS {
        match link.enqueue_at(t0, PKT_LEN) {
            EnqueueOutcome::DeliverAt(d) => {
                accepted += 1;
                assert!(d >= last_delivery, "delivery timestamps must stay monotonic");
                last_delivery = d;
            }
            EnqueueOutcome::DroppedQueueTail => {}
            EnqueueOutcome::DroppedLinkLoss => panic!("unexpected link loss when LossModel::None"),
        }
        assert!(
            link.queued_bytes <= profile.queue_bytes,
            "queued_bytes {} exceeded shallow queue cap {}",
            link.queued_bytes,
            profile.queue_bytes
        );
    }

    // 48 * 1024 / 1200 = 40.96 -> exactly 40 packets fit, 130 tail-dropped.
    assert_eq!(accepted, 40);
    assert_eq!(link.dropped_queue_tail_packets, 130);
    assert_eq!(link.queued_bytes, 48_000);

    // 48,000 B at 12 Mbps (1,500,000 B/s) = 32 ms serialization + 55 ms one-way prop = 87 ms.
    let expected_ms = 32.0 + 55.0;
    let actual_ms = last_delivery.saturating_duration_since(t0).as_secs_f64() * 1000.0;
    assert!(
        (actual_ms - expected_ms).abs() < 0.05,
        "expected last delivery at {expected_ms}ms, got {actual_ms}ms"
    );

    // Halfway through drain (16 ms -> 24,000 B drained, 24,000 B still queued).
    let mid_queued = link.queued_bytes_at(t0 + Duration::from_millis(16));
    assert_eq!(mid_queued, 24_000);

    // Full drain at 32 ms -> queue empties cleanly and accepts a new packet.
    assert_eq!(link.queued_bytes_at(t0 + Duration::from_millis(32)), 0);
    assert!(matches!(
        link.enqueue_at(t0 + Duration::from_millis(32), PKT_LEN),
        EnqueueOutcome::DeliverAt(_)
    ));

    // Empty queue allows a single packet even if pkt_len > queue_bytes.
    let tiny_q = SimProfile {
        queue_bytes: 512,
        ..profile
    };
    let mut tiny_link = SimLink::new(&tiny_q, derive_sub_seed(L1_DEFAULT_SEED, 101), t0);
    assert!(matches!(
        tiny_link.enqueue_at(t0, 1200),
        EnqueueOutcome::DeliverAt(_)
    ));
    assert_eq!(
        tiny_link.enqueue_at(t0, 1200),
        EnqueueOutcome::DroppedQueueTail
    );
}

#[test]
fn l1_gilbert_elliott_burst_loss_is_deterministic_and_bounded() {
    let profile = SimProfile {
        id: "P2_ScrollBurst",
        seed_tag: 3,
        base_rtt_ms: 110,
        jitter_ms: 20,
        bandwidth_mbps: 1000.0,
        queue_bytes: 64 * 1024 * 1024,
        loss_model: LossModel::GilbertElliott {
            target_rate: 0.02,
            min_burst: 2,
            max_burst: 4,
        },
    };
    let t0 = Instant::now();
    let seed = derive_sub_seed(L1_DEFAULT_SEED, 31);
    let mut link_a = SimLink::new(&profile, seed, t0);
    let mut link_b = SimLink::new(&profile, seed, t0);

    const N: usize = 100_000;
    let mut drops_a = Vec::with_capacity(N);
    let mut drops_b = Vec::with_capacity(N);
    for i in 0..N {
        let ts = t0 + Duration::from_millis(i as u64);
        drops_a.push(matches!(
            link_a.enqueue_at(ts, 1000),
            EnqueueOutcome::DroppedLinkLoss
        ));
        drops_b.push(matches!(
            link_b.enqueue_at(ts, 1000),
            EnqueueOutcome::DroppedLinkLoss
        ));
    }

    assert_eq!(drops_a, drops_b, "Gilbert-Elliott must be bit-exact deterministic");
    assert_eq!(link_a.dropped_queue_tail_packets, 0);

    let mut total_dropped = 0usize;
    let mut burst_count = 0usize;
    let mut run_len = 0u32;
    for (idx, &dropped) in drops_a.iter().enumerate() {
        if dropped {
            total_dropped += 1;
            run_len += 1;
        } else if run_len > 0 {
            assert!(
                (2..=4).contains(&run_len),
                "observed burst length {run_len} outside 2..=4 at packet {idx}"
            );
            burst_count += 1;
            run_len = 0;
        }
    }
    if run_len > 0 {
        // Final packet could truncate a burst right at N-1; check it never exceeds max_burst.
        assert!(
            run_len <= 4,
            "trailing burst length {run_len} exceeded max_burst 4"
        );
    }

    let empirical_rate = total_dropped as f64 / N as f64;
    assert!(burst_count > 400, "expected hundreds of bursts, got {burst_count}");
    assert!(
        (0.017..=0.023).contains(&empirical_rate),
        "expected empirical loss rate in 1.7%..=2.3%, got {:.4}%",
        empirical_rate * 100.0
    );
}

#[test]
fn l1_metrics_percentiles_and_wire_ratio_math() {
    // Empty/zero-sample safety: fail-closed None for Option helpers, finite 0.0 for summary.
    assert_eq!(summarize_latencies_opt(&[]), None);
    assert_eq!(summarize_latencies_opt(&[f64::NAN, f64::INFINITY]), None);
    let empty_lat = summarize_latencies(&[]);
    assert_eq!(
        empty_lat,
        L1LatencySummary {
            p50: 0.0,
            p95: 0.0,
            p99: 0.0,
            max: 0.0
        }
    );
    assert_eq!(summarize_hitches(&[]), (0.0, 0.0, 0.0));
    assert_eq!(compute_wire_to_video_ratio(10_000, 0), None);
    assert_eq!(compute_goodput_mbps(0, 1.0), 0.0);
    assert_eq!(compute_goodput_mbps(1_000_000, 0.0), 0.0);

    // Known percentiles on 1..=100 (unsorted input).
    let mut samples: Vec<f64> = (1..=100).rev().map(|v| v as f64).collect();
    samples.push(f64::NAN);
    let summary = summarize_latencies(&samples);
    assert_eq!(summary.p50, 50.5);
    assert_eq!(summary.p95, 95.05);
    assert_eq!(summary.p99, 99.01);
    assert_eq!(summary.max, 100.0);
    assert_eq!(summarize_latencies_opt(&samples), Some(summary));

    // Hitches: 10 gaps -> 3 > 50ms (30%), 1 > 150ms (10%), max_freeze = 210.5ms.
    let gaps = [16.0, 16.5, 17.0, 50.0, 50.1, 16.0, 95.0, 16.0, 210.5, 15.5];
    let (gt50, gt150, max_freeze) = summarize_hitches(&gaps);
    assert_eq!(gt50, 30.0);
    assert_eq!(gt150, 10.0);
    assert_eq!(max_freeze, 210.5);

    // Wire-to-video ratio & goodput.
    assert_eq!(compute_wire_to_video_ratio(1_150_000, 1_000_000), Some(1.15));
    assert_eq!(compute_goodput_mbps(1_500_000, 1.0), 12.0);
}

#[test]
fn l1_vri1_interval_is_coprime_with_frame_interval_and_sweeps_all_phases() {
    fn gcd(mut a: u64, mut b: u64) -> u64 {
        while b != 0 {
            let r = a % b;
            a = b;
            b = r;
        }
        a
    }

    assert_eq!(
        gcd(FRAME_INTERVAL_US, VRI1_INTERVAL_US),
        1,
        "VRI1_INTERVAL_US ({VRI1_INTERVAL_US}) and FRAME_INTERVAL_US ({FRAME_INTERVAL_US}) must be coprime"
    );

    // Count phase hits across all 1ms buckets of [0, 16.667ms) during the 3s scroll window.
    let bucket_count = ((FRAME_INTERVAL_US + 999) / 1000) as usize;
    assert_eq!(bucket_count, 17);
    let mut buckets = vec![0u32; bucket_count];
    let mut scroll_ticks = 0u32;

    let mut tick_idx: u64 = 0;
    loop {
        let t_us = tick_idx * VRI1_INTERVAL_US;
        if t_us >= FULL_SCROLL_END_US {
            break;
        }
        if t_us >= FULL_SCROLL_START_US {
            let phase_us = t_us % FRAME_INTERVAL_US;
            let bucket = (phase_us / 1000) as usize;
            buckets[bucket] += 1;
            scroll_ticks += 1;
        }
        tick_idx += 1;
    }

    assert!(
        scroll_ticks >= 175,
        "expected ~176 VRI1 ticks in 3s scroll window, got {scroll_ticks}"
    );
    for (ms, &count) in buckets.iter().enumerate() {
        assert!(
            count >= 3,
            "1ms phase bucket [{ms}ms, {}ms) had only {count} samples (< 3); buckets={buckets:?}",
            ms + 1
        );
    }
}

#[test]
fn l1_aggregate_trials_computes_median_dispersion_and_fails_closed_on_none() {
    let base_cfg = canonical_profiles()[1].to_config_snapshot();
    let make_trial = |p50: f64,
                      p95: f64,
                      p99: f64,
                      max: f64,
                      freeze: f64,
                      ratio: Option<f64>,
                      vri1_p99: Option<f64>,
                      vri1_p50: Option<f64>,
                      frames_rx: u64,
                      fec_mode: &str| L1ProfileReport {
        profile_id: "P1_CrossNetGood".to_owned(),
        trials: 1,
        config: base_cfg.clone(),
        frame_latency_ms: L1LatencySummary { p50, p95, p99, max },
        hitch_gt50ms_pct: 1.5,
        hitch_gt150ms_pct: 0.2,
        max_freeze_ms: freeze,
        goodput_mbps: 11.2,
        wire_to_video_ratio: ratio,
        vri1_p99_ms: vri1_p99,
        vri1_p50_ms: vri1_p50,
        vri1_sent: 176,
        vri1_received: 175,
        frames_sent: 360,
        frames_received: frames_rx,
        video_payload_bytes_sent: 8_000_000,
        video_payload_bytes_received: 8_000_000,
        wire_bytes_downlink: 9_000_000,
        wire_bytes_uplink: 200_000,
        wire_bytes_vri1: 30_000,
        wire_bytes_total: 9_230_000,
        dropped_random_or_ge_packets: 40,
        dropped_queue_tail_packets: 10,
        fec_recovered_total: 12,
        fec_mode_final: fec_mode.to_owned(),
        trial_dispersion: L1TrialDispersion {
            frame_latency_p99_ms: L1MetricRange { min: p99, max: p99 },
            max_freeze_ms: L1MetricRange {
                min: freeze,
                max: freeze,
            },
            wire_to_video_ratio: ratio.map(|v| L1MetricRange { min: v, max: v }),
            vri1_p99_ms: vri1_p99.map(|v| L1MetricRange { min: v, max: v }),
            frames_received_min: frames_rx,
            frames_received_max: frames_rx,
        },
    };

    let t0 = make_trial(
        60.0,
        120.0,
        180.0,
        240.0,
        95.0,
        Some(1.12),
        Some(78.0),
        Some(71.0),
        360,
        "off",
    );
    let t1 = make_trial(
        50.0,
        100.0,
        150.0,
        210.0,
        80.0,
        Some(1.08),
        Some(74.0),
        Some(69.0),
        358,
        "low",
    );
    let t2 = make_trial(
        70.0,
        140.0,
        210.0,
        290.0,
        120.0,
        Some(1.18),
        Some(84.0),
        Some(73.0),
        355,
        "high",
    );

    let agg = aggregate_profile_trials(&[t0.clone(), t1.clone(), t2.clone()]);
    assert_eq!(agg.trials, 3);
    assert_eq!(agg.frame_latency_ms.p50, 60.0);
    assert_eq!(agg.frame_latency_ms.p95, 120.0);
    assert_eq!(agg.frame_latency_ms.p99, 180.0);
    assert_eq!(agg.frame_latency_ms.max, 240.0);
    assert_eq!(agg.max_freeze_ms, 95.0);
    assert_eq!(agg.wire_to_video_ratio, Some(1.12));
    assert_eq!(agg.vri1_p99_ms, Some(78.0));
    assert_eq!(agg.vri1_p50_ms, Some(71.0));
    assert_eq!(agg.frames_received, 358);
    assert_eq!(agg.fec_mode_final, "off");
    assert_eq!(
        agg.trial_dispersion,
        L1TrialDispersion {
            frame_latency_p99_ms: L1MetricRange {
                min: 150.0,
                max: 210.0,
            },
            max_freeze_ms: L1MetricRange {
                min: 80.0,
                max: 120.0,
            },
            wire_to_video_ratio: Some(L1MetricRange {
                min: 1.08,
                max: 1.18,
            }),
            vri1_p99_ms: Some(L1MetricRange {
                min: 74.0,
                max: 84.0,
            }),
            frames_received_min: 355,
            frames_received_max: 360,
        }
    );

    // Fail-closed: if ANY trial has vri1_p99_ms == None, aggregated median & dispersion are None.
    let mut t1_no_vri1 = t1.clone();
    t1_no_vri1.vri1_p99_ms = None;
    let agg_no_vri1 = aggregate_profile_trials(&[t0.clone(), t1_no_vri1, t2.clone()]);
    assert_eq!(agg_no_vri1.vri1_p99_ms, None);
    assert_eq!(agg_no_vri1.trial_dispersion.vri1_p99_ms, None);
    assert_eq!(agg_no_vri1.wire_to_video_ratio, Some(1.12));

    // Fail-closed: if ANY trial has wire_to_video_ratio == None, aggregated median & dispersion are None.
    let mut t2_no_ratio = t2;
    t2_no_ratio.wire_to_video_ratio = None;
    let agg_no_ratio = aggregate_profile_trials(&[t0, t1, t2_no_ratio]);
    assert_eq!(agg_no_ratio.wire_to_video_ratio, None);
    assert_eq!(agg_no_ratio.trial_dispersion.wire_to_video_ratio, None);
    assert_eq!(agg_no_ratio.vri1_p99_ms, Some(78.0));
}

#[test]
fn l1_partial_delivery_censoring_preserves_monotonicity_and_tail_freeze() {
    let t0 = Instant::now();
    let end_at = t0 + Duration::from_secs(18);
    let expected = 360usize;
    let gen_offsets: Vec<Option<u64>> = (0..expected)
        .map(|i| Some((i as u64) * FRAME_INTERVAL_US))
        .collect();

    // Helper: simulate delivering the first `delivered` frames cleanly up to `last_recv_secs`,
    // then stalling until `end_at` (18s).
    let run_case = |delivered: usize, last_recv_secs: f64| {
        let mut received = vec![false; expected];
        let mut lats = Vec::with_capacity(expected);
        let mut gaps = Vec::with_capacity(expected);
        for i in 0..delivered {
            received[i] = true;
            // Delivered frames arrived with modest growing latency (50..=8000ms).
            lats.push(50.0 + (i as f64) * 20.0);
            if i > 0 {
                gaps.push(25.0);
            }
        }
        let last_recv = (delivered > 0).then(|| t0 + Duration::from_secs_f64(last_recv_secs));
        let transfer_secs = apply_partial_delivery_censoring(
            t0,
            end_at,
            expected,
            &gen_offsets,
            &received,
            last_recv,
            &mut lats,
            &mut gaps,
        );
        (
            summarize_latencies(&lats),
            summarize_hitches(&gaps),
            transfer_secs,
        )
    };

    // 1. Full delivery: no censoring, transfer_secs stays at last_recv_secs (6.2s).
    let (lat_full, (_, _, freeze_full), secs_full) = run_case(360, 6.2);
    assert!((secs_full - 6.2).abs() < 0.01);
    assert_eq!(freeze_full, 25.0);

    // 2. Partial delivery (345/360 vs 224/360 vs 100/360 vs 0/360):
    //    Fewer delivered frames MUST monotonically increase P99 and capture trailing freeze!
    let (lat_345, (_, _, freeze_345), secs_345) = run_case(345, 16.0);
    let (lat_224, (_, _, freeze_224), secs_224) = run_case(224, 14.0);
    let (lat_100, (_, _, freeze_100), secs_100) = run_case(100, 8.0);
    let (lat_zero, (gt50_zero, gt150_zero, freeze_zero), secs_zero) = run_case(0, 0.0);

    assert!((secs_345 - 18.0).abs() < 0.01);
    assert!((secs_224 - 18.0).abs() < 0.01);
    assert!((secs_100 - 18.0).abs() < 0.01);
    assert!((secs_zero - 18.0).abs() < 0.01);

    // Trailing blackout freeze accurately captured: 2s, 4s, 10s, 18s.
    assert!((freeze_345 - 2000.0).abs() < 5.0);
    assert!((freeze_224 - 4000.0).abs() < 5.0);
    assert!((freeze_100 - 10_000.0).abs() < 5.0);
    assert!((freeze_zero - 18_000.0).abs() < 5.0);
    assert_eq!(gt50_zero, 100.0);
    assert_eq!(gt150_zero, 100.0);

    // Strict monotonicity of P99 as delivery worsens (eliminating survivor-bias inversion).
    assert!(
        lat_full.p99 < lat_345.p99
            && lat_345.p99 < lat_224.p99
            && lat_224.p99 < lat_100.p99
            && lat_100.p99 < lat_zero.p99,
        "expected strict P99 monotonicity: full={} < 345={} < 224={} < 100={} < 0={}",
        lat_full.p99,
        lat_345.p99,
        lat_224.p99,
        lat_100.p99,
        lat_zero.p99
    );
}

#[test]
fn l1_workload_generator_covers_static_scroll_and_idr_phases() {
    let w1 = generate_canonical_workload(L1_DEFAULT_SEED);
    let w2 = generate_canonical_workload(L1_DEFAULT_SEED);
    assert_eq!(w1, w2, "workload generation must be deterministic");
    assert_eq!(w1.len(), 360);

    // Phase 0: initial 180 KB IDR + 59 x 5 KB static P-frames.
    assert_eq!(w1[0].phase, 0);
    assert_eq!(w1[0].size_bytes, 180 * 1024);
    for f in &w1[1..60] {
        assert_eq!(f.phase, 0);
        assert_eq!(f.size_bytes, 5 * 1024);
    }

    // Phase 1: 3s scroll burst (180 frames), every 4th frame in 60..=120 KB, others 12..=20 KB.
    let mut scroll_bytes = 0usize;
    let mut large_sizes = Vec::new();
    for (offset, f) in w1[60..240].iter().enumerate() {
        assert_eq!(f.phase, 1);
        scroll_bytes += f.size_bytes;
        if offset % 4 == 0 {
            assert!(
                (60 * 1024..=120 * 1024).contains(&f.size_bytes),
                "large scroll frame {} size {} out of 60..=120 KB",
                f.frame_id,
                f.size_bytes
            );
            large_sizes.push(f.size_bytes);
        } else {
            assert!(
                (12 * 1024..=20 * 1024).contains(&f.size_bytes),
                "delta scroll frame {} size {} out of 12..=20 KB",
                f.frame_id,
                f.size_bytes
            );
        }
    }
    let min_large = *large_sizes.iter().min().unwrap();
    let max_large = *large_sizes.iter().max().unwrap();
    assert!(
        max_large > min_large,
        "large scroll frames should vary deterministically"
    );
    let scroll_mbps = (scroll_bytes as f64 * 8.0) / (3.0 * 1_000_000.0);
    assert!(
        (14.0..=19.0).contains(&scroll_mbps),
        "expected scroll-burst bitrate ~16.5 Mbps, got {scroll_mbps:.2} Mbps"
    );

    // Phase 2: 220 KB IDR scene cuts at 240 and 270, 5 KB elsewhere.
    for f in &w1[240..300] {
        assert_eq!(f.phase, 2);
        if f.frame_id == 240 || f.frame_id == 270 {
            assert_eq!(f.size_bytes, 220 * 1024);
        } else {
            assert_eq!(f.size_bytes, 5 * 1024);
        }
    }

    // Phase 3: 60 x 5 KB static cooldown.
    for f in &w1[300..360] {
        assert_eq!(f.phase, 3);
        assert_eq!(f.size_bytes, 5 * 1024);
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn l1_smoke_p0_lan_end_to_end_and_sanitized_json() {
    let p0 = canonical_profiles()
        .into_iter()
        .find(|p| p.id == "P0_LAN")
        .expect("P0_LAN profile");

    // Compact 24-frame workload (~0.4s) exercising initial IDR, scroll burst, and cooldown.
    let mut workload = Vec::with_capacity(24);
    for i in 0..24u32 {
        let (phase, size_bytes) = match i {
            0 => (0, 64 * 1024),
            1..=4 => (0, 5 * 1024),
            5..=18 => {
                if (i - 5) % 4 == 0 {
                    (1, 64 * 1024)
                } else {
                    (1, 14 * 1024)
                }
            }
            19 => (2, 80 * 1024),
            _ => (3, 5 * 1024),
        };
        workload.push(FrameSpec {
            frame_id: i,
            phase,
            size_bytes,
        });
    }

    let prof_report = run_profile(
        &p0,
        &workload,
        50_000,
        350_000,
        Duration::from_secs(4),
        L1_DEFAULT_SEED,
    )
    .await;

    assert_eq!(prof_report.trials, 1);
    assert_eq!(prof_report.frames_sent, 24);
    assert_eq!(prof_report.frames_received, 24);
    assert_eq!(
        prof_report.video_payload_bytes_received,
        prof_report.video_payload_bytes_sent
    );
    assert!(prof_report.vri1_sent > 0, "expected scroll-window VRI1 probes sent");
    assert!(
        prof_report.vri1_received > 0,
        "expected scroll-window VRI1 probes echoed"
    );
    assert!(
        prof_report.vri1_p99_ms.is_some(),
        "expected Some(vri1_p99_ms)"
    );
    assert!(
        prof_report.vri1_p50_ms.is_some(),
        "expected Some(vri1_p50_ms)"
    );
    let ratio = prof_report
        .wire_to_video_ratio
        .expect("expected Some(wire_to_video_ratio)");
    assert!(
        ratio >= 1.0,
        "wire_to_video_ratio {ratio} must be >= 1.0"
    );
    assert_eq!(
        prof_report.trial_dispersion.frame_latency_p99_ms.min,
        prof_report.frame_latency_ms.p99
    );
    assert_eq!(
        prof_report.trial_dispersion.frame_latency_p99_ms.max,
        prof_report.frame_latency_ms.p99
    );
    assert_eq!(prof_report.trial_dispersion.frames_received_min, 24);
    assert_eq!(prof_report.trial_dispersion.frames_received_max, 24);
    assert_eq!(
        prof_report.wire_bytes_total,
        prof_report.wire_bytes_downlink
            + prof_report.wire_bytes_uplink
            + prof_report.wire_bytes_vri1
    );
    assert!(prof_report.frame_latency_ms.p50 <= prof_report.frame_latency_ms.p95);
    assert!(prof_report.frame_latency_ms.p95 <= prof_report.frame_latency_ms.p99);
    assert!(prof_report.frame_latency_ms.p99 <= prof_report.frame_latency_ms.max);
    assert_eq!(prof_report.dropped_random_or_ge_packets, 0);
    assert_eq!(prof_report.dropped_queue_tail_packets, 0);

    let mut map = BTreeMap::new();
    map.insert(prof_report.profile_id.clone(), prof_report);
    let report = build_report(L1_DEFAULT_SEED, 1, map);

    let json = serde_json::to_string_pretty(&report).expect("serialize L1 JSON");
    let decoded: L1BenchmarkReport = serde_json::from_str(&json).expect("deserialize L1 JSON");
    assert_eq!(decoded, report);
    assert_eq!(decoded.schema_version, 1);
    assert_eq!(decoded.trials, 1);
    assert_eq!(decoded.layer, "l1_transport");
    assert_eq!(decoded.kcp_profile, "VibeP2p");

    // Sanitization check: zero host paths, emails, or non-loopback IP literals.
    for forbidden in ["/Users/", "/home/", "@", "192.168.", "172.", "10.0."] {
        assert!(
            !json.contains(forbidden),
            "sanitized L1 JSON must not contain {forbidden:?}"
        );
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "full L1 transport anti-regression benchmark; run with --release -- --ignored --nocapture"]
async fn bench_l1_transport_all_profiles() {
    let filter: Option<Vec<String>> = std::env::var("VR_BENCH_PROFILES")
        .ok()
        .map(|raw| {
            raw.split(',')
                .map(|s| s.trim().to_owned())
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>()
        })
        .filter(|v| !v.is_empty());

    let trials = parse_bench_trials();
    let workload = generate_canonical_workload(L1_DEFAULT_SEED);
    let mut results = BTreeMap::new();

    println!(
        "\n=== VibeRemote L1 Transport Benchmark (seed={L1_DEFAULT_SEED:#x}, trials={trials}, frames={}) ===",
        workload.len()
    );
    println!(
        "{:<18} {:>7} {:>8} {:>8} {:>8} {:>8} {:>7} {:>7} {:>8} {:>8} {:>9}",
        "Profile",
        "Rx/Tx",
        "P50ms",
        "P95ms",
        "P99ms",
        "Freeze",
        "H>50%",
        "Ratio",
        "Mbps",
        "VRI1p99",
        "FEC(rec)"
    );

    for profile in canonical_profiles() {
        if let Some(ref allow) = filter {
            if !allow.iter().any(|id| id == profile.id) {
                continue;
            }
        }
        let mut trial_reports = Vec::with_capacity(trials as usize);
        for trial_idx in 0..trials {
            let trial_seed = derive_sub_seed(
                L1_DEFAULT_SEED,
                (trial_idx as u64 + 1).wrapping_mul(0x9E37_79B9),
            );
            let single = run_profile(
                &profile,
                &workload,
                FULL_SCROLL_START_US,
                FULL_SCROLL_END_US,
                DEFAULT_DRAIN_TIMEOUT,
                trial_seed,
            )
            .await;
            assert!(
                single.vri1_sent > 0,
                "profile {} trial {} sent 0 scroll-window VRI1 probes",
                profile.id,
                trial_idx + 1
            );
            trial_reports.push(single);
        }

        let report = aggregate_profile_trials(&trial_reports);
        assert!(
            report.vri1_sent > 0,
            "profile {} aggregated vri1_sent must be > 0",
            report.profile_id
        );

        let ratio_str = report
            .wire_to_video_ratio
            .map_or_else(|| "N/A".to_owned(), |v| format!("{v:.3}"));
        let vri1_str = report
            .vri1_p99_ms
            .map_or_else(|| "N/A".to_owned(), |v| format!("{v:.2}"));

        println!(
            "{:<18} {:>3}/{:<3} {:>8.2} {:>8.2} {:>8.2} {:>8.2} {:>7.2} {:>7} {:>8.2} {:>8} {:>6}({})",
            report.profile_id,
            report.frames_received,
            report.frames_sent,
            report.frame_latency_ms.p50,
            report.frame_latency_ms.p95,
            report.frame_latency_ms.p99,
            report.max_freeze_ms,
            report.hitch_gt50ms_pct,
            ratio_str,
            report.goodput_mbps,
            vri1_str,
            report.fec_mode_final,
            report.fec_recovered_total,
        );
        results.insert(report.profile_id.clone(), report);
    }

    assert!(
        !results.is_empty(),
        "VR_BENCH_PROFILES matched zero canonical profiles"
    );

    let full_report = build_report(L1_DEFAULT_SEED, trials, results);
    let json = serde_json::to_string_pretty(&full_report).expect("serialize L1 report");

    if let Ok(out_path) = std::env::var("VR_BENCH_OUT") {
        let trimmed = out_path.trim();
        if !trimmed.is_empty() {
            let path = std::path::Path::new(trimmed);
            if let Some(parent) = path.parent() {
                if !parent.as_os_str().is_empty() {
                    std::fs::create_dir_all(parent).expect("create VR_BENCH_OUT parent dir");
                }
            }
            std::fs::write(path, &json).expect("write VR_BENCH_OUT json");
            println!("\nWrote L1 benchmark JSON ({} bytes).", json.len());
        }
    }
}
