//
//  SolController.swift
//  Solinear for iOS
//
//  The phone as a desk controller for one of your computers, with no stream: a trackpad, a numpad, the macro pad
//  and the controller (SolGamePad's two layouts). Everything goes to the host agent as
//  POST /input {sid, seq, events: [...]} (app/CONTRACT.md "Remote input"): a batch every ~8 ms while there is
//  input, up to 3 requests in flight (the host applies them in seq order); movement and scrolling are merged while
//  they wait. The host has no virtual game controller on this path, so the controller sends keys and the mouse.
//

import UIKit

/// The queue of input events for one host.
final class SolRemoteInput {
    private static let maxQueue = 256, maxInflight = 3
    private static let tick: TimeInterval = 0.008

    private let ip: String
    private let queue = DispatchQueue(label: "solinear.input")
    private let sid = UUID().uuidString
    // all guarded by `queue`
    private var events: [[String: Any]] = []
    private var seq = 0
    private var inflight = 0
    private var ticking = false
    private var lastSend = Date.distantPast
    private var noInput = false
    private var held = Set<String>()     // keys and buttons that are down: the host lets go of them after 2 quiet seconds

    /// On the main thread: true when the host answered 404 (its Solinear has no /input yet), false when it works again.
    var onNoInput: ((Bool) -> Void)?

    init(ip: String) {
        self.ip = ip
    }

    func move(_ dx: Int, _ dy: Int) {
        if dx != 0 || dy != 0 {
            add("move", ["dx": dx, "dy": dy])
        }
    }

    func scroll(_ notches: Int) {
        if notches != 0 {
            add("scroll", ["dy": notches])
        }
    }

    func key(_ vk: Int, _ down: Bool) {
        add("key", ["vk": vk, "down": down], hold: "k\(vk)", down: down)
    }

    /// `button`: "left", "right" or "middle".
    func button(_ button: String, _ down: Bool) {
        add("button", ["b": button, "down": down], hold: "b" + button, down: down)
    }

    func tap(_ vk: Int) {
        key(vk, true)
        key(vk, false)
    }

    func click(_ name: String) {
        button(name, true)
        button(name, false)
    }

    /// Lets go of everything that is still down (leaving the screen, switching pages).
    func releaseAll() {
        queue.async {
            for h in self.held {
                if h.hasPrefix("k"), let vk = Int(h.dropFirst()) {
                    self.events.append(["t": "key", "vk": vk, "down": false])
                } else {
                    self.events.append(["t": "button", "b": String(h.dropFirst()), "down": false])
                }
            }
            self.held.removeAll()
            self.schedule()
        }
    }

    /// Call about once a second: while something is held and nothing else is being sent, an empty batch keeps it held.
    func keepAlive() {
        queue.async {
            if !self.held.isEmpty && self.events.isEmpty && self.inflight == 0 && !self.noInput {
                self.post([])
            }
        }
    }

    private func add(_ t: String, _ fields: [String: Any], hold: String? = nil, down: Bool = false) {
        queue.async {
            if let hold = hold {
                if down { self.held.insert(hold) } else { self.held.remove(hold) }
            }
            let merges = t == "move" || t == "scroll"
            if merges, var last = self.events.last, last["t"] as? String == t {
                for (k, v) in fields { // merge while waiting
                    last[k] = (last[k] as? Int ?? 0) + (v as? Int ?? 0)
                }
                self.events[self.events.count - 1] = last
            } else if self.events.count < SolRemoteInput.maxQueue || !merges {
                var e = fields
                e["t"] = t
                self.events.append(e)
            }
            self.schedule()
        }
    }

    private func schedule() {
        if noInput || ticking {
            return
        }
        ticking = true
        let wait = max(0, SolRemoteInput.tick - Date().timeIntervalSince(lastSend))
        queue.asyncAfter(deadline: .now() + wait) { self.runTick() }
    }

    /// Sends what is queued (one numbered batch) unless 3 requests are already out; runs again while input remains.
    private func runTick() {
        ticking = false
        if noInput {
            events.removeAll()
            return
        }
        if events.isEmpty {
            return
        }
        if inflight < SolRemoteInput.maxInflight {
            let n = min(events.count, 256)
            let batch = Array(events.prefix(n))
            events.removeFirst(n)
            post(batch)
        }
        if !events.isEmpty {
            ticking = true
            queue.asyncAfter(deadline: .now() + SolRemoteInput.tick) { self.runTick() }
        }
    }

