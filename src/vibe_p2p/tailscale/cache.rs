use base::config::keys;
use hbb_common::{
    base64::{engine::general_purpose::STANDARD as BASE64_STANDARD, Engine},
    config::LocalConfig,
    log,
};
use lazy_static::lazy_static;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    fmt,
    net::IpAddr,
    sync::Mutex as StdMutex,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use super::{
    config::DEFAULT_TAILSCALE_LISTEN_PORT,
    probe::{is_tailscale_ip, mask_tailscale_ip},
};
use crate::vibe_p2p::punch::ct_eq;

pub const MAX_CACHED_PEERS: usize = 256;
pub const MAX_PEER_TAILSCALE_IPS: usize = 8;
const CACHE_SCHEMA_VERSION: u8 = 1;
const MAX_PEER_ID_LEN: usize = 128;
const MAX_DEVICE_NAME_LEN: usize = 128;
const MAX_TS_NODE_ID_LEN: usize = 128;

lazy_static! {
    static ref GLOBAL_PEER_CACHE: TailscalePeerCache = TailscalePeerCache::load_from_local_config();
}

#[allow(dead_code)]
pub fn global_peer_cache() -> &'static TailscalePeerCache {
    &GLOBAL_PEER_CACHE
}

/// Computes the 64-bit SHA-256 short fingerprint of a 32-byte Ed25519 public key, formatted as
/// `XXXX-XXXX-XXXX-XXXX` (uppercase hex).
pub fn pk_fingerprint_short(pk: &[u8; 32]) -> String {
    let digest = Sha256::digest(pk);
    format!(
        "{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}",
        digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7]
    )
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TrustSource {
    RsPkVerified,
    TofuUserApproved,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TailscalePeerCacheEntry {
    pub peer_id: String,
    pub peer_sign_pk_b64: String,
    #[serde(default)]
    pub tailscale_ips: Vec<String>,
    #[serde(default = "default_listen_port")]
    pub listen_port: u16,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ts_node_id: Option<String>,
    #[serde(default)]
    pub device_name: String,
    pub trust_source: TrustSource,
    #[serde(default)]
    pub updated_at_ms: u64,
}

fn default_listen_port() -> u16 {
    DEFAULT_TAILSCALE_LISTEN_PORT
}

impl TailscalePeerCacheEntry {
    pub fn decode_sign_pk(&self) -> Option<[u8; 32]> {
        let raw = BASE64_STANDARD.decode(self.peer_sign_pk_b64.trim()).ok()?;
        let pk: [u8; 32] = raw.try_into().ok()?;
        if pk.iter().all(|&b| b == 0) {
            return None;
        }
        Some(pk)
    }

    #[allow(dead_code)]
    pub fn parsed_tailscale_ips(&self) -> Vec<IpAddr> {
        sanitize_tailscale_ip_strings(&self.tailscale_ips)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CacheUpsertOutcome {
    Inserted,
    Updated,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CacheUpsertError {
    UnsecuredSession,
    InvalidPeerId,
    InvalidPublicKey,
    PublicKeyChanged {
        peer_id: String,
        existing_fingerprint: String,
        candidate_fingerprint: String,
    },
}

impl fmt::Display for CacheUpsertError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsecuredSession => {
                write!(f, "refusing to cache Tailscale peer from unsecured session")
            }
            Self::InvalidPeerId => write!(f, "invalid peer_id for Tailscale peer cache"),
            Self::InvalidPublicKey => write!(f, "invalid Ed25519 public key for Tailscale cache"),
            Self::PublicKeyChanged {
                peer_id,
                existing_fingerprint,
                candidate_fingerprint,
            } => write!(
                f,
                "pinned public key changed for peer {peer_id} (existing={existing_fingerprint}, observed={candidate_fingerprint})"
            ),
        }
    }
}

impl std::error::Error for CacheUpsertError {}

#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyRotationPolicy {
    DenySilentOverwrite,
    ExplicitUserReapproval,
    AuthoritativeRsPk,
}

#[derive(Serialize, Deserialize)]
struct PersistedPeerCacheV1 {
    v: u8,
    peers: Vec<TailscalePeerCacheEntry>,
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::ZERO)
        .as_millis() as u64
}

