//! The network layer: Solinear's own Tailscale node, run by the Go helper `solinear-net` (see CONTRACT.md).
//! Everything else talks to it through `Net`, so it can be faked in tests.
use crate::agent::Whois;
use crate::apollo::AGENT_PORT;
use crate::store;
use serde_json::{json, Value};
use std::collections::BTreeMap;

/// login_url's error when the helper is already running signed in: sign_in treats it as done, not a failure.
pub const SIGNED_IN: &str = "Already signed in.";
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub struct Status {
    pub signed_in: bool,
    pub login: Option<String>,
    pub name: Option<String>,
    /// This device's tailnet IP.
    pub ip: Option<String>,
}

#[allow(dead_code)] // path fields: for the UI to come
pub struct Peer {
    pub name: String,
    pub ip: String,
    pub online: bool,
    /// Path to the peer: `direct` and the DERP relay (code, name) when relayed. Old helpers: None.
    pub direct: Option<bool>,
    pub relay: Option<String>,
    pub relay_name: Option<String>,
    /// Another account's machine, shared into this one; `owner` is that account's login.
    pub shared: bool,
    pub owner: Option<String>,
}

pub trait Net: Whois {
    fn status(&self) -> Result<Status, String>;
    fn peers(&self) -> Result<Vec<Peer>, String>;
    /// (direct path?, round trip in ms)
    fn ping(&self, ip: &str) -> Result<(bool, Option<f64>), String>;
    /// Starts a login and returns the URL the user must open.
    fn login_url(&self) -> Result<String, String>;
    fn logout(&self) -> Result<(), String>;
    /// Call a host's agent: (status code, body). Err = unreachable.
    fn agent(&self, method: &str, ip: &str, path: &str, body: Option<Value>, timeout: Duration) -> Result<(u16, Value), String>;
    /// A host's desktop wallpaper (`GET /wallpaper`, owner only): the JPEG and its id; None if it gives us none.
    fn wallpaper(&self, _ip: &str, _timeout: Duration) -> Result<Option<(Vec<u8>, String)>, String> {
        Ok(None)
    }
    /// Where our own agent listens.
    fn agent_bind(&self, my_ip: &str) -> String;
    /// Expose (or stop exposing) this PC's agent and streaming ports to the owner's devices.
    fn host(&self, enabled: bool, owner: &str, agent: &str, secret: &str) -> Result<(), String>;
    /// Make `ip`'s streaming server reachable for Moonlight; returns the address to give Moonlight.
    fn connect(&self, ip: &str) -> Result<String, String>;
    fn disconnect(&self) {}
    /// Tell the helper who from other accounts may reach this host (guests.rs `helper_list`).
    fn guests(&self, _list: &Value) -> Result<(), String> {
        Ok(())
    }
    fn stop(&self) {}
    /// The network runs as a service that outlives this app ("always reachable", always.rs).
    fn persistent(&self) -> bool {
        false
    }
    /// What the service answers `/info` with while no app is attached.
    fn standby(&self, _info: &Value) {}
    /// The helper's raw `/status` (peers, refused-connection `events`); None when it can't say.
    fn raw_status(&self) -> Option<Value> {
        None
    }
    /// One datagram to a tailnet peer, and its answer (Solinear Waker, waker/).
    fn udp(&self, _ip: &str, _port: u16, _data: &str) -> Result<String, String> {
        Err("no network helper".into())
    }
}

/// Plain HTTP to a host's agent on its tailnet IP (the Stub's path, and tests) No redirects: a shared PC could send the request on
/// to another one.
pub fn direct_agent(method: &str, ip: &str, path: &str, body: Option<Value>, timeout: Duration) -> Result<(u16, Value), String> {
    let a: ureq::Agent = ureq::Agent::config_builder().max_redirects(0).http_status_as_error(false).timeout_global(Some(timeout)).build().into();
    let url = format!("http://{ip}:{AGENT_PORT}{path}");
    let mut r = match body {
        Some(b) if method == "POST" => a.post(url).send_json(b),
        _ => a.get(url).call(),
    }.map_err(|e| e.to_string())?;
    Ok((r.status().as_u16(), r.body_mut().read_json().unwrap_or(Value::Null)))
}

