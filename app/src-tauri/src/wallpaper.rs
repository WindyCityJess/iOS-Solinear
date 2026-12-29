//! Desktop wallpapers on device cards. Host: this computer's wallpaper as a small JPEG, served on `GET /wallpaper`
//! to the owner's own devices only (agent.rs). Client: the last copy of each own PC's wallpaper, kept in the data
//! folder so a PC that is asleep still shows it.
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime};

pub const MAX_W: u32 = 480;
const QUALITY: u8 = 70;
/// How often the source file is looked at again.
const CHECK_EVERY: Duration = Duration::from_secs(180);

/// A wallpaper JPEG and its id (a short hash of the bytes).
pub type Pic = (Arc<Vec<u8>>, String);

pub fn id_of(jpeg: &[u8]) -> String {
    Sha256::digest(jpeg)[..8].iter().map(|b| format!("{b:02x}")).collect()
}

/// The size to scale a `w`×`h` picture to: at most MAX_W wide, same shape, never bigger than it is.
pub fn fit(w: u32, h: u32) -> (u32, u32) {
    let tw = w.clamp(1, MAX_W);
    (tw, ((h as u64 * tw as u64) / w.max(1) as u64).clamp(1, u16::MAX as u64) as u32)
}

/// What tells one wallpaper from the next without reading it: the file, when it changed, how long it is.
type Stamp = (PathBuf, Option<SystemTime>, u64);

fn stamp(p: PathBuf) -> Option<Stamp> {
    let m = std::fs::metadata(&p).ok()?;
    Some((p, m.modified().ok(), m.len()))
}

/// Look at the source again? Not before CHECK_EVERY has passed since the last look.
fn due(last: Option<Instant>, now: Instant) -> bool {
    last.is_none_or(|t| now.duration_since(t) >= CHECK_EVERY)
}

/// Make the JPEG again? Only when the source is another file, or the same one changed.
fn changed(cached: Option<&Stamp>, source: Option<&Stamp>) -> bool {
    cached != source
}

struct Cache {
    looked: Option<Instant>,
    stamp: Option<Stamp>,
    pic: Option<Pic>,
}

static CACHE: Mutex<Cache> = Mutex::new(Cache { looked: None, stamp: None, pic: None });
static BUSY: AtomicBool = AtomicBool::new(false);

/// This computer's wallpaper as last made. Never waits: a look that is due runs on its own thread (a Mac's
/// System Events can take seconds), so the first call after start answers None.
/// `Some(None)`: looked, and there is none (a plain colour); `None`: not looked yet.
pub fn current() -> Option<Option<Pic>> {
    let c = CACHE.lock().unwrap();
    if due(c.looked, Instant::now()) && !BUSY.swap(true, Ordering::SeqCst) {
        std::thread::spawn(|| {
            let src = source().and_then(stamp);
            let old = CACHE.lock().unwrap().stamp.clone();
            let pic = changed(old.as_ref(), src.as_ref()).then(|| src.as_ref().and_then(|s| jpeg_of(&s.0).ok()).map(|j| { let id = id_of(&j); (Arc::new(j), id) }));
            let mut c = CACHE.lock().unwrap();
            if let Some(pic) = pic {
                c.pic = pic;
                c.stamp = src;
            }
            c.looked = Some(Instant::now());
            BUSY.store(false, Ordering::SeqCst);
        });
    }
    c.looked.map(|_| c.pic.clone())
}

/// A screenshot of this computer's desktop, saved to a temp file for `jpeg_of` to scale down. The card shows the
/// live desktop (open windows and all), matching the Mac host. Older builds showed the wallpaper *file*; a capture
/// also works when the desktop is a plain colour and follows what is actually on screen.
#[cfg(windows)]
fn source() -> Option<PathBuf> {
    // A fresh capture each look (removed first, so its mtime/len tell current() it changed), at most every
    // CHECK_EVERY. Same GDI grab Peek uses (control.rs); WIC in jpeg_of does the downscale. No GPU needed.
    let out = std::env::temp_dir().join(format!("solinear-deskcard-{}.bmp", std::process::id()));
    let _ = std::fs::remove_file(&out);
    capture_desktop_bmp(&out).ok()?;
    out.is_file().then_some(out)
}

