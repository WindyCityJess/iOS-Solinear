//
//  SolExtras.swift
//  Solinear for iOS
//
//  Small things around a computer of your own: Peek (one still picture of its screen), its activity log, the
//  Solinear Waker's wake signal, and the notice that a newer build of this app exists.
//  The host calls are in app/CONTRACT.md: GET /peek, GET /activity, the helper's POST /udp.
//

import UIKit

// MARK: - Peek

enum SolPeek {
    /// One still picture of the host's screen (its GET /peek). Blocks: call it off the main thread.
    /// `locked`: the host could not take one (a locked screen or a secure desktop).
    static func fetch(_ ip: String) -> (image: UIImage?, locked: Bool) {
        let r = SolNet.shared.agent("GET", ip, "/peek", timeout: 20)
        let image = (r.dict["image"] as? String)
            .flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            .flatMap { UIImage(data: $0) }
        return (r.ok ? image : nil, r.status == 409)
    }
}

/// "Peek": one still picture of an owned computer's screen, no stream. Refresh fetches a new one.
final class SolPeekViewController: UIViewController {
    private let host: SolHost
    private let picture = UIImageView()
    private let status = Sol.label("", 13, Sol.muted)
    private var busy = false

    init(host: SolHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func sheet(for host: SolHost) -> UIViewController {
        let nav = UINavigationController(rootViewController: SolPeekViewController(host: host))
        nav.modalPresentationStyle = .formSheet
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = host.name + " · " + Sol.s("sol_peek")
        view.backgroundColor = .black
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(load))
        picture.contentMode = .scaleAspectFit
        picture.translatesAutoresizingMaskIntoConstraints = false
        status.numberOfLines = 0
        status.textAlignment = .center
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(picture)
        view.addSubview(status)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            picture.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            picture.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            picture.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            status.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12),
        ])
        load()
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func load() {
        if busy {
            return
        }
        busy = true
        navigationItem.rightBarButtonItem?.isEnabled = false
        status.text = Sol.s("sol_peek_loading")
        let ip = host.ip
        DispatchQueue.global(qos: .userInitiated).async {
            let got = SolPeek.fetch(ip)
            DispatchQueue.main.async {
                self.busy = false
                self.navigationItem.rightBarButtonItem?.isEnabled = true
                if let image = got.image {
                    self.picture.image = image
                    let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                    self.status.text = Sol.s("sol_peek_taken", time)
                } else {
                    self.status.text = Sol.s(got.locked ? "sol_peek_locked" : "sol_peek_failed")
                }
            }
        }
    }
}

// MARK: - Activity log

/// "Activity": the last 50 things that happened on an owned computer (its GET /activity), newest first.
final class SolActivityViewController: UITableViewController {
    private let host: SolHost
    private var rows: [(who: String, what: String, when: String)] = []
    private var note: String? = Sol.s("sol_activity_loading")