fn is_valid_peer_id(peer_id: &str) -> bool {
    !peer_id.is_empty()
        && peer_id.len() <= MAX_PEER_ID_LEN
        && !peer_id.bytes().any(|b| b < 0x20 || b == 0x7f)
}

fn sanitize_text(raw: &str, max_len: usize) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    trimmed
        .chars()
        .filter(|c| !c.is_control())
        .take(max_len)
        .collect()
}

fn sanitize_tailscale_ips(ips: &[IpAddr]) -> Vec<String> {
    let mut seen: Vec<IpAddr> = Vec::with_capacity(ips.len().min(MAX_PEER_TAILSCALE_IPS));
    for &ip in ips {
        if !is_tailscale_ip(ip) {
            continue;
        }
        if !seen.contains(&ip) {
            seen.push(ip);
            if seen.len() >= MAX_PEER_TAILSCALE_IPS {
                break;
            }
        }
    }
    seen.into_iter().map(|ip| ip.to_string()).collect()
}

fn sanitize_tailscale_ip_strings(raw_ips: &[String]) -> Vec<IpAddr> {
    let mut seen: Vec<IpAddr> = Vec::with_capacity(raw_ips.len().min(MAX_PEER_TAILSCALE_IPS));
    for s in raw_ips {
        let Ok(ip) = s.trim().parse::<IpAddr>() else {
            continue;
        };
        if !is_tailscale_ip(ip) {
            continue;
        }
        if !seen.contains(&ip) {
            seen.push(ip);
            if seen.len() >= MAX_PEER_TAILSCALE_IPS {
                break;
            }
        }
    }
    seen
}

fn sanitize_entry(mut entry: TailscalePeerCacheEntry) -> Option<TailscalePeerCacheEntry> {
    let peer_id = entry.peer_id.trim().to_owned();
    if !is_valid_peer_id(&peer_id) {
        return None;
    }
    let pk = entry.decode_sign_pk()?;
    entry.peer_id = peer_id;
    entry.peer_sign_pk_b64 = BASE64_STANDARD.encode(pk);
    let parsed_ips = sanitize_tailscale_ip_strings(&entry.tailscale_ips);
    entry.tailscale_ips = parsed_ips.into_iter().map(|ip| ip.to_string()).collect();
    if entry.listen_port < 1024 {
        entry.listen_port = DEFAULT_TAILSCALE_LISTEN_PORT;
    }
    entry.device_name = sanitize_text(&entry.device_name, MAX_DEVICE_NAME_LEN);
    entry.ts_node_id = entry
        .ts_node_id
        .as_deref()
        .map(|s| sanitize_text(s, MAX_TS_NODE_ID_LEN))
        .filter(|s| !s.is_empty());
    Some(entry)
}

fn parse_persisted_entries(raw: &str) -> HashMap<String, TailscalePeerCacheEntry> {
    if raw.trim().is_empty() {
        return HashMap::new();
    }
    let entries_vec: Vec<TailscalePeerCacheEntry> =
        if let Ok(v1) = serde_json::from_str::<PersistedPeerCacheV1>(raw) {
            v1.peers
        } else if let Ok(list) = serde_json::from_str::<Vec<TailscalePeerCacheEntry>>(raw) {
            list
        } else {
            log::warn!("tailscale peer cache JSON invalid, starting with empty cache");
            return HashMap::new();
        };

    let mut clean: Vec<TailscalePeerCacheEntry> =
        entries_vec.into_iter().filter_map(sanitize_entry).collect();
    // Keep newest entries if persisted file exceeded MAX_CACHED_PEERS.
    clean.sort_by(|a, b| {
        b.updated_at_ms
            .cmp(&a.updated_at_ms)
            .then_with(|| a.peer_id.cmp(&b.peer_id))
    });
    let mut map = HashMap::with_capacity(clean.len().min(MAX_CACHED_PEERS));
    for entry in clean {
        if map.len() >= MAX_CACHED_PEERS {
            break;
        }
        map.entry(entry.peer_id.clone()).or_insert(entry);
    }
    map
}

