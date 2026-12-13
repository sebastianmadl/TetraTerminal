//! The running terminal: one async task that owns the WebSocket, the call
//! engine, SDS bookkeeping and the ACELP codecs. The app talks to it through
//! [`ClientHandle`] (commands in) and an event channel (events out).

use crate::calls::{CallConfig, CallEngine, CallEvent, Output};
use crate::codec::{VoiceDecoder, VoiceEncoder};
use crate::protocol::{self as p, CallPayload, Message};
use crate::quality::{Pinger, Probe, VoiceArrival};
use crate::sds::{self, IncomingSds, LipReason, LipReport, Location};
use crate::transport::{self, Endpoint, Ws};
use futures_util::{SinkExt, StreamExt};
use std::collections::{HashMap, VecDeque};
use std::time::{Duration, Instant};
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message as WsMsg;
use uuid::Uuid;

const REREGISTER_EVERY: Duration = Duration::from_secs(300);
const TICK: Duration = Duration::from_millis(250);
/// How often the connection probe looks whether a ping is due.
const PROBE_TICK: Duration = Duration::from_millis(500);
/// Brew traffic frames carry 60 ms of speech; a base station expects them at that
/// cadence, not in the bursts a phone's audio callback produces.
const VOICE_PACE: Duration = Duration::from_millis(60);
/// Cap on queued, not-yet-sent voice frames (~1.5 s) so latency stays bounded.
const MAX_TX_QUEUE: usize = 25;
/// Frames held back before the first one goes out (and again after the queue
/// ran dry), so the burst size of the phone's audio callback is covered. The
/// smallest setting (the app defaults to 240 ms and allows up to about one second).
pub const TX_PRIME_FRAMES: usize = 3;
pub const TX_PRIME_FRAMES_MAX: usize = 17;

/// Voice frames waiting for their 60 ms slot.
///
/// The microphone delivers audio in bursts (an iOS input tap hands over about
/// 100 ms at a time), the base station takes one frame every 60 ms. Sending
/// each frame as soon as it exists leaves no reserve: the queue keeps running
/// dry for one slot, a frame arrives late at the base station, and the radio
/// plays the gap as a short beep. So the first frames are held until
/// `prime` frames are queued ([`TX_PRIME_FRAMES`] = 180 ms by default), and
/// the same after an underrun.
struct VoicePacer {
    queue: VecDeque<Vec<u8>>,
    primed: bool,
    prime: usize,
}

impl Default for VoicePacer {
    fn default() -> Self {
        Self::new(TX_PRIME_FRAMES)
    }
}

impl VoicePacer {
    fn new(prime: usize) -> Self {
        Self { queue: VecDeque::new(), primed: false, prime: prime.clamp(TX_PRIME_FRAMES, TX_PRIME_FRAMES_MAX) }
    }

    fn push(&mut self, frames: impl IntoIterator<Item = Vec<u8>>) {
        self.queue.extend(frames);
        while self.queue.len() > MAX_TX_QUEUE.max(self.prime + 8) {
            self.queue.pop_front();
        }
    }

    /// The frame for this 60 ms slot, if one may go out.
    fn next(&mut self) -> Option<Vec<u8>> {
        if !self.primed {
            if self.queue.len() < self.prime {
                return None;
            }
            self.primed = true;
        }
        let f = self.queue.pop_front();
        if f.is_none() {
            self.primed = false;
        }
        f
    }

    /// Everything still queued (end of the transmission).
    fn drain(&mut self) -> Vec<Vec<u8>> {
        self.primed = false;
        self.queue.drain(..).collect()
    }

    fn clear(&mut self) {
        self.primed = false;
        self.queue.clear();
    }
}
const SDS_HEADER_TTL: Duration = Duration::from_secs(10);
/// How long a `SERVICE_STATUS_MSG` waits for its SDS (the server uses the same 30 s).
const STATUS_MARK_TTL: Duration = Duration::from_secs(30);
/// How long after sending a status an answer (0xFE00 to 0xFE1F) from that
/// address still counts as its answer (Sebastian 2026-12-07: 30 s).
pub const STATUS_ANSWER_WINDOW: Duration = Duration::from_secs(30);

/// A network by its MNI (MCC 10 bits, MNC 14 bits).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Mni {
    pub mcc: u16,
    pub mnc: u16,
}

#[derive(Debug, Clone)]
pub struct ClientConfig {
    pub endpoint: Endpoint,
    pub issi: u32,
    /// Talker name sent as the SS-TPI mnemonic (Brew v1).
    pub name: Option<String>,
    pub groups: Vec<u32>,
    pub selected_group: Option<u32>,
    pub default_priority: u8,
    pub allow_preemption: bool,
    /// Multi Network (`mni`, only when the server offers it): this terminal's
    /// home network; `None` = the server's own network.
    pub home_network: Option<Mni>,
    /// Groups that belong to another network than the home network (GSSI →
    /// network). Every other group is in the home network.
    pub group_networks: HashMap<u32, Mni>,
    /// Voice frames held before sending starts (see [`VoicePacer`]).
    pub tx_buffer_frames: usize,
}

#[derive(Debug, Clone, PartialEq)]
pub enum MessageStatus {
    Sent,
    /// Network accepted it (Brew `FRAME_SDS_REPORT` 0).
    NetworkAccepted,
    /// SDS-TL report from the destination terminal.
    Delivered { status: u8 },
    Failed { reason: String },
}

#[derive(Debug, Clone, PartialEq)]
pub enum ClientEvent {
    Connecting,
    Connected,
    Disconnected { reason: String },
    Call(CallEvent),
    /// 60 ms of decoded 8 kHz PCM for the call currently in focus.
    Audio { call: Uuid, pcm: Vec<i16> },
    TextReceived { from: u32, to: u32, text: String, immediate: bool },
    MessageStatus { local_id: u32, status: MessageStatus },
    LocationReceived { from: u32, report: LipReport },
    SubscriberProfiles { json: String },
    ServerError { kind: u8 },
    /// Extensions the server offered on this connection.
    Extensions { offered: Vec<String> },
    /// `SERVICE_NETWORKS` (Multi Network): this server's network and the
    /// linked ones, as JSON.
    Networks { json: String },
    /// `SERVICE_GROUP_ACCESS`: who may use which group, lists reduced to our ISSI.
    GroupAccess { json: String },
    /// `SERVICE_EMERGENCY_CLEAR` for our ISSI: a dispatcher ended our SOS.
    /// The app switches its SOS off and answers with
    /// [`Command::AckEmergencyClear`].
    EmergencyCleared { issi: u32, by: Option<String> },
    /// `SERVICE_STATUS_LIST` (`status-msg`): the network's status list and
    /// dispatch addresses as JSON; each one replaces the last.
    StatusList { json: String },
    /// A pre-coded status for our ISSI or a group (`status-msg`): the 16 bit
    /// SDS that came right after its `SERVICE_STATUS_MSG`. `acked`: the
    /// network already answered the sender.
    StatusReceived { from: u32, to: u32, status: u16, acked: bool, assign: bool },
    /// The network's answer (0xFE00 to 0xFE1F) from an address we sent a
    /// status to within [`STATUS_ANSWER_WINDOW`]; matched to the newest one.
    StatusAnswer { from: u32, code: u16 },
    /// Connection quality, after every ping (see [`crate::quality`]).
    LinkQuality(LinkQuality),
}

