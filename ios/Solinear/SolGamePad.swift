//
//  SolGamePad.swift
//  Solinear for iOS
//
//  Game pad overlay over the whole stream: sticks and buttons the user can move, resize, add, remove and re-map
//  (✎). A button is a key, a mouse button or the wheel; a stick is W/A/S/D, the arrow keys or the mouse.
//  Touches outside the controls fall through to the stream. The layout is kept in the app's settings, and named
//  layouts (presets) can be saved, switched, shared as text and remembered per PC.
//  Kind `controller` adds pads, analog sticks, triggers and gamepad buttons (sent through the gp* callbacks) and
//  a gyro switch.
//

import UIKit
import CoreMotion

protocol SolGamePadListener: AnyObject {
    func padKey(_ vk: Int, down: Bool)             // Windows VK code
    func padMouseButton(_ button: Int, down: Bool) // 1 left, 2 middle, 3 right
    func padScroll(_ notches: Int)                 // + up
    func padMouseMove(_ dx: Int, _ dy: Int)
    func padClose(_ pad: SolGamePad)               // hide the pad
    func padExit()                                 // the red x: leave the stream
    func padKeyboard()
    func padLanguage()                             // switch the host's input language
    func padDelay() -> Int                         // ms to the PC; under 1 = not known
    func padButton(_ flag: Int, down: Bool)        // a controller button flag
    func padTrigger(right: Bool, down: Bool)
    func padStick(right: Bool, x: CGFloat, y: CGFloat) // -1...1, y up positive
    func padTouch(_ phase: Int, x: CGFloat, y: CGFloat) // touchpad: 0 down, 1 move, 2 up; x, y 0...1
    func padGyro(x: Double, y: Double, z: Double)  // rad/s, in screen axes
}

/// Controller button flags, as Moonlight's protocol numbers them.
enum SolPadFlag {
    static let a = 0x1000, b = 0x2000, x = 0x4000, y = 0x8000
    static let up = 0x0001, down = 0x0002, left = 0x0004, right = 0x0008
    static let lb = 0x0100, rb = 0x0200, play = 0x0010, back = 0x0020
    static let lsClick = 0x0040, rsClick = 0x0080, special = 0x0400, touchpad = 0x100000
    static let all = a | b | x | y | up | down | left | right | lb | rb | play | back | lsClick | rsClick | special | touchpad
}

final class SolGamePad: UIView {
    enum Kind: Int { case pad = 0, controller = 1 }

    private static let prefKeys = ["sol.pad_layout", "sol.pad_layout_ctl"]
    static let lookSpeedKey = "sol.look_speed"
    private static let glass = UIColor(hex: 0x29FFFFFF), glassEdge = UIColor(hex: 0x59FFFFFF), amber = UIColor(hex: 0x99FFD54F)

    /// label, action: "k:<vk>" a key, "m:<1|2|3>" a mouse button, "w:<1|-1>" the wheel
    private static let buttonActions: [(String, String)] = [
        ("Left click", "m:1"), ("Right click", "m:3"), ("Middle click", "m:2"), ("Wheel up", "w:1"), ("Wheel down", "w:-1"),
        ("Space", "k:32"), ("Shift", "k:160"), ("Ctrl", "k:162"), ("Alt", "k:164"), ("Tab", "k:9"), ("Esc", "k:27"),
        ("Enter", "k:13"), ("Backspace", "k:8"), ("Q", "k:81"), ("E", "k:69"), ("R", "k:82"), ("F", "k:70"),
        ("G", "k:71"), ("C", "k:67"), ("V", "k:86"), ("Z", "k:90"), ("X", "k:88"), ("B", "k:66"), ("T", "k:84"),
        ("M", "k:77"), ("I", "k:73"), ("W", "k:87"), ("A", "k:65"), ("S", "k:83"), ("D", "k:68"),
        ("1", "k:49"), ("2", "k:50"), ("3", "k:51"), ("4", "k:52"), ("5", "k:53"), ("6", "k:54"),
        ("Up", "k:38"), ("Down", "k:40"), ("Left", "k:37"), ("Right", "k:39"),
        ("F1", "k:112"), ("F2", "k:113"), ("F3", "k:114"), ("F4", "k:115"), ("F5", "k:116"), ("F11", "k:122"),
    ]
    private static let stickActions = [("W A S D", "wasd"), ("Arrow keys", "arrows"), ("Mouse", "mouse")]
    private static let gpStickActions = [("Left stick", "ls"), ("Right stick", "rs"), ("W A S D", "wasd"), ("Arrow keys", "arrows"), ("Mouse", "mouse")]
    private static let padActions = [("Mouse", "mouse")]
    private static let gpPadActions = [("Touchpad", "tp"), ("Mouse", "mouse")]
    private static let gpActions: [(String, String)] = [
        ("Pad A", "g:\(SolPadFlag.a)"), ("Pad B", "g:\(SolPadFlag.b)"), ("Pad X", "g:\(SolPadFlag.x)"), ("Pad Y", "g:\(SolPadFlag.y)"),
        ("D-pad up", "g:\(SolPadFlag.up)"), ("D-pad down", "g:\(SolPadFlag.down)"), ("D-pad left", "g:\(SolPadFlag.left)"), ("D-pad right", "g:\(SolPadFlag.right)"),
        ("LB", "g:\(SolPadFlag.lb)"), ("RB", "g:\(SolPadFlag.rb)"), ("LT", "g:-1"), ("RT", "g:-2"),
        ("L3", "g:\(SolPadFlag.lsClick)"), ("R3", "g:\(SolPadFlag.rsClick)"),
        ("Start", "g:\(SolPadFlag.play)"), ("Back", "g:\(SolPadFlag.back)"), ("Guide", "g:\(SolPadFlag.special)"),
    ]
    /// English action name to its string key, for the names that are words (key names stay as they are).
    private static let names: [String: String] = [
        "Left click": "sol_pad_left_click", "Right click": "sol_pad_right_click", "Middle click": "sol_pad_middle_click",
        "Wheel up": "sol_pad_wheel_up", "Wheel down": "sol_pad_wheel_down", "Arrow keys": "sol_pad_arrow_keys",
        "Mouse": "sol_pad_mouse", "Left stick": "sol_pad_left_stick", "Right stick": "sol_pad_right_stick",
        "Touchpad": "sol_pad_touchpad", "D-pad up": "sol_pad_dpad_up", "D-pad down": "sol_pad_dpad_down",
        "D-pad left": "sol_pad_dpad_left", "D-pad right": "sol_pad_dpad_right",
    ]

    /// One control of the layout.
    fileprivate final class Ctl {
        var type = "btn"     // "stick" | "btn" | "pad" (a touch area)
        var action = "k:32"
        var label = ""
        var toggle = false   // a button: tap to press and stay down, tap again to let go
        var x: CGFloat = 0.5, y: CGFloat = 0.5 // centre, fraction of the pad
        var size: CGFloat = 50
        var view: SolPadControl!

        var json: [String: Any] {
            return ["t": type, "a": action, "l": label, "x": Double(x), "y": Double(y), "s": Int(size), "m": toggle]
        }
    }

