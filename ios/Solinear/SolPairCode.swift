//
//  SolPairCode.swift
//  Solinear for iOS
//
//  "Connect with a code" (the guest side of a pairing code; app/CONTRACT.md "Guests"): type a friend's PC's
//  9-digit code and its password, or paste their invite. The PC must be shared with this Tailscale account
//  first; an invite's link does that. Same rules as the desktop's pair_connect.
//

import UIKit
import SafariServices

enum SolPairCode {
    static let length = 9
    private static let linkHost = "https://login.tailscale.com/"

    static func digits(_ typed: String) -> String {
        return String(typed.filter { $0.isASCII && $0.isNumber }.prefix(length))
    }

    /// As typed so far, shown like "482 913 076".
    static func format(_ typed: String) -> String {
        let d = Array(digits(typed))
        var out = ""
        for (i, c) in d.enumerated() {
            if i > 0 && i % 3 == 0 {
                out.append(" ")
            }
            out.append(c)
        }
        return out
    }

    private static func linkChar(_ c: Character) -> Bool {
        return c.isASCII && (c.isLetter || c.isNumber || "/-_.~?=&%+".contains(c))
    }

    /// `s` if it is a Tailscale share link (https on login.tailscale.com exactly, any path), else nil. Checked
    /// again right before a link is opened: nothing else from a pasted message may reach the browser.
    static func link(_ s: String?) -> String? {
        guard let s = s, s.hasPrefix(linkHost), s.count > linkHost.count, s.count <= 300,
              s.dropFirst(linkHost.count).allSatisfy(linkChar) else {
            return nil
        }
        return s
    }

    /// The code and the share link (each may be nil) in a pasted invite message, a bare code or a bare link.
    static func invite(_ text: String) -> (code: String?, link: String?) {
        var found: String?
        var from = text.startIndex
        while found == nil, let at = text.range(of: linkHost, range: from..<text.endIndex) {
            var end = at.upperBound
            while end < text.endIndex, linkChar(text[end]) {
                end = text.index(after: end)
            }
            var candidate = String(text[at.lowerBound..<end])
            while let last = candidate.last, ".?&=+-".contains(last) {
                candidate.removeLast()
            }
            found = link(candidate)
            from = at.upperBound
        }
        // the code: 9 digits on one line, spaces allowed, outside any link (a link's id, "1." and "2." are not it)
        var code: String?
        let notCode = CharacterSet(charactersIn: "0123456789 ").inverted
        for line in text.components(separatedBy: .newlines) {
            let plain = line.replacingOccurrences(of: "[\\x21-\\x7e]*://[\\x21-\\x7e]*", with: "x", options: .regularExpression)
            for run in plain.components(separatedBy: notCode) {
                let d = run.replacingOccurrences(of: " ", with: "")
                if code == nil && d.count == length {
                    code = d
                }
            }
        }
        return (code, found)
    }

    /// What a host's POST /pair-code answer means; "" = no pairing-code answer (an older Solinear, nobody signed
    /// in there, unreachable).
    static func verdict(_ r: SolReply) -> String {
        let error = r.dict["error"] as? String ?? ""
        if r.status == 200 && (r.dict["status"] as? Bool) == true { return "ok" }
        if r.status == 401 { return "wrong" }
        if r.status == 403 && error == "denied" { return "denied" }
        if r.status == 429 { return (r.dict["fresh"] as? Bool) == true ? "locked" : "wait" }
        if r.status == 404 && error == "no match" { return "none" }
        return ""
    }

    struct Answer {
        var verdict: String      // ok, wrong, denied, locked, wait, none, password (that PC needs one), closed
        var n = 0                // tries left (wrong) or minutes (wait)
        var ip = ""
        var name = ""
    }

