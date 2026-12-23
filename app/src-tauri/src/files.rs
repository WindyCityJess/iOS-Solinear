//! Sending files and folders between the owner's devices, through each one's agent (`/file/put`). The receiver
//! writes into its "Received files" folder (Settings), never outside it and never over an existing file.
//! Chunks are small enough for the network helper (1 MB per request) and a slow relayed link.
//! The other way (`/file/list`, `/file/get`, and `fetch` on the asking side): the owner's other devices browse
//! this computer's folders and copy files from it, only while its "get files" switch is on.
use base64::Engine;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;

pub const CHUNK: usize = 512 << 10;
/// The upload path's request cap (agent and helper): a chunk, base64'd, plus its JSON.
pub const MAX_UPLOAD_BODY: usize = 1 << 20;
const PART: &str = ".solinear-part";

/// Where received files go unless the owner picked a folder: Downloads/Solinear.
pub fn default_inbox() -> PathBuf {
    let home = std::env::var(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).unwrap_or_default();
    PathBuf::from(home).join("Downloads").join("Solinear")
}

pub fn inbox(cfg: &crate::store::Cfg) -> PathBuf {
    cfg.get("inbox").and_then(Value::as_str).filter(|s| !s.is_empty()).map(PathBuf::from).unwrap_or_else(default_inbox)
}

/// A sender's relative path ("photos/2024/a.jpg") as a path that stays inside the folder: None for absolute
/// paths, "..", drive letters or names Windows can't hold.
pub fn safe_rel(rel: &str) -> Option<PathBuf> {
    let mut out = PathBuf::new();
    for part in rel.split(['/', '\\']) {
        if part.is_empty() || part == "." {
            continue;
        }
        let bad = part == ".." || part.ends_with(PART) || part.trim_end_matches([' ', '.']).is_empty()
            || part.chars().any(|c| c.is_control() || "<>:\"|?*".contains(c));
        if bad {
            return None;
        }
        out.push(part);
    }
    (out.components().count() > 0 && out.components().all(|c| matches!(c, Component::Normal(_)))).then_some(out)
}

/// `want`, or "name (2).ext", "name (3).ext"... if taken.
fn unique(want: &Path) -> PathBuf {
    if !want.exists() {
        return want.to_path_buf();
    }
    let stem = want.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let ext = want.extension().map(|e| format!(".{}", e.to_string_lossy())).unwrap_or_default();
    (2..).map(|n| want.with_file_name(format!("{stem} ({n}){ext}"))).find(|p| !p.exists()).expect("a free name")
}

/// The receiving side: files being written, by transfer id.
#[derive(Default)]
pub struct Receiver {
    open: Mutex<HashMap<String, PathBuf>>, // id -> its .part file
}

impl Receiver {
    /// One chunk. Body: {id, path (relative), offset, data (base64), last: bool}. Ok: {saved?: final path}.
    /// Written with the user's normal rights: where the folder leads is up to any program of theirs.
    pub fn put(&self, inbox: &Path, b: &Value) -> Result<Value, String> {
        crate::admin::with_user_rights(|| self.write(inbox, b))
    }

    fn write(&self, inbox: &Path, b: &Value) -> Result<Value, String> {
        let id = b["id"].as_str().filter(|s| (8..=64).contains(&s.len()) && s.chars().all(|c| c.is_ascii_alphanumeric()))
            .ok_or("bad id")?;
        let rel = safe_rel(b["path"].as_str().unwrap_or("")).ok_or("bad file name")?;
        let data = base64::engine::general_purpose::STANDARD.decode(b["data"].as_str().unwrap_or("")).map_err(|_| "bad data")?;
        if data.len() > CHUNK {
            return Err("chunk too big".into());
        }
        let offset = b["offset"].as_u64().ok_or("bad offset")?;
        let mut open = self.open.lock().unwrap();
        let part = match open.get(id) {
            Some(p) => p.clone(),
            None if offset == 0 => {
                let dest = inbox.join(&rel);
                std::fs::create_dir_all(dest.parent().unwrap_or(inbox)).map_err(|e| format!("can't create the folder: {e}"))?;
                let mut name = dest.file_name().unwrap_or_default().to_os_string();
                name.push(format!(".{}{PART}", &id[..8]));
                let p = dest.with_file_name(name);
                std::fs::File::create(&p).map_err(|e| format!("can't write there: {e}"))?;
                open.insert(id.to_string(), p.clone());
                p
            }
            None => return Err("unknown transfer (the receiving Solinear restarted?)".into()),
        };
        let mut f = std::fs::OpenOptions::new().write(true).open(&part).map_err(|e| e.to_string())?;
        let len = f.seek(SeekFrom::End(0)).map_err(|e| e.to_string())?;
        if len != offset {
            return Err(format!("out of order: have {len}, got {offset}"));
        }
        f.write_all(&data).map_err(|e| format!("can't write: {e}"))?;
        drop(f);
        if b["last"] != true {
            return Ok(json!({"ok": true}));
        }
        open.remove(id);
        let dest = unique(&inbox.join(&rel));
        std::fs::rename(&part, &dest).map_err(|e| format!("can't finish the file: {e}"))?;
        Ok(json!({"ok": true, "saved": dest.to_string_lossy()}))
    }
}

