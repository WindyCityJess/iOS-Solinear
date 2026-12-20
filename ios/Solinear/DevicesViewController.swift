//
//  DevicesViewController.swift
//  Solinear for iOS
//
//  The first screen: sign in, then the account's computers with Solinear hosting on. Tap one to stream it
//  (the same steps as the Android client: android-patches/README.md).
//

import UIKit

enum Sol {
    static let bg = UIColor(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255, alpha: 1)
    static let solid = UIColor(red: 0x15 / 255, green: 0x15 / 255, blue: 0x18 / 255, alpha: 1)
    static let ink = UIColor(red: 0xf2 / 255, green: 0xf2 / 255, blue: 0xf2 / 255, alpha: 1)
    static let muted = UIColor(red: 0xad / 255, green: 0xad / 255, blue: 0xb2 / 255, alpha: 1)
    static let line = UIColor(white: 1, alpha: 0.12)
    static let red = UIColor(red: 0xff / 255, green: 0x3b / 255, blue: 0x24 / 255, alpha: 1)

    static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

@objc(SolDevicesViewController)
final class DevicesViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let titleLabel = UILabel()
    private let accountLabel = UILabel()
    private let statusLabel = UILabel()
    private let signInButton = UIButton(type: .system)
    private let menuButton = UIButton(type: .system)
    private let table = UITableView(frame: .zero, style: .plain)

    private let work = DispatchQueue(label: "solinear.devices")
    private var timer: Timer?
    private var refreshing = false
    private var status: SolStatus?
    private var hosts: [SolHost] = []
    private var connectId: Int?
    private var busy: UIAlertController?
    private var cancelled = false

    // MARK: - Screen

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Sol.bg

        titleLabel.text = "SOLINEAR"
        titleLabel.font = Sol.mono(20, .bold)
        titleLabel.textColor = Sol.ink

        accountLabel.font = Sol.mono(12)
        accountLabel.textColor = Sol.muted
        accountLabel.textAlignment = .right
        accountLabel.lineBreakMode = .byTruncatingMiddle