    /// Asks every online PC another account shared with this one: first the code alone, then code + password
    /// only to the PC whose code it is (an empty password, waiting up to 75 s, if its owner is asked). Blocks.
    /// `no`: the PCs that said "no match"; they are not asked again when this is repeated while the user accepts
    /// a share (every wrong code counts against their code). Neither the code nor the password is logged.
    static func ask(code: String, password: String, gone: SolFlag, no: inout Set<String>, asking: () -> Void) -> Answer {
        let net = SolNet.shared
        let peers = net.call("GET", "/status", timeout: 6).dict["peers"] as? [[String: Any]] ?? []
        var asked = 0
        for p in peers where !gone.isSet {
            guard (p["shared"] as? Bool) == true, (p["online"] as? Bool) == true, !SolWake.isWaker(p),
                  let ip = p["ip"] as? String, !ip.isEmpty else {
                continue
            }
            asked += 1
            if no.contains(ip) {
                continue
            }
            // plain single calls: a repeated try would ask the owner twice or count twice against the code
            var r = net.agent("POST", ip, "/pair-code", body: ["code": code], timeout: 10)
            if r.status == 200 && (r.dict["match"] as? Bool) == true {
                let owner = (r.dict["ask"] as? Bool) == true
                if !owner && password.isEmpty {
                    return Answer(verdict: "password", ip: ip)
                }
                if gone.isSet {
                    break
                }
                if owner {
                    asking()
                }
                r = net.agent("POST", ip, "/pair-code", body: ["code": code, "password": owner ? "" : password], timeout: owner ? 75 : 10)
            }
            let v = verdict(r)
            if v == "none" {
                no.insert(ip)
            } else if !v.isEmpty {
                let n = r.dict[v == "wrong" ? "left" : "minutes"] as? Int ?? 0
                return Answer(verdict: v, n: n, ip: ip, name: p["name"] as? String ?? ip)
            }
        }
        return Answer(verdict: !no.isEmpty || asked == 0 ? "none" : "closed")
    }
}

/// The "Connect with a code" sheet. `joined(ip, name)` runs after it closed: that PC now takes this account as a guest.
final class SolCodeViewController: UIViewController, UITextFieldDelegate {
    private let joined: (String, String) -> Void
    private let code = UITextField()
    private let password = UITextField()
    private let message = Sol.label("", 13, Sol.text)
    private let paste = Sol.outlineButton(Sol.s("sol_code_paste"))
    private let go = Sol.primaryButton(Sol.s("sol_code_connect"))
    private var link: String?            // the share link of a pasted invite, opened if no shared PC has the code yet
    private var waiting: SolFlag?        // the try in flight; set = the user left it
    private var browser: SFSafariViewController?

    init(joined: @escaping (String, String) -> Void) {
        self.joined = joined
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func sheet(joined: @escaping (String, String) -> Void) -> UIViewController {
        let nav = UINavigationController(rootViewController: SolCodeViewController(joined: joined))
        nav.modalPresentationStyle = .formSheet
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Sol.s("sol_code_title")
        view.backgroundColor = Sol.bg
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))