/// Most entries one `/file/list` answer holds; a bigger folder says `more`.
pub const LIST_MAX: usize = 2000;

fn home() -> PathBuf {
    PathBuf::from(std::env::var(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).unwrap_or_default())
}

/// The places a folder browser starts from: the drives on Windows, "/" elsewhere.
fn roots() -> Vec<String> {
    if cfg!(windows) {
        (b'A'..=b'Z').map(|c| format!("{}:\\", c as char)).filter(|d| Path::new(d).exists()).collect()
    } else {
        vec!["/".into()]
    }
}

/// A caller's path as a full path on this computer: "" is the home folder; anything relative is refused.
fn full(path: &str) -> Result<PathBuf, String> {
    let p = if path.is_empty() { home() } else { PathBuf::from(path) };
    if !p.is_absolute() || p.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err("bad path".into());
    }
    Ok(p)
}

/// `/file/list`: what is in a folder, for the owner's other devices ("Get files from this computer").
/// Body: {path} ("" = the home folder). Ok: {path, parent (null at the top), roots, entries: [{name, dir, size,
/// modified (unix seconds)}], more}. Folders first, then by name.
pub fn list(b: &Value) -> Result<Value, String> {
    let dir = full(b["path"].as_str().unwrap_or(""))?;
    let rd = std::fs::read_dir(&dir).map_err(|e| format!("can't open that folder: {e}"))?;
    let mut all: Vec<(bool, String, u64, u64)> = rd.flatten().map(|e| {
        let m = e.path().metadata().ok(); // follows links: a link to a folder opens as one
        let is_dir = m.as_ref().is_some_and(|m| m.is_dir());
        let size = m.as_ref().filter(|_| !is_dir).map_or(0, |m| m.len());
        let modified = m.and_then(|m| m.modified().ok()).and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs());
        (is_dir, e.file_name().to_string_lossy().into_owned(), size, modified)
    }).collect();
    all.sort_by_cached_key(|(d, name, ..)| (!*d, name.to_lowercase()));
    let more = all.len() > LIST_MAX;
    all.truncate(LIST_MAX);
    let entries: Vec<Value> = all.into_iter().map(|(dir, name, size, modified)| json!({"name": name, "dir": dir, "size": size, "modified": modified})).collect();
    Ok(json!({"path": dir.to_string_lossy(), "parent": dir.parent().map(|p| p.to_string_lossy().into_owned()),
              "roots": roots(), "entries": entries, "more": more}))
}

