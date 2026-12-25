//
//  TerminalViewController.swift
//  Solinear for iOS
//
//  A command line on one of your own computers, drawn with SwiftTerm (github.com/GalaxNet-Ltd/SwiftTerm, MIT).
//  Each line is run by the host's agent (POST /ai/run, app/CONTRACT.md "AI control"), so the host needs
//  This PC → AI control with "also run commands" on. There is no live terminal session on the host: a command
//  runs to its end (25 s at most) and then its output is shown; the folder is remembered between commands.
//

import UIKit
import SwiftTerm

final class TerminalViewController: UIViewController, TerminalViewDelegate {
    private let host: SolHost
    private var term: TerminalView!
    private let work = DispatchQueue(label: "solinear.terminal")

    private var line = ""            // what is typed so far
    private var history: [String] = []
    private var historyAt = 0
    private var running = false
    private var folder: String?      // the host folder commands run in
    private var escape: [UInt8] = [] // an escape sequence being received from the keyboard
    private var pending: [UInt8] = [] // bytes of a character still arriving

    private var mac: Bool { host.os == "mac" }

    init(host: SolHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Sol.bg

        let bar = UIStackView()
        bar.axis = .horizontal
        bar.spacing = 12
        bar.alignment = .center
        let back = UIButton(type: .system)
        back.setTitle("‹ Devices", for: .normal)
        back.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        back.tintColor = Sol.text
        back.addTarget(self, action: #selector(close), for: .touchUpInside)
        let title = UILabel()
        title.text = host.name
        title.font = Sol.mono(13)
        title.textColor = Sol.muted
        title.textAlignment = .right
        bar.addArrangedSubview(back)
        bar.addArrangedSubview(title)
        back.setContentHuggingPriority(.required, for: .horizontal)

        term = TerminalView(frame: CGRect(x: 0, y: 0, width: 600, height: 300), font: Sol.mono(13))
        term.terminalDelegate = self
        term.nativeBackgroundColor = Sol.bg
        term.nativeForegroundColor = Sol.text

        for v in [bar, term] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            term.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            term.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            term.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            term.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])

