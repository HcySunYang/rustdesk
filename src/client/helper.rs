use base::message_proto::{Message, VoiceCallRequest, VoiceCallResponse};
use hbb_common::get_time;
use scrap::CodecFormat;
use std::collections::HashMap;

#[derive(Debug, Default)]
pub struct QualityStatus {
    pub speed: Option<String>,
    pub fps: HashMap<usize, i32>,
    pub delay: Option<i32>,
    pub target_bitrate: Option<i32>,
    pub codec_format: Option<CodecFormat>,
    pub chroma: Option<String>,
    pub speed_bps: Option<u64>,
    pub rx_bytes_total: Option<u64>,
    pub tx_bytes_total: Option<u64>,
    pub frame_delay_ms: Option<u32>,
    pub packet_loss_pct: Option<f32>,
    pub p2p_upgrade_state: Option<String>,
    pub transport_direct: Option<bool>,
    pub transport_stream_type: Option<String>,
    pub qos_degraded: Option<bool>,
    pub qos_degraded_reason: Option<String>,
    pub active_relay_mode: Option<String>,
    pub capture_wait_p50_ms: Option<f32>,
    pub capture_wait_p95_ms: Option<f32>,
    pub encode_p50_ms: Option<f32>,
    pub encode_p95_ms: Option<f32>,
    pub tx_queue_p50_ms: Option<f32>,
    pub tx_queue_p95_ms: Option<f32>,
    pub net_rtt_p50_ms: Option<f32>,
    pub net_rtt_p95_ms: Option<f32>,
    pub decode_p50_ms: Option<f32>,
    pub decode_p95_ms: Option<f32>,
    pub render_interval_p50_ms: Option<f32>,
    pub render_interval_p95_ms: Option<f32>,
    pub render_interval_p99_ms: Option<f32>,
    pub render_interval_max_ms: Option<f32>,
    pub render_frames: Option<u32>,
    pub render_hitch_gt50ms: Option<u32>,
    pub render_hitch_gt150ms: Option<u32>,
    pub dropped_frames: Option<u32>,
    pub idr_frames: Option<u32>,
    pub fec_recovered_total: Option<u64>,
    pub render_pipeline: Option<&'static str>,
}

#[inline]
pub fn new_voice_call_request(is_connect: bool) -> Message {
    let mut req = VoiceCallRequest::new();
    req.is_connect = is_connect;
    req.req_timestamp = get_time();
    let mut msg = Message::new();
    msg.set_voice_call_request(req);
    msg
}

#[inline]
pub fn new_voice_call_response(request_timestamp: i64, accepted: bool) -> Message {
    let mut resp = VoiceCallResponse::new();
    resp.accepted = accepted;
    resp.req_timestamp = request_timestamp;
    resp.ack_timestamp = get_time();
    let mut msg = Message::new();
    msg.set_voice_call_response(resp);
    msg
}