    weak var listener: SolGamePadListener?
    /// The view controller that shows this pad's dialogs.
    weak var host: UIViewController?
    let kind: Kind
    private let prefs = UserDefaults.standard
    private let pref: String, presetsKey: String, pcKey: String
    private var pc: String? // the PC this pad drives, for its remembered preset
    private var ctls: [Ctl] = []
    fileprivate var editing = false
    private var selected: Ctl?
    private var gyroOn: Bool
    private let motion = CMMotionManager()
    private var actions: [() -> Void] = []
    private var delayTimer: Timer?

    private let corner = UIStackView()
    private let delayChip = UILabel()
    private let tools = SolGlass(radius: 12, dark: true)
    private let toolsRow = UIStackView()
    private var presetChip: UILabel!
    private var gyroChip: UILabel!
    private let editBar = UIView()
    private let inspector = UIStackView()
    private var lookChip: UILabel!
    private var actionChip: UILabel!
    private var modeChip: UILabel!
    private let sheet = UIScrollView()
    private let sheetBox = UIStackView()
    private var sheetHeight: NSLayoutConstraint!

    init(kind: Kind) {
        self.kind = kind
        pref = SolGamePad.prefKeys[kind.rawValue]
        presetsKey = pref.replacingOccurrences(of: "pad_layout", with: "pad_presets")
        pcKey = pref.replacingOccurrences(of: "pad_layout", with: "pad_preset_pc")
        gyroOn = kind != .pad && UserDefaults.standard.bool(forKey: "sol.pad_gyro")
        super.init(frame: .zero)
        isHidden = true
        isMultipleTouchEnabled = true
        overrideUserInterfaceStyle = .dark
        buildBars()
        buildEditBar()
        buildSheet()

        let saved = (prefs.string(forKey: pref).flatMap { SolGamePad.parseArray($0) }) ?? []
        load(saved.isEmpty ? defaults() : saved)
        let ps = presets()
        putPresets(ps)
        presetChip.text = "▾ " + SolGamePad.curName(ps)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Only its controls and bars take a finger; while editing nothing reaches the stream.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self && !editing ? nil : hit
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if editing {
            select(nil) // a tap on empty space deselects
        }
    }

    // MARK: - Showing and hiding

