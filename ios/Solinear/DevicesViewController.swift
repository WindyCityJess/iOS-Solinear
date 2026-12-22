//
//  DevicesViewController.swift
//  Solinear for iOS
//
//  The first screen: the kicker and "Play" heading, the
//  account line, a glass card per computer (its wallpaper, address and name on frosted chips, pills, the red Play
//  button), and over the page's end a status strip and the Devices / Settings tab bar.
//  Tapping a card connects: forward, session, pair if needed, keys, stream (see connect below).
//

import UIKit
import SafariServices

@objc(SolDevicesViewController)
final class DevicesViewController: UIViewController {
    private let scroll = UIScrollView()
    private let page = UIStackView()
    private let header = Sol.label(Sol.s("sol_starting"), 13, Sol.muted)
    private let signInButton = Sol.primaryButton(Sol.s("sol_sign_in"))
    private let emptyText = Sol.label("", 13, Sol.muted)
    private let emptyButton = Sol.outlineButton(Sol.s("sol_refresh"))
    private let empty = UIStackView()
    private let cards = UIStackView()
    private let codeButton = Sol.outlineButton(Sol.s("sol_code_title"))
    private let webButton = Sol.outlineButton(Sol.s("sol_web_title"))
    private let statusBar = UIView()
    private let statusLine = Sol.label("", 13, Sol.text)
    private let statusAct = UIButton(type: .system)
    private let tabs = SolTabBar(selected: 0)

    private let work = DispatchQueue(label: "solinear.devices")
    private var timer: Timer?
    private var signInPage: SFSafariViewController?
    private var signInTimer: Timer?
    private var refreshing = false
    private var status: SolStatus?
    private var hosts: [SolHost] = []
    private var seenHost = false
    private var conns: [String: (direct: Bool, relay: String, ms: Int)] = [:]
    private var pinging = Set<String>()
    private var connectId: Int?
    private var lastHost: SolHost?
    private var working = false
    private var cancelled = SolFlag()
    private var shownSize = CGSize.zero
    // the layout template in use (SolLayout) and the constraints it sets
    private var layout = SolLayout.phoneUpright
    private var pageWidth: NSLayoutConstraint!
    private var pageTop: NSLayoutConstraint!
    private var pageBottom: NSLayoutConstraint!
    private var dockLeading: NSLayoutConstraint!
    private var dockTrailing: NSLayoutConstraint!
    private var dockBottom: NSLayoutConstraint!

    // the strip's braille spinner (like .spin on the desktop)
    private static let spin = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇"]
    private var busyText: String?
    private var spinFrame = 0
    private var spinTimer: Timer?
    private var onStatusAct: (() -> Void)?

    // MARK: - Screen

