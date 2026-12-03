//! Connection quality, measured on the Brew WebSocket itself so that it works
//! with every server: a WebSocket Ping carries a sequence number and the
//! server's Pong (RFC 6455, 5.5.3: answered by every WebSocket stack, no Brew
//! message involved) gives the round-trip time. While voice arrives, the
//! spacing of the traffic frames (one every 60 ms) tells how unevenly the
//! connection delivers them.
//!
//! Brew runs over TCP: speech is never lost on the way, it arrives late. So
//! the figures are "late" frames and stalls, not packet loss.

use std::time::{Duration, Instant};

/// Ping spacing while nothing is going on (keeps a phone's modem quiet).
pub const PING_IDLE: Duration = Duration::from_secs(10);
/// Ping spacing while voice runs or the app shows the figures.
pub const PING_FAST: Duration = Duration::from_secs(2);
/// A ping without an answer after this long counts as missed.
pub const PING_TIMEOUT: Duration = Duration::from_secs(5);

/// [`Pinger::poll`] is called at least this often while the app runs.
const SUSPENDED: Duration = Duration::from_secs(3);

/// One Brew traffic frame of speech.
const FRAME: Duration = Duration::from_millis(60);
/// Later than this past its slot, a frame is beyond what the playout buffer covers.
const LATE: Duration = Duration::from_millis(120);
/// A gap this long in running speech is heard as a drop-out.
const STALL: Duration = Duration::from_millis(300);
/// Frames further apart than this belong to different transmissions.
const SPURT_GAP: Duration = Duration::from_secs(1);

/// What [`Pinger::poll`] asks for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Probe {
    /// Send a WebSocket Ping with this payload.
    Send(Vec<u8>),
    /// The last ping got no answer in time; `Send` follows on the next poll.
    Missed,
}

/// Sends one ping at a time and matches the answer.
#[derive(Debug, Default)]
pub struct Pinger {
    seq: u64,
    waiting: Option<(u64, Instant)>,
    last_sent: Option<Instant>,
    /// Pings in a row without an answer.
    pub missed: u32,
}

impl Pinger {
    /// Call regularly (about once a second). `fast` picks the ping spacing.
    pub fn poll(&mut self, now: Instant, fast: bool) -> Option<Probe> {
        if let Some((_, sent)) = self.waiting {
            let waited = now.duration_since(sent);
            if waited < PING_TIMEOUT {
                return None;
            }
            self.waiting = None;
            // Far past the timeout nobody looked in between: the app was
            // suspended, which says nothing about the connection.
            if waited >= PING_TIMEOUT + SUSPENDED {
                return self.poll(now, fast);
            }
            self.missed += 1;
            return Some(Probe::Missed);
        }
        let every = if fast { PING_FAST } else { PING_IDLE };
        if self.last_sent.is_some_and(|t| now.duration_since(t) < every) {
            return None;
        }
        self.seq += 1;
        self.waiting = Some((self.seq, now));
        self.last_sent = Some(now);
        Some(Probe::Send(self.seq.to_be_bytes().to_vec()))
    }

    /// A Pong arrived: the round-trip time when it answers the ping we wait for.
    pub fn pong(&mut self, payload: &[u8], now: Instant) -> Option<Duration> {
        let (seq, sent) = self.waiting?;
        if payload != seq.to_be_bytes() {
            return None;
        }
        self.waiting = None;
        self.missed = 0;
        Some(now.duration_since(sent))
    }
}

/// Voice arrival figures since the last [`VoiceArrival::take`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct VoiceReport {
    /// Smoothed deviation from the 60 ms spacing, as RFC 3550 6.4.1 does it.
    pub jitter_ms: u32,
    pub frames: u32,
    /// Frames more than 120 ms behind their slot.
    pub late: u32,
    /// Gaps of 300 ms and more inside a transmission.
    pub stalls: u32,
}

/// Watches the spacing of received traffic frames.
#[derive(Debug, Default)]
pub struct VoiceArrival {
    last: Option<Instant>,
    /// When the frame after `last` is due if the stream ran evenly.
    due: Option<Instant>,
    jitter: f64,
    report: VoiceReport,
}

impl VoiceArrival {
    /// The next frame starts a new transmission: the time since the last one
    /// is no gap in running speech (another talker, another call).
    pub fn new_transmission(&mut self) {
        self.last = None;
    }

    pub fn frame(&mut self, now: Instant) {
        let same_spurt = self.last.is_some_and(|t| now.duration_since(t) < SPURT_GAP);
        if let (true, Some(last), Some(due)) = (same_spurt, self.last, self.due) {
            let gap = now.duration_since(last);
            let off = gap.as_secs_f64() * 1000.0 - FRAME.as_secs_f64() * 1000.0;
            self.jitter += (off.abs() - self.jitter) / 16.0;
            if gap >= STALL {
                self.report.stalls += 1;
            }
            if now > due + LATE {
                self.report.late += 1;
            }
            // A late frame moves the timeline: the player has paused meanwhile.
            self.due = Some(due.max(now) + FRAME);
        } else {
            self.jitter = 0.0;
            self.due = Some(now + FRAME);
        }
        self.last = Some(now);
        self.report.frames += 1;
    }

    /// Voice arrived within the last two seconds.
    pub fn active(&self, now: Instant) -> bool {
        self.last.is_some_and(|t| now.duration_since(t) < Duration::from_secs(2))
    }

