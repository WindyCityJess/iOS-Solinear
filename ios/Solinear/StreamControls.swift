//
//  StreamControls.swift
//  Solinear for iOS
//
//  Solinear's in-stream controls, over Moonlight's stream screen: the ring mouse and the view (SolViewport), the
//  keyboard (SolKeyBar), a floating toolbar and the menu sheet. Only on streams started from Solinear's device
//  list; a stream started from Moonlight's own PC list is unchanged.
//
//

import UIKit

/// The stream about to start or running: set by the device list, read by the controls.
enum SolStreamSession {
    static var host: SolHost?
    /// Work to do after this stream closes and before connecting to the same computer again (a screen switch that
    /// restarts the host's streaming server). Runs off the main thread; returns what went wrong, or nil.
    static var restart: (() -> String?)?
}

/// Solinear's controls sit in this view. A finger that lands between them goes through to the picture.
private final class SolStreamOverlay: UIView {
    var onLayout: (() -> Void)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

@objc(SolStreamControls)
final class StreamControls: NSObject, SolViewportListener, SolKeyBarListener, SolGamePadListener {
    private static var key = 0

    private weak var controller: UIViewController?
    private let overlay = SolStreamOverlay()
    private let host: SolHost
    private let mac: Bool
    private let shared: Bool
    private let prefs = UserDefaults.standard
    private var viewport: SolViewport!
    private let keyBar = SolKeyBar()
    private let pad = SolGamePad(kind: .pad)
    private let ctl = SolGamePad(kind: .controller) // the Deck-style controller, sent as a real (DualShock) controller
    private var gpFlags = 0, gpLt = 0, gpRt = 0, lsx = 0, lsy = 0, rsx = 0, rsy = 0
    private var gpArrived = false
    private let bar = SolGlass(radius: 16, dark: true)
    private var barBottom: NSLayoutConstraint!
    private let scrim = UIControl()
    private let sheet = UIScrollView()
    private let panel = UIStackView()
    private var sheetHeight: NSLayoutConstraint!
    private var sheetBottom: NSLayoutConstraint!
    private let gestures = UIView()
    private let pathLine = UILabel()
    private var rotateLabel: UILabel?
    private var actions: [() -> Void] = []
    private var switches: [(Bool) -> Void] = []
    private var segments: [[UILabel]] = []
    private var segmentPicks: [(Int) -> Void] = []
    private var mods = 0
    private var layout = SolLayout.phoneUpright