/// `/file/get`: one piece of a file. Body: {path (full), offset}. Ok: {data (base64, at most CHUNK bytes), offset,
/// size, last}. The caller asks again from `offset + the bytes it got` until `last`.
pub fn get(b: &Value) -> Result<Value, String> {
    let path = b["path"].as_str().filter(|p| !p.is_empty()).ok_or("bad path")?;
    let path = full(path)?;
    let offset = b["offset"].as_u64().unwrap_or(0);
    let mut f = std::fs::File::open(&path).map_err(|e| format!("can't open that file: {e}"))?;
    let m = f.metadata().map_err(|e| e.to_string())?;
    if !m.is_file() {
        return Err("not a file".into());
    }
    let size = m.len();
    if offset > size {
        return Err("past the end (the file changed?)".into());
    }
    f.seek(SeekFrom::Start(offset)).map_err(|e| e.to_string())?;
    let mut buf = vec![0u8; CHUNK.min((size - offset) as usize)];
    let mut n = 0;
    while n < buf.len() {
        let r = f.read(&mut buf[n..]).map_err(|e| format!("can't read: {e}"))?;
        if r == 0 {
            break;
        }
        n += r;
    }
    Ok(json!({"data": base64::engine::general_purpose::STANDARD.encode(&buf[..n]), "offset": offset, "size": size,
              "last": n == 0 || offset + n as u64 >= size}))
}

/// One thing picked in another computer's folders: its full path there, its name, folder or file, a file's size.
pub struct Pick {
    pub path: String,
    pub name: String,
    pub dir: bool,
    pub size: u64,
}

/// Most files one "Get" takes, and how deep its folders may go.
const FETCH_MAX: usize = 20_000;
const FETCH_DEPTH: usize = 32;

/// A name from another kind of computer as one this one can hold ("a:b" from a Mac becomes "a_b" here).
fn local_name(name: &str) -> String {
    name.chars().map(|c| if c.is_control() || "<>:\"|?*/\\".contains(c) { '_' } else { c }).collect()
}

/// `folder` + `name` the way that computer writes paths.
fn remote_join(folder: &str, name: &str) -> String {
    let sep = if folder.contains('\\') && !folder.starts_with('/') { '\\' } else { '/' };
    if folder.ends_with(sep) { format!("{folder}{name}") } else { format!("{folder}{sep}{name}") }
}

/// Get `picks` (files, and folders with everything in them) from another computer into `inbox`, through `call`
/// (that computer's agent: "/file/list" or "/file/get" with a body). Never over an existing file: a taken name
/// gets " (2)". `progress(done_bytes, total_bytes)`. Ok: how many files came.
pub fn fetch(picks: &[Pick], inbox: &Path, call: &dyn Fn(&str, Value) -> Result<Value, String>, progress: &dyn Fn(u64, u64)) -> Result<usize, String> {
    // what to get: (its path there, its path under the inbox, its size)
    let mut plan: Vec<(String, String, u64)> = vec![];
    let mut folders: Vec<(String, String, usize)> = vec![];
    for p in picks {
        let rel = local_name(&p.name);
        if p.dir { folders.push((p.path.clone(), rel, 0)) } else { plan.push((p.path.clone(), rel, p.size)) }
    }
    while let Some((path, rel, depth)) = folders.pop() {
        if depth >= FETCH_DEPTH {
            return Err(format!("{rel}: folders too deep"));
        }
        let v = call("/file/list", json!({"path": path}))?;
        if v["more"] == true {
            return Err(format!("{rel}: too many things in one folder"));
        }
        let here = v["path"].as_str().unwrap_or(&path).to_string();
        for e in v["entries"].as_array().into_iter().flatten() {
            let Some(name) = e["name"].as_str() else { continue };
            let (there, sub) = (remote_join(&here, name), format!("{rel}/{}", local_name(name)));
            if e["dir"] == true { folders.push((there, sub, depth + 1)) } else { plan.push((there, sub, e["size"].as_u64().unwrap_or(0))) }
        }
        if plan.len() > FETCH_MAX {
            return Err(format!("more than {FETCH_MAX} files: get it in parts"));
        }
    }
    let total: u64 = plan.iter().map(|p| p.2).sum();
    let mut done = 0u64;
    for (path, rel, _) in &plan {
        let rel_path = safe_rel(rel).ok_or_else(|| format!("{rel}: a name this computer can't hold"))?;
        let dest = inbox.join(&rel_path);
        std::fs::create_dir_all(dest.parent().unwrap_or(inbox)).map_err(|e| format!("can't create the folder: {e}"))?;
        let mut name = dest.file_name().unwrap_or_default().to_os_string();
        name.push(format!(".get{PART}"));
        let part = dest.with_file_name(name);
        let got = (|| -> Result<(), String> {
            let mut f = std::fs::File::create(&part).map_err(|e| format!("can't write there: {e}"))?;
            let mut offset = 0u64;
            loop {
                let v = call("/file/get", json!({"path": path, "offset": offset}))?;
                let data = base64::engine::general_purpose::STANDARD.decode(v["data"].as_str().unwrap_or("")).map_err(|_| "bad data")?;
                f.write_all(&data).map_err(|e| format!("can't write: {e}"))?;
                offset += data.len() as u64;
                done += data.len() as u64;
                progress(done, total.max(done));
                if v["last"] == true {
                    return Ok(());
                }
                if data.is_empty() {
                    return Err("it stopped part way".into());
                }
            }
        })();
        if let Err(e) = got {
            let _ = std::fs::remove_file(&part);
            return Err(format!("{rel}: {e}"));
        }
        std::fs::rename(&part, unique(&dest)).map_err(|e| format!("can't finish the file: {e}"))?;
    }
    Ok(plan.len())
}