    /// The figures since the last call; `None` when no frame came.
    pub fn take(&mut self) -> Option<VoiceReport> {
        let r = std::mem::take(&mut self.report);
        (r.frames > 0).then_some(VoiceReport { jitter_ms: self.jitter.round() as u32, ..r })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ms(n: u64) -> Duration {
        Duration::from_millis(n)
    }

    #[test]
    fn ping_is_answered_with_the_round_trip_time() {
        let t0 = Instant::now();
        let mut p = Pinger::default();
        let Some(Probe::Send(payload)) = p.poll(t0, false) else { panic!("no ping") };
        assert_eq!(p.poll(t0 + ms(1000), false), None, "one ping at a time");
        assert_eq!(p.pong(b"other", t0 + ms(50)), None, "a foreign pong is not ours");
        assert_eq!(p.pong(&payload, t0 + ms(80)), Some(ms(80)));
        assert_eq!(p.pong(&payload, t0 + ms(90)), None, "answered once");
    }

    #[test]
    fn ping_spacing_follows_the_mode() {
        let t0 = Instant::now();
        let mut p = Pinger::default();
        let Some(Probe::Send(a)) = p.poll(t0, false) else { panic!() };
        p.pong(&a, t0 + ms(40));
        assert_eq!(p.poll(t0 + ms(9000), false), None);
        assert!(matches!(p.poll(t0 + ms(10_000), false), Some(Probe::Send(_))));
        let mut p = Pinger::default();
        let Some(Probe::Send(a)) = p.poll(t0, true) else { panic!() };
        p.pong(&a, t0 + ms(40));
        assert_eq!(p.poll(t0 + ms(1000), true), None);
        assert!(matches!(p.poll(t0 + ms(2000), true), Some(Probe::Send(_))));
    }

    #[test]
    fn unanswered_pings_are_counted_and_a_late_pong_is_ignored() {
        let t0 = Instant::now();
        let mut p = Pinger::default();
        let Some(Probe::Send(a)) = p.poll(t0, true) else { panic!() };
        assert_eq!(p.poll(t0 + ms(4000), true), None, "still inside the timeout");
        assert_eq!(p.poll(t0 + ms(5000), true), Some(Probe::Missed));
        assert_eq!(p.missed, 1);
        let Some(Probe::Send(b)) = p.poll(t0 + ms(5000), true) else { panic!("next ping follows at once") };
        assert_eq!(p.pong(&a, t0 + ms(5100)), None, "the old ping's answer");
        assert_eq!(p.poll(t0 + ms(10_000), true), Some(Probe::Missed));
        assert_eq!(p.missed, 2);
        let Some(Probe::Send(c)) = p.poll(t0 + ms(10_000), true) else { panic!() };
        assert_ne!(b, c);
        assert_eq!(p.pong(&c, t0 + ms(10_300)), Some(ms(300)));
        assert_eq!(p.missed, 0);
    }

    #[test]
    fn a_ping_that_waited_through_a_suspended_app_is_not_missed() {
        let t0 = Instant::now();
        let mut p = Pinger::default();
        let Some(Probe::Send(a)) = p.poll(t0, false) else { panic!() };
        // iOS suspended the app for a minute: no poll in between.
        let Some(Probe::Send(b)) = p.poll(t0 + ms(60_000), false) else { panic!("a fresh ping instead of a miss") };
        assert_eq!(p.missed, 0);
        assert_eq!(p.pong(&a, t0 + ms(60_010)), None);
        assert_eq!(p.pong(&b, t0 + ms(60_050)), Some(ms(50)));
    }

    #[test]
    fn even_voice_has_no_jitter() {
        let t0 = Instant::now();
        let mut v = VoiceArrival::default();
        assert_eq!(v.take(), None);
        for i in 0..50 {
            v.frame(t0 + ms(60 * i));
        }
        assert_eq!(v.take(), Some(VoiceReport { jitter_ms: 0, frames: 50, late: 0, stalls: 0 }));
        assert_eq!(v.take(), None, "taking resets the counters");
    }

    #[test]
    fn a_stall_and_the_burst_behind_it_show() {
        let t0 = Instant::now();
        let mut v = VoiceArrival::default();
        for i in 0..10 {
            v.frame(t0 + ms(60 * i));
        }
        // 600 ms nothing, then the held-back frames at once, then even again.
        let t1 = t0 + ms(540 + 600);
        for _ in 0..5 {
            v.frame(t1);
        }
        for i in 1..=10 {
            v.frame(t1 + ms(60 * i));
        }
        let r = v.take().unwrap();
        assert_eq!((r.frames, r.stalls), (25, 1));
        assert_eq!(r.late, 1, "only the frame that ended the gap was too late for the buffer");
        assert!(r.jitter_ms > 10, "jitter {}", r.jitter_ms);
    }

    #[test]
    fn a_change_of_talker_is_not_a_stall() {
        let t0 = Instant::now();
        let mut v = VoiceArrival::default();
        v.frame(t0);
        v.frame(t0 + ms(60));
        // The next talker starts 500 ms later: call control came in between.
        v.new_transmission();
        v.frame(t0 + ms(560));
        v.frame(t0 + ms(620));
        assert_eq!(v.take(), Some(VoiceReport { jitter_ms: 0, frames: 4, late: 0, stalls: 0 }));
    }

    #[test]
    fn a_new_transmission_is_not_a_stall() {
        let t0 = Instant::now();
        let mut v = VoiceArrival::default();
        v.frame(t0);
        v.frame(t0 + ms(60));
        v.frame(t0 + ms(8000));
        v.frame(t0 + ms(8060));
        assert_eq!(v.take(), Some(VoiceReport { jitter_ms: 0, frames: 4, late: 0, stalls: 0 }));
        assert!(v.active(t0 + ms(9000)));
        assert!(!v.active(t0 + ms(11_000)));
    }
}
