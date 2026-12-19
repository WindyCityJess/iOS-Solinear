//! The options of `solclient play` on macOS: the ones that work, and a plain error for each Windows option that does not (yet). Pure.
use crate::{session, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Choice {
    Auto,
    H264,
    Hevc,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Args {
    pub muted: bool,
    pub volume: Option<f32>,
    pub seconds: Option<u64>,
    pub send_input: bool,
    pub gamepads: bool,
    pub fullscreen: bool,
    pub capture_mouse: bool,
    pub stats: bool,
    /// `--monitor`: None = where the system puts the window.
    pub secondary: Option<bool>,
    pub codec: Choice,
    pub size: (u32, u32),
    pub fps: u32,
    pub packet_size: usize,
    pub bitrate_kbps: Option<u32>,
}

impl Default for Args {
    fn default() -> Args {
        Args { muted: false, volume: None, seconds: None, send_input: false, gamepads: true, fullscreen: false, capture_mouse: false, stats: false, secondary: None, codec: Choice::Auto, size: (1280, 720), fps: 60, packet_size: session::DEFAULT_PACKET_SIZE, bitrate_kbps: None }
    }
}

/// Windows options with the reason they do nothing here; each takes a value when the bool is true.
const UNSUPPORTED: &[(&str, bool, &str)] = &[
    ("--shot", true, "no screenshots yet"),
    ("--bench", false, "the benchmark is Windows only"),
    ("--desktop", true, "the benchmark is Windows only"),
    ("--csv", true, "the benchmark is Windows only"),
    ("--display-stats", false, "the benchmark is Windows only"),
    ("--no-tearing", false, "the layer presenter has no tearing mode"),
    ("--no-waitable", false, "the layer presenter has no waitable swap chain"),
    ("--system-keys", false, "no keyboard hook for system shortcuts on macOS yet"),
    ("--10bit", false, "10-bit and HDR need the Metal presenter, which is not built yet"),
];

fn wxh(v: &str) -> Result<(u32, u32)> {
    let (w, h) = v.split_once('x').ok_or_else(|| format!("--size {v}: expected WxH"))?;
    let (w, h): (u32, u32) = (w.parse().map_err(|e| format!("--size {v}: {e}"))?, h.parse().map_err(|e| format!("--size {v}: {e}"))?);
    if w == 0 || h == 0 {
        return Err(format!("--size {v}: zero").into());
    }
    Ok((w, h))
}

pub fn parse(opts: &[&str]) -> Result<Args> {
    let mut a = Args::default();
    let mut it = opts.iter();
    while let Some(&o) = it.next() {
        if let Some((_, _, why)) = UNSUPPORTED.iter().find(|u| u.0 == o) {
            return Err(format!("{o} is not supported on macOS yet: {why}").into());
        }
        match o {
            "--mute" => a.muted = true,
            "--send-input" => a.send_input = true,
            "--no-gamepad" => a.gamepads = false,
            "--no-rumble" => {} // rumble is not built on macOS: there is nothing to turn off
            "--fullscreen" => a.fullscreen = true,
            "--capture-mouse" => a.capture_mouse = true,
            "--stats" => a.stats = true,
            "--vsync" => {} // the system already shows a window's pictures in step with the display: nothing to turn on
            _ => {
                let v = *it.next().ok_or_else(|| format!("{o}: needs a value"))?;
                match o {
                    "--monitor" => a.secondary = Some(match v { "secondary" => true, "primary" => false, _ => return Err(format!("--monitor {v}: primary or secondary").into()) }),
                    "--volume" => {
                        let x: f32 = v.parse().map_err(|e| format!("--volume {v}: {e}"))?;
                        if !(0.0..=1.0).contains(&x) {
                            return Err(format!("--volume {v}: must be between 0 and 1").into());
                        }
                        a.volume = Some(x);
                    }
                    "--seconds" => a.seconds = Some(v.parse().map_err(|e| format!("--seconds {v}: {e}"))?),
                    "--size" => a.size = wxh(v)?,
                    "--fps" => {
                        a.fps = v.parse().map_err(|e| format!("--fps {v}: {e}"))?;
                        if a.fps == 0 {
                            return Err("--fps 0".into());
                        }
                    }
                    "--packet-size" => {
                        a.packet_size = v.parse().map_err(|e| format!("--packet-size {v}: {e}"))?;
                        session::check_packet_size(a.packet_size)?;
                    }
                    "--bitrate" => {
                        let b = v.parse().map_err(|e| format!("--bitrate {v}: {e}"))?;
                        session::check_bitrate(b)?;
                        a.bitrate_kbps = Some(b);
                    }
                    "--codec" => a.codec = match v { "auto" => Choice::Auto, "h264" => Choice::H264, "hevc" => Choice::Hevc, _ => return Err(format!("--codec {v}: auto, h264 or hevc").into()) },
                    _ => return Err(format!("unknown play option {o}").into()),
                }
            }
        }
    }
    Ok(a)
}

/// The bitrate asked for: `--bitrate`, else 10 Mbit/s at 1280x720x60 scaled by pixels per second (the formula of `slot::bitrate_kbps`, which is Windows only).
pub fn bitrate(a: &Args) -> u32 {
    a.bitrate_kbps.unwrap_or_else(|| (10_000.0 * (u64::from(a.size.0) * u64::from(a.size.1) * u64::from(a.fps)) as f64 / (1280.0 * 720.0 * 60.0)) as u32)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn err(o: &[&str]) -> String {
        parse(o).unwrap_err().to_string()
    }

    #[test]
    fn the_defaults_and_every_working_option() {
        assert_eq!(parse(&[]).unwrap(), Args::default());
        let a = parse(&["--mute", "--volume", "0.5", "--seconds", "9", "--send-input", "--no-gamepad", "--fullscreen", "--codec", "hevc", "--bitrate", "5000", "--stats", "--size", "1920x1080", "--fps", "30", "--monitor", "secondary", "--packet-size", "1024", "--capture-mouse", "--no-rumble"]).unwrap();
        assert_eq!((a.muted, a.volume, a.seconds, a.send_input, a.gamepads, a.fullscreen, a.codec, a.bitrate_kbps, a.stats), (true, Some(0.5), Some(9), true, false, true, Choice::Hevc, Some(5000), true));
        assert_eq!((a.size, a.fps, a.secondary, a.packet_size, a.capture_mouse), ((1920, 1080), 30, Some(true), 1024, true));
    }

    #[test]
    fn every_windows_only_option_says_so() {
        for (o, takes, _) in UNSUPPORTED {
            let e = if *takes { err(&[o, "x"]) } else { err(&[o]) };
            assert!(e.contains(o) && e.contains("not supported on macOS yet"), "{e}");
        }
    }

    #[test]
    fn bad_values_and_unknown_options_are_errors() {
        assert!(err(&["--volume", "1.5"]).contains("between 0 and 1"));
        assert!(err(&["--size", "1920"]).contains("WxH") && err(&["--size", "0x5"]).contains("zero"));
        assert!(err(&["--codec", "av1"]).contains("auto, h264 or hevc"));
        assert!(err(&["--bitrate", "5"]).contains("bitrate"));
        assert!(err(&["--packet-size", "1000"]).contains("multiple of 16"));
        assert!(err(&["--seconds"]).contains("needs a value"));
        assert!(err(&["--frobnicate", "1"]).contains("unknown play option"));
        assert!(err(&["--monitor", "third"]).contains("primary or secondary"));
    }

    #[test]
    fn the_bitrate_follows_size_and_fps() {
        assert_eq!(bitrate(&Args::default()), 10_000);
        assert_eq!(bitrate(&Args { size: (1920, 1080), ..Args::default() }), 22_500);
        assert_eq!(bitrate(&Args { bitrate_kbps: Some(7000), ..Args::default() }), 7000);
    }
}
