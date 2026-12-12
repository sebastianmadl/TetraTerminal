//! Call control engine: group calls (half duplex, PTT), private calls
//! (simplex or full duplex, hook or direct), call priority and pre-emption.
//!
//! Pure state machine: feed it user commands, received Brew messages and
//! clock ticks; it returns wire messages to send and events for the UI/audio
//! layer. No I/O, so every flow is unit-tested below.
//!
//! Priority (ETSI EN 300 392-2 clause 14.8.? "Call priority", 4 bits):
//! 0 = not defined, 1..=11 normal levels, 12..=14 pre-emptive, 15 = emergency
//! (pre-emptive, highest). Higher number wins, which is also brew-server's
//! default `higher_priority_number_wins`.

use crate::protocol::{self as p, cause, CallPayload, CircularCall, GroupTransmission, Message};
use std::collections::BTreeMap;
use std::time::{Duration, Instant};
use uuid::Uuid;

pub const PRIORITY_PREEMPTIVE_MIN: u8 = 12;
pub const PRIORITY_EMERGENCY: u8 = 15;

const SETUP_TIMEOUT: Duration = Duration::from_secs(30);
const RING_TIMEOUT: Duration = Duration::from_secs(60);
/// A group transmission with no traffic for this long is considered over even
/// if the GROUP_IDLE was lost.
const RX_STALE: Duration = Duration::from_secs(6);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Direction {
    Outgoing,
    Incoming,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PrivateState {
    /// Outgoing: SETUP_REQUEST sent.
    Setup,
    /// Outgoing: callee accepted the setup.
    Proceeding,
    /// Outgoing: callee is ringing (play ringback).
    Alerting,
    /// Incoming: ringing here, waiting for the user to answer.
    Ringing,
    /// Incoming: answered, CONNECT_REQUEST sent, waiting for CONNECT_CONFIRM.
    Connecting,
    Connected,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Floor {
    Idle,
    Me,
    Peer,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PrivateCall {
    pub id: Uuid,
    pub peer: u32,
    pub peer_name: Option<String>,
    /// External (non-TETRA) number: the SIP/PSTN side of a gateway call.
    pub number: Option<String>,
    pub direction: Direction,
    pub state: PrivateState,
    pub duplex: bool,
    pub hook: bool,
    pub priority: u8,
    /// Simplex only; duplex calls are always full duplex once connected.
    pub floor: Floor,
    since: Instant,
}

#[derive(Debug, Clone, PartialEq)]
pub struct GroupActivity {
    pub id: Uuid,
    pub gssi: u32,
    pub talker: u32,
    pub talker_name: Option<String>,
    pub priority: u8,
    last_seen: Instant,
}

impl GroupActivity {
    pub fn is_emergency(&self) -> bool {
        self.priority >= PRIORITY_EMERGENCY
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum CallEvent {
    GroupTxStarted { gssi: u32, talker: u32, talker_name: Option<String>, priority: u8, id: Uuid },
    GroupTxEnded { gssi: u32, id: Uuid, cause: u8 },
    /// Our own PTT result.
    TxGranted { id: Uuid },
    TxDenied { reason: String },
    TxEnded { id: Uuid, preempted: bool },
    PrivateUpdated(PrivateCall),
    PrivateEnded { id: Uuid, peer: u32, cause: u8 },
    /// Which call's audio the speaker should play now (None = silence).
    Focus(Option<Uuid>),
}

#[derive(Debug, Clone, PartialEq)]
pub enum Output {
    Send(Vec<u8>),
    Event(CallEvent),
}

#[derive(Debug, Clone)]
pub struct CallConfig {
    pub issi: u32,
    pub name: Option<String>,
    pub default_priority: u8,
    /// Let pre-emptive (12..=15) calls tear down lower-priority calls here.
    pub allow_preemption: bool,
}

#[derive(Debug, Clone, PartialEq)]
enum Tx {
    Group { id: Uuid, gssi: u32 },
    Private { id: Uuid },
}

pub struct CallEngine {
    cfg: CallConfig,
    selected_group: Option<u32>,
    groups: Vec<u32>,
    activity: BTreeMap<u32, GroupActivity>,
    private: Option<PrivateCall>,
    tx: Option<Tx>,
    focus: Option<Uuid>,
    /// The talkgroup the user switched away from while a call ran there, and
    /// until when its calls stay silent (see [`LEFT_GROUP_HOLD`]).
    left: Option<(u32, Instant)>,
    /// Group calls running on talkgroups we are not affiliated to right now,
    /// kept silently: the server may already have counted this connection in
    /// (routing without affiliation, or still in the call from before we
    /// left the group), and then sends no new GROUP_TX when we affiliate.
    /// Affiliating to the group takes the call over (late entry).
    dormant: BTreeMap<u32, GroupActivity>,
    /// A call someone else began on the group we are transmitting to. A
    /// second GROUP_TX on a group is not a pre-emption (a server that takes
    /// our floor ends our call with a GROUP_IDLE for our own id), so we keep
    /// transmitting and hear this call once ours has ended, if it still runs.
    waiting: Option<GroupActivity>,
    /// Scan priority per talkgroup (see [`SCAN_HIGH`]); groups not listed are
    /// [`SCAN_NORMAL`]. The selected group always counts as high.
    scan_rank: BTreeMap<u32, u8>,
}

/// Scan priorities: among group calls of the same call priority, a call on a
/// group with a higher scan priority is heard and takes over from a lower
/// one; at the same level the call already heard stays. Emergency (call
/// priority) still comes first.
pub const SCAN_LOW: u8 = 0;
pub const SCAN_NORMAL: u8 = 1;
pub const SCAN_HIGH: u8 = 2;

/// Changing the talkgroup by hand ends the call heard on the device. With
/// scanning the old group is still affiliated, so the conversation there is
/// kept silent until it has been quiet for this long; otherwise its next over
/// would pull the radio straight back. Emergency calls are always heard.
pub const LEFT_GROUP_HOLD: Duration = Duration::from_secs(15);

impl CallEngine {
    pub fn new(cfg: CallConfig) -> Self {
        Self { cfg, selected_group: None, groups: Vec::new(), activity: BTreeMap::new(), private: None, tx: None, focus: None, left: None, dormant: BTreeMap::new(), waiting: None, scan_rank: BTreeMap::new() }
    }

    pub fn issi(&self) -> u32 {
        self.cfg.issi
    }
    pub fn set_groups(&mut self, groups: Vec<u32>, selected: Option<u32>) -> Vec<Output> {
        self.groups = groups;
        let selected = selected.or(self.groups.first().copied());
        let mut out = Vec::new();
        self.change_group(selected);
        // A call on a group we are no longer in is over for us.
        let my_tx = match &self.tx {
            Some(Tx::Group { gssi, .. }) => Some(*gssi),
            _ => None,
        };
        let gone: Vec<u32> = self.activity.keys().copied().filter(|g| !self.groups.contains(g) && Some(*g) != my_tx).collect();
        for gssi in gone {
            if let Some(a) = self.activity.remove(&gssi) {
                out.push(Output::Event(CallEvent::GroupTxEnded { gssi, id: a.id, cause: 0 }));
                self.dormant.insert(gssi, a);
            }
        }
        // Late entry: a call already running on a group we just joined is
        // heard from here on (its remaining frames reach us).
        let joined: Vec<u32> = self.dormant.keys().copied().filter(|g| self.groups.contains(g) && !self.activity.contains_key(g)).collect();
        for gssi in joined {
            if let Some(a) = self.dormant.remove(&gssi) {
                out.push(Output::Event(CallEvent::GroupTxStarted {
                    gssi,
                    talker: a.talker,
                    talker_name: a.talker_name.clone(),
                    priority: a.priority,
                    id: a.id,
                }));
                self.activity.insert(gssi, a);
            }
        }
        self.dormant.retain(|g, _| !self.groups.contains(g));
        self.refocus(&mut out);
        out
    }
    /// Scan priorities of the talkgroups: `high` and `low`, the rest normal.
    pub fn set_scan_priorities(&mut self, high: &[u32], low: &[u32]) -> Vec<Output> {
        self.scan_rank.clear();
        self.scan_rank.extend(low.iter().map(|g| (*g, SCAN_LOW)));
        self.scan_rank.extend(high.iter().map(|g| (*g, SCAN_HIGH)));
        let mut out = Vec::new();
        self.refocus(&mut out);
        out
    }
    fn scan_rank(&self, gssi: u32) -> u8 {
        if Some(gssi) == self.selected_group {
            SCAN_HIGH
        } else {
            self.scan_rank.get(&gssi).copied().unwrap_or(SCAN_NORMAL)
        }
    }
    pub fn select_group(&mut self, gssi: u32) -> Vec<Output> {
        self.change_group(Some(gssi));
        let mut out = Vec::new();
        self.refocus(&mut out);
        out
    }

    /// The user picked another talkgroup: the group call heard right now is
    /// left, the radio is on the new group at once.
    fn change_group(&mut self, selected: Option<u32>) {
        if selected == self.selected_group {
            return;
        }
        let heard = self.focus.and_then(|f| self.activity.values().find(|a| a.id == f)).map(|a| a.gssi);
        self.selected_group = selected;
        match heard {
            Some(g) if Some(g) != selected => self.left = Some((g, Instant::now() + LEFT_GROUP_HOLD)),
            _ if self.left.is_some_and(|(g, _)| Some(g) == selected) => self.left = None,
            _ => {}
        }
    }

    /// Whether a call on `gssi` stays silent because the user left that group.
    fn is_left(&self, a: &GroupActivity) -> bool {
        !a.is_emergency() && self.left.is_some_and(|(g, until)| g == a.gssi && Instant::now() < until)
    }
    pub fn selected_group(&self) -> Option<u32> {
        self.selected_group
    }
    pub fn private_call(&self) -> Option<&PrivateCall> {
        self.private.as_ref()
    }
    pub fn group_activity(&self) -> impl Iterator<Item = &GroupActivity> {
        self.activity.values()
    }
    /// Call id our microphone audio must be sent on, if we hold a floor.
    pub fn tx_call(&self) -> Option<Uuid> {
        match (&self.tx, &self.private) {
            (Some(Tx::Group { id, .. }) | Some(Tx::Private { id }), _) => Some(*id),
            (None, Some(pc)) if pc.state == PrivateState::Connected && pc.duplex => Some(pc.id),
            _ => None,
        }
    }
    pub fn focus(&self) -> Option<Uuid> {
        self.focus
    }

    fn busy_priority(&self) -> Option<u8> {
        let private = self.private.as_ref().map(|c| c.priority);
        let tx = match &self.tx {
            Some(Tx::Group { gssi, .. }) => self.activity.get(gssi).map(|a| a.priority),
            _ => None,
        };
        private.into_iter().chain(tx).max()
    }

    fn can_preempt(&self, incoming: u8, current: u8) -> bool {
        self.cfg.allow_preemption && incoming >= PRIORITY_PREEMPTIVE_MIN && incoming > current
    }

    // ───────────────────────── user commands ─────────────────────────

    /// PTT pressed. In a simplex private call it requests that call's floor,
    /// otherwise it starts a transmission on `gssi` (or the selected group)
    /// at `priority` (15 = emergency call), or at the default priority.
    pub fn ptt_press(&mut self, gssi: Option<u32>, priority: Option<u8>) -> Vec<Output> {
        let mut out = Vec::new();
        if self.tx.is_some() {
            return out;
        }
        if let Some(pc) = &mut self.private {
            if pc.state != PrivateState::Connected {
                out.push(Output::Event(CallEvent::TxDenied { reason: "private call not connected".into() }));
                return out;
            }
            if pc.duplex {
                return out; // full duplex: microphone is always live
            }
            if pc.floor == Floor::Peer {
                out.push(Output::Event(CallEvent::TxDenied { reason: "other party is talking".into() }));
                return out;
            }
            pc.floor = Floor::Me;
            let id = pc.id;
            out.push(Output::Send(p::build_grant(p::CALL_SIMPLEX_GRANTED, &id, 0, 0)));
            self.tx = Some(Tx::Private { id });
            out.push(Output::Event(CallEvent::TxGranted { id }));
            out.push(Output::Event(CallEvent::PrivateUpdated(self.private.clone().unwrap())));
            return out;
        }
        let Some(gssi) = gssi.or(self.selected_group) else {
            out.push(Output::Event(CallEvent::TxDenied { reason: "no talkgroup selected".into() }));
            return out;
        };
        let priority = priority.unwrap_or(self.cfg.default_priority).min(PRIORITY_EMERGENCY);
        if let Some(a) = self.activity.get(&gssi)
            && a.talker != self.cfg.issi && priority <= a.priority {
                out.push(Output::Event(CallEvent::TxDenied { reason: format!("{} is talking", a.talker) }));
                return out;
            }
        let id = Uuid::new_v4();
        let g = GroupTransmission { source: self.cfg.issi, destination: gssi, priority, access: 0, service: 0, mnemonic: self.cfg.name.clone() };
        out.push(Output::Send(p::build_group_tx(&id, &g)));
        self.activity.insert(
            gssi,
            GroupActivity { id, gssi, talker: self.cfg.issi, talker_name: self.cfg.name.clone(), priority, last_seen: Instant::now() },
        );
        self.tx = Some(Tx::Group { id, gssi });
        out.push(Output::Event(CallEvent::TxGranted { id }));
        self.refocus(&mut out);
        out
    }

    pub fn ptt_release(&mut self) -> Vec<Output> {
        let mut out = Vec::new();
        match self.tx.take() {
            Some(Tx::Group { id, gssi }) => {
                out.push(Output::Send(p::build_cause(p::CALL_GROUP_IDLE, &id, cause::NOT_DEFINED)));
                if self.activity.get(&gssi).is_some_and(|a| a.id == id) {
                    self.activity.remove(&gssi);
                }
                out.push(Output::Event(CallEvent::TxEnded { id, preempted: false }));
                self.resume_waiting(&mut out);
            }
            Some(Tx::Private { id }) => {
                out.push(Output::Send(p::build_grant(p::CALL_SIMPLEX_IDLE, &id, 0, 0)));
                if let Some(pc) = &mut self.private {
                    pc.floor = Floor::Idle;
                    out.push(Output::Event(CallEvent::PrivateUpdated(pc.clone())));
                }
                out.push(Output::Event(CallEvent::TxEnded { id, preempted: false }));
            }
            None => {}
        }
        self.refocus(&mut out);
        out
    }

    /// Start a private call. `hook` = the callee must answer (phone-style);
    /// otherwise a direct call that connects straight away.
    pub fn dial(&mut self, peer: u32, duplex: bool, hook: bool, priority: Option<u8>) -> Vec<Output> {
        self.dial_target(peer, None, duplex, hook, priority)
    }

    /// Call a number outside the TETRA network (phone/PBX via the server's SIP
    /// gateway). Per brew-server: `destination` = 0 and the digits travel in the
    /// ASCII `number` field, which the server matches against its voice routes.
    /// Gateway calls are always full duplex with hook signalling.
    pub fn dial_external(&mut self, number: &str, priority: Option<u8>) -> Vec<Output> {
        let digits: String = number.chars().filter(|c| c.is_ascii_digit() || matches!(c, '*' | '#' | '+')).take(31).collect();
        if digits.is_empty() {
            return vec![Output::Event(CallEvent::TxDenied { reason: "no number to dial".into() })];
        }
        self.dial_target(0, Some(digits), true, true, priority)
    }

    fn dial_target(&mut self, peer: u32, number: Option<String>, duplex: bool, hook: bool, priority: Option<u8>) -> Vec<Output> {
        let mut out = Vec::new();
        let priority = priority.unwrap_or(self.cfg.default_priority);
        if self.private.is_some() {
            out.push(Output::Event(CallEvent::TxDenied { reason: "already in a private call".into() }));
            return out;
        }
        if self.tx.is_some() {
            out.extend(self.ptt_release());
        }
        let id = Uuid::new_v4();
        let c = CircularCall {
            source: self.cfg.issi,
            destination: peer,
            priority,
            duplex: duplex as u8,
            method: hook as u8,
            number: number.clone().unwrap_or_default(),
            mnemonic: self.cfg.name.clone(),
            ..Default::default()
        };
        out.push(Output::Send(p::build_circular(p::CALL_SETUP_REQUEST, &id, &c)));
        let pc = PrivateCall {
            id,
            peer,
            peer_name: None,
            number,
            direction: Direction::Outgoing,
            state: PrivateState::Setup,
            duplex,
            hook,
            priority,
            floor: Floor::Idle,
            since: Instant::now(),
        };
        out.push(Output::Event(CallEvent::PrivateUpdated(pc.clone())));
        self.private = Some(pc);
        self.refocus(&mut out);
        out
    }

    pub fn answer(&mut self) -> Vec<Output> {
        let mut out = Vec::new();
        let issi = self.cfg.issi;
        let Some(pc) = self.private.as_mut().filter(|c| c.state == PrivateState::Ringing) else { return out };
        out.push(Output::Send(connect_request(pc, issi)));
        pc.state = PrivateState::Connecting;
        pc.since = Instant::now();
        out.push(Output::Event(CallEvent::PrivateUpdated(pc.clone())));
        out
    }

    /// Hang up / reject the private call.
    pub fn hangup(&mut self) -> Vec<Output> {
        let mut out = Vec::new();
        if let Some(pc) = &self.private {
            let wire = if pc.state == PrivateState::Ringing {
                p::build_cause(p::CALL_SETUP_REJECT, &pc.id, cause::CALLED_PARTY_REJECTED)
            } else {
                p::build_cause(p::CALL_RELEASE, &pc.id, cause::USER_REQUESTED)
            };
            out.push(Output::Send(wire));
            self.end_private(cause::USER_REQUESTED, &mut out);
        }
        out
    }

    fn end_private(&mut self, c: u8, out: &mut Vec<Output>) {
        if let Some(pc) = self.private.take() {
            if matches!(self.tx, Some(Tx::Private { id }) if id == pc.id) {
                self.tx = None;
                out.push(Output::Event(CallEvent::TxEnded { id: pc.id, preempted: c == cause::PRE_EMPTIVE_USE }));
            }
            out.push(Output::Event(CallEvent::PrivateEnded { id: pc.id, peer: pc.peer, cause: c }));
        }
        self.refocus(out);
    }

    /// Release whatever lower-priority activity stands in the way of an
    /// incoming pre-emptive call.
    fn preempt_local(&mut self, out: &mut Vec<Output>) {
        if let Some(pc) = &self.private {
            out.push(Output::Send(p::build_cause(p::CALL_RELEASE, &pc.id, cause::PRE_EMPTIVE_USE)));
            self.end_private(cause::PRE_EMPTIVE_USE, out);
        }
        if let Some(Tx::Group { id, gssi }) = self.tx.take() {
            out.push(Output::Send(p::build_cause(p::CALL_GROUP_IDLE, &id, cause::PRE_EMPTIVE_USE)));
            self.activity.remove(&gssi);
            out.push(Output::Event(CallEvent::TxEnded { id, preempted: true }));
            self.resume_waiting(out);
        }
    }

    /// Our group transmission is over: the call that began on that group
    /// meanwhile (see `waiting`) is heard from here on, if it still runs.
    fn resume_waiting(&mut self, out: &mut Vec<Output>) {
        let Some(a) = self.waiting.take() else { return };
        if a.last_seen.elapsed() > RX_STALE || self.activity.contains_key(&a.gssi) || !self.groups.contains(&a.gssi) {
            return;
        }
        out.push(Output::Event(CallEvent::GroupTxStarted { gssi: a.gssi, talker: a.talker, talker_name: a.talker_name.clone(), priority: a.priority, id: a.id }));
        self.activity.insert(a.gssi, a);
    }

    // ───────────────────────── network input ─────────────────────────

    pub fn on_message(&mut self, msg: &Message) -> Vec<Output> {
        let mut out = Vec::new();
        match msg {
            Message::CallControl { state, id, payload } => self.on_call_control(*state, *id, payload, &mut out),
            Message::Frame { kind: p::FRAME_TRAFFIC_CHANNEL, id, .. } => {
                for a in self.activity.values_mut().chain(self.dormant.values_mut()).chain(self.waiting.iter_mut()) {
                    if a.id == *id {
                        a.last_seen = Instant::now();
                    }
                }
            }
            _ => {}
        }
        out
    }

    fn on_call_control(&mut self, state: u8, id: Uuid, payload: &CallPayload, out: &mut Vec<Output>) {
        match (state, payload) {
            (p::CALL_GROUP_TX, CallPayload::Group(g)) => self.on_group_tx(id, g, out),
            (p::CALL_GROUP_IDLE, _) => {
                let c = if let CallPayload::Cause(c) = payload { *c } else { 0 };
                if let Some(Tx::Group { id: my, gssi }) = &self.tx
                    && *my == id {
                        // The server took our floor (pre-empted by a higher-priority talker).
                        let (my, gssi) = (*my, *gssi);
                        self.tx = None;
                        if self.activity.get(&gssi).is_some_and(|a| a.id == my) {
                            self.activity.remove(&gssi);
                        }
                        out.push(Output::Event(CallEvent::TxEnded { id: my, preempted: true }));
                        self.resume_waiting(out);
                        self.refocus(out);
                        return;
                    }
                self.dormant.retain(|_, a| a.id != id);
                if self.waiting.as_ref().is_some_and(|a| a.id == id) {
                    self.waiting = None;
                }
                if let Some((&gssi, _)) = self.activity.iter().find(|(_, a)| a.id == id) {
                    self.activity.remove(&gssi);
                    out.push(Output::Event(CallEvent::GroupTxEnded { gssi, id, cause: c }));
                    self.refocus(out);
                }
            }
            (p::CALL_SETUP_REQUEST, CallPayload::Circular(c)) if c.destination == self.cfg.issi => {
                self.on_setup_request(id, c, out)
            }
            _ => self.on_private_signal(state, id, payload, out),
        }
    }

    fn on_group_tx(&mut self, id: Uuid, g: &GroupTransmission, out: &mut Vec<Output>) {
        if g.source == self.cfg.issi && matches!(&self.tx, Some(Tx::Group { id: my, .. }) if *my == id) {
            return; // echo of our own transmission
        }
        if !self.groups.contains(&g.destination) {
            // Not affiliated here: kept silently for a late entry.
            let a = GroupActivity {
                id,
                gssi: g.destination,
                talker: g.source,
                talker_name: g.mnemonic.clone(),
                priority: g.priority,
                last_seen: Instant::now(),
            };
            self.dormant.insert(g.destination, a);
            return;
        }
        self.dormant.remove(&g.destination);
        if self.can_preempt(g.priority, self.busy_priority().unwrap_or(0)) && self.busy_priority().is_some() {
            self.preempt_local(out);
        }
        let a = GroupActivity {
            id,
            gssi: g.destination,
            talker: g.source,
            talker_name: g.mnemonic.clone(),
            priority: g.priority,
            last_seen: Instant::now(),
        };
        // Someone else keyed up on the group we are transmitting to. With the
        // same or a lower priority that does not end our transmission: the
        // other call waits its turn. A higher priority takes the floor: we
        // give way, and end our call with its GROUP_IDLE first. Either way
        // every GROUP_TX of ours gets its GROUP_IDLE.
        if let Some(Tx::Group { id: my, gssi }) = &self.tx
            && *gssi == g.destination && *my != id {
                let (my, gssi) = (*my, *gssi);
                let mine = self.activity.get(&gssi).filter(|a| a.id == my).map_or(self.cfg.default_priority, |a| a.priority);
                if g.priority <= mine {
                    self.waiting = Some(a);
                    return;
                }
                self.tx = None;
                self.waiting = None;
                out.push(Output::Send(p::build_cause(p::CALL_GROUP_IDLE, &my, cause::PRE_EMPTIVE_USE)));
                self.activity.remove(&gssi);
                out.push(Output::Event(CallEvent::TxEnded { id: my, preempted: true }));
            }
        if let Some(old) = self.activity.insert(g.destination, a)
            && old.id != id {
                out.push(Output::Event(CallEvent::GroupTxEnded { gssi: old.gssi, id: old.id, cause: cause::PRE_EMPTIVE_USE }));
            }
        out.push(Output::Event(CallEvent::GroupTxStarted {
            gssi: g.destination,
            talker: g.source,
            talker_name: g.mnemonic.clone(),
            priority: g.priority,
            id,
        }));
        self.refocus(out);
    }

    fn on_setup_request(&mut self, id: Uuid, c: &CircularCall, out: &mut Vec<Output>) {
        if let Some(busy) = self.busy_priority() {
            if self.private.as_ref().is_some_and(|pc| pc.id == id) {
                return; // duplicate
            }
            if self.can_preempt(c.priority, busy) {
                self.preempt_local(out);
            } else {
                out.push(Output::Send(p::build_cause(p::CALL_SETUP_REJECT, &id, cause::CALLED_PARTY_BUSY)));
                return;
            }
        }
        let hook = c.method != 0;
        let mut pc = PrivateCall {
            id,
            peer: c.source,
            peer_name: c.mnemonic.clone(),
            number: (!c.number.trim().is_empty()).then(|| c.number.trim().to_string()),
            direction: Direction::Incoming,
            state: PrivateState::Ringing,
            duplex: c.duplex != 0,
            hook,
            priority: c.priority,
            floor: Floor::Idle,
            since: Instant::now(),
        };
        out.push(Output::Send(p::build_empty(p::CALL_SETUP_ACCEPT, &id)));
        if hook {
            out.push(Output::Send(p::build_empty(p::CALL_ALERT, &id)));
        } else {
            // Direct call: no answer gesture, connect immediately.
            out.push(Output::Send(connect_request(&pc, self.cfg.issi)));
            pc.state = PrivateState::Connecting;
        }
        out.push(Output::Event(CallEvent::PrivateUpdated(pc.clone())));
        self.private = Some(pc);
        self.refocus(out);
    }

    fn on_private_signal(&mut self, state: u8, id: Uuid, payload: &CallPayload, out: &mut Vec<Output>) {
        let Some(pc) = self.private.as_mut().filter(|c| c.id == id) else { return };
        let mut changed = true;
        match state {
            p::CALL_SETUP_ACCEPT if pc.state == PrivateState::Setup => pc.state = PrivateState::Proceeding,
            p::CALL_ALERT if matches!(pc.state, PrivateState::Setup | PrivateState::Proceeding) => {
                pc.state = PrivateState::Alerting
            }
            p::CALL_CONNECT_REQUEST if pc.direction == Direction::Outgoing => {
                out.push(Output::Send(p::build_grant(p::CALL_CONNECT_CONFIRM, &id, 0, 0)));
                pc.state = PrivateState::Connected;
            }
            p::CALL_CONNECT_CONFIRM if pc.direction == Direction::Incoming => pc.state = PrivateState::Connected,
            p::CALL_SIMPLEX_GRANTED => {
                pc.floor = Floor::Peer;
                if matches!(self.tx, Some(Tx::Private { .. })) {
                    self.tx = None;
                    out.push(Output::Event(CallEvent::TxEnded { id, preempted: true }));
                }
            }
            p::CALL_SIMPLEX_IDLE if pc.floor == Floor::Peer => pc.floor = Floor::Idle,
            p::CALL_SETUP_REJECT | p::CALL_RELEASE => {
                let c = if let CallPayload::Cause(c) = payload { *c } else { 0 };
                self.end_private(c, out);
                return;
            }
            _ => changed = false,
        }
        if changed {
            out.push(Output::Event(CallEvent::PrivateUpdated(pc.clone())));
            self.refocus(out);
        }
    }

    /// Call periodically (e.g. every 500 ms) to run timers.
    pub fn tick(&mut self, now: Instant) -> Vec<Output> {
        let mut out = Vec::new();
        if let Some(pc) = &self.private {
            let limit = match pc.state {
                PrivateState::Setup | PrivateState::Proceeding | PrivateState::Connecting => Some(SETUP_TIMEOUT),
                PrivateState::Alerting | PrivateState::Ringing => Some(RING_TIMEOUT),
                PrivateState::Connected => None,
            };
            if limit.is_some_and(|l| now.duration_since(pc.since) > l) {
                out.push(Output::Send(p::build_cause(p::CALL_RELEASE, &pc.id, cause::EXPIRY_OF_TIMER)));
                self.end_private(cause::EXPIRY_OF_TIMER, &mut out);
            }
        }
        let my_tx = self.tx_call();
        let stale: Vec<_> = self
            .activity
            .values()
            .filter(|a| Some(a.id) != my_tx && now.duration_since(a.last_seen) > RX_STALE)
            .map(|a| (a.gssi, a.id))
            .collect();
        for (gssi, id) in stale {
            self.activity.remove(&gssi);
            out.push(Output::Event(CallEvent::GroupTxEnded { gssi, id, cause: cause::EXPIRY_OF_TIMER }));
        }
        self.dormant.retain(|_, a| now.duration_since(a.last_seen) <= RX_STALE);
        if self.waiting.as_ref().is_some_and(|a| now.duration_since(a.last_seen) > RX_STALE) {
            self.waiting = None;
        }
        if !out.is_empty() {
            self.refocus(&mut out);
        }
        out
    }

    /// Decide whose audio is played: a connected private call, unless a
    /// group call of strictly higher priority is active; among group calls the
    /// highest priority wins, ties go to the selected talkgroup.
    fn refocus(&mut self, out: &mut Vec<Output>) {
        // While the group we left keeps talking it stays silent; once it has
        // been quiet for the hold time it is scanned again.
        if let Some((g, until)) = self.left {
            if Instant::now() >= until {
                self.left = None;
            } else if self.activity.contains_key(&g) {
                self.left = Some((g, Instant::now() + LEFT_GROUP_HOLD));
            }
        }
        let my_tx = match &self.tx {
            Some(Tx::Group { id, .. }) => Some(*id),
            _ => None,
        };
        let best_group = self
            .activity
            .values()
            .filter(|a| Some(a.id) != my_tx && !self.is_left(a))
            .max_by_key(|a| (a.priority, self.scan_rank(a.gssi), Some(a.gssi) == self.selected_group, Some(a.id) == self.focus, std::cmp::Reverse(a.last_seen)));
        let private = self.private.as_ref().filter(|c| c.state == PrivateState::Connected);
        let focus = match (private, best_group) {
            (Some(pc), Some(g)) if g.priority > pc.priority => Some(g.id),
            (Some(pc), _) => Some(pc.id),
            (None, Some(g)) if my_tx.is_none() => Some(g.id),
            _ => None,
        };
        if focus != self.focus {
            self.focus = focus;
            out.push(Output::Event(CallEvent::Focus(focus)));
        }
    }
}

fn connect_request(pc: &PrivateCall, me: u32) -> Vec<u8> {
    let c = CircularCall {
        source: pc.peer,
        destination: me,
        priority: pc.priority,
        duplex: pc.duplex as u8,
        method: pc.hook as u8,
        ..Default::default()
    };
    p::build_circular(p::CALL_CONNECT_REQUEST, &pc.id, &c)
}

#[cfg(test)]
mod tests {
    use super::*;

    const ME: u32 = 2040001;
    const PEER: u32 = 2040002;
    const TG: u32 = 91;

    fn engine() -> CallEngine {
        let mut e = CallEngine::new(CallConfig { issi: ME, name: Some("SV1".into()), default_priority: 1, allow_preemption: true });
        e.set_groups(vec![TG, 92], Some(TG));
        e
    }
    fn sent(out: &[Output]) -> Vec<Message> {
        out.iter().filter_map(|o| if let Output::Send(w) = o { Some(p::parse(w).unwrap()) } else { None }).collect()
    }
    fn states(out: &[Output]) -> Vec<u8> {
        sent(out).iter().filter_map(|m| if let Message::CallControl { state, .. } = m { Some(*state) } else { None }).collect()
    }
    fn group_tx(id: Uuid, src: u32, gssi: u32, prio: u8) -> Message {
        Message::CallControl {
            state: p::CALL_GROUP_TX,
            id,
            payload: CallPayload::Group(GroupTransmission { source: src, destination: gssi, priority: prio, access: 0, service: 0, mnemonic: None }),
        }
    }
    fn cc(state: u8, id: Uuid, payload: CallPayload) -> Message {
        Message::CallControl { state, id, payload }
    }

    #[test]
    fn group_ptt_cycle() {
        let mut e = engine();
        let out = e.ptt_press(None, None);
        assert_eq!(states(&out), vec![p::CALL_GROUP_TX]);
        let id = e.tx_call().unwrap();
        let out = e.ptt_release();
        assert_eq!(states(&out), vec![p::CALL_GROUP_IDLE]);
        assert!(out.contains(&Output::Event(CallEvent::TxEnded { id, preempted: false })));
        assert_eq!(e.tx_call(), None);
    }

    #[test]
    fn ptt_denied_while_someone_talks_unless_emergency() {
        let mut e = engine();
        let other = Uuid::new_v4();
        e.on_message(&group_tx(other, PEER, TG, 1));
        assert_eq!(e.focus(), Some(other));
        assert!(matches!(e.ptt_press(None, None)[0], Output::Event(CallEvent::TxDenied { .. })));
        let out = e.ptt_press(None, Some(PRIORITY_EMERGENCY));
        let Message::CallControl { payload: CallPayload::Group(g), .. } = &sent(&out)[0] else { panic!() };
        assert_eq!(g.priority, PRIORITY_EMERGENCY);
    }

    #[test]
    fn ptt_takes_the_priority_given_for_this_transmission() {
        let mut e = engine();
        let other = Uuid::new_v4();
        e.on_message(&group_tx(other, PEER, TG, 12));
        // Not above the talker: refused here, nothing is sent.
        assert!(matches!(e.ptt_press(None, Some(12))[0], Output::Event(CallEvent::TxDenied { .. })));
        let out = e.ptt_press(None, Some(13));
        let Message::CallControl { payload: CallPayload::Group(g), .. } = &sent(&out)[0] else { panic!() };
        assert_eq!(g.priority, 13);
        e.ptt_release();
        // The field has 4 bits: nothing above the emergency priority goes out.
        let out = e.ptt_press(None, Some(200));
        let Message::CallControl { payload: CallPayload::Group(g), .. } = &sent(&out)[0] else { panic!() };
        assert_eq!(g.priority, PRIORITY_EMERGENCY);
    }

    /// The GROUP_IDLE messages in `out`: (call id, cause).
    fn idles(out: &[Output]) -> Vec<(Uuid, u8)> {
        sent(out)
            .iter()
            .filter_map(|m| match m {
                Message::CallControl { state: p::CALL_GROUP_IDLE, id, payload: CallPayload::Cause(c) } => Some((*id, *c)),
                _ => None,
            })
            .collect()
    }

    // Server log 2026-12-12: a radio keyed up on the group 1.6 s into our
    // transmission; we dropped our call without a GROUP_IDLE and the server
    // kept it "talking" for 60 s.
    #[test]
    fn another_talker_on_our_group_does_not_end_our_transmission() {
        let mut e = engine();
        e.ptt_press(None, None);
        let my = e.tx_call().unwrap();
        let other = Uuid::new_v4();
        let out = e.on_message(&group_tx(other, PEER, TG, 0));
        assert!(out.is_empty(), "no pre-emption, nothing ends, nothing is sent: {out:?}");
        assert_eq!(e.tx_call(), Some(my));
        assert_eq!(e.focus(), None, "nothing is played while we transmit");

        // Our GROUP_TX is ended by our own GROUP_IDLE, same id; the other
        // call, still running, is heard from here on.
        let out = e.ptt_release();
        assert_eq!(idles(&out), vec![(my, cause::NOT_DEFINED)]);
        assert!(out.contains(&Output::Event(CallEvent::TxEnded { id: my, preempted: false })));
        assert!(out.iter().any(|o| matches!(o, Output::Event(CallEvent::GroupTxStarted { id, talker: PEER, .. }) if *id == other)));
        assert_eq!(e.focus(), Some(other));
    }

    #[test]
    fn the_same_priority_does_not_take_our_floor_a_higher_one_does() {
        // Ours is 1 (default). Same priority: we stay.
        let mut e = engine();
        e.ptt_press(None, None);
        let my = e.tx_call().unwrap();
        let out = e.on_message(&group_tx(Uuid::new_v4(), PEER, TG, 1));
        assert!(out.is_empty(), "{out:?}");
        assert_eq!(e.tx_call(), Some(my));

        // Higher, also below the pre-emptive range (12..=15): we give way,
        // our call is ended with its GROUP_IDLE first, the other is heard.
        let higher = Uuid::new_v4();
        let out = e.on_message(&group_tx(higher, PEER, TG, 2));
        assert_eq!(idles(&out), vec![(my, cause::PRE_EMPTIVE_USE)]);
        assert!(out.contains(&Output::Event(CallEvent::TxEnded { id: my, preempted: true })));
        assert!(!out.iter().any(|o| matches!(o, Output::Event(CallEvent::GroupTxEnded { .. }))), "our own call is no heard call that ends");
        assert_eq!(e.tx_call(), None);
        assert_eq!(e.focus(), Some(higher));
        assert!(idles(&e.ptt_release()).is_empty(), "ended once, not twice");

        // The priority of this transmission counts, not the default one.
        let mut e = engine();
        e.ptt_press(None, Some(5));
        let my = e.tx_call().unwrap();
        assert!(e.on_message(&group_tx(Uuid::new_v4(), PEER, TG, 5)).is_empty());
        assert_eq!(e.tx_call(), Some(my));
        let out = e.on_message(&group_tx(Uuid::new_v4(), PEER, TG, 6));
        assert_eq!(idles(&out), vec![(my, cause::PRE_EMPTIVE_USE)]);
    }

    #[test]
    fn another_talker_that_ended_meanwhile_is_not_heard_afterwards() {
        let mut e = engine();
        e.ptt_press(None, None);
        let my = e.tx_call().unwrap();
        let other = Uuid::new_v4();
        e.on_message(&group_tx(other, PEER, TG, 0));
        // Its end changes nothing about our own call.
        let out = e.on_message(&cc(p::CALL_GROUP_IDLE, other, CallPayload::Cause(0)));
        assert!(out.is_empty(), "{out:?}");
        assert_eq!(e.tx_call(), Some(my));
        let out = e.ptt_release();
        assert_eq!(idles(&out), vec![(my, cause::NOT_DEFINED)]);
        assert!(!out.iter().any(|o| matches!(o, Output::Event(CallEvent::GroupTxStarted { .. }))));
        assert_eq!(e.focus(), None);
    }

    #[test]
    fn a_pre_emptive_talker_on_our_group_ends_our_transmission_with_group_idle() {
        let mut e = engine();
        e.ptt_press(None, None);
        let my = e.tx_call().unwrap();
        let em = Uuid::new_v4();
        let out = e.on_message(&group_tx(em, PEER, TG, 15));
        assert_eq!(idles(&out), vec![(my, cause::PRE_EMPTIVE_USE)]);
        assert!(out.contains(&Output::Event(CallEvent::TxEnded { id: my, preempted: true })));
        assert_eq!(e.tx_call(), None);
        assert_eq!(e.focus(), Some(em));
        // Nothing left to end on release.
        assert!(idles(&e.ptt_release()).is_empty());
    }

    #[test]
    fn the_server_ending_our_call_hands_over_to_the_talker_who_waited() {
        let mut e = engine();
        e.ptt_press(None, None);
        let my = e.tx_call().unwrap();
        let other = Uuid::new_v4();
        e.on_message(&group_tx(other, PEER, TG, 0));
        let out = e.on_message(&cc(p::CALL_GROUP_IDLE, my, CallPayload::Cause(cause::PRE_EMPTIVE_USE)));
        assert!(idles(&out).is_empty(), "the server ended it: no GROUP_IDLE from us");
        assert!(out.contains(&Output::Event(CallEvent::TxEnded { id: my, preempted: true })));
        assert_eq!(e.focus(), Some(other));
    }

    #[test]
    fn server_preemption_of_our_floor() {
        let mut e = engine();
        e.ptt_press(None, None);
        let my = e.tx_call().unwrap();
        let out = e.on_message(&cc(p::CALL_GROUP_IDLE, my, CallPayload::Cause(cause::PRE_EMPTIVE_USE)));
        assert!(out.contains(&Output::Event(CallEvent::TxEnded { id: my, preempted: true })));
        let em = Uuid::new_v4();
        e.on_message(&group_tx(em, PEER, TG, 15));
        assert_eq!(e.focus(), Some(em));
    }

    #[test]
    fn changing_the_group_leaves_the_call_heard() {
        let mut e = engine();
        let a = Uuid::new_v4();
        e.on_message(&group_tx(a, PEER, TG, 1));
        assert_eq!(e.focus(), Some(a));
        // The user turns to 92 (still scanning TG): the call is silent at once.
        let out = e.select_group(92);
        assert!(out.contains(&Output::Event(CallEvent::Focus(None))));
        assert_eq!((e.selected_group(), e.focus()), (Some(92), None));
        // The next over of that conversation does not pull the radio back ...
        e.on_message(&cc(p::CALL_GROUP_IDLE, a, CallPayload::Cause(0)));
        let a2 = Uuid::new_v4();
        e.on_message(&group_tx(a2, PEER, TG, 1));
        assert_eq!(e.focus(), None);
        // ... a call on the new group is heard, and an emergency on the old one too.
        let b = Uuid::new_v4();
        e.on_message(&group_tx(b, 2040009, 92, 1));
        assert_eq!(e.focus(), Some(b));
        e.on_message(&cc(p::CALL_GROUP_IDLE, b, CallPayload::Cause(0)));
        e.on_message(&cc(p::CALL_GROUP_IDLE, a2, CallPayload::Cause(0)));
        let em = Uuid::new_v4();
        e.on_message(&group_tx(em, PEER, TG, PRIORITY_EMERGENCY));
        assert_eq!(e.focus(), Some(em));
        e.on_message(&cc(p::CALL_GROUP_IDLE, em, CallPayload::Cause(0)));
        // Quiet for the hold time: the group is scanned again.
        e.left = e.left.map(|(g, _)| (g, Instant::now()));
        let a3 = Uuid::new_v4();
        e.on_message(&group_tx(a3, PEER, TG, 1));
        assert_eq!(e.focus(), Some(a3));
        // Going back to the group that was left ends the silence at once.
        e.select_group(TG);
        assert_eq!(e.focus(), Some(a3));
        e.select_group(92);
        assert_eq!(e.focus(), None);
        e.select_group(TG);
        assert_eq!(e.focus(), Some(a3));
    }

    #[test]
    fn a_call_on_a_group_we_left_for_good_is_over() {
        let mut e = engine();
        let a = Uuid::new_v4();
        e.on_message(&group_tx(a, PEER, TG, 1));
        // Scan off: only the new group stays affiliated.
        let out = e.set_groups(vec![92], Some(92));
        assert!(out.contains(&Output::Event(CallEvent::GroupTxEnded { gssi: TG, id: a, cause: 0 })));
        assert!(out.contains(&Output::Event(CallEvent::Focus(None))));
        assert_eq!(e.group_activity().count(), 0);
        // A list edit that adds TG back: the running call on 92 is kept and
        // stays heard; the call still running on TG is known again (late
        // entry) but does not take over the selected group.
        let b = Uuid::new_v4();
        e.on_message(&group_tx(b, 2040009, 92, 1));
        let out = e.set_groups(vec![92, TG], Some(92));
        assert_eq!(started(&out), vec![a]);
        assert!(!out.iter().any(|o| matches!(o, Output::Event(CallEvent::GroupTxEnded { .. }) | Output::Event(CallEvent::Focus(_)))));
        assert_eq!(e.focus(), Some(b));
    }

    #[test]
    fn higher_priority_group_wins_audio_focus() {
        let mut e = engine();
        let a = Uuid::new_v4();
        let b = Uuid::new_v4();
        e.on_message(&group_tx(a, PEER, TG, 1));
        e.on_message(&group_tx(b, 2040009, 92, 5));
        assert_eq!(e.focus(), Some(b), "priority beats selected group");
        e.on_message(&cc(p::CALL_GROUP_IDLE, b, CallPayload::Cause(0)));
        assert_eq!(e.focus(), Some(a));
        // Not affiliated: ignored.
        e.on_message(&group_tx(Uuid::new_v4(), PEER, 555, 15));
        assert_eq!(e.focus(), Some(a));
    }

    #[test]
    fn outgoing_duplex_private_call() {
        let mut e = engine();
        let out = e.dial(PEER, true, true, None);
        assert_eq!(states(&out), vec![p::CALL_SETUP_REQUEST]);
        let id = e.private_call().unwrap().id;
        e.on_message(&cc(p::CALL_SETUP_ACCEPT, id, CallPayload::Empty));
        e.on_message(&cc(p::CALL_ALERT, id, CallPayload::Empty));
        assert_eq!(e.private_call().unwrap().state, PrivateState::Alerting);
        let out = e.on_message(&cc(p::CALL_CONNECT_REQUEST, id, CallPayload::Circular(CircularCall::default())));
        assert_eq!(states(&out), vec![p::CALL_CONNECT_CONFIRM]);
        assert_eq!(e.private_call().unwrap().state, PrivateState::Connected);
        assert_eq!(e.tx_call(), Some(id), "duplex: mic live without PTT");
        assert_eq!(e.focus(), Some(id));
        let out = e.hangup();
        assert_eq!(states(&out), vec![p::CALL_RELEASE]);
        assert!(e.private_call().is_none());
    }

    #[test]
    fn incoming_hook_call_answer_and_simplex_floor() {
        let mut e = engine();
        let id = Uuid::new_v4();
        let setup = CircularCall { source: PEER, destination: ME, priority: 1, duplex: 0, method: 1, ..Default::default() };
        let out = e.on_message(&cc(p::CALL_SETUP_REQUEST, id, CallPayload::Circular(setup)));
        assert_eq!(states(&out), vec![p::CALL_SETUP_ACCEPT, p::CALL_ALERT]);
        assert_eq!(e.private_call().unwrap().state, PrivateState::Ringing);
        assert_eq!(states(&e.answer()), vec![p::CALL_CONNECT_REQUEST]);
        e.on_message(&cc(p::CALL_CONNECT_CONFIRM, id, CallPayload::Grant { grant: 0, permission: 0 }));
        assert_eq!(e.private_call().unwrap().state, PrivateState::Connected);
        assert_eq!(e.tx_call(), None, "simplex: mic closed until PTT");
        assert_eq!(states(&e.ptt_press(None, None)), vec![p::CALL_SIMPLEX_GRANTED]);
        assert_eq!(e.tx_call(), Some(id));
        assert_eq!(states(&e.ptt_release()), vec![p::CALL_SIMPLEX_IDLE]);
        e.on_message(&cc(p::CALL_SIMPLEX_GRANTED, id, CallPayload::Grant { grant: 0, permission: 0 }));
        assert!(matches!(e.ptt_press(None, None)[0], Output::Event(CallEvent::TxDenied { .. })));
        let out = e.on_message(&cc(p::CALL_RELEASE, id, CallPayload::Cause(1)));
        assert!(out.contains(&Output::Event(CallEvent::PrivateEnded { id, peer: PEER, cause: 1 })));
    }

    #[test]
    fn external_call_uses_number_field() {
        let mut e = engine();
        let out = e.dial_external("9 210-555 1234", None);
        let Message::CallControl { state, payload: CallPayload::Circular(c), .. } = &sent(&out)[0] else { panic!() };
        assert_eq!(*state, p::CALL_SETUP_REQUEST);
        assert_eq!((c.destination, c.number.as_str(), c.duplex, c.method), (0, "92105551234", 1, 1));
        let pc = e.private_call().unwrap();
        assert_eq!(pc.number.as_deref(), Some("92105551234"));
        let id = pc.id;
        let out = e.on_message(&cc(p::CALL_CONNECT_REQUEST, id, CallPayload::Circular(CircularCall::default())));
        assert_eq!(states(&out), vec![p::CALL_CONNECT_CONFIRM]);
        assert_eq!(e.tx_call(), Some(id), "phone calls are full duplex");
        assert!(matches!(e.dial_external("abc", None)[0], Output::Event(CallEvent::TxDenied { .. })));
    }

    #[test]
    fn direct_call_connects_without_answer() {
        let mut e = engine();
        let id = Uuid::new_v4();
        let setup = CircularCall { source: PEER, destination: ME, duplex: 0, method: 0, ..Default::default() };
        let out = e.on_message(&cc(p::CALL_SETUP_REQUEST, id, CallPayload::Circular(setup)));
        assert_eq!(states(&out), vec![p::CALL_SETUP_ACCEPT, p::CALL_CONNECT_REQUEST]);
    }

    #[test]
    fn busy_rejects_normal_but_preempts_for_emergency() {
        let mut e = engine();
        e.dial(PEER, true, true, None);
        let first = e.private_call().unwrap().id;
        let id2 = Uuid::new_v4();
        let normal = CircularCall { source: 2040003, destination: ME, priority: 5, method: 1, ..Default::default() };
        let out = e.on_message(&cc(p::CALL_SETUP_REQUEST, id2, CallPayload::Circular(normal)));
        assert_eq!(states(&out), vec![p::CALL_SETUP_REJECT]);
        assert_eq!(e.private_call().unwrap().id, first);
        let id3 = Uuid::new_v4();
        let emerg = CircularCall { source: 2040003, destination: ME, priority: 15, method: 1, ..Default::default() };
        let out = e.on_message(&cc(p::CALL_SETUP_REQUEST, id3, CallPayload::Circular(emerg)));
        assert_eq!(states(&out), vec![p::CALL_RELEASE, p::CALL_SETUP_ACCEPT, p::CALL_ALERT]);
        assert_eq!(e.private_call().unwrap().id, id3);
    }

    #[test]
    fn timers_expire_unanswered_and_stale() {
        let mut e = engine();
        e.dial(PEER, true, true, None);
        let rx = Uuid::new_v4();
        e.on_message(&group_tx(rx, PEER, 92, 1));
        let later = Instant::now() + Duration::from_secs(31);
        let out = e.tick(later);
        assert_eq!(states(&out), vec![p::CALL_RELEASE]);
        assert!(e.private_call().is_none());
        assert_eq!(e.group_activity().count(), 0);
    }

    fn started(out: &[Output]) -> Vec<Uuid> {
        out.iter().filter_map(|o| if let Output::Event(CallEvent::GroupTxStarted { id, .. }) = o { Some(*id) } else { None }).collect()
    }

    #[test]
    fn late_entry_into_call_announced_before_affiliation() {
        // The server routes the call to us before we affiliate (no affiliation
        // needed, or a pool leg) and sends no new GROUP_TX when we switch.
        let mut e = engine();
        let id = Uuid::new_v4();
        let out = e.on_message(&group_tx(id, PEER, 93, 1));
        assert!(started(&out).is_empty(), "not affiliated: silent");
        assert_eq!(e.focus(), None);
        let out = e.set_groups(vec![TG, 92, 93], Some(93));
        assert_eq!(started(&out), vec![id], "switching to the group joins the running call");
        assert_eq!(e.focus(), Some(id));
        assert_eq!(e.group_activity().next().map(|a| a.talker), Some(PEER));
    }

    #[test]
    fn late_entry_after_leaving_and_coming_back() {
        let mut e = engine();
        let id = Uuid::new_v4();
        e.on_message(&group_tx(id, PEER, 92, 1));
        let out = e.set_groups(vec![TG], Some(TG));
        assert!(out.contains(&Output::Event(CallEvent::GroupTxEnded { gssi: 92, id, cause: 0 })));
        assert_eq!(e.focus(), None);
        let out = e.set_groups(vec![TG, 92], Some(92));
        assert_eq!(started(&out), vec![id], "back on the group: the still running call is heard again");
        assert_eq!(e.focus(), Some(id));
    }

    #[test]
    fn no_late_entry_into_ended_or_stale_call() {
        let mut e = engine();
        let ended = Uuid::new_v4();
        e.on_message(&group_tx(ended, PEER, 93, 1));
        e.on_message(&cc(p::CALL_GROUP_IDLE, ended, CallPayload::Cause(0)));
        let stale = Uuid::new_v4();
        e.on_message(&group_tx(stale, PEER, 94, 1));
        e.tick(Instant::now() + RX_STALE + Duration::from_secs(1));
        let out = e.set_groups(vec![TG, 92, 93, 94], Some(93));
        assert!(started(&out).is_empty());
        assert_eq!(e.focus(), None);
    }

    #[test]
    fn scan_priority_decides_which_call_is_heard() {
        let mut e = engine();
        e.set_groups(vec![TG, 92, 93, 94], Some(TG));
        e.set_scan_priorities(&[93], &[94]);
        let normal = Uuid::new_v4();
        e.on_message(&group_tx(normal, PEER, 92, 1));
        assert_eq!(e.focus(), Some(normal));
        // A low group does not take over from a normal one ...
        let low = Uuid::new_v4();
        e.on_message(&group_tx(low, PEER, 94, 1));
        assert_eq!(e.focus(), Some(normal));
        // ... a high one does.
        let high = Uuid::new_v4();
        e.on_message(&group_tx(high, PEER, 93, 1));
        assert_eq!(e.focus(), Some(high));
        // The selected group counts as high, but the call already heard stays at the same level.
        let sel = Uuid::new_v4();
        e.on_message(&group_tx(sel, PEER, TG, 1));
        assert_eq!(e.focus(), Some(sel), "selected group wins a tie with a high group");
        e.on_message(&cc(p::CALL_GROUP_IDLE, sel, CallPayload::Cause(0)));
        assert_eq!(e.focus(), Some(high));
        // Emergency on a low group still comes first.
        let em = Uuid::new_v4();
        e.on_message(&cc(p::CALL_GROUP_IDLE, low, CallPayload::Cause(0)));
        e.on_message(&group_tx(em, PEER, 94, 15));
        assert_eq!(e.focus(), Some(em));
    }

    #[test]
    fn same_scan_priority_keeps_the_call_already_heard() {
        let mut e = engine();
        e.set_groups(vec![TG, 92, 93], Some(TG));
        let first = Uuid::new_v4();
        e.on_message(&group_tx(first, PEER, 92, 1));
        let second = Uuid::new_v4();
        e.on_message(&group_tx(second, 2040009, 93, 1));
        assert_eq!(e.focus(), Some(first));
        // Raising the second group's priority while both talk switches over.
        let out = e.set_scan_priorities(&[93], &[]);
        assert!(out.contains(&Output::Event(CallEvent::Focus(Some(second)))));
        // Lowering it again: the first (normal) group takes over.
        e.set_scan_priorities(&[], &[93]);
        assert_eq!(e.focus(), Some(first));
    }
}