/// One connection measurement. The voice figures cover the time since the
/// previous one and are zero while nothing was received.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct LinkQuality {
    /// Round trip of the ping; `None` = no answer within the timeout.
    pub rtt_ms: Option<u32>,
    /// Pings in a row without an answer.
    pub missed: u32,
    /// Received voice frames, and how unevenly they came (`None` without voice).
    pub jitter_ms: Option<u32>,
    pub frames: u32,
    pub late: u32,
    pub stalls: u32,
}

#[derive(Debug)]
pub enum Command {
    Ptt { pressed: bool, group: Option<u32>, priority: Option<u8> },
    Dial { issi: u32, duplex: bool, hook: bool, priority: Option<u8> },
    /// Phone / PBX number via the server's SIP gateway.
    DialExternal { number: String, priority: Option<u8> },
    Answer,
    Hangup,
    SelectGroup(u32),
    SetGroups { groups: Vec<u32>, selected: Option<u32> },
    /// Scan priorities: groups heard first (`high`) and last (`low`).
    SetScanPriorities { high: Vec<u32>, low: Vec<u32> },
    /// Networks of groups outside the home network (see [`ClientConfig::group_networks`]).
    SetGroupNetworks(HashMap<u32, Mni>),
    SendText { local_id: u32, to: u32, text: String, immediate: bool, request_report: bool },
    SendLocation { to: u32, location: Location, reason: LipReason },
    QuerySubscribers(Vec<u32>),
    Dtmf(u8),
    /// Microphone PCM (8 kHz mono). Ignored unless a floor is held.
    MicPcm(Vec<i16>),
    /// Ping every 2 s instead of every 10 s (the app shows the figures).
    FastProbe(bool),
    /// Answer to [`ClientEvent::EmergencyCleared`]: whether an SOS was on.
    AckEmergencyClear { cleared: bool },
    /// A pre-coded status to an ISSI or a group. Sent only with `status-msg`.
    SendStatus { to: u32, status: u16 },
    Shutdown,
}

#[derive(Clone)]
pub struct ClientHandle {
    tx: mpsc::UnboundedSender<Command>,
}

impl ClientHandle {
    pub fn send(&self, c: Command) -> bool {
        self.tx.send(c).is_ok()
    }
}

/// Spawns the client on the current tokio runtime.
pub fn spawn(cfg: ClientConfig) -> (ClientHandle, mpsc::UnboundedReceiver<ClientEvent>) {
    let (ctx, crx) = mpsc::unbounded_channel();
    let (etx, erx) = mpsc::unbounded_channel();
    tokio::spawn(run(cfg, crx, etx));
    (ClientHandle { tx: ctx }, erx)
}

struct Session {
    cfg: ClientConfig,
    engine: CallEngine,
    events: mpsc::UnboundedSender<ClientEvent>,
    out: Vec<Vec<u8>>,
    encoder: Option<(Uuid, VoiceEncoder)>,
    tx_queue: VoicePacer,
    decoders: HashMap<Uuid, VoiceDecoder>,
    sds_headers: HashMap<Uuid, (u32, u32, Instant)>,
    next_mr: u8,
    /// (destination, message reference) → app message id.
    pending_reports: HashMap<(u32, u8), u32>,
    /// Brew SDS uuid → app message id (for network-level FRAME_SDS_REPORT).
    pending_net: HashMap<Uuid, u32>,
    /// The server offered `mni` on this connection.
    mni: bool,
    group_access: bool,
    /// The server offered `emergency-clear` on this connection.
    emergency_clear: bool,
    /// The server offered `status-msg` on this connection.
    status_msg: bool,
    /// SDS uuid -> (status, acked, when) from a `SERVICE_STATUS_MSG`, until its SDS comes.
    status_marks: HashMap<Uuid, (u16, bool, bool, Instant)>,
    /// Statuses we sent: (to, when), for matching the network's answer.
    status_sent: Vec<(u32, Instant)>,
    pinger: Pinger,
    voice_arrival: VoiceArrival,
    fast_probe: bool,
    /// A WebSocket Ping to send with the next flush.
    ping_out: Option<Vec<u8>>,
}

impl Session {
    fn new(cfg: ClientConfig, events: mpsc::UnboundedSender<ClientEvent>) -> Self {
        let mut engine = CallEngine::new(CallConfig {
            issi: cfg.issi,
            name: cfg.name.clone(),
            default_priority: cfg.default_priority,
            allow_preemption: cfg.allow_preemption,
        });
        engine.set_groups(cfg.groups.clone(), cfg.selected_group);
        let tx_queue = VoicePacer::new(cfg.tx_buffer_frames);
        Self {
            cfg,
            engine,
            events,
            out: Vec::new(),
            encoder: None,
            tx_queue,
            decoders: HashMap::new(),
            sds_headers: HashMap::new(),
            next_mr: rand::random(),
            pending_reports: HashMap::new(),
            pending_net: HashMap::new(),
            mni: false,
            group_access: false,
            emergency_clear: false,
            status_msg: false,
            status_marks: HashMap::new(),
            status_sent: Vec::new(),
            pinger: Pinger::default(),
            voice_arrival: VoiceArrival::default(),
            fast_probe: false,
            ping_out: None,
        }
    }

    fn emit(&self, e: ClientEvent) {
        let _ = self.events.send(e);
    }

    fn apply(&mut self, outputs: Vec<Output>) {
        for o in outputs {
            match o {
                Output::Send(w) => {
                    if let Some(note) = self.call_network_note(&w) {
                        self.out.push(note);
                    }
                    self.out.push(w)
                }
                Output::Event(e) => {
                    match &e {
                        CallEvent::TxEnded { .. } => {
                            self.encoder = None;
                            self.tx_queue.clear();
                        }
                        CallEvent::GroupTxEnded { id, .. } | CallEvent::PrivateEnded { id, .. } => {
                            self.decoders.remove(id);
                        }
                        _ => {}
                    }
                    self.emit(ClientEvent::Call(e));
                }
            }
        }
    }

