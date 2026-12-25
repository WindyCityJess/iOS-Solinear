//
//  SolFiles.swift
//  Solinear for iOS
//
//  Files both ways between this phone and one of your own computers.
//
//  To the computer: the host agent's POST /file/put (app/CONTRACT.md "Clipboard and files"), one chunk of at most
//  512 KB at a time; files land in that computer's Settings → Files folder.
//
//  From the computer: the host agent's POST /file/list and /file/get (512 KB a piece), if that computer has
//  Settings → Files → "Let my other devices get files from this computer" on. A host without those calls, or with
//  the switch off, is read through POST /ai/run instead (the same call the Terminal uses): a folder listing, then
//  the file in small pieces of text. That needs This PC → AI control with running commands on, and it is slow
//  (tens of KB a second), so it suits documents, not videos.
//  Received files go to this app's folder in the Files app ("On My iPhone → Solinear → Received").
//

import UIKit
import UniformTypeIdentifiers
import PhotosUI

enum SolFiles {
    private static let chunk = 512 << 10

    // MARK: - To the computer

    /// Sends `files` to the host's Files folder. Blocks; run it off the main thread. nil = sent, else what went wrong.
    static func send(_ files: [URL], to ip: String, progress: @escaping (Int64, Int64) -> Void) -> String? {
        var total: Int64 = 0, done: Int64 = 0
        for u in files {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        for (i, u) in files.enumerated() {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            // a name of only spaces and dots is refused by the host
            var name = u.lastPathComponent.components(separatedBy: CharacterSet(charactersIn: "\\/:<>\"|?*")).joined(separator: "_")
            if name.trimmingCharacters(in: CharacterSet(charactersIn: " .")).isEmpty {
                name = "file"
            }
            guard let handle = try? FileHandle(forReadingFrom: u) else {
                return name + ": " + Sol.s("sol_hf_cant_open")
            }
            defer { try? handle.close() }
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            var offset: Int64 = 0
            while true {
                let data = handle.readData(ofLength: chunk)
                let last = data.count < chunk
                var body: [String: Any] = ["id": id, "path": name, "offset": offset, "data": data.base64EncodedString(), "last": last]
                if last && i + 1 == files.count {
                    body["from"] = UIDevice.current.name
                    body["batch_done"] = files.count
                }
                let r = SolNet.shared.agent("POST", ip, "/file/put", body: body, timeout: 60)
                if !r.ok {
                    return name + ": " + (r.error ?? Sol.s("sol_hf_failed", r.status))
                }
                offset += Int64(data.count)
                done += Int64(data.count)
                progress(done, total)
                if last {
                    break
                }
            }
        }
        return nil
    }

    // MARK: - From the computer

    struct Item {
        let name: String
        let folder: Bool
        let size: Int64   // -1 = not known until it is fetched
    }

    /// One command on the host through /ai/run. Blocks. (text, nil) or (nil, why not).
    private static func run(_ ip: String, _ command: String) -> (String?, String?) {
        var reply = SolNet.shared.agent("POST", ip, "/ai/run", body: ["command": command, "timeout_sec": 25], timeout: 30)
        if reply.status == 202, let id = reply.dict["pending"] {
            // "Ask my phone first" is on: wait for the answer on the host
            let end = Date().addingTimeInterval(70)
            var state = "pending"
            while Date() < end && state == "pending" {
                Thread.sleep(forTimeInterval: 2)
                let s = SolNet.shared.agent("POST", ip, "/approve/status", body: ["id": id], timeout: 10)
                state = s.dict["state"] as? String ?? state
                if state == "done", let result = s.dict["result"] {
                    reply = SolReply(status: 200, json: result)
                }
            }
            if state != "done" {
                return (nil, Sol.s(state == "denied" ? "sol_files_denied" : "sol_files_not_approved"))
            }
        }
        if reply.status == 0 {
            return (nil, Sol.s("sol_files_no_answer"))
        }
        if !reply.ok {
            return (nil, reply.error ?? Sol.s("sol_hf_failed", reply.status))
        }
        let d = reply.dict
        if let e = d["error"] as? String {
            return (nil, e)
        }
        if (d["exit_code"] as? Int ?? 0) != 0 {
            let err = (d["stderr"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (nil, err.isEmpty ? Sol.s("sol_files_cant_read") : String(err.prefix(300)))
        }
        return (d["stdout"] as? String ?? "", nil)
    }

    /// A PowerShell script as one command line with nothing to quote: -EncodedCommand takes it as base64 of UTF-16.
    private static func powershell(_ script: String) -> String {
        let data = script.data(using: .utf16LittleEndian) ?? Data()
        return "powershell -NoProfile -NonInteractive -EncodedCommand " + data.base64EncodedString()
    }

    /// The path, handed to the host's script as base64 so no character of it needs escaping.
    private static func psPath(_ path: String) -> String {
        return "[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('\(Data(path.utf8).base64EncodedString())'))"
    }

    private static func shQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Hosts asked so far: true = its own file calls answer, false = they are missing or switched off.
    private static var direct: [String: Bool] = [:]
    private static let directLock = NSLock()

    /// Whether files from this host come through its own file calls (fast) and not through commands (slow).
    static func isDirect(_ ip: String) -> Bool {
        directLock.lock()
        defer { directLock.unlock() }
        return direct[ip] ?? false
    }

    private static func setDirect(_ ip: String, _ on: Bool) {
        directLock.lock()
        direct[ip] = on
        directLock.unlock()
    }

    /// What is in `path` on the host ("" = the user's home folder). Blocks.
    static func list(_ ip: String, mac: Bool, path: String) -> (path: String, items: [Item], more: Bool, error: String?) {
        let r = SolNet.shared.agent("POST", ip, "/file/list", body: ["path": path], timeout: 30)
        if r.ok, let entries = r.dict["entries"] as? [[String: Any]] {
            setDirect(ip, true)
            let items = entries.map {
                Item(name: $0["name"] as? String ?? "", folder: $0["dir"] as? Bool ?? false, size: ($0["size"] as? NSNumber)?.int64Value ?? 0)
            }
            return (r.dict["path"] as? String ?? path, items, r.dict["more"] as? Bool ?? false, nil)
        }
        if r.status == 0 {
            return (path, [], false, Sol.s("sol_files_no_answer"))
        }
        if r.status == 400 {
            return (path, [], false, r.error ?? Sol.s("sol_files_cant_read")) // the call is there; this folder can't be read
        }
        // an older host (404) or the switch is off there (403): the slow way, if that computer allows commands
        setDirect(ip, false)
        let slow = listByCommand(ip, mac: mac, path: path)
        if slow.error != nil && r.status == 403, let off = r.error {
            return (path, [], false, off)
        }
        return slow
    }

    private static func listByCommand(_ ip: String, mac: Bool, path: String) -> (path: String, items: [Item], more: Bool, error: String?) {
        if mac {
            let cd = path.isEmpty ? "cd" : "cd -- " + shQuote(path)
            let (out, err) = run(ip, cd + " && pwd && ls -1Ap | head -n 251")
            guard let text = out else {
                return (path, [], false, err)
            }
            var lines = text.split(separator: "\n").map(String.init)
            let here = lines.isEmpty ? path : lines.removeFirst()
            let more = lines.count > 250
            let items = lines.prefix(250).map { Item(name: $0.hasSuffix("/") ? String($0.dropLast()) : $0, folder: $0.hasSuffix("/"), size: -1) }
            return (here, items.sorted { ($0.folder ? 0 : 1, $0.name.lowercased()) < ($1.folder ? 0 : 1, $1.name.lowercased()) }, more, nil)
        }
        let script = """
        [Console]::OutputEncoding=[Text.Encoding]::UTF8
        $p=\(psPath(path))
        if($p -eq ''){$p=[Environment]::GetFolderPath('UserProfile')}
        $p=(Resolve-Path -LiteralPath $p).Path
        $all=@(Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | Sort-Object @{e={-not $_.PSIsContainer}},Name)
        $items=@($all | Select-Object -First 250 | ForEach-Object {@{n=$_.Name;d=[bool]$_.PSIsContainer;s=[long]$(if($_.PSIsContainer){0}else{$_.Length})}})
        @{path=$p;more=($all.Count -gt 250);items=$items} | ConvertTo-Json -Compress -Depth 4
        """
        let (out, err) = run(ip, powershell(script))
        guard let text = out, let data = text.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (path, [], false, err ?? Sol.s("sol_files_cant_read"))
        }
        // a folder with one thing in it comes back as that thing, not a list
        let raw = (o["items"] as? [[String: Any]]) ?? ((o["items"] as? [String: Any]).map { [$0] } ?? [])
        let items = raw.map { Item(name: $0["n"] as? String ?? "", folder: $0["d"] as? Bool ?? false, size: ($0["s"] as? NSNumber)?.int64Value ?? 0) }
        return (o["path"] as? String ?? path, items, o["more"] as? Bool ?? false, nil)
    }

    static func join(_ folder: String, _ name: String, mac: Bool) -> String {
        let sep = mac ? "/" : "\\"
        return folder.hasSuffix(sep) ? folder + name : folder + sep + name
    }

    static func parent(_ path: String, mac: Bool) -> String? {
        let sep: Character = mac ? "/" : "\\"
        var p = path
        while p.count > 1 && p.last == sep { p.removeLast() }
        guard let cut = p.lastIndex(of: sep) else {
            return nil
        }
        let up = String(p[..<cut])
        if mac {
            return up.isEmpty ? (p == "/" ? nil : "/") : up
        }
        if up.count == 2 && up.hasSuffix(":") {
            return p.count > 3 ? up + "\\" : nil // C:\Users -> C:\ ; C:\ has no parent
        }
        return up.isEmpty ? nil : up
    }

    /// Bytes read per command: as text it must stay under the host's 32 KB cap on a command's output.
    private static let piece = 21_000

    /// Fetches one file to `to`. Blocks. `cancelled` is asked between pieces. nil = fetched, else what went wrong.
    static func fetch(_ ip: String, mac: Bool, path: String, size: Int64, to: URL, cancelled: @escaping () -> Bool,
                      progress: @escaping (Int64, Int64) -> Void) -> String? {
        if isDirect(ip) {
            return fetchDirect(ip, path: path, size: size, to: to, cancelled: cancelled, progress: progress)
        }
        var total = size
        if total < 0 {
            let (out, err) = run(ip, "stat -f %z " + shQuote(path))
            guard let text = out, let n = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return err ?? Sol.s("sol_files_cant_read")
            }
            total = n
        }
        FileManager.default.createFile(atPath: to.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: to) else {
            return Sol.s("sol_files_cant_save")
        }
        defer { try? out.close() }

        let pieces = Int((total + Int64(piece) - 1) / Int64(piece))
        let lock = NSLock()
        var failure: String?
        var done: Int64 = 0
        // three pieces on the way at a time, written in place as each lands
        let group = DispatchGroup()
        let slots = DispatchSemaphore(value: 3)
        for k in 0..<pieces {
            slots.wait()
            lock.lock()
            let stop = failure != nil || cancelled()
            lock.unlock()
            if stop {
                slots.signal()
                break
            }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    slots.signal()
                    group.leave()
                }
                let offset = Int64(k) * Int64(piece)
                let command: String
                if mac {
                    command = "dd if=\(shQuote(path)) bs=\(piece) skip=\(k) count=1 2>/dev/null | base64"
                } else {
                    command = powershell("""
                    $f=[IO.File]::Open(\(psPath(path)),'Open','Read','ReadWrite')
                    $f.Position=\(offset)
                    $b=New-Object byte[] \(piece)
                    $r=$f.Read($b,0,\(piece))
                    $f.Close()
                    [Convert]::ToBase64String($b,0,$r)
                    """)
                }
                let (text, err) = run(ip, command)
                let data = text.flatMap { Data(base64Encoded: $0.components(separatedBy: .whitespacesAndNewlines).joined()) }
                lock.lock()
                defer { lock.unlock() }
                guard let bytes = data, bytes.count == Int(min(Int64(piece), total - offset)) else {
                    if failure == nil {
                        failure = err ?? Sol.s("sol_files_cant_read")
                    }
                    return
                }
                out.seek(toFileOffset: UInt64(offset))
                out.write(bytes)
                done += Int64(bytes.count)
                progress(done, total)
            }
        }
        group.wait()
        if failure == nil && cancelled() {
            failure = Sol.s("sol_files_stopped")
        }
        if failure != nil {
            try? FileManager.default.removeItem(at: to)
        }
        return failure
    }

    /// One file through the host's /file/get, a piece after the other.
    private static func fetchDirect(_ ip: String, path: String, size: Int64, to: URL, cancelled: @escaping () -> Bool,
                                    progress: @escaping (Int64, Int64) -> Void) -> String? {
        FileManager.default.createFile(atPath: to.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: to) else {
            return Sol.s("sol_files_cant_save")
        }
        var offset: Int64 = 0
        var failure: String?
        while true {
            if cancelled() {
                failure = Sol.s("sol_files_stopped")
                break
            }
            let r = SolNet.shared.agent("POST", ip, "/file/get", body: ["path": path, "offset": offset], timeout: 60)
            guard r.ok, let text = r.dict["data"] as? String, let bytes = Data(base64Encoded: text) else {
                failure = r.status == 0 ? Sol.s("sol_files_no_answer") : (r.error ?? Sol.s("sol_files_cant_read"))
                break
            }
            out.write(bytes)
            offset += Int64(bytes.count)
            progress(offset, (r.dict["size"] as? NSNumber)?.int64Value ?? max(size, offset))
            if bytes.isEmpty || (r.dict["last"] as? Bool ?? true) {
                break
            }
        }
        try? out.close()
        if failure != nil {
            try? FileManager.default.removeItem(at: to)
        }
        return failure
    }

    /// Where received files go: this app's folder in the Files app, under "Received". A name already there gets " 2", " 3"…
    static func inbox(_ name: String) -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Received")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = dir.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    static func size(_ bytes: Int64) -> String {
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Picks files on the phone and sends them to a computer, saying how it goes through `status`.
final class SolFileSender: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private let host: SolHost
    private let status: (_ text: String, _ finished: Bool, _ failed: Bool) -> Void
    private static var live: SolFileSender? // the picker does not keep its delegate

    init(host: SolHost, status: @escaping (String, Bool, Bool) -> Void) {
        self.host = host
        self.status = status
    }

    /// Ask what to send: Photos (screenshots and the camera roll) or Files (documents). The document picker on its
    /// own cannot see Photos, so sending a screenshot needs the Photos picker.
    func pick(from controller: UIViewController) {
        let sheet = UIAlertController(title: Sol.s("sol_sc_send_files"), message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Sol.s("sol_send_photos"), style: .default) { [weak self, weak controller] _ in
            if let c = controller { self?.pickPhotos(from: c) }
        })
        sheet.addAction(UIAlertAction(title: Sol.s("sol_send_docs"), style: .default) { [weak self, weak controller] _ in
            if let c = controller { self?.pickDocuments(from: c) }
        })
        sheet.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        if let pop = sheet.popoverPresentationController { // iPad: anchor the sheet so it has somewhere to point
            pop.sourceView = controller.view
            pop.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.maxY - 1, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        controller.present(sheet, animated: true)
    }

    private func pickDocuments(from controller: UIViewController) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        SolFileSender.live = self
        controller.present(picker, animated: true)
    }

    private func pickPhotos(from controller: UIViewController) {
        var config = PHPickerConfiguration() // no library permission needed: PHPicker runs out of process
        config.selectionLimit = 0            // 0 = no limit, so several screenshots at once
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        SolFileSender.live = self
        controller.present(picker, animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        SolFileSender.live = nil
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        SolFileSender.live = nil
        send(urls)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        if results.isEmpty {
            SolFileSender.live = nil
            return
        }
        status(Sol.s("sol_sc_preparing"), false, false)
        // PHPicker hands back item providers, not files: copy each to a temp file we keep until it is sent.
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for r in results {
            let p = r.itemProvider
            let typeId = p.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
                ?? p.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .movie) == true }
                ?? p.registeredTypeIdentifiers.first
            guard let id = typeId else { continue }
            group.enter()
            p.loadFileRepresentation(forTypeIdentifier: id) { src, _ in
                defer { group.leave() }
                guard let src = src else { return }
                // the handed-back file is deleted when this returns, so copy it somewhere that lasts until sent
                let dst = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + "-" + src.lastPathComponent)
                try? FileManager.default.removeItem(at: dst)
                do {
                    try FileManager.default.copyItem(at: src, to: dst)
                    lock.lock(); urls.append(dst); lock.unlock()
                } catch {}
            }
        }
        group.notify(queue: .main) { [weak self] in
            SolFileSender.live = nil
            guard let self = self else { return }
            if urls.isEmpty {
                self.status(Sol.s("sol_sc_send_failed", "—"), true, true)
            } else {
                self.send(urls)
            }
        }
    }

    private func send(_ urls: [URL]) {
        if urls.isEmpty {
            return
        }
        let host = self.host, status = self.status
        status(urls.count == 1 ? Sol.s("sol_sc_sending_1") : Sol.s("sol_sc_sending_n", urls.count), false, false)
        DispatchQueue.global(qos: .userInitiated).async {
            var shown = -1
            let err = SolFiles.send(urls, to: host.ip) { done, total in
                if total <= 0 {
                    return // sizes unknown: keep "Sending..."
                }
                let pct = Int(min(100, done * 100 / total))
                if pct != shown {
                    shown = pct
                    DispatchQueue.main.async { status(Sol.s("sol_sc_sending_pct", pct), false, false) }
                }
            }
            DispatchQueue.main.async {
                status(err == nil ? Sol.s("sol_sc_sent", host.name) : Sol.s("sol_sc_send_failed", err ?? ""), true, err != nil)
            }
        }
    }
}

