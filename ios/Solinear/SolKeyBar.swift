//
//  SolKeyBar.swift
//  Solinear for iOS
//
//  The keyboard. Opens as a bar (Custom, Shortcut, Ctrl, Shift, Alt, Win, more, close) on top of the phone's own
//  keyboard. Touching a bar key swaps the phone keyboard for Solinear's own keys, which send real key down/up
//  (several at once). With nothing held or latched any more, the phone keyboard comes back.
//  Sends Windows virtual-key codes.
//

import UIKit

/// Press/latch logic of the Ctrl/Shift/Alt/Win keys. A quick tap (under 300 ms, no other key meanwhile) toggles a
/// latch; holding keeps it down only while pressed.
final class SolModLatch {
    private static let tap: TimeInterval = 0.3
    private let send: (Int, Bool) -> Void
    private var held: [Bool], latched: [Bool], used: [Bool]
    private var t0: [TimeInterval]

    init(count: Int, send: @escaping (Int, Bool) -> Void) {
        self.send = send
        held = Array(repeating: false, count: count)
        latched = held
        used = held
        t0 = Array(repeating: 0, count: count)
    }

    func press(_ m: Int, _ now: TimeInterval) {
        t0[m] = now
        held[m] = true
        used[m] = false
        if !latched[m] { send(m, true) }
    }

    func release(_ m: Int, _ now: TimeInterval) {
        held[m] = false
        let tap = now - t0[m] < SolModLatch.tap && !used[m]
        if tap && latched[m] {
            latched[m] = false
            send(m, false)
        } else if tap {
            latched[m] = true
        } else if !latched[m] {
            send(m, false)
        }
    }

    /// Any other key was pressed: a modifier held right now is a chord, not a tap.
    func keyUsed() {
        for i in used.indices { used[i] = true }
    }

    func on(_ m: Int) -> Bool { return held[m] || latched[m] }

    var any: Bool { return held.indices.contains { on($0) } }

    /// Key-up for everything that is down, and forget it.
    func releaseAll() {
        for i in held.indices {
            if on(i) { send(i, false) }
            held[i] = false
            latched[i] = false
        }
    }
}

protocol SolKeyBarListener: AnyObject {
    func key(_ vk: Int, down: Bool)
    func text(_ s: String)   // plain text typed on the phone keyboard
    func keyBarClosed()      // the keyboard closed (x, or close())
}

/// One key. Hold keys run `down` on touch and `up` on release (one finger each); the rest click on release.
final class SolKey: UIView {
    enum Kind { case plain, mod, toggle }

    var click: (() -> Void)?
    var onLong: (() -> Void)?
    var down: (() -> Void)?
    var up: (() -> Void)?
    var winLogo = false { didSet { setNeedsDisplay() } }
    var selected = false { didSet { paint() } }
    let weight: CGFloat
    private let kind: Kind
    private let label = UILabel()
    private let gradient = CAGradientLayer()
    private var pressed = false { didSet { paint() } }
    private var longFired = false
    private var longWork: DispatchWorkItem?

    private static let keyColor = UIColor(hex: 0xFF24243A), keyDown = UIColor(hex: 0xFF4A4A6E)