    /// After connecting: with `mni`, the home network first (0/0 = the
    /// server's own; this also takes up the offer), then `SUB_REGISTER`, the
    /// groups of other networks and `SUB_AFFILIATE`.
    fn registration(&self) -> Vec<Vec<u8>> {
        let mut v = Vec::new();
        if self.mni {
            let home = self.cfg.home_network.unwrap_or_default();
            let json = serde_json::json!({ "issi": self.cfg.issi, "mcc": home.mcc, "mnc": home.mnc });
            v.push(p::build_service(p::SERVICE_MS_NETWORK, &json.to_string()));
        }
        v.push(p::build_subscriber(p::SUB_REGISTER, self.cfg.issi, &[]));
        if self.group_access {
            v.push(p::build_service(p::SERVICE_GROUP_ACCESS, "{}"));
        }
        if self.emergency_clear {
            v.push(p::build_service(p::SERVICE_EMERGENCY_CLEAR, "{}"));
        }
        if self.status_msg {
            v.push(p::build_service(p::SERVICE_STATUS_MSG, "{}"));
        }
        v.extend(self.affiliation(p::SUB_AFFILIATE, &self.cfg.groups));
        v
    }

    /// Periodic refresh, as FlowStation does for its radios: `SUB_REREGISTER`
    /// and the groups again.
    fn reregistration(&self) -> Vec<Vec<u8>> {
        let mut v = vec![p::build_subscriber(p::SUB_REREGISTER, self.cfg.issi, &[])];
        v.extend(self.affiliation(p::SUB_AFFILIATE, &self.cfg.groups));
        v
    }

    /// `SUB_AFFILIATE` / `SUB_DEAFFILIATE` for `groups`, with `mni` preceded by
    /// `SERVICE_GROUP_NETWORK` naming those that belong to another network.
    fn affiliation(&self, kind: u8, groups: &[u32]) -> Vec<Vec<u8>> {
        if groups.is_empty() {
            return Vec::new();
        }
        let mut v = Vec::new();
        if self.mni {
            let home = self.cfg.home_network.unwrap_or_default();
            let foreign: Vec<_> = groups
                .iter()
                .filter_map(|g| self.cfg.group_networks.get(g).filter(|n| **n != home && **n != Mni::default()).map(|n| (*g, *n)))
                .map(|(g, n)| serde_json::json!({ "gssi": g, "mcc": n.mcc, "mnc": n.mnc }))
                .collect();
            if !foreign.is_empty() {
                let json = serde_json::json!({ "issi": self.cfg.issi, "groups": foreign });
                v.push(p::build_service(p::SERVICE_GROUP_NETWORK, &json.to_string()));
            }
        }
        v.push(p::build_subscriber(kind, self.cfg.issi, groups));
        v
    }

    /// With `mni`: `SERVICE_CALL_NETWORK` before our own `GROUP_TX` on a group
    /// of another network.
    fn call_network_note(&self, w: &[u8]) -> Option<Vec<u8>> {
        if !self.mni || w.len() < 26 || w[0] != p::CLASS_CALL_CONTROL || w[1] != p::CALL_GROUP_TX {
            return None;
        }
        let id = Uuid::from_slice(&w[2..18]).ok()?;
        let gssi = u32::from_le_bytes(w[22..26].try_into().ok()?);
        let home = self.cfg.home_network.unwrap_or_default();
        let n = self.cfg.group_networks.get(&gssi).filter(|n| **n != home && **n != Mni::default())?;
        let json = serde_json::json!({ "uuid": id.to_string(), "group": { "gssi": gssi, "mcc": n.mcc, "mnc": n.mnc } });
        Some(p::build_service(p::SERVICE_CALL_NETWORK, &json.to_string()))
    }

    fn send_sds(&mut self, to: u32, data: Vec<u8>, bits: u16) -> Uuid {
        let id = Uuid::new_v4();
        self.out.push(p::build_short_transfer(&id, self.cfg.issi, to));
        self.out.push(p::build_frame(p::FRAME_SDS_TRANSFER, &id, bits, &data));
        id
    }

    fn command(&mut self, c: Command) -> bool {
        match c {
            Command::Ptt { pressed: true, group, priority } => {
                let o = self.engine.ptt_press(group, priority);
                self.apply(o)
            }
            Command::Ptt { pressed: false, .. } => {
                self.finish_voice();
                let o = self.engine.ptt_release();
                self.apply(o)
            }
            Command::Dial { issi, duplex, hook, priority } => {
                let o = self.engine.dial(issi, duplex, hook, priority);
                self.apply(o)
            }
            Command::DialExternal { number, priority } => {
                let o = self.engine.dial_external(&number, priority);
                self.apply(o)
            }
            Command::Answer => {
                let o = self.engine.answer();
                self.apply(o)
            }
            Command::Hangup => {
                let o = self.engine.hangup();
                self.apply(o)
            }
            Command::SelectGroup(g) => {
                let o = self.engine.select_group(g);
                self.apply(o)
            }
            Command::SetGroups { groups, selected } => {
                let removed: Vec<u32> = self.cfg.groups.iter().copied().filter(|g| !groups.contains(g)).collect();
                let added: Vec<u32> = groups.iter().copied().filter(|g| !self.cfg.groups.contains(g)).collect();
                let mut msgs = self.affiliation(p::SUB_DEAFFILIATE, &removed);
                msgs.extend(self.affiliation(p::SUB_AFFILIATE, &added));
                self.out.extend(msgs);
                self.cfg.groups = groups.clone();
                let o = self.engine.set_groups(groups, selected);
                self.apply(o)
            }
            Command::SetScanPriorities { high, low } => {
                let o = self.engine.set_scan_priorities(&high, &low);
                self.apply(o)
            }
            Command::SetGroupNetworks(n) => self.cfg.group_networks = n,
            Command::SendText { local_id, to, text, immediate, request_report } => {
                let mr = self.next_mr;
                self.next_mr = self.next_mr.wrapping_add(1);
                let (data, bits) = sds::build_text(&text, mr, request_report, immediate);
                let id = self.send_sds(to, data, bits);
                if request_report {
                    self.pending_reports.insert((to, mr), local_id);
                }
                self.pending_net.insert(id, local_id);
                self.emit(ClientEvent::MessageStatus { local_id, status: MessageStatus::Sent });
            }
            Command::SendLocation { to, location, reason } => {
                let (data, bits) = sds::build_lip_short(&location, reason);
                self.send_sds(to, data, bits);
            }
            Command::QuerySubscribers(issis) => {
                let json = serde_json::to_string(&issis).unwrap_or_else(|_| "[]".into());
                self.out.push(p::build_service(p::SERVICE_QUERY_SUBSCRIBERS, &json));
            }
            Command::Dtmf(d) => {
                if let Some(id) = self.engine.private_call().map(|c| c.id) {
                    self.out.push(p::build_frame(p::FRAME_DTMF, &id, 8, &[d]));
                }
            }
            Command::MicPcm(pcm) => {
                let Some(id) = self.engine.tx_call() else { return true };
                if self.encoder.as_ref().map(|(i, _)| *i) != Some(id) {
                    self.encoder = Some((id, VoiceEncoder::new()));
                }
                let frames = self.encoder.as_mut().unwrap().1.push_frames(&id, &pcm);
                self.tx_queue.push(frames);
            }
            Command::FastProbe(on) => self.fast_probe = on,
            Command::AckEmergencyClear { cleared } => {
                if self.emergency_clear {
                    self.out.push(p::build_emergency_clear_ack(self.cfg.issi, cleared));
                }
            }
            Command::SendStatus { to, status } => {
                if self.status_msg {
                    // Message first, then SHORT_TRANSFER and the 16 bits (big endian) with the same uuid.
                    let id = Uuid::new_v4();
                    self.out.push(p::build_status_msg(&id, status));
                    self.out.push(p::build_short_transfer(&id, self.cfg.issi, to));
                    self.out.push(p::build_frame(p::FRAME_SDS_TRANSFER, &id, 16, &status.to_be_bytes()));
                    self.status_sent.push((to, Instant::now()));
                }
            }
            Command::Shutdown => return false,
        }
        true
    }

