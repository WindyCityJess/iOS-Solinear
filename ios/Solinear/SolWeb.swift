//
//  SolWeb.swift
//  Solinear for iOS
//
//  Web pages of devices on the tailnet that have no screen to stream (a NAS's admin page): the network helper
//  forwards a local port to the device over the tailnet (POST /web, app/CONTRACT.md "Network helper") and a web
//  view shows the page from that port. The pages are kept on this device only.
//

import UIKit
import WebKit

/// One saved page.
struct SolWebPage: Codable, Equatable {
    var name: String
    var ip: String       // the device's tailnet address
    var port: Int
    var secure: Bool     // https
    var path: String     // "/" or deeper
}

enum SolWebPages {
    private static let key = "sol.web.pages"

    static var all: [SolWebPage] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let pages = try? JSONDecoder().decode([SolWebPage].self, from: data) else {
                return []
            }
            return pages
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    /// "https://nas:5001/path", "nas:5001" or "100.64.0.9:5001" -> a page; nil if it names no tailnet device.
    /// A name is one of `peers` (/status); without a scheme it is https.
    static func parse(_ text: String, name: String, peers: [[String: Any]]) -> SolWebPage? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty {
            return nil
        }
        if !s.contains("://") {
            s = "https://" + s
        }
        guard let parts = URLComponents(string: s), let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = parts.host, !host.isEmpty else {
            return nil
        }
        let secure = scheme == "https"
        let port = parts.port ?? (secure ? 443 : 80)
        guard port > 0, port < 65536, let ip = address(of: host, peers: peers) else {
            return nil
        }
        var path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery, !query.isEmpty {
            path += "?" + query
        }
        let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return SolWebPage(name: shown.isEmpty ? host : shown, ip: ip, port: port, secure: secure, path: path)
    }

    /// A tailnet address as typed, or the address of the peer with that name ("nas" or "nas.tailnet.ts.net").
    private static func address(of host: String, peers: [[String: Any]]) -> String? {
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false)
        if numbers.count == 4, numbers.allSatisfy({ part in Int(part).map { $0 >= 0 && $0 <= 255 } ?? false }) {
            return host
        }
        let short = String(host.split(separator: ".").first ?? Substring(host)).lowercased()
        for peer in peers {
            if let name = peer["name"] as? String, name.lowercased() == short, let ip = peer["ip"] as? String, !ip.isEmpty {
                return ip
            }
        }
        return nil
    }
}

/// The Web pages button's menu: open a saved page, add one, remove one.
enum SolWeb {
    static func showMenu(from vc: UIViewController, anchor: UIView, peers: [[String: Any]]) {
        let pages = SolWebPages.all
        let sheet = UIAlertController(title: Sol.s("sol_web_title"), message: pages.isEmpty ? Sol.s("sol_web_intro") : nil,
                                      preferredStyle: .actionSheet)
        for page in pages {
            sheet.addAction(UIAlertAction(title: page.name, style: .default) { _ in
                SolWebViewController.show(page, from: vc)
            })
        }
        sheet.addAction(UIAlertAction(title: Sol.s("sol_web_add"), style: .default) { _ in
            SolWeb.pickDevice(from: vc, anchor: anchor, peers: peers)
        })
        if !pages.isEmpty {
            sheet.addAction(UIAlertAction(title: Sol.s("sol_web_remove"), style: .destructive) { _ in
                SolWeb.remove(from: vc, anchor: anchor)
            })
        }
        sheet.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        SolWeb.place(sheet, at: anchor)
        vc.present(sheet, animated: true)
    }

    private static func place(_ sheet: UIAlertController, at anchor: UIView) {
        sheet.popoverPresentationController?.sourceView = anchor
        sheet.popoverPresentationController?.sourceRect = anchor.bounds
    }

    /// The tailnet's devices by name; the form is filled in for the one picked.
    private static func pickDevice(from vc: UIViewController, anchor: UIView, peers: [[String: Any]]) {
        let named = peers.compactMap { peer -> (name: String, ip: String)? in
            guard let name = peer["name"] as? String, let ip = peer["ip"] as? String, !name.isEmpty, !ip.isEmpty else {
                return nil
            }
            return (name, ip)
        }
        if named.isEmpty {
            SolWeb.form(from: vc, peers: peers, name: "", address: "")
            return
        }
        let sheet = UIAlertController(title: Sol.s("sol_web_pick_device"), message: nil, preferredStyle: .actionSheet)
        for peer in named {
            sheet.addAction(UIAlertAction(title: peer.name, style: .default) { _ in
                SolWeb.form(from: vc, peers: peers, name: peer.name, address: "https://\(peer.name):5001")
            })
        }
        sheet.addAction(UIAlertAction(title: Sol.s("sol_web_other"), style: .default) { _ in
            SolWeb.form(from: vc, peers: peers, name: "", address: "")
        })
        sheet.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        SolWeb.place(sheet, at: anchor)
        vc.present(sheet, animated: true)
    }

