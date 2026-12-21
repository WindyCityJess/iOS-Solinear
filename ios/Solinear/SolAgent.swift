//
//  SolAgent.swift
//  Solinear for iOS
//
//  "Do it for me": a task in plain words for an AI agent on one of your computers (Agent mode there), and a chat of
//  what it does. app/CONTRACT.md "Agent mode": POST /agent/start, then GET /agent/events (a long poll of up to
//  25 s, from a background thread while this screen is up), reply, permission, cancel.
//  Event kinds: text, tool, screenshot, permission, done, error.
//

import UIKit

final class SolAgentViewController: UIViewController {
    private let host: SolHost
    private let watch: () -> Void
    private var taskId: String?
    private var since = 0
    private var running = false
    private var ended = false
    private var visible = false
    private var pollGen = 0              // a new poll loop invalidates the old one

    private let setup = UIStackView()
    private let pick = UISegmentedControl()
    private let task = UITextView()
    private let send = Sol.primaryButton(Sol.s("sol_agent_send"))
    private let scroll = UIScrollView()
    private let chat = UIStackView()
    private let controls = UIStackView()
    private let stop = Sol.outlineButton(Sol.s("sol_agent_stop"))
    private let followRow = UIStackView()
    private let follow = UITextField()
    private var lastText: UILabel?
    private var tools: [String: (label: UILabel, title: String)] = [:]
    private var working: UILabel?
    private let spacer = UIView()        // keeps the first page at the top; the chat takes its room

    /// `watch`: runs after this screen closed, to start the normal stream of that computer.
    init(host: SolHost, watch: @escaping () -> Void) {
        self.host = host
        self.watch = watch
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func sheet(for host: SolHost, watch: @escaping () -> Void) -> UIViewController {
        let nav = UINavigationController(rootViewController: SolAgentViewController(host: host, watch: watch))
        nav.modalPresentationStyle = .formSheet
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Sol.s("sol_do_for_me") + " · " + host.name
        view.backgroundColor = Sol.bg
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))