/// Capture the primary display to a 32-bpp top-down BMP (a format WIC reads). Alpha is forced opaque afterwards:
/// BitBlt leaves the top byte undefined, and WIC would otherwise read it as transparency and render the card black.
#[cfg(windows)]
fn capture_desktop_bmp(out: &Path) -> Result<(), String> {
    use windows::Win32::Graphics::Gdi::*;
    use windows::Win32::UI::WindowsAndMessaging::{GetSystemMetrics, SM_CXSCREEN, SM_CYSCREEN};
    let (w, h) = unsafe { (GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)) };
    if w <= 0 || h <= 0 {
        return Err("no screen".into());
    }
    let mut px = vec![0u8; (w as usize) * (h as usize) * 4];
    unsafe {
        let screen = GetDC(None);
        let mem = CreateCompatibleDC(Some(screen));
        let bmp = CreateCompatibleBitmap(screen, w, h);
        let old = SelectObject(mem, bmp.into());
        let copied = BitBlt(mem, 0, 0, w, h, Some(screen), 0, 0, SRCCOPY | CAPTUREBLT);
        let mut bi = BITMAPINFO::default();
        bi.bmiHeader = BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32, biWidth: w, biHeight: -h, // negative: top row first
            biPlanes: 1, biBitCount: 32, biCompression: BI_RGB.0, ..Default::default()
        };
        let rows = GetDIBits(mem, bmp, 0, h as u32, Some(px.as_mut_ptr().cast()), &mut bi, DIB_RGB_COLORS);
        SelectObject(mem, old);
        let _ = DeleteObject(bmp.into());
        let _ = DeleteDC(mem);
        ReleaseDC(None, screen);
        copied.map_err(|e| format!("couldn't capture the screen: {e}"))?;
        if rows == 0 {
            return Err("couldn't read the screen".into());
        }
    }
    for p in px.chunks_exact_mut(4) {
        p[3] = 0xFF;
    }
    write_bmp32(out, w as u32, h as u32, &px).map_err(|e| e.to_string())
}

/// A 32-bpp top-down BMP file from BGRA pixels: BITMAPFILEHEADER + BITMAPINFOHEADER, no row padding at 32 bpp.
#[cfg(windows)]
fn write_bmp32(out: &Path, w: u32, h: u32, bgra: &[u8]) -> std::io::Result<()> {
    let filesize = 54 + bgra.len();
    let mut f = Vec::with_capacity(filesize);
    f.extend_from_slice(b"BM");
    f.extend_from_slice(&(filesize as u32).to_le_bytes());
    f.extend_from_slice(&0u32.to_le_bytes()); // reserved
    f.extend_from_slice(&54u32.to_le_bytes()); // pixel-data offset
    f.extend_from_slice(&40u32.to_le_bytes()); // BITMAPINFOHEADER size
    f.extend_from_slice(&(w as i32).to_le_bytes());
    f.extend_from_slice(&(-(h as i32)).to_le_bytes()); // top-down
    f.extend_from_slice(&1u16.to_le_bytes()); // planes
    f.extend_from_slice(&32u16.to_le_bytes()); // bpp
    f.extend_from_slice(&0u32.to_le_bytes()); // BI_RGB
    f.extend_from_slice(&(bgra.len() as u32).to_le_bytes());
    f.extend_from_slice(&0i32.to_le_bytes()); // x ppm
    f.extend_from_slice(&0i32.to_le_bytes()); // y ppm
    f.extend_from_slice(&0u32.to_le_bytes()); // colours used
    f.extend_from_slice(&0u32.to_le_bytes()); // colours important
    f.extend_from_slice(bgra);
    std::fs::write(out, &f)
}

#[cfg(target_os = "macos")]
fn source() -> Option<PathBuf> {
    // The card shows the desktop itself, as a screenshot of the main display — not the wallpaper file. A Mac's
    // desktop may be a plain colour (no wallpaper picture to read), and reading the wallpaper would need System
    // Events (osascript). screencapture needs only the Screen Recording permission Solinear already uses for Peek:
    // no GPU, no System Events. A fresh capture each look (removed first, so its mtime/len tell current() it
    // changed) lets the card follow the live desktop, at most once every CHECK_EVERY.
    let out = std::env::temp_dir().join(format!("solinear-deskcard-{}.png", std::process::id()));
    let _ = std::fs::remove_file(&out);
    let ok = std::process::Command::new("screencapture").args(["-x", "-t", "png"]).arg(&out)
        .status().map(|s| s.success()).unwrap_or(false);
    (ok && out.is_file()).then_some(out)
}