    init(host: SolHost) {
        self.host = host
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func sheet(for host: SolHost) -> UIViewController {
        let nav = UINavigationController(rootViewController: SolActivityViewController(host: host))
        nav.modalPresentationStyle = .formSheet
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = host.name + " · " + Sol.s("sol_activity")
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(load))
        tableView.allowsSelection = false
        load()
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func load() {
        let ip = host.ip
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SolNet.shared.agent("GET", ip, "/activity?limit=50", timeout: 15)
            let list = r.ok ? r.json as? [[String: Any]] : nil
            let ago = RelativeDateTimeFormatter()
            let now = Date()
            let rows = (list ?? []).prefix(50).map { o -> (who: String, what: String, when: String) in
                let kind = o["kind"] as? String ?? ""
                let key = "sol_activity_" + kind
                let label = Sol.s(key)
                let detail = o["detail"] as? String ?? ""
                let what = (label == key ? kind : label) + (detail.isEmpty ? "" : " · " + detail)
                let t = (o["t"] as? NSNumber)?.doubleValue ?? 0
                let when = t > 0 ? ago.localizedString(for: Date(timeIntervalSince1970: t / 1000), relativeTo: now) : ""
                return (o["who"] as? String ?? "", what, when)
            }
            DispatchQueue.main.async {
                self.rows = Array(rows)
                self.note = list == nil ? Sol.s("sol_activity_failed") : rows.isEmpty ? Sol.s("sol_activity_empty") : nil
                self.tableView.reloadData()
            }
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return note != nil ? 1 : rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.textColor = .secondaryLabel
        if let note = note {
            cell.textLabel?.text = note
            cell.textLabel?.textColor = .secondaryLabel
        } else {
            let row = rows[indexPath.row]
            cell.textLabel?.text = row.who.isEmpty ? row.what : row.who
            cell.detailTextLabel?.text = (row.who.isEmpty ? [row.when] : [row.what, row.when]).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return cell
    }
}

// MARK: - Wake

/// Waking a sleeping computer through a Solinear Waker at home (waker/ in the repo): a small device on the
/// tailnet, named solinear-waker…, that sends Wake-on-LAN on the home network when asked on UDP 9.
enum SolWake {
    static let waker = "solinear-waker"

    private static func key(_ ip: String) -> String { return "sol.wake." + ip }

    /// Kept while the computer is up (its /info "macs"), to wake it once it sleeps.
    static func remember(ip: String, name: String, os: String, macs: [String]) {
        UserDefaults.standard.set(["name": name, "os": os, "macs": macs], forKey: key(ip))
    }

    static func saved(_ ip: String) -> (name: String, os: String, macs: [String])? {
        guard let d = UserDefaults.standard.dictionary(forKey: key(ip)), let macs = d["macs"] as? [String], !macs.isEmpty else {
            return nil
        }
        return (d["name"] as? String ?? ip, d["os"] as? String ?? "", macs)
    }

    static func isWaker(_ peer: [String: Any]) -> Bool {
        return (peer["name"] as? String ?? "").hasPrefix(waker)
    }

    /// Every online waker sends Wake-on-LAN for each of the computer's network cards; then up to 2 minutes for it
    /// to answer. Blocks. The words to show, and whether it woke.
    static func wakeAndWait(_ host: SolHost) -> (text: String, awake: Bool) {
        let net = SolNet.shared
        let macs = saved(host.ip)?.macs ?? []
        let peers = net.call("GET", "/status", timeout: 6).dict["peers"] as? [[String: Any]] ?? []
        var sent = 0
        for peer in peers where (peer["online"] as? Bool) == true && isWaker(peer) {
            guard let ip = peer["ip"] as? String, !ip.isEmpty else {
                continue
            }
            for mac in macs {
                let data = ("wake " + mac + " " + host.name).trimmingCharacters(in: .whitespaces)
                let r = net.call("POST", "/udp", body: ["ip": ip, "port": 9, "data": String(data.prefix(500))], timeout: 25)
                let reply = r.dict["reply"] as? String ?? ""
                if reply == "ok" || reply == "busy" {
                    sent += 1
                }
            }
        }
        if sent == 0 {
            return (Sol.s("sol_waker_silent"), false)
        }
        let end = Date().addingTimeInterval(120)
        while Date() < end {
            Thread.sleep(forTimeInterval: 3)
            if net.agent("GET", host.ip, "/info", timeout: 3).ok {
                return (Sol.s("sol_awake", host.name), true)
            }
        }
        return (Sol.s("sol_wake_timeout", host.name), false)
    }
}

// MARK: - A newer build

/// This app can't replace itself (it is signed and installed by hand), so it only says when a newer build is on
/// the fork's Releases page. A release counts when its tag starts with "ios-" and its title says "build N";
/// N is the build number the app was made with (CFBundleVersion, the CI run number).
enum SolUpdate {
    private static let releases = "https://api.github.com/repos/WindyCityJess/iOS-Solinear/releases?per_page=30"

    struct Offer {
        let build: Int
        let page: URL
    }

    static var build: Int {
        return Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    private static func buildNumber(_ title: String) -> Int? {
        guard let at = title.range(of: "build ", options: [.caseInsensitive, .backwards]) else {
            return nil
        }
        return Int(title[at.upperBound...].prefix { $0.isNumber })
    }

    /// Asks GitHub. `done` runs on the main thread: the newest build above this one (nil: none), and whether
    /// the question failed.
    static func check(_ done: @escaping (_ offer: Offer?, _ failed: Bool) -> Void) {
        guard let url = URL(string: releases) else {
            done(nil, true)
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Solinear-iOS", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let list = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]
            var best: Offer?
            for r in list ?? [] {
                guard (r["tag_name"] as? String ?? "").hasPrefix("ios-"), (r["draft"] as? Bool) != true,
                      let n = SolUpdate.buildNumber(r["name"] as? String ?? ""), n > SolUpdate.build, n > (best?.build ?? 0),
                      let page = URL(string: r["html_url"] as? String ?? ""), page.scheme == "https", page.host == "github.com" else {
                    continue
                }
                best = Offer(build: n, page: page)
            }
            DispatchQueue.main.async { done(best, !ok || list == nil) }
        }.resume()
    }
}