/// A computer's folders, to fetch files from; and a Send button for the other way.
final class SolFilesViewController: UITableViewController {
    private let host: SolHost
    private let mac: Bool
    private var path = ""
    private var items: [SolFiles.Item] = []
    private var note: String?
    private var loading = false
    private var busy: UIAlertController?
    private var stop = SolFlag()
    private var sender: SolFileSender?

    init(host: SolHost) {
        self.host = host
        mac = host.os.lowercased() == "mac"
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The browser in its own navigation bar, as a sheet.
    static func sheet(for host: SolHost) -> UIViewController {
        let nav = UINavigationController(rootViewController: SolFilesViewController(host: host))
        nav.modalPresentationStyle = .formSheet
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = host.name
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: Sol.s("sol_files_send"), style: .plain, target: self, action: #selector(send))
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "c")
        load("")
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func send() {
        let s = SolFileSender(host: host) { [weak self] text, finished, _ in
            self?.navigationItem.prompt = text
            if finished {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.navigationItem.prompt = nil }
            }
        }
        sender = s
        s.pick(from: self)
    }

    private func load(_ to: String) {
        if loading {
            return
        }
        loading = true
        note = Sol.s("sol_files_reading")
        tableView.reloadData()
        let ip = host.ip, mac = self.mac
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SolFiles.list(ip, mac: mac, path: to)
            DispatchQueue.main.async {
                self.loading = false
                if let e = r.error {
                    self.note = e + "\n\n" + Sol.s("sol_files_needs")
                } else {
                    self.path = r.path
                    self.items = r.items
                    self.note = r.more ? Sol.s("sol_files_more") : (r.items.isEmpty ? Sol.s("sol_files_empty") : nil)
                }
                self.tableView.reloadData()
            }
        }
    }

    private var up: String? {
        return path.isEmpty ? nil : SolFiles.parent(path, mac: mac)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return path.isEmpty ? nil : path
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        return note
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return loading ? 0 : items.count + (up != nil ? 1 : 0)
    }

    private func item(_ row: Int) -> SolFiles.Item? {
        let i = row - (up != nil ? 1 : 0)
        return i >= 0 && i < items.count ? items[i] : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if let it = item(indexPath.row) {
            cell.textLabel?.text = it.name
            cell.imageView?.image = UIImage(systemName: it.folder ? "folder" : "doc")
            cell.detailTextLabel?.text = it.folder || it.size < 0 ? nil : SolFiles.size(it.size)
            cell.accessoryType = it.folder ? .disclosureIndicator : .none
        } else {
            cell.textLabel?.text = ".."
            cell.imageView?.image = UIImage(systemName: "arrow.up")
        }
        cell.textLabel?.lineBreakMode = .byTruncatingMiddle
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let it = item(indexPath.row) else {
            if let up = up { load(up) }
            return
        }
        let full = SolFiles.join(path, it.name, mac: mac)
        if it.folder {
            load(full)
        } else {
            fetch(it, full)
        }
    }

    private func fetch(_ it: SolFiles.Item, _ full: String) {
        // fair warning: reading through commands is slow
        if it.size > 20 << 20 && !SolFiles.isDirect(host.ip) {
            let ask = UIAlertController(title: it.name, message: Sol.s("sol_files_big", SolFiles.size(it.size)), preferredStyle: .alert)
            ask.addAction(UIAlertAction(title: Sol.s("sol_files_get_anyway"), style: .default) { _ in self.start(it, full) })
            ask.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
            present(ask, animated: true)
        } else {
            start(it, full)
        }
    }

    private func start(_ it: SolFiles.Item, _ full: String) {
        let flag = SolFlag()
        stop = flag
        let alert = UIAlertController(title: it.name, message: Sol.s("sol_files_getting", 0), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel) { _ in flag.set() })
        busy = alert
        present(alert, animated: true)
        let to = SolFiles.inbox(it.name)
        let ip = host.ip, mac = self.mac
        DispatchQueue.global(qos: .userInitiated).async {
            var shown = -1
            let err = SolFiles.fetch(ip, mac: mac, path: full, size: it.size, to: to, cancelled: { flag.isSet }) { done, total in
                let pct = total > 0 ? Int(done * 100 / total) : 0
                if pct != shown {
                    shown = pct
                    DispatchQueue.main.async { alert.message = Sol.s("sol_files_getting", pct) }
                }
            }
            DispatchQueue.main.async {
                self.busy = nil
                alert.dismiss(animated: true) {
                    if flag.isSet {
                        return
                    }
                    if let err = err {
                        let no = UIAlertController(title: it.name, message: err, preferredStyle: .alert)
                        no.addAction(UIAlertAction(title: Sol.s("sol_ok"), style: .default))
                        self.present(no, animated: true)
                    } else {
                        // saved in the Files app; offer where else it should go
                        let share = UIActivityViewController(activityItems: [to], applicationActivities: nil)
                        share.popoverPresentationController?.sourceView = self.view
                        share.popoverPresentationController?.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
                        self.present(share, animated: true)
                    }
                }
            }
        }
    }
}