    fn incoming(&mut self, raw: &[u8]) {
        let msg = match p::parse(raw) {
            Ok(m) => m,
            Err(e) => {
                log::warn!("dropping malformed Brew message: {e}");
                return;
            }
        };
        match &msg {
            Message::CallControl { state: p::CALL_SHORT_TRANSFER, id, payload: CallPayload::ShortTransfer { source, destination, .. } } => {
                self.sds_headers.insert(*id, (*source, *destination, Instant::now()));
            }
            Message::Frame { kind: p::FRAME_SDS_TRANSFER, id, data, .. } => self.on_sds(*id, data),
            Message::Frame { kind: p::FRAME_SDS_REPORT, id, data, .. } => {
                if let Some(local_id) = self.pending_net.remove(id) {
                    let status = match data.first() {
                        Some(0) => MessageStatus::NetworkAccepted,
                        s => MessageStatus::Failed { reason: format!("network status {s:?}") },
                    };
                    self.emit(ClientEvent::MessageStatus { local_id, status });
                }
            }
            Message::Frame { kind: p::FRAME_TRAFFIC_CHANNEL, id, data, .. } => {
                let o = self.engine.on_message(&msg);
                self.apply(o);
                if self.engine.focus() == Some(*id) && self.engine.tx_call() != Some(*id) || self.is_duplex_rx(*id) {
                    self.voice_arrival.frame(Instant::now());
                    let pcm = self.decoders.entry(*id).or_default().decode(data);
                    self.emit(ClientEvent::Audio { call: *id, pcm });
                }
            }
            Message::Service { kind: p::SERVICE_SUBSCRIBER_PROFILES, json } => {
                self.emit(ClientEvent::SubscriberProfiles { json: json.clone() })
            }
            Message::Service { kind: p::SERVICE_NETWORKS, json } if self.mni => self.emit(ClientEvent::Networks { json: json.clone() }),
            Message::Service { kind: p::SERVICE_GROUP_ACCESS, json } if self.group_access => self.emit(ClientEvent::GroupAccess { json: json.clone() }),
            Message::Service { kind: p::SERVICE_EMERGENCY_CLEAR, json } if self.emergency_clear => {
                // Only our own ISSI; anything else (or broken JSON) is dropped.
                if let Some((issi, by)) = p::parse_emergency_clear(json).filter(|(issi, _)| *issi == self.cfg.issi) {
                    self.emit(ClientEvent::EmergencyCleared { issi, by });
                }
            }
            Message::Service { kind: p::SERVICE_STATUS_MSG, json } if self.status_msg => {
                // Broken JSON (and an echo of the accept) is dropped.
                if let Some((id, status, acked, assign)) = p::parse_status_msg(json) {
                    self.status_marks.insert(id, (status, acked, assign, Instant::now()));
                }
            }
            Message::Service { kind: p::SERVICE_STATUS_LIST, json } if self.status_msg => self.emit(ClientEvent::StatusList { json: json.clone() }),
            // The group's network before a GROUP_TX: the GROUP_TX carries that
            // network's GSSI, which is how the app knows the group.
            Message::Service { kind: p::SERVICE_CALL_NETWORK, .. } => {}
            Message::Error { kind, .. } => self.emit(ClientEvent::ServerError { kind: *kind }),
            _ => {
                // Call control (a new talker, the end of a transmission) between
                // two voice frames: the pause is not a gap in running speech.
                if matches!(msg, Message::CallControl { .. }) {
                    self.voice_arrival.new_transmission();
                }
                let o = self.engine.on_message(&msg);
                self.apply(o);
            }
        }
    }

    /// In a connected duplex private call we both transmit and play.
    fn is_duplex_rx(&self, id: Uuid) -> bool {
        self.engine.private_call().is_some_and(|c| c.id == id && c.duplex && self.engine.focus() == Some(id))
    }

    fn on_sds(&mut self, id: Uuid, data: &[u8]) {
        let Some((from, to, _)) = self.sds_headers.remove(&id) else {
            log::warn!("SDS frame without SHORT_TRANSFER header, uuid {id}");
            return;
        };
        // Network-level delivery report back toward the originator.
        self.out.push(p::build_frame(p::FRAME_SDS_REPORT, &id, 8, &[0]));
        // Named as a status: only when the 16 bits are the ones the message named.
        let named = self.status_marks.remove(&id).filter(|(status, _, _, _)| data.len() == 2 && u16::from_be_bytes([data[0], data[1]]) == *status);
        if let Some((status, acked, assign, _)) = named {
            self.on_status(from, to, status, acked, assign);
            return;
        }
        match sds::parse_incoming(data) {
            Some(IncomingSds::Text { pid, text, immediate, message_reference, report_requested }) => {
                if let (true, Some(mr)) = (report_requested && to == self.cfg.issi, message_reference) {
                    let (r, bits) = sds::build_report(pid, sds::status::RECEIVED, mr);
                    self.send_sds(from, r, bits);
                }
                self.emit(ClientEvent::TextReceived { from, to, text, immediate });
            }
            Some(IncomingSds::Report { delivery_status, message_reference, .. }) => {
                if let Some(local_id) = self.pending_reports.remove(&(from, message_reference)) {
                    self.emit(ClientEvent::MessageStatus { local_id, status: MessageStatus::Delivered { status: delivery_status } });
                }
            }
            Some(IncomingSds::Location(report)) => self.emit(ClientEvent::LocationReceived { from, report }),
            Some(other) => log::debug!("unhandled SDS from {from}: {other:?}"),
            None => {}
        }
    }