    init(_ text: String, kind: Kind, weight: CGFloat, size: CGFloat) {
        self.kind = kind
        self.weight = weight
        super.init(frame: .zero)
        layer.cornerRadius = 6
        layer.masksToBounds = true
        gradient.colors = [UIColor(hex: 0xFFFF8A5C).cgColor, UIColor(hex: 0xFFFF6E6E).cgColor] // orange while on
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.isHidden = true
        layer.addSublayer(gradient)
        label.text = text
        label.textColor = .white
        label.font = Sol.monoBold(size)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        addSubview(label)
        isOpaque = false
        contentMode = .redraw
        accessibilityLabel = text
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var title: String? {
        get { return label.text }
        set { label.text = newValue }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    private func paint() {
        gradient.isHidden = !(kind == .toggle && selected)
        layer.borderWidth = kind == .mod && selected ? 1 : 0
        layer.borderColor = UIColor(hex: 0xFF555555).cgColor
        if kind == .mod && selected {
            backgroundColor = .black
        } else {
            backgroundColor = pressed ? SolKey.keyDown : SolKey.keyColor
        }
    }

    override func draw(_ rect: CGRect) {
        guard winLogo else {
            return
        }
        // four panes with a thin gap, centred
        let s = min(bounds.width, bounds.height) * 0.42, g = s * 0.1, h = (s - g) / 2
        let x = (bounds.width - s) / 2, y = (bounds.height - s) / 2
        UIColor.white.setFill()
        for i in 0..<4 {
            UIRectFill(CGRect(x: x + CGFloat(i % 2) * (h + g), y: y + CGFloat(i / 2) * (h + g), width: h, height: h))
        }
    }

    /// Rebuilt under a finger: let the key go so it cannot stay stuck down on the host.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil && pressed {
            pressed = false
            longWork?.cancel()
            up?()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        pressed = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        longFired = false
        if onLong != nil {
            let work = DispatchWorkItem { [weak self] in
                self?.longFired = true
                self?.onLong?()
            }
            longWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
        down?()
    }

    private func finish(_ touches: Set<UITouch>, ended: Bool) {
        guard pressed else {
            return
        }
        pressed = false
        longWork?.cancel()
        let p = touches.first?.location(in: self) ?? CGPoint(x: -100, y: -100)
        let inside = ended && bounds.insetBy(dx: -20, dy: -20).contains(p)
        if let up = up {
            up()
        } else if inside && !longFired {
            click?()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, ended: true)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, ended: false)
    }
}

/// A row of keys (and blanks) laid out by weight, with 2.5 pt around each.
final class SolKeyRow: UIView {
    private var items: [(view: UIView, weight: CGFloat)] = []
    var keyHeight: CGFloat = 34

    func add(_ key: SolKey) {
        items.append((key, key.weight))
        addSubview(key)
    }

    func addBlank(_ weight: CGFloat) {
        let v = UIView()
        v.isUserInteractionEnabled = false
        items.append((v, weight))
        addSubview(v)
    }

    override var intrinsicContentSize: CGSize {
        return CGSize(width: UIView.noIntrinsicMetric, height: keyHeight + 5)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let total = items.reduce(0) { $0 + $1.weight }
        guard total > 0 else {
            return
        }
        let unit = (bounds.width - CGFloat(items.count) * 5) / total
        var x: CGFloat = 0
        for item in items {
            let w = unit * item.weight
            item.view.frame = CGRect(x: x + 2.5, y: 2.5, width: max(0, w), height: keyHeight)
            x += w + 5
        }
    }
}

/// The hidden field the phone keyboard types into. It keeps the word being typed so autocorrect and swipe typing
/// work: the host is sent the difference between the field now and what it already has.
private final class SolKeySink: UITextField {
    var onBackspaceWhenEmpty: (() -> Void)?

    override func deleteBackward() {
        if (text ?? "").isEmpty {
            onBackspaceWhenEmpty?()
        }
        super.deleteBackward()
    }

    // no caret menu, no paste bubble over the stream
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        return false
    }
}