#[cfg(not(any(windows, target_os = "macos")))]
fn source() -> Option<PathBuf> {
    None
}

/// A child's output, None if it fails or takes longer than `limit` (the first use can wait on a permission prompt).
#[cfg(target_os = "macos")]
fn run_for(cmd: &mut std::process::Command, limit: Duration) -> Option<Vec<u8>> {
    use std::io::Read;
    let mut child = cmd.stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::null()).spawn().ok()?;
    let end = Instant::now() + limit;
    loop {
        match child.try_wait() {
            Ok(Some(st)) if st.success() => {
                let mut out = vec![];
                child.stdout.take()?.read_to_end(&mut out).ok()?;
                return Some(out);
            }
            Ok(None) if Instant::now() < end => std::thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
}

/// The picture at `path` (any format Windows can open) as a JPEG at most MAX_W wide.
#[cfg(windows)]
pub fn jpeg_of(path: &Path) -> Result<Vec<u8>, String> {
    use windows::core::HSTRING;
    use windows::Win32::Foundation::GENERIC_READ;
    use windows::Win32::Graphics::Imaging::*;
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED};
    let e = |e: windows::core::Error| e.to_string();
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED); // fails harmlessly if this thread already did
        let wic: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).map_err(e)?;
        let frame = wic.CreateDecoderFromFilename(&HSTRING::from(path.as_os_str()), None, GENERIC_READ, WICDecodeMetadataCacheOnDemand).map_err(e)?
            .GetFrame(0).map_err(e)?;
        let (mut w, mut h) = (0, 0);
        frame.GetSize(&mut w, &mut h).map_err(e)?;
        if w == 0 || h == 0 {
            return Err("empty picture".into());
        }
        // to plain BGR first: the scaler doesn't take every format a wallpaper can be in (CMYK, 16-bit, palette)
        let bgr = wic.CreateFormatConverter().map_err(e)?;
        bgr.Initialize(&frame, &GUID_WICPixelFormat24bppBGR, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeCustom).map_err(e)?;
        let (tw, th) = fit(w, h);
        let small = wic.CreateBitmapScaler().map_err(e)?;
        small.Initialize(&bgr, tw, th, WICBitmapInterpolationModeFant).map_err(e)?;
        let mut px = vec![0u8; (tw * th * 3) as usize];
        small.CopyPixels(std::ptr::null(), tw * 3, &mut px).map_err(e)?;
        let mut jpg = vec![];
        jpeg_encoder::Encoder::new(&mut jpg, QUALITY).encode(&px, tw as u16, th as u16, jpeg_encoder::ColorType::Bgr).map_err(|e| e.to_string())?;
        Ok(jpg)
    }
}

#[cfg(target_os = "macos")]
pub fn jpeg_of(path: &Path) -> Result<Vec<u8>, String> {
    let out = std::env::temp_dir().join(format!("solinear-wallpaper-{}.jpg", std::process::id()));
    // shortcut: a picture narrower than MAX_W is scaled up; no real wallpaper is that small
    let ok = run_for(std::process::Command::new("sips").args(["--resampleWidth", &MAX_W.to_string(), "-s", "format", "jpeg", "-s", "formatOptions", &QUALITY.to_string()])
        .arg(path).arg("--out").arg(&out), Duration::from_secs(20)).is_some();
    let jpg = std::fs::read(&out);
    let _ = std::fs::remove_file(&out);
    jpg.ok().filter(|j| ok && j.starts_with(&[0xFF, 0xD8])).ok_or_else(|| "sips could not read the wallpaper".into())
}

#[cfg(not(any(windows, target_os = "macos")))]
pub fn jpeg_of(_path: &Path) -> Result<Vec<u8>, String> {
    Err("not supported".into())
}

// ---- client: the last copy of each own PC's wallpaper, `<dir>/<ip>.jpg` and its id in `<dir>/<ip>.id` ----

pub fn dir() -> PathBuf {
    crate::store::data_dir().join("wallpapers")
}

