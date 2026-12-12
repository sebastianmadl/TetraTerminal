//! Flat API surface for flutter_rust_bridge (v2). Only plain data types cross
//! the boundary; Dart drives the event loop by awaiting `next_event()`.
//!
//! Dart usage:
//! ```dart
//! final c = await TetraClient.connect(config: cfg);
//! while (true) { final e = await c.nextEvent(); if (e == null) break; ... }
//! ```

use crate::calls::{CallEvent, Direction, Floor, PrivateState};
use crate::client::{self, ClientConfig, ClientEvent, ClientHandle, Command, MessageStatus};
use crate::sds::{LipReason, Location};
use crate::transport::Endpoint;
use std::sync::{Arc, OnceLock};
use tokio::sync::{mpsc, Mutex};

fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().expect("tokio runtime"))
}

/// The default `User-Agent`: the app name with its version, as the project
/// requires (same string everywhere; see `app/lib/services/version.dart`).
pub fn default_user_agent() -> String {
    format!("TetraTerminal/{}", env!("CARGO_PKG_VERSION"))
}

/// Resolves the `User-Agent` for a connection: a non-blank override from the
/// profile, otherwise [`default_user_agent`]. An empty or whitespace-only
/// override is ignored so a blank field always means "the normal one".
fn resolve_user_agent(custom: &Option<String>) -> String {
    match custom {
        Some(s) if !s.trim().is_empty() => s.trim().to_string(),
        _ => default_user_agent(),
    }
}

#[derive(Debug, Clone)]
pub struct TerminalConfig {
    pub server_url: String,
    pub username: String,
    pub password: String,
    pub issi: u32,
    pub name: Option<String>,
    pub groups: Vec<u32>,
    pub selected_group: Option<u32>,
    pub default_priority: u8,
    pub allow_preemption: bool,
    pub insecure_tls: bool,
    /// Log in as a Basestation (like FlowStation) instead of a Terminal. Only
    /// for a server whose operator allows this app as a station.
    pub basestation: bool,
    /// Optional `User-Agent` override for testing against your own server
    /// (e.g. a User-Agent allow/deny list). Blank = [`default_user_agent`].
    pub user_agent: Option<String>,
    /// Multi Network: home network MCC/MNC; 0/0 = the server's own network.
    pub home_mcc: u16,
    pub home_mnc: u16,
    /// Groups of other networks than the home network.
    pub group_networks: Vec<GroupNetwork>,
    /// Transmit buffer in ms (180 to about 1000): voice held before sending
    /// starts, against gaps at the base station.
    pub tx_buffer_ms: u32,
}

/// Transmit buffer in ms -> whole 60 ms frames, within the pacer's range.
fn tx_buffer_frames(ms: u32) -> usize {
    ((ms as usize + 30) / 60).clamp(crate::client::TX_PRIME_FRAMES, crate::client::TX_PRIME_FRAMES_MAX)
}

/// A group that belongs to another network (Multi Network).
#[derive(Debug, Clone)]
pub struct GroupNetwork {
    pub gssi: u32,
    pub mcc: u16,
    pub mnc: u16,
}

fn group_network_map(v: Vec<GroupNetwork>) -> std::collections::HashMap<u32, crate::client::Mni> {
    v.into_iter().map(|g| (g.gssi, crate::client::Mni { mcc: g.mcc, mnc: g.mnc })).collect()
}

#[derive(Debug, Clone)]
pub struct PrivateCallInfo {
    pub id: String,
    pub peer: u32,
    pub peer_name: Option<String>,
    /// Set for calls to/from outside the TETRA network (phone/PBX via SIP).
    pub number: Option<String>,
    pub incoming: bool,
    /// setup | proceeding | alerting | ringing | connecting | connected
    pub state: String,
    pub duplex: bool,
    pub hook: bool,
    pub priority: u8,
    /// idle | me | peer
    pub floor: String,
}

#[derive(Debug, Clone)]
pub struct LocationInfo {
    pub latitude: f64,
    pub longitude: f64,
    pub accuracy_m: Option<f64>,
    pub speed_kmh: Option<f64>,
    pub heading_deg: Option<f64>,
}