final class SolKeyBar: UIView, UITextFieldDelegate {
    private static let bg = UIColor(hex: 0xFF17172A)
    private static let modVks = [0xA2, 0xA0, 0xA4, 0x5B] // Ctrl, Shift, Alt, Win
    private static let modLabels = ["Ctrl", "Shift", "Alt", "⊞"]
    private static let lang = "A/中" // host input language: Win+Space, Ctrl+Space on a Mac
    private static let baseChars = Array("`-=[]\\;',./")
    private static let baseVks = [0xC0, 0xBD, 0xBB, 0xDB, 0xDD, 0xDC, 0xBA, 0xDE, 0xBC, 0xBE, 0xBF]
    private static let abcRows = [
        ["Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"],
        ["A", "S", "D", "F", "G", "H", "J", "K", "L", "⌫"],
        ["⌨", "Z", "X", "C", "V", "B", "N", "M", "Space:2", "Enter:2"],
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]]
    private static let moreRows = [
        ["F1", "F2", "F3", "F4", "F5", "F6"], ["F7", "F8", "F9", "F10", "F11", "F12"],
        ["`", "Esc", "Tab", "PrtScr", "ScrLk", "Pause"], [lang, "▲", "", "Ins", "Home", "PgUp"],
        ["◀", "▼", "▶", "Del", "End", "PgDn"], ["-", "=", "[", "]", "\\", ";", "'", ",", ".", "/"]]
    // Mac host: same key codes, Mac names (the host maps Win to Command, Alt to Option). Shown in Mac order.
    private static let macModOrder = [0, 2, 3, 1] // Control, Option, Command, Shift
    private static let macModLabels = ["⌃", "⇧", "⌥", "⌘"]
    private static let macModNames = ["Control", "Shift", "Option", "Command"]
    private static let macAbcRows = [abcRows[0], abcRows[1], ["⌨", "Z", "X", "C", "V", "B", "N", "M", "Space:2", "Return:2"], abcRows[3]]
    private static let macMoreRows = [
        moreRows[0], moreRows[1], ["`", "Esc", "Tab", "", "", ""], [lang, "▲", "", "", "Home", "PgUp"],
        ["◀", "▼", "▶", "⌦", "End", "PgDn"], moreRows[5]]
    // "label|combo"
    private static let macShortcuts = ["⌘C|cmd+c", "⌘V|cmd+v", "⌘X|cmd+x", "⌘Z|cmd+z", "⇧⌘Z|cmd+shift+z",
        "⌘A|cmd+a", "⌘S|cmd+s", "⌘F|cmd+f", "⌘Tab|cmd+tab", "⌘Space|cmd+space", "⌘W|cmd+w", "⌘Q|cmd+q",
        "⌃↑ Mission|ctrl+up", "Desktop F11|f11", "⇧⌘3|cmd+shift+3", "⇧⌘4|cmd+shift+4", "⌥⌘Esc|alt+cmd+esc",
        "⌃⌘Q Lock|ctrl+cmd+q"]
    private static let shortcuts = ["Ctrl+C", "Ctrl+V", "Ctrl+X", "Ctrl+Z", "Ctrl+Y", "Ctrl+A",
        "Ctrl+S", "Alt+Tab", "Alt+F4", "Win+D", "Win+E", "Ctrl+Shift+Esc", "Ctrl+Alt+Del"]

    private enum Page { case abc, more, custom, shortcut }

    weak var listener: SolKeyBarListener?
    /// The view controller that shows this bar's dialogs.
    weak var host: UIViewController?
    private let prefs = UserDefaults.standard
    private var latch: SolModLatch!
    private let bar = SolKeyRow()
    private let body = UIStackView()
    private let sink = SolKeySink()
    private var modKeys: [SolKey?] = [nil, nil, nil, nil]
    private var customKey: SolKey?, shortcutKey: SolKey?, moreKey: SolKey?
    private(set) var isOpen = false
    private var solinear = false // our keys are showing instead of the phone keyboard
    private var page = Page.abc
    private var mac = false
    private var sent = ""        // what the host has been sent of the field's text so far
    private let typer = DispatchQueue(label: "solinear.typer") // keeps corrections in order
    private var layout = SolLayout.phoneUpright

    override init(frame: CGRect) {
        super.init(frame: frame)
        latch = SolModLatch(count: 4) { [weak self] m, down in self?.listener?.key(SolKeyBar.modVks[m], down: down) }
        backgroundColor = SolKeyBar.bg
        isHidden = true
        let col = UIStackView(arrangedSubviews: [bar, body])
        col.axis = .vertical
        col.translatesAutoresizingMaskIntoConstraints = false
        body.axis = .vertical
        addSubview(col)
        // our own keys keep clear of the home indicator and the screen's corners
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: topAnchor, constant: 3.5),
            col.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -3.5),
            col.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 3.5),
            col.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -3.5),
        ])
        sink.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        sink.alpha = 0.01
        sink.delegate = self
        sink.autocapitalizationType = .none
        sink.smartQuotesType = .no
        sink.smartDashesType = .no
        sink.smartInsertDeleteType = .no
        sink.inputAssistantItem.leadingBarButtonGroups = []
        sink.inputAssistantItem.trailingBarButtonGroups = []
        sink.addTarget(self, action: #selector(fieldChanged), for: .editingChanged)
        sink.onBackspaceWhenEmpty = { [weak self] in self?.typed { self?.tap(0x08) } }
        addSubview(sink)
        NotificationCenter.default.addObserver(self, selector: #selector(phoneKeyboardHid), name: UIResponder.keyboardDidHideNotification, object: nil)
        buildBar()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The space changed (the phone turned): key sizes come from the layout template.
    func use(_ layout: SolLayout) {
        if layout.name == self.layout.name {
            return
        }
        self.layout = layout
        buildBar()
        buildBody()
    }

    // MARK: - Public API

    /// Shows the bar and the phone keyboard.
    func open() {
        if isOpen {
            return
        }
        isOpen = true
        solinear = false
        page = .abc
        buildBar()
        buildBody()
        isHidden = false
        showPhoneKeyboard()
    }

    /// Lets go of every held or latched key, hides the keyboard and this bar.
    func close() {
        if !isOpen {
            return
        }
        isOpen = false
        resetText()
        latch.releaseAll()
        sink.resignFirstResponder()
        isHidden = true
        listener?.keyBarClosed()
    }

    /// Forget the word being typed (Enter, other keys, taps on the picture): the next text starts fresh.
    func resetText() {
        sent = ""
        if !(sink.text ?? "").isEmpty {
            sink.text = ""
        }
    }

    /// The Phone autocorrect switch changed: the phone keyboard is asked again for the other kind of typing.
    func restartKeyboard() {
        applyAutocorrect()
        if isOpen && !solinear {
            sink.reloadInputViews()
        }
    }

    /// Opens straight on the Custom combos page (the menu's Custom).
    func openCustom() {
        open()
        togglePage(.custom)
    }

    /// Mac host: Mac key names, order and shortcuts (the codes sent stay the same).
    func setMac(_ on: Bool) {
        if mac == on {
            return
        }
        mac = on
        buildBar()
        if solinear { buildBody() }
    }

    // MARK: - Phone keyboard <-> ours

    private func applyAutocorrect() {
        let on = prefs.object(forKey: "sol.autocorrect") as? Bool ?? true
        sink.autocorrectionType = on ? .yes : .no
        sink.spellCheckingType = on ? .yes : .no
    }

    private func showPhoneKeyboard() {
        applyAutocorrect()
        sink.becomeFirstResponder()
    }

    private func toSolinear() {
        if solinear {
            return
        }
        solinear = true
        resetText()
        sink.resignFirstResponder()
        buildBody()
    }

    private func toPhone() {
        resetText()
        latch.releaseAll()
        solinear = false
        page = .abc
        buildBody()
        paintBar()
        showPhoneKeyboard()
    }

    /// The phone keyboard went away by itself (its own hide key): nothing left to type on.
    @objc private func phoneKeyboardHid() {
        if isOpen && !solinear && !sink.isFirstResponder {
            close()
        }
    }

    // MARK: - What the phone keyboard types

    private func typed(_ work: @escaping () -> Void) {
        typer.async(execute: work)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        typed { [weak self] in self?.tap(0x0D) } // after any text still on its way
        resetText()
        return false
    }

    /// Send the host the difference between the field now and what it has: backspaces, then new text.
    @objc private func fieldChanged() {
        if sink.markedTextRange != nil {
            return // a word still being composed (Chinese, Japanese...): wait for it
        }
        let cur = sink.text ?? ""
        let a = Array(sent), b = Array(cur)
        var p = 0
        while p < min(a.count, b.count) && a[p] == b[p] { p += 1 }
        let back = a.count - p
        let add = String(b[p...])
        // a correction (abc -> cba) is backspaces then text; they travel as different packet types, and the host can
        // type the text before the backspaces land, so one worker sends both in order with a short gap
        typed { [weak self] in
            for _ in 0..<back { self?.tap(0x08) }
            if back > 0 && !add.isEmpty { Thread.sleep(forTimeInterval: 0.04) }
            if !add.isEmpty { self?.listener?.text(add) }
        }
        sent = cur
        // a long field is never edited far back
        if cur.count > 400 {
            resetText()
        }
    }

    private func tap(_ vk: Int) {
        listener?.key(vk, down: true)
        listener?.key(vk, down: false)
    }

    // MARK: - Key codes

    private static func vkOf(_ l: String) -> Int? {
        if l.count == 1, let c = l.unicodeScalars.first {
            if (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") {
                return Int(c.value)
            }
            if let i = baseChars.firstIndex(of: Character(c)) {
                return baseVks[i]
            }
        }
        if l.hasPrefix("F"), let n = Int(l.dropFirst()), n >= 1, n <= 12 {
            return 0x70 + n - 1
        }
        switch l {
        case "⌫": return 0x08
        case "Space": return 0x20
        case "Enter", "Return": return 0x0D
        case "Esc": return 0x1B
        case "Tab": return 0x09
        case "PrtScr": return 0x2C
        case "ScrLk": return 0x91
        case "Pause": return 0x13
        case "◀": return 0x25
        case "▲": return 0x26
        case "▶": return 0x27
        case "▼": return 0x28
        case "Ins": return 0x2D
        case "Home": return 0x24
        case "End": return 0x23
        case "PgUp": return 0x21
        case "PgDn": return 0x22
        case "Del", "⌦": return 0x2E
        default: return nil
        }
    }

    /// "ctrl+shift+s" to key codes (modifiers first, then the one key); nil if not understood.
    static func parseCombo(_ s: String) -> [Int]? {
        var mods: [Int] = []
        var k: Int?
        for part in s.lowercased().split(separator: "+", omittingEmptySubsequences: false) {
            let p = part.trimmingCharacters(in: .whitespaces)
            let m: Int? = (p == "ctrl" || p == "control") ? 0xA2 : p == "shift" ? 0xA0
                : (p == "alt" || p == "option" || p == "opt") ? 0xA4
                : (p == "win" || p == "cmd" || p == "command") ? 0x5B : nil
            if let m = m {
                mods.append(m)
            } else if k != nil {
                return nil
            } else if let named = namedVk(p) {
                k = named
            } else {
                return nil
            }
        }
        guard let key = k else {
            return nil
        }
        return mods + [key]
    }

    private static func namedVk(_ p: String) -> Int? {
        if p.count == 1, let c = p.unicodeScalars.first {
            if c >= "a" && c <= "z" { return 0x41 + Int(c.value - 97) }
            if c >= "0" && c <= "9" { return 0x30 + Int(c.value - 48) }
        }
        if p.hasPrefix("f"), let n = Int(p.dropFirst()), n >= 1, n <= 12 {
            return 0x70 + n - 1
        }
        switch p {
        case "esc": return 0x1B
        case "tab": return 0x09
        case "enter", "return": return 0x0D
        case "space": return 0x20
        case "del", "delete": return 0x2E
        case "backspace": return 0x08
        case "left": return 0x25
        case "up": return 0x26
        case "right": return 0x27
        case "down": return 0x28
        default: return nil
        }
    }

    /// Presses the combo together; a modifier already held or latched is left as it is.
    private func sendCombo(_ combo: String) {
        guard let vks = SolKeyBar.parseCombo(combo) else {
            return
        }
        resetText()
        latch.keyUsed()
        let skip = vks.map { vk in (0..<4).contains { SolKeyBar.modVks[$0] == vk && latch.on($0) } }
        for (i, vk) in vks.enumerated() where !skip[i] { listener?.key(vk, down: true) }
        for (i, vk) in vks.enumerated().reversed() where !skip[i] { listener?.key(vk, down: false) }
    }

    // MARK: - Bar and pages

    private func key(_ label: String, _ kind: SolKey.Kind, _ weight: CGFloat, _ size: CGFloat, _ click: (() -> Void)? = nil) -> SolKey {
        let k = SolKey(label, kind: kind, weight: weight, size: size - layout.keyFontTrim)
        k.click = click
        return k
    }

    private func clear(_ row: SolKeyRow) {
        row.subviews.forEach { $0.removeFromSuperview() }
    }

    private func buildBar() {
        // a fresh row: the old keys let go of anything held as they leave
        let fresh = SolKeyRow()
        fresh.keyHeight = layout.keyHeight
        let custom = key(Sol.s("sol_sc_custom"), .toggle, 1.4, 10) { [weak self] in self?.togglePage(.custom) }
        let shortcut = key(Sol.s("sol_kb_shortcut"), .toggle, 1.4, 10) { [weak self] in self?.togglePage(.shortcut) }
        fresh.add(custom)
        fresh.add(shortcut)
        customKey = custom
        shortcutKey = shortcut
        for j in 0..<4 {
            let m = mac ? SolKeyBar.macModOrder[j] : j
            let k = key(mac ? SolKeyBar.macModLabels[m] : SolKeyBar.modLabels[m], .mod, 1, mac ? 13 : 11)
            k.accessibilityLabel = mac ? SolKeyBar.macModNames[m] : (m == 3 ? "Win" : SolKeyBar.modLabels[m])
            if !mac && m == 3 {
                k.title = ""
                k.winLogo = true
            }
            k.down = { [weak self] in
                guard let self = self else { return }
                self.resetText()
                self.latch.press(m, ProcessInfo.processInfo.systemUptime)
                self.toSolinear()
                self.paintBar()
            }
            k.up = { [weak self] in
                guard let self = self else { return }
                self.latch.release(m, ProcessInfo.processInfo.systemUptime)
                self.paintBar()
                if !self.latch.any && self.page == .abc { self.toPhone() } // every special key let go
            }
            modKeys[m] = k
            fresh.add(k)
        }
        let more = key("•••", .toggle, 1, 11) { [weak self] in self?.togglePage(.more) }
        fresh.add(more)
        moreKey = more
        let x = key("✕", .plain, 1, 11) { [weak self] in self?.close() }
        x.accessibilityLabel = Sol.s("sol_kb_close")
        fresh.add(x)

        // swap the row's content in place (the bar view itself stays in the stack)
        clear(bar)
        bar.keyHeight = layout.keyHeight
        bar.invalidateIntrinsicContentSize()
        fresh.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(fresh)
        NSLayoutConstraint.activate([
            fresh.topAnchor.constraint(equalTo: bar.topAnchor),
            fresh.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            fresh.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            fresh.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
        ])
        paintBar()
    }

    private func paintBar() {
        for i in 0..<4 { modKeys[i]?.selected = latch.on(i) }
        customKey?.selected = solinear && page == .custom
        shortcutKey?.selected = solinear && page == .shortcut
        moreKey?.selected = solinear && page == .more
    }

    /// Custom / Shortcut / ••• open their page and stay until tapped again.
    private func togglePage(_ p: Page) {
        if solinear && page == p {
            page = .abc
            if !latch.any {
                toPhone()
                return
            }
        } else {
            page = p
            toSolinear()
        }
        buildBody()
        paintBar()
    }

    private func buildBody() {
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        body.isHidden = !solinear
        if !solinear {
            return
        }
        switch page {
        case .abc:
            for r in mac ? SolKeyBar.macAbcRows : SolKeyBar.abcRows { body.addArrangedSubview(keyRow(r)) }
        case .more:
            for r in mac ? SolKeyBar.macMoreRows : SolKeyBar.moreRows { body.addArrangedSubview(keyRow(r)) }
        case .shortcut:
            grid(mac ? SolKeyBar.macShortcuts : SolKeyBar.shortcuts, custom: false)
        case .custom:
            let combos = (prefs.string(forKey: "sol.custom_combos") ?? "").split(separator: "\n").map(String.init)
            grid(combos, custom: true)
        }
    }

    private func newRow() -> SolKeyRow {
        let r = SolKeyRow()
        r.keyHeight = layout.keyHeight
        return r
    }

    private func keyRow(_ spec: [String]) -> SolKeyRow {
        let r = newRow()
        for s in spec {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let span = parts.count > 1 ? CGFloat(Double(parts[1]) ?? 1) : 1
            let label = parts[0]
            if label.isEmpty {
                r.addBlank(span)
            } else if label == "⌨" {
                let k = key(label, .plain, span, 12) { [weak self] in self?.toPhone() }
                k.accessibilityLabel = Sol.s("sol_kb_phone")
                r.add(k)
            } else if label == SolKeyBar.lang {
                let k = key(label, .plain, span, 11) { [weak self] in
                    guard let self = self else { return }
                    self.sendCombo(self.mac ? "ctrl+space" : "win+space")
                }
                k.accessibilityLabel = Sol.s("sol_pad_lang")
                r.add(k)
            } else if let vk = SolKeyBar.vkOf(label) {
                let k = key(label, .plain, span, 12)
                // Held special keys stay held after a key; every key's down/up is real, so several can be down at once.
                k.down = { [weak self] in
                    self?.resetText()
                    self?.latch.keyUsed()
                    self?.listener?.key(vk, down: true)
                }
                k.up = { [weak self] in self?.listener?.key(vk, down: false) }
                r.add(k)
            } else {
                r.addBlank(span)
            }
        }
        return r
    }

    /// Shortcut chips (and the saved Custom ones plus "+"), a few per row.
    private func grid(_ items: [String], custom: Bool) {
        let cols = layout.shortcutColumns
        let n = items.count + (custom ? 1 : 0)
        var r: SolKeyRow?
        for i in 0..<n {
            if i % cols == 0 {
                let row = newRow()
                body.addArrangedSubview(row)
                r = row
            }
            let k: SolKey
            if i == items.count {
                k = key("+", .plain, 1, 12) { [weak self] in self?.addCustomDialog() }
                k.accessibilityLabel = Sol.s("sol_kb_add_custom")
            } else {
                let item = items[i]
                let lc = item.split(separator: "|").map(String.init) // "label|combo", or the combo itself
                let combo = lc.last ?? item
                k = key(lc.first ?? item, .plain, 1, 12) { [weak self] in self?.sendCombo(combo) }
                if custom {
                    k.onLong = { [weak self] in self?.removeCustom(item) }
                }
            }
            r?.add(k)
        }
        if let r = r, n % cols != 0 {
            for _ in (n % cols)..<cols { r.addBlank(1) }
        }
    }

    private func removeCustom(_ c: String) {
        let keep = (prefs.string(forKey: "sol.custom_combos") ?? "").split(separator: "\n").map(String.init).filter { $0 != c }
        prefs.set(keep.map { $0 + "\n" }.joined(), forKey: "sol.custom_combos")
        buildBody()
    }

    private func addCustomDialog() {
        let alert = UIAlertController(title: Sol.s("sol_kb_custom_title"), message: nil, preferredStyle: .alert)
        alert.addTextField { [mac] field in
            field.placeholder = mac ? "cmd+shift+s" : "ctrl+shift+s"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: Sol.s("sol_ok"), style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let s = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "")
            if SolKeyBar.parseCombo(s) == nil {
                let no = UIAlertController(title: nil, message: Sol.s("sol_kb_not_understood", s), preferredStyle: .alert)
                no.addAction(UIAlertAction(title: Sol.s("sol_ok"), style: .default))
                self.host?.present(no, animated: true)
                return
            }
            self.prefs.set((self.prefs.string(forKey: "sol.custom_combos") ?? "") + s + "\n", forKey: "sol.custom_combos")
            if self.solinear && self.page == .custom { self.buildBody() }
        })
        host?.present(alert, animated: true)
    }
}