/// `ip` comes from the page and from the network: only a real address ever becomes a file name.
fn file(dir: &Path, ip: &str, ext: &str) -> Option<PathBuf> {
    let ip: std::net::IpAddr = ip.parse().ok()?;
    Some(dir.join(format!("{}.{ext}", ip.to_string().replace(':', "_"))))
}

/// The id of the copy kept for `ip`, None if there is none.
pub fn kept_id(dir: &Path, ip: &str) -> Option<String> {
    let id = std::fs::read_to_string(file(dir, ip, "id")?).ok()?;
    file(dir, ip, "jpg")?.exists().then_some(id)
}

pub fn kept(dir: &Path, ip: &str) -> Option<(Vec<u8>, String)> {
    Some((std::fs::read(file(dir, ip, "jpg")?).ok()?, kept_id(dir, ip)?))
}

pub fn keep(dir: &Path, ip: &str, jpeg: &[u8], id: &str) -> std::io::Result<()> {
    let (Some(jpg), Some(idf)) = (file(dir, ip, "jpg"), file(dir, ip, "id")) else { return Err(std::io::ErrorKind::InvalidInput.into()) };
    std::fs::create_dir_all(dir)?;
    std::fs::write(jpg, jpeg)?;
    std::fs::write(idf, id)
}

pub fn forget(dir: &Path, ip: &str) {
    for ext in ["jpg", "id"] {
        if let Some(f) = file(dir, ip, ext) {
            let _ = std::fs::remove_file(f);
        }
    }
}

/// What to do about a PC's copy, from the `wallpaper` field of its `/info` (None: an older build, or it has not
/// looked yet; "": it has none; else the id) and the id of the copy kept.
#[derive(Debug, PartialEq)]
pub enum Todo {
    Nothing,
    Fetch,
    Forget,
}

