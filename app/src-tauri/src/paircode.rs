//! Pairing code: a friend the owner shared this PC with (Tailscale's device sharing) types this PC's 9-digit code and
//! the owner's password in their own Solinear and becomes a guest with the owner's defaults, so the owner never
//! types their login. Everything is checked here, on the host. The password is never stored: only a salt and an
//! iterated hash. The code only finds the PC; the password is the secret. Or no password at all ("Ask me each
//! time", the default): the owner gets the same Allow / Deny prompt as for any guest (guests.rs `Gate`).
use crate::guests::Perms;
use rand::Rng;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

pub const MIN_PASSWORD: usize = 6;
/// Longer ones are refused unhashed, so a huge body can't be used to keep the host busy.
const MAX_PASSWORD: usize = 128;
const ROUNDS: u64 = 100_000;
pub const MAX_FAILS: u32 = 5;
pub const LOCK_SECS: u64 = 15 * 60;
/// Wrong codes are not password failures, but past this many in LOCK_SECS every code is "no match" for the rest of
/// it: guessing the code first must stay slow.
const MAX_MISSES: u32 = 20;
pub const CODE_LEN: usize = 9;
const LINK_HOST: &str = "https://login.tailscale.com/";
const MAX_LINK: usize = 300;

/// Config `pair_code`.
#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    pub on: bool,
    /// "Ask me each time": no password, the owner answers a prompt. Otherwise the password decides.
    pub ask: bool,
    /// 9 digits, "" until first shown
    pub code: String,
    /// the owner's reusable Tailscale share link for the invite message, "" = none
    pub link: String,
    salt: String,
    /// hex; "" = no password set
    hash: String,
    rounds: u64,
    /// what someone who joins with the code gets
    pub perms: Perms,
    /// seconds; None = no limit
    pub expires_in: Option<u64>,
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn hash(salt: &str, password: &str, rounds: u64) -> String {
    let mut h = Sha256::digest([salt.as_bytes(), password.as_bytes()].concat());
    for _ in 1..rounds {
        h = Sha256::new().chain_update(h).chain_update(salt).chain_update(password).finalize();
    }
    hex(&h)
}

/// Constant time for equal lengths (a hash, a code).
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0, |d, (x, y)| d | (x ^ y)) == 0
}

pub fn new_code() -> String {
    format!("{:09}", rand::thread_rng().gen_range(0..1_000_000_000))
}

/// `s` if it is a Tailscale share link: https on login.tailscale.com exactly, any path. Checked again wherever a
/// link is saved, read or opened: nothing else from a pasted message may reach the browser.
pub fn invite_link(s: &str) -> Option<&str> {
    let path = s.strip_prefix(LINK_HOST)?;
    (s.len() <= MAX_LINK && !path.is_empty() && path.chars().all(link_char)).then_some(s)
}

fn link_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || "/-_.~?=&%+".contains(c)
}

/// The code and the share link in a pasted invite message (or a bare code, or a bare link): `(code, link)`.
pub fn parse_invite(text: &str) -> (Option<String>, Option<String>) {
    let link = text.match_indices(LINK_HOST).find_map(|(i, _)| {
        let end = text[i + LINK_HOST.len()..].find(|c| !link_char(c)).map_or(text.len(), |n| i + LINK_HOST.len() + n);
        invite_link(text[i..end].trim_end_matches(['.', '?', '&', '=', '-', '+'])).map(String::from)
    });
    // the code: 9 digits on one line, spaces allowed, outside any link (a link's id, "1." and "2." are not it)
    let code = text.lines().find_map(|line| {
        let no_urls: String = line.split_inclusive(|c: char| !c.is_ascii_graphic()).map(|w| if w.contains("://") { "x" } else { w }).collect();
        no_urls.split(|c: char| !c.is_ascii_digit() && c != ' ').map(|run| run.replace(' ', "")).find(|d| d.len() == CODE_LEN)
    });
    (code, link)
}