    private static func form(from vc: UIViewController, peers: [[String: Any]], name: String, address: String) {
        let alert = UIAlertController(title: Sol.s("sol_web_add"), message: Sol.s("sol_web_form_message"), preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = Sol.s("sol_web_name_hint")
            field.text = name
            field.autocapitalizationType = .words
        }
        alert.addTextField { field in
            field.placeholder = "https://nas:5001"
            field.text = address
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: Sol.s("sol_web_save"), style: .default) { [weak alert] _ in
            let typedName = alert?.textFields?.first?.text ?? ""
            let typedAddress = alert?.textFields?.last?.text ?? ""
            guard let page = SolWebPages.parse(typedAddress, name: typedName, peers: peers) else {
                let sorry = UIAlertController(title: nil, message: Sol.s("sol_web_bad_address"), preferredStyle: .alert)
                sorry.addAction(UIAlertAction(title: Sol.s("sol_ok"), style: .default) { _ in
                    SolWeb.form(from: vc, peers: peers, name: typedName, address: typedAddress)
                })
                vc.present(sorry, animated: true)
                return
            }
            var pages = SolWebPages.all.filter { $0 != page }
            pages.append(page)
            SolWebPages.all = pages
            SolWebViewController.show(page, from: vc)
        })
        vc.present(alert, animated: true)
    }

    private static func remove(from vc: UIViewController, anchor: UIView) {
        let sheet = UIAlertController(title: Sol.s("sol_web_remove"), message: nil, preferredStyle: .actionSheet)
        for page in SolWebPages.all {
            sheet.addAction(UIAlertAction(title: page.name, style: .destructive) { _ in
                SolWebPages.all = SolWebPages.all.filter { $0 != page }
            })
        }
        sheet.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        SolWeb.place(sheet, at: anchor)
        vc.present(sheet, animated: true)
    }
}

/// A saved page, full screen: a slim bar (close, back, the page's name, reload) over the web view.
final class SolWebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let page: SolWebPage
    private var web: WKWebView!
    private let titleLabel = Sol.label("", 14, Sol.text, bold: true)
    private let note = Sol.label("", 13, Sol.muted)
    private var backButton: UIButton!
    private var localPort = 0
    private var committed = false   // a page has been shown: later failures are the page's own business

    static func show(_ page: SolWebPage, from vc: UIViewController) {
        let shown = SolWebViewController(page: page)
        shown.modalPresentationStyle = .fullScreen
        vc.present(shown, animated: true)
    }

    init(page: SolWebPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Sol.bg

        let closeButton = barButton("✕", Sol.s("sol_web_close"), #selector(closeTapped))
        backButton = barButton("‹", Sol.s("sol_web_back"), #selector(backTapped))
        backButton.isEnabled = false
        let reloadButton = barButton("↻", Sol.s("sol_web_reload"), #selector(reloadTapped))
        titleLabel.text = page.name
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = UIStackView(arrangedSubviews: [closeButton, backButton, titleLabel, reloadButton])
        bar.axis = .horizontal
        bar.alignment = .center
        bar.spacing = 4
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = Sol.bg
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)

        note.numberOfLines = 0
        note.textAlignment = .center
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(note)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safe.topAnchor),
            bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -6),
            bar.heightAnchor.constraint(equalToConstant: 44),
            web.topAnchor.constraint(equalTo: bar.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            note.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            note.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 28),
            note.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -28),
        ])
        open()
    }

    private func barButton(_ glyph: String, _ label: String, _ action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(glyph, for: .normal)
        button.titleLabel?.font = Sol.sans(22)
        button.tintColor = Sol.text
        button.accessibilityLabel = label
        button.addTarget(self, action: action, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }

    /// Asks the helper for a local port that forwards to the device, then loads the page from it.
    private func open() {
        let page = self.page
        say(Sol.s("sol_web_opening", page.name))
        DispatchQueue.global(qos: .userInitiated).async {
            var port = 0
            var problem: String?
            if SolNet.shared.start() == nil {
                let reply = SolNet.shared.call("POST", "/web", body: ["ip": page.ip, "port": page.port], timeout: 10)
                port = reply.ok ? (reply.dict["port"] as? Int ?? 0) : 0
                problem = reply.error
            }
            DispatchQueue.main.async {
                guard port > 0, let url = URL(string: "\(page.secure ? "https" : "http")://127.0.0.1:\(port)\(page.path)") else {
                    self.say(problem ?? Sol.s("sol_web_failed", page.name))
                    return
                }
                self.localPort = port
                self.web.load(URLRequest(url: url))
            }
        }
    }

    private func say(_ text: String?) {
        note.text = text
        note.isHidden = text == nil
    }

    @objc private func closeTapped() {
        web.stopLoading()
        dismiss(animated: true)
        DispatchQueue.global(qos: .utility).async {
            _ = SolNet.shared.call("POST", "/web/close", body: [String: Any](), timeout: 4)
        }
    }

    @objc private func backTapped() {
        if web.canGoBack {
            web.goBack()
        }
    }

    @objc private func reloadTapped() {
        if localPort == 0 {
            open() // the first try found no way to the device
        } else if !committed {
            web.load(URLRequest(url: URL(string: "\(page.secure ? "https" : "http")://127.0.0.1:\(localPort)\(page.path)")!))
        } else {
            web.reload()
        }
    }

    // MARK: - The web view

    /// The page is loaded from 127.0.0.1, so its certificate's name can never match. The connection itself runs
    /// inside the tailnet to the device the user picked, so that one certificate is taken as it is; any other
    /// site a page links to is checked as usual.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, space.host == "127.0.0.1",
           localPort > 0, space.port == localPort, let trust = space.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        say(nil)
        backButton.isEnabled = webView.canGoBack
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        committed = true
        say(nil)
        backButton.isEnabled = webView.canGoBack
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled {
            return
        }
        if !committed {
            say(Sol.s("sol_web_failed", page.name) + "\n\n" + error.localizedDescription)
        }
    }

    /// A link that asks for a new window opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