#[derive(Debug, Clone)]
pub enum AppEvent {
    Connecting,
    Connected,
    Disconnected { reason: String },
    GroupTxStarted { gssi: u32, talker: u32, talker_name: Option<String>, priority: u8, emergency: bool, call_id: String },
    GroupTxEnded { gssi: u32, call_id: String, cause: u8 },
    TxGranted { call_id: String },
    TxDenied { reason: String },
    TxEnded { call_id: String, preempted: bool },
    PrivateCall { call: PrivateCallInfo },
    PrivateCallEnded { call_id: String, peer: u32, cause: u8 },
    AudioFocus { call_id: Option<String> },
    /// 480 samples of 8 kHz mono PCM (60 ms) to play.
    Audio { call_id: String, pcm: Vec<i16> },
    TextReceived { from: u32, to: u32, text: String, immediate: bool },
    /// sent | network_accepted | delivered | failed
    MessageStatus { local_id: u32, status: String, detail: Option<String> },
    LocationReceived { from: u32, location: LocationInfo, reason: Option<u8> },
    SubscriberProfiles { json: String },
    ServerError { kind: u8 },
    /// Brew extensions the server offered (e.g. "mni").
    Extensions { offered: Vec<String> },
    /// Multi Network: `{"this":{"mcc","mnc"},"networks":[{"mcc","mnc","name","up"}]}`.
    Networks { json: String },
    /// Group access: `{"groups":[{"gssi","mode","issis","rx_only","rx_only_issis"}],"managed"?,"listed"?}`,
    /// lists holding only our ISSI (docs/Brew-Extensions.md 12.3).
    GroupAccess { json: String },
    /// A dispatcher ended our SOS from the server (extension `emergency-clear`).
    /// Switch the SOS off and answer with `ack_emergency_clear`.
    EmergencyCleared { issi: u32, by: Option<String> },
    /// Pre-coded status (`status-msg`): the network's list
    /// `{"list":[{"value","name","color"}],"dispatch":[…]}`; replaces the last one.
    StatusList { json: String },
    /// A status for our ISSI or a group `to`. `acked`: the network already answered the sender.
    /// `assign`: the dispatcher assigns it from the server's dashboard (it becomes our own status).
    StatusReceived { from: u32, to: u32, status: u16, acked: bool, assign: bool },
    /// The network's answer to a status we sent to `from`: 0xFE00 accepted,
    /// 0xFE05 not reachable, other 0xFE01 to 0xFE1F refused.
    StatusAnswer { from: u32, code: u16 },
    /// Connection quality after every ping: round trip in ms (`None` = no
    /// answer), pings in a row without an answer, and for the voice received
    /// since the last report: jitter in ms, frames, late frames (more than
    /// 120 ms behind), stalls (gaps of 300 ms and more).
    LinkQuality { rtt_ms: Option<u32>, missed: u32, jitter_ms: Option<u32>, frames: u32, late_frames: u32, stalls: u32 },
}

fn private_info(c: &crate::calls::PrivateCall) -> PrivateCallInfo {
    PrivateCallInfo {
        id: c.id.to_string(),
        peer: c.peer,
        peer_name: c.peer_name.clone(),
        number: c.number.clone(),
        incoming: c.direction == Direction::Incoming,
        state: match c.state {
            PrivateState::Setup => "setup",
            PrivateState::Proceeding => "proceeding",
            PrivateState::Alerting => "alerting",
            PrivateState::Ringing => "ringing",
            PrivateState::Connecting => "connecting",
            PrivateState::Connected => "connected",
        }
        .into(),
        duplex: c.duplex,
        hook: c.hook,
        priority: c.priority,
        floor: match c.floor {
            Floor::Idle => "idle",
            Floor::Me => "me",
            Floor::Peer => "peer",
        }
        .into(),
    }
}