        // before the first task: which agent, and the task
        setup.axis = .vertical
        setup.spacing = 12
        setup.addArrangedSubview(Sol.kicker(Sol.s("sol_agent_pick")))
        for (i, agent) in host.agents.enumerated() {
            pick.insertSegment(withTitle: agent.label, at: i, animated: false)
        }
        pick.selectedSegmentIndex = 0
        setup.addArrangedSubview(pick)
        let hint = Sol.label(Sol.s("sol_agent_hint"), 13, Sol.muted)
        hint.numberOfLines = 0
        setup.addArrangedSubview(hint)
        task.font = Sol.sans(15)
        task.textColor = Sol.text
        task.backgroundColor = Sol.well
        task.layer.cornerRadius = 10
        task.layer.borderWidth = 1
        task.layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
        task.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        task.heightAnchor.constraint(equalToConstant: 130).isActive = true
        setup.addArrangedSubview(task)
        send.addTarget(self, action: #selector(start), for: .touchUpInside)
        setup.addArrangedSubview(send)

        // the chat
        chat.axis = .vertical
        chat.spacing = 8
        chat.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(chat)
        scroll.isHidden = true
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive

        // Stop / Watch while it works; the follow-up box once it has finished
        controls.axis = .vertical
        controls.spacing = 8
        controls.isHidden = true
        stop.addTarget(self, action: #selector(stopTask), for: .touchUpInside)
        let watchButton = Sol.outlineButton(Sol.s("sol_agent_watch"))
        watchButton.addTarget(self, action: #selector(watchTapped), for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [stop, watchButton])
        buttons.axis = .horizontal
        buttons.spacing = 8
        buttons.distribution = .fillEqually
        controls.addArrangedSubview(buttons)
        follow.font = Sol.sans(15)
        follow.textColor = Sol.text
        follow.attributedPlaceholder = NSAttributedString(string: Sol.s("sol_agent_follow_hint"), attributes: [.foregroundColor: Sol.muted])
        follow.backgroundColor = Sol.well
        follow.layer.cornerRadius = 10
        follow.layer.borderWidth = 1
        follow.layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
        follow.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        follow.leftViewMode = .always
        follow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let followSend = Sol.primaryButton(Sol.s("sol_agent_send"))
        followSend.setContentHuggingPriority(.required, for: .horizontal)
        followSend.setContentCompressionResistancePriority(.required, for: .horizontal)
        followSend.addTarget(self, action: #selector(reply), for: .touchUpInside)
        followRow.axis = .horizontal
        followRow.spacing = 8
        followRow.addArrangedSubview(follow)
        followRow.addArrangedSubview(followSend)
        followRow.isHidden = true
        controls.addArrangedSubview(followRow)

        let root = UIStackView(arrangedSubviews: [setup, scroll, controls, spacer])
        root.axis = .vertical
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            root.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            root.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            chat.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            chat.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            chat.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            chat.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
            send.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            stop.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        poll()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        pollGen += 1
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func watchTapped() {
        let watch = self.watch
        dismiss(animated: true) { watch() }
    }

    // MARK: - Talking to the host

    private func call(_ op: String, _ body: [String: Any], timeout: TimeInterval = 15) -> SolReply {
        return SolNet.shared.agent("POST", host.ip, "/agent/" + op, body: body, timeout: timeout)
    }

    private func failure(_ r: SolReply) -> String {
        if r.status == 403 { return Sol.s("sol_agent_off", host.name) }
        if r.status == 409 { return Sol.s("sol_agent_busy") }
        return r.error ?? Sol.s("sol_not_answering", host.name)
    }

    private func toast(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Sol.s("sol_ok"), style: .default))
        present(alert, animated: true)
    }

    @objc private func start() {
        let text = (task.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let index = pick.selectedSegmentIndex
        guard !text.isEmpty, index >= 0, index < host.agents.count else {
            return
        }
        send.isEnabled = false
        view.endEditing(true)
        let agent = host.agents[index].id
        let device = UIDevice.current.name
        DispatchQueue.global(qos: .userInitiated).async {
            let r = self.call("start", ["agent": agent, "prompt": String(text.prefix(8000)), "device": device])
            DispatchQueue.main.async {
                guard r.ok, let id = r.dict["id"] as? String else {
                    self.send.isEnabled = true
                    self.toast(self.failure(r))
                    return
                }
                self.taskId = id
                self.setup.isHidden = true
                self.scroll.isHidden = false
                self.spacer.isHidden = true
                self.controls.isHidden = false
                self.user(text)
                self.setRunning(true)
                self.poll()
            }
        }
    }

    @objc private func reply() {
        let text = (follow.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running, let id = taskId else {
            return
        }
        follow.text = ""
        user(text)
        setRunning(true)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = self.call("reply", ["id": id, "prompt": String(text.prefix(8000))])
            if !r.ok {
                DispatchQueue.main.async {
                    self.setRunning(false)
                    self.toast(self.failure(r))
                }
            }
        }
        poll()
    }

    @objc private func stopTask() {
        guard let id = taskId else {
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = self.call("cancel", ["id": id], timeout: 10)
        }
    }

    private func answer(_ requestId: String, allow: Bool) {
        guard let id = taskId else {
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = self.call("permission", ["id": id, "request_id": requestId, "allow": allow], timeout: 10)
        }
    }

    /// The long poll, from a background thread, while the screen is up and a task exists.
    private func poll() {
        guard let id = taskId, visible, !ended else {
            return
        }
        pollGen += 1
        let gen = pollGen
        let ip = host.ip
        DispatchQueue.global(qos: .userInitiated).async {
            var fails = 0
            var from = DispatchQueue.main.sync { self.since }
            while DispatchQueue.main.sync(execute: { gen == self.pollGen && !self.ended }) {
                let began = Date()
                let r = SolNet.shared.agent("GET", ip, "/agent/events?id=\(id)&since=\(from)&wait_s=25", timeout: 32)
                if r.status == 404 || r.status == 403 { // the task is gone (the host restarted, or the switch went off)
                    DispatchQueue.main.async {
                        if gen == self.pollGen {
                            self.ended = true
                            self.addError(self.failure(r))
                            self.setRunning(false)
                        }
                    }
                    return
                }
                guard r.ok, let events = r.json as? [[String: Any]] else {
                    fails += 1
                    if fails == 3 {
                        DispatchQueue.main.async {
                            if gen == self.pollGen {
                                self.note(Sol.s("sol_agent_lost"), Sol.muted)
                            }
                        }
                    }
                    Thread.sleep(forTimeInterval: 2)
                    continue
                }
                fails = 0
                if events.isEmpty {
                    if Date().timeIntervalSince(began) < 2 {
                        Thread.sleep(forTimeInterval: 2) // a finished task answers at once: don't spin
                    }
                    continue
                }
                from = DispatchQueue.main.sync { () -> Int in
                    if gen == self.pollGen {
                        events.forEach { self.event($0) }
                    }
                    return self.since
                }
            }
        }
    }

    // MARK: - The chat

    private func event(_ e: [String: Any]) {
        let seq = (e["seq"] as? NSNumber)?.intValue ?? 0
        if seq <= since {
            return
        }
        since = seq
        switch e["kind"] as? String ?? "" {
        case "text":
            text(e["text"] as? String ?? "")
        case "tool":
            tool(e)
        case "screenshot":
            shot(e)
        case "permission":
            permission(e)
        case "done":
            lastText = nil
            setRunning(false)
            note(Sol.s((e["stop_reason"] as? String) == "cancelled" ? "sol_agent_stopped" : "sol_agent_done"), Sol.muted)
        case "error":
            addError(e["message"] as? String ?? "")
            setRunning(false)
        default:
            break
        }
        DispatchQueue.main.async {
            let bottom = self.scroll.contentSize.height - self.scroll.bounds.height
            if bottom > 0 {
                self.scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: true)
            }
        }
    }

    private func text(_ t: String) {
        if lastText == nil {
            let l = Sol.label("", 15, Sol.text)
            l.numberOfLines = 0
            chat.addArrangedSubview(l)
            lastText = l
        }
        lastText?.text = (lastText?.text ?? "") + t
    }

    private func boxed(_ inner: UIView, border: UIColor) -> UIView {
        let box = UIView()
        box.backgroundColor = Sol.surface
        box.layer.cornerRadius = 10
        box.layer.borderWidth = 1
        box.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
        ])
        return box
    }