    private func post(_ batch: [[String: Any]]) {
        seq += 1
        inflight += 1
        lastSend = Date()
        let body: [String: Any] = ["sid": sid, "seq": seq, "events": batch]
        let ip = self.ip
        DispatchQueue.global(qos: .userInteractive).async {
            let r = SolNet.shared.agent("POST", ip, "/input", body: body, timeout: 3)
            let none = r.status == 404
            self.queue.async {
                self.inflight -= 1
                if none {
                    self.events.removeAll()
                }
                if none != self.noInput {
                    self.noInput = none
                    DispatchQueue.main.async { self.onNoInput?(none) }
                }
                if !none && !self.events.isEmpty {
                    self.schedule()
                }
            }
        }
    }
}

/// A key that is down while a finger is on it.
private final class SolHoldKey: UIControl {
    private let label = UILabel()
    private let down: () -> Void
    private let up: () -> Void
    private var pressed = false

    init(_ title: String, size: CGFloat, down: @escaping () -> Void, up: @escaping () -> Void) {
        self.down = down
        self.up = up
        super.init(frame: .zero)
        backgroundColor = Sol.surface
        layer.cornerRadius = 10
        layer.borderWidth = 1
        layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
        label.text = title
        label.font = Sol.bold(size)
        label.textColor = Sol.text
        label.textAlignment = .center
        label.frame = bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .button
        addTarget(self, action: #selector(pressDown), for: .touchDown)
        addTarget(self, action: #selector(letGo), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func pressDown() {
        if pressed {
            return
        }
        pressed = true
        backgroundColor = Sol.pressed
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        down()
    }

    @objc private func letGo() {
        if !pressed {
            return
        }
        pressed = false
        backgroundColor = Sol.surface
        up()
    }
}

/// The trackpad: one finger moves the pointer (a little faster when the finger is fast), two fingers scroll, a tap
/// is a click and a two-finger tap a right click.
private final class SolTrackpad: UIView {
    private let input: SolRemoteInput
    private var fingers = Set<UITouch>()
    private var last = CGPoint.zero
    private var most = 0
    private var moved: CGFloat = 0
    private var began: TimeInterval = 0
    private var fx: CGFloat = 0, fy: CGFloat = 0, sy: CGFloat = 0

    init(input: SolRemoteInput) {
        self.input = input
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = Sol.well
        layer.cornerRadius = 12
        layer.borderWidth = 1
        layer.borderColor = Sol.line.resolvedColor(with: traitCollection).cgColor
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func centre() -> CGPoint {
        var x: CGFloat = 0, y: CGFloat = 0
        for t in fingers {
            let p = t.location(in: self)
            x += p.x
            y += p.y
        }
        let n = CGFloat(max(1, fingers.count))
        return CGPoint(x: x / n, y: y / n)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if fingers.isEmpty {
            most = 0
            moved = 0
            began = event?.timestamp ?? 0
            fx = 0
            fy = 0
            sy = 0
        }
        fingers.formUnion(touches)
        most = max(most, fingers.count)
        last = centre()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let c = centre()
        let dx = c.x - last.x, dy = c.y - last.y
        last = c
        moved += abs(dx) + abs(dy)
        if fingers.count == 1 && most == 1 {
            let m = 1.2 + min(hypot(dx, dy) / 6, 2) // a little acceleration
            fx += dx * m
            fy += dy * m
            let mx = Int(fx), my = Int(fy)
            fx -= CGFloat(mx)
            fy -= CGFloat(my)
            input.move(mx, my)
        } else if fingers.count >= 2 {
            sy += dy / 16 // fingers down = scroll up, like a touchpad
            let s = Int(sy)
            sy -= CGFloat(s)
            input.scroll(s)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers.subtract(touches)
        last = centre()
        if fingers.isEmpty {
            let dt = (event?.timestamp ?? 0) - began
            if most == 1 && moved < 8 && dt < 0.25 {
                click("left")
            } else if most == 2 && moved < 14 && dt < 0.35 {
                click("right")
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers.subtract(touches)
        last = centre()
    }

    private func click(_ button: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        input.click(button)
    }
}

final class SolControllerViewController: UIViewController, SolGamePadListener {
    private let host: SolHost
    private let mac: Bool
    private let input: SolRemoteInput
    private let tabs = UISegmentedControl(items: [Sol.s("sol_pad_tab_trackpad"), Sol.s("sol_pad_tab_numpad"), Sol.s("sol_pad_tab_macro"), Sol.s("sol_pad_tab_controller")])
    private let status = Sol.label("", 12, Sol.muted)
    private let body = UIView()
    private var pages: [UIView] = []
    private let macro = SolGamePad(kind: .pad)
    private let controller = SolGamePad(kind: .controller)
    private var noInput = false
    private var keepAlive: Timer?
    private var stickTimer: Timer?
    // the controller as keys and mouse
    private var lookX: CGFloat = 0, lookY: CGFloat = 0, lookFx: CGFloat = 0, lookFy: CGFloat = 0
    private var walk = Set<Int>()
    private var gx = 0.0, gy = 0.0
    private var touchLast: CGPoint?

    init(host: SolHost) {
        self.host = host
        mac = host.os.lowercased() == "mac"
        input = SolRemoteInput(ip: host.ip)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var prefersHomeIndicatorAutoHidden: Bool { return true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Sol.bg
        tabs.selectedSegmentIndex = 0
        tabs.addTarget(self, action: #selector(tabPicked), for: .valueChanged)
        let close = UIButton(type: .system)
        close.setTitle("✕", for: .normal)
        close.titleLabel?.font = Sol.sans(18)
        close.tintColor = Sol.text
        close.accessibilityLabel = Sol.s("sol_pad_close")
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        let top = UIStackView(arrangedSubviews: [tabs, close])
        top.axis = .horizontal
        top.spacing = 8
        top.alignment = .center
        let col = UIStackView(arrangedSubviews: [top, status, body])
        col.axis = .vertical
        col.spacing = 6
        col.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(col)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            col.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            col.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            col.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 40),
        ])

        pages = [trackpad(), numpad(), macro, controller]
        for p in pages {
            p.frame = body.bounds
            p.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            body.addSubview(p)
        }
        for pad in [macro, controller] {
            pad.listener = self
            pad.host = self
            pad.usePc(host.name)
        }
        input.onNoInput = { [weak self] none in
            self?.noInput = none
            self?.note()
        }
        show(0)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
        keepAlive = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in self?.input.keepAlive() }
        stickTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.look() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        keepAlive?.invalidate()
        stickTimer?.invalidate()
        macro.hide()
        controller.hide()
        input.releaseAll()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func tabPicked() {
        show(tabs.selectedSegmentIndex)
    }

    private func show(_ index: Int) {
        tabs.selectedSegmentIndex = index
        input.releaseAll()
        walk.removeAll()
        lookX = 0
        lookY = 0
        for (i, p) in pages.enumerated() {
            if let pad = p as? SolGamePad {
                if i == index { pad.show() } else { pad.hide() }
            } else {
                p.isHidden = i != index
            }
        }
        note()
    }

    private func note() {
        status.textColor = noInput ? Sol.red : Sol.muted
        status.text = noInput ? Sol.s("sol_pad_newer") : host.name + (tabs.selectedSegmentIndex == 3 ? "  ·  " + Sol.s("sol_pad_keys_note") : "")
    }

    // MARK: - Pages

    private func trackpad() -> UIView {
        let left = SolHoldKey(Sol.s("sol_pad_left_click"), size: 13, down: { [input] in input.button("left", true) }, up: { [input] in input.button("left", false) })
        let right = SolHoldKey(Sol.s("sol_pad_right_click"), size: 13, down: { [input] in input.button("right", true) }, up: { [input] in input.button("right", false) })
        let buttons = UIStackView(arrangedSubviews: [left, right])
        buttons.axis = .horizontal
        buttons.spacing = 6
        buttons.distribution = .fillEqually
        buttons.heightAnchor.constraint(equalToConstant: 56).isActive = true
        let col = UIStackView(arrangedSubviews: [SolTrackpad(input: input), buttons])
        col.axis = .vertical
        col.spacing = 6
        return col
    }

    private func numpad() -> UIView {
        let rows: [[(String, Int, CGFloat)]] = [
            [("NumLk", 0x90, 1), ("/", 0x6F, 1), ("*", 0x6A, 1), ("−", 0x6D, 1)],
            [("7", 0x67, 1), ("8", 0x68, 1), ("9", 0x69, 1), ("+", 0x6B, 1)],
            [("4", 0x64, 1), ("5", 0x65, 1), ("6", 0x66, 1), ("⌫", 0x08, 1)],
            [("1", 0x61, 1), ("2", 0x62, 1), ("3", 0x63, 1), ("Enter", 0x0D, 1)],
            [("0", 0x60, 2), (".", 0x6E, 1), ("Tab", 0x09, 1)],
        ]
        let gap: CGFloat = 4
        let col = UIStackView()
        col.axis = .vertical
        col.spacing = gap
        col.distribution = .fillEqually
        var unit: UIView? // a key one column wide: every other key's width follows it
        for row in rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = gap
            for (title, vk, wide) in row {
                let key = SolHoldKey(title, size: 20, down: { [input] in input.key(vk, true) }, up: { [input] in input.key(vk, false) })
                line.addArrangedSubview(key)
                if let unit = unit {
                    // a double key also covers the gap between two columns
                    key.widthAnchor.constraint(equalTo: unit.widthAnchor, multiplier: wide, constant: (wide - 1) * gap).isActive = true
                } else {
                    unit = key
                }
            }
            col.addArrangedSubview(line)
        }
        return col
    }

    // MARK: - The macro pad and the controller (SolGamePadListener)

    func padKey(_ vk: Int, down: Bool) {
        input.key(vk, down)
    }

    func padMouseButton(_ button: Int, down: Bool) {
        input.button(button == 1 ? "left" : button == 2 ? "middle" : "right", down)
    }

    func padScroll(_ notches: Int) {
        input.scroll(notches)
    }

    func padMouseMove(_ dx: Int, _ dy: Int) {
        input.move(dx, dy)
    }

    func padClose(_ pad: SolGamePad) {
        show(0)
    }

    func padExit() {
        dismiss(animated: true)
    }

    func padKeyboard() {
        // no keyboard on this screen: the stream has it
    }

    /// Win+Space on Windows, Ctrl+Space on a Mac.
    func padLanguage() {
        let first = mac ? 0xA2 : 0x5B
        input.key(first, true)
        input.tap(0x20)
        input.key(first, false)
    }

    func padDelay() -> Int {
        return 0
    }

    /// Controller buttons as the keys most PC games use.
    private static let buttonKeys: [Int: Int] = [
        SolPadFlag.a: 0x20,        // Space
        SolPadFlag.b: 0xA2,        // Ctrl
        SolPadFlag.x: 0x45,        // E
        SolPadFlag.y: 0x46,        // F
        SolPadFlag.up: 0x26, SolPadFlag.down: 0x28, SolPadFlag.left: 0x25, SolPadFlag.right: 0x27,
        SolPadFlag.lb: 0x51,       // Q
        SolPadFlag.rb: 0x52,       // R
        SolPadFlag.play: 0x1B,     // Esc
        SolPadFlag.back: 0x09,     // Tab
        SolPadFlag.lsClick: 0xA0,  // Shift
        SolPadFlag.special: 0x5B,  // Win
    ]

    func padButton(_ flag: Int, down: Bool) {
        if flag == SolPadFlag.rsClick {
            input.button("middle", down)
        } else if flag == SolPadFlag.touchpad {
            input.button("left", down)
        } else if let vk = SolControllerViewController.buttonKeys[flag] {
            input.key(vk, down)
        }
    }

    /// The right trigger is the left mouse button (fire), the left one the right button (aim).
    func padTrigger(right: Bool, down: Bool) {
        input.button(right ? "left" : "right", down)
    }

    /// The left stick walks with W A S D; the right stick moves the mouse (see look).
    func padStick(right: Bool, x: CGFloat, y: CGFloat) {
        if right {
            lookX = x
            lookY = y
            return
        }
        var want = Set<Int>()
        if y > 0.4 { want.insert(0x57) }
        if y < -0.4 { want.insert(0x53) }
        if x < -0.4 { want.insert(0x41) }
        if x > 0.4 { want.insert(0x44) }
        for vk in walk.subtracting(want) {
            input.key(vk, false)
        }
        for vk in want.subtracting(walk) {
            input.key(vk, true)
        }
        walk = want
    }

    /// 60 times a second: the right stick's push as mouse movement.
    private func look() {
        if lookX == 0 && lookY == 0 {
            return
        }
        lookFx += lookX * 14
        lookFy -= lookY * 14
        let dx = Int(lookFx), dy = Int(lookFy)
        lookFx -= CGFloat(dx)
        lookFy -= CGFloat(dy)
        input.move(dx, dy)
    }

    /// The touchpad area moves the mouse.
    func padTouch(_ phase: Int, x: CGFloat, y: CGFloat) {
        let p = CGPoint(x: x, y: y)
        if phase == 1, let from = touchLast {
            input.move(Int((p.x - from.x) * 900), Int((p.y - from.y) * 500))
        }
        touchLast = phase == 2 ? nil : p
    }

    /// Aim by tilting the phone.
    func padGyro(x: Double, y: Double, z: Double) {
        gx -= y * 12
        gy -= x * 12
        let dx = Int(gx), dy = Int(gy)
        gx -= Double(dx)
        gy -= Double(dy)
        input.move(dx, dy)
    }
}