        out("Commands run on \(host.name) through Solinear. Each one runs to its end (25 s at most).\r\n")
        begin()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        _ = term.becomeFirstResponder()
    }

    @objc private func close() {
        navigationController?.popViewController(animated: true)
    }

    // MARK: - Running commands

    /// Asks the host where commands start, then shows the first prompt.
    private func begin() {
        running = true
        work.async {
            let answer = self.run(self.mac ? "pwd" : "cd")
            DispatchQueue.main.async {
                self.running = false
                switch answer {
                case .output(let text, _, _):
                    self.folder = text.split(whereSeparator: \.isNewline).last.map(String.init)
                case .refused(let why):
                    self.out("\u{1b}[31m\(why)\u{1b}[0m\r\n")
                }
                self.prompt()
            }
        }
    }

    private enum Answer {
        case output(String, String, Int?)   // stdout, stderr, exit code
        case refused(String)
    }

    /// One command on the host. Blocks.
    private func run(_ command: String) -> Answer {
        let net = SolNet.shared
        var reply = net.agent("POST", host.ip, "/ai/run", body: ["command": command, "timeout_sec": 25], timeout: 30)
        if reply.status == 202, let id = reply.dict["pending"] {
            // "Ask my phone first" is on: wait for the answer on the host or its approver phone
            DispatchQueue.main.async { self.out("Waiting for approval on \(self.host.name)…\r\n") }
            let end = Date().addingTimeInterval(70)
            var state = "pending"
            while Date() < end {
                Thread.sleep(forTimeInterval: 2)
                let s = net.agent("POST", host.ip, "/approve/status", body: ["id": id], timeout: 10)
                state = s.dict["state"] as? String ?? state
                if state == "done", let result = s.dict["result"] {
                    reply = SolReply(status: s.dict["status"] as? Int ?? 200, json: result)
                    break
                }
                if state == "denied" || state == "expired" {
                    break
                }
            }
            if state != "done" {
                return .refused(state == "denied" ? "Denied." : "Not approved in time.")
            }
        }
        if reply.status == 0 {
            return .refused("\(host.name) did not answer.")
        }
        if !reply.ok {
            return .refused(reply.error ?? "\(host.name) refused (\(reply.status)).")
        }
        let d = reply.dict
        if let error = d["error"] as? String {
            return .refused(error)
        }
        var err = d["stderr"] as? String ?? ""
        if (d["timed_out"] as? Bool) == true {
            err += "\n[stopped after 25 s]"
        }
        return .output(d["stdout"] as? String ?? "", err, d["exit_code"] as? Int)
    }

    private func submit() {
        let command = line.trimmingCharacters(in: .whitespaces)
        line = ""
        out("\r\n")
        if command.isEmpty {
            prompt()
            return
        }
        if history.last != command {
            history.append(command)
        }
        historyAt = history.count
        if command == "exit" {
            close()
            return
        }
        if command == "clear" || command == "cls" {
            out("\u{1b}[2J\u{1b}[H")
            prompt()
            return
        }

        // A fresh shell runs each command: go to the remembered folder first, and after a "cd" ask where we are
        let first = command.split(separator: " ").first.map { $0.lowercased() } ?? ""
        let moves = first == "cd" || first == "chdir" || first == "pushd" || first == "popd" || (!mac && first.hasSuffix(":"))
        var full = command
        if let folder = folder {
            full = mac ? "cd '\(folder.replacingOccurrences(of: "'", with: "'\\''"))' && \(command)"
                       : "cd /d \"\(folder)\" && \(command)"
        }
        if moves {
            full += mac ? " && pwd" : " && cd"
        }

        running = true
        work.async {
            let answer = self.run(full)
            DispatchQueue.main.async {
                self.running = false
                switch answer {
                case .output(var text, let err, let code):
                    if moves, code == 0, let last = text.split(whereSeparator: \.isNewline).last {
                        self.folder = String(last)
                        // the last line was only our question
                        var lines = text.components(separatedBy: "\n")
                        while let l = lines.last, l.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.removeLast() }
                        if !lines.isEmpty { lines.removeLast() }
                        text = lines.joined(separator: "\n")
                    }
                    self.show(text)
                    if !err.isEmpty {
                        self.out("\u{1b}[31m")
                        self.show(err)
                        self.out("\u{1b}[0m")
                    }
                    if let code = code, code != 0 {
                        self.out("\u{1b}[90m[exit \(code)]\u{1b}[0m\r\n")
                    }
                case .refused(let why):
                    self.out("\u{1b}[31m\(why)\u{1b}[0m\r\n")
                }
                self.prompt()
            }
        }
    }

    // MARK: - Drawing

    private func out(_ text: String) {
        term.feed(text: text)
    }

    /// Host output: its line ends become the terminal's, and it always ends on a new line.
    private func show(_ text: String) {
        if text.isEmpty {
            return
        }
        var t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        if !t.hasSuffix("\r\n") {
            t += "\r\n"
        }
        out(t)
    }

    private func prompt() {
        let where_ = folder ?? host.name
        out("\u{1b}[1m\(where_)\(mac ? " $" : ">")\u{1b}[0m ")
    }

    private func replaceLine(_ text: String) {
        // back over what is typed, wipe to the end of the screen, write the new line
        for _ in line { out("\u{8}") }
        out("\u{1b}[J")
        line = text
        out(text)
    }

    // MARK: - Keyboard (SwiftTerm hands over what would go to a remote shell)

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if running {
            return
        }
        for byte in data {
            if !escape.isEmpty {
                escape.append(byte)
                // ESC [ A / ESC [ B (or ESC O A / B): history; anything else ends at its final letter and is dropped
                if escape.count >= 3, byte >= 0x40, byte <= 0x7e {
                    if byte == 0x41, !history.isEmpty {
                        historyAt = max(0, historyAt - 1)
                        replaceLine(history[historyAt])
                    } else if byte == 0x42 {
                        historyAt = min(history.count, historyAt + 1)
                        replaceLine(historyAt < history.count ? history[historyAt] : "")
                    }
                    escape = []
                } else if escape.count == 2, byte != 0x5b, byte != 0x4f {
                    escape = []
                }
                continue
            }
            switch byte {
            case 0x1b:
                escape = [byte]
            case 0x0d, 0x0a:
                pending = []
                submit()
                if running {
                    return
                }
            case 0x7f, 0x08:
                if !line.isEmpty {
                    line.removeLast()
                    out("\u{8} \u{8}")
                }
            case 0x03: // Ctrl+C: drop the line
                line = ""
                out("^C\r\n")
                prompt()
            case 0x00...0x1f:
                break
            default:
                pending.append(byte)
                if let text = String(bytes: pending, encoding: .utf8) {
                    pending = []
                    line += text
                    out(text)
                } else if pending.count > 4 {
                    pending = []
                }
            }
        }
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func bell(source: TerminalView) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link), url.scheme == "https" || url.scheme == "http" {
            UIApplication.shared.open(url)
        }
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) {
            UIPasteboard.general.string = text
        }
    }

    func clipboardRead(source: TerminalView) -> Data? {
        return nil
    }
}