/// Every file under `paths` (folders recursively), with the path it gets on the other side: a folder keeps its
/// own name as the top folder.
pub fn walk(paths: &[String]) -> Vec<(PathBuf, String)> {
    fn add(p: &Path, rel: String, out: &mut Vec<(PathBuf, String)>) {
        if p.is_dir() {
            let Ok(rd) = std::fs::read_dir(p) else { return };
            let mut kids: Vec<_> = rd.flatten().collect();
            kids.sort_by_key(|e| e.file_name());
            for e in kids {
                add(&e.path(), format!("{rel}/{}", e.file_name().to_string_lossy()), out);
            }
        } else if p.is_file() {
            out.push((p.to_path_buf(), rel));
        }
    }
    let mut out = vec![];
    for p in paths {
        let p = Path::new(p);
        if let Some(name) = p.file_name() {
            add(p, name.to_string_lossy().into_owned(), &mut out);
        }
    }
    out
}

/// Send `files` with `post` (an agent POST of /file/put). `progress(done_bytes, total_bytes)`.
/// The very last chunk also carries `from` and the file count, so the receiver can say "Received 3 files from X".
pub fn send(files: &[(PathBuf, String)], from: &str, post: &dyn Fn(Value) -> Result<Value, String>, progress: &dyn Fn(u64, u64)) -> Result<usize, String> {
    let total: u64 = files.iter().filter_map(|(p, _)| p.metadata().ok()).map(|m| m.len()).sum();
    let mut done = 0u64;
    let mut buf = vec![0u8; CHUNK];
    for (i, (path, rel)) in files.iter().enumerate() {
        let id = uuid::Uuid::new_v4().simple().to_string();
        let mut f = std::fs::File::open(path).map_err(|e| format!("{}: {e}", path.display()))?;
        let mut offset = 0u64;
        loop {
            let mut n = 0;
            while n < CHUNK {
                let r = f.read(&mut buf[n..]).map_err(|e| e.to_string())?;
                if r == 0 {
                    break;
                }
                n += r;
            }
            let last = n < CHUNK;
            let mut body = json!({"id": id, "path": rel, "offset": offset,
                                  "data": base64::engine::general_purpose::STANDARD.encode(&buf[..n]), "last": last});
            if last && i + 1 == files.len() {
                body["from"] = from.into();
                body["batch_done"] = files.len().into();
            }
            post(body).map_err(|e| format!("{rel}: {e}"))?;
            offset += n as u64;
            done += n as u64;
            progress(done, total);
            if last {
                break;
            }
        }
    }
    Ok(files.len())
}