/// `GET url` for a wallpaper: the JPEG and its `X-Wallpaper-Id`, None unless it is a 200 with both (at most 1 MB).
fn get_wallpaper(url: &str, auth: Option<&str>, timeout: Duration) -> Result<Option<(Vec<u8>, String)>, String> {
    let a: ureq::Agent = ureq::Agent::config_builder().max_redirects(0).http_status_as_error(false).timeout_global(Some(timeout)).build().into();
    let mut req = a.get(url);
    if let Some(auth) = auth {
        req = req.header("Authorization", auth);
    }
    let mut r = req.call().map_err(|e| e.to_string())?;
    let id = r.headers().get("X-Wallpaper-Id").and_then(|v| v.to_str().ok()).filter(|id| !id.is_empty() && id.len() <= 64 && id.bytes().all(|b| b.is_ascii_alphanumeric())).map(String::from);
    let (Some(id), 200) = (id, r.status().as_u16()) else { return Ok(None) };
    let jpeg = r.body_mut().with_config().limit(1 << 20).read_to_vec().map_err(|e| e.to_string())?;
    Ok(jpeg.starts_with(&[0xFF, 0xD8]).then_some((jpeg, id)))
}

/// Stand-in when the helper can't start: nothing works, nobody is the owner.
pub struct Stub(pub String);

impl Whois for Stub {
    fn whois(&self, _ip: &str) -> Option<String> {
        None
    }
}

impl Net for Stub {
    fn status(&self) -> Result<Status, String> {
        Err(self.0.clone())
    }
    fn peers(&self) -> Result<Vec<Peer>, String> {
        Err(self.0.clone())
    }
    fn ping(&self, _ip: &str) -> Result<(bool, Option<f64>), String> {
        Err(self.0.clone())
    }
    fn login_url(&self) -> Result<String, String> {
        Err(self.0.clone())
    }
    fn logout(&self) -> Result<(), String> {
        Err(self.0.clone())
    }
    fn agent(&self, method: &str, ip: &str, path: &str, body: Option<Value>, timeout: Duration) -> Result<(u16, Value), String> {
        direct_agent(method, ip, path, body, timeout)
    }
    fn wallpaper(&self, ip: &str, timeout: Duration) -> Result<Option<(Vec<u8>, String)>, String> {
        get_wallpaper(&format!("http://{ip}:{AGENT_PORT}/wallpaper"), None, timeout)
    }
    fn agent_bind(&self, my_ip: &str) -> String {
        format!("{my_ip}:{AGENT_PORT}")
    }
    fn host(&self, _: bool, _: &str, _: &str, _: &str) -> Result<(), String> {
        Ok(())
    }
    fn connect(&self, ip: &str) -> Result<String, String> {
        Ok(ip.into())
    }
}

/// Where the control API is, and what to say again when the service restarts or takes over.
#[derive(Default)]
struct Link {
    target: Mutex<(String, String)>, // (127.0.0.1:port, token)
    replay: Mutex<BTreeMap<&'static str, Value>>,
    /// attach.json when it is the service
    service: Mutex<Option<PathBuf>>,
    /// our own child, when it isn't
    proc: Mutex<Option<(Child, ChildStdin)>>,
    /// set (under `proc`) when our child is let go for good: the app quits or the service took over
    stopped: AtomicBool,
}

/// The running `solinear-net` and its local control API: our child, or the SolinearNet service we attached to.
pub struct Helper {
    link: Arc<Link>,
}

