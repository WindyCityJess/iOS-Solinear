//! `solclient play` on macOS: one thread, the main one (AppKit insists), pumps the window's events, steps the stream, decodes every frame and shows every picture as soon as it is decoded, as `win::play` does.
use super::audio_out::AudioOut;
use super::capture;
use super::decode::{self, Decoder};
use super::opus::OpusDecoder;
use super::pads::GcPads;
use super::present::Window;
use crate::macinput::{Capture, Ev};
use crate::pads::Poller;
use crate::playargs::{self, Args, Choice};
use crate::session::{self, Session, StreamConfig};
use crate::stream::{self, Output, Stream};
use crate::video::Codec;
use crate::{apps, rtsp, Result};
use objc2::MainThreadMarker;
use objc2_foundation::{NSActivityOptions, NSProcessInfo, NSString};
use rand::rngs::OsRng;
use std::time::{Duration, Instant};

struct Played {
    codec: Codec,
    decoded: u64,
    presented: u64,
    avg_decode_ms: f64,
    audio: Option<crate::audio::PaceStats>,
    captured: u64,
    /// Per presented picture: its frame's host processing (0.1 ms units) and first packet to handed to the display layer (us).
    lat: Vec<(u16, u32)>,
    /// The window line, sampled about 1 s after the first picture.
    win: Option<String>,
}

/// `play <query> [options]`: opens a window, plays until it is closed, Esc is pressed or `--seconds` have passed, and quits the session on every way out.
pub fn command(host: &str, port: u16, query: &str, opts: &[&str], dir: &std::path::Path) -> Result<()> {
    objc2::rc::autoreleasepool(|_| command_in_pool(host, port, query, opts, dir))
}

fn command_in_pool(host: &str, port: u16, query: &str, opts: &[&str], dir: &std::path::Path) -> Result<()> {
    let args = playargs::parse(opts)?;
    crate::rxopt::from_env()?; // a misspelt SOLCLIENT_RX_OPT stops here, before anything starts
    let mtm = MainThreadMarker::new().ok_or("play must run on the main thread")?;
    let hevc = decode::supported(Codec::Hevc);
    if args.codec == Choice::Hevc && !hevc {
        return Err("--codec hevc: this Mac has no hardware HEVC decoder".into());
    }
    let (mut net, uid) = crate::http::Net::paired(host, port, dir)?;
    let list = apps::list(&mut net, &uid, &mut OsRng)?;
    let app = apps::find(&list, query).ok_or_else(|| format!("no app {query:?} on the host"))?;
    let sc = StreamConfig { width: args.size.0, height: args.size.1, fps: args.fps, bitrate_kbps: playargs::bitrate(&args), audio_encryption: true, hevc: args.codec != Choice::H264 && hevc, packet_size: args.packet_size, ten_bit: false, av1: false, surround: Default::default() };
    let mut window = Window::new(mtm, args.size, args.secondary, args.fullscreen)?;
    let session = session::start(&mut net, &uid, app, &sc, &mut OsRng)?;
    let got = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| play(&args, &mut window, &session, &sc))).unwrap_or_else(|_| Err("the play loop panicked".into()));
    window.close();
    drop(window); // before the blocking quit
    let quit = session::quit_within(&mut net, &uid, &mut OsRng, session::QUIT_TIMEOUT);
    let (p, v) = match (got, quit) {
        (Err(e), q) => {
            if let Err(q) = q {
                eprintln!("the quit failed too: {q}");
            }
            return Err(e);
        }
        (Ok(x), q) => {
            q?;
            x
        }
    };
    let audio = p.audio.map_or("no audio".into(), |a| format!("audio played {}, dropped late {}, found empty {}", a.played, a.dropped, a.found_empty));
    println!("{:?}: frames received {}, dropped {}, decoded {}, presented {}, average decode {:.2} ms, {audio}, input packets captured {} (sending {})", p.codec, v.frames, v.dropped, p.decoded, p.presented, p.avg_decode_ms, p.captured, if args.send_input { "on" } else { "off" });
    if args.stats {
        println!("stats: {:.1} pictures handed to the display layer per second (the screen shows the last one of each refresh), {} packets recovered by FEC, {} bytes of video received", p.presented as f64 / v.seconds.max(0.001), v.recovered, v.bytes);
        println!("{}", crate::bench::latency_line(&p.lat));
        println!("{}", p.win.as_deref().unwrap_or("window: no picture was presented, not sampled"));
    }
    Ok(())
}

struct Video {
    frames: u64,
    dropped: u64,
    recovered: u64,
    bytes: u64,
    seconds: f64,
}

fn play(args: &Args, window: &mut Window, session: &Session, sc: &StreamConfig) -> Result<(Played, Video)> {
    let mut s = stream::open(&mut rtsp::Tcp::new(&session.rtsp_url)?, session, sc)?;
    let t0 = Instant::now();
    let played = run(args, window, &mut s);
    let seconds = t0.elapsed().as_secs_f64();
    let st = s.finish();
    let v = st.map(|(v, _)| Video { frames: v.frames, dropped: v.dropped, recovered: v.recovered, bytes: v.bytes, seconds });
    played.and_then(|p| Ok((p, v?)))
}