fn serialize_entries(entries: &HashMap<String, TailscalePeerCacheEntry>) -> Option<String> {
    let mut peers: Vec<TailscalePeerCacheEntry> = entries.values().cloned().collect();
    peers.sort_by(|a, b| a.peer_id.cmp(&b.peer_id));
    let doc = PersistedPeerCacheV1 {
        v: CACHE_SCHEMA_VERSION,
        peers,
    };
    serde_json::to_string(&doc).ok()
}

pub struct TailscalePeerCache {
    entries: StdMutex<HashMap<String, TailscalePeerCacheEntry>>,
    persist_to_local_config: bool,
    persist_lock: StdMutex<()>,
}

impl TailscalePeerCache {
    #[allow(dead_code)]
    pub fn new_in_memory() -> Self {
        Self {
            entries: StdMutex::new(HashMap::new()),
            persist_to_local_config: false,
            persist_lock: StdMutex::new(()),
        }
    }

    pub fn load_from_local_config() -> Self {
        let raw = LocalConfig::get_option(keys::OPTION_VIBE_TAILSCALE_PEERS_JSON);
        let parsed = parse_persisted_entries(&raw);
        Self {
            entries: StdMutex::new(parsed),
            persist_to_local_config: true,
            persist_lock: StdMutex::new(()),
        }
    }

    fn persist_current_state(&self) {
        if !self.persist_to_local_config {
            return;
        }
        self.persist_current_state_with(|json| {
            LocalConfig::set_option(keys::OPTION_VIBE_TAILSCALE_PEERS_JSON.to_owned(), json);
        });
    }

    // Strict lock order: `persist_lock` -> `entries` -> serialize -> drop `entries` -> write,
    // preventing a slower writer from overwriting disk with a stale pre-mutation snapshot.
    fn persist_current_state_with<F: FnOnce(String)>(&self, writer: F) {
        let _persist_guard = self.persist_lock.lock().unwrap_or_else(|e| e.into_inner());
        let serialized = {
            let guard = self.entries.lock().unwrap_or_else(|e| e.into_inner());
            serialize_entries(&guard)
        };
        if let Some(json) = serialized {
            writer(json);
        }
    }

    pub fn get(&self, peer_id: &str) -> Option<TailscalePeerCacheEntry> {
        let key = peer_id.trim();
        if key.is_empty() {
            return None;
        }
        let guard = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        guard.get(key).cloned()
    }

    pub fn get_pinned_pk(&self, peer_id: &str) -> Option<[u8; 32]> {
        self.get(peer_id)?.decode_sign_pk()
    }

    #[allow(dead_code)]
    pub fn find_by_tailscale_ip(&self, ip: IpAddr) -> Option<TailscalePeerCacheEntry> {
        if !is_tailscale_ip(ip) {
            return None;
        }
        let needle = ip.to_string();
        let guard = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .values()
            .filter(|entry| entry.tailscale_ips.iter().any(|s| s == &needle))
            .max_by(|a, b| {
                a.updated_at_ms
                    .cmp(&b.updated_at_ms)
                    .then_with(|| a.peer_id.cmp(&b.peer_id))
            })
            .cloned()
    }

    #[allow(dead_code)]
    pub fn list_entries(&self) -> Vec<TailscalePeerCacheEntry> {
        let guard = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        let mut out: Vec<TailscalePeerCacheEntry> = guard.values().cloned().collect();
        out.sort_by(|a, b| {
            b.updated_at_ms
                .cmp(&a.updated_at_ms)
                .then_with(|| a.peer_id.cmp(&b.peer_id))
        });
        out
    }