fn read_attach(file: &Path) -> Option<(String, String)> {
    let v: Value = serde_json::from_str(&std::fs::read_to_string(file).ok()?).ok()?;
    let addr = v["control"].as_str().filter(|a| a.starts_with("127.0.0.1:"))?;
    Some((addr.into(), v["token"].as_str().filter(|t| !t.is_empty())?.into()))
}

fn client(timeout: Option<Duration>) -> ureq::Agent {
    ureq::Agent::config_builder().http_status_as_error(false).timeout_connect(Some(Duration::from_secs(2))).timeout_global(timeout).build().into()
}

/// Say again what the helper forgot in a restart: hosting, guests, standby, the client's forwarding. Empty at first.
fn replay(link: &Link, addr: &str, token: &str) {
    let again = link.replay.lock().unwrap().clone();
    for (path, body) in again {
        let _ = client(Some(Duration::from_secs(20))).post(format!("http://{addr}{path}")).header("Authorization", format!("Bearer {token}")).send_json(body);
    }
}

/// Holds `GET /attach` open for as long as we live: that is how the service knows to send requests to us.
fn lease(link: Arc<Link>, file: PathBuf) {
    std::thread::spawn(move || loop {
        let (addr, token) = read_attach(&file).unwrap_or_else(|| link.target.lock().unwrap().clone());
        let auth = format!("Bearer {token}");
        if let Ok(mut r) = client(None).get(format!("http://{addr}/attach")).header("Authorization", &auth).call() {
            if r.status() == 200 {
                *link.target.lock().unwrap() = (addr.clone(), token.clone());
                replay(&link, &addr, &token);
                let _ = std::io::copy(&mut r.body_mut().as_reader(), &mut std::io::sink()); // until the service goes
            }
        }
        std::thread::sleep(Duration::from_secs(2));
    });
}

#[derive(Debug, PartialEq)]
enum Next {
    Attach,
    Own,
    Wait,
}

/// Registered means the service should carry this PC's identity, so it gets a moment to come up. A Windows user who
/// may not read attach.json (not the one who turned it on) has an identity of their own.
fn next(state: &str, denied: bool) -> Next {
    match state {
        "" => Next::Own,
        _ if denied => Next::Own,
        "4" => Next::Attach,
        _ => Next::Wait,
    }
}

fn kill_child(link: &Link) {
    let mut proc = link.proc.lock().unwrap();
    link.stopped.store(true, Ordering::SeqCst);
    if let Some((mut child, mut stdin)) = proc.take() {
        drop(proc);
        let _ = stdin.flush();
        drop(stdin);
        let _ = child.kill();
        let _ = child.wait(); // its UDP port and state dir must be free before an elevated copy starts its own
    }
}

/// Switch to a service's helper, if its attach.json is readable and it answers. Our own child goes: two nodes on one
/// identity fight over every connection.
fn take_over(link: &Arc<Link>, file: &Path) -> bool {
    let Some((addr, token)) = read_attach(file) else { return false };
    let r = client(Some(Duration::from_secs(2))).get(format!("http://{addr}/status")).header("Authorization", format!("Bearer {token}")).call();
    if !r.is_ok_and(|r| r.status() == 200) {
        return false;
    }
    kill_child(link);
    *link.target.lock().unwrap() = (addr, token);
    *link.service.lock().unwrap() = Some(file.into());
    lease(link.clone(), file.into());
    true
}

/// Attach to the service if it comes up within a moment. This runs before there is a window, so no long waits: the
/// second value says to keep looking while our own helper stands in.
fn service_helper() -> (Option<Helper>, bool) {
    let file = crate::always::attach_file();
    let end = Instant::now() + Duration::from_secs(3);
    loop {
        let state = crate::always::state();
        let denied = std::fs::File::open(&file).is_err_and(|e| e.kind() == std::io::ErrorKind::PermissionDenied);
        match next(&state, denied) {
            Next::Own => return (None, false),
            Next::Attach => {
                if let Some(h) = Helper::attach(file.clone()) {
                    return (Some(h), false);
                }
            }
            Next::Wait if state == "1" => {
                crate::apollo::sc(&["start", crate::always::SERVICE]); // works when we are admin
            }
            Next::Wait => {}
        }
        if Instant::now() > end {
            return (None, true);
        }
        std::thread::sleep(Duration::from_millis(300));
    }
}