fn convert(e: ClientEvent) -> AppEvent {
    match e {
        ClientEvent::Connecting => AppEvent::Connecting,
        ClientEvent::Connected => AppEvent::Connected,
        ClientEvent::Disconnected { reason } => AppEvent::Disconnected { reason },
        ClientEvent::Audio { call, pcm } => AppEvent::Audio { call_id: call.to_string(), pcm },
        ClientEvent::TextReceived { from, to, text, immediate } => AppEvent::TextReceived { from, to, text, immediate },
        ClientEvent::MessageStatus { local_id, status } => {
            let (s, d) = match status {
                MessageStatus::Sent => ("sent", None),
                MessageStatus::NetworkAccepted => ("network_accepted", None),
                MessageStatus::Delivered { status } => ("delivered", Some(format!("0x{status:02x}"))),
                MessageStatus::Failed { reason } => ("failed", Some(reason)),
            };
            AppEvent::MessageStatus { local_id, status: s.into(), detail: d }
        }
        ClientEvent::LocationReceived { from, report } => AppEvent::LocationReceived {
            from,
            location: LocationInfo {
                latitude: report.location.latitude,
                longitude: report.location.longitude,
                accuracy_m: report.location.accuracy_m,
                speed_kmh: report.location.speed_kmh,
                heading_deg: report.location.heading_deg,
            },
            reason: report.reason,
        },
        ClientEvent::SubscriberProfiles { json } => AppEvent::SubscriberProfiles { json },
        ClientEvent::ServerError { kind } => AppEvent::ServerError { kind },
        ClientEvent::Extensions { offered } => AppEvent::Extensions { offered },
        ClientEvent::Networks { json } => AppEvent::Networks { json },
        ClientEvent::GroupAccess { json } => AppEvent::GroupAccess { json },
        ClientEvent::EmergencyCleared { issi, by } => AppEvent::EmergencyCleared { issi, by },
        ClientEvent::StatusList { json } => AppEvent::StatusList { json },
        ClientEvent::StatusReceived { from, to, status, acked, assign } => AppEvent::StatusReceived { from, to, status, acked, assign },
        ClientEvent::StatusAnswer { from, code } => AppEvent::StatusAnswer { from, code },
        ClientEvent::LinkQuality(q) => {
            AppEvent::LinkQuality { rtt_ms: q.rtt_ms, missed: q.missed, jitter_ms: q.jitter_ms, frames: q.frames, late_frames: q.late, stalls: q.stalls }
        }
        ClientEvent::Call(c) => match c {
            CallEvent::GroupTxStarted { gssi, talker, talker_name, priority, id } => AppEvent::GroupTxStarted {
                gssi,
                talker,
                talker_name,
                priority,
                emergency: priority >= crate::calls::PRIORITY_EMERGENCY,
                call_id: id.to_string(),
            },
            CallEvent::GroupTxEnded { gssi, id, cause } => AppEvent::GroupTxEnded { gssi, call_id: id.to_string(), cause },
            CallEvent::TxGranted { id } => AppEvent::TxGranted { call_id: id.to_string() },
            CallEvent::TxDenied { reason } => AppEvent::TxDenied { reason },
            CallEvent::TxEnded { id, preempted } => AppEvent::TxEnded { call_id: id.to_string(), preempted },
            CallEvent::PrivateUpdated(pc) => AppEvent::PrivateCall { call: private_info(&pc) },
            CallEvent::PrivateEnded { id, peer, cause } => AppEvent::PrivateCallEnded { call_id: id.to_string(), peer, cause },
            CallEvent::Focus(f) => AppEvent::AudioFocus { call_id: f.map(|u| u.to_string()) },
        },
    }
}

/// speexdsp noise suppression for the transmit path (8 kHz mono). Same number
/// of samples out as in, 20 ms late. One per transmission.
pub struct TxDenoiser {
    inner: crate::denoise::Denoiser,
}

#[allow(clippy::new_without_default)]
impl TxDenoiser {
    #[flutter_rust_bridge::frb(sync)]
    pub fn new() -> TxDenoiser {
        TxDenoiser { inner: crate::denoise::Denoiser::new(crate::denoise::DEFAULT_SUPPRESS_DB) }
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn process(&mut self, pcm: Vec<i16>) -> Vec<i16> {
        self.inner.process(&pcm)
    }
}

/// Opaque handle held by Dart.
pub struct TetraClient {
    handle: ClientHandle,
    events: Arc<Mutex<mpsc::UnboundedReceiver<ClientEvent>>>,
}

impl TetraClient {
    pub fn connect(config: TerminalConfig) -> TetraClient {
        let cfg = ClientConfig {
            endpoint: Endpoint {
                url: config.server_url,
                username: config.username,
                password: config.password,
                user_agent: resolve_user_agent(&config.user_agent),
                insecure_tls: config.insecure_tls,
                mode: if config.basestation { crate::transport::BrewMode::Basestation } else { crate::transport::BrewMode::Terminal },
            },
            issi: config.issi,
            name: config.name,
            groups: config.groups,
            selected_group: config.selected_group,
            default_priority: config.default_priority.min(15),
            allow_preemption: config.allow_preemption,
            home_network: ((config.home_mcc, config.home_mnc) != (0, 0))
                .then_some(crate::client::Mni { mcc: config.home_mcc, mnc: config.home_mnc }),
            group_networks: group_network_map(config.group_networks),
            tx_buffer_frames: tx_buffer_frames(config.tx_buffer_ms),
        };
        let (handle, events) = runtime().block_on(async { client::spawn(cfg) });
        TetraClient { handle, events: Arc::new(Mutex::new(events)) }
    }