impl Settings {
    pub fn from_json(v: &Value) -> Settings {
        let s = |k: &str| v[k].as_str().unwrap_or("").to_string();
        let b = |k: &str, d: bool| v["perms"][k].as_bool().unwrap_or(d);
        Settings {
            on: v["on"].as_bool().unwrap_or(false),
            ask: v["mode"] != "password", // never chosen: asking, safer than a weak password
            code: Some(s("code")).filter(|c| c.len() == CODE_LEN && c.bytes().all(|b| b.is_ascii_digit())).unwrap_or_default(), // an older 6-digit code: a new one is made
            link: invite_link(&s("link")).unwrap_or("").to_string(),
            salt: s("salt"),
            hash: s("hash"),
            rounds: v["rounds"].as_u64().unwrap_or(ROUNDS),
            perms: Perms { input: b("input", true), clipboard: b("clipboard", false), files: b("files", false) },
            expires_in: match v.get("expires_in") {
                None => Some(86400), // never chosen: 1 day
                Some(e) => e.as_u64().filter(|s| *s > 0),
            },
        }
    }

    pub fn to_json(&self) -> Value {
        json!({"on": self.on, "mode": if self.ask { "ask" } else { "password" }, "code": self.code, "link": self.link, "salt": self.salt, "hash": self.hash, "rounds": self.rounds, "expires_in": self.expires_in,
               "perms": {"input": self.perms.input, "clipboard": self.perms.clipboard, "files": self.perms.files}})
    }

    pub fn has_password(&self) -> bool {
        !self.hash.is_empty()
    }

    /// Codes are taken: switched on, and there is a way to decide (a prompt, or a saved password).
    pub fn armed(&self) -> bool {
        self.on && self.code.len() == CODE_LEN && (self.ask || self.has_password())
    }

    pub fn set_password(&mut self, password: &str) -> Result<(), String> {
        self.set_password_rounds(password, ROUNDS)
    }

    fn set_password_rounds(&mut self, password: &str, rounds: u64) -> Result<(), String> {
        let n = password.chars().count();
        if n < MIN_PASSWORD || password.len() > MAX_PASSWORD {
            return Err(format!("Use {MIN_PASSWORD} characters or more."));
        }
        self.salt = hex(&rand::thread_rng().gen::<[u8; 16]>());
        self.rounds = rounds;
        self.hash = hash(&self.salt, password, rounds);
        Ok(())
    }
}

/// Wrong tries against the current code; in memory, a new code starts it over.
// shortcut: forgotten when the app restarts (only someone at this PC can do that); keep it in the config if that matters
#[derive(Default)]
pub struct Tries {
    fails: u32,
    locked_until: u64,
    misses: u32,
    misses_until: u64,
}

#[derive(Debug, PartialEq)]
pub enum Outcome {
    /// Switch off, no password, wrong code: one answer, so a caller learns nothing about this PC.
    NoMatch,
    /// The code is this PC's (asked without a password, so the password goes to no other PC). `ask`: no password
    /// is needed, the owner answers a prompt.
    Match { ask: bool },
    /// The owner is to be asked now (the caller of `attempt` does that, then `failed` if the answer is no).
    Ask,
    Joined,
    /// The owner said no, or didn't answer.
    Denied,
    Wrong { left: u32 },
    /// `fresh`: this try caused the lock.
    Locked { minutes: u64, fresh: bool },
}

/// One try at `now` (unix seconds). Hold the lock on `t` across the call: tries are counted one at a time.
pub fn attempt(s: &Settings, t: &mut Tries, code: &str, password: Option<&str>, now: u64) -> Outcome {
    if t.misses_until <= now {
        t.misses = 0;
    }
    let armed = s.armed();
    if !armed || t.misses >= MAX_MISSES || !same(code, &s.code) {
        if armed && t.misses < MAX_MISSES {
            if t.misses == 0 {
                t.misses_until = now + LOCK_SECS;
            }
            t.misses += 1;
        }
        return Outcome::NoMatch;
    }
    if t.locked_until > now {
        return Outcome::Locked { minutes: (t.locked_until - now).div_ceil(60), fresh: false }; // the password is not looked at
    }
    if t.locked_until != 0 {
        *t = Tries { misses: t.misses, misses_until: t.misses_until, ..Default::default() }; // the lock ran out
    }
    let Some(password) = password else {
        return Outcome::Match { ask: s.ask };
    };
    if s.ask {
        return Outcome::Ask;
    }
    if password.len() <= MAX_PASSWORD && same(&hash(&s.salt, password, s.rounds), &s.hash) {
        t.fails = 0;
        return Outcome::Joined;
    }
    failed(t, now)
}