/// shortcut: a stream this PC is playing through our own helper drops when the service takes over (rare: it was
/// down when Solinear started and came back mid-stream).
fn watch_for_service(link: Arc<Link>) {
    std::thread::spawn(move || {
        while link.proc.lock().unwrap().is_some() { // None: the app is closing
            std::thread::sleep(Duration::from_secs(2));
            if crate::always::state() == "4" && take_over(&link, &crate::always::attach_file()) {
                break;
            }
        }
    });
}

fn helper_exe() -> Option<PathBuf> {
    let name = if store::MAC { "solinear-net" } else { "solinear-net.exe" };
    let exe = std::env::current_exe().ok()?;
    // installed: next to the app; dev: app/helper/ above target/debug
    exe.ancestors().skip(1).flat_map(|d| [d.join(name), d.join("helper").join(name)]).find(|p| p.exists())
}

/// net.log -> net.old.log (one previous run kept), then a fresh net.log.
fn rotate_log(dir: &Path) -> std::io::Result<std::fs::File> {
    let _ = std::fs::rename(dir.join("net.log"), dir.join("net.old.log")); // replaces the older one
    std::fs::File::create(dir.join("net.log"))
}

/// (child, its stdin, control address, token)
type Spawned = (Child, ChildStdin, String, String);

/// Our own `solinear-net` on a fresh port and token. The previous log is kept as net.old.log.
fn spawn_own(login_server: Option<&str>) -> Result<Spawned, String> {
    let exe = helper_exe().ok_or("The network helper (solinear-net) is missing. Reinstall Solinear.")?;
    let dir = store::data_dir();
    std::fs::create_dir_all(dir.join("net")).map_err(|e| e.to_string())?;
    // shortcut: the port is free when picked but could be taken before the helper binds it (then status() errors)
    let port = std::net::TcpListener::bind("127.0.0.1:0").and_then(|l| l.local_addr()).map_err(|e| e.to_string())?.port();
    let token = uuid::Uuid::new_v4().simple().to_string();
    // shortcut: the child writes straight to this handle, so the log only rotates here (start, restart); it grows meanwhile
    let log = rotate_log(&dir).map_err(|e| e.to_string())?; // tsnet is chatty; never an undrained pipe
    let host = crate::moonlight::hostname();
    let mut c = Command::new(exe);
    c.args(["--state", &dir.join("net").to_string_lossy(), "--hostname", &host,
            "--control", &format!("127.0.0.1:{port}"), "--port", "0"]); // 0: never clash with another tailscaled
    c.env("SOLINEAR_NET_TOKEN", &token); // not an argument: other programs can read those
    if let Some(url) = login_server.filter(|u| u.starts_with("https://")) {
        c.args(["--login-server", url]);
    }
    let mut child = store::quiet(&mut c).stdin(Stdio::piped()).stdout(Stdio::null()).stderr(log).spawn().map_err(|e| e.to_string())?;
    let stdin = child.stdin.take().expect("piped"); // the helper exits when this closes, i.e. when we die
    Ok((child, stdin, format!("127.0.0.1:{port}"), token))
}

