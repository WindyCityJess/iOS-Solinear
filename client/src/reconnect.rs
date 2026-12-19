//! Reconnect after a network loss: why a stream ended, and the retry schedule. Pure; `win/play/recover.rs` acts on it.
//! See NOTES.md "Reconnect and automatic bitrate".
use crate::stream::Lost;

/// Nothing at all from the host (no video datagram, no control acknowledgement of our 100 ms ping) for this long is a lost network.
pub const SILENT_MS: u64 = 2_000;
/// From noticing the loss to giving up, a try still running or not.
pub const GIVE_UP_MS: u64 = 30_000;
/// The wait before try 1, 2, ...; the last one repeats.
const DELAYS_MS: [u64; 5] = [0, 250, 500, 1_000, 2_000];
/// After this many reconnects within `FLAP_MS` the next loss ends the stream: a link that drops this often is not playable, and each
/// reconnect makes the host start a session again.
pub const FLAP_MAX: usize = 5;
const FLAP_MS: u64 = 300_000;
/// A reopened stream that lived this long is back, picture or not (a minimised window presents none): what it loses then is a new outage.
const SETTLED_MS: u64 = 10_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cause {
    /// The host said so (its termination message): the app exited or was quit there. Never reconnect.
    HostEnded,
    /// A channel died or went silent without a word from the host.
    Network,
    /// Ours (decode, window): a reconnect would not help.
    Local,
}