    /// Next event, or `None` once the client has shut down.
    pub async fn next_event(&self) -> Option<AppEvent> {
        let events = self.events.clone();
        runtime().spawn(async move { events.lock().await.recv().await }).await.ok().flatten().map(convert)
    }

    /// `priority`: call priority of this transmission (15 = emergency call);
    /// `None` = the configured default priority.
    pub fn ptt(&self, pressed: bool, group: Option<u32>, priority: Option<u8>) {
        self.handle.send(Command::Ptt { pressed, group, priority });
    }
    pub fn dial(&self, issi: u32, duplex: bool, hook: bool, priority: Option<u8>) {
        self.handle.send(Command::Dial { issi, duplex, hook, priority });
    }
    /// Call a phone/PBX number through the server's SIP gateway (always full duplex).
    pub fn dial_external(&self, number: String, priority: Option<u8>) {
        self.handle.send(Command::DialExternal { number, priority });
    }
    pub fn answer(&self) {
        self.handle.send(Command::Answer);
    }
    pub fn hangup(&self) {
        self.handle.send(Command::Hangup);
    }
    pub fn select_group(&self, gssi: u32) {
        self.handle.send(Command::SelectGroup(gssi));
    }
    /// Call before [`Self::set_groups`] when the networks of groups change.
    pub fn set_group_networks(&self, networks: Vec<GroupNetwork>) {
        self.handle.send(Command::SetGroupNetworks(group_network_map(networks)));
    }
    pub fn set_groups(&self, groups: Vec<u32>, selected: Option<u32>) {
        self.handle.send(Command::SetGroups { groups, selected });
    }
    /// Scan priorities: calls on `high` groups are heard before (and take
    /// over from) normal ones, `low` groups after them. The selected group is
    /// always high.
    pub fn set_scan_priorities(&self, high: Vec<u32>, low: Vec<u32>) {
        self.handle.send(Command::SetScanPriorities { high, low });
    }
    pub fn send_text(&self, local_id: u32, to: u32, text: String, immediate: bool, request_report: bool) {
        self.handle.send(Command::SendText { local_id, to, text, immediate, request_report });
    }
    /// `reason`: 0 power on, 2 emergency, 3 PTT, 20 user, 129 periodic (interval), 130 distance.
    pub fn send_location(&self, to: u32, location: LocationInfo, reason: u8) {
        let reason = match reason {
            0 => LipReason::PowerOn,
            1 => LipReason::PowerOff,
            2 => LipReason::Emergency,
            3 => LipReason::Ptt,
            4 => LipReason::Status,
            32 => LipReason::ImmediateRequestResponse,
            129 => LipReason::MaxIntervalExceeded,
            130 => LipReason::MaxDistanceTravelled,
            _ => LipReason::UserInitiated,
        };
        let location = Location {
            latitude: location.latitude,
            longitude: location.longitude,
            accuracy_m: location.accuracy_m,
            speed_kmh: location.speed_kmh,
            heading_deg: location.heading_deg,
        };
        self.handle.send(Command::SendLocation { to, location, reason });
    }
    pub fn query_subscribers(&self, issis: Vec<u32>) {
        self.handle.send(Command::QuerySubscribers(issis));
    }
    pub fn send_dtmf(&self, digit: String) {
        if let Some(c) = digit.bytes().next() {
            self.handle.send(Command::Dtmf(c));
        }
    }
    /// Microphone audio: 8 kHz mono PCM, any chunk size.
    pub fn push_mic_pcm(&self, pcm: Vec<i16>) {
        self.handle.send(Command::MicPcm(pcm));
    }
    /// Measure the connection every 2 s instead of every 10 s, while the app
    /// shows the figures.
    pub fn set_fast_probe(&self, fast: bool) {
        self.handle.send(Command::FastProbe(fast));
    }
    /// Answer to `EmergencyCleared`: whether an SOS was on and is now off.
    pub fn ack_emergency_clear(&self, cleared: bool) {
        self.handle.send(Command::AckEmergencyClear { cleared });
    }
    /// A pre-coded status (0x8000 to 0xEFFF from the list, or 0xFE00 as an
    /// answer) to an ISSI or a group. Only sent when the server offered `status-msg`.
    pub fn send_status(&self, to: u32, status: u16) {
        self.handle.send(Command::SendStatus { to, status });
    }
    pub fn shutdown(&self) {
        self.handle.send(Command::Shutdown);
    }
}

/// Basestation control channel (only with the Basestation login mode): DGNA
/// for this app's ISSI, see [`crate::control`].
#[derive(Debug, Clone)]
pub struct ControlConfig {
    /// The Brew server URL; its host is used when `control_url` is empty.
    pub brew_url: String,
    /// `host`, `host:port` or a URL; empty = the Brew host. Port 9002 by default.
    pub control_url: String,
    /// `wss://` instead of `ws://`.
    pub tls: bool,
    pub insecure_tls: bool,
    /// HTTP Basic login of `[control.users]`; empty = none.
    pub username: String,
    pub password: String,
    pub issi: u32,
    /// DGNA groups the app holds for `issi` (reported after each connect).
    pub groups: Vec<DgnaGroupInfo>,
    /// Optional `User-Agent` override; blank = [`default_user_agent`]. Kept in
    /// step with the terminal login so both channels introduce themselves alike.
    pub user_agent: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DgnaGroupInfo {
    pub gssi: u32,
    pub mnemonic: Option<String>,
    pub attachment_mode: u8,
}

#[derive(Debug, Clone)]
pub enum ControlAppEvent {
    Connected,
    Disconnected { error: Option<String> },
    /// `attach` true: the group was assigned, false: taken away.
    Dgna { group: DgnaGroupInfo, attach: bool },
}

pub struct TetraControl {
    handle: crate::control::ControlHandle,
    events: Arc<Mutex<mpsc::UnboundedReceiver<crate::control::ControlEvent>>>,
}

impl TetraControl {
    pub fn connect(config: ControlConfig) -> Result<TetraControl, String> {
        let url = crate::control::control_url(&config.control_url, &config.brew_url, config.tls).map_err(|e| e.to_string())?;
        let ep = crate::control::ControlEndpoint {
            url: url.to_string(),
            username: config.username,
            password: config.password,
            user_agent: resolve_user_agent(&config.user_agent),
            insecure_tls: config.insecure_tls,
        };
        let groups = config
            .groups
            .into_iter()
            .map(|g| crate::control::DgnaGroup { gssi: g.gssi, mnemonic: g.mnemonic, attachment_mode: g.attachment_mode })
            .collect();
        let (handle, events) = runtime().block_on(async { crate::control::spawn(ep, config.issi, groups) });
        Ok(TetraControl { handle, events: Arc::new(Mutex::new(events)) })
    }