/// Start our child again when it dies, with a fresh port and token, and tell it what it forgot. `tick` is the poll
/// interval and the first back-off (doubling to 30 ticks; reset once a child lived that long). Ends when the child
/// is let go (`stopped`). No lock is held across a spawn or HTTP call.
fn supervise(link: Arc<Link>, spawn: impl Fn() -> Result<Spawned, String> + Send + 'static, tick: Duration) {
    std::thread::spawn(move || {
        let (mut backoff, mut born) = (tick, Instant::now());
        loop {
            std::thread::sleep(tick);
            let dead = match link.proc.lock().unwrap().as_mut() {
                Some((c, _)) if !link.stopped.load(Ordering::SeqCst) => c.try_wait().map_or(false, |s| s.is_some()),
                _ => return,
            };
            if !dead {
                continue;
            }
            if born.elapsed() >= tick * 30 {
                backoff = tick;
            }
            std::thread::sleep(backoff);
            backoff = (backoff * 2).min(tick * 30);
            if link.stopped.load(Ordering::SeqCst) {
                return;
            }
            let Ok((child, stdin, addr, token)) = spawn() else { continue }; // still dead: tried again after a longer pause
            {
                let mut proc = link.proc.lock().unwrap();
                if link.stopped.load(Ordering::SeqCst) {
                    drop(proc);
                    let (mut child, stdin) = (child, stdin);
                    drop(stdin);
                    let _ = child.kill();
                    let _ = child.wait();
                    return;
                }
                *proc = Some((child, stdin)); // the dead one drops
                *link.target.lock().unwrap() = (addr.clone(), token.clone());
            }
            born = Instant::now();
            // hosting needs the tailnet up, and it is told only once: wait for that, up to a minute
            let end = Instant::now() + tick * 30;
            while Instant::now() < end {
                let r = client(Some(Duration::from_secs(2))).get(format!("http://{addr}/status")).header("Authorization", format!("Bearer {token}")).call();
                let v: Value = r.ok().and_then(|mut r| r.body_mut().read_json().ok()).unwrap_or(Value::Null);
                if !v.is_null() && !matches!(v["state"].as_str(), Some("NoState" | "Starting")) {
                    break;
                }
                std::thread::sleep(Duration::from_millis(200));
            }
            replay(&link, &addr, &token);
        }
    });
}

impl Helper {
    /// `ping` plus the relay (code, name) when the path is relayed; old helpers send none.
    #[allow(dead_code)] // for the UI to come
    pub fn ping_relay(&self, ip: &str) -> Result<(Option<String>, Option<String>), String> {
        let v = self.ok("GET", &format!("/ping?ip={ip}"), None)?;
        Ok((v["relay"].as_str().map(Into::into), v["relay_name"].as_str().map(Into::into)))
    }
    fn attach(file: PathBuf) -> Option<Helper> {
        let link = Arc::new(Link::default());
        take_over(&link, &file).then_some(Helper { link })
    }

    /// The service's helper when it answers, else our own child: never none because of the service.
    pub fn start(login_server: Option<&str>) -> Result<Helper, String> {
        let (service, watch) = service_helper();
        if let Some(h) = service {
            return Ok(h);
        }
        let (child, stdin, addr, token) = spawn_own(login_server)?;
        let link = Arc::new(Link { target: Mutex::new((addr, token)), proc: Mutex::new(Some((child, stdin))), ..Default::default() });
        let ls = login_server.map(String::from);
        supervise(link.clone(), move || spawn_own(ls.as_deref()), Duration::from_secs(2));
        if watch {
            watch_for_service(link.clone());
        }
        Ok(Helper { link })
    }

    fn call(&self, method: &str, path: &str, body: Option<Value>, timeout: Duration) -> Result<(u16, Value), String> {
        let a: ureq::Agent = ureq::Agent::config_builder().http_status_as_error(false).timeout_global(Some(timeout)).build().into();
        let end = Instant::now() + Duration::from_secs(5); // just started: the control API takes a moment to listen
        loop {
            let (addr, token) = self.link.target.lock().unwrap().clone();
            let (url, auth) = (format!("http://{addr}{path}"), format!("Bearer {token}"));
            let r = if method == "POST" {
                a.post(&url).header("Authorization", &auth).send_json(body.clone().unwrap_or(json!({})))
            } else {
                a.get(&url).header("Authorization", &auth).call()
            };
            match r {
                Ok(mut r) => return Ok((r.status().as_u16(), r.body_mut().read_json().unwrap_or(Value::Null))),
                Err(ureq::Error::ConnectionFailed | ureq::Error::Io(_)) if Instant::now() < end => {
                    // a restarted service has a new port and token
                    if let Some(t) = self.link.service.lock().unwrap().as_deref().and_then(read_attach) {
                        *self.link.target.lock().unwrap() = t;
                    }
                    std::thread::sleep(Duration::from_millis(200))
                }
                Err(e) => return Err(format!("Network helper not answering: {e}")),
            }
        }
    }