    func show() {
        isHidden = false
        setNeedsLayout()
        listenGyro()
        delayTimer?.invalidate()
        delayTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.showDelay() }
        showDelay()
    }

    func hide() {
        releaseAll()
        if editing {
            setEditing(false)
        }
        sheet.isHidden = true
        tools.isHidden = true
        isHidden = true
        listenGyro()
        delayTimer?.invalidate()
        delayTimer = nil
    }

    /// "● 12 ms" on the bar, every two seconds while the pad shows.
    private func showDelay() {
        let ms = isHidden ? 0 : (listener?.padDelay() ?? 0)
        delayChip.isHidden = ms <= 0
        if ms > 0 {
            let t = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: UIColor(hex: 0xFF9BE3B4)])
            t.append(NSAttributedString(string: Sol.s("sol_ms", ms) + " ", attributes: [.foregroundColor: UIColor.white]))
            delayChip.attributedText = t
        }
    }

    // MARK: - Bars

    private func on<V: UIView>(_ view: V, _ action: @escaping () -> Void) -> V {
        view.tag = actions.count
        actions.append(action)
        view.isUserInteractionEnabled = true
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        return view
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if let i = g.view?.tag, i < actions.count {
            actions[i]()
        }
    }

    /// A 34 pt square glass button of a bar.
    private func round(_ s: String, _ name: String, size: CGFloat = 13, _ action: @escaping () -> Void) -> UILabel {
        let t = UILabel()
        t.text = s
        t.font = Sol.sans(size)
        t.textColor = .white
        t.textAlignment = .center
        t.backgroundColor = UIColor(hex: 0x1AFFFFFF)
        t.layer.cornerRadius = 8
        t.layer.masksToBounds = true
        t.accessibilityLabel = name
        t.isAccessibilityElement = true
        t.accessibilityTraits = .button
        t.widthAnchor.constraint(equalToConstant: 34).isActive = true
        t.heightAnchor.constraint(equalToConstant: 34).isActive = true
        return on(t, action)
    }

    private func chip(_ s: String, _ action: (() -> Void)?) -> UILabel {
        let t = SolPadChip()
        t.text = s
        t.font = Sol.sans(11)
        t.textColor = UIColor(hex: 0xFFEEEEEE)
        t.textAlignment = .center
        if let action = action {
            t.backgroundColor = UIColor(hex: 0x1AFFFFFF)
            t.layer.cornerRadius = 8
            t.layer.masksToBounds = true
            return on(t, action)
        }
        return t
    }

    /// Top centre: a tiny glass bar (delay, ≡, red x); ≡ unfolds a second row with the presets, gyro, language,
    /// edit, keyboard and hide.
    private func buildBars() {
        corner.axis = .vertical
        corner.alignment = .center
        corner.spacing = 6
        corner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(corner)

        let bar = SolGlass(radius: 12, dark: true)
        let barRow = UIStackView()
        barRow.axis = .horizontal
        barRow.alignment = .center
        barRow.spacing = 6
        barRow.translatesAutoresizingMaskIntoConstraints = false
        bar.content.addSubview(barRow)
        delayChip.font = Sol.mono(11)
        delayChip.isHidden = true
        barRow.addArrangedSubview(delayChip)
        barRow.addArrangedSubview(round("≡", Sol.s("sol_pad_more_buttons")) { [weak self] in self?.fold() })
        let x = round("✕", Sol.s("sol_sc_quit")) { [weak self] in
            self?.setEditing(false)
            self?.releaseAll()
            self?.listener?.padExit()
        }
        x.backgroundColor = Sol.red
        barRow.addArrangedSubview(x)

        toolsRow.axis = .horizontal
        toolsRow.alignment = .center
        toolsRow.spacing = 6
        toolsRow.translatesAutoresizingMaskIntoConstraints = false
        tools.content.addSubview(toolsRow)
        tools.isHidden = true
        let preset = SolPadChip()
        preset.font = Sol.bold(12)
        preset.textColor = .white
        preset.textAlignment = .center
        preset.lineBreakMode = .byTruncatingTail
        preset.backgroundColor = UIColor(hex: 0x1AFFFFFF)
        preset.layer.cornerRadius = 8
        preset.layer.masksToBounds = true
        preset.accessibilityLabel = Sol.s("sol_pad_presets")
        preset.widthAnchor.constraint(lessThanOrEqualToConstant: 130).isActive = true
        preset.heightAnchor.constraint(equalToConstant: 34).isActive = true
        presetChip = on(preset) { [weak self] in self?.toggleSheet() }
        toolsRow.addArrangedSubview(presetChip)
        gyroChip = round("⟲", Sol.s("sol_pad_gyro")) { [weak self] in
            guard let self = self else { return }
            self.setGyro(!self.gyroOn)
        }
        if kind != .pad {
            toolsRow.addArrangedSubview(gyroChip)
            paintGyro()
        }
        toolsRow.addArrangedSubview(round("A/中", Sol.s("sol_pad_lang"), size: 10) { [weak self] in self?.listener?.padLanguage() })
        // the edit bar takes the row's place
        toolsRow.addArrangedSubview(round("✎", Sol.s("sol_pad_edit")) { [weak self] in
            guard let self = self else { return }
            if !self.editing { self.fold() }
            self.setEditing(!self.editing)
        })
        toolsRow.addArrangedSubview(round("⌨", Sol.s("sol_sc_keyboard")) { [weak self] in
            self?.fold()
            self?.listener?.padKeyboard()
        })
        toolsRow.addArrangedSubview(round("⌄", Sol.s("sol_pad_hide")) { [weak self] in
            guard let self = self else { return }
            self.listener?.padClose(self)
        })

        corner.addArrangedSubview(bar)
        corner.addArrangedSubview(tools)
        NSLayoutConstraint.activate([
            barRow.topAnchor.constraint(equalTo: bar.topAnchor, constant: 4),
            barRow.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -4),
            barRow.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            barRow.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            toolsRow.topAnchor.constraint(equalTo: tools.topAnchor, constant: 4),
            toolsRow.bottomAnchor.constraint(equalTo: tools.bottomAnchor, constant: -4),
            toolsRow.leadingAnchor.constraint(equalTo: tools.leadingAnchor, constant: 8),
            toolsRow.trailingAnchor.constraint(equalTo: tools.trailingAnchor, constant: -8),
            corner.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            corner.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    private func fold() {
        tools.isHidden.toggle()
        if tools.isHidden {
            sheet.isHidden = true
        }
    }

    /// Edit mode: what to add, look speed, reset, done; and the selected control's settings.
    private func buildEditBar() {
        editBar.backgroundColor = UIColor(hex: 0xD90B0B0D)
        editBar.layer.cornerRadius = 12
        editBar.layer.borderWidth = 1
        editBar.layer.borderColor = UIColor(hex: 0x2EFFFFFF).cgColor
        editBar.isHidden = true
        editBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(editBar)

        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.addArrangedSubview(chip(Sol.s("sol_pad_add_button")) { [weak self] in self?.add("btn") })
        row.addArrangedSubview(chip(Sol.s("sol_pad_add_stick")) { [weak self] in self?.add("stick") })
        if kind != .pad {
            row.addArrangedSubview(chip(Sol.s("sol_pad_add_pad")) { [weak self] in self?.add("pad") })
        }
        row.addArrangedSubview(chip(Sol.s("sol_pad_look_minus")) { [weak self] in self?.look(-0.25) })
        lookChip = chip("", nil)
        row.addArrangedSubview(lookChip)
        row.addArrangedSubview(chip(Sol.s("sol_pad_look_plus")) { [weak self] in self?.look(0.25) })
        row.addArrangedSubview(chip(Sol.s("sol_pad_reset")) { [weak self] in
            guard let self = self else { return }
            self.load(self.defaults())
            self.save()
        })
        row.addArrangedSubview(chip(Sol.s("sol_pad_done")) { [weak self] in self?.setEditing(false) })

        inspector.axis = .horizontal
        inspector.spacing = 6
        actionChip = chip("", { [weak self] in self?.pickAction() })
        inspector.addArrangedSubview(actionChip)
        modeChip = chip("", { [weak self] in
            guard let self = self, let k = self.selected, let b = k.view as? SolPadButton else { return }
            b.release()
            k.toggle.toggle()
            self.save()
            self.select(k)
        })
        inspector.addArrangedSubview(modeChip)
        inspector.addArrangedSubview(chip(Sol.s("sol_pad_label")) { [weak self] in self?.editLabel() })
        inspector.addArrangedSubview(chip(Sol.s("sol_pad_smaller")) { [weak self] in self?.resize(-8) })
        inspector.addArrangedSubview(chip(Sol.s("sol_pad_bigger")) { [weak self] in self?.resize(8) })
        inspector.addArrangedSubview(chip(Sol.s("sol_pad_delete")) { [weak self] in self?.deleteSelected() })

        // each row scrolls sideways when the phone is too narrow for it
        let rows = UIStackView(arrangedSubviews: [scrolling(row), scrolling(inspector)])
        rows.axis = .vertical
        rows.alignment = .center
        rows.spacing = 6
        rows.translatesAutoresizingMaskIntoConstraints = false
        editBar.addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: editBar.topAnchor, constant: 8),
            rows.bottomAnchor.constraint(equalTo: editBar.bottomAnchor, constant: -8),
            rows.leadingAnchor.constraint(equalTo: editBar.leadingAnchor, constant: 8),
            rows.trailingAnchor.constraint(equalTo: editBar.trailingAnchor, constant: -8),
            editBar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 54),
            editBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            editBar.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -16),
        ])
    }

    private func scrolling(_ row: UIStackView) -> UIScrollView {
        let s = UIScrollView()
        s.showsHorizontalScrollIndicator = false
        row.translatesAutoresizingMaskIntoConstraints = false
        s.addSubview(row)
        let wide = s.widthAnchor.constraint(equalTo: row.widthAnchor)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: s.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: s.contentLayoutGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: s.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: s.contentLayoutGuide.trailingAnchor),
            s.heightAnchor.constraint(equalTo: row.heightAnchor),
            wide,
        ])
        return s
    }

    // MARK: - Layout model

    private static func parseArray(_ text: String) -> [[String: Any]]? {
        guard let data = text.data(using: .utf8) else {
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
    }

    private static func text(_ json: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else {
            return ""
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func defaults() -> [[String: Any]] {
        if kind != .pad {
            return controllerDefaults()
        }
        var a: [[String: Any]] = [["t": "stick", "x": 0.13, "y": 0.74, "s": 120, "a": "wasd"]]
        for b in [("A", "k:32", 0.86, 0.84), ("B", "k:69", 0.93, 0.72), ("X", "k:82", 0.79, 0.72), ("Y", "k:70", 0.86, 0.60)] {
            a.append(["t": "btn", "l": b.0, "a": b.1, "x": b.2, "y": b.3, "s": 50])
        }
        return a
    }

    /// Deck-style layout (fractions of the pad, sideways): bumpers and triggers on top, back buttons between them.
    private func controllerDefaults() -> [[String: Any]] {
        let d: [(String, String, String, Double, Double, Int)] = [
            ("btn", "LB", "g:\(SolPadFlag.lb)", 0.07, 0.08, 44), ("btn", "LT", "g:-1", 0.19, 0.08, 44),
            ("btn", "L4", "k:160", 0.31, 0.08, 40), ("btn", "R4", "k:162", 0.69, 0.08, 40),
            ("btn", "RT", "g:-2", 0.81, 0.08, 44), ("btn", "RB", "g:\(SolPadFlag.rb)", 0.93, 0.08, 44),
            ("stick", "", "ls", 0.10, 0.38, 90), ("stick", "", "rs", 0.90, 0.76, 90),
            ("btn", "↑", "g:\(SolPadFlag.up)", 0.10, 0.66, 36), ("btn", "↓", "g:\(SolPadFlag.down)", 0.10, 0.90, 36),
            ("btn", "←", "g:\(SolPadFlag.left)", 0.04, 0.78, 36), ("btn", "→", "g:\(SolPadFlag.right)", 0.16, 0.78, 36),
            ("pad", "", "tp", 0.33, 0.68, 140), ("pad", "", "mouse", 0.67, 0.68, 140),
            ("btn", "Y", "g:\(SolPadFlag.y)", 0.90, 0.22, 40), ("btn", "A", "g:\(SolPadFlag.a)", 0.90, 0.50, 40),
            ("btn", "X", "g:\(SolPadFlag.x)", 0.84, 0.36, 40), ("btn", "B", "g:\(SolPadFlag.b)", 0.96, 0.36, 40),
            ("btn", "Back", "g:\(SolPadFlag.back)", 0.43, 0.30, 34), ("btn", "Start", "g:\(SolPadFlag.play)", 0.57, 0.30, 34),
        ]
        return d.map { ["t": $0.0, "l": $0.1, "a": $0.2, "x": $0.3, "y": $0.4, "s": $0.5] }
    }

    private func load(_ a: [[String: Any]]) {
        for k in ctls { k.view.removeFromSuperview() }
        ctls.removeAll()
        for o in a {
            let k = Ctl()
            k.type = o["t"] as? String ?? "btn"
            k.action = o["a"] as? String ?? (k.type == "stick" ? "wasd" : k.type == "pad" ? "mouse" : "k:32")
            k.label = o["l"] as? String ?? ""
            k.toggle = o["m"] as? Bool ?? false
            k.x = CGFloat((o["x"] as? NSNumber)?.doubleValue ?? 0.5)
            k.y = CGFloat((o["y"] as? NSNumber)?.doubleValue ?? 0.5)
            let size = (o["s"] as? NSNumber)?.doubleValue ?? (k.type == "stick" ? 120 : 50)
            k.size = CGFloat(max(32, min(220, size)))
            attach(k)
        }
        select(nil)
    }

    private func layoutJson() -> [[String: Any]] {
        return ctls.map { $0.json }
    }

    /// Saves the live layout, and into the current preset too.
    private func save() {
        let a = layoutJson()
        prefs.set(SolGamePad.text(a), forKey: pref)
        var p = presets()
        var list = SolGamePad.list(p)
        let i = SolGamePad.cur(p)
        if i < list.count {
            list[i]["c"] = a
            p["list"] = list
        }
        putPresets(p)
    }

    private func attach(_ k: Ctl) {
        let v: SolPadControl = k.type == "stick" ? SolPadStick(pad: self, ctl: k) : k.type == "pad" ? SolPadArea(pad: self, ctl: k) : SolPadButton(pad: self, ctl: k)
        k.view = v
        insertSubview(v, at: 0) // under the bars
        ctls.append(k)
        place(k)
    }

    /// Puts a control at its centre fractions, kept fully on the pad (and clear of the screen's edges).
    fileprivate func place(_ k: Ctl) {
        let area = safeAreaLayoutGuide.layoutFrame
        if area.width <= 0 || area.height <= 0 {
            return
        }
        let px = k.size
        let x = max(0, min(area.width - px, k.x * area.width - px / 2))
        let y = max(0, min(area.height - px, k.y * area.height - px / 2))
        k.view.frame = CGRect(x: area.minX + x, y: area.minY + y, width: px, height: px)
        k.view.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for k in ctls { place(k) }
        sheetHeight.constant = max(120, bounds.height - 130)
    }

    // MARK: - Editing

    private func setEditing(_ on: Bool) {
        if on {
            releaseAll()
        }
        editing = on
        editBar.isHidden = !on
        sheet.isHidden = true
        select(nil)
        updateLook()
        for k in ctls { k.view.setNeedsDisplay() }
    }

    fileprivate func select(_ k: Ctl?) {
        selected = editing ? k : nil
        for c in ctls {
            c.view.alpha = selected == nil || c === selected ? 1 : 0.55
        }
        inspector.superview?.isHidden = selected == nil
        if let s = selected {
            actionChip.text = Sol.s("sol_pad_does", actionName(s))
            modeChip.isHidden = !(s.view is SolPadButton)
            modeChip.text = Sol.s(s.toggle ? "sol_pad_mode_toggle" : "sol_pad_mode_hold")
        }
    }

    private func add(_ type: String) {
        let k = Ctl()
        k.type = type
        k.action = type == "stick" || type == "pad" ? "mouse" : "m:1"
        k.x = 0.5
        k.y = 0.62
        k.size = type == "stick" ? 120 : type == "pad" ? 140 : 50
        attach(k)
        save()
        select(k)
    }

    private func deleteSelected() {
        guard let k = selected else { return }
        k.view.removeFromSuperview()
        ctls.removeAll { $0 === k }
        save()
        select(nil)
    }

    private func resize(_ by: CGFloat) {
        guard let k = selected else { return }
        k.size = max(32, min(220, k.size + by))
        place(k)
        save()
    }

    private func pickAction() {
        guard let k = selected else { return }
        let list = actions(k)
        let title = Sol.s(k.type == "stick" ? "sol_pad_stick_does" : k.type == "pad" ? "sol_pad_pad_does" : "sol_pad_button_does")
        let picker = SolPadPicker(title: title, items: list.map { tr($0.0) }) { [weak self] i in
            k.action = list[i].1
            k.view.relabel()
            k.view.setNeedsDisplay()
            self?.save()
            self?.select(k)
        }
        host?.present(picker, animated: true)
    }

    private func editLabel() {
        guard let k = selected, k.view is SolPadButton else { return }
        ask(Sol.s("sol_pad_label_title"), k.label, hint: actionName(k), max: SolGamePad.maxLabel) { [weak self] text in
            k.label = text
            k.view.relabel()
            self?.save()
        }
    }

    private func ask(_ title: String, _ text: String, hint: String?, max: Int, _ done: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.text = text
            f.placeholder = hint
        }
        alert.addAction(UIAlertAction(title: Sol.s("sol_pad_cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: Sol.s("sol_pad_ok"), style: .default) { [weak alert] _ in
            let t = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces)
            done(String(t.prefix(max)))
        })
        host?.present(alert, animated: true)
    }

    private var lookSpeed: Double {
        let v = prefs.double(forKey: SolGamePad.lookSpeedKey)
        return v > 0 ? v : 1.5
    }

    private func look(_ by: Double) {
        prefs.set(max(0.25, min(6, lookSpeed + by)), forKey: SolGamePad.lookSpeedKey)
        updateLook()
    }

    private func updateLook() {
        lookChip.text = Sol.s("sol_pad_look", lookSpeed)
    }

    private func actions(_ k: Ctl) -> [(String, String)] {
        return SolGamePad.actions(k.type, kind)
    }

    private static func actions(_ type: String, _ kind: Kind) -> [(String, String)] {
        if type == "stick" { return kind == .controller ? gpStickActions : stickActions }
        if type == "pad" { return kind == .controller ? gpPadActions : padActions }
        return kind == .controller ? gpActions + buttonActions : buttonActions
    }

    private func tr(_ name: String) -> String {
        return SolGamePad.names[name].map { Sol.s($0) } ?? name
    }

    fileprivate func actionName(_ k: Ctl) -> String {
        return actions(k).first { $0.1 == k.action }.map { tr($0.0) } ?? k.action
    }

    // MARK: - Presets: named layouts, kept on the phone

    static let sharePrefix = "solinear-pad1:"
    static let maxPresets = 20, maxName = 24, maxCtls = 60, maxLabel = 16

    private static func list(_ p: [String: Any]) -> [[String: Any]] {
        return p["list"] as? [[String: Any]] ?? []
    }

    /// {"cur": name, "list": [{"n": name, "c": [controls]}]}; the first time, one preset holding the live layout.
    private func presets() -> [String: Any] {
        var p: [String: Any] = [:]
        if let data = prefs.string(forKey: presetsKey)?.data(using: .utf8),
           let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            p = o
        }
        if SolGamePad.list(p).isEmpty {
            let n = Sol.s("sol_pad_preset_default")
            p = ["cur": n, "list": [["n": n, "c": layoutJson()]]]
        }
        return p
    }

    private func putPresets(_ p: [String: Any]) {
        prefs.set(SolGamePad.text(p), forKey: presetsKey)
    }

    /// Index of a name in the list, ignoring case; nil if none.
    private static func find(_ l: [[String: Any]], _ name: String) -> Int? {
        return l.firstIndex { ($0["n"] as? String ?? "").caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func cur(_ p: [String: Any]) -> Int {
        return find(list(p), p["cur"] as? String ?? "") ?? 0
    }

    private static func curName(_ p: [String: Any]) -> String {
        let l = list(p)
        return l.isEmpty ? "" : (l[cur(p)]["n"] as? String ?? "")
    }

    /// base, else "base 2", "base 3"… whichever is free, kept within maxName.
    private static func unique(_ l: [[String: Any]], _ base: String) -> String {
        let b = String(base.trimmingCharacters(in: .whitespaces).prefix(maxName))
        var n = b
        var k = 2
        while find(l, n) != nil {
            n = String(b.prefix(maxName - 1 - String(k).count)) + " \(k)"
            k += 1
        }
        return n
    }

    private func pcMap() -> [String: String] {
        guard let data = prefs.string(forKey: pcKey)?.data(using: .utf8) else {
            return [:]
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
    }

    private func switchTo(_ presets: [String: Any], _ i: Int, remember: Bool) {
        var p = presets
        let l = SolGamePad.list(p)
        guard i < l.count else { return }
        let n = l[i]["n"] as? String ?? ""
        releaseAll()
        p["cur"] = n
        putPresets(p)
        load(l[i]["c"] as? [[String: Any]] ?? defaults())
        prefs.set(SolGamePad.text(layoutJson()), forKey: pref)
        if remember, let pc = pc {
            var m = pcMap()
            m[pc] = n
            prefs.set(SolGamePad.text(m), forKey: pcKey)
        }
        presetChip.text = "▾ " + n
    }

    /// The PC this pad drives: picks the preset last used on it.
    func usePc(_ name: String?) {
        pc = name
        guard let name = name, let want = pcMap()[name], !want.isEmpty else { return }
        let p = presets()
        if let i = SolGamePad.find(SolGamePad.list(p), want), i != SolGamePad.cur(p) {
            switchTo(p, i, remember: false)
        }
    }

    /// The presets list, under the two bars.
    private func buildSheet() {
        sheet.backgroundColor = UIColor(hex: 0xE60B0B0D)
        sheet.layer.cornerRadius = 12
        sheet.layer.borderWidth = 1
        sheet.layer.borderColor = UIColor(hex: 0x2EFFFFFF).cgColor
        sheet.isHidden = true
        sheet.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sheet)
        sheetBox.axis = .vertical
        sheetBox.spacing = 2
        sheetBox.translatesAutoresizingMaskIntoConstraints = false
        sheet.addSubview(sheetBox)
        let tall = sheet.heightAnchor.constraint(equalTo: sheetBox.heightAnchor, constant: 16)
        tall.priority = .defaultLow
        sheetHeight = sheet.heightAnchor.constraint(lessThanOrEqualToConstant: 300)
        NSLayoutConstraint.activate([
            sheet.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 104),
            sheet.centerXAnchor.constraint(equalTo: centerXAnchor),
            sheet.widthAnchor.constraint(equalToConstant: 300),
            tall, sheetHeight,
            sheetBox.topAnchor.constraint(equalTo: sheet.contentLayoutGuide.topAnchor, constant: 8),
            sheetBox.bottomAnchor.constraint(equalTo: sheet.contentLayoutGuide.bottomAnchor, constant: -8),
            sheetBox.leadingAnchor.constraint(equalTo: sheet.frameLayoutGuide.leadingAnchor, constant: 8),
            sheetBox.trailingAnchor.constraint(equalTo: sheet.frameLayoutGuide.trailingAnchor, constant: -8),
        ])
    }

    private func toggleSheet() {
        if !sheet.isHidden {
            sheet.isHidden = true
            return
        }
        fillSheet()
        sheet.isHidden = false
    }

    private func fillSheet() {
        sheetBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let p = presets()
        let l = SolGamePad.list(p)
        let cur = SolGamePad.cur(p)
        let head = Sol.label("  " + Sol.s("sol_pad_presets").uppercased(), 11, Sol.muted)
        sheetBox.addArrangedSubview(head)
        for (i, o) in l.enumerated() {
            let n = o["n"] as? String ?? ""
            let name = Sol.label((i == cur ? "  ●  " : "  ○  ") + n, 13, Sol.text, bold: i == cur)
            name.lineBreakMode = .byTruncatingTail
            name.heightAnchor.constraint(equalToConstant: 44).isActive = true
            let more = UILabel()
            more.text = "⋯"
            more.font = Sol.sans(16)
            more.textColor = UIColor(hex: 0xFFAAAAAA)
            more.textAlignment = .center
            more.accessibilityLabel = Sol.s("sol_pad_preset_more", n)
            more.widthAnchor.constraint(equalToConstant: 44).isActive = true
            let row = UIStackView(arrangedSubviews: [
                on(name) { [weak self] in
                    guard let self = self else { return }
                    self.sheet.isHidden = true
                    self.switchTo(self.presets(), i, remember: true)
                },
                on(more) { [weak self] in self?.presetMenu(i, canDelete: l.count > 1) },
            ])
            row.axis = .horizontal
            if i == cur {
                row.backgroundColor = UIColor(hex: 0x1AFFFFFF)
                row.layer.cornerRadius = 8
            }
            sheetBox.addArrangedSubview(row)
        }
        let line = UIView()
        line.backgroundColor = UIColor(hex: 0x24FFFFFF)
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        sheetBox.setCustomSpacing(6, after: sheetBox.arrangedSubviews.last!)
        sheetBox.addArrangedSubview(line)
        sheetBox.setCustomSpacing(6, after: line)
        let add = chip(Sol.s("sol_pad_preset_new")) { [weak self] in self?.addCopy() }
        add.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        sheetBox.addArrangedSubview(add)
        let paste = chip(Sol.s("sol_pad_preset_paste")) { [weak self] in self?.paste() }
        paste.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        sheetBox.addArrangedSubview(paste)
        if let pc = pc {
            let hint = Sol.label("  " + Sol.s("sol_pad_preset_remembered", pc), 11, Sol.muted)
            hint.numberOfLines = 0
            sheetBox.addArrangedSubview(hint)
        }
    }

    /// A preset's ⋯: rename, copy as text, delete.
    private func presetMenu(_ at: Int, canDelete: Bool) {
        let l = SolGamePad.list(presets())
        guard at < l.count else { return }
        let menu = UIAlertController(title: l[at]["n"] as? String, message: nil, preferredStyle: .alert)
        menu.addAction(UIAlertAction(title: Sol.s("sol_pad_preset_rename"), style: .default) { _ in self.rename(at) })
        menu.addAction(UIAlertAction(title: Sol.s("sol_pad_preset_copy"), style: .default) { _ in self.copy(at) })
        if canDelete {
            menu.addAction(UIAlertAction(title: Sol.s("sol_pad_delete"), style: .destructive) { _ in self.deletePreset(at) })
        }
        menu.addAction(UIAlertAction(title: Sol.s("sol_pad_cancel"), style: .cancel))
        host?.present(menu, animated: true)
    }

    private func addCopy() {
        var p = presets()
        var l = SolGamePad.list(p)
        if l.count >= SolGamePad.maxPresets {
            toast(Sol.s("sol_pad_preset_full"))
            return
        }
        let n = SolGamePad.unique(l, Sol.s("sol_pad_preset_copy_name", SolGamePad.curName(p)))
        l.append(["n": n, "c": layoutJson()])
        p["list"] = l
        switchTo(p, l.count - 1, remember: true)
        fillSheet()
        rename(l.count - 1)
    }

    private func rename(_ at: Int) {
        let l0 = SolGamePad.list(presets())
        guard at < l0.count else { return }
        let old = l0[at]["n"] as? String ?? ""
        ask(Sol.s("sol_pad_preset_name"), old, hint: nil, max: SolGamePad.maxName) { [weak self] n in
            guard let self = self else { return }
            var p = self.presets()
            var l = SolGamePad.list(p)
            if n.isEmpty || n == old || at >= l.count {
                return
            }
            if let other = SolGamePad.find(l, n), other != at {
                self.toast(Sol.s("sol_pad_preset_taken"))
                return
            }
            if at == SolGamePad.cur(p) {
                p["cur"] = n
                self.presetChip.text = "▾ " + n
            }
            l[at]["n"] = n
            p["list"] = l
            // keep each PC's choice pointing at the renamed preset
            var m = self.pcMap()
            for (key, value) in m where value.caseInsensitiveCompare(old) == .orderedSame {
                m[key] = n
            }
            self.prefs.set(SolGamePad.text(m), forKey: self.pcKey)
            self.putPresets(p)
            if !self.sheet.isHidden { self.fillSheet() }
        }
    }

    private func deletePreset(_ at: Int) {
        let l0 = SolGamePad.list(presets())
        guard at < l0.count else { return }
        let alert = UIAlertController(title: Sol.s("sol_pad_preset_delete_q", l0[at]["n"] as? String ?? ""),
                                      message: Sol.s("sol_pad_preset_delete_sub"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Sol.s("sol_pad_delete"), style: .destructive) { _ in
            var p = self.presets()
            var l = SolGamePad.list(p)
            if l.count < 2 || at >= l.count {
                return
            }
            let wasCur = at == SolGamePad.cur(p)
            l.remove(at: at)
            p["list"] = l
            if wasCur { self.switchTo(p, 0, remember: true) } else { self.putPresets(p) }
            self.fillSheet()
        })
        alert.addAction(UIAlertAction(title: Sol.s("sol_pad_cancel"), style: .cancel))
        host?.present(alert, animated: true)
    }

    private func copy(_ at: Int) {
        let l = SolGamePad.list(presets())
        guard at < l.count else { return }
        let shared: [String: Any] = ["k": kind.rawValue, "n": l[at]["n"] as? String ?? "", "c": l[at]["c"] as? [[String: Any]] ?? []]
        UIPasteboard.general.string = SolGamePad.sharePrefix + SolGamePad.text(shared)
        toast(Sol.s("sol_pad_preset_copied"))
        fillSheet()
    }

    private func paste() {
        guard let incoming = SolGamePad.parseShared(UIPasteboard.general.string) else {
            toast(Sol.s("sol_pad_preset_bad_text"))
            return
        }
        if incoming.kind != kind.rawValue {
            toast(Sol.s("sol_pad_preset_wrong_kind"))
            return
        }
        var p = presets()
        var l = SolGamePad.list(p)
        if l.count >= SolGamePad.maxPresets {
            toast(Sol.s("sol_pad_preset_full"))
            return
        }
        let n = SolGamePad.unique(l, incoming.name.isEmpty ? Sol.s("sol_pad_preset_pasted_name") : incoming.name)
        l.append(["n": n, "c": incoming.controls])
        p["list"] = l
        switchTo(p, l.count - 1, remember: true)
        fillSheet()
        toast(Sol.s("sol_pad_preset_pasted", n))
    }

    /// Reads a layout someone shared ("solinear-pad1:" + JSON). Text from elsewhere: only known control types and
    /// actions for its pad kind, at most maxCtls controls, numbers kept in range. nil if it is not one.
    static func parseShared(_ text: String?) -> (kind: Int, name: String, controls: [[String: Any]])? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), t.hasPrefix(sharePrefix), t.count <= 100_000,
              let data = String(t.dropFirst(sharePrefix.count)).data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let k = (o["k"] as? NSNumber)?.intValue, let kind = Kind(rawValue: k),
              let c = o["c"] as? [[String: Any]], c.count <= maxCtls else {
            return nil
        }
        func range(_ v: Any?, _ lo: Double, _ hi: Double, _ fallback: Double) -> Double {
            let d = (v as? NSNumber)?.doubleValue ?? fallback
            return d.isNaN ? lo : max(lo, min(hi, d))
        }
        var out: [[String: Any]] = []
        for item in c {
            guard let type = item["t"] as? String, let action = item["a"] as? String else {
                return nil
            }
            if type != "btn" && type != "stick" && !(type == "pad" && kind != .pad) {
                return nil
            }
            if !actions(type, kind).contains(where: { $0.1 == action }) {
                return nil
            }
            out.append(["t": type, "a": action, "l": String((item["l"] as? String ?? "").prefix(maxLabel)),
                        "x": range(item["x"], 0, 1, 0.5), "y": range(item["y"], 0, 1, 0.5),
                        "s": Int(range(item["s"], 32, 220, 50)), "m": item["m"] as? Bool ?? false])
        }
        let name = String((o["n"] as? String ?? "").trimmingCharacters(in: .whitespaces).prefix(maxName))
        return (k, name, out)
    }

    private func toast(_ s: String) {
        let alert = UIAlertController(title: nil, message: s, preferredStyle: .alert)
        host?.present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { alert.dismiss(animated: true) }
    }

    // MARK: - Gyro

    private func setGyro(_ on: Bool) {
        gyroOn = on
        prefs.set(on, forKey: "sol.pad_gyro")
        paintGyro()
        listenGyro()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func paintGyro() {
        gyroChip.backgroundColor = gyroOn ? UIColor(hex: 0xCCFFD54F) : UIColor(hex: 0x1AFFFFFF)
        gyroChip.textColor = gyroOn ? .black : .white
    }

    private func listenGyro() {
        motion.stopGyroUpdates()
        guard kind != .pad, gyroOn, !isHidden, window != nil, motion.isGyroAvailable else {
            return
        }
        motion.gyroUpdateInterval = 1.0 / 60
        motion.startGyroUpdates(to: .main) { [weak self] data, _ in
            guard let self = self, let r = data?.rotationRate else { return }
            var x = r.x, y = r.y
            // device axes to screen axes (upright to the way the phone is held)
            switch self.window?.windowScene?.interfaceOrientation {
            case .landscapeRight: (x, y) = (-y, x)
            case .landscapeLeft: (x, y) = (y, -x)
            case .portraitUpsideDown: (x, y) = (-x, -y)
            default: break
            }
            self.listener?.padGyro(x: x, y: y, z: r.z)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            motion.stopGyroUpdates()
            releaseAll()
            delayTimer?.invalidate()
        }
    }

    // MARK: - Playing

    /// Lets go of every key and button that is down.
    func releaseAll() {
        for k in ctls { k.view.letGo() }
    }

    fileprivate func press(_ action: String, _ down: Bool) {
        guard action.count > 2, let v = Int(action.dropFirst(2)) else { return }
        switch action.first ?? " " {
        case "k": listener?.padKey(v, down: down)
        case "m": listener?.padMouseButton(v, down: down)
        case "w": if down { listener?.padScroll(v) }
        case "g":
            if v == -1 || v == -2 {
                listener?.padTrigger(right: v == -2, down: down)
            } else {
                listener?.padButton(v, down: down)
            }
        default: break
        }
    }

    fileprivate var lookFactor: CGFloat { return CGFloat(lookSpeed) }

    // In edit mode a control is dragged to move it; a tap selects it.
    private var editLast = CGPoint.zero, editMoved: CGFloat = 0

    /// Returns true while editing (the control then does nothing itself).
    fileprivate func editTouch(_ k: Ctl, _ phase: UITouch.Phase, _ t: UITouch) -> Bool {
        if !editing {
            return false
        }
        let p = t.location(in: self)
        switch phase {
        case .began:
            editLast = p
            editMoved = 0
        case .moved:
            let dx = p.x - editLast.x, dy = p.y - editLast.y
            editLast = p
            editMoved += abs(dx) + abs(dy)
            let area = safeAreaLayoutGuide.layoutFrame
            if area.width > 0 && area.height > 0 {
                k.x = max(0, min(1, k.x + dx / area.width))
                k.y = max(0, min(1, k.y + dy / area.height))
                place(k)
            }
        case .ended:
            if editMoved < 8 { select(k) } else { save() }
        default:
            break
        }
        return true
    }
}