    #[allow(clippy::too_many_arguments)]
    pub fn upsert_verified(
        &self,
        is_secured: bool,
        peer_id: &str,
        peer_sign_pk: &[u8; 32],
        tailscale_ips: &[IpAddr],
        listen_port: u16,
        ts_node_id: Option<&str>,
        device_name: &str,
        trust_source: TrustSource,
    ) -> Result<CacheUpsertOutcome, CacheUpsertError> {
        self.upsert_verified_with_policy(
            is_secured,
            peer_id,
            peer_sign_pk,
            tailscale_ips,
            listen_port,
            ts_node_id,
            device_name,
            trust_source,
            KeyRotationPolicy::DenySilentOverwrite,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub fn upsert_verified_with_policy(
        &self,
        is_secured: bool,
        peer_id: &str,
        peer_sign_pk: &[u8; 32],
        tailscale_ips: &[IpAddr],
        listen_port: u16,
        ts_node_id: Option<&str>,
        device_name: &str,
        trust_source: TrustSource,
        rotation: KeyRotationPolicy,
    ) -> Result<CacheUpsertOutcome, CacheUpsertError> {
        if !is_secured {
            return Err(CacheUpsertError::UnsecuredSession);
        }
        let clean_peer_id = peer_id.trim();
        if !is_valid_peer_id(clean_peer_id) {
            return Err(CacheUpsertError::InvalidPeerId);
        }
        if peer_sign_pk.iter().all(|&b| b == 0) {
            return Err(CacheUpsertError::InvalidPublicKey);
        }

        let clean_ips = sanitize_tailscale_ips(tailscale_ips);
        let clean_device_name = sanitize_text(device_name, MAX_DEVICE_NAME_LEN);
        let clean_node_id = ts_node_id
            .map(|s| sanitize_text(s, MAX_TS_NODE_ID_LEN))
            .filter(|s| !s.is_empty());
        let pk_b64 = BASE64_STANDARD.encode(peer_sign_pk);
        let ts_ms = now_ms();

        let outcome = {
            let mut guard = self.entries.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(existing) = guard.get(clean_peer_id) {
                let existing_pk = existing.decode_sign_pk();
                let same_pk = existing_pk
                    .as_ref()
                    .is_some_and(|old_pk| ct_eq(old_pk, peer_sign_pk));

                if !same_pk {
                    let allow_rotation = match rotation {
                        KeyRotationPolicy::DenySilentOverwrite => false,
                        KeyRotationPolicy::ExplicitUserReapproval => true,
                        KeyRotationPolicy::AuthoritativeRsPk => {
                            trust_source == TrustSource::RsPkVerified
                        }
                    };
                    if !allow_rotation {
                        let existing_fp = existing_pk
                            .as_ref()
                            .map(pk_fingerprint_short)
                            .unwrap_or_else(|| "INVALID".to_owned());
                        let candidate_fp = pk_fingerprint_short(peer_sign_pk);
                        return Err(CacheUpsertError::PublicKeyChanged {
                            peer_id: clean_peer_id.to_owned(),
                            existing_fingerprint: existing_fp,
                            candidate_fingerprint: candidate_fp,
                        });
                    }
                }

                let merged_ips = if clean_ips.is_empty() {
                    existing.tailscale_ips.clone()
                } else {
                    clean_ips
                };
                let merged_port = if listen_port >= 1024 {
                    listen_port
                } else if existing.listen_port >= 1024 {
                    existing.listen_port
                } else {
                    DEFAULT_TAILSCALE_LISTEN_PORT
                };
                let merged_node_id = clean_node_id.or_else(|| existing.ts_node_id.clone());
                let merged_device_name = if clean_device_name.is_empty() {
                    existing.device_name.clone()
                } else {
                    clean_device_name
                };
                // Never silently downgrade RsPkVerified to TofuUserApproved on same-key updates.
                let merged_trust = if same_pk && existing.trust_source == TrustSource::RsPkVerified
                {
                    TrustSource::RsPkVerified
                } else {
                    trust_source
                };

                let updated = TailscalePeerCacheEntry {
                    peer_id: clean_peer_id.to_owned(),
                    peer_sign_pk_b64: pk_b64,
                    tailscale_ips: merged_ips,
                    listen_port: merged_port,
                    ts_node_id: merged_node_id,
                    device_name: merged_device_name,
                    trust_source: merged_trust,
                    updated_at_ms: ts_ms.max(existing.updated_at_ms),
                };
                guard.insert(clean_peer_id.to_owned(), updated);
                CacheUpsertOutcome::Updated
            } else {
                while guard.len() >= MAX_CACHED_PEERS {
                    let oldest_key = guard
                        .iter()
                        .min_by(|(k1, v1), (k2, v2)| {
                            v1.updated_at_ms.cmp(&v2.updated_at_ms).then_with(|| k1.cmp(k2))
                        })
                        .map(|(k, _)| k.clone());
                    if let Some(k) = oldest_key {
                        guard.remove(&k);
                    } else {
                        break;
                    }
                }
                let final_port = if listen_port >= 1024 {
                    listen_port
                } else {
                    DEFAULT_TAILSCALE_LISTEN_PORT
                };
                let entry = TailscalePeerCacheEntry {
                    peer_id: clean_peer_id.to_owned(),
                    peer_sign_pk_b64: pk_b64,
                    tailscale_ips: clean_ips,
                    listen_port: final_port,
                    ts_node_id: clean_node_id,
                    device_name: clean_device_name,
                    trust_source,
                    updated_at_ms: ts_ms,
                };
                guard.insert(clean_peer_id.to_owned(), entry);
                CacheUpsertOutcome::Inserted
            }
        };

        self.persist_current_state();
        Ok(outcome)
    }

    #[allow(dead_code)]
    pub fn forget_peer(&self, peer_id: &str) -> bool {
        let key = peer_id.trim();
        if key.is_empty() {
            return false;
        }
        let removed = {
            let mut guard = self.entries.lock().unwrap_or_else(|e| e.into_inner());
            guard.remove(key).is_some()
        };
        if removed {
            self.persist_current_state();
        }
        removed
    }

    pub fn clear_all(&self) -> usize {
        let removed = {
            let mut guard = self.entries.lock().unwrap_or_else(|e| e.into_inner());
            let len = guard.len();
            guard.clear();
            len
        };
        if removed > 0 {
            self.persist_current_state();
        }
        removed
    }

    /// Exports a sanitized JSON view with all Tailscale IPs masked and raw public keys omitted
    /// (showing only the short SHA-256 fingerprint).
    #[allow(dead_code)]
    pub fn to_sanitized_json(&self) -> serde_json::Value {
        let entries = self.list_entries();
        let peers: Vec<serde_json::Value> = entries
            .into_iter()
            .map(|entry| {
                let fp = entry
                    .decode_sign_pk()
                    .as_ref()
                    .map(pk_fingerprint_short)
                    .unwrap_or_default();
                let masked_ips: Vec<String> = entry
                    .parsed_tailscale_ips()
                    .into_iter()
                    .map(mask_tailscale_ip)
                    .collect();
                serde_json::json!({
                    "peer_id": entry.peer_id,
                    "device_name": entry.device_name,
                    "pk_fingerprint": fp,
                    "tailscale_ips_masked": masked_ips,
                    "listen_port": entry.listen_port,
                    "trust_source": entry.trust_source,
                    "updated_at_ms": entry.updated_at_ms,
                })
            })
            .collect();
        serde_json::json!({
            "count": peers.len(),
            "peers": peers,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::{Ipv4Addr, Ipv6Addr};

    fn sample_pk(seed: u8) -> [u8; 32] {
        let mut pk = [0u8; 32];
        for (i, b) in pk.iter_mut().enumerate() {
            *b = seed.wrapping_add((i as u8).wrapping_mul(7)).max(1);
        }
        pk
    }

    #[test]
    fn pk_fingerprint_short_format_and_determinism() {
        let pk = sample_pk(0x11);
        let fp = pk_fingerprint_short(&pk);
        assert_eq!(fp.len(), 19);
        assert_eq!(fp.as_bytes()[4], b'-');
        assert_eq!(fp.as_bytes()[9], b'-');
        assert_eq!(fp.as_bytes()[14], b'-');
        assert!(fp
            .chars()
            .all(|c| c == '-' || matches!(c, '0'..='9' | 'A'..='F')));
        assert_eq!(fp, pk_fingerprint_short(&pk));
        assert_ne!(fp, pk_fingerprint_short(&sample_pk(0x22)));
    }

    #[test]
    fn cache_refuses_unsecured_and_invalid_inputs() {
        let cache = TailscalePeerCache::new_in_memory();
        let pk = sample_pk(0x10);
        let ts_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20));

        assert_eq!(
            cache.upsert_verified(
                false,
                "900000001",
                &pk,
                &[ts_ip],
                21120,
                None,
                "studio-mac",
                TrustSource::RsPkVerified,
            ),
            Err(CacheUpsertError::UnsecuredSession)
        );
        assert!(cache.get("900000001").is_none());

        assert_eq!(
            cache.upsert_verified(
                true,
                "   ",
                &pk,
                &[ts_ip],
                21120,
                None,
                "studio-mac",
                TrustSource::RsPkVerified,
            ),
            Err(CacheUpsertError::InvalidPeerId)
        );

        assert_eq!(
            cache.upsert_verified(
                true,
                "900000001",
                &[0u8; 32],
                &[ts_ip],
                21120,
                None,
                "studio-mac",
                TrustSource::RsPkVerified,
            ),
            Err(CacheUpsertError::InvalidPublicKey)
        );
    }

    #[test]
    fn cache_refuses_silent_pk_overwrite_and_preserves_existing_entry() {
        let cache = TailscalePeerCache::new_in_memory();
        let pk_old = sample_pk(0x31);
        let pk_new = sample_pk(0x79);
        let ip_old = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20));
        let ip_new = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 21));