    fn ok(&self, method: &str, path: &str, body: Option<Value>) -> Result<Value, String> {
        match self.call(method, path, body, Duration::from_secs(20))? {
            (200, v) => Ok(v),
            (_, v) => Err(v["error"].as_str().unwrap_or("network helper error").into()),
        }
    }
}

impl Whois for Helper {
    fn whois(&self, ip: &str) -> Option<String> {
        self.ok("GET", &format!("/whois?ip={ip}"), None).ok()?["login"].as_str().map(String::from)
    }
}

impl Net for Helper {
    fn status(&self) -> Result<Status, String> {
        let end = Instant::now() + Duration::from_secs(8); // with a saved login it goes Starting -> Running by itself
        let v = loop {
            let v = self.ok("GET", "/status", None)?;
            if !matches!(v["state"].as_str(), Some("NoState" | "Starting")) || Instant::now() > end {
                break v;
            }
            std::thread::sleep(Duration::from_millis(300));
        };
        let me = &v["self"];
        let s = |k: &str| me[k].as_str().map(String::from);
        Ok(Status { signed_in: v["state"] == "Running" && me.is_object(), login: s("login"), name: s("name"), ip: s("ip") })
    }
    fn raw_status(&self) -> Option<Value> {
        self.ok("GET", "/status", None).ok()
    }
    fn peers(&self) -> Result<Vec<Peer>, String> {
        let v = self.ok("GET", "/status", None)?;
        Ok(v["peers"].as_array().into_iter().flatten().filter_map(|p| Some(Peer {
            name: p["name"].as_str()?.into(), ip: p["ip"].as_str()?.into(), online: p["online"] == true,
            direct: p["direct"].as_bool(), relay: p["relay"].as_str().map(Into::into), relay_name: p["relay_name"].as_str().map(Into::into),
            shared: p["shared"] == true, owner: p["owner"].as_str().map(Into::into),
        })).collect())
    }
    fn ping(&self, ip: &str) -> Result<(bool, Option<f64>), String> {
        let v = self.ok("GET", &format!("/ping?ip={ip}"), None)?;
        Ok((v["direct"] == true, v["ms"].as_f64()))
    }
    fn login_url(&self) -> Result<String, String> {
        let v = self.ok("POST", "/login", Some(json!({})))?;
        v["auth_url"].as_str().map(String::from).ok_or(SIGNED_IN.into()) // the helper sends no link only when it runs
    }
    fn logout(&self) -> Result<(), String> {
        self.link.replay.lock().unwrap().clear();
        self.ok("POST", "/logout", Some(json!({}))).map(|_| ())
    }
    fn agent(&self, method: &str, ip: &str, path: &str, body: Option<Value>, timeout: Duration) -> Result<(u16, Value), String> {
        let (code, v) = self.call(method, &format!("/peer/{ip}/agent{path}"), body, timeout)?;
        if code == 502 {
            return Err(v["error"].as_str().unwrap_or("host unreachable").into());
        }
        Ok((code, v))
    }
    fn wallpaper(&self, ip: &str, timeout: Duration) -> Result<Option<(Vec<u8>, String)>, String> {
        let (addr, token) = self.link.target.lock().unwrap().clone();
        get_wallpaper(&format!("http://{addr}/peer/{ip}/agent/wallpaper"), Some(&format!("Bearer {token}")), timeout)
    }
    fn agent_bind(&self, _my_ip: &str) -> String {
        format!("127.0.0.1:{AGENT_PORT}") // only the helper's tailnet proxy reaches it
    }
    fn host(&self, enabled: bool, owner: &str, agent: &str, secret: &str) -> Result<(), String> {
        let body = json!({"enabled": enabled, "owner": owner, "agent": agent, "secret": secret});
        if !enabled {
            self.link.replay.lock().unwrap().remove("/standby");
        }
        self.link.replay.lock().unwrap().insert("/host", body.clone());
        self.ok("POST", "/host", Some(body)).map(|_| ())
    }
    fn connect(&self, ip: &str) -> Result<String, String> {
        // shortcut: every host is "::1" to Moonlight, which tells hosts apart by their server id; fine for a few hosts
        let body = json!({"ip": ip});
        // replayed after a helper restart; harmless when the stream has ended (it only re-opens the forwarding)
        self.link.replay.lock().unwrap().insert("/connect", body.clone());
        self.ok("POST", "/connect", Some(body)).map(|_| "::1".into())
    }
    fn disconnect(&self) {
        self.link.replay.lock().unwrap().remove("/connect");
        let _ = self.ok("POST", "/disconnect", Some(json!({})));
    }
    fn guests(&self, list: &Value) -> Result<(), String> {
        let body = json!({"guests": list});
        self.link.replay.lock().unwrap().insert("/guests", body.clone());
        self.ok("POST", "/guests", Some(body)).map(|_| ())
    }
    fn udp(&self, ip: &str, port: u16, data: &str) -> Result<String, String> {
        // the helper retries for up to ~18 s (a relayed path to a microcontroller is slow)
        match self.call("POST", "/udp", Some(json!({"ip": ip, "port": port, "data": data})), Duration::from_secs(30))? {
            (200, v) => v["reply"].as_str().map(String::from).ok_or("no answer".into()),
            (_, v) => Err(v["error"].as_str().unwrap_or("no answer").into()),
        }
    }
    fn persistent(&self) -> bool {
        self.link.service.lock().unwrap().is_some()
    }
    fn standby(&self, info: &Value) {
        let body = json!({"info": info});
        self.link.replay.lock().unwrap().insert("/standby", body.clone());
        let _ = self.ok("POST", "/standby", Some(body));
    }
    fn stop(&self) {
        kill_child(&self.link);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    fn attach_json(control: &str) -> PathBuf {
        let f = std::env::temp_dir().join(format!("solinear-attach-{}.json", uuid::Uuid::new_v4()));
        std::fs::write(&f, json!({"control": control, "token": "t"}).to_string()).unwrap();
        f
    }

    #[test]
    fn waits_only_for_a_service_of_ours() {
        assert_eq!(next("", false), Next::Own);
        assert_eq!(next("4", false), Next::Attach);
        for stopped_or_changing in ["1", "2", "3"] {
            assert_eq!(next(stopped_or_changing, false), Next::Wait);
        }
        assert_eq!(next("4", true), Next::Own); // another Windows user
    }

    #[test]
    fn no_service_means_no_attach() {
        assert!(Helper::attach(PathBuf::from("no/such/attach.json")).is_none());
        assert!(Helper::attach(attach_json("127.0.0.1:1")).is_none()); // stale file: nothing listens
        assert!(read_attach(&attach_json("10.0.0.1:80")).is_none()); // only ever loopback
    }

    /// A stand-in service: attach.json for it, and the paths it was asked for.
    fn fake_service() -> (PathBuf, mpsc::Receiver<String>) {
        let server = Arc::new(tiny_http::Server::http("127.0.0.1:0").unwrap());
        let port = server.server_addr().to_ip().unwrap().port();
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for r in server.incoming_requests() {
                assert!(r.headers().iter().any(|h| h.value.as_str() == "Bearer t"));
                tx.send(r.url().to_string()).unwrap();
                let _ = r.respond(tiny_http::Response::from_string("{}"));
            }
        });
        (attach_json(&format!("127.0.0.1:{port}")), rx)
    }

    fn assert_asked(rx: &mpsc::Receiver<String>, wanted: &[&str]) {
        let seen: Vec<String> = std::iter::from_fn(|| rx.recv_timeout(Duration::from_millis(1500)).ok()).take(8).collect();
        for want in wanted {
            assert!(seen.iter().any(|u| u == want), "{want} missing in {seen:?}");
        }
    }

    #[test]
    fn a_service_that_comes_up_late_takes_over_and_learns_hosting() {
        let (file, rx) = fake_service();
        let h = Helper { link: Arc::default() }; // stands for our own helper, already told to host
        h.link.replay.lock().unwrap().insert("/host", json!({"enabled": true}));
        assert!(!h.persistent());
        assert!(take_over(&h.link, &file));
        assert!(h.persistent());
        assert_asked(&rx, &["/status", "/attach", "/host"]);
    }

    #[test]
    fn a_dead_child_is_started_again_and_told_what_it_forgot() {
        let (file, rx) = fake_service();
        let (addr, _) = read_attach(&file).unwrap();
        let spawns = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let n = spawns.clone();
        let spawn = move || -> Result<Spawned, String> {
            n.fetch_add(1, Ordering::SeqCst);
            let mut ch = c_spawn()?;
            let si = ch.stdin.take().unwrap();
            Ok((ch, si, addr.clone(), "t".into()))
        };
        let mut first = c_spawn().unwrap();
        let si = first.stdin.take().unwrap();
        let h = Helper { link: Arc::new(Link { proc: Mutex::new(Some((first, si))), ..Default::default() }) };
        h.link.replay.lock().unwrap().insert("/host", json!({"enabled": true}));
        h.link.replay.lock().unwrap().insert("/connect", json!({"ip": "100.1.1.1"}));
        supervise(h.link.clone(), spawn, Duration::from_millis(20));
        assert_asked(&rx, &["/status", "/host", "/connect"]);
        assert_eq!(h.link.target.lock().unwrap().1, "t"); // fresh target
        h.disconnect(); // (no server behind the old target; only the replay entry matters)
        assert!(!h.link.replay.lock().unwrap().contains_key("/connect"));
        h.stop();
        std::thread::sleep(Duration::from_millis(900)); // the longest back-off, so the thread has seen `stopped`
        let after = spawns.load(Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(spawns.load(Ordering::SeqCst), after);
        assert!(h.link.proc.lock().unwrap().is_none());
    }

    /// A child that exits at once, with a piped stdin.
    fn c_spawn() -> Result<Child, String> {
        let mut c = Command::new(if cfg!(windows) { "cmd" } else { "true" });
        if cfg!(windows) {
            c.args(["/C", "exit"]);
        }
        c.stdin(Stdio::piped()).spawn().map_err(|e| e.to_string())
    }

    #[test]
    fn the_log_rotation_keeps_one_previous() {
        let d = std::env::temp_dir().join(format!("solinear-log-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&d).unwrap();
        std::fs::write(d.join("net.log"), "a").unwrap();
        std::fs::write(d.join("net.old.log"), "older").unwrap();
        rotate_log(&d).unwrap();
        assert_eq!(std::fs::read_to_string(d.join("net.old.log")).unwrap(), "a");
        assert_eq!(std::fs::read_to_string(d.join("net.log")).unwrap(), "");
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn attaches_to_a_service_holds_the_lease_and_sends_it_hosting() {
        let (file, rx) = fake_service();
        let h = Helper::attach(file).expect("attached");
        assert!(h.persistent());
        h.host(true, "me@x.com", "127.0.0.1:57980", "s").unwrap();
        h.stop(); // not our process: nothing to kill
        assert_asked(&rx, &["/status", "/attach", "/host"]);
    }
}
