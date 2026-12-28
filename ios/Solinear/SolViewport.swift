//
//  SolViewport.swift
//  Solinear for iOS
//
//  Owns the stream picture's zoom and position (by sizing and placing
//  Moonlight's stream view itself), the ring mouse whose tip is the host pointer, and the finger gestures on the
//  picture. The geometry follows Solinear's approved stream-controls mock.
//

import UIKit
import UIKit.UIGestureRecognizerSubclass

/// How a finger on the picture drives the host pointer.
/// - cursor: the ring mouse (the ring's tip is the pointer; a finger pans/pinches the picture).
/// - touch: tap the picture to click there (absolute); a one-finger drag pans, a drag after a rest drags with the button.
/// - trackpad: drag anywhere to move the pointer (relative, like a laptop trackpad); the drawn arrow follows.
enum SolPointerMode: Equatable {
    case cursor, touch, trackpad

    init(pref: String?) {
        switch pref {
        case "touch": self = .touch
        case "trackpad": self = .trackpad
        default: self = .cursor
        }
    }
    var pref: String {
        switch self {
        case .cursor: return "cursor"
        case .touch: return "touch"
        case .trackpad: return "trackpad"
        }
    }
}

/// Takes every finger that lands on the picture (not a mouse, pencil or trackpad: those stay Moonlight's) and hands
/// the raw touches on, so Moonlight's own touch handling never sees them.
final class SolFingerRecognizer: UIGestureRecognizer {
    var onTouches: ((_ phase: UITouch.Phase, _ touches: Set<UITouch>) -> Void)?
    private var live = Set<UITouch>()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        live.formUnion(touches)
        if state == .possible {
            state = .began
        } else {
            state = .changed
        }
        onTouches?(.began, touches)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .changed
        onTouches?(.moved, touches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouches?(.ended, touches)
        live.subtract(touches)
        state = live.isEmpty ? .ended : .changed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouches?(.cancelled, touches)
        live.subtract(touches)
        state = live.isEmpty ? .cancelled : .changed
    }

    override func reset() {
        super.reset()
        live.removeAll()
    }
}

protocol SolViewportListener: AnyObject {
    func viewportMenu()
    func viewportThreeFingerTap()
    /// A finger went down on the picture (a click moves the host's caret: the keyboard forgets its word).
    func viewportFingerDown()
}

final class SolViewport: NSObject, SolVirtualMouseListener, UIGestureRecognizerDelegate {
    private static let slack: CGFloat = 170, margin: CGFloat = 16, tipX: CGFloat = 2, tipY: CGFloat = 4
    private static let mouseBox = SolVirtualMouse.box
    /// Touch mode, one finger: how long it rested before it moved decides what it does.
    static let cursorMs = 300.0, rightMs = 750.0

    private weak var listener: SolViewportListener?
    private let root: UIView          // Moonlight's stream screen
    private let overlay: UIView       // Solinear's controls, over it
    private let view: UIView          // the picture (Moonlight's stream view)
    private let hw: CGFloat, hh: CGFloat // the picture in host pixels
    private let mouse = SolVirtualMouse()
    private let dot = SolMouseDot()
    private let cursor = SolCursor()
    private let hint = UILabel()
    private let hintBox = UIView()
    private let prefs = UserDefaults.standard

    private var cx: CGFloat, cy: CGFloat   // the host pointer, host pixels
    private var zoom: CGFloat = 1, ox: CGFloat = 0, oy: CGFloat = 0
    private var enabled: Bool, shrunk = false, gaming = false, viewLocked = false
    private var pm: SolPointerMode = .cursor
    private var touch: Bool { pm != .cursor }   // "touch-style" input (not the ring): Touch or Trackpad
    private var showCursor: Bool
    private var rw: CGFloat = 0, rh: CGFloat = 0