    /// A named status: an answer to one we sent, or a status for the app.
    fn on_status(&mut self, from: u32, to: u32, status: u16, acked: bool, assign: bool) {
        if p::is_status_answer(status) {
            let now = Instant::now();
            self.status_sent.retain(|(_, t)| now.duration_since(*t) < STATUS_ANSWER_WINDOW);
            // The newest open status to that address; an answer nobody waits for is dropped.
            match self.status_sent.iter().rposition(|(a, _)| *a == from) {
                Some(i) => {
                    self.status_sent.remove(i);
                    self.emit(ClientEvent::StatusAnswer { from, code: status });
                }
                None => log::debug!("status answer 0x{status:04X} from {from} without an open status"),
            }
            return;
        }
        self.emit(ClientEvent::StatusReceived { from, to, status, acked, assign });
    }

    /// End of our transmission: send the padded tail and everything still
    /// queued, ahead of the call-release message that follows.
    fn finish_voice(&mut self) {
        let Some(id) = self.engine.tx_call() else { return };
        if let Some((eid, enc)) = self.encoder.as_mut() {
            if *eid == id {
                for p in enc.flush() {
                    self.tx_queue.push([p::build_frame(p::FRAME_TRAFFIC_CHANNEL, &id, (p.len() * 8) as u16, &p)]);
                }
            }
        }
        let rest = self.tx_queue.drain();
        self.out.extend(rest);
    }

    /// Releases one queued voice frame; called every [`VOICE_PACE`].
    fn pace_voice(&mut self) {
        // A call that ended (a full-duplex call has no TxEnded) leaves nothing behind.
        if self.engine.tx_call().is_none() {
            self.tx_queue.clear();
            return;
        }
        if let Some(f) = self.tx_queue.next() {
            self.out.push(f);
        }
    }

    /// Connection probe: sends the next ping when it is due and reports a
    /// ping that stayed unanswered.
    fn probe(&mut self, now: Instant) {
        let fast = self.fast_probe || self.engine.tx_call().is_some() || self.voice_arrival.active(now);
        match self.pinger.poll(now, fast) {
            Some(Probe::Send(payload)) => self.ping_out = Some(payload),
            Some(Probe::Missed) => self.report_quality(None),
            None => {}
        }
    }

    fn pong(&mut self, payload: &[u8], now: Instant) {
        if let Some(rtt) = self.pinger.pong(payload, now) {
            self.report_quality(Some(rtt.as_millis().min(u32::MAX as u128) as u32));
        }
    }

    fn report_quality(&mut self, rtt_ms: Option<u32>) {
        let v = self.voice_arrival.take();
        self.emit(ClientEvent::LinkQuality(LinkQuality {
            rtt_ms,
            missed: self.pinger.missed,
            jitter_ms: v.map(|v| v.jitter_ms),
            frames: v.map_or(0, |v| v.frames),
            late: v.map_or(0, |v| v.late),
            stalls: v.map_or(0, |v| v.stalls),
        }));
    }

    fn tick(&mut self) {
        let o = self.engine.tick(Instant::now());
        self.apply(o);
        self.sds_headers.retain(|_, (_, _, t)| t.elapsed() < SDS_HEADER_TTL);
        self.status_marks.retain(|_, (_, _, _, t)| t.elapsed() < STATUS_MARK_TTL);
        self.status_sent.retain(|(_, t)| t.elapsed() < STATUS_ANSWER_WINDOW);
    }
}

async fn flush(ws: &mut Ws, s: &mut Session) -> Result<(), tokio_tungstenite::tungstenite::Error> {
    for w in s.out.drain(..) {
        ws.feed(WsMsg::Binary(w.into())).await?;
    }
    if let Some(payload) = s.ping_out.take() {
        ws.feed(WsMsg::Ping(payload.into())).await?;
    }
    ws.flush().await
}

/// Waits between connection attempts: 1, 2, 4, 10 s, then every 30 s.
const RECONNECT_STEPS: [u64; 5] = [1, 2, 4, 10, 30];

/// The wait after one of `current` that failed.
fn next_backoff(current: Duration) -> Duration {
    let next = RECONNECT_STEPS.iter().copied().find(|s| *s > current.as_secs()).unwrap_or(RECONNECT_STEPS[RECONNECT_STEPS.len() - 1]);
    Duration::from_secs(next)
}

/// This many pings in a row without an answer: the connection is dead (a
/// network change the socket never heard of). It is dropped and set up anew.
const DEAD_AFTER_MISSED_PINGS: u32 = 3;