    /// Next event, or `None` once the channel has shut down.
    pub async fn next_event(&self) -> Option<ControlAppEvent> {
        let events = self.events.clone();
        let e = runtime().spawn(async move { events.lock().await.recv().await }).await.ok().flatten()?;
        Some(match e {
            crate::control::ControlEvent::Connected => ControlAppEvent::Connected,
            crate::control::ControlEvent::Disconnected { error } => ControlAppEvent::Disconnected { error },
            crate::control::ControlEvent::Dgna { group, attach } => ControlAppEvent::Dgna {
                group: DgnaGroupInfo { gssi: group.gssi, mnemonic: group.mnemonic, attachment_mode: group.attachment_mode },
                attach,
            },
        })
    }

    pub fn shutdown(&self) {
        self.handle.shutdown();
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn transmit_buffer_ms_to_frames() {
        assert_eq!(super::tx_buffer_frames(0), 3);
        assert_eq!(super::tx_buffer_frames(180), 3);
        assert_eq!(super::tx_buffer_frames(500), 8);
        assert_eq!(super::tx_buffer_frames(1020), 17);
        assert_eq!(super::tx_buffer_frames(5000), 17);
    }

    #[test]
    fn user_agent_override_falls_back_to_default_when_blank() {
        let default = super::default_user_agent();
        assert_eq!(super::resolve_user_agent(&None), default);
        assert_eq!(super::resolve_user_agent(&Some(String::new())), default);
        assert_eq!(super::resolve_user_agent(&Some("   ".into())), default);
    }

    #[test]
    fn user_agent_override_is_used_and_trimmed() {
        assert_eq!(super::resolve_user_agent(&Some("MyProbe/9".into())), "MyProbe/9");
        assert_eq!(super::resolve_user_agent(&Some("  MyProbe/9  ".into())), "MyProbe/9");
    }
}