/// Why the play loop got this error.
pub fn cause(e: &crate::Error) -> Cause {
    match e.downcast_ref::<Lost>() {
        Some(Lost::Terminated(_) | Lost::AppGone) => Cause::HostEnded,
        Some(Lost::Network(_)) => Cause::Network,
        None => Cause::Local,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event {
    /// The stream is gone, or a try failed. `since_ms`: when the last picture was shown (read at the start of an outage only).
    Down { since_ms: u64 },
    /// A planned reopen (a bitrate step): the same path, counted apart.
    Step,
    /// A try gave a running stream.
    Opened,
    /// A picture was presented.
    Picture,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    None,
    Try { after_ms: u64 },
    GiveUp,
    /// `FLAP_MAX` reconnects in `FLAP_MS` already: this loss is not retried.
    TooMany,
}

/// What `play` reports at the end. Times run from the last picture before to the first picture after.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Totals {
    pub reconnects: u32,
    pub lost_ms: u64,
    /// Bitrate steps (`--bitrate auto`) and the time they cost.
    pub steps: u32,
    pub step_ms: u64,
}

struct Outage {
    /// When it was noticed: the deadline runs from here (the last picture may be much older: a loss before the first one, a still screen).
    began_ms: u64,
    since_ms: u64,
    tries: usize,
    planned: bool,
    /// A new stream is open since then; its first picture ends the outage.
    opened_ms: Option<u64>,
}

/// All times are milliseconds on the caller's clock.
#[derive(Default)]
pub struct Machine {
    out: Option<Outage>,
    /// When the last reconnects (not bitrate steps) were done, for `FLAP_MAX`.
    recent: Vec<u64>,
    pub totals: Totals,
}

impl Machine {
    pub fn on(&mut self, now_ms: u64, e: Event) -> Action {
        match e {
            Event::Down { .. } | Event::Step => {
                let (planned, since_ms) = match e {
                    Event::Down { since_ms } => (false, since_ms.min(now_ms)),
                    _ => (true, now_ms),
                };
                if let Some(o) = self.out.take_if(|o| o.opened_ms.is_some_and(|t| now_ms.saturating_sub(t) > SETTLED_MS)) {
                    self.done(&o, o.opened_ms.unwrap_or(now_ms));
                }
                self.recent.retain(|t| now_ms.saturating_sub(*t) < FLAP_MS);
                if self.out.is_none() && !planned && self.recent.len() >= FLAP_MAX {
                    return Action::TooMany;
                }
                let o = self.out.get_or_insert(Outage { began_ms: now_ms, since_ms, tries: 0, planned, opened_ms: None });
                // A step whose reopen failed is a reconnect from then on.
                (o.planned, o.opened_ms) = (o.planned && planned, None);
                let after_ms = DELAYS_MS[o.tries.min(DELAYS_MS.len() - 1)];
                if now_ms + after_ms >= o.began_ms + GIVE_UP_MS {
                    return Action::GiveUp;
                }
                o.tries += 1;
                Action::Try { after_ms }
            }
            Event::Opened => {
                if let Some(o) = &mut self.out {
                    o.opened_ms = Some(now_ms);
                }
                Action::None
            }
            Event::Picture => {
                if let Some(o) = self.out.take_if(|o| o.opened_ms.is_some()) {
                    self.done(&o, now_ms);
                }
                Action::None
            }
        }
    }

    /// The outage ended at `end_ms`: counted.
    fn done(&mut self, o: &Outage, end_ms: u64) {
        let (n, ms) = if o.planned { (&mut self.totals.steps, &mut self.totals.step_ms) } else { (&mut self.totals.reconnects, &mut self.totals.lost_ms) };
        (*n, *ms) = (*n + 1, *ms + end_ms.saturating_sub(o.since_ms));
        if !o.planned {
            self.recent.push(end_ms);
        }
    }

    /// Tries so far in this outage, and the seconds left before giving up.
    pub fn progress(&self, now_ms: u64) -> (usize, u64) {
        self.out.as_ref().map_or((0, 0), |o| (o.tries, (o.began_ms + GIVE_UP_MS).saturating_sub(now_ms) / 1000))
    }

    /// The time is up and no new stream is open: give up now, whatever a try still running may bring (ask every turn).
    pub fn expired(&self, now_ms: u64) -> bool {
        self.out.as_ref().is_some_and(|o| o.opened_ms.is_none() && now_ms >= o.began_ms + GIVE_UP_MS)
    }
}

/// The overlay line while the stream is away.
pub fn status(step_kbps: Option<u32>, (tries, left_s): (usize, u64)) -> String {
    match step_kbps {
        Some(k) if tries <= 1 => format!("changing the bitrate to {k} kbit/s"),
        _ => format!("connection lost: reconnecting (try {tries}, giving up in {left_s} s)"),
    }
}

/// What the stats overlay and `play`'s last line add; empty when nothing happened and the bitrate is fixed.
pub fn summary(t: &Totals, auto_kbps: Option<u32>) -> String {
    let secs = |ms: u64| ms as f64 / 1000.0;
    let mut s = String::new();
    if t.reconnects > 0 {
        s += &format!("reconnects {} ({:.1} s lost)", t.reconnects, secs(t.lost_ms));
    }
    if let Some(k) = auto_kbps {
        s += &format!("{}bitrate {k} kbit/s (auto, {} steps, {:.1} s)", if s.is_empty() { "" } else { ", " }, t.steps, secs(t.step_ms));
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;
    use Action::{GiveUp, None as Nothing, TooMany, Try};
    use Event::{Opened, Picture, Step};

    const DOWN: Event = Event::Down { since_ms: 0 };

    fn run(events: &[(u64, Event)]) -> (Vec<Action>, Totals) {
        let mut m = Machine::default();
        (events.iter().map(|&(t, e)| m.on(t, e)).collect(), m.totals)
    }

    #[test]
    fn why_a_stream_ended() {
        let host: crate::Error = Lost::Terminated(0x8003_0023).into();
        let net: crate::Error = Lost::Network("control channel disconnected".into()).into();
        let decode: crate::Error = "the decoder failed".into();
        assert_eq!((cause(&host), cause(&net), cause(&decode)), (Cause::HostEnded, Cause::Network, Cause::Local));
        assert_eq!(cause(&Lost::AppGone.into()), Cause::HostEnded);
        // the texts are the ones `step` always gave
        assert_eq!(host.to_string(), "host terminated the stream (code 0x80030023)");
        assert_eq!(net.to_string(), "control channel disconnected");
    }

    #[test]
    fn sequences_of_events_give_these_actions() {
        let t = |after_ms| Try { after_ms };
        // (name, events, actions, totals)
        let table: [(&str, &[(u64, Event)], &[Action], Totals); 7] = [
            ("no failure: nothing to do, nothing counted", &[(16, Picture), (33, Picture), (50, Picture)], &[Nothing; 3], Totals::default()),
            (
                "one loss, the first try works: counted at the first picture, from the last picture before",
                &[(5_000, Event::Down { since_ms: 3_000 }), (5_800, Opened), (6_100, Picture), (6_116, Picture)],
                &[t(0), Nothing, Nothing, Nothing],
                Totals { reconnects: 1, lost_ms: 3_100, ..Totals::default() },
            ),
            (
                "tries fail: the delays grow to 2 s and stay",
                &[(2_000, DOWN), (2_100, DOWN), (2_500, DOWN), (3_200, DOWN), (4_500, DOWN), (7_000, DOWN), (9_500, Opened), (9_900, Picture)],
                &[t(0), t(250), t(500), t(1_000), t(2_000), t(2_000), Nothing, Nothing],
                Totals { reconnects: 1, lost_ms: 9_900, ..Totals::default() },
            ),
            (
                "a new stream that dies before its first picture is the same outage, and 30 s after the loss was noticed it is over",
                &[(2_000, DOWN), (2_700, Opened), (4_700, DOWN), (20_000, DOWN), (27_999, DOWN), (29_999, DOWN), (30_000, DOWN), (40_000, Picture)],
                &[t(0), Nothing, t(250), t(500), t(1_000), t(2_000), GiveUp, Nothing],
                Totals::default(),
            ),
            (
                "a last picture that is old already (a loss before the first one, a still screen) still gets its tries; the time lost is the whole gap",
                &[(100_000, Event::Down { since_ms: 10_000 }), (100_100, Event::Down { since_ms: 10_000 }), (100_900, Opened), (101_000, Picture)],
                &[t(0), t(250), Nothing, Nothing],
                Totals { reconnects: 1, lost_ms: 91_000, ..Totals::default() },
            ),
            (
                "a bitrate step is counted apart, from the moment it was decided",
                &[(60_000, Step), (60_700, Opened), (60_900, Picture)],
                &[t(0), Nothing, Nothing],
                Totals { steps: 1, step_ms: 900, ..Totals::default() },
            ),
            (
                "a step whose reopen fails becomes a reconnect",
                &[(60_000, Step), (60_500, Event::Down { since_ms: 59_990 }), (61_500, Opened), (62_000, Picture)],
                &[t(0), t(250), Nothing, Nothing],
                Totals { reconnects: 1, lost_ms: 2_000, ..Totals::default() },
            ),
        ];
        for (name, events, actions, totals) in table {
            assert_eq!(run(events), (actions.to_vec(), totals), "{name}");
        }
    }

    #[test]
    fn a_picture_of_the_old_stream_does_not_end_an_outage() {
        let mut m = Machine::default();
        assert_eq!(m.on(1_000, DOWN), Try { after_ms: 0 });
        assert_eq!((m.on(1_100, Picture), m.totals, m.progress(1_100)), (Nothing, Totals::default(), (1, 29)));
    }

    #[test]
    fn a_try_that_hangs_is_cut_at_the_deadline() {
        let mut m = Machine::default();
        assert!(!m.expired(u64::MAX), "nothing is lost");
        assert_eq!(m.on(1_000, DOWN), Try { after_ms: 0 });
        // no event comes (the one try is still connecting): the clock alone ends it, 30 s after the loss was noticed
        assert!(!m.expired(30_999) && m.expired(31_000));
        m.on(31_500, Opened);
        assert!(!m.expired(40_000), "a stream that did open is not given up on; if it stays silent that is a new Down");
        assert_eq!(m.on(41_500, DOWN), GiveUp, "it died within 10 s of opening: still the same outage, long over");
    }

    #[test]
    fn a_reopened_stream_that_lived_ten_seconds_without_a_picture_is_back_and_its_loss_is_a_new_outage() {
        // a minimised window presents nothing, so no Picture ever ends the first outage
        let mut m = Machine::default();
        assert_eq!((m.on(1_000, DOWN), m.on(1_500, Opened)), (Try { after_ms: 0 }, Nothing));
        assert_eq!(m.on(40_000, DOWN), Try { after_ms: 0 }, "not GiveUp: its own 30 s and its own first try");
        assert_eq!((m.totals, m.progress(40_000)), (Totals { reconnects: 1, lost_ms: 1_500, ..Totals::default() }, (1, 30)), "the first one is counted to when it opened");
        assert!(!m.expired(69_999) && m.expired(70_000));
    }

    #[test]
    fn a_link_that_keeps_dropping_is_given_up_on() {
        let mut m = Machine::default();
        for i in 0..FLAP_MAX as u64 {
            let t = i * 20_000;
            assert_eq!((m.on(t, Event::Down { since_ms: t }), m.on(t + 500, Opened), m.on(t + 900, Picture)), (Try { after_ms: 0 }, Nothing, Nothing), "{i}");
        }
        assert_eq!(m.on(90_000, Step), Try { after_ms: 0 }, "a bitrate step is not a loss");
        assert_eq!((m.on(90_500, Opened), m.on(90_600, Picture)), (Nothing, Nothing));
        assert_eq!(m.on(100_000, DOWN), TooMany, "the sixth loss in five minutes");
        assert!(!m.expired(u64::MAX) && m.totals.reconnects == 5, "no outage was started");
        // the first reconnect was done at 900: five minutes later it no longer counts
        assert_eq!(m.on(300_899, DOWN), TooMany);
        assert_eq!(m.on(300_900, DOWN), Try { after_ms: 0 });
        // the same bound when the window shows nothing (each outage ends by living 10 s)
        let mut m = Machine::default();
        let mut acts = vec![];
        for i in 0..FLAP_MAX as u64 {
            acts.push(m.on(i * 20_000, DOWN));
            m.on(i * 20_000 + 500, Opened);
        }
        assert_eq!(acts.last(), Some(&Try { after_ms: 0 }));
        assert_eq!(m.on(130_000, DOWN), TooMany);
    }

    #[test]
    fn the_texts() {
        assert_eq!(status(None, (3, 21)), "connection lost: reconnecting (try 3, giving up in 21 s)");
        assert_eq!(status(Some(7_000), (1, 29)), "changing the bitrate to 7000 kbit/s");
        assert_eq!(status(Some(7_000), (2, 28)), "connection lost: reconnecting (try 2, giving up in 28 s)");
        assert_eq!(summary(&Totals::default(), None), "", "the default output gains nothing");
        let t = Totals { reconnects: 2, lost_ms: 6_240, steps: 1, step_ms: 900 };
        assert_eq!(summary(&t, None), "reconnects 2 (6.2 s lost)");
        assert_eq!(summary(&t, Some(7_000)), "reconnects 2 (6.2 s lost), bitrate 7000 kbit/s (auto, 1 steps, 0.9 s)");
        assert_eq!(summary(&Totals::default(), Some(10_000)), "bitrate 10000 kbit/s (auto, 0 steps, 0.0 s)");
    }
}