fn run(args: &Args, window: &mut Window, s: &mut Stream) -> Result<Played> {
    let codec = s.negotiated.codec;
    if args.codec == Choice::Hevc && codec != Codec::Hevc {
        return Err("--codec hevc: the host does not offer HEVC".into());
    }
    let mut decoder = Decoder::new(codec, false)?;
    // Muted: no decoder and no queue are made, so no sound can come out.
    let mut audio = (!args.muted).then(|| OpusDecoder::new().and_then(|d| Ok((d, AudioOut::new(false, args.volume)?)))).and_then(|r| r.map_err(|e| eprintln!("no audio: {e}")).ok());
    let mut capture = Capture::new(window.client(), args.size);
    if args.capture_mouse {
        capture.arm_mouse();
    }
    let mut pads = args.gamepads.then(|| {
        let mut p = Poller::new();
        p.rumble = false; // not built: the arrival must not claim it
        (p, GcPads::default())
    });
    let (t0, mut was_front) = (Instant::now(), false);
    let (mut decoded, mut presented, mut decode_time, mut captured) = (0u64, 0u64, Duration::ZERO, 0u64);
    let (mut lat, mut win, mut first_shown) = (Vec::new(), None, None::<Instant>);
    let mut open = true;
    let (mut occ_at, mut occ) = (Instant::now(), (0u32, 0u32));
    // No App Nap or timer coalescing for the loop while it streams.
    let proc = NSProcessInfo::processInfo();
    let activity = proc.beginActivityWithOptions_reason(NSActivityOptions::UserInitiated | NSActivityOptions::LatencyCritical, &NSString::from_str("streaming"));
    // A panic in the loop must still release keys and the mouse: it is caught, cleaned up after, and resumed.
    let looped = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<()> {
        while open && !capture.close && args.seconds.is_none_or(|n| t0.elapsed() < Duration::from_secs(n)) {
            // One pool per turn: AppKit and the pad calls autorelease objects that would otherwise pile up for the whole session.
            objc2::rc::autoreleasepool(|_| -> Result<()> {
                open = window.pump(|e| {
                    if let Some(ev) = capture::convert(e) {
                        capture.event(ev);
                    }
                });
                capture.client = window.client();
                if occ_at.elapsed() >= Duration::from_secs(1) {
                    occ = (occ.0 + u32::from(window.occluded()), occ.1 + 1);
                    occ_at = Instant::now();
                }
                let front = window.foreground();
                if front != was_front {
                    was_front = front;
                    capture.event(Ev::Focus(front));
                }
                capture::apply(capture.mouse_actions());
                let mut packets = capture.take();
                if let Some((poller, gc)) = &mut pads {
                    gc.refresh();
                    poller.send_input = args.send_input;
                    packets.extend(poller.turn(t0.elapsed().as_millis() as u64, front, gc));
                    s.take_rumble();
                }
                crate::pads::deliver(packets, &mut captured, args.send_input, |p| s.control.send_input(p))?;

                let mut failed: Result<()> = Ok(());
                s.step_for(Duration::from_millis(5), |o| match o {
                    Output::Audio(a) => {
                        if let Some((d, out)) = &mut audio {
                            match d.decode(&a.data) {
                                Ok(pcm) => out.write(&pcm),
                                Err(e) => {
                                    eprintln!("audio stopped: {e}");
                                    audio = None;
                                }
                            }
                        }
                    }
                    Output::Frame(f) if failed.is_ok() => {
                        let t = Instant::now();
                        match decoder.decode(&f.data) {
                            Ok(pics) => {
                                decode_time += t.elapsed();
                                decoded += pics.len() as u64;
                                // Every picture is shown as soon as it is decoded, in order: none is replaced. After a long stall up to 128 queued frames are decoded and shown one after another (about 0.2 s of fast catch-up).
                                for p in pics {
                                    window.show(p);
                                    presented += 1;
                                    first_shown.get_or_insert_with(Instant::now);
                                    lat.push((f.host_100us, f.t_first.elapsed().as_micros().min(u128::from(u32::MAX)) as u32));
                                }
                            }
                            Err(e) => failed = Err(e),
                        }
                    }
                    Output::Frame(_) => {}
                })?;
                failed?;
                if decoder.take_lost() {
                    s.control.request_idr()?; // the host sends the parameter sets only with an IDR frame: without one the picture would freeze for good
                }
                if win.is_none() && first_shown.is_some_and(|t| t.elapsed() >= Duration::from_secs(1)) {
                    let (ok, line) = window.probe();
                    if !ok {
                        eprintln!("warning: the window is covered or on another space 1 s after the first picture ({line})");
                    }
                    win = Some(line);
                }
                Ok(())
            })?;
        }
        Ok(())
    }));
    unsafe { proc.endActivity(&activity) };
    // Every way out: let go of what the host holds, give the cursor back.
    capture.release_mouse();
    capture.event(Ev::Focus(false));
    capture::apply(capture.mouse_actions());
    let last = capture.take();
    let _ = crate::pads::deliver(last, &mut captured, args.send_input, |p| s.control.send_input(p));
    if let Some((poller, _)) = &mut pads {
        let _ = crate::pads::deliver(poller.turn(t0.elapsed().as_millis() as u64, false, &mut GcPads::default()), &mut captured, args.send_input, |p| s.control.send_input(p));
    }
    looped.unwrap_or_else(|p| std::panic::resume_unwind(p))?;
    Ok(Played { codec, decoded, presented, avg_decode_ms: decode_time.as_secs_f64() * 1000.0 / decoded.max(1) as f64, audio: audio.as_ref().map(|a| a.1.stats()), captured, lat, win: win.map(|w| format!("{w}, occluded {} of {} s", occ.0, occ.1)) })
}