    private func user(_ t: String) {
        lastText = nil
        let l = Sol.label(t, 15, Sol.muted)
        l.numberOfLines = 0
        chat.addArrangedSubview(boxed(l, border: Sol.line))
    }

    private func note(_ t: String, _ color: UIColor) {
        let l = Sol.label(t, 12, color)
        l.numberOfLines = 0
        chat.addArrangedSubview(l)
    }

    private func addError(_ message: String) {
        lastText = nil
        note(Sol.s("sol_agent_error", message), Sol.red)
    }

    /// A compact row per tool step; later events with the same id update it.
    private func tool(_ e: [String: Any]) {
        lastText = nil
        let id = e["id"] as? String ?? ""
        let status = e["status"] as? String ?? ""
        let mark = status == "completed" ? "✓ " : status == "failed" ? "✗ " : "▸ "
        var row = tools[id]
        if row == nil {
            let l = Sol.label("", 13, Sol.muted)
            l.numberOfLines = 0
            chat.addArrangedSubview(l)
            row = (l, "")
        }
        let title = e["title"] as? String ?? row!.title
        row!.title = title
        row!.label.text = mark + title
        row!.label.textColor = status == "failed" ? Sol.red : Sol.muted
        tools[id] = row
    }

    private func shot(_ e: [String: Any]) {
        lastText = nil
        guard let data = Data(base64Encoded: e["data"] as? String ?? "", options: .ignoreUnknownCharacters),
              let image = UIImage(data: data), image.size.width > 0 else {
            return
        }
        let picture = UIImageView(image: image)
        picture.contentMode = .scaleAspectFit
        picture.layer.borderWidth = 1
        picture.layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
        let holder = UIStackView(arrangedSubviews: [picture, UIView()])
        holder.axis = .horizontal
        NSLayoutConstraint.activate([
            picture.widthAnchor.constraint(equalToConstant: 240),
            picture.heightAnchor.constraint(equalTo: picture.widthAnchor, multiplier: image.size.height / image.size.width),
        ])
        chat.addArrangedSubview(holder)
    }

    private func permission(_ e: [String: Any]) {
        lastText = nil
        let requestId = e["request_id"] as? String ?? ""
        let title = Sol.label(e["title"] as? String ?? "", 15, Sol.text, bold: true)
        title.numberOfLines = 0
        let said = Sol.label("", 13, Sol.muted)
        said.isHidden = true
        let allow = Sol.primaryButton(Sol.s("sol_agent_allow"))
        let deny = Sol.outlineButton(Sol.s("sol_agent_deny"))
        let buttons = UIStackView(arrangedSubviews: [allow, deny])
        buttons.axis = .horizontal
        buttons.spacing = 8
        buttons.distribution = .fillEqually
        let decide: (Bool) -> Void = { [weak self] yes in
            buttons.isHidden = true
            said.text = Sol.s(yes ? "sol_agent_allowed" : "sol_agent_denied")
            said.isHidden = false
            self?.answer(requestId, allow: yes)
        }
        allow.addAction(UIAction { _ in decide(true) }, for: .touchUpInside)
        deny.addAction(UIAction { _ in decide(false) }, for: .touchUpInside)
        let col = UIStackView(arrangedSubviews: [Sol.kicker(Sol.s("sol_agent_asks")), title, buttons, said])
        col.axis = .vertical
        col.spacing = 8
        chat.addArrangedSubview(boxed(col, border: Sol.red))
    }

    private func setRunning(_ on: Bool) {
        running = on
        stop.isHidden = !on
        followRow.isHidden = on || ended
        working?.removeFromSuperview()
        working = nil
        if on {
            let l = Sol.label(Sol.s("sol_agent_working"), 12, Sol.muted)
            chat.addArrangedSubview(l)
            working = l
        }
    }
}