        assert_eq!(
            cache.upsert_verified(
                true,
                "900000002",
                &pk_old,
                &[ip_old, IpAddr::V4(Ipv4Addr::new(192, 168, 1, 10))],
                21120,
                Some("node-1"),
                "work-mac",
                TrustSource::RsPkVerified,
            ),
            Ok(CacheUpsertOutcome::Inserted)
        );

        // Non-Tailscale IP must have been filtered out.
        let stored = cache.get("900000002").expect("peer should exist");
        assert_eq!(stored.tailscale_ips, vec!["100.64.0.20".to_owned()]);
        assert_eq!(cache.get_pinned_pk("900000002"), Some(pk_old));
        assert_eq!(
            cache.find_by_tailscale_ip(ip_old).map(|e| e.peer_id),
            Some("900000002".to_owned())
        );

        // Attempt silent overwrite with different PK -> MUST FAIL CLOSED and leave old entry intact!
        let err = cache
            .upsert_verified(
                true,
                "900000002",
                &pk_new,
                &[ip_new],
                21125,
                Some("node-2"),
                "evil-mac",
                TrustSource::TofuUserApproved,
            )
            .expect_err("different PK must not overwrite silently");
        assert_eq!(
            err,
            CacheUpsertError::PublicKeyChanged {
                peer_id: "900000002".to_owned(),
                existing_fingerprint: pk_fingerprint_short(&pk_old),
                candidate_fingerprint: pk_fingerprint_short(&pk_new),
            }
        );