    /// Called by Moonlight's stream screen once its views exist (SolStreamAttach in SolStream.m).
    @objc(attachToController:streamView:width:height:)
    static func attach(to controller: UIViewController, streamView: UIView, width: Int32, height: Int32) -> Bool {
        guard let host = SolStreamSession.host else {
            return false
        }
        let controls = StreamControls(controller, streamView, Int(width), Int(height), host)
        // lives as long as the stream screen
        objc_setAssociatedObject(controller, &StreamControls.key, controls, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return true
    }

    private init(_ controller: UIViewController, _ streamView: UIView, _ width: Int, _ height: Int, _ host: SolHost) {
        self.controller = controller
        self.host = host
        mac = host.os.lowercased() == "mac"
        shared = host.shared
        super.init()

        let root: UIView = controller.view
        overlay.frame = root.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.overrideUserInterfaceStyle = .dark // on the picture: dark in either theme
        root.addSubview(overlay)

        viewport = SolViewport(root: root, overlay: overlay, streamView: streamView, width: width, height: height, listener: self)
        viewport.setTouchMode((prefs.string(forKey: "sol.touch_mode") ?? "cursor") != "cursor")

        for p in [pad, ctl] {
            p.listener = self
            p.host = controller
            p.usePc(host.name)
            p.frame = overlay.bounds
            p.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.addSubview(p)
        }

        keyBar.listener = self
        keyBar.host = controller
        keyBar.setMac(mac)
        keyBar.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(keyBar)

        buildToolbar()
        buildSheet()
        buildGestures()

        NSLayoutConstraint.activate([
            keyBar.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            keyBar.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            // on top of the phone keyboard while it is up, else at the bottom of the screen
            keyBar.bottomAnchor.constraint(equalTo: overlay.keyboardLayoutGuide.topAnchor),
        ])
        overlay.onLayout = { [weak self] in self?.laidOut() }
    }

    deinit {
        viewport?.detach()
    }

    private func laidOut() {
        let now = SolLayout.current(for: overlay)
        if now.name != layout.name {
            layout = now
            keyBar.use(now)
            barBottom.constant = -now.toolbarBottom
        }
        sheetHeight.constant = overlay.bounds.height * layout.sheetMaxHeight
        viewport.rootResized()
    }

    // MARK: - Keys

    private func sendKey(_ vk: Int, _ down: Bool) {
        var bit = 0
        switch vk {
        case 0xA0, 0xA1: bit = 1
        case 0xA2, 0xA3: bit = 2
        case 0xA4, 0xA5: bit = 4
        case 0x5B, 0x5C: bit = 8
        default: break
        }
        // Left and right of one kind share a bit, so releasing one clears both.
        if down { mods |= bit } else { mods &= ~bit }
        SolInput.key(Int32(vk), down: down, modifiers: Int32(mods))
    }

    /// Presses the keys in order, then lets go in reverse (Win+D, Ctrl+Alt+Del).
    private func combo(_ vks: Int...) {
        for k in vks { sendKey(k, true) }
        for k in vks.reversed() { sendKey(k, false) }
    }

    func key(_ vk: Int, down: Bool) {
        sendKey(vk, down)
    }

    func text(_ s: String) {
        SolInput.text(s)
    }

    func keyBarClosed() {
        DispatchQueue.main.async { self.syncBar() }
    }

    // MARK: - Viewport

    func viewportMenu() {
        openSheet()
    }

    func viewportThreeFingerTap() {
        openKeyboard()
    }

    func viewportFingerDown() {
        keyBar.resetText() // a click moves the host's caret
    }

    // MARK: - Toolbar

    /// One floating glass toolbar, bottom centre.
    private func buildToolbar() {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.content.addSubview(row)
        let keyboard = SolKeyboardGlyph()
        keyboard.accessibilityLabel = Sol.s("sol_sc_keyboard")
        var tools: [UIView] = [tap(keyboard) { [weak self] in self?.openKeyboard() }]
        tools.append(tool("✚", Sol.s("sol_sc_game_pad"), red: false) { [weak self] in self?.openPad() })
        if !shared {
            tools.append(tool("⇄", Sol.s("sol_sc_screen"), red: false) { [weak self] in self?.pickScreen() })
        }
        // the menu stays here, so it is reachable with the ring mouse shrunk or off
        tools.append(tool("•••", Sol.s("sol_sc_menu"), red: false) { [weak self] in self?.openSheet() })
        tools.append(tool("✕", Sol.s("sol_sc_quit"), red: true) { [weak self] in self?.quit() })
        for t in tools {
            t.widthAnchor.constraint(equalToConstant: 44).isActive = true
            t.heightAnchor.constraint(equalToConstant: 40).isActive = true
            row.addArrangedSubview(t)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(bar)
        barBottom = bar.bottomAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -layout.toolbarBottom)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: bar.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -6),
            bar.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            barBottom,
        ])
    }

    /// Makes `view` run `action` when tapped (kept in `actions`, found by its tag).
    private func tap<V: UIView>(_ view: V, _ action: @escaping () -> Void) -> V {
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

    private func tool(_ glyph: String, _ name: String, red: Bool, _ action: @escaping () -> Void) -> UIView {
        let t = UILabel()
        t.text = glyph
        t.font = Sol.sans(15)
        t.textColor = .white
        t.textAlignment = .center
        t.backgroundColor = red ? Sol.red : UIColor(hex: 0x14FFFFFF)
        t.layer.cornerRadius = 11
        t.layer.masksToBounds = true
        t.accessibilityLabel = name
        t.isAccessibilityElement = true
        t.accessibilityTraits = .button
        return tap(t, action)
    }

    /// The toolbar makes way for the keyboard and for a pad, which has its own small bar.
    private func syncBar() {
        bar.isHidden = keyBar.isOpen || !pad.isHidden || !ctl.isHidden
    }

    // MARK: - Game pad and controller

    private func openPad() {
        ctl.hide()
        pad.show()
        syncBar()
    }

    /// Announces player 1 as a DualShock the first time, then shows the controller.
    private func openController() {
        if !gpArrived {
            gpArrived = true
            SolInput.controllerArrived()
        }
        pad.hide()
        ctl.show()
        syncBar()
    }

    private func sendPad() {
        SolInput.controllerButtons(Int32(gpFlags), leftTrigger: Int32(gpLt), rightTrigger: Int32(gpRt),
                                   leftX: Int32(lsx), leftY: Int32(lsy), rightX: Int32(rsx), rightY: Int32(rsy))
    }

    func padKey(_ vk: Int, down: Bool) {
        sendKey(vk, down)
    }

    func padMouseButton(_ button: Int, down: Bool) {
        SolInput.mouseButton(Int32(button), down: down)
    }

    func padScroll(_ notches: Int) {
        SolInput.scroll(Int32(notches * 120))
    }

    func padMouseMove(_ dx: Int, _ dy: Int) {
        SolInput.mouseMoveX(Int32(dx), y: Int32(dy))
    }

    func padClose(_ pad: SolGamePad) {
        pad.hide()
        syncBar()
    }

    func padExit() {
        quit()
    }

    func padKeyboard() {
        openKeyboard()
    }

    /// Win+Space on Windows, Ctrl+Space on a Mac.
    func padLanguage() {
        if mac { combo(0xA2, 0x20) } else { combo(0x5B, 0x20) }
    }

    func padDelay() -> Int {
        return Int(SolInput.roundTripMs())
    }

    func padButton(_ flag: Int, down: Bool) {
        gpFlags = down ? gpFlags | flag : gpFlags & ~flag
        sendPad()
    }

    func padTrigger(right: Bool, down: Bool) {
        if right { gpRt = down ? 255 : 0 } else { gpLt = down ? 255 : 0 }
        sendPad()
    }

    func padStick(right: Bool, x: CGFloat, y: CGFloat) {
        let sx = Int((x * 32767).rounded()), sy = Int((y * 32767).rounded())
        if right {
            rsx = sx
            rsy = sy
        } else {
            lsx = sx
            lsy = sy
        }
        sendPad()
    }

    func padTouch(_ phase: Int, x: CGFloat, y: CGFloat) {
        SolInput.controllerTouch(Int32(phase), x: Float(x), y: Float(y))
    }

    func padGyro(x: Double, y: Double, z: Double) {
        let deg = 180 / Double.pi
        SolInput.controllerGyroX(Float(x * deg), y: Float(y * deg), z: Float(z * deg))
    }

    private func openKeyboard() {
        closeSheet()
        bar.isHidden = true
        keyBar.open()
    }

    private func quit() {
        pad.hide()
        ctl.hide()
        keyBar.close()
        viewport.detach()
        // Moonlight's own way out of the stream (it tears the connection down and pops this screen)
        let out = NSSelectorFromString("returnToMainFrame")
        if let c = controller, c.responds(to: out) {
            c.perform(out)
        } else {
            controller?.navigationController?.popToRootViewController(animated: true)
        }
    }

    // MARK: - Menu sheet

    private func buildSheet() {
        // The scrim is hidden while closed, so it never steals stream touches.
        scrim.backgroundColor = UIColor(hex: 0x66000000)
        scrim.isHidden = true
        scrim.frame = overlay.bounds
        scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrim.addTarget(self, action: #selector(scrimTapped), for: .touchUpInside)
        overlay.addSubview(scrim)

        // Anchored to the bottom, at most a share of the height (the layout template's) and 720 wide, scrolling inside.
        sheet.backgroundColor = UIColor(hex: 0xF7080808)
        sheet.translatesAutoresizingMaskIntoConstraints = false
        sheet.showsVerticalScrollIndicator = false
        scrim.addSubview(sheet)
        let line = UIView()
        line.backgroundColor = UIColor(hex: 0x24FFFFFF)
        line.translatesAutoresizingMaskIntoConstraints = false
        scrim.addSubview(line)
        panel.axis = .vertical
        panel.translatesAutoresizingMaskIntoConstraints = false
        sheet.addSubview(panel)

        let wide = sheet.widthAnchor.constraint(equalTo: scrim.widthAnchor)
        wide.priority = .defaultHigh
        let tall = sheet.heightAnchor.constraint(equalTo: panel.heightAnchor, constant: 18)
        tall.priority = .defaultLow
        sheetHeight = sheet.heightAnchor.constraint(lessThanOrEqualToConstant: 400)
        sheetBottom = sheet.bottomAnchor.constraint(equalTo: scrim.bottomAnchor)
        NSLayoutConstraint.activate([
            sheet.centerXAnchor.constraint(equalTo: scrim.centerXAnchor),
            sheet.widthAnchor.constraint(lessThanOrEqualToConstant: layout.sheetMaxWidth),
            wide, tall, sheetHeight, sheetBottom,
            line.bottomAnchor.constraint(equalTo: sheet.topAnchor),
            line.leadingAnchor.constraint(equalTo: sheet.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: sheet.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            panel.topAnchor.constraint(equalTo: sheet.contentLayoutGuide.topAnchor),
            panel.bottomAnchor.constraint(equalTo: sheet.contentLayoutGuide.bottomAnchor, constant: -18),
            panel.leadingAnchor.constraint(equalTo: sheet.frameLayoutGuide.leadingAnchor, constant: 14),
            panel.trailingAnchor.constraint(equalTo: sheet.frameLayoutGuide.trailingAnchor, constant: -14),
        ])
        buildPanel()
    }

    @objc private func scrimTapped() {
        closeSheet()
    }

    private func openSheet() {
        if keyBar.isOpen {
            keyBar.close()
        }
        refreshPath()
        scrim.isHidden = false
        scrim.alpha = 1
        sheet.transform = CGAffineTransform(translationX: 0, y: overlay.bounds.height)
        UIView.animate(withDuration: 0.2) { self.sheet.transform = .identity }
    }

    private func closeSheet() {
        if scrim.isHidden {
            return
        }
        UIView.animate(withDuration: 0.2, animations: {
            self.sheet.transform = CGAffineTransform(translationX: 0, y: self.overlay.bounds.height)
        }, completion: { _ in
            self.scrim.isHidden = true
        })
    }

    /// Closes the sheet, then runs r.
    private func closing(_ r: @escaping () -> Void) -> () -> Void {
        return { [weak self] in
            self?.closeSheet()
            r()
        }
    }

    private func buildPanel() {
        // header: grab bar and CLOSE, both close the sheet
        let head = UIView()
        head.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let grab = UIView()
        grab.backgroundColor = UIColor(hex: 0xFF444444)
        grab.layer.cornerRadius = 2
        grab.translatesAutoresizingMaskIntoConstraints = false
        head.addSubview(grab)
        let x = UILabel()
        x.text = Sol.s("sol_sc_close")
        x.font = Sol.sans(12)
        x.textColor = Sol.muted
        x.textAlignment = .center
        x.layer.cornerRadius = 12
        x.layer.borderWidth = 1
        x.layer.borderColor = UIColor(hex: 0x24FFFFFF).cgColor
        x.accessibilityLabel = Sol.s("sol_sc_close_menu")
        x.translatesAutoresizingMaskIntoConstraints = false
        head.addSubview(tap(x) { [weak self] in self?.closeSheet() })
        NSLayoutConstraint.activate([
            grab.centerXAnchor.constraint(equalTo: head.centerXAnchor),
            grab.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            grab.widthAnchor.constraint(equalToConstant: 40),
            grab.heightAnchor.constraint(equalToConstant: 4),
            x.trailingAnchor.constraint(equalTo: head.trailingAnchor),
            x.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            x.heightAnchor.constraint(equalToConstant: 36),
            x.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
        ])
        panel.addArrangedSubview(tap(head) { [weak self] in self?.closeSheet() })

        pathLine.text = Sol.s("sol_sc_checking")
        pathLine.font = Sol.bold(13)
        pathLine.textColor = Sol.text
        panel.addArrangedSubview(pathLine)
        panel.setCustomSpacing(6, after: pathLine)
        panel.addArrangedSubview(link(Sol.s("sol_sc_gestures"), closing { [weak self] in self?.gestures.isHidden = false }))

        // the ones used most, on top
        var top: [UIView] = [tile("⌨", Sol.s("sol_sc_keyboard"), danger: false) { [weak self] in self?.openKeyboard() }]
        if !shared {
            top.append(tile("⇄", Sol.s("sol_sc_screen"), danger: false, closing { [weak self] in self?.pickScreen() }))
        }
        top.append(tile("✕", Sol.s("sol_sc_quit"), danger: true) { [weak self] in self?.quit() })
        panel.setCustomSpacing(10, after: panel.arrangedSubviews.last!)
        panel.addArrangedSubview(grid(top))
        panel.setCustomSpacing(10, after: panel.arrangedSubviews.last!)

        var acts: [UIView] = []
        // F11 / Win+D
        acts.append(tile("▭", Sol.s("sol_sc_desktop"), danger: false, closing { [weak self] in
            guard let self = self else { return }
            if self.mac { self.combo(0x7A) } else { self.combo(0x5B, 0x44) }
        }))
        if !shared {
            acts.append(tile("⊡", Sol.s("sol_sc_lock"), danger: false, closing { [weak self] in self?.hostAction("lock") }))
        }
        let rot = tile("⟳", rotateTitle(), danger: false) { [weak self] in self?.nextRotation() }
        rotateLabel = rot.viewWithTag(77) as? UILabel
        acts.append(rot)
        if !shared {
            acts.append(tile("⚙", Sol.s("sol_sc_pc_settings"), danger: false, closing { [weak self] in self?.hostAction("control") }))
            acts.append(tile("▤", Sol.s("sol_sc_task_mgr"), danger: false, closing { [weak self] in self?.hostAction("taskmgr") }))
            acts.append(tile("▦", Sol.s("sol_sc_files"), danger: false, closing { [weak self] in self?.hostAction("explorer") }))
        }
        if mac {
            acts.append(tile("⌘", Sol.s("sol_sc_force_quit"), danger: false, closing { [weak self] in self?.combo(0xA4, 0x5B, 0x1B) })) // ⌥⌘Esc
        } else {
            acts.append(tile("⌘", Sol.s("sol_sc_cad"), danger: false, closing { [weak self] in self?.combo(0xA2, 0xA4, 0x2E) }))
        }
        if !shared {
            acts.append(tile("⏻", Sol.s("sol_sc_power"), danger: true) { [weak self] in self?.pickPower() })
        }
        panel.addArrangedSubview(grid(acts))

        section(Sol.s("sol_sc_mouse"))
        panel.addArrangedSubview(segmented([Sol.s("sol_sc_cursor"), Sol.s("sol_sc_touch")],
                                           (prefs.string(forKey: "sol.touch_mode") ?? "cursor") == "cursor" ? 0 : 1) { [weak self] i in
            self?.prefs.set(i == 0 ? "cursor" : "touch", forKey: "sol.touch_mode")
            self?.viewport.setTouchMode(i == 1)
        })
        panel.addArrangedSubview(toggle(Sol.s("sol_sc_vmouse"), nil, prefs.object(forKey: "sol.vmouse_on") as? Bool ?? true) { [weak self] on in
            self?.viewport.setMouseEnabled(on)
        })
        panel.addArrangedSubview(toggle(Sol.s("sol_sc_gaming"), Sol.s("sol_sc_gaming_hint"), false) { [weak self] on in
            self?.viewport.setGaming(on)
        })
        panel.addArrangedSubview(toggle(Sol.s("sol_sc_lock_view"), Sol.s("sol_sc_lock_view_hint"), false) { [weak self] on in
            self?.viewport.setViewLocked(on)
        })

        section(Sol.s("sol_sc_keyboard"))
        panel.addArrangedSubview(grid([
            tile("✎", Sol.s("sol_sc_custom"), danger: false) { [weak self] in
                self?.openKeyboard()
                self?.keyBar.openCustom()
            },
            tile("✚", Sol.s("sol_sc_game_pad"), danger: false, closing { [weak self] in self?.openPad() }),
            tile("◎", Sol.s("sol_sc_controller"), danger: false, closing { [weak self] in self?.openController() }),
        ]))
        panel.addArrangedSubview(toggle(Sol.s("sol_sc_autocorrect"), Sol.s("sol_sc_autocorrect_hint"),
                                        prefs.object(forKey: "sol.autocorrect") as? Bool ?? true) { [weak self] on in
            self?.prefs.set(on, forKey: "sol.autocorrect")
            self?.keyBar.restartKeyboard()
        })
    }

    /// Top of the menu: Direct or Relayed (through where) and the round trip, from the helper's /ping.
    private func refreshPath() {
        let ip = host.ip
        DispatchQueue.global(qos: .utility).async {
            let r = SolNet.shared.call("GET", "/ping?ip=\(ip)", timeout: 7)
            let d = r.dict
            let ms = (d["ms"] as? Double).map { Int($0.rounded()) } ?? Int(SolInput.roundTripMs())
            let direct = d["direct"] as? Bool ?? false
            let relayName = d["relay_name"] as? String ?? ""
            let ok = r.ok && (direct || d["relay"] is String)
            let t = !ok ? Sol.s(ms > 0 ? "sol_sc_connected" : "sol_sc_conn_unknown")
                : direct ? Sol.s("sol_sc_direct")
                : relayName.isEmpty ? Sol.s("sol_sc_relayed") : Sol.s("sol_sc_relayed_via", relayName)
            let line = t + (ms > 0 ? " · \(ms) ms" : "")
            DispatchQueue.main.async { self.pathLine.text = line }
        }
    }

    private func hostAction(_ action: String) {
        let ip = host.ip
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SolNet.shared.agent("POST", ip, "/action", body: ["action": action], timeout: 10)
            if !r.ok {
                DispatchQueue.main.async { self.toast(Sol.s("sol_action_failed")) }
            }
        }
    }

    private func pickPower() {
        let sheet = UIAlertController(title: Sol.s("sol_sc_power"), message: nil, preferredStyle: .alert)
        sheet.addAction(UIAlertAction(title: Sol.s("sol_restart"), style: .default) { _ in
            self.confirm(Sol.s("sol_confirm_restart", self.host.name), "restart")
        })
        sheet.addAction(UIAlertAction(title: Sol.s("sol_shut_down"), style: .default) { _ in
            self.confirm(Sol.s("sol_confirm_shutdown", self.host.name), "shutdown")
        })
        sheet.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        controller?.present(sheet, animated: true)
    }

    private func confirm(_ message: String, _ action: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Sol.s("sol_yes"), style: .default) { _ in
            self.closeSheet()
            self.hostAction(action)
        })
        alert.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
        controller?.present(alert, animated: true)
    }

    private func toast(_ s: String) {
        let alert = UIAlertController(title: nil, message: s, preferredStyle: .alert)
        controller?.present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { alert.dismiss(animated: true) }
    }

    // MARK: - Rotation (0 = follows the phone, 1 = upright, 2 = sideways)

    private func rotateTitle() -> String {
        let names = ["sol_sc_rot_auto", "sol_sc_rot_upright", "sol_sc_rot_sideways"]
        return Sol.s("sol_sc_rotate", Sol.s(names[prefs.integer(forKey: "sol.rotation") % 3]))
    }

    private func nextRotation() {
        prefs.set((prefs.integer(forKey: "sol.rotation") + 1) % 3, forKey: "sol.rotation")
        rotateLabel?.text = rotateTitle().uppercased()
        // the navigation controller (SolRoot.m) reads the setting
        if #available(iOS 16.0, *) {
            controller?.navigationController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }

    // MARK: - Screens

    /// The screen being streamed: the last one picked for this host, else its main one.
    private func currentScreen(_ screens: [[String: Any]]) -> String {
        if let saved = prefs.string(forKey: "sol.screen_" + host.ip) {
            return saved
        }
        if let main = screens.first(where: { ($0["primary"] as? Bool) == true }) {
            return main["id"] as? String ?? ""
        }
        return screens.first?["id"] as? String ?? ""
    }

    private func pickScreen() {
        let ip = host.ip
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SolNet.shared.agent("GET", ip, "/info", timeout: 5)
            let screens = r.ok ? (r.dict["screens"] as? [[String: Any]] ?? []) : []
            DispatchQueue.main.async {
                if screens.isEmpty {
                    self.toast(Sol.s("sol_sc_no_screens"))
                    return
                }
                if screens.count < 2 {
                    self.toast(Sol.s("sol_sc_one_screen"))
                    return
                }
                let cur = self.currentScreen(screens)
                let list = UIAlertController(title: Sol.s("sol_sc_screen"), message: nil, preferredStyle: .alert)
                for (i, s) in screens.enumerated() {
                    var name = s["name"] as? String ?? Sol.s("sol_sc_screen_n", i + 1)
                    if let w = s["w"] as? Int, let h = s["h"] as? Int {
                        name += "  (\(w)×\(h))"
                    }
                    if (s["id"] as? String ?? "") == cur {
                        name = "✓ " + name
                    }
                    list.addAction(UIAlertAction(title: name, style: .default) { _ in self.setScreen(screens, i, cur) })
                }
                list.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
                self.controller?.present(list, animated: true)
            }
        }
    }

    /// Like the desktop's toolbar_switch_screen: live when the size matches, else the host restarts on the new screen.
    private func setScreen(_ screens: [[String: Any]], _ i: Int, _ cur: String) {
        let s = screens[i]
        let was = screens.first { ($0["id"] as? String ?? "") == cur }
        let id = s["id"] as? String ?? ""
        if !id.isEmpty && id == cur {
            return // already showing: never restart the stream for nothing
        }
        // older hosts send no ids and can only switch live; their list order is assumed to match F<n>
        let same = was != nil && (was?["w"] as? Int) == (s["w"] as? Int) && (was?["h"] as? Int) == (s["h"] as? Int)
        if id.isEmpty || same {
            if i >= 12 {
                toast(Sol.s("sol_sc_first_12"))
                return
            }
            combo(0xA2, 0xA4, 0xA0, 0x70 + i) // Ctrl+Alt+Shift+F<n>: the host's server switches with no restart
            if !id.isEmpty {
                prefs.set(id, forKey: "sol.screen_" + host.ip)
            }
            return
        }
        // the host's server restarts on a screen change and would drop this stream anyway: close it, switch,
        // and let the device list connect again
        let ip = host.ip
        let prefs = self.prefs
        SolStreamSession.restart = {
            let r = SolNet.shared.agent("POST", ip, "/screen", body: ["id": id], timeout: 30)
            if !r.ok {
                return Sol.s("sol_sc_switch_failed", r.error ?? Sol.s("sol_sc_refused"))
            }
            prefs.set(id, forKey: "sol.screen_" + ip)
            if (r.dict["restarted"] as? Bool) == true {
                Thread.sleep(forTimeInterval: 1)
            }
            return nil
        }
        quit()
    }

    // MARK: - Gestures help (once on the first stream, and again from the menu)

    private func buildGestures() {
        gestures.backgroundColor = UIColor(hex: 0xE6000000)
        gestures.frame = overlay.bounds
        gestures.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let col = UIStackView()
        col.axis = .vertical
        col.alignment = .center
        col.spacing = 16
        col.translatesAutoresizingMaskIntoConstraints = false
        for key in ["sol_sc_gesture_kb", "sol_sc_gesture_mouse"] {
            let line = Sol.label(Sol.s(key), 14, Sol.text)
            line.numberOfLines = 0
            line.textAlignment = .center
            col.addArrangedSubview(line)
        }
        let ok = Sol.primaryButton(Sol.s("sol_sc_got_it"))
        ok.addTarget(self, action: #selector(closeGestures), for: .touchUpInside)
        ok.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        col.addArrangedSubview(ok)
        gestures.addSubview(col)
        NSLayoutConstraint.activate([
            col.centerXAnchor.constraint(equalTo: gestures.centerXAnchor),
            col.centerYAnchor.constraint(equalTo: gestures.centerYAnchor),
            col.leadingAnchor.constraint(greaterThanOrEqualTo: gestures.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            col.trailingAnchor.constraint(lessThanOrEqualTo: gestures.safeAreaLayoutGuide.trailingAnchor, constant: -32),
        ])
        overlay.addSubview(gestures)
        // marked seen on "Got it", not on show
        gestures.isHidden = prefs.bool(forKey: "sol.gestures_seen")
    }

    @objc private func closeGestures() {
        gestures.isHidden = true
        prefs.set(true, forKey: "sol.gestures_seen")
    }

    // MARK: - Sheet parts

    /// Tiles in rows of as many as the layout template says.
    private func grid(_ tiles: [UIView]) -> UIView {
        let cols = max(1, layout.sheetColumns)
        let col = UIStackView()
        col.axis = .vertical
        var i = 0
        while i < tiles.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.alignment = .top
            for j in i..<(i + cols) {
                row.addArrangedSubview(j < tiles.count ? tiles[j] : UIView())
            }
            col.addArrangedSubview(row)
            i += cols
        }
        return col
    }

    /// A glyph in a 36 pt rounded box over a small label.
    private func tile(_ glyph: String, _ label: String, danger: Bool, _ action: @escaping () -> Void) -> UIView {
        let g = UILabel()
        g.text = glyph
        g.font = Sol.bold(14)
        g.textColor = danger ? Sol.red : Sol.text
        g.textAlignment = .center
        g.layer.cornerRadius = 10
        g.layer.borderWidth = 1
        g.layer.borderColor = (danger ? Sol.red : UIColor(hex: 0xFF333333)).cgColor
        let l = UILabel()
        l.text = label.uppercased()
        l.font = Sol.sans(12)
        l.textColor = UIColor(hex: 0xFFDDDDDD)
        l.textAlignment = .center
        l.numberOfLines = 2 // "ROTATE: SIDEWAYS" wraps on narrow phones
        l.tag = 77
        let t = UIStackView(arrangedSubviews: [g, l])
        t.axis = .vertical
        t.alignment = .center
        t.spacing = 4
        t.isLayoutMarginsRelativeArrangement = true
        t.layoutMargins = UIEdgeInsets(top: 5, left: 2, bottom: 5, right: 2)
        NSLayoutConstraint.activate([
            g.widthAnchor.constraint(equalToConstant: 36),
            g.heightAnchor.constraint(equalToConstant: 36),
        ])
        t.accessibilityLabel = label
        t.isAccessibilityElement = true
        t.accessibilityTraits = .button
        return tap(t, action)
    }

    /// A bordered "label  ›" row.
    private func link(_ label: String, _ action: @escaping () -> Void) -> UIView {
        let t = UILabel()
        t.text = "   " + label + "  ›"
        t.font = Sol.sans(12)
        t.textColor = UIColor(hex: 0xFFDDDDDD)
        t.layer.cornerRadius = 12
        t.layer.borderWidth = 1
        t.layer.borderColor = UIColor(hex: 0xFF333333).cgColor
        t.heightAnchor.constraint(equalToConstant: 48).isActive = true
        return tap(t, action)
    }

    private func section(_ title: String) {
        let k = Sol.kicker(title)
        panel.setCustomSpacing(14, after: panel.arrangedSubviews.last!)
        panel.addArrangedSubview(k)
        panel.setCustomSpacing(6, after: k)
    }

    /// Label (+ grey hint) on the left, a switch on the right.
    private func toggle(_ label: String, _ hint: String?, _ on: Bool, _ changed: @escaping (Bool) -> Void) -> UIView {
        let l = UILabel()
        l.numberOfLines = 0
        let text = NSMutableAttributedString(string: label, attributes: [.font: Sol.sans(13), .foregroundColor: Sol.text])
        if let hint = hint {
            text.append(NSAttributedString(string: "  (" + hint + ")", attributes: [.font: Sol.sans(12), .foregroundColor: Sol.muted]))
        }
        l.attributedText = text
        let s = UISwitch()
        s.isOn = on
        s.onTintColor = Sol.red
        s.accessibilityLabel = label
        s.tag = switches.count
        switches.append(changed)
        s.addTarget(self, action: #selector(switched(_:)), for: .valueChanged)
        s.setContentHuggingPriority(.required, for: .horizontal)
        s.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [l, s])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        return row
    }

    @objc private func switched(_ sender: UISwitch) {
        switches[sender.tag](sender.isOn)
    }

    /// A few choices side by side in a soft well, the selected cell raised.
    private func segmented(_ names: [String], _ selected: Int, _ pick: @escaping (Int) -> Void) -> UIView {
        let well = UIStackView()
        well.axis = .horizontal
        well.distribution = .fillEqually
        well.isLayoutMarginsRelativeArrangement = true
        well.layoutMargins = UIEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)
        let back = UIView()
        back.backgroundColor = UIColor(hex: 0x1FFFFFFF)
        back.layer.cornerRadius = 10
        back.frame = well.bounds
        back.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        well.insertSubview(back, at: 0)
        let group = segments.count
        var cells: [UILabel] = []
        for (i, name) in names.enumerated() {
            let cell = UILabel()
            cell.text = name
            cell.textAlignment = .center
            cell.layer.cornerRadius = 8
            cell.layer.masksToBounds = true
            cell.isUserInteractionEnabled = true
            cell.tag = group * 100 + i
            cell.heightAnchor.constraint(equalToConstant: 34).isActive = true
            cell.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(segmentTapped(_:))))
            well.addArrangedSubview(cell)
            cells.append(cell)
        }
        segments.append(cells)
        segmentPicks.append(pick)
        paintSegment(group, selected)
        return well
    }

    private func paintSegment(_ group: Int, _ selected: Int) {
        for (i, cell) in segments[group].enumerated() {
            cell.backgroundColor = i == selected ? UIColor(hex: 0x33FFFFFF) : .clear
            cell.textColor = i == selected ? Sol.text : Sol.muted
            cell.font = i == selected ? Sol.bold(13) : Sol.sans(13)
        }
    }

    @objc private func segmentTapped(_ g: UITapGestureRecognizer) {
        guard let tag = g.view?.tag else {
            return
        }
        let group = tag / 100, i = tag % 100
        paintSegment(group, i)
        segmentPicks[group](i)
    }
}

/// The keyboard glyph of the stream's toolbar, on a glass tile.
final class SolKeyboardGlyph: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(hex: 0x14FFFFFF)
        layer.cornerRadius = 11
        layer.masksToBounds = true
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ rect: CGRect) {
        let ox = (bounds.width - 24) / 2, oy = (bounds.height - 24) / 2
        UIColor.white.setFill()
        for i in 0..<5 {
            UIBezierPath(ovalIn: CGRect(x: ox + CGFloat(4 + 4 * i) - 1.3, y: oy + 9 - 1.3, width: 2.6, height: 2.6)).fill()
        }
        for i in 0..<4 {
            UIBezierPath(ovalIn: CGRect(x: ox + CGFloat(6 + 4 * i) - 1.3, y: oy + 13 - 1.3, width: 2.6, height: 2.6)).fill()
        }
        UIBezierPath(roundedRect: CGRect(x: ox + 7, y: oy + 16, width: 10, height: 2), cornerRadius: 1).fill()
    }
}