async fn run(cfg: ClientConfig, mut cmds: mpsc::UnboundedReceiver<Command>, events: mpsc::UnboundedSender<ClientEvent>) {
    let mut s = Session::new(cfg, events);
    let mut backoff = Duration::from_secs(1);
    loop {
        s.emit(ClientEvent::Connecting);
        let mut ws = match transport::connect(&s.cfg.endpoint).await {
            Ok((ws, offered)) => {
                s.mni = offered.iter().any(|e| e == p::EXT_MNI);
                s.group_access = offered.iter().any(|e| e == p::EXT_GROUP_ACCESS);
                s.emergency_clear = offered.iter().any(|e| e == p::EXT_EMERGENCY_CLEAR);
                s.status_msg = offered.iter().any(|e| e == p::EXT_STATUS_MSG);
                s.status_marks.clear();
                s.status_sent.clear();
                s.emit(ClientEvent::Extensions { offered });
                ws
            }
            Err(e) => {
                s.emit(ClientEvent::Disconnected { reason: e.to_string() });
                if matches!(e, transport::ConnectError::Unauthorized) {
                    backoff = Duration::from_secs(60);
                }
                // Keep draining commands while waiting so Shutdown works offline.
                let deadline = tokio::time::sleep(backoff);
                tokio::pin!(deadline);
                loop {
                    tokio::select! {
                        _ = &mut deadline => break,
                        c = cmds.recv() => match c {
                            None | Some(Command::Shutdown) => return,
                            // No link: a PTT press cannot reach the server, so it
                            // must not look granted either.
                            Some(Command::MicPcm(_)) | Some(Command::Ptt { pressed: true, .. }) => {}
                            Some(c) => { s.command(c); s.out.clear(); }
                        }
                    }
                }
                backoff = next_backoff(backoff);
                continue;
            }
        };
        backoff = Duration::from_secs(1);
        s.out.extend(s.registration());
        if flush(&mut ws, &mut s).await.is_err() {
            continue;
        }
        s.emit(ClientEvent::Connected);
        let mut tick = tokio::time::interval(TICK);
        let mut pace = tokio::time::interval(VOICE_PACE);
        pace.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut rereg = tokio::time::interval_at(tokio::time::Instant::now() + REREGISTER_EVERY, REREGISTER_EVERY);
        // A suspended app must not fire a burst of probes when it wakes up.
        let mut probe = tokio::time::interval(PROBE_TICK);
        probe.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        s.pinger = Pinger::default();
        s.voice_arrival = VoiceArrival::default();
        s.ping_out = None;
        let reason = loop {
            tokio::select! {
                m = ws.next() => match m {
                    Some(Ok(WsMsg::Binary(b))) => s.incoming(&b),
                    Some(Ok(WsMsg::Pong(b))) => s.pong(&b, Instant::now()),
                    Some(Ok(WsMsg::Close(f))) => break format!("server closed: {f:?}"),
                    Some(Ok(_)) => {}
                    Some(Err(e)) => break e.to_string(),
                    None => break "connection closed".into(),
                },
                c = cmds.recv() => match c {
                    None | Some(Command::Shutdown) => {
                        // Leave nothing open at the server: a call of ours
                        // and a transmission end before we deregister.
                        let o = s.engine.hangup();
                        s.apply(o);
                        let o = s.engine.ptt_release();
                        s.apply(o);
                        s.out.push(p::build_subscriber(p::SUB_DEREGISTER, s.cfg.issi, &[]));
                        let _ = flush(&mut ws, &mut s).await;
                        let _ = ws.close(None).await;
                        return;
                    }
                    Some(c) => { s.command(c); }
                },
                _ = tick.tick() => s.tick(),
                _ = pace.tick() => s.pace_voice(),
                _ = rereg.tick() => { let r = s.reregistration(); s.out.extend(r); }
                _ = probe.tick() => s.probe(Instant::now()),
            }
            if s.pinger.missed >= DEAD_AFTER_MISSED_PINGS {
                break "no answer from the server".into();
            }
            if let Err(e) = flush(&mut ws, &mut s).await {
                break e.to_string();
            }
        };
        // Calls do not survive a reconnect: tell the UI they ended.
        let o = s.engine.hangup();
        s.apply(o);
        let o = s.engine.ptt_release();
        s.apply(o);
        s.out.clear();
        s.tx_queue.clear();
        s.emit(ClientEvent::Disconnected { reason });
    }
}

#[cfg(test)]
mod reconnect_tests {
    use super::*;

    #[test]
    fn reconnect_waits_1_2_4_10_then_every_30_seconds() {
        let mut d = Duration::from_secs(1);
        let mut seen = vec![d.as_secs()];
        for _ in 0..6 {
            d = next_backoff(d);
            seen.push(d.as_secs());
        }
        assert_eq!(seen, vec![1, 2, 4, 10, 30, 30, 30]);
        // After a wrong password (60 s) it does not get faster again.
        assert_eq!(next_backoff(Duration::from_secs(60)), Duration::from_secs(30));
    }

