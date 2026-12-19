//! The on-screen stats (`play --stats`, Ctrl+Alt+S): the rolling windows and the text. No Win32; `win/overlay.rs` draws it.
use std::collections::VecDeque;

/// Samples of the last `span` seconds: (time in seconds, value).
pub struct Roll {
    v: VecDeque<(f64, f64)>,
    span: f64,
}

impl Roll {
    pub fn new(span: f64) -> Roll {
        Roll { v: VecDeque::new(), span }
    }

    pub fn push(&mut self, t: f64, value: f64) {
        self.v.push_back((t, value));
        self.drop_old(t);
    }

    fn drop_old(&mut self, t: f64) {
        while self.v.front().is_some_and(|x| x.0 < t - self.span) {
            self.v.pop_front();
        }
    }

    /// Samples per second over the span (a rolling window shorter than the span at the start reads low).
    pub fn rate(&mut self, t: f64) -> f64 {
        self.drop_old(t);
        self.v.len() as f64 / self.span
    }

    /// Mean and 95th percentile (nearest rank) of the values still in the window; None when it is empty.
    pub fn mean_p95(&mut self, t: f64) -> Option<(f64, f64)> {
        self.drop_old(t);
        if self.v.is_empty() {
            return None;
        }
        let mut s: Vec<f64> = self.v.iter().map(|x| x.1).collect();
        s.sort_by(f64::total_cmp);
        Some((s.iter().sum::<f64>() / s.len() as f64, s[(s.len() * 95).div_ceil(100) - 1]))
    }
}

/// What the overlay says; every time in milliseconds.
pub struct Figures {
    pub size: (u32, u32),
    pub codec: String,
    pub fps: f64,
    pub decode: Option<(f64, f64)>,
    pub present: Option<(f64, f64)>,
    /// First packet of a frame to its Present returning.
    pub packet: Option<(f64, f64)>,
    pub dropped: u64,
    pub recovered: u64,
    /// Host processing time, mean (frames that report none are left out).
    pub host: Option<f64>,
}

pub fn text(f: &Figures) -> String {
    let pair = |x: Option<(f64, f64)>| x.map_or("-".into(), |(m, p)| format!("{m:.2} ms (p95 {p:.2})"));
    format!(
        "{}x{} {}\npresented {:.1} fps\ndecode {}\npresent {}\npacket to present {}\nlost/dropped {}, FEC recovered {}\nhost {}",
        f.size.0, f.size.1, f.codec, f.fps, pair(f.decode), pair(f.present), pair(f.packet), f.dropped, f.recovered,
        f.host.map_or("-".into(), |h| format!("{h:.1} ms"))
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mean_p95_and_the_window_edge() {
        let mut r = Roll::new(1.0);
        assert_eq!(r.mean_p95(0.0), None);
        for i in 1..=20 {
            r.push(0.0 + f64::from(i) * 0.01, f64::from(i));
        }
        let (m, p) = r.mean_p95(0.2).unwrap();
        assert_eq!((m, p), (10.5, 19.0)); // nearest rank: ceil(0.95 * 20) = 19th value
        assert_eq!(r.rate(0.2), 20.0);
        // later, the old samples fall out: only the last one is left
        r.push(1.25, 100.0);
        assert_eq!(r.mean_p95(1.25), Some((100.0, 100.0)), "the samples up to 0.2 s are older than a second");
        assert_eq!(r.mean_p95(5.0), None);
    }

    #[test]
    fn the_text_has_every_figure_and_dashes_for_unknown_ones() {
        let f = Figures { size: (1920, 1080), codec: "H264".into(), fps: 199.84, decode: Some((0.5, 0.9)), present: None, packet: Some((5.123, 7.0)), dropped: 2, recovered: 7, host: None };
        assert_eq!(text(&f), "1920x1080 H264\npresented 199.8 fps\ndecode 0.50 ms (p95 0.90)\npresent -\npacket to present 5.12 ms (p95 7.00)\nlost/dropped 2, FEC recovered 7\nhost -");
        assert!(text(&Figures { host: Some(2.34), ..f }).ends_with("host 2.3 ms"));
    }
}