        let intro = Sol.label(Sol.s("sol_code_intro"), 13, Sol.muted)
        intro.numberOfLines = 0
        style(code, hint: "000 000 000")
        code.keyboardType = .numberPad
        code.addTarget(self, action: #selector(codeChanged), for: .editingChanged)
        style(password, hint: Sol.s("sol_code_pw_hint"))
        password.isSecureTextEntry = true
        password.returnKeyType = .go
        password.delegate = self
        message.numberOfLines = 0
        paste.addTarget(self, action: #selector(pasteInvite), for: .touchUpInside)
        go.addTarget(self, action: #selector(connect), for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [paste, UIView(), go])
        buttons.axis = .horizontal
        buttons.spacing = 8

        let col = UIStackView(arrangedSubviews: [intro, code, password, message, buttons])
        col.axis = .vertical
        col.spacing = 12
        col.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView() // short screens with the keyboard up
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(col)
        view.addSubview(scroll)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            col.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            col.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            col.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            col.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            code.heightAnchor.constraint(equalToConstant: 48),
            password.heightAnchor.constraint(equalToConstant: 48),
            paste.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            go.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if waiting == nil {
            code.becomeFirstResponder()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            waiting?.set() // an owner already asked can still press Allow; the PC then shows under Shared with you
        }
    }

    private func style(_ field: UITextField, hint: String) {
        field.font = Sol.mono(17)
        field.textColor = Sol.text
        field.attributedPlaceholder = NSAttributedString(string: hint, attributes: [.foregroundColor: Sol.muted])
        field.backgroundColor = Sol.well
        field.layer.cornerRadius = 10
        field.layer.borderWidth = 1
        field.layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.leftViewMode = .always
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    /// Keeps the field as "482 913 076". Something pasted that is not digits: an invite's code (not the digits
    /// of its link), and its link is kept.
    @objc private func codeChanged() {
        let typed = code.text ?? ""
        var keep = typed
        if !typed.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == " " }) {
            let inv = SolPairCode.invite(typed)
            if let l = inv.link {
                link = l
            }
            keep = inv.code ?? ""
        }
        let shown = SolPairCode.format(keep)
        if shown != typed {
            code.text = shown
        }
    }

    @objc private func pasteInvite() {
        let inv = SolPairCode.invite(UIPasteboard.general.string ?? "")
        if let c = inv.code {
            code.text = SolPairCode.format(c)
        }
        if let l = inv.link {
            link = l
        }
        message.text = inv.code == nil && inv.link == nil ? Sol.s("sol_code_no_invite") : ""
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if go.isEnabled {
            connect()
        }
        return true
    }

    /// nil = editable again.
    private func setWaiting(_ text: String?) {
        for control in [code, password, paste, go] as [UIControl] {
            control.isEnabled = text == nil
        }
        go.alpha = text == nil ? 1 : 0.4
        if let text = text {
            message.text = "…  " + text
        }
    }

    @objc private func connect() {
        let digits = SolPairCode.digits(code.text ?? "")
        let typedPassword = password.text ?? ""
        guard digits.count == SolPairCode.length else {
            message.text = Sol.s("sol_code_digits")
            return
        }
        view.endEditing(true)
        let gone = SolFlag()
        waiting = gone
        setWaiting(Sol.s("sol_code_looking"))
        let share = SolPairCode.link(link)
        DispatchQueue.global(qos: .userInitiated).async {
            var answer = SolPairCode.Answer(verdict: "closed")
            var no = Set<String>()
            var opened = false
            let until = Date().addingTimeInterval(180)
            while true {
                answer = SolPairCode.ask(code: digits, password: typedPassword, gone: gone, no: &no) {
                    DispatchQueue.main.async {
                        if !gone.isSet {
                            self.setWaiting(Sol.s("sol_ask_owner"))
                        }
                    }
                }
                // no PC shared with this account has the code yet: the invite's link shares it, so open that
                // (inside the app, so the network node keeps running) and look again until the PC shows up
                guard let share = share, !gone.isSet, answer.verdict == "none" || answer.verdict == "closed", Date() < until else {
                    break
                }
                let open = !opened
                opened = true
                DispatchQueue.main.async {
                    if gone.isSet {
                        return
                    }
                    self.setWaiting(Sol.s("sol_code_accept"))
                    if open, let url = URL(string: share) {
                        let page = SFSafariViewController(url: url)
                        page.modalPresentationStyle = .pageSheet
                        self.browser = page
                        self.present(page, animated: true)
                    }
                }
                Thread.sleep(forTimeInterval: 3)
            }
            let result = answer
            DispatchQueue.main.async {
                if gone.isSet {
                    return
                }
                self.waiting = nil
                self.setWaiting(nil)
                let show: () -> Void = {
                    switch result.verdict {
                    case "ok":
                        let joined = self.joined
                        self.dismiss(animated: true) { joined(result.ip, result.name) }
                    case "wrong": self.message.text = Sol.s("sol_code_wrong", result.n)
                    case "wait": self.message.text = Sol.s("sol_code_wait", result.n)
                    case "locked": self.message.text = Sol.s("sol_code_locked")
                    case "denied": self.message.text = Sol.s("sol_code_denied")
                    case "password": self.message.text = Sol.s("sol_code_need_pw")
                    case "closed": self.message.text = Sol.s("sol_code_closed")
                    default: self.message.text = Sol.s("sol_code_none")
                    }
                }
                // the share page, if it is still up, closes first
                if let page = self.browser, page.presentingViewController != nil {
                    self.browser = nil
                    page.dismiss(animated: true, completion: show)
                } else {
                    show()
                }
            }
        }
    }
}