    // finger gestures on the picture
    private var pts: [(touch: UITouch, at: CGPoint)] = []
    private var maxPts = 0
    private var downTime: TimeInterval = 0
    private var moved: CGFloat = 0, d0: CGFloat = 0, z0: CGFloat = 1, lastC = CGPoint.zero, scrollAcc: CGFloat = 0
    private var wheelLast: CGFloat = 0 // running indirect-scroll (mouse wheel) translation, to send deltas
    private var mode = 0 // 0 undecided, 1 pinch, 2 scroll
    private var pinching = false
    private enum One { case none, view, cursor }
    private var one = One.none
    private var downAt = CGPoint.zero
    private var held = false // the left button, during a cursor drag
    private var tick: DispatchWorkItem?, tickRight: DispatchWorkItem?
    // gaming mode: the finger that looks around (others on the picture are ignored)
    private var lookTouch: UITouch?
    private var lookAt = CGPoint.zero, lookMoved: CGFloat = 0, lookSpeed: CGFloat = 1.5, frac = CGPoint.zero
    private var lookDown: TimeInterval = 0

    init(root: UIView, overlay: UIView, streamView: UIView, width: Int, height: Int, listener: SolViewportListener) {
        self.root = root
        self.overlay = overlay
        self.view = streamView
        self.listener = listener
        hw = CGFloat(max(1, width))
        hh = CGFloat(max(1, height))
        cx = hw / 2
        cy = hh / 2
        enabled = prefs.object(forKey: "sol.vmouse_on") as? Bool ?? true
        showCursor = prefs.object(forKey: "sol.showcursor") as? Bool ?? true
        super.init()

        mouse.listener = self
        dot.onRestore = { [weak self] in
            self?.shrunk = false
            self?.refresh()
        }
        hint.font = Sol.bold(14)
        hint.textColor = UIColor(hex: 0xFFF2F2F2)
        hint.translatesAutoresizingMaskIntoConstraints = false
        hintBox.backgroundColor = UIColor(hex: 0xC8141414)
        hintBox.layer.cornerRadius = 6
        hintBox.isHidden = true
        hintBox.isUserInteractionEnabled = false
        hintBox.translatesAutoresizingMaskIntoConstraints = false
        hintBox.addSubview(hint)
        overlay.addSubview(hintBox)
        NSLayoutConstraint.activate([
            hint.topAnchor.constraint(equalTo: hintBox.topAnchor, constant: 7),
            hint.bottomAnchor.constraint(equalTo: hintBox.bottomAnchor, constant: -7),
            hint.leadingAnchor.constraint(equalTo: hintBox.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: hintBox.trailingAnchor, constant: -12),
            hintBox.topAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 14),
            hintBox.leadingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.leadingAnchor, constant: 14),
        ])
        overlay.addSubview(mouse)
        overlay.addSubview(dot)
        overlay.insertSubview(cursor, at: 0) // over the picture, under the controls: it marks the pointer, never takes a touch

        let fingers = SolFingerRecognizer()
        fingers.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        fingers.cancelsTouchesInView = true
        fingers.delaysTouchesBegan = true
        fingers.delegate = self
        fingers.onTouches = { [weak self] phase, touches in self?.onTouch(phase, touches) }
        root.addGestureRecognizer(fingers)

        // A hardware mouse's wheel (and a trackpad's two-finger scroll) arrive as an INDIRECT scroll, not a touch.
        // maximumNumberOfTouches = 0 makes this recognizer fire only for those, never for fingers, so it leaves the
        // finger gestures above untouched. SolViewport exists only for Solinear streams, where Moonlight's own
        // scroll view is turned off, so nothing else is handling the wheel (and nothing doubles it).
        let scrollWheel = UIPanGestureRecognizer(target: self, action: #selector(indirectScroll(_:)))
        scrollWheel.allowedScrollTypesMask = .all
        scrollWheel.maximumNumberOfTouches = 0
        scrollWheel.delegate = self
        root.addGestureRecognizer(scrollWheel)
        refresh()
    }

    /// Only fingers on the picture itself: Solinear's own controls (ring mouse, toolbar, keys) keep theirs.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return touch.view === view || touch.view === root
    }

    /// Moonlight's edge swipe (disconnect) and Solinear's finger handling don't wait for each other.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        return true
    }

    // MARK: - The menu's controls

    func setMouseEnabled(_ on: Bool) {
        enabled = on
        prefs.set(on, forKey: "sol.vmouse_on")
        refresh()
    }

    /// Cursor (ring mouse), Touch (tap to place), or Trackpad (drag to move). See SolPointerMode.
    func setPointerMode(_ m: SolPointerMode) {
        pm = m
        refresh()
    }

    /// Gaming: no ring mouse; a drag on the picture only moves the mouse (look around), a quick tap clicks.
    func setGaming(_ g: Bool) {
        gaming = g
        lookTouch = nil
        refresh()
    }

    /// The arrow that marks where Solinear is steering the host pointer (default on): the host doesn't always
    /// composite its own cursor into cursor-only motion, so Solinear draws one.
    func setShowCursor(_ on: Bool) {
        showCursor = on
        prefs.set(on, forKey: "sol.showcursor")
        refresh()
    }

    /// Locks pinch, pan and the view following the mouse.
    func setViewLocked(_ l: Bool) {
        viewLocked = l
    }

    /// The screen was turned or resized: back to the whole picture.
    func rootResized() {
        let size = root.bounds.size
        if size.width != rw || size.height != rh {
            zoom = 1
            layout()
            dot.dock(size, animate: false)
        }
    }

    /// The stream is going away: let go of everything held on the host.
    func detach() {
        stopTicks()
        endDrag()
        mouse.releaseAll()
    }

    // MARK: - Geometry (the mock's bounds / apply / layout / place / follow / moveBy)

    private var fit: CGFloat { return min(rw / hw, rh / hh) }
    private var scale: CGFloat { return fit * zoom }
    private var sx: CGFloat { return ox + cx * scale }
    private var sy: CGFloat { return oy + cy * scale }

    private func bounds() -> (x0: CGFloat, y0: CGFloat, minX: CGFloat, minY: CGFloat) {
        let s = scale, w = hw * s, h = hh * s
        let x0 = w < rw ? (rw - w) / 2 : 0, y0 = h < rh ? (rh - h) / 2 : 0
        return (x0, y0, min(0, rw - w) - SolViewport.slack, min(0, rh - h) - SolViewport.slack)
    }

    private func layout() {
        rw = root.bounds.width
        rh = root.bounds.height
        if rw == 0 || rh == 0 {
            return
        }
        if zoom <= 1.001 {
            let b = bounds()
            ox = b.x0
            oy = b.y0
        }
        apply()
        if ringShown { follow() } // without the ring the view is where the finger left it
    }

    private func apply() {
        let b = bounds()
        ox = min(max(ox, b.minX), b.x0)
        oy = min(max(oy, b.minY), b.y0)
        let frame = CGRect(x: ox.rounded(), y: oy.rounded(), width: (hw * scale).rounded(), height: (hh * scale).rounded())
        if view.frame != frame {
            view.frame = frame
        }
        place()
    }

    private func place() {
        mouse.frame.origin = CGPoint(x: sx - SolViewport.tipX - SolVirtualMouse.padPx, y: sy - SolViewport.tipY - SolVirtualMouse.padPx)
        cursor.frame.origin = CGPoint(x: sx - SolCursor.tip.x, y: sy - SolCursor.tip.y)
    }

    private func follow() {
        if viewLocked || rw == 0 {
            return
        }
        let b = bounds(), m = SolViewport.margin
        if zoom <= 1.001 {
            ox = b.x0
            oy = b.y0
        }
        let x = sx, y = sy
        let ext: CGFloat = ringShown ? SolViewport.mouseBox : 0 // a shrunk or hidden mouse needs no room
        let right = x - SolViewport.tipX + ext, bottom = y - SolViewport.tipY + ext
        if x < m { ox += m - x } else if right > rw - m { ox -= right - (rw - m) }
        if y < m { oy += m - y } else if bottom > rh - m { oy -= bottom - (rh - m) }
        apply()
    }

    func moveBy(_ dx: CGFloat, _ dy: CGFloat) {
        let s = scale
        cx = min(max(cx + dx / s, 0), hw - 1)
        cy = min(max(cy + dy / s, 0), hh - 1)
        follow() // first slide the picture...
        // ...and only where it can't slide further, keep the centre pad on the phone
        let px = sx - SolViewport.tipX + 75, py = sy - SolViewport.tipY + 75
        if px > rw - 20 { cx -= (px - (rw - 20)) / scale }
        if py > rh - 20 { cy -= (py - (rh - 20)) / scale }
        place()
        sendPos()
    }

    /// A drag of the zoomed picture moves only the picture (no follow(), which would pull it back to the pointer);
    /// a pointer that would leave the phone is pushed along at the edge, so the ring mouse stays reachable.
    private func keepPointerOnPhone() {
        let m = SolViewport.margin, s = scale
        let ext: CGFloat = ringShown ? SolViewport.mouseBox : 0
        let minX = m + SolViewport.tipX, maxX = rw - m + SolViewport.tipX - ext
        let minY = m + SolViewport.tipY, maxY = rh - m + SolViewport.tipY - ext
        let nx = min(max(sx, minX), max(minX, maxX))
        let ny = min(max(sy, minY), max(minY, maxY))
        if abs(nx - sx) < 0.5 && abs(ny - sy) < 0.5 {
            place()
            return
        }
        cx = min(max((nx - ox) / s, 0), hw - 1)
        cy = min(max((ny - oy) / s, 0), hh - 1)
        place()
        sendPos()
    }

    private func sendPos() {
        SolInput.mouseX(Int32(cx.rounded()), y: Int32(cy.rounded()), width: Int32(hw), height: Int32(hh))
    }

    private func zoomAt(_ z: CGFloat, _ p: CGPoint) {
        let old = scale
        zoom = min(max(z, 1), 4)
        let s = scale, hx = (p.x - ox) / old, hy = (p.y - oy) / old
        ox = p.x - hx * s
        oy = p.y - hy * s
        layout()
    }

    private var ringShown: Bool { return enabled && !shrunk && !touch && !gaming }
    // The arrow marks the host pointer whenever the ring mouse isn't the pointer: Touch mode, or Cursor mode with the
    // ring off or shrunk (input is touch-style then, so without this the pointer would be invisible). When the ring is
    // up it already shows the pointer, and gaming uses relative capture with no meaningful on-screen pointer.
    private var cursorShown: Bool { return showCursor && !ringShown && !gaming }

    private func refresh() {
        stopTicks()
        endDrag() // the mode changed under the finger
        if !ringShown {
            mouse.releaseAll()
        }
        mouse.isHidden = !ringShown
        cursor.isHidden = !cursorShown
        let d = enabled && shrunk && !touch && !gaming
        dot.isHidden = !d
        if d {
            dot.dock(root.bounds.size, animate: false)
        }
        layout()
    }

    // MARK: - The ring mouse

    func button(_ button: Int, down: Bool) {
        sendPos()
        SolInput.mouseButton(Int32(button), down: down)
    }

    func click(_ button: Int) {
        self.button(button, down: true)
        self.button(button, down: false)
    }

    func scroll(_ notches: Int) {
        SolInput.scroll(Int32(-notches * 120))
    }

    func menu() {
        listener?.viewportMenu()
    }

    func shrink() {
        shrunk = true
        refresh()
    }

    // MARK: - Finger gestures on the picture (root coordinates)

    private enum Action { case down, pointerDown, move, pointerUp, up, cancel }

    /// UIKit hands over touches in sets; the handler below takes one action at a time.
    private func onTouch(_ phase: UITouch.Phase, _ touches: Set<UITouch>) {
        switch phase {
        case .began:
            for t in touches {
                let first = pts.isEmpty
                pts.append((t, t.location(in: root)))
                handle(first ? .down : .pointerDown, t)
            }
        case .moved:
            for i in pts.indices where touches.contains(pts[i].touch) {
                pts[i].at = pts[i].touch.location(in: root)
            }
            if let t = touches.first {
                handle(.move, t)
            }
        case .ended:
            for t in touches {
                guard let i = pts.firstIndex(where: { $0.touch === t }) else {
                    continue
                }
                pts[i].at = t.location(in: root)
                handle(pts.count == 1 ? .up : .pointerUp, t)
                pts.removeAll { $0.touch === t }
            }
        default:
            if !pts.isEmpty, let t = touches.first {
                handle(.cancel, t)
            }
            pts.removeAll()
        }
    }

    private func handle(_ a: Action, _ t: UITouch) {
        if gaming {
            look(a, t)
            return
        }
        let now = t.timestamp
        if a == .down {
            maxPts = 0
            mode = 0
            pinching = false
            moved = 0
            scrollAcc = 0
            downTime = now
            listener?.viewportFingerDown()
        }
        if a != .move {
            stopTicks()
            endDrag()
        }
        if a == .cancel {
            pinching = false
            return
        }
        let n = pts.count
        maxPts = max(maxPts, n)
        let c = centre()
        if a == .down || a == .pointerDown {
            lastC = c
            d0 = spread()
            z0 = zoom
        }
        var dx = c.x - lastC.x, dy = c.y - lastC.y
        lastC = c
        if a == .move {
            moved += abs(dx) + abs(dy)
        }
        let heldMs = (now - downTime) * 1000

        if ringShown {
            // the ring mouse is the pointer: a finger on the picture only pans and pinches, it sends nothing
            if a == .move && !viewLocked {
                if n == 2 && d0 > 0 {
                    zoomAt(z0 * spread() / d0, c)
                } else if n == 1 && zoom > 1 {
                    ox += dx
                    oy += dy
                    apply()
                    keepPointerOnPhone()
                }
            }
        } else if pinching {
            if a == .move && n == 2 && !viewLocked && d0 > 0 {
                zoomAt(z0 * spread() / d0, c)
            }
        } else if pm == .trackpad {
            trackpad(a, c, dx, dy, n, heldMs)
        } else {
            // Touch mode (or no ring mouse). One finger: a drag slides the picture (scrolls when it can't slide), a drag
            // after cursorMs of rest drags what is under the finger with the left button; a still finger clicks there
            // when it lifts, right-clicks after rightMs. Two fingers scroll or pinch, a two-finger tap right-clicks.
            if a == .down {
                one = .none
                downAt = c
                let ready = DispatchWorkItem { [weak self] in self?.dragReady() }
                let right = DispatchWorkItem { [weak self] in self?.rightReady() }
                tick = ready
                tickRight = right
                DispatchQueue.main.asyncAfter(deadline: .now() + SolViewport.cursorMs / 1000, execute: ready)
                DispatchQueue.main.asyncAfter(deadline: .now() + SolViewport.rightMs / 1000, execute: right)
            }
            if a == .pointerDown {
                moved = 0 // what one finger did doesn't count for two
            }
            if n == 1 && maxPts == 1 && a == .move {
                if one == .none && hypot(c.x - downAt.x, c.y - downAt.y) > 8 {
                    one = heldMs >= SolViewport.cursorMs ? .cursor : .view
                    stopTicks()
                    dx = 0
                    dy = 0 // no jump by the slop
                    if one == .cursor {
                        show(Sol.s("sol_sc_hint_drag"))
                        pointAt(downAt) // grab what was under the finger
                        held = true
                        SolInput.mouseButton(1, down: true)
                    }
                }
                if one == .cursor {
                    pointAt(c)
                } else if one == .view && zoom > 1.001 && !viewLocked {
                    ox += dx
                    oy += dy
                    apply()
                } else if one == .view {
                    wheel(dy)
                }
            }
            if n == 2 && a == .move {
                let dd = spread()
                if mode != 1 {
                    mode = abs(dd - d0) > 30 && !viewLocked ? 1 : (mode == 0 && moved > 12 ? 2 : mode)
                }
                if mode == 1 {
                    pinching = true
                    if d0 > 0 { zoomAt(z0 * dd / d0, c) }
                } else if mode == 2 {
                    wheel(dy)
                }
            }
            if a == .up || a == .pointerUp {
                let quick = heldMs < 350 && moved < 14
                if a == .up && maxPts == 1 {
                    let b: Int32 = heldMs >= SolViewport.rightMs ? 3 : 1
                    if one == .none {
                        pointAt(c)
                        SolInput.mouseButton(b, down: true)
                        SolInput.mouseButton(b, down: false)
                    }
                } else if a == .up && quick && maxPts == 2 {
                    // a two-finger tap: right click where the last finger lifts
                    pointAt(c)
                    SolInput.mouseButton(3, down: true)
                    SolInput.mouseButton(3, down: false)
                } else if a == .up && quick && maxPts == 3 {
                    listener?.viewportThreeFingerTap()
                }
            }
        }
        if a == .up {
            pinching = false
        }
    }

    private func stopTicks() {
        tick?.cancel()
        tickRight?.cancel()
        tick = nil
        tickRight = nil
        hintBox.isHidden = true
    }

    private func endDrag() {
        if held {
            SolInput.mouseButton(1, down: false)
        }
        held = false
    }

    private func show(_ text: String) {
        hint.text = text
        hintBox.isHidden = false
    }

    private func dragReady() {
        show(Sol.s("sol_sc_hint_drag"))
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func rightReady() {
        show(Sol.s("sol_sc_hint_right"))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func wheel(_ dy: CGFloat) {
        scrollAcc += dy // finger down = page down like on a phone: wheel up
        let notches = Int(scrollAcc / 24)
        if notches != 0 {
            SolInput.scroll(Int32(notches * 120))
            scrollAcc -= CGFloat(notches) * 24
        }
    }

    /// A hardware mouse's wheel or a trackpad's two-finger scroll (an indirect scroll, no touches). Routed to the
    /// same wheel() the on-picture two-finger scroll uses, so the direction matches. If a physical wheel feels
    /// inverted, negate (y - wheelLast).
    @objc private func indirectScroll(_ g: UIPanGestureRecognizer) {
        if gaming {
            return
        }
        switch g.state {
        case .began:
            wheelLast = 0
            scrollAcc = 0
        case .changed:
            let y = g.translation(in: root).y
            wheel(y - wheelLast)
            wheelLast = y
        default:
            break
        }
    }

    /// Gaming mode: relative mouse moves only, never a held button; a quick still tap is a left click.
    /// Trackpad mode. A one-finger drag moves the host pointer relatively (like a laptop trackpad) through the same
    /// moveBy() the ring mouse uses, so the drawn arrow follows it exactly. A quick tap left-clicks where the pointer
    /// already is (it does not jump the pointer to the finger); a still long press right-clicks. A drag that starts
    /// after a short rest holds the left button, so you can drag-select or move a window. Two fingers scroll or pinch,
    /// a two-finger tap right-clicks, three fingers open the menu. endDrag() (in handle) releases any held button.
    private func trackpad(_ a: Action, _ c: CGPoint, _ dx: CGFloat, _ dy: CGFloat, _ n: Int, _ heldMs: Double) {
        if a == .down {
            one = .none
            downAt = c
            let right = DispatchWorkItem { [weak self] in self?.rightReady() }
            tickRight = right
            DispatchQueue.main.asyncAfter(deadline: .now() + SolViewport.rightMs / 1000, execute: right)
        }
        if a == .pointerDown {
            moved = 0 // what one finger did doesn't count for two
        }
        if n == 1 && maxPts == 1 && a == .move {
            if one == .none {
                if hypot(c.x - downAt.x, c.y - downAt.y) > 8 {
                    one = heldMs >= SolViewport.cursorMs ? .cursor : .view
                    stopTicks()
                    if one == .cursor { // rested first: hold the left button so the drag selects or moves
                        show(Sol.s("sol_sc_hint_drag"))
                        held = true
                        SolInput.mouseButton(1, down: true)
                    }
                } // the crossing event is the slop: don't apply it as a jump
            } else {
                moveBy(dx, dy)
            }
        }
        if n == 2 && a == .move {
            let dd = spread()
            if mode != 1 {
                mode = abs(dd - d0) > 30 && !viewLocked ? 1 : (mode == 0 && moved > 12 ? 2 : mode)
            }
            if mode == 1 {
                pinching = true
                if d0 > 0 { zoomAt(z0 * dd / d0, c) }
            } else if mode == 2 {
                wheel(dy)
            }
        }
        if a == .up || a == .pointerUp {
            let quick = heldMs < 350 && moved < 14
            if a == .up && maxPts == 1 && one == .none {
                // a tap in place: click where the pointer already is (no jump). A long still press is a right click.
                let b: Int32 = heldMs >= SolViewport.rightMs ? 3 : 1
                SolInput.mouseButton(b, down: true)
                SolInput.mouseButton(b, down: false)
            } else if a == .up && quick && maxPts == 2 {
                SolInput.mouseButton(3, down: true)
                SolInput.mouseButton(3, down: false)
            } else if a == .up && quick && maxPts == 3 {
                listener?.viewportThreeFingerTap()
            }
        }
    }

    private func look(_ a: Action, _ t: UITouch) {
        let p = t.location(in: root)
        switch a {
        case .down, .pointerDown:
            if lookTouch == nil {
                lookTouch = t
                lookAt = p
                lookMoved = 0
                frac = .zero
                lookDown = t.timestamp
                let saved = prefs.double(forKey: "sol.look_speed")
                lookSpeed = saved > 0 ? CGFloat(saved) : 1.5
            }
        case .move:
            guard let lt = lookTouch else { return }
            let q = lt.location(in: root)
            let dx = q.x - lookAt.x, dy = q.y - lookAt.y
            lookAt = q
            lookMoved += abs(dx) + abs(dy)
            frac.x += dx * lookSpeed
            frac.y += dy * lookSpeed // keep the fractions: slow drags still move
            let mx = Int(frac.x), my = Int(frac.y)
            frac.x -= CGFloat(mx)
            frac.y -= CGFloat(my)
            if mx != 0 || my != 0 {
                SolInput.mouseMoveX(Int32(mx), y: Int32(my))
            }
        case .up, .pointerUp:
            if t === lookTouch {
                if (t.timestamp - lookDown) < 0.25 && lookMoved < 10 {
                    SolInput.mouseButton(1, down: true)
                    SolInput.mouseButton(1, down: false)
                }
                lookTouch = nil
            }
        case .cancel:
            lookTouch = nil
        }
    }

    /// Moves the host pointer to the picture point under `c` (no button).
    private func pointAt(_ c: CGPoint) {
        let s = scale
        cx = min(max((c.x - ox) / s, 0), hw - 1)
        cy = min(max((c.y - oy) / s, 0), hh - 1)
        place() // keep the arrow on the pointer in Touch mode (Cursor mode goes through moveBy)
        sendPos()
    }

    private func centre() -> CGPoint {
        guard !pts.isEmpty else {
            return lastC
        }
        var x: CGFloat = 0, y: CGFloat = 0
        for p in pts {
            x += p.at.x
            y += p.at.y
        }
        return CGPoint(x: x / CGFloat(pts.count), y: y / CGFloat(pts.count))
    }

    private func spread() -> CGFloat {
        if pts.count < 2 {
            return 0
        }
        return hypot(pts[0].at.x - pts[1].at.x, pts[0].at.y - pts[1].at.y)
    }
}

/// A plain arrow pointer drawn over the picture at the spot Solinear is steering the host pointer to. On a
/// Windows host the real cursor isn't always composited into cursor-only motion, so this stands in for it: a
/// generic arrow, not the host's actual shape, and in relative modes it can drift slightly from the true cursor
/// (host mouse acceleration). Non-interactive — it never takes a touch. Its hotspot (the arrow's tip) sits at the
/// view's `tip` point, so SolViewport places the view at (pointer − tip).
final class SolCursor: UIView {
    static let tip = CGPoint(x: 2, y: 2) // padding that keeps the outline off the view edge; also the arrow's tip
    private static let scale: CGFloat = 1.5
    // a classic pointer, tip at (0, 0), points in order; multiplied by `scale` when drawn
    private static let shape: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 14), CGPoint(x: 3.5, y: 10.8),
        CGPoint(x: 6, y: 16.6), CGPoint(x: 8.3, y: 15.6), CGPoint(x: 5.8, y: 9.9),
        CGPoint(x: 10, y: 9.9),
    ]

    init() {
        let s = SolCursor.scale
        super.init(frame: CGRect(x: 0, y: 0, width: 10 * s + SolCursor.tip.x * 2, height: 16.6 * s + SolCursor.tip.y * 2))
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false // the picture and the controls keep every touch
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ rect: CGRect) {
        let s = SolCursor.scale
        let p = UIBezierPath()
        for (i, pt) in SolCursor.shape.enumerated() {
            let q = CGPoint(x: SolCursor.tip.x + pt.x * s, y: SolCursor.tip.y + pt.y * s)
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.close()
        p.lineJoinStyle = .round
        UIColor.white.setFill()
        p.fill()
        p.lineWidth = 1.2
        UIColor(hex: 0x8C000000).setStroke() // a soft dark outline: it stands out on light and dark alike
        p.stroke()
    }
}