/// A chip with room around its text.
private final class SolPadChip: UILabel {
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + 20, height: s.height + 14)
    }
}

/// A long list to pick one of (what a button does): a plain table in a sheet.
private final class SolPadPicker: UITableViewController {
    private let items: [String]
    private let pick: (Int) -> Void

    init(title: String, items: [String], pick: @escaping (Int) -> Void) {
        self.items = items
        self.pick = pick
        super.init(style: .insetGrouped)
        self.title = title
        overrideUserInterfaceStyle = .dark
        modalPresentationStyle = .formSheet
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return title
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return items.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = items[indexPath.row]
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let i = indexPath.row
        dismiss(animated: true) { self.pick(i) }
    }
}

/// What every control of the pad can do for the pad.
fileprivate class SolPadControl: UIView {
    unowned let pad: SolGamePad
    let k: SolGamePad.Ctl
    static let glass = UIColor(hex: 0x29FFFFFF), glassEdge = UIColor(hex: 0x59FFFFFF), amber = UIColor(hex: 0x99FFD54F)

    init(pad: SolGamePad, ctl: SolGamePad.Ctl) {
        self.pad = pad
        self.k = ctl
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Let go of whatever is held.
    func letGo() {}
    /// The action or label changed.
    func relabel() {}

    func tick() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// The action's name along the bottom, while editing.
    func drawName(at y: CGFloat) {
        let text = pad.actionName(k) as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor(hex: 0xCCFFFFFF)]
        let size = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: y - size.height), withAttributes: attrs)
    }
}