/// A wrong password, or the owner's Deny / no answer: both count, so nobody can keep the prompts coming.
pub fn failed(t: &mut Tries, now: u64) -> Outcome {
    t.fails += 1;
    if t.fails >= MAX_FAILS {
        t.locked_until = now + LOCK_SECS;
        return Outcome::Locked { minutes: LOCK_SECS / 60, fresh: true };
    }
    Outcome::Wrong { left: MAX_FAILS - t.fails }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// On, code 482913076, password "hunter22" (few rounds: the tests run unoptimised).
    fn armed() -> Settings {
        let mut s = Settings::from_json(&json!({"on": true, "code": "482913076", "mode": "password"}));
        s.set_password_rounds("hunter22", 50).unwrap();
        s
    }

    #[test]
    fn only_salt_and_hash_are_kept_and_verify() {
        let mut s = armed();
        let text = s.to_json().to_string();
        assert!(!text.contains("hunter22"));
        assert_eq!((s.salt.len(), s.hash.len()), (32, 64));
        assert_eq!(Settings::from_json(&s.to_json()), s);
        let mut t = Tries::default();
        assert_eq!(attempt(&s, &mut t, "482913076", Some("hunter22"), 0), Outcome::Joined);
        assert_eq!(attempt(&s, &mut t, "482913076", Some("Hunter22"), 0), Outcome::Wrong { left: 4 });
        let old = s.hash.clone();
        s.set_password_rounds("hunter22", 50).unwrap(); // a new salt every time
        assert_ne!(s.hash, old);
        for bad in ["", "12345", &"x".repeat(200)] {
            assert!(s.set_password(bad).is_err(), "{bad}");
        }
        assert_eq!(hash("ab", "pw", 1), hex(&Sha256::digest(b"abpw")));
        assert_ne!(hash("ab", "pw", 2), hash("ab", "pw", 1));
    }

    #[test]
    fn defaults_and_codes() {
        let s = Settings::from_json(&Value::Null);
        assert!(!s.on && s.ask && !s.has_password() && s.code.is_empty());
        assert_eq!((s.perms.clone(), s.expires_in), (Perms { input: true, clipboard: false, files: false }, Some(86400)));
        assert_eq!(Settings::from_json(&json!({"expires_in": null})).expires_in, None); // "No limit" was chosen
        for _ in 0..50 {
            let c = new_code();
            assert!(c.len() == CODE_LEN && c.bytes().all(|b| b.is_ascii_digit()), "{c}");
        }
        // a code from before 9 digits (or a hand-edited one) is dropped, so the next look at the page makes a new one
        for old in ["482913", "48291307x", "4829130761"] {
            let s = Settings::from_json(&json!({"on": true, "code": old}));
            assert!(s.code.is_empty() && !s.armed(), "{old}");
        }
        assert!(same("abc", "abc") && !same("abc", "abd") && !same("abc", "ab"));
    }

    #[test]
    fn five_wrong_tries_lock_for_fifteen_minutes() {
        let (s, mut t) = (armed(), Tries::default());
        for left in [4, 3, 2, 1] {
            assert_eq!(attempt(&s, &mut t, "482913076", Some("nope-nope"), 100), Outcome::Wrong { left });
        }
        assert_eq!(attempt(&s, &mut t, "482913076", Some("nope-nope"), 100), Outcome::Locked { minutes: 15, fresh: true });
        // locked: the right password is not even looked at, with or without one
        assert_eq!(attempt(&s, &mut t, "482913076", Some("hunter22"), 160), Outcome::Locked { minutes: 14, fresh: false });
        assert_eq!(attempt(&s, &mut t, "482913076", None, 100 + LOCK_SECS - 1), Outcome::Locked { minutes: 1, fresh: false });
        assert_eq!(attempt(&s, &mut t, "000000000", Some("hunter22"), 160), Outcome::NoMatch); // a wrong code learns nothing of the lock
        // after it: five fresh tries
        assert_eq!(attempt(&s, &mut t, "482913076", Some("nope-nope"), 100 + LOCK_SECS), Outcome::Wrong { left: 4 });
        assert_eq!(attempt(&s, &mut t, "482913076", Some("hunter22"), 100 + LOCK_SECS), Outcome::Joined);
        assert_eq!(attempt(&s, &mut t, "482913076", Some("nope-nope"), 100 + LOCK_SECS), Outcome::Wrong { left: 4 }); // success cleared the count
    }

    #[test]
    fn a_new_code_starts_over() {
        let (mut s, mut t) = (armed(), Tries::default());
        for _ in 0..5 {
            attempt(&s, &mut t, "482913076", Some("nope-nope"), 100);
        }
        s.code = "111111111".into();
        t = Tries::default(); // what pair_code_new does
        assert_eq!(attempt(&s, &mut t, "482913076", Some("hunter22"), 100), Outcome::NoMatch); // the old code is dead
        assert_eq!(attempt(&s, &mut t, "111111111", None, 100), Outcome::Match { ask: false });
        assert_eq!(attempt(&s, &mut t, "111111111", Some("hunter22"), 100), Outcome::Joined);
    }

    #[test]
    fn off_no_password_and_wrong_code_all_look_the_same() {
        let mut t = Tries::default();
        let (mut off, bare) = (armed(), Settings::from_json(&json!({"on": true, "code": "482913076", "mode": "password"})));
        off.on = false;
        assert!(!bare.armed()); // password mode, none saved
        let mut asking = Settings::from_json(&json!({"code": "482913076"})); // ask mode, but switched off
        assert!(asking.ask && !asking.armed());
        assert_eq!(attempt(&asking, &mut t, "482913076", Some(""), 0), Outcome::NoMatch);
        asking.on = true;
        assert_eq!(attempt(&asking, &mut t, "482913077", Some(""), 0), Outcome::NoMatch);
        for (s, code) in [(&off, "482913076"), (&bare, "482913076"), (&armed(), "482913077"), (&armed(), ""), (&armed(), "482913"), (&Settings::from_json(&Value::Null), "")] {
            for pw in [None, Some("hunter22"), Some("")] {
                assert_eq!(attempt(s, &mut t, code, pw, 0), Outcome::NoMatch, "{code}");
            }
        }
        // none of them was a password failure
        assert_eq!(attempt(&armed(), &mut t, "482913076", Some("nope-nope"), 0), Outcome::Wrong { left: 4 });
    }

    #[test]
    fn many_wrong_codes_silence_it_for_a_while() {
        let (s, mut t) = (armed(), Tries::default());
        for _ in 0..MAX_MISSES {
            assert_eq!(attempt(&s, &mut t, "000000000", None, 50), Outcome::NoMatch);
        }
        assert_eq!(attempt(&s, &mut t, "482913076", None, 60), Outcome::NoMatch); // even the right one
        assert_eq!(attempt(&s, &mut t, "482913076", None, 50 + LOCK_SECS), Outcome::Match { ask: false });
    }

    #[test]
    fn ask_mode_needs_no_password_and_every_no_counts() {
        let s = Settings::from_json(&json!({"on": true, "code": "482913076"})); // the default mode
        let mut t = Tries::default();
        assert_eq!(attempt(&s, &mut t, "482913076", None, 100), Outcome::Match { ask: true });
        for left in [4, 3, 2, 1] {
            assert_eq!(attempt(&s, &mut t, "482913076", Some("anything"), 100), Outcome::Ask); // the password is ignored
            assert_eq!(failed(&mut t, 100), Outcome::Wrong { left }); // Deny, or no answer
        }
        assert_eq!(attempt(&s, &mut t, "482913076", Some(""), 100), Outcome::Ask);
        assert_eq!(failed(&mut t, 100), Outcome::Locked { minutes: 15, fresh: true });
        // locked: no more prompts for the owner
        assert_eq!(attempt(&s, &mut t, "482913076", Some(""), 101), Outcome::Locked { minutes: 15, fresh: false });
        assert_eq!(attempt(&s, &mut t, "482913076", None, 101), Outcome::Locked { minutes: 15, fresh: false });
        assert_eq!(attempt(&s, &mut t, "482913076", Some(""), 100 + LOCK_SECS), Outcome::Ask);
        assert_eq!(Settings::from_json(&s.to_json()), s);
    }

    #[test]
    fn only_tailscale_share_links() {
        let ok = "https://login.tailscale.com/admin/invite/aBc123XyZ";
        assert_eq!(invite_link(ok), Some(ok));
        assert!(invite_link("https://login.tailscale.com/uinv/k1?x=1").is_some());
        assert!(invite_link(&format!("{LINK_HOST}{}", "a".repeat(MAX_LINK - LINK_HOST.len()))).is_some());
        for bad in ["", "https://login.tailscale.com", "https://login.tailscale.com/", "http://login.tailscale.com/admin/invite/a", "https://login.tailscale.com.evil.com/a",
                    "https://login.tailscale.com@evil.com/a", "https://login.tailscale.com:8443/a", "https://evil.com/login.tailscale.com/a", "https://tailscale.com/a",
                    "HTTPS://LOGIN.TAILSCALE.COM/a", " https://login.tailscale.com/a", "https://login.tailscale.com/a b", "https://login.tailscale.com/a\\@evil.com",
                    "https://login.tailscale.com/a\"b", "javascript:alert(1)", &format!("{LINK_HOST}{}", "a".repeat(MAX_LINK))] {
            assert_eq!(invite_link(bad), None, "{bad}");
        }
        // saved and loaded only if it passes
        let s = Settings::from_json(&json!({"link": ok}));
        assert_eq!((s.link.as_str(), Settings::from_json(&s.to_json()).link.as_str()), (ok, ok));
        assert_eq!(Settings::from_json(&json!({"link": "https://evil.com/a"})).link, "");
    }

    #[test]
    fn an_invite_gives_its_code_and_link() {
        let (code, link) = (Some("482913076".to_string()), Some("https://login.tailscale.com/admin/invite/a1b2c3456789012".to_string()));
        let both = (code.clone(), link.clone());
        // the messages the app writes (i18n.js inviteMsg), with and without the password line
        assert_eq!(parse_invite("Stream my PC with Solinear:\n1. Open https://login.tailscale.com/admin/invite/a1b2c3456789012 and accept\n2. In Solinear: Devices \u{2192} Connect with a code \u{2192} 482 913 076\nI'll tell you the password."), both);
        assert_eq!(parse_invite("用 Solinear 串流我的電腦：\r\n1. 開啟 https://login.tailscale.com/admin/invite/a1b2c3456789012 並接受\r\n2. 在 Solinear：裝置 \u{2192} 用配對碼連線 \u{2192} 482 913 076"), both);
        // no spaces around the link, a full stop after it, the code glued to text
        assert_eq!(parse_invite("開啟https://login.tailscale.com/admin/invite/a1b2c3456789012並接受。配對碼：482913076。"), both);
        assert_eq!(parse_invite("code:482 913 076, link (https://login.tailscale.com/admin/invite/a1b2c3456789012)."), both);
        assert_eq!(parse_invite(" 482 913 076 "), (code.clone(), None));
        assert_eq!(parse_invite("https://login.tailscale.com/admin/invite/a1b2c3456789012"), (None, link.clone()));
        // other sites are never a link, and their digits never a code; the Tailscale link after one is still found
        assert_eq!(parse_invite("Open https://evil.com/123456789 or http://login.tailscale.com/x or https://login.tailscale.com.evil.com/y"), (None, None));
        assert_eq!(parse_invite("https://login.tailscale.com@evil.com/a 482 913 076"), (code.clone(), None));
        assert_eq!(parse_invite("https://login.tailscale.com.evil.com/y https://login.tailscale.com/admin/invite/a1b2c3456789012"), (None, link));
        // not 9 digits, or 9 digits across lines
        for none in ["", "482 913", "482 913 0767", "1. 482 913\n076", "call 0912 345 678 9 0"] {
            assert_eq!(parse_invite(none), (None, None), "{none}");
        }
    }
}