        // Existing entry MUST be completely untouched.
        let after_err = cache.get("900000002").expect("existing entry preserved");
        assert_eq!(after_err, stored);
        assert_eq!(cache.get_pinned_pk("900000002"), Some(pk_old));

        // AuthoritativeRsPk MUST still refuse TofuUserApproved rotation.
        assert!(matches!(
            cache.upsert_verified_with_policy(
                true,
                "900000002",
                &pk_new,
                &[ip_new],
                21125,
                None,
                "work-mac",
                TrustSource::TofuUserApproved,
                KeyRotationPolicy::AuthoritativeRsPk,
            ),
            Err(CacheUpsertError::PublicKeyChanged { .. })
        ));

        // ExplicitUserReapproval rotates cleanly.
        assert_eq!(
            cache.upsert_verified_with_policy(
                true,
                "900000002",
                &pk_new,
                &[ip_new],
                21125,
                None,
                "work-mac-reinstalled",
                TrustSource::TofuUserApproved,
                KeyRotationPolicy::ExplicitUserReapproval,
            ),
            Ok(CacheUpsertOutcome::Updated)
        );
        assert_eq!(cache.get_pinned_pk("900000002"), Some(pk_new));
    }

    #[test]
    fn cache_sanitized_json_masks_all_ips_and_omits_raw_keys() {
        let cache = TailscalePeerCache::new_in_memory();
        let pk = sample_pk(0x55);
        let ip4 = IpAddr::V4(Ipv4Addr::new(100, 64, 12, 34));
        let ip6 = IpAddr::V6(Ipv6Addr::new(0xfd7a, 0x115c, 0xa1e0, 0, 0, 0, 0, 0x42));

        cache
            .upsert_verified(
                true,
                "900000003",
                &pk,
                &[ip4, ip6],
                21120,
                Some("node-secret-id"),
                "dev-mac",
                TrustSource::TofuUserApproved,
            )
            .unwrap();

        let sanitized = cache.to_sanitized_json();
        let text = serde_json::to_string(&sanitized).unwrap();
        assert!(!text.contains("100.64.12.34"));
        assert!(!text.contains("fd7a:115c:a1e0::42"));
        assert!(!text.contains(&BASE64_STANDARD.encode(pk)));
        assert!(!text.contains("node-secret-id"));
        assert!(text.contains("100.64.*.*"));
        assert!(text.contains("fd7a:115c:a1e0::*"));
        assert!(text.contains(&pk_fingerprint_short(&pk)));

        assert!(cache.forget_peer("900000003"));
        assert!(!cache.forget_peer("900000003"));
        assert!(cache.get("900000003").is_none());
    }

    #[test]
    fn cache_caps_peers_at_256_and_ips_at_8() {
        let cache = TailscalePeerCache::new_in_memory();
        let pk = sample_pk(0x66);
        let many_ips: Vec<IpAddr> = (1u8..=12u8)
            .map(|i| IpAddr::V4(Ipv4Addr::new(100, 64, 1, i)))
            .collect();
        cache
            .upsert_verified(
                true,
                "peer-many-ips",
                &pk,
                &many_ips,
                80,
                None,
                "mac",
                TrustSource::RsPkVerified,
            )
            .unwrap();
        let e = cache.get("peer-many-ips").unwrap();
        assert_eq!(e.tailscale_ips.len(), MAX_PEER_TAILSCALE_IPS);
        assert_eq!(e.listen_port, DEFAULT_TAILSCALE_LISTEN_PORT);

        for i in 0..(MAX_CACHED_PEERS + 10) {
            let pid = format!("peer-{i:04}");
            cache
                .upsert_verified(
                    true,
                    &pid,
                    &sample_pk((i % 200) as u8 + 1),
                    &[IpAddr::V4(Ipv4Addr::new(100, 64, 2, (i % 250) as u8 + 1))],
                    21120,
                    None,
                    "mac",
                    TrustSource::RsPkVerified,
                )
                .unwrap();
        }
        assert_eq!(cache.list_entries().len(), MAX_CACHED_PEERS);
    }

    #[test]
    fn persist_current_state_serializes_under_persist_lock_without_stale_overwrite() {
        let cache = TailscalePeerCache::new_in_memory();
        let disk = StdMutex::new(String::new());

        // Thread A mutates {A}, then before Thread A persists, Thread B mutates {A, B} and persists.
        cache
            .upsert_verified(
                true,
                "peer-a",
                &sample_pk(1),
                &[IpAddr::V4(Ipv4Addr::new(100, 64, 1, 1))],
                21120,
                None,
                "Mac-A",
                TrustSource::RsPkVerified,
            )
            .unwrap();
        cache
            .upsert_verified(
                true,
                "peer-b",
                &sample_pk(2),
                &[IpAddr::V4(Ipv4Addr::new(100, 64, 1, 2))],
                21120,
                None,
                "Mac-B",
                TrustSource::RsPkVerified,
            )
            .unwrap();

        // Thread B writes first, then Thread A writes second; both serialize inside persist_lock
        // so the final disk snapshot must still contain both peer-a and peer-b (no stale overwrite).
        cache.persist_current_state_with(|json| {
            *disk.lock().unwrap() = json;
        });
        cache.persist_current_state_with(|json| {
            *disk.lock().unwrap() = json;
        });

        let parsed = parse_persisted_entries(&disk.lock().unwrap());
        assert!(parsed.contains_key("peer-a"));
        assert!(parsed.contains_key("peer-b"));
        assert_eq!(parsed.len(), 2);

        // And after forgetting peer-a, persisting immediately removes peer-a on disk.
        assert!(cache.forget_peer("peer-a"));
        cache.persist_current_state_with(|json| {
            *disk.lock().unwrap() = json;
        });
        let after_forget = parse_persisted_entries(&disk.lock().unwrap());
        assert!(!after_forget.contains_key("peer-a"));
        assert!(after_forget.contains_key("peer-b"));
    }
}