/// 8 equal 45° directions around a round dead zone (so diagonals are as easy to hold as straight lines), or in
/// mouse mode a smooth pointer speed that grows with the push. A small tick on every direction change.
fileprivate final class SolPadStick: SolPadControl {
    private static let dead: CGFloat = 0.28
    private var on = [false, false, false, false] // up left down right
    private var nx: CGFloat = 0, ny: CGFloat = 0, fx: CGFloat = 0, fy: CGFloat = 0
    private var finger: UITouch?
    private var sector = -1
    private var mouseLink: CADisplayLink?

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let r = bounds.width / 2, ring: CGFloat = 1.5
        SolPadControl.glass.setFill()
        c.fillEllipse(in: bounds.insetBy(dx: ring / 2, dy: ring / 2))
        c.setLineWidth(ring)
        (pad.editing ? SolPadControl.amber : SolPadControl.glassEdge).setStroke()
        c.strokeEllipse(in: bounds.insetBy(dx: ring / 2, dy: ring / 2))
        UIColor(hex: 0x1AFFFFFF).setStroke() // the dead zone
        let d = r * SolPadStick.dead
        c.strokeEllipse(in: CGRect(x: r - d, y: r - d, width: 2 * d, height: 2 * d))
        let kx = r + nx * r * 0.58, ky = r + ny * r * 0.58, kr = r * 0.42
        UIColor(hex: finger != nil ? 0x80FFFFFF : 0x4DFFFFFF).setFill()
        c.fillEllipse(in: CGRect(x: kx - kr, y: ky - kr, width: 2 * kr, height: 2 * kr))
        UIColor(hex: 0x80FFFFFF).setStroke()
        c.strokeEllipse(in: CGRect(x: kx - kr + ring / 2, y: ky - kr + ring / 2, width: 2 * kr - ring, height: 2 * kr - ring))
        if pad.editing {
            drawName(at: bounds.height - 6)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .began, t) { return }
        if finger != nil { return }
        finger = t
        move(t)
        if k.action == "mouse" {
            let link = CADisplayLink(target: self, selector: #selector(mouseTick))
            link.add(to: .main, forMode: .common)
            mouseLink = link
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .moved, t) { return }
        if let f = finger, touches.contains(f) { move(f) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .ended, t) { return }
        if let f = finger, touches.contains(f) { letGo() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        letGo()
    }

    @objc private func mouseTick() {
        let len = hypot(nx, ny)
        if finger == nil || len < SolPadStick.dead {
            return
        }
        let speed = 18 * pow((len - SolPadStick.dead) / (1 - SolPadStick.dead), 1.6) * pad.lookFactor / 1.5
        fx += nx / len * speed
        fy += ny / len * speed
        let mx = Int(fx), my = Int(fy)
        fx -= CGFloat(mx)
        fy -= CGFloat(my)
        if mx != 0 || my != 0 {
            pad.listener?.padMouseMove(mx, my)
        }
    }

    private func move(_ t: UITouch) {
        let p = t.location(in: self), r = bounds.width / 2
        nx = (p.x - r) / r
        ny = (p.y - r) / r
        var len = hypot(nx, ny)
        if len > 1 {
            nx /= len
            ny /= len
            len = 1
        }
        let analog = k.action == "ls" || k.action == "rs"
        if analog {
            let m = len < SolPadStick.dead ? 0 : (len - SolPadStick.dead) / (1 - SolPadStick.dead) / len
            pad.listener?.padStick(right: k.action == "rs", x: nx * m, y: -ny * m)
        }
        let s = len < SolPadStick.dead ? -1 : ((Int((atan2(ny, nx) / (.pi / 4)).rounded()) % 8) + 8) % 8
        if s != sector {
            sector = s
            if s >= 0 { tick() }
        }
        if k.action != "mouse" && !analog {
            // sector 0 = right, then clockwise (y points down): 2 = down, 4 = left, 6 = up
            set([s == 5 || s == 6 || s == 7, s == 3 || s == 4 || s == 5, s == 1 || s == 2 || s == 3, s == 7 || s == 0 || s == 1])
        }
        setNeedsDisplay()
    }

    override func letGo() {
        finger = nil
        nx = 0; ny = 0; fx = 0; fy = 0
        sector = -1
        mouseLink?.invalidate()
        mouseLink = nil
        if k.action == "ls" || k.action == "rs" {
            pad.listener?.padStick(right: k.action == "rs", x: 0, y: 0)
        }
        set([false, false, false, false])
        setNeedsDisplay()
    }

    private func set(_ want: [Bool]) {
        let vks = k.action == "arrows" ? [0x26, 0x25, 0x28, 0x27] : [0x57, 0x41, 0x53, 0x44]
        for i in 0..<4 where want[i] != on[i] {
            on[i] = want[i]
            pad.listener?.padKey(vks[i], down: want[i])
        }
    }
}

/// A touch area: moves the mouse, or is the controller's touchpad (a tap clicks it).
fileprivate final class SolPadArea: SolPadControl {
    private var finger: UITouch?
    private var last = CGPoint.zero, fx: CGFloat = 0, fy: CGFloat = 0, moved: CGFloat = 0
    private var t0: TimeInterval = 0

    override func draw(_ rect: CGRect) {
        let box = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 12)
        UIColor(hex: finger != nil ? 0x40FFFFFF : 0x14FFFFFF).setFill()
        box.fill()
        box.lineWidth = 1.5
        (pad.editing ? SolPadControl.amber : SolPadControl.glassEdge).setStroke()
        box.stroke()
        if pad.editing {
            drawName(at: bounds.height / 2 + 6)
        }
    }

    private var tp: Bool { return k.action == "tp" }

    private func frac(_ p: CGPoint) -> (CGFloat, CGFloat) {
        return (max(0, min(1, p.x / max(1, bounds.width))), max(0, min(1, p.y / max(1, bounds.height))))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .began, t) { return }
        if finger != nil { return }
        finger = t
        last = t.location(in: self)
        fx = 0; fy = 0; moved = 0
        t0 = t.timestamp
        if tp {
            let f = frac(last)
            pad.listener?.padTouch(0, x: f.0, y: f.1)
        }
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .moved, t) { return }
        guard let f = finger, touches.contains(f) else { return }
        let p = f.location(in: self)
        let dx = p.x - last.x, dy = p.y - last.y
        last = p
        moved += abs(dx) + abs(dy)
        if tp {
            let q = frac(p)
            pad.listener?.padTouch(1, x: q.0, y: q.1)
        } else {
            let sens = pad.lookFactor / 1.5 * 1.4
            fx += dx * sens
            fy += dy * sens
            let mx = Int(fx), my = Int(fy)
            fx -= CGFloat(mx)
            fy -= CGFloat(my)
            if mx != 0 || my != 0 {
                pad.listener?.padMouseMove(mx, my)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .ended, t) { return }
        guard let f = finger, touches.contains(f) else { return }
        let tap = moved < 8 && f.timestamp - t0 < 0.25
        finger = nil
        if tp {
            let q = frac(last)
            pad.listener?.padTouch(2, x: q.0, y: q.1)
        }
        if tap {
            tick()
            let listener = pad.listener
            if tp {
                listener?.padButton(SolPadFlag.touchpad, down: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { listener?.padButton(SolPadFlag.touchpad, down: false) }
            } else {
                listener?.padMouseButton(1, down: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { listener?.padMouseButton(1, down: false) }
            }
        }
        setNeedsDisplay()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        letGo()
    }

    override func letGo() {
        if finger != nil && tp {
            let q = frac(last)
            pad.listener?.padTouch(2, x: q.0, y: q.1)
        }
        finger = nil
        setNeedsDisplay()
    }
}

fileprivate final class SolPadButton: SolPadControl {
    private var downAction: String? // what was pressed, so a re-map mid-press still lets go of it
    private let label = UILabel()

    override init(pad: SolGamePad, ctl: SolGamePad.Ctl) {
        super.init(pad: pad, ctl: ctl)
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 2
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        addSubview(label)
        layer.masksToBounds = true
        relabel()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Glass; A is the one red button.
    private var idle: UIColor { return k.label == "A" ? UIColor(hex: 0xB3FF3B24) : SolPadControl.glass }

    private var shown: String { return k.label.isEmpty ? pad.actionName(k) : k.label }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 3, dy: 2)
        // shoulder buttons and the D-pad are rounded squares, the rest round
        let t = shown
        let corner: CGFloat = ["LB", "LT", "RB", "RT", "L4", "R4"].contains(t) ? 10 : ["↑", "↓", "←", "→"].contains(t) ? 7 : 999
        layer.cornerRadius = min(corner, bounds.width / 2)
    }

    override func relabel() {
        let t = shown
        layer.borderWidth = 1.5
        layer.borderColor = (pad.editing ? SolPadControl.amber : k.label == "A" ? UIColor(hex: 0x66FFFFFF) : SolPadControl.glassEdge).cgColor
        if downAction == nil {
            backgroundColor = idle
        }
        label.text = t
        label.font = Sol.bold(t.count <= 2 ? 14 : t.count <= 5 ? 11 : 9)
        setNeedsLayout()
    }

    override func draw(_ rect: CGRect) {
        // the border colour follows edit mode (the pad asks for a redraw when it changes)
        layer.borderColor = (pad.editing ? SolPadControl.amber : k.label == "A" ? UIColor(hex: 0x66FFFFFF) : SolPadControl.glassEdge).cgColor
    }

    func release() {
        guard let a = downAction else { return }
        pad.press(a, false)
        downAction = nil
        backgroundColor = idle
    }

    override func letGo() {
        release()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .began, t) { return }
        if downAction == nil {
            downAction = k.action
            backgroundColor = k.toggle ? SolPadControl.amber : UIColor(hex: 0x66FFFFFF) // a latched toggle stays lit
            pad.press(k.action, true)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else if k.toggle {
            release() // second tap lets go
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        _ = pad.editTouch(k, .moved, t)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if pad.editTouch(k, .ended, t) { return }
        if !k.toggle {
            release()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !pad.editing {
            release()
        }
    }
}