    override func viewDidLoad() {
        super.viewDidLoad()
        Sol.applyTheme()
        let backdrop = SolBackdrop(frame: view.bounds)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        // the page
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        page.axis = .vertical
        page.alignment = .fill
        page.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(page)

        let refresh = UIButton(type: .system)
        refresh.setTitle("↻", for: .normal)
        refresh.titleLabel?.font = Sol.sans(22)
        refresh.tintColor = Sol.text
        refresh.accessibilityLabel = Sol.s("sol_refresh")
        refresh.addTarget(self, action: #selector(refreshTapped), for: .touchUpInside)
        let top = UIStackView(arrangedSubviews: [Sol.kicker(Sol.s("sol_kicker_devices")), refresh])
        top.axis = .horizontal
        top.alignment = .center
        page.addArrangedSubview(top)
        page.addArrangedSubview(Sol.heading(Sol.s("sol_play")))

        header.numberOfLines = 0
        page.setCustomSpacing(4, after: page.arrangedSubviews.last!)
        page.addArrangedSubview(header)
        page.setCustomSpacing(14, after: header)

        signInButton.isHidden = true
        signInButton.addTarget(self, action: #selector(signIn), for: .touchUpInside)
        let signInRow = UIStackView(arrangedSubviews: [signInButton, UIView()])
        signInRow.axis = .horizontal
        page.addArrangedSubview(signInRow)

        emptyText.numberOfLines = 0
        emptyButton.addTarget(self, action: #selector(emptyTapped), for: .touchUpInside)
        let emptyRow = UIStackView(arrangedSubviews: [emptyButton, UIView()])
        emptyRow.axis = .horizontal
        empty.axis = .vertical
        empty.spacing = 12
        empty.addArrangedSubview(emptyText)
        empty.addArrangedSubview(emptyRow)
        empty.isHidden = true
        page.setCustomSpacing(14, after: signInRow)
        page.addArrangedSubview(empty)

        cards.axis = .vertical
        cards.spacing = 12
        page.addArrangedSubview(cards)

        // a friend's PC: its code and password, or their invite (hidden until signed in)
        codeButton.isHidden = true
        codeButton.addTarget(self, action: #selector(codeTapped), for: .touchUpInside)
        // web pages of tailnet devices with no screen to stream, such as a NAS (SolWeb)
        webButton.isHidden = true
        webButton.addTarget(self, action: #selector(webTapped), for: .touchUpInside)
        let codeRow = UIStackView(arrangedSubviews: [codeButton, webButton, UIView()])
        codeRow.axis = .horizontal
        codeRow.spacing = 10
        page.setCustomSpacing(16, after: cards)
        page.addArrangedSubview(codeRow)

        // the status strip and the tab bar stay put over the page's end
        statusBar.backgroundColor = Sol.surface
        statusBar.layer.cornerRadius = 14
        statusBar.layer.borderWidth = 1
        statusBar.isHidden = true
        statusLine.numberOfLines = 0
        statusAct.titleLabel?.font = Sol.bold(13)
        statusAct.tintColor = Sol.text
        statusAct.addTarget(self, action: #selector(statusActTapped), for: .touchUpInside)
        statusAct.setContentHuggingPriority(.required, for: .horizontal)
        statusAct.setContentCompressionResistancePriority(.required, for: .horizontal)
        let statusRow = UIStackView(arrangedSubviews: [statusLine, statusAct])
        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusRow.spacing = 8
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(statusRow)
        statusBar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(statusBarTapped)))

        tabs.onPick = { [weak self] index in
            if index == 1 {
                self?.navigationController?.pushViewController(SolSettingsViewController(), animated: false) // a tab, not a new page: no slide
            }
        }
        let dock = UIStackView(arrangedSubviews: [statusBar, tabs])
        dock.axis = .vertical
        dock.spacing = 8
        dock.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dock)

        let safe = view.safeAreaLayoutGuide
        pageTop = page.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor)
        pageBottom = page.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor) // the strip and the tab bar float over the end
        pageWidth = page.widthAnchor.constraint(equalToConstant: 300)
        dockLeading = dock.leadingAnchor.constraint(equalTo: safe.leadingAnchor)
        dockTrailing = dock.trailingAnchor.constraint(equalTo: safe.trailingAnchor)
        dockBottom = dock.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            // the page: centred, as wide and with the margins the layout template says (applyLayout)
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            page.centerXAnchor.constraint(equalTo: scroll.contentLayoutGuide.centerXAnchor),
            pageTop, pageBottom, pageWidth,
            refresh.widthAnchor.constraint(equalToConstant: 44),
            refresh.heightAnchor.constraint(equalToConstant: 44),
            emptyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            codeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            webButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            statusRow.topAnchor.constraint(equalTo: statusBar.topAnchor, constant: 10),
            statusRow.bottomAnchor.constraint(equalTo: statusBar.bottomAnchor, constant: -10),
            statusRow.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 14),
            statusRow.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -12),
            statusAct.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            dockLeading, dockTrailing, dockBottom,
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.didBecomeActiveNotification, object: nil)
        paintBorders()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        paintBorders()
    }

    private func paintBorders() {
        statusBar.layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // the space changed (turning, split view): pick the layout template for it and lay the cards out again
        if view.bounds.size != shownSize {
            shownSize = view.bounds.size
            applyLayout()
            render()
        }
    }

    private func applyLayout() {
        layout = SolLayout.current(for: view)
        let room = view.safeAreaLayoutGuide.layoutFrame.width
        let wide = layout.pageMaxWidth > 0 ? min(room, layout.pageMaxWidth) : room
        pageWidth.constant = max(200, wide - 2 * layout.pageMargin)
        pageTop.constant = layout.pageMargin
        pageBottom.constant = -layout.pageEndRoom
        dockLeading.constant = layout.dockMargin
        dockTrailing.constant = -layout.dockMargin
        dockBottom.constant = -layout.dockMargin
        cards.spacing = layout.cardGap
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        tabs.select(0)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        // Back from a stream: stop forwarding to that host
        if let id = connectId, !working {
            connectId = nil
            work.async { _ = SolNet.shared.call("POST", "/disconnect", body: ["id": id]) }
        }
        // ...unless the stream closed only to switch screens: do that, then connect to the same computer again
        if let again = SolStreamSession.restart, let host = lastHost, !working {
            SolStreamSession.restart = nil
            working = true
            setBusy(SolStreamSession.restartText ?? Sol.s("sol_sc_switching"))
            DispatchQueue.global(qos: .userInitiated).async {
                let problem = again()
                DispatchQueue.main.async {
                    self.working = false
                    self.setBusy(nil)
                    if let problem = problem {
                        self.showResult(problem)
                    }
                    self.connect(host) // reconnect either way, so a failed switch doesn't leave you with no stream
                }
            }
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
        if view.window != nil {
            refresh() // e.g. back from the browser after signing in
        }
    }

    @objc private func refreshTapped() {
        if working {
            return
        }
        header.text = Sol.s("sol_refreshing")
        refresh()
    }

    @objc private func emptyTapped() {
        if seenHost {
            refreshTapped()
        } else {
            // "Send download link": the share sheet with where to get Solinear for the PC or Mac
            let sheet = UIActivityViewController(activityItems: ["https://github.com/v7ren/solinear/releases/latest"], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = emptyButton
            sheet.popoverPresentationController?.sourceRect = emptyButton.bounds
            present(sheet, animated: true)
        }
    }

    // MARK: - The account and its computers

    private func refresh() {
        if refreshing {
            return
        }
        refreshing = true
        work.async {
            let failed = SolNet.shared.start() != nil
            var status: SolStatus?
            var hosts: [SolHost] = []
            if !failed {
                let reply = SolNet.shared.call("GET", "/status", timeout: 6)
                if reply.ok {
                    let s = SolStatus(reply)
                    status = s
                    if s.state == "Running" {
                        hosts = self.findHosts(s)
                    }
                }
            }
            DispatchQueue.main.async {
                self.refreshing = false
                let changed = self.signature(hosts) != self.signature(self.hosts) || self.status?.state != status?.state
                self.status = status
                self.hosts = hosts
                if !hosts.isEmpty {
                    self.seenHost = true
                }
                self.show(netFailed: failed)
                if changed {
                    self.render()
                }
                for host in hosts where !host.asleep {
                    self.ping(host)
                    self.fetchWallpaper(host)
                }
            }
        }
    }

    private func signature(_ hosts: [SolHost]) -> String {
        return hosts.map { "\($0.ip)|\($0.name)|\($0.os)|\($0.shared)|\($0.wallpaper)|\($0.asleep)|\($0.wakeable)" }.joined(separator: ";")
    }

    /// The online computers whose Solinear agent answers: the ones that can be streamed. Your own first, then shared ones.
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
            let d = info.dict
            var host = SolHost(name: d["name"] as? String ?? peer["name"] as? String ?? ip,
                               ip: ip,
                               os: d["os"] as? String ?? peer["os"] as? String ?? "",
                               direct: peer["direct"] as? Bool ?? false,
                               relayName: peer["relay_name"] as? String,
                               shared: peer["shared"] as? Bool ?? false,
                               owner: peer["owner"] as? String ?? "",
                               aiControl: d["ai_control"] as? Bool ?? false,
                               sleepOk: (d["sleep"] as? Int ?? 0) == 1,
                               wallpaper: d["wallpaper"] as? String ?? "")
            host.input = (d["input"] as? Int ?? 0) == 1
            host.agents = (d["agents"] as? [[String: Any]] ?? []).compactMap { a in
                (a["id"] as? String).map { (id: $0, label: a["label"] as? String ?? $0) }
            }
            if !host.shared, let macs = d["macs"] as? [String], !macs.isEmpty {
                SolWake.remember(ip: ip, name: host.name, os: host.os, macs: macs) // to wake it once it sleeps
            }
            lock.lock()
            found[i] = host
            lock.unlock()
        }
        let all = found.compactMap { $0 }
        // your own computers that were seen before and don't answer now are asleep: Tailscale still calls a
        // computer online for minutes after it sleeps
        let waker = online.contains { SolWake.isWaker($0) }
        var asleep: [SolHost] = []
        for peer in status.peers {
            let ip = peer["ip"] as? String ?? ""
            if ip.isEmpty || SolWake.isWaker(peer) || (peer["shared"] as? Bool) == true || all.contains(where: { $0.ip == ip }) {
                continue
            }
            guard let saved = SolWake.saved(ip) else {
                continue
            }
            var host = SolHost(name: saved.name, ip: ip, os: saved.os, direct: false, relayName: nil, shared: false, owner: "",
                               aiControl: false, sleepOk: false, wallpaper: SolWallpapers.id(ip) ?? "")
            host.asleep = true
            host.wakeable = waker
            asleep.append(host)
        }
        return all.filter { !$0.shared } + asleep + all.filter { $0.shared }
    }

    private func show(netFailed: Bool) {
        let state = status?.state ?? "Starting"
        signInButton.isHidden = state != "NeedsLogin"
        codeButton.isHidden = state != "Running"
        webButton.isHidden = state != "Running"
        if netFailed {
            header.text = Sol.s("sol_net_fail")
        } else if state == "NeedsLogin" {
            header.text = Sol.s("sol_sign_in_to_see")
        } else if state != "Running" {
            header.text = Sol.s("sol_starting")
        } else {
            header.text = Sol.s("sol_signed_in_as", status?.login ?? "")
        }
        if state == "Running" {
            checkForNewerBuild()
        }
        let none = state == "Running" && hosts.isEmpty
        empty.isHidden = !none
        if none {
            emptyText.text = Sol.s(seenHost ? "sol_empty_off" : "sol_empty_new")
            emptyButton.setTitle(Sol.s(seenHost ? "sol_refresh" : "sol_send_link"), for: .normal)
        }
    }

    @objc private func signIn() {
        signInButton.isEnabled = false
        work.async {
            let reply = SolNet.shared.call("POST", "/login", body: [:], timeout: 15)
            let link = (reply.dict["auth_url"] as? String).flatMap { URL(string: $0) }
            DispatchQueue.main.async {
                self.signInButton.isEnabled = true
                if let link = link, link.scheme == "https" {
                    self.openSignIn(link)
                } else if reply.ok {
                    self.refresh() // already signed in
                } else {
                    self.showResult(Sol.s("sol_signin_fail"))
                }
            }
        }
    }

    /// The sign-in page inside the app. In the browser app instead, iOS stops this app, and the network node in
    /// it, while you sign in, so the node never hears that the sign-in went through.
    private func openSignIn(_ link: URL) {
        let page = SFSafariViewController(url: link)
        page.modalPresentationStyle = .pageSheet
        signInPage = page
        present(page, animated: true)
        signInTimer?.invalidate()
        signInTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard let self = self, let page = self.signInPage, page.presentingViewController != nil else {
                t.invalidate() // closed by hand
                self?.signInPage = nil
                self?.refresh()
                return
            }
            self.work.async {
                let reply = SolNet.shared.call("GET", "/status", timeout: 6)
                let running = reply.ok && SolStatus(reply).state == "Running"
                DispatchQueue.main.async {
                    if running, self.signInPage === page {
                        t.invalidate()
                        self.signInPage = nil
                        page.dismiss(animated: true) { self.refresh() }
                    }
                }
            }
        }
    }

    // MARK: - Connection line and wallpapers

    /// One /ping per online host per refresh, off the refresh queue; the card shows the answer when it lands.
    private func ping(_ host: SolHost) {
        if pinging.contains(host.ip) {
            return
        }
        pinging.insert(host.ip)
        DispatchQueue.global(qos: .utility).async {
            let r = SolNet.shared.call("GET", "/ping?ip=\(host.ip)", timeout: 7)
            DispatchQueue.main.async {
                self.pinging.remove(host.ip)
                guard r.ok, let ms = r.dict["ms"] as? Double else {
                    return
                }
                let new = (direct: r.dict["direct"] as? Bool ?? false, relay: r.dict["relay_name"] as? String ?? "", ms: Int(ms.rounded()))
                let old = self.conns[host.ip]
                self.conns[host.ip] = new
                if old == nil || old!.direct != new.direct || old!.relay != new.relay || abs(old!.ms - new.ms) >= 5 {
                    self.render()
                }
            }
        }
    }

    /// "Direct · 14 ms" / "Relayed through Hong Kong · 180 ms"; nil while the path is unknown.
    private func connLine(_ host: SolHost) -> String? {
        let c = conns[host.ip]
        let direct = c?.direct ?? host.direct
        let relay = (c?.relay.isEmpty == false ? c!.relay : host.relayName) ?? ""
        let path: String? = direct ? Sol.s("sol_direct") : !relay.isEmpty ? Sol.s("sol_relayed_via", relay) : c != nil ? Sol.s("sol_relayed") : nil
        if let path = path, let c = c {
            return path + " · " + Sol.s("sol_ms", c.ms)
        }
        return path
    }

    private func subtitle(_ host: SolHost) -> String? {
        if host.shared {
            let by = Sol.s("sol_shared_by", host.owner)
            return connLine(host).map { by + " · " + $0 } ?? by
        }
        return connLine(host)
    }

    /// A PC's own wallpaper (never a shared PC's) is fetched when its id changes and kept (SolWallpapers).
    private func fetchWallpaper(_ host: SolHost) {
        if host.shared || host.wallpaper.isEmpty || SolWallpapers.id(host.ip) == host.wallpaper || SolWallpapers.busy.contains(host.ip) {
            return
        }
        SolWallpapers.busy.insert(host.ip)
        DispatchQueue.global(qos: .utility).async {
            let r = SolNet.shared.raw("/peer/\(host.ip)/agent/wallpaper", timeout: 15)
            DispatchQueue.main.async {
                SolWallpapers.busy.remove(host.ip)
                if r.status == 200, UIImage(data: r.data) != nil {
                    SolWallpapers.save(host.ip, id: host.wallpaper, jpeg: r.data)
                    self.render()
                }
            }
        }
    }

    // MARK: - Cards

    /// The cards: as many columns as fit (one on a phone held upright).
    private func render() {
        cards.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let cols = layout.columns(for: view.safeAreaLayoutGuide.layoutFrame.width)
        var row: UIStackView?
        var inRow = 0
        var sharedHeaderShown = false
        func closeRow() {
            // a last row that is not full keeps its cards at column width
            if let row = row {
                for _ in inRow..<cols {
                    row.addArrangedSubview(UIView())
                }
            }
            row = nil
            inRow = 0
        }
        for (i, host) in hosts.enumerated() {
            if host.shared && !sharedHeaderShown {
                sharedHeaderShown = true
                closeRow()
                let title = Sol.label(Sol.s("sol_shared_with_you"), 16, Sol.text, bold: true)
                let holder = UIView()
                title.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(title)
                NSLayoutConstraint.activate([
                    title.topAnchor.constraint(equalTo: holder.topAnchor, constant: 12),
                    title.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                    title.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 4),
                    title.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                ])
                cards.addArrangedSubview(holder)
            }
            if row == nil || inRow == cols {
                closeRow()
                let r = UIStackView()
                r.axis = .horizontal
                r.spacing = layout.cardGap
                r.distribution = .fillEqually
                r.alignment = .top
                cards.addArrangedSubview(r)
                row = r
            }
            row?.addArrangedSubview(card(host, index: i))
            inRow += 1
        }
        closeRow()
    }

    private func card(_ host: SolHost, index: Int) -> UIView {
        let card = SolGlass(radius: 18)
        let col = UIStackView()
        col.axis = .vertical
        col.spacing = 8
        col.translatesAutoresizingMaskIntoConstraints = false
        card.content.addSubview(col)
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            col.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            col.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            col.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
        ])
        col.addArrangedSubview(screen(host))

        let name = Sol.label(host.name, 16, Sol.text, bold: true)
        name.lineBreakMode = .byTruncatingTail
        let pills = UIStackView()
        pills.axis = .horizontal
        pills.spacing = 6
        let os = host.os.lowercased()
        let osTag = os.hasPrefix("win") ? "Windows" : (os.hasPrefix("mac") || os.hasPrefix("darwin")) ? "Mac" : host.os
        if !osTag.isEmpty {
            let p = Sol.tag(osTag)
            p.setContentCompressionResistancePriority(.required, for: .horizontal)
            pills.addArrangedSubview(p)
        }
        if host.asleep {
            pills.addArrangedSubview(Sol.tag(Sol.s("sol_asleep")))
        } else if let sub = subtitle(host) {
            // the green dot: this PC answers
            let p = Sol.tag("")
            let text = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: Sol.green])
            text.append(NSAttributedString(string: sub))
            p.label.attributedText = text
            pills.addArrangedSubview(p)
        }
        pills.addArrangedSubview(UIView())
        let words = UIStackView(arrangedSubviews: [name, pills])
        words.axis = .vertical
        words.spacing = 4

        let more = UIButton(type: .system)
        more.setTitle("⋮", for: .normal)
        more.titleLabel?.font = Sol.sans(20)
        more.tintColor = Sol.muted
        more.accessibilityLabel = Sol.s("sol_more")
        more.tag = index
        more.addTarget(self, action: #selector(moreTapped(_:)), for: .touchUpInside)

        let play = SolPlayButton()
        play.accessibilityLabel = Sol.s("sol_play_pc", host.name)
        play.tag = index
        play.addTarget(self, action: #selector(playTapped(_:)), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [words, more, play])
        if host.asleep {
            // no menu and no Play: Wake, when a Solinear Waker is online to do it
            more.isHidden = true
            play.isHidden = true
            if host.wakeable {
                let wake = Sol.outlineButton(Sol.s("sol_wake"))
                wake.tag = index
                wake.addTarget(self, action: #selector(playTapped(_:)), for: .touchUpInside)
                wake.setContentCompressionResistancePriority(.required, for: .horizontal)
                wake.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                row.addArrangedSubview(wake)
            }
            card.alpha = 0.8
        }
        row.axis = .horizontal
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        NSLayoutConstraint.activate([
            more.widthAnchor.constraint(equalToConstant: 44),
            more.heightAnchor.constraint(equalToConstant: 48),
            play.widthAnchor.constraint(equalToConstant: 44),
            play.heightAnchor.constraint(equalToConstant: 44),
        ])
        col.addArrangedSubview(row)

        let tap = UITapGestureRecognizer(target: self, action: #selector(cardTapped(_:)))
        card.tag = index
        card.addGestureRecognizer(tap)
        if !host.shared && !host.asleep {
            card.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(cardHeld(_:))))
        }
        return card
    }

    /// The card's picture: the PC's own wallpaper (never a shared PC's), else plain glass; its address and name on frosted chips.
    private func screen(_ host: SolHost) -> UIView {
        let s = UIView()
        s.layer.cornerRadius = 11
        s.layer.masksToBounds = true
        s.heightAnchor.constraint(equalTo: s.widthAnchor, multiplier: 9.0 / 16.0).isActive = true
        let picture = host.shared ? nil : SolWallpapers.image(host.ip)
        if let picture = picture {
            let img = UIImageView(image: picture)
            img.contentMode = .scaleAspectFill
            img.frame = s.bounds
            img.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            s.addSubview(img)
        } else {
            s.backgroundColor = Sol.pressed
            s.layer.borderWidth = 1
            s.layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
        }
        let ip = chip(host.ip, 12, onPicture: picture != nil)
        let name = chip(host.name, 13, onPicture: picture != nil)
        for c in [ip, name] {
            c.translatesAutoresizingMaskIntoConstraints = false
            s.addSubview(c)
        }
        NSLayoutConstraint.activate([
            ip.topAnchor.constraint(equalTo: s.topAnchor, constant: 8),
            ip.leadingAnchor.constraint(equalTo: s.leadingAnchor, constant: 8),
            ip.trailingAnchor.constraint(lessThanOrEqualTo: s.trailingAnchor, constant: -8),
            name.bottomAnchor.constraint(equalTo: s.bottomAnchor, constant: -8),
            name.trailingAnchor.constraint(equalTo: s.trailingAnchor, constant: -8),
            name.leadingAnchor.constraint(greaterThanOrEqualTo: s.leadingAnchor, constant: 8),
        ])
        return s
    }

    private func chip(_ text: String, _ size: CGFloat, onPicture: Bool) -> UIView {
        let t = UILabel()
        t.text = text
        t.font = Sol.dots(size)
        t.textColor = onPicture ? .white : Sol.muted
        t.lineBreakMode = .byTruncatingTail
        t.translatesAutoresizingMaskIntoConstraints = false
        let holder: UIView
        let inside: UIView
        if onPicture {
            // frosted: blurs the wallpaper under it
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
            blur.layer.cornerRadius = 6
            blur.layer.masksToBounds = true
            blur.layer.borderWidth = 1
            blur.layer.borderColor = UIColor(hex: 0x33FFFFFF).cgColor
            holder = blur
            inside = blur.contentView
        } else {
            holder = UIView()
            inside = holder
        }
        inside.addSubview(t)
        NSLayoutConstraint.activate([
            t.topAnchor.constraint(equalTo: inside.topAnchor, constant: 1),
            t.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -2),
            t.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 8),
            t.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -8),
        ])
        return holder
    }

    @objc private func cardTapped(_ g: UITapGestureRecognizer) {
        if let i = g.view?.tag, i < hosts.count {
            open(hosts[i])
        }
    }

    /// Play, or for a sleeping computer: wake it.
    private func open(_ host: SolHost) {
        if !host.asleep {
            offerScreens(host)
        } else if host.wakeable {
            wake(host)
        } else if !working {
            showResult(Sol.s("sol_asleep_toast", host.name))
        }
    }

    // MARK: - A computer with more than one screen: which one to show, and single display mode

    /// Before connecting to one of your own computers that has several screens: offer which screen to show and
    /// single display mode (its other screens go dark while connected). Everything else connects straight away.
    private func offerScreens(_ host: SolHost) {
        if working {
            return
        }
        if host.shared || UserDefaults.standard.bool(forKey: "sol.screens_noask_" + host.ip) {
            connect(host)
            return
        }
        working = true
        setBusy(Sol.s("sol_connecting", host.name))
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SolNet.shared.agent("GET", host.ip, "/info", timeout: 5)
            let screens = (r.dict["screens"] as? [[String: Any]] ?? []).filter { !(($0["id"] as? String ?? "").isEmpty) }
            let single = r.dict["single_display"] as? Bool   // nil: that computer can't switch it
            let told = r.dict["screen"] as? String
            DispatchQueue.main.async {
                self.working = false
                self.setBusy(nil)
                if !r.ok || screens.count < 2 {
                    self.connect(host) // one screen, an older host without screen ids, or no answer: nothing to offer
                } else {
                    self.showScreens(host, screens, single: single, told: told)
                }
            }
        }
    }

    private func showScreens(_ host: SolHost, _ screens: [[String: Any]], single: Bool?, told: String?) {
        let prefs = UserDefaults.standard
        // the check mark: the PC's main display by default; another one only after it was picked for this PC
        let ids = screens.map { $0["id"] as? String ?? "" }
        let main = (screens.first(where: { ($0["primary"] as? Bool) == true }) ?? screens[0])["id"] as? String ?? ""
        // a host that reports single display mode also says which screen it streams (none said = its main one)
        var cur: String = single != nil ? (told ?? main) : (prefs.string(forKey: "sol.screen_" + host.ip) ?? main)
        if !ids.contains(cur) {
            cur = main // a screen picked earlier that is unplugged now
        }
        var message = Sol.s("sol_scr_pick")
        if let single = single {
            message += "\n\n" + Sol.s(single ? "sol_scr_single_is_on" : "sol_scr_single_is_off")
        }
        let sheet = UIAlertController(title: Sol.s("sol_scr_title", host.name, screens.count), message: message, preferredStyle: .alert)
        for (i, s) in screens.enumerated() {
            let id = s["id"] as? String ?? ""
            var name = s["name"] as? String ?? Sol.s("sol_sc_screen_n", i + 1)
            if let w = s["w"] as? Int, let h = s["h"] as? Int {
                name += "  (\(w)×\(h))"
            }
            if id == cur {
                name = "✓ " + name
            }
            sheet.addAction(UIAlertAction(title: name, style: .default) { _ in self.pickScreen(host, id, was: cur) })
        }
        if let single = single {
            sheet.addAction(UIAlertAction(title: Sol.s(single ? "sol_scr_single_off" : "sol_scr_single_on"), style: .default) { _ in
                self.setSingle(host, !single)
            })
        }
        sheet.addAction(UIAlertAction(title: Sol.s("sol_scr_noask"), style: .default) { _ in
            prefs.set(true, forKey: "sol.screens_noask_" + host.ip)
            self.connect(host)
        })
        sheet.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    /// Connect on screen `id`; the host's server restarts first when that is not the screen it shows now.
    private func pickScreen(_ host: SolHost, _ id: String, was: String) {
        if id == was {
            UserDefaults.standard.set(id, forKey: "sol.screen_" + host.ip)
            connect(host)
            return
        }
        if working {
            return
        }
        working = true
        setBusy(Sol.s("sol_sc_switching"))
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SolNet.shared.agent("POST", host.ip, "/screen", body: ["id": id], timeout: 30)
            if r.ok {
                UserDefaults.standard.set(id, forKey: "sol.screen_" + host.ip)
                if (r.dict["restarted"] as? Bool) == true {
                    Thread.sleep(forTimeInterval: 1)
                }
            }
            DispatchQueue.main.async {
                self.working = false
                self.setBusy(nil)
                if r.ok {
                    self.connect(host)
                } else {
                    self.showResult(Sol.s("sol_sc_switch_failed", r.error ?? Sol.s("sol_sc_refused")))
                }
            }
        }
    }

    /// Switch single display mode on that computer, then show the choice again with the new state.
    private func setSingle(_ host: SolHost, _ on: Bool) {
        if working {
            return
        }
        working = true
        setBusy(Sol.s(on ? "sol_scr_single_turning_on" : "sol_scr_single_turning_off"))
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SolNet.shared.agent("POST", host.ip, "/display", body: ["single": on], timeout: 30)
            if r.ok && (r.dict["restarted"] as? Bool) == true {
                Thread.sleep(forTimeInterval: 1)
            }
            DispatchQueue.main.async {
                self.working = false
                self.setBusy(nil)
                if r.ok {
                    self.offerScreens(host)
                } else {
                    self.showResult(Sol.s("sol_scr_single_failed", r.error ?? Sol.s("sol_sc_refused")))
                }
            }
        }
    }

    private func wake(_ host: SolHost) {
        if working {
            return
        }
        working = true
        setBusy(Sol.s("sol_waking", host.name))
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SolWake.wakeAndWait(host)
            DispatchQueue.main.async {
                self.working = false
                self.showResult(result.text)
                self.refresh()
            }
        }
    }

    // MARK: - Connect with a code

    @objc private func codeTapped() {
        if working {
            return
        }
        present(SolCodeViewController.sheet { [weak self] ip, name in self?.joined(ip, name, tries: 3) }, animated: true)
    }

    // MARK: - Web pages

    @objc private func webTapped() {
        if working {
            return
        }
        SolWeb.showMenu(from: self, anchor: webButton, peers: status?.peers ?? [])
    }

    /// That PC takes this account as a guest now: its card appears, and connecting is a normal guest connection.
    /// It can take a refresh or two to show up.
    private func joined(_ ip: String, _ name: String, tries: Int) {
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self, !self.working else {
                return // another connection was started meanwhile: leave its status alone
            }
            if let host = self.hosts.first(where: { $0.ip == ip && !$0.asleep }) {
                self.connect(host)
            } else if tries > 1 {
                self.joined(ip, name, tries: tries - 1)
            } else {
                self.showResult(Sol.s("sol_code_joined_later", name.isEmpty ? ip : name))
            }
        }
    }

    // MARK: - A newer build

    private var askedForBuild: Date? {
        get { return UserDefaults.standard.object(forKey: "sol.upd.asked") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "sol.upd.asked") }
    }

    /// Twice a day at most: is a newer build on the Releases page? Each build is offered once here; Settings has
    /// "Check for updates" for later.
    private func checkForNewerBuild() {
        if let last = askedForBuild, Date().timeIntervalSince(last) < 12 * 3600 {
            return
        }
        askedForBuild = Date()
        SolUpdate.check { [weak self] offer, _ in
            guard let self = self, let offer = offer, !self.working, self.statusBar.isHidden,
                  UserDefaults.standard.integer(forKey: "sol.upd.offered") != offer.build else {
                return
            }
            UserDefaults.standard.set(offer.build, forKey: "sol.upd.offered")
            self.showResult(Sol.s("sol_build_ready", offer.build))
            self.statusAct.setTitle(Sol.s("sol_update"), for: .normal)
            self.onStatusAct = { [weak self] in
                self?.setBusy(nil)
                UIApplication.shared.open(offer.page)
            }
        }
    }

    @objc private func cardHeld(_ g: UILongPressGestureRecognizer) {
        if g.state == .began, let v = g.view, v.tag < hosts.count {
            menu(hosts[v.tag], from: v)
        }
    }

    @objc private func playTapped(_ sender: UIControl) {
        if sender.tag < hosts.count {
            open(hosts[sender.tag])
        }
    }

    @objc private func moreTapped(_ sender: UIButton) {
        if sender.tag < hosts.count {
            menu(hosts[sender.tag], from: sender)
        }
    }

    // MARK: - A computer's menu

    private func menu(_ host: SolHost, from source: UIView) {
        let sheet = UIAlertController(title: host.name, message: nil, preferredStyle: .actionSheet)
        if !host.shared {
            sheet.addAction(UIAlertAction(title: Sol.s("sol_files_title"), style: .default) { _ in
                self.present(SolFilesViewController.sheet(for: host), animated: true)
            })
            if host.input {
                sheet.addAction(UIAlertAction(title: Sol.s("sol_use_controller"), style: .default) { _ in
                    self.present(SolControllerViewController(host: host), animated: true)
                })
            }
            if !host.agents.isEmpty {
                sheet.addAction(UIAlertAction(title: Sol.s("sol_do_for_me"), style: .default) { _ in
                    self.present(SolAgentViewController.sheet(for: host) { [weak self] in self?.connect(host) }, animated: true)
                })
            }
            sheet.addAction(UIAlertAction(title: Sol.s("sol_peek"), style: .default) { _ in
                self.present(SolPeekViewController.sheet(for: host), animated: true)
            })
            sheet.addAction(UIAlertAction(title: Sol.s("sol_activity"), style: .default) { _ in
                self.present(SolActivityViewController.sheet(for: host), animated: true)
            })
            sheet.addAction(UIAlertAction(title: "Terminal", style: .default) { _ in
                self.navigationController?.pushViewController(TerminalViewController(host: host), animated: true)
            })
            sheet.addAction(UIAlertAction(title: Sol.s("sol_restart"), style: .default) { _ in
                self.confirm(Sol.s("sol_confirm_restart", host.name)) { self.hostAction(host, "restart") }
            })
            sheet.addAction(UIAlertAction(title: Sol.s("sol_shut_down"), style: .default) { _ in
                self.confirm(Sol.s("sol_confirm_shutdown", host.name)) { self.hostAction(host, "shutdown") }
            })
            if host.sleepOk {
                sheet.addAction(UIAlertAction(title: Sol.s("sol_sleep"), style: .default) { _ in
                    self.confirm(Sol.s("sol_confirm_sleep", host.name)) { self.hostAction(host, "sleep") }
                })
            }
        }
        sheet.addAction(UIAlertAction(title: "Pair again", style: .default) { _ in
            SolStream.forgetHostKey(host.ip)
            self.connect(host)
        })
        sheet.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        present(sheet, animated: true)
    }

    private func confirm(_ message: String, _ yes: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Sol.s("sol_yes"), style: .default) { _ in yes() })
        alert.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        present(alert, animated: true)
    }

    private func hostAction(_ host: SolHost, _ name: String) {
        work.async {
            let reply = SolNet.shared.agent("POST", host.ip, "/action", body: ["action": name])
            if !reply.ok {
                DispatchQueue.main.async {
                    self.showResult(reply.error ?? Sol.s("sol_not_answering", host.name))
                }
            }
        }
    }

    // MARK: - Status strip

    /// In-page status strip with a braille spinner; nil hides it.
    private func setBusy(_ s: String?) {
        busyText = s
        onStatusAct = nil
        statusAct.isHidden = true
        statusBar.isHidden = s == nil
        spinTimer?.invalidate()
        spinTimer = nil
        guard let s = s else {
            return
        }
        statusLine.text = DevicesViewController.spin[spinFrame] + "  " + s
        spinTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, let text = self.busyText else {
                return
            }
            self.spinFrame = (self.spinFrame + 1) % DevicesViewController.spin.count
            self.statusLine.text = DevicesViewController.spin[self.spinFrame] + "  " + text
        }
    }

    /// Cancel on the strip: unlocks the list at once; the worker finds the flag set and drops its result.
    private func showCancel(_ flag: SolFlag) {
        statusAct.setTitle(Sol.s("sol_cancel"), for: .normal)
        statusAct.isHidden = false
        onStatusAct = { [weak self] in
            flag.set()
            self?.working = false
            self?.setBusy(nil)
            self?.dropConnection()
        }
    }

    /// A result that stays on the strip until tapped.
    private func showResult(_ s: String) {
        setBusy(nil)
        statusLine.text = s
        statusAct.setTitle("✕", for: .normal)
        statusAct.isHidden = false
        onStatusAct = { [weak self] in self?.setBusy(nil) }
        statusBar.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: s)
    }

    @objc private func statusActTapped() {
        onStatusAct?()
    }

    @objc private func statusBarTapped() {
        if busyText == nil {
            setBusy(nil) // a result: tap anywhere on it to close
        }
    }

    // MARK: - Connect, pair, stream

    private func dropConnection() {
        if let id = connectId {
            connectId = nil
            work.async { _ = SolNet.shared.call("POST", "/disconnect", body: ["id": id]) }
        }
    }

    private func connect(_ host: SolHost) {
        if working {
            return
        }
        working = true
        let flag = SolFlag()
        cancelled = flag
        setBusy(Sol.s("sol_connecting", host.name))
        showCancel(flag)
        let window = view.window

        DispatchQueue.global(qos: .userInitiated).async {
            let failure = self.run(host, window: window, flag: flag)
            DispatchQueue.main.async {
                if flag.isSet {
                    return // cancelled: the strip is already clear
                }
                self.working = false
                if let failure = failure {
                    self.dropConnection()
                    self.showResult(failure)
                } else {
                    self.setBusy(nil)
                }
            }
        }
    }

    private func step(_ text: String, _ flag: SolFlag) {
        DispatchQueue.main.async {
            if !flag.isSet {
                self.setBusy(text)
                self.showCancel(flag)
            }
        }
    }

    /// Runs off the main thread. nil = the stream screen was pushed; else what went wrong, in plain words.
    private func run(_ host: SolHost, window: UIWindow?, flag: SolFlag) -> String? {
        let net = SolNet.shared
        let device = UIDevice.current.name
        let prefs = UserDefaults.standard

        // 1. The host's streaming ports appear on [::1]
        let forward = net.call("POST", "/connect", body: ["ip": host.ip], timeout: 15)
        guard forward.ok else {
            return Sol.s("sol_connect_fail", host.name)
        }
        let id = forward.dict["id"] as? Int
        DispatchQueue.main.sync { self.connectId = id }

        // 2. Tell the host who is coming and the privacy picks from Settings (a guest's first call asks the owner)
        if host.shared {
            step(Sol.s("sol_ask_owner"), flag)
        }
        let session = net.agent("POST", host.ip, "/session",
                                body: ["client": device, "blackout": prefs.bool(forKey: "sol.privacy_blackout"), "lock": prefs.bool(forKey: "sol.privacy_lock")],
                                timeout: 75)
        if session.status == 403 {
            return host.shared ? Sol.s("sol_owner_denied") : Sol.s("sol_other_account")
        }
        if flag.isSet { return "" }

        let stream = SolStream(hostKey: host.ip)
        guard stream.wait(forServer: 25) else {
            return Sol.s("sol_not_answering", host.name)
        }
        if flag.isSet { return "" }

        // 3. Pair if needed: Moonlight makes up a PIN, the host's agent types it in on the host
        let state = stream.pairState()
        if state == .unreachable {
            return Sol.s("sol_not_answering", host.name)
        }
        if state == .unpaired {
            step(Sol.s("sol_pairing"), flag)
            let stop = SolFlag()
            let refused = SolFlag()
            let problem = stream.pair { pin in
                DispatchQueue.global(qos: .userInitiated).async {
                    // the server rejects the PIN until Moonlight's request is waiting: keep offering it
                    let end = Date().addingTimeInterval(30)
                    while !stop.isSet && Date() < end {
                        Thread.sleep(forTimeInterval: 0.5)
                        let r = net.agent("POST", host.ip, "/pair", body: ["pin": pin, "name": device], timeout: 10)
                        if r.status == 403 {
                            refused.set()
                            return
                        }
                        if r.ok && (r.dict["status"] as? Bool) == true {
                            return
                        }
                    }
                }
            }
            stop.set()
            if problem != nil {
                // don't leave a request that blocks the next try
                _ = net.agent("POST", host.ip, "/cancel", body: [:], timeout: 30)
                return refused.isSet ? Sol.s("sol_other_account") : Sol.s("sol_pair_failed", host.name)
            }
        }
        if flag.isSet { return "" }

        // 4. Apple keyboard on this side: Cmd+C copies on a Windows host (keys.rs, as the Mac client does).
        //    The host may restart its streaming server to apply it.
        if !host.shared {
            step(Sol.s("sol_granting"), flag)
            let keys = net.agent("POST", host.ip, "/keys", body: ["client_os": "mac"], timeout: 30)
            if (keys.dict["restarted"] as? Bool) == true {
                guard stream.wait(forServer: 25) else {
                    return Sol.s("sol_server_no_return", host.name)
                }
            }
        } else {
            // a guest's second call applies the guest's limits
            _ = net.agent("POST", host.ip, "/session", body: ["client": device], timeout: 30)
        }
        if flag.isSet { return "" }

        // 5. Stream the Desktop
        var why: NSString?
        guard let config = stream.desktopConfig(for: window, error: &why) else {
            return Sol.s("sol_no_apps")
        }
        if flag.isSet { return "" }

        DispatchQueue.main.async {
            if flag.isSet {
                return
            }
            SolStreamSession.host = host
            SolStreamSession.restart = nil
            self.lastHost = host
            let screen = SolStream.streamController(forConfig: config)
            self.navigationController?.pushViewController(screen, animated: true)
        }
        return nil
    }
}