pub fn todo(theirs: Option<&str>, kept: Option<&str>) -> Todo {
    match (theirs, kept) {
        (Some(""), Some(_)) => Todo::Forget,
        (Some(id), k) if !id.is_empty() && k != Some(id) => Todo::Fetch,
        _ => Todo::Nothing,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fit_never_wider_than_480_and_never_bigger() {
        assert_eq!(fit(3840, 2160), (480, 270));
        assert_eq!(fit(2560, 1080), (480, 202));
        assert_eq!(fit(480, 300), (480, 300));
        assert_eq!(fit(320, 200), (320, 200));
        assert_eq!(fit(1080, 1920), (480, 853));
        assert_eq!(fit(4000, 1), (480, 1));
    }

    #[test]
    fn looks_at_most_every_few_minutes() {
        let now = Instant::now();
        assert!(due(None, now));
        assert!(!due(Some(now), now + Duration::from_secs(60)));
        assert!(due(Some(now), now + CHECK_EVERY));
    }

    #[test]
    fn remade_only_when_the_source_changed() {
        let t = SystemTime::UNIX_EPOCH + Duration::from_secs(5);
        let a: Stamp = ("a.jpg".into(), Some(t), 10);
        assert!(!changed(Some(&a), Some(&a.clone())));
        assert!(!changed(None, None));
        assert!(changed(None, Some(&a)));
        assert!(changed(Some(&a), None)); // switched to a plain colour
        assert!(changed(Some(&a), Some(&("b.jpg".into(), Some(t), 10))));
        assert!(changed(Some(&a), Some(&("a.jpg".into(), Some(t + Duration::from_secs(1)), 10))));
        assert!(changed(Some(&a), Some(&("a.jpg".into(), Some(t), 11))));
    }

    #[test]
    fn client_fetches_only_a_new_id() {
        assert_eq!(todo(Some("aa"), None), Todo::Fetch);
        assert_eq!(todo(Some("aa"), Some("bb")), Todo::Fetch);
        assert_eq!(todo(Some("aa"), Some("aa")), Todo::Nothing);
        assert_eq!(todo(None, Some("aa")), Todo::Nothing); // asleep, older build, or not looked yet: keep the copy
        assert_eq!(todo(None, None), Todo::Nothing);
        assert_eq!(todo(Some(""), Some("aa")), Todo::Forget);
        assert_eq!(todo(Some(""), None), Todo::Nothing);
    }

    fn tmp(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("solinear-wp-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn kept_copies_by_ip_and_nothing_else() {
        let d = tmp("keep");
        assert_eq!(kept_id(&d, "100.64.0.2"), None);
        keep(&d, "100.64.0.2", b"\xFF\xD8jpeg", "aa").unwrap();
        assert_eq!(kept_id(&d, "100.64.0.2").as_deref(), Some("aa"));
        assert_eq!(kept(&d, "100.64.0.2"), Some((b"\xFF\xD8jpeg".to_vec(), "aa".into())));
        keep(&d, "fd7a::1", b"x", "bb").unwrap();
        assert!(d.join("fd7a__1.jpg").exists());
        for bad in ["..\\..\\config", "../x", "100.64.0.2/../x", "", "name"] {
            assert!(keep(&d, bad, b"x", "cc").is_err());
            assert_eq!(kept(&d, bad), None);
        }
        forget(&d, "100.64.0.2");
        assert_eq!(kept_id(&d, "100.64.0.2"), None);
        std::fs::remove_dir_all(&d).unwrap();
    }

    /// By hand (`cargo test this_pc -- --ignored --nocapture`): this computer's real wallpaper through the real decoder.
    #[cfg(windows)]
    #[test]
    #[ignore]
    fn this_pcs_wallpaper() {
        let Some(src) = source() else { return println!("no wallpaper picture (a plain colour)") };
        let j = jpeg_of(&src).unwrap();
        println!("{} bytes, {:?}, id {}", j.len(), jpeg_size(&j), id_of(&j));
        assert!(jpeg_size(&j).0 <= MAX_W && j.len() < 200_000);
    }

    /// Width and height from a JPEG's frame header.
    #[cfg(windows)]
    fn jpeg_size(j: &[u8]) -> (u32, u32) {
        let mut i = 2;
        while i + 9 < j.len() {
            let (marker, len) = (j[i + 1], u16::from_be_bytes([j[i + 2], j[i + 3]]) as usize);
            if (0xC0..=0xC2).contains(&marker) {
                return (u16::from_be_bytes([j[i + 7], j[i + 8]]) as u32, u16::from_be_bytes([j[i + 5], j[i + 6]]) as u32);
            }
            i += 2 + len;
        }
        panic!("no frame header");
    }

    #[cfg(windows)]
    #[test]
    fn wic_makes_a_small_jpeg_from_png_and_jpeg_wallpapers() {
        let d = tmp("wic");
        let (w, h) = (1920u32, 1080u32);
        let rgb: Vec<u8> = (0..w * h).flat_map(|i| [(i % w * 255 / w) as u8, (i / w * 255 / h) as u8, 96]).collect();
        let png_path = d.join("wall.png");
        let mut enc = png::Encoder::new(std::io::BufWriter::new(std::fs::File::create(&png_path).unwrap()), w, h);
        enc.set_color(png::ColorType::Rgb);
        enc.write_header().unwrap().write_image_data(&rgb).unwrap();
        let jpg_path = d.join("TranscodedWallpaper"); // Windows' own copy has no extension
        let mut big = vec![];
        jpeg_encoder::Encoder::new(&mut big, 90).encode(&rgb, w as u16, h as u16, jpeg_encoder::ColorType::Rgb).unwrap();
        std::fs::write(&jpg_path, &big).unwrap();
        for p in [&png_path, &jpg_path] {
            let j = jpeg_of(p).unwrap();
            assert!(j.starts_with(&[0xFF, 0xD8]) && j.ends_with(&[0xFF, 0xD9]));
            assert_eq!(jpeg_size(&j), (480, 270));
            assert!(j.len() < 60_000, "{} bytes", j.len());
            assert_eq!(id_of(&j).len(), 16);
        }
        // a small picture keeps its size
        let small = d.join("small.jpg");
        let mut s = vec![];
        jpeg_encoder::Encoder::new(&mut s, 90).encode(&rgb[..(320 * 200 * 3) as usize], 320, 200, jpeg_encoder::ColorType::Rgb).unwrap();
        std::fs::write(&small, &s).unwrap();
        assert_eq!(jpeg_size(&jpeg_of(&small).unwrap()), (320, 200));
        std::fs::write(d.join("not-a-picture"), b"hello").unwrap();
        assert!(jpeg_of(&d.join("not-a-picture")).is_err());
        assert!(jpeg_of(&d.join("missing.jpg")).is_err());
        std::fs::remove_dir_all(&d).unwrap();
    }
}