/// The OS's own file or folder picker (no extra library): paths chosen, empty if cancelled.
pub fn pick(folder: bool) -> Vec<String> {
    use std::process::Command;
    let out = if cfg!(windows) {
        let ps = if folder {
            "Add-Type -AssemblyName System.Windows.Forms; $o = New-Object Windows.Forms.Form -Property @{TopMost=$true}; \
             $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Send a folder'; \
             if ($d.ShowDialog($o) -eq 'OK') { [Console]::Out.Write($d.SelectedPath) }"
        } else {
            "Add-Type -AssemblyName System.Windows.Forms; $o = New-Object Windows.Forms.Form -Property @{TopMost=$true}; \
             $d = New-Object Windows.Forms.OpenFileDialog; $d.Multiselect = $true; $d.Title = 'Send files'; \
             if ($d.ShowDialog($o) -eq 'OK') { [Console]::Out.Write(($d.FileNames -join \"`n\")) }"
        };
        let mut c = Command::new("powershell");
        c.args(["-NoProfile", "-STA", "-Command", ps]).env("PSModulePath", "");
        crate::store::quiet(&mut c).output()
    } else {
        let js = if folder {
            "var a = Application.currentApplication(); a.includeStandardAdditions = true; \
             try { a.chooseFolder({withPrompt: 'Send a folder'}).toString() } catch (e) { '' }"
        } else {
            "var a = Application.currentApplication(); a.includeStandardAdditions = true; \
             try { a.chooseFile({withPrompt: 'Send files', multipleSelectionsAllowed: true}).map(function (f) { return f.toString(); }).join('\\n') } catch (e) { '' }"
        };
        Command::new("osascript").args(["-l", "JavaScript", "-e", js]).output()
    };
    let text = out.map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
    text.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect()
}