/// The red round Play button with a white triangle.
final class SolPlayButton: UIControl {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.7 : 1 }
    }

    override func draw(_ rect: CGRect) {
        Sol.red.setFill()
        UIBezierPath(ovalIn: bounds).fill()
        let u = bounds.width / 44
        let tri = UIBezierPath()
        tri.move(to: CGPoint(x: 18 * u, y: 14 * u))
        tri.addLine(to: CGPoint(x: 31 * u, y: 22 * u))
        tri.addLine(to: CGPoint(x: 18 * u, y: 30 * u))
        tri.close()
        UIColor.white.setFill()
        tri.fill()
    }
}

/// Each own PC's last wallpaper, kept on the phone so the card shows it at once.
enum SolWallpapers {
    static var busy = Set<String>()
    private static var cache: [String: UIImage] = [:]

    private static func file(_ ip: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("wallpapers")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(ip.replacingOccurrences(of: ":", with: "_") + ".jpg")
    }

    static func id(_ ip: String) -> String? {
        guard FileManager.default.fileExists(atPath: file(ip).path) else {
            return nil
        }
        return UserDefaults.standard.string(forKey: "sol.wallpaper." + ip)
    }

    static func image(_ ip: String) -> UIImage? {
        if let hit = cache[ip] {
            return hit
        }
        guard let img = UIImage(contentsOfFile: file(ip).path) else {
            return nil
        }
        cache[ip] = img
        return img
    }

    static func save(_ ip: String, id: String, jpeg: Data) {
        try? jpeg.write(to: file(ip))
        UserDefaults.standard.set(id, forKey: "sol.wallpaper." + ip)
        cache[ip] = UIImage(data: jpeg)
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