    #[test]
    fn three_pings_without_an_answer_mean_a_dead_link() {
        let mut p = Pinger::default();
        let mut now = Instant::now();
        let mut missed = 0;
        for _ in 0..200 {
            if let Some(Probe::Missed) = p.poll(now, false) {
                missed += 1;
                if p.missed >= DEAD_AFTER_MISSED_PINGS {
                    break;
                }
            }
            now += Duration::from_millis(500);
        }
        assert_eq!(missed, 3);
        assert_eq!(p.missed, DEAD_AFTER_MISSED_PINGS);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn session(mni: bool) -> Session {
        let (tx, _rx) = mpsc::unbounded_channel();
        let cfg = ClientConfig {
            endpoint: Endpoint { url: String::new(), username: String::new(), password: String::new(), user_agent: String::new(), insecure_tls: false, mode: Default::default() },
            issi: 2040001,
            name: None,
            groups: vec![91, 2324],
            selected_group: Some(91),
            default_priority: 1,
            allow_preemption: true,
            home_network: Some(Mni { mcc: 901, mnc: 1638 }),
            group_networks: HashMap::from([(2324, Mni { mcc: 901, mnc: 9999 }), (91, Mni { mcc: 901, mnc: 1638 })]),
            tx_buffer_frames: TX_PRIME_FRAMES,
        };
        let mut s = Session::new(cfg, tx);
        s.mni = mni;
        s
    }

    fn kinds(v: &[Vec<u8>]) -> Vec<(u8, u8)> {
        v.iter().map(|w| (w[0], w[1])).collect()
    }

    /// Frames as an iOS input tap produces them: 100 ms of audio at a time,
    /// 60 ms per frame. Returns the slots (60 ms each) in which a frame went out.
    fn paced_slots(prime: bool) -> Vec<usize> {
        let mut pacer = VoicePacer::default();
        let (mut samples, mut made, mut sent) = (0usize, 0usize, Vec::new());
        for ms in 0..3000usize {
            if ms % 100 == 0 && ms > 0 && ms <= 2400 {
                samples += 800;
                let n = samples / 480 - made;
                made += n;
                pacer.push((0..n).map(|_| vec![0u8]));
                if !prime {
                    pacer.primed = true;
                }
            }
            if ms % 60 == 0 && pacer.next().is_some() {
                sent.push(ms / 60);
            }
        }
        sent
    }

    #[test]
    fn voice_frames_go_out_in_every_slot_despite_bursty_audio() {
        let sent = paced_slots(true);
        assert_eq!(sent.len(), 40, "2.4 s of audio = 40 frames");
        assert!(sent.windows(2).all(|w| w[1] == w[0] + 1), "a gap in {sent:?}");
        assert!(sent[0] * 60 <= 300, "starts within 300 ms");
        // Without the reserve the same audio leaves gaps (each one a beep on the radio).
        let raw = paced_slots(false);
        assert!(raw.windows(2).any(|w| w[1] != w[0] + 1));
    }

    #[test]
    fn a_larger_transmit_buffer_holds_more_frames_before_sending() {
        let mut pacer = VoicePacer::new(10);
        pacer.push((0..9).map(|_| vec![0u8]));
        assert!(pacer.next().is_none(), "9 of 10 frames: still holding");
        pacer.push([vec![0u8]]);
        assert!(pacer.next().is_some());
        assert_eq!(VoicePacer::new(0).prime, TX_PRIME_FRAMES, "never below 180 ms");
        assert_eq!(VoicePacer::new(100).prime, TX_PRIME_FRAMES_MAX, "never above about 1 s");
        // The queue cap leaves room for the buffer.
        let mut big = VoicePacer::new(TX_PRIME_FRAMES_MAX);
        big.push((0..TX_PRIME_FRAMES_MAX + 8).map(|_| vec![0u8]));
        assert_eq!(big.queue.len(), MAX_TX_QUEUE.max(TX_PRIME_FRAMES_MAX + 8));
    }

    #[test]
    fn periodic_reregistration_affiliates_again() {
        let s = session(false);
        assert_eq!(kinds(&s.reregistration()), vec![(p::CLASS_SUBSCRIBER, p::SUB_REREGISTER), (p::CLASS_SUBSCRIBER, p::SUB_AFFILIATE)]);
    }

    #[test]
    fn without_the_offer_no_network_messages() {
        let s = session(false);
        assert_eq!(kinds(&s.registration()), vec![(p::CLASS_SUBSCRIBER, p::SUB_REGISTER), (p::CLASS_SUBSCRIBER, p::SUB_AFFILIATE)]);
    }

    #[test]
    fn with_group_access_offered_the_table_is_asked_for_after_register() {
        let mut s = session(false);
        s.group_access = true;
        assert_eq!(
            kinds(&s.registration()),
            vec![(p::CLASS_SUBSCRIBER, p::SUB_REGISTER), (p::CLASS_SERVICE, p::SERVICE_GROUP_ACCESS), (p::CLASS_SUBSCRIBER, p::SUB_AFFILIATE)]
        );
        assert_eq!(&s.registration()[1][2..], b"{}\0");
    }

    #[test]
    fn with_emergency_clear_offered_it_is_taken_after_register_and_only_our_issi_counts() {
        let (tx, mut rx) = mpsc::unbounded_channel();
        let mut s = session(false);
        s.events = tx;
        // Not offered: nothing sent, a 0x2A is ignored, no confirmation goes out.
        s.incoming(&p::build_service(p::SERVICE_EMERGENCY_CLEAR, r#"{"issi":2040001}"#));
        s.command(Command::AckEmergencyClear { cleared: true });
        assert!(rx.try_recv().is_err());
        assert!(s.out.is_empty());

        s.emergency_clear = true;
        s.group_access = true;
        assert_eq!(
            kinds(&s.registration()),
            vec![
                (p::CLASS_SUBSCRIBER, p::SUB_REGISTER),
                (p::CLASS_SERVICE, p::SERVICE_GROUP_ACCESS),
                (p::CLASS_SERVICE, p::SERVICE_EMERGENCY_CLEAR),
                (p::CLASS_SUBSCRIBER, p::SUB_AFFILIATE)
            ]
        );
        assert_eq!(s.registration()[2], [0xF4, 0x2A, 0x7B, 0x7D, 0x00]);

        s.incoming(&p::build_service(p::SERVICE_EMERGENCY_CLEAR, r#"{"issi":2040002,"by":"dispatch"}"#));
        s.incoming(&p::build_service(p::SERVICE_EMERGENCY_CLEAR, "{nope"));
        assert!(rx.try_recv().is_err(), "another ISSI and broken JSON are dropped");
        s.incoming(&p::build_service(p::SERVICE_EMERGENCY_CLEAR, r#"{"issi":2040001,"by":"dispatch"}"#));
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::EmergencyCleared { issi: 2040001, by: Some("dispatch".into()) });
        s.incoming(&p::build_service(p::SERVICE_EMERGENCY_CLEAR, r#"{"issi":2040001,"new":{"x":1}}"#));
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::EmergencyCleared { issi: 2040001, by: None });

        s.command(Command::AckEmergencyClear { cleared: false });
        assert_eq!(s.out.last().unwrap(), &p::build_emergency_clear_ack(2040001, false));
    }

    #[test]
    fn with_mni_only_groups_outside_the_home_network_are_named() {
        let s = session(true);
        let r = s.registration();
        assert_eq!(
            kinds(&r),
            vec![
                (p::CLASS_SERVICE, p::SERVICE_MS_NETWORK),
                (p::CLASS_SUBSCRIBER, p::SUB_REGISTER),
                (p::CLASS_SERVICE, p::SERVICE_GROUP_NETWORK),
                (p::CLASS_SUBSCRIBER, p::SUB_AFFILIATE)
            ]
        );
        let Message::Service { json, .. } = p::parse(&r[2]).unwrap() else { panic!() };
        let v: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(v["groups"], serde_json::json!([{ "gssi": 2324, "mcc": 901, "mnc": 9999 }]), "91 is in the home network");
        let Message::Service { json, .. } = p::parse(&r[0]).unwrap() else { panic!() };
        assert!(json.contains("\"mnc\":1638"));
    }

    /// What the server sends for a status: the message, then SHORT_TRANSFER and the 16 bits.
    fn status_in(s: &mut Session, from: u32, to: u32, status: u16, acked: bool) {
        let id = Uuid::new_v4();
        let json = serde_json::json!({ "uuid": id.to_string(), "status": status, "acked": acked }).to_string();
        s.incoming(&p::build_service(p::SERVICE_STATUS_MSG, &json));
        s.incoming(&p::build_short_transfer(&id, from, to));
        s.incoming(&p::build_frame(p::FRAME_SDS_TRANSFER, &id, 16, &status.to_be_bytes()));
    }

    fn plain_16(s: &mut Session, from: u32, to: u32, status: u16) {
        let id = Uuid::new_v4();
        s.incoming(&p::build_short_transfer(&id, from, to));
        s.incoming(&p::build_frame(p::FRAME_SDS_TRANSFER, &id, 16, &status.to_be_bytes()));
    }

    #[test]
    fn without_status_msg_nothing_changes() {
        let (tx, mut rx) = mpsc::unbounded_channel();
        let mut s = session(false);
        s.events = tx;
        assert!(!kinds(&s.registration()).contains(&(p::CLASS_SERVICE, p::SERVICE_STATUS_MSG)));
        s.incoming(&p::build_service(p::SERVICE_STATUS_LIST, r#"{"list":[],"dispatch":[9001]}"#));
        status_in(&mut s, 2040002, 2040001, 0x8001, false);
        assert!(rx.try_recv().is_err(), "no list, no status without the accept");
        s.out.clear();
        s.command(Command::SendStatus { to: 9001, status: 0x8002 });
        assert!(s.out.is_empty(), "nothing is sent without the offer");
    }

    #[test]
    fn with_status_msg_the_offer_is_taken_and_the_list_passed_on() {
        let (tx, mut rx) = mpsc::unbounded_channel();
        let mut s = session(false);
        s.events = tx;
        s.status_msg = true;
        let reg = s.registration();
        assert_eq!(kinds(&reg), vec![(p::CLASS_SUBSCRIBER, p::SUB_REGISTER), (p::CLASS_SERVICE, p::SERVICE_STATUS_MSG), (p::CLASS_SUBSCRIBER, p::SUB_AFFILIATE)]);
        assert_eq!(reg[1], [0xF4, 0x2D, 0x7B, 0x7D, 0x00]);
        let list = r#"{"list":[{"value":32769,"name":"Einsatzbereit","color":"green"}],"dispatch":[9001,9000]}"#;
        s.incoming(&p::build_service(p::SERVICE_STATUS_LIST, list));
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::StatusList { json: list.into() });
    }

    #[test]
    fn a_named_16_bit_sds_arrives_as_a_status() {
        let (tx, mut rx) = mpsc::unbounded_channel();
        let mut s = session(false);
        s.events = tx;
        s.status_msg = true;
        // PDF case 1: a radio sends 0x8001 to the app.
        status_in(&mut s, 2040002, 2040001, 0x8001, false);
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::StatusReceived { from: 2040002, to: 2040001, status: 0x8001, acked: false, assign: false });
        assert_eq!(s.out.last().unwrap()[..2], [p::CLASS_FRAME, p::FRAME_SDS_REPORT], "the SDS is still confirmed to the network");
        // Case 2: to group 91, already answered by the station.
        status_in(&mut s, 2040002, 91, 0x8003, true);
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::StatusReceived { from: 2040002, to: 91, status: 0x8003, acked: true, assign: false });
        // The dashboard assigns one to a group (brew-server 26.12.40): `assign` comes along.
        let id = Uuid::new_v4();
        s.incoming(&p::build_service(p::SERVICE_STATUS_MSG, &format!(r#"{{"uuid":"{id}","status":32772,"acked":false,"assign":true}}"#)));
        s.incoming(&p::build_short_transfer(&id, 9000, 91));
        s.incoming(&p::build_frame(p::FRAME_SDS_TRANSFER, &id, 16, &0x8004u16.to_be_bytes()));
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::StatusReceived { from: 9000, to: 91, status: 0x8004, acked: false, assign: true });
        // Plain 16 bits, a broken message, and bits that differ from the message are no status.
        plain_16(&mut s, 2040002, 2040001, 0x8001);
        s.incoming(&p::build_service(p::SERVICE_STATUS_MSG, "{broken"));
        let id = Uuid::new_v4();
        s.incoming(&p::build_status_msg(&id, 0x8001));
        s.incoming(&p::build_short_transfer(&id, 2040002, 2040001));
        s.incoming(&p::build_frame(p::FRAME_SDS_TRANSFER, &id, 16, &0x8002u16.to_be_bytes()));
        assert!(rx.try_recv().is_err());
        assert!(s.status_marks.is_empty(), "every mark is used up by its SDS");
        // A callback request is a status like any other for the app.
        status_in(&mut s, 2040002, 2040001, 0xFEFF, false);
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::StatusReceived { from: 2040002, to: 2040001, status: 0xFEFF, acked: false, assign: false });
    }

    #[test]
    fn send_status_goes_out_as_message_header_and_16_bits_with_one_uuid() {
        let mut s = session(false);
        s.status_msg = true;
        s.command(Command::SendStatus { to: 2040002, status: 0x8002 });
        assert_eq!(kinds(&s.out), vec![(p::CLASS_SERVICE, p::SERVICE_STATUS_MSG), (p::CLASS_CALL_CONTROL, p::CALL_SHORT_TRANSFER), (p::CLASS_FRAME, p::FRAME_SDS_TRANSFER)]);
        let Message::Service { json, .. } = p::parse(&s.out[0]).unwrap() else { panic!() };
        let (uuid, status, acked, _) = p::parse_status_msg(&json).unwrap();
        assert_eq!((status, acked), (0x8002, false));
        let Message::CallControl { id, payload: CallPayload::ShortTransfer { source, destination, .. }, .. } = p::parse(&s.out[1]).unwrap() else { panic!() };
        assert_eq!((id, source, destination), (uuid, 2040001, 2040002));
        assert_eq!(p::parse(&s.out[2]).unwrap(), Message::Frame { kind: p::FRAME_SDS_TRANSFER, id: uuid, length_bits: 16, data: vec![0x80, 0x02] });
    }

    #[test]
    fn answers_are_matched_to_the_newest_open_status_to_that_address() {
        let (tx, mut rx) = mpsc::unbounded_channel();
        let mut s = session(false);
        s.events = tx;
        s.status_msg = true;
        s.command(Command::SendStatus { to: 9001, status: 0x8001 });
        s.command(Command::SendStatus { to: 9001, status: 0x8002 });
        // From another address, or one nobody waits for: dropped.
        status_in(&mut s, 2040009, 2040001, 0xFE05, false);
        assert!(rx.try_recv().is_err());
        status_in(&mut s, 9001, 2040001, 0xFE00, false);
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::StatusAnswer { from: 9001, code: 0xFE00 });
        status_in(&mut s, 9001, 2040001, 0xFE05, false);
        assert_eq!(rx.try_recv().unwrap(), ClientEvent::StatusAnswer { from: 9001, code: 0xFE05 });
        status_in(&mut s, 9001, 2040001, 0xFE00, false);
        assert!(rx.try_recv().is_err(), "both statuses are answered");
        // Older than the window: no longer matched.
        s.command(Command::SendStatus { to: 9001, status: 0x8001 });
        s.status_sent[0].1 -= STATUS_ANSWER_WINDOW + Duration::from_secs(1);
        status_in(&mut s, 9001, 2040001, 0xFE00, false);
        assert!(rx.try_recv().is_err());
    }
}