/// What the send dialog shows for each picked path: `{path, name, dir, size, files}` (a folder: everything in it).
pub fn describe(paths: &[String]) -> Vec<Value> {
    paths.iter().filter_map(|p| {
        let path = Path::new(p);
        let name = path.file_name()?.to_string_lossy().into_owned();
        let inside = walk(std::slice::from_ref(p));
        let size: u64 = inside.iter().map(|(f, _)| std::fs::metadata(f).map(|m| m.len()).unwrap_or(0)).sum();
        Some(json!({"path": p, "name": name, "dir": path.is_dir(), "size": size, "files": inside.len()}))
    }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picked_paths_are_described_for_the_send_dialog() {
        let src = tmp();
        std::fs::create_dir_all(src.join("album/sub")).unwrap();
        std::fs::write(src.join("album/sub/a.bin"), b"12345").unwrap();
        std::fs::write(src.join("album/b.txt"), b"hi").unwrap();
        std::fs::write(src.join("one.txt"), b"one").unwrap();
        let s = |n: &str| src.join(n).to_string_lossy().into_owned();
        let v = describe(&[s("album"), s("one.txt"), s("not-there")]);
        assert_eq!(v.len(), 3);
        assert_eq!((v[0]["name"].as_str(), v[0]["dir"].as_bool(), v[0]["size"].as_u64(), v[0]["files"].as_u64()), (Some("album"), Some(true), Some(7), Some(2)));
        assert_eq!((v[1]["name"].as_str(), v[1]["dir"].as_bool(), v[1]["size"].as_u64(), v[1]["files"].as_u64()), (Some("one.txt"), Some(false), Some(3), Some(1)));
        assert_eq!(v[2]["files"].as_u64(), Some(0)); // nothing to send there
    }

    fn tmp() -> PathBuf {
        let d = std::env::temp_dir().join(format!("solinear-files-{}", uuid::Uuid::new_v4().simple()));
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn relative_paths_stay_inside() {
        assert_eq!(safe_rel("photos/2024/a.jpg"), Some(PathBuf::from("photos").join("2024").join("a.jpg")));
        assert_eq!(safe_rel(r"docs\b.txt"), Some(PathBuf::from("docs").join("b.txt")));
        for bad in ["", "..", "a/../../b", "C:/x", "/", "a/b:c", "x.solinear-part", "a/ . /b", "con\u{0}"] {
            assert_eq!(safe_rel(bad), None, "{bad:?}");
        }
        assert_eq!(safe_rel("/etc/passwd"), Some(PathBuf::from("etc").join("passwd"))); // absolute becomes relative
    }

    #[test]
    fn a_folder_goes_across_in_chunks_and_never_overwrites() {
        let (src, inbox) = (tmp(), tmp());
        std::fs::create_dir_all(src.join("album/sub")).unwrap();
        let big: Vec<u8> = (0..(CHUNK * 2 + 123)).map(|i| (i % 251) as u8).collect();
        std::fs::write(src.join("album/sub/big.bin"), &big).unwrap();
        std::fs::write(src.join("album/note.txt"), b"hi").unwrap();
        std::fs::write(src.join("empty.txt"), b"").unwrap();
        let rx = Receiver::default();
        let files = walk(&[src.join("album").to_string_lossy().into_owned(), src.join("empty.txt").to_string_lossy().into_owned()]);
        assert_eq!(files.iter().map(|f| f.1.as_str()).collect::<Vec<_>>(), ["album/note.txt", "album/sub/big.bin", "empty.txt"]);
        let calls = std::cell::Cell::new(0);
        let post = |b: Value| { calls.set(calls.get() + 1); rx.put(&inbox, &b) };
        assert_eq!(send(&files, "me", &post, &|_, _| {}).unwrap(), 3);
        assert_eq!(calls.get(), 1 + 3 + 1); // big.bin: 3 chunks
        assert_eq!(std::fs::read(inbox.join("album/sub/big.bin")).unwrap(), big);
        assert_eq!(std::fs::read(inbox.join("album/note.txt")).unwrap(), b"hi");
        assert!(inbox.join("empty.txt").exists());
        send(&files[..1], "me", &post, &|_, _| {}).unwrap(); // again: kept as a copy
        assert!(inbox.join("album/note (2).txt").exists());
        let leftovers: Vec<_> = walk(&[inbox.to_string_lossy().into_owned()]).into_iter().filter(|f| f.1.ends_with(PART)).collect();
        assert!(leftovers.is_empty());
    }

    #[test]
    fn a_folder_is_listed_and_a_file_comes_out_in_pieces() {
        let d = tmp();
        std::fs::create_dir_all(d.join("Zeta")).unwrap();
        std::fs::create_dir_all(d.join("alpha")).unwrap();
        let big: Vec<u8> = (0..(CHUNK + 77)).map(|i| (i % 253) as u8).collect();
        std::fs::write(d.join("big.bin"), &big).unwrap();
        std::fs::write(d.join("Note.txt"), b"hi").unwrap();
        let v = list(&json!({"path": d.to_string_lossy()})).unwrap();
        let names: Vec<_> = v["entries"].as_array().unwrap().iter().map(|e| (e["name"].as_str().unwrap().to_string(), e["dir"] == true, e["size"].as_u64().unwrap())).collect();
        assert_eq!(names, [("alpha".to_string(), true, 0), ("Zeta".to_string(), true, 0), ("big.bin".to_string(), false, big.len() as u64), ("Note.txt".to_string(), false, 2)]);
        assert_eq!(v["more"], false);
        assert_eq!(v["parent"].as_str().map(PathBuf::from), d.parent().map(Path::to_path_buf));
        assert!(!v["roots"].as_array().unwrap().is_empty());
        assert!(v["entries"][2]["modified"].as_u64().unwrap() > 1_600_000_000);
        assert!(list(&json!({})).is_ok()); // the home folder
        assert!(list(&json!({"path": "relative/folder"})).is_err());
        assert!(list(&json!({"path": d.join("alpha").join("..").to_string_lossy()})).is_err());
        assert!(list(&json!({"path": d.join("nope").to_string_lossy()})).is_err());

        let b64 = |v: &Value| base64::engine::general_purpose::STANDARD.decode(v["data"].as_str().unwrap()).unwrap();
        let path = d.join("big.bin").to_string_lossy().into_owned();
        let one = get(&json!({"path": path})).unwrap();
        assert_eq!((one["size"].as_u64(), one["last"].as_bool(), b64(&one).len()), (Some(big.len() as u64), Some(false), CHUNK));
        let two = get(&json!({"path": path, "offset": CHUNK})).unwrap();
        assert_eq!(two["last"], true);
        assert_eq!([b64(&one), b64(&two)].concat(), big);
        let end = get(&json!({"path": path, "offset": big.len()})).unwrap();
        assert_eq!((end["last"].as_bool(), b64(&end).len()), (Some(true), 0));
        assert!(get(&json!({"path": path, "offset": big.len() + 1})).is_err());
        assert!(get(&json!({"path": d.to_string_lossy()})).is_err()); // a folder
        assert!(get(&json!({"path": "big.bin"})).is_err());
        assert!(get(&json!({})).is_err());
        std::fs::write(d.join("empty"), b"").unwrap();
        assert_eq!(get(&json!({"path": d.join("empty").to_string_lossy()})).unwrap()["last"], true);
    }

    #[test]
    fn picked_files_and_folders_come_from_the_other_side() {
        let (src, inbox) = (tmp(), tmp());
        std::fs::create_dir_all(src.join("album/sub")).unwrap();
        let big: Vec<u8> = (0..(CHUNK * 2 + 5)).map(|i| (i % 249) as u8).collect();
        std::fs::write(src.join("album/sub/big.bin"), &big).unwrap();
        std::fs::write(src.join("album/note.txt"), b"hi").unwrap();
        std::fs::write(src.join("one.txt"), b"one").unwrap();
        std::fs::write(src.join("empty"), b"").unwrap();
        let call = |op: &str, b: Value| if op == "/file/list" { list(&b) } else { get(&b) };
        let pick = |name: &str, dir: bool, size: u64| Pick { path: src.join(name).to_string_lossy().into_owned(), name: name.into(), dir, size };
        let seen = std::cell::Cell::new((0u64, 0u64));
        let n = fetch(&[pick("album", true, 0), pick("one.txt", false, 3), pick("empty", false, 0)], &inbox, &call, &|d, t| seen.set((d, t))).unwrap();
        assert_eq!(n, 4);
        assert_eq!(std::fs::read(inbox.join("album/sub/big.bin")).unwrap(), big);
        assert_eq!(std::fs::read(inbox.join("album/note.txt")).unwrap(), b"hi");
        assert_eq!(std::fs::read(inbox.join("one.txt")).unwrap(), b"one");
        assert!(inbox.join("empty").exists());
        assert_eq!(seen.get(), (big.len() as u64 + 5, big.len() as u64 + 5));
        fetch(&[pick("one.txt", false, 3)], &inbox, &call, &|_, _| {}).unwrap(); // again: kept as a copy
        assert_eq!(std::fs::read(inbox.join("one (2).txt")).unwrap(), b"one");
        // a failure names the file and leaves no part behind
        let refuse = |_: &str, _: Value| Err::<Value, String>("Getting files is off".into());
        assert_eq!(fetch(&[pick("one.txt", false, 3)], &inbox, &refuse, &|_, _| {}).unwrap_err(), "one.txt: Getting files is off");
        let leftovers: Vec<_> = walk(&[inbox.to_string_lossy().into_owned()]).into_iter().filter(|f| f.1.ends_with(PART)).collect();
        assert!(leftovers.is_empty());
        assert_eq!(local_name("a:b?.txt"), "a_b_.txt");
        assert_eq!(remote_join("C:\\Users\\me", "x"), "C:\\Users\\me\\x");
        assert_eq!(remote_join("C:\\", "x"), "C:\\x");
        assert_eq!(remote_join("/Users/me", "x"), "/Users/me/x");
        assert_eq!(remote_join("/", "x"), "/x");
    }

    #[test]
    fn receiver_refuses_bad_chunks() {
        let (inbox, rx) = (tmp(), Receiver::default());
        let b64 = |d: &[u8]| base64::engine::general_purpose::STANDARD.encode(d);
        let put = |v: Value| rx.put(&inbox, &v);
        assert!(put(json!({"id": "abc", "path": "a.txt", "offset": 0, "data": b64(b"x")})).is_err()); // short id
        assert!(put(json!({"id": "aaaaaaaa", "path": "../a.txt", "offset": 0, "data": b64(b"x")})).is_err());
        assert!(put(json!({"id": "aaaaaaaa", "path": "a.txt", "offset": 5, "data": b64(b"x")})).is_err()); // never started
        assert!(put(json!({"id": "aaaaaaaa", "path": "a.txt", "offset": 0, "data": b64(b"xy")})).is_ok());
        assert!(put(json!({"id": "aaaaaaaa", "path": "a.txt", "offset": 1, "data": b64(b"z")})).is_err()); // gap/overlap
        assert!(put(json!({"id": "aaaaaaaa", "path": "a.txt", "offset": 2, "data": b64(b"z"), "last": true})).is_ok());
        assert_eq!(std::fs::read(inbox.join("a.txt")).unwrap(), b"xyz");
    }
}