        menuButton.setTitle("•••", for: .normal)
        menuButton.titleLabel?.font = Sol.mono(18, .bold)
        menuButton.tintColor = Sol.ink
        menuButton.addTarget(self, action: #selector(openMenu), for: .touchUpInside)

        statusLabel.font = UIFont.systemFont(ofSize: 15)
        statusLabel.textColor = Sol.muted
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = "Starting…"

        signInButton.setTitle("Sign in with Tailscale", for: .normal)
        signInButton.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        signInButton.setTitleColor(Sol.bg, for: .normal)
        signInButton.backgroundColor = Sol.ink
        signInButton.layer.cornerRadius = 10
        signInButton.contentEdgeInsets = UIEdgeInsets(top: 12, left: 22, bottom: 12, right: 22)
        signInButton.isHidden = true
        signInButton.addTarget(self, action: #selector(signIn), for: .touchUpInside)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.separatorColor = Sol.line
        table.rowHeight = 68
        table.tableFooterView = UIView()
        table.register(UITableViewCell.self, forCellReuseIdentifier: "host")
        let pull = UIRefreshControl()
        pull.tintColor = Sol.muted
        pull.addTarget(self, action: #selector(pulled), for: .valueChanged)
        table.refreshControl = pull

        let header = UIStackView(arrangedSubviews: [titleLabel, accountLabel, menuButton])
        header.axis = .horizontal
        header.spacing = 12
        header.alignment = .center
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        menuButton.setContentHuggingPriority(.required, for: .horizontal)

        let middle = UIStackView(arrangedSubviews: [statusLabel, signInButton])
        middle.axis = .vertical
        middle.spacing = 18
        middle.alignment = .center

        for v in [header, table, middle] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: safe.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            table.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            table.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            middle.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            middle.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            middle.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 28),
            middle.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -28),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        // Back from a stream (or the first time): stop forwarding to the last host
        if let id = connectId {
            connectId = nil
            work.async { _ = SolNet.shared.call("POST", "/disconnect", body: ["id": id]) }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    @objc private func cameBack() {
        // e.g. back from the browser after signing in
        if view.window != nil {
            refresh()
        }
    }

    @objc private func pulled() {
        refresh()
    }

    // MARK: - The account and its computers

    private func refresh() {
        if refreshing {
            return
        }
        refreshing = true
        work.async {
            var note: String?
            if let problem = SolNet.shared.start() {
                note = "The network part of Solinear did not start: \(problem)"
            }
            var status: SolStatus?
            var hosts: [SolHost] = []
            if note == nil {
                let reply = SolNet.shared.call("GET", "/status", timeout: 6)
                if reply.ok {
                    let s = SolStatus(reply)
                    status = s
                    if s.state == "Running" {
                        hosts = self.findHosts(s)
                    }
                } else {
                    note = "Starting…"
                }
            }
            DispatchQueue.main.async {
                self.refreshing = false
                self.status = status
                self.hosts = hosts
                self.show(note: note)
            }
        }
    }

    /// The online computers whose Solinear agent answers: the ones that can be streamed.
    private func findHosts(_ status: SolStatus) -> [SolHost] {
        let online = status.peers.filter { ($0["online"] as? Bool) == true && ($0["ip"] as? String)?.isEmpty == false }
        var found = [SolHost?](repeating: nil, count: online.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: online.count) { i in
            let peer = online[i]
            let ip = peer["ip"] as? String ?? ""
            let info = SolNet.shared.agent("GET", ip, "/info", timeout: 4)
            guard info.ok, info.dict["solinear"] != nil else {
                return
            }
            let host = SolHost(name: info.dict["name"] as? String ?? peer["name"] as? String ?? ip,
                               ip: ip,
                               os: info.dict["os"] as? String ?? "windows",
                               direct: peer["direct"] as? Bool ?? false,
                               relayName: peer["relay_name"] as? String,
                               shared: peer["shared"] as? Bool ?? false,
                               aiControl: info.dict["ai_control"] as? Bool ?? false)
            lock.lock()
            found[i] = host
            lock.unlock()
        }
        return found.compactMap { $0 }
    }

    private func show(note: String?) {
        table.refreshControl?.endRefreshing()
        table.reloadData()
        accountLabel.text = status?.login ?? ""

        let state = status?.state ?? "Starting"
        signInButton.isHidden = state != "NeedsLogin"
        if let note = note {
            statusLabel.text = note
        } else if state == "NeedsLogin" {
            statusLabel.text = "Sign in once and every computer on your account shows up here."
        } else if state != "Running" {
            statusLabel.text = "Starting…"
        } else if hosts.isEmpty {
            statusLabel.text = "No computer to stream yet.\nOn the PC or Mac, open Solinear → This PC and turn on “Let my other devices stream this PC”."
        } else {
            statusLabel.text = ""
        }
        statusLabel.isHidden = statusLabel.text?.isEmpty ?? true
    }

    @objc private func signIn() {
        signInButton.isEnabled = false
        work.async {
            let reply = SolNet.shared.call("POST", "/login", body: [:], timeout: 15)
            let link = (reply.dict["auth_url"] as? String).flatMap { URL(string: $0) }
            DispatchQueue.main.async {
                self.signInButton.isEnabled = true
                if let link = link, link.scheme == "https" {
                    UIApplication.shared.open(link)
                } else if reply.ok {
                    self.refresh() // already signed in
                } else {
                    self.tell("Couldn't start signing in", reply.error ?? "Check the internet connection and try again.")
                }
            }
        }
    }

    @objc private func openMenu() {
        let sheet = UIAlertController(title: nil, message: status?.login, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Refresh", style: .default) { _ in self.refresh() })
        sheet.addAction(UIAlertAction(title: "Moonlight PCs (advanced)", style: .default) { _ in self.openMoonlight() })
        if status?.state == "Running" {
            sheet.addAction(UIAlertAction(title: "Sign out", style: .destructive) { _ in
                self.work.async {
                    _ = SolNet.shared.call("POST", "/logout", body: [:], timeout: 15)
                    DispatchQueue.main.async { self.refresh() }
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = menuButton
        sheet.popoverPresentationController?.sourceRect = menuButton.bounds
        present(sheet, animated: true)
    }

    /// Moonlight's own PC list (PCs added by address, its settings), as upstream shows it.
    private func openMoonlight() {
        let name = Bundle.main.object(forInfoDictionaryKey: "UIMainStoryboardFile") as? String ?? "iPhone"
        guard let moonlight = UIStoryboard(name: name, bundle: nil).instantiateInitialViewController() else {
            return
        }
        moonlight.modalPresentationStyle = .fullScreen
        present(moonlight, animated: true)
    }

    // MARK: - Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return hosts.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: "host")
        let host = hosts[indexPath.row]
        cell.backgroundColor = .clear
        cell.selectionStyle = .gray
        cell.textLabel?.text = host.name
        cell.textLabel?.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
        cell.textLabel?.textColor = Sol.ink
        var line = host.os == "mac" ? "Mac" : "Windows PC"
        if host.shared {
            line += " · Shared with you"
        }
        if host.direct {
            line += " · Direct"
        } else if let relay = host.relayName, !relay.isEmpty {
            line += " · Relayed through \(relay)"
        }
        cell.detailTextLabel?.text = line
        cell.detailTextLabel?.font = Sol.mono(12)
        cell.detailTextLabel?.textColor = Sol.muted

        let more = UIButton(type: .system)
        more.setTitle("•••", for: .normal)
        more.titleLabel?.font = Sol.mono(16, .bold)
        more.tintColor = Sol.muted
        more.frame = CGRect(x: 0, y: 0, width: 52, height: 44)
        more.tag = indexPath.row
        more.addTarget(self, action: #selector(hostMenu(_:)), for: .touchUpInside)
        cell.accessoryView = more
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        play(hosts[indexPath.row])
    }

    @objc private func hostMenu(_ sender: UIButton) {
        guard sender.tag < hosts.count else {
            return
        }
        let host = hosts[sender.tag]
        let sheet = UIAlertController(title: host.name, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Play", style: .default) { _ in self.play(host) })
        if !host.shared {
            sheet.addAction(UIAlertAction(title: "Terminal", style: .default) { _ in
                self.navigationController?.pushViewController(TerminalViewController(host: host), animated: true)
            })
            sheet.addAction(UIAlertAction(title: "Lock", style: .default) { _ in self.action(host, "lock") })
            sheet.addAction(UIAlertAction(title: "Sleep", style: .default) { _ in self.action(host, "sleep") })
            sheet.addAction(UIAlertAction(title: "Pair again", style: .default) { _ in
                SolStream.forgetHostKey(host.ip)
                self.play(host)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = sender
        sheet.popoverPresentationController?.sourceRect = sender.bounds
        present(sheet, animated: true)
    }

    private func action(_ host: SolHost, _ name: String) {
        work.async {
            let reply = SolNet.shared.agent("POST", host.ip, "/action", body: ["action": name])
            if !reply.ok {
                DispatchQueue.main.async {
                    self.tell("\(host.name) didn't do that", reply.error ?? "It did not answer.")
                }
            }
        }
    }

    // MARK: - Play

    private func play(_ host: SolHost) {
        if busy != nil {
            return
        }
        cancelled = false
        let alert = UIAlertController(title: host.name, message: "Connecting…", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
            self.cancelled = true
            self.busy = nil
        })
        busy = alert
        present(alert, animated: true)
        let window = view.window

        DispatchQueue.global(qos: .userInitiated).async {
            let failure = self.connect(host, window: window)
            DispatchQueue.main.async {
                guard let failure = failure else {
                    return // the stream screen is up
                }
                let id = self.connectId
                self.connectId = nil
                self.work.async {
                    if let id = id {
                        _ = SolNet.shared.call("POST", "/disconnect", body: ["id": id])
                    }
                }
                if self.cancelled {
                    return
                }
                self.busy = nil
                alert.dismiss(animated: true) {
                    self.tell("Couldn't connect to \(host.name)", failure)
                }
            }
        }
    }

    private func step(_ text: String) {
        DispatchQueue.main.async {
            self.busy?.message = text
        }
    }

    /// Runs off the main thread. nil = the stream screen was pushed; else what went wrong, in plain words.
    private func connect(_ host: SolHost, window: UIWindow?) -> String? {
        let net = SolNet.shared
        let device = UIDevice.current.name

        // 1. The host's streaming ports appear on [::1]
        let forward = net.call("POST", "/connect", body: ["ip": host.ip], timeout: 15)
        guard forward.ok else {
            return forward.error ?? "The network part of Solinear is not ready yet."
        }
        let id = forward.dict["id"] as? Int
        DispatchQueue.main.sync { self.connectId = id }

        // 2. Tell the host who is coming (a guest's first call asks the owner: wait for the answer)
        let session = net.agent("POST", host.ip, "/session", body: ["client": device], timeout: 75)
        if session.status == 403 {
            return session.error ?? "That computer belongs to a different account."
        }
        if cancelled { return "Cancelled." }

        let stream = SolStream(hostKey: host.ip)
        guard stream.wait(forServer: 25) else {
            return "Its streaming part is not answering. Is “Let my other devices stream this PC” on, and Solinear open there?"
        }
        if cancelled { return "Cancelled." }

        // 3. Pair if needed: Moonlight makes up a PIN, the host's agent types it in on the host
        var state = stream.pairState()
        if state == .unreachable {
            return "Its streaming part stopped answering."
        }
        if state == .unpaired {
            step("Pairing…")
            let stop = SolFlag()
            var refused: String?
            let problem = stream.pair { pin in
                DispatchQueue.global(qos: .userInitiated).async {
                    // the server rejects the PIN until Moonlight's request is waiting: keep offering it
                    let end = Date().addingTimeInterval(30)
                    while !stop.isSet && Date() < end {
                        Thread.sleep(forTimeInterval: 0.5)
                        let r = net.agent("POST", host.ip, "/pair", body: ["pin": pin, "name": device], timeout: 10)
                        if r.status == 403 {
                            refused = r.error ?? "That computer belongs to a different account."
                            return
                        }
                        if r.ok && (r.dict["status"] as? Bool) == true {
                            return
                        }
                    }
                }
            }
            stop.set()
            if let problem = problem {
                // don't leave a request that blocks the next try
                _ = net.agent("POST", host.ip, "/cancel", body: [:], timeout: 30)
                return refused ?? "Couldn't pair with that computer: \(problem)"
            }
            state = .paired
        }
        if cancelled { return "Cancelled." }

        // 4. Apple keyboard on this side: Cmd+C copies on a Windows host (keys.rs, as the Mac client does).
        //    The host may restart its streaming server to apply it.
        if !host.shared {
            let keys = net.agent("POST", host.ip, "/keys", body: ["client_os": "mac"], timeout: 30)
            if (keys.dict["restarted"] as? Bool) == true {
                step("Getting the stream ready…")
                guard stream.wait(forServer: 25) else {
                    return "Its streaming part did not come back after a restart."
                }
            }
        } else {
            // a guest's second call applies the guest's limits
            _ = net.agent("POST", host.ip, "/session", body: ["client": device], timeout: 30)
        }
        if cancelled { return "Cancelled." }

        // 5. Stream the Desktop
        step("Starting the stream…")
        var why: NSString?
        guard let config = stream.desktopConfig(for: window, error: &why) else {
            return (why as String?) ?? "That computer did not say what it can stream."
        }
        if cancelled { return "Cancelled." }

        DispatchQueue.main.async {
            let alert = self.busy
            self.busy = nil
            let show = {
                let screen = SolStream.streamController(forConfig: config)
                self.navigationController?.pushViewController(screen, animated: true)
            }
            if let alert = alert {
                alert.dismiss(animated: true, completion: show)
            } else {
                show()
            }
        }
        return nil
    }

    private func tell(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

/// A stop flag shared between threads.
final class SolFlag {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}
