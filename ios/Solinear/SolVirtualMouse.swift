//
//  SolVirtualMouse.swift
//  Solinear for iOS
//
//  The grey ring mouse (150 pt box, see Solinear's approved stream-controls mock): centre pad, left/right arcs,
//  top wheel dot, bottom menu dot, an x
//  to shrink it and a padlock. It only reports gestures; SolViewport owns where it is and the host.
//

import UIKit

protocol SolVirtualMouseListener: AnyObject {
    func moveBy(_ dx: CGFloat, _ dy: CGFloat)      // pad or held arc dragged: screen points
    func button(_ button: Int, down: Bool)         // 1 = left, 2 = middle, 3 = right
    func click(_ button: Int)                      // arc tapped
    func scroll(_ notches: Int)                    // +1 = down, -1 = up
    func menu()
    func shrink()
}

final class SolVirtualMouse: UIView {
    static let box: CGFloat = 150, padPx: CGFloat = 12 // the grey mouse, and room around it for the scroll ring
    static let side: CGFloat = box + 2 * padPx

    private enum Region { case pad, left, right, wheel, menu, mini, lock }

    private struct Finger {
        var region: Region
        var down: CGPoint      // in the parent's coordinates: the view moves under the finger
        var last: CGPoint
        var held = false
        var dragged = false
        var hold: DispatchWorkItem?
    }

    private static let fill = UIColor(hex: 0xDBCDCDCD), fillOn = UIColor(hex: 0xF2FFFFFF), edge = UIColor(hex: 0xCC282828)
    private static let shadow = UIColor(hex: 0x59000000), red = UIColor(hex: 0xFFE0262E)

    weak var listener: SolVirtualMouseListener?
    private let pad = SolVirtualMouse.padPx
    private let rl: CGRect, rr: CGRect
    private var fingers: [UITouch: Finger] = [:]
    private var locked = UserDefaults.standard.bool(forKey: "sol.vmouse_locked")
    private var scrolling = false
    private var lastAng: CGFloat = 0, acc: CGFloat = 0, glowAng: CGFloat = 0
    private var notches = 0

    // Edge push: a dragging finger held near or past the phone's edge keeps moving the pointer that way.
    private static let edgeBand: CGFloat = 36   // from the edge where it starts
    private static let edgeSpeed: CGFloat = 14  // points a frame, the same however long or deep the finger is held
    private var edgeTouch: UITouch?
    private var edgeOff = [false, false]        // x, y: the finger went back inward, so stop on that axis
    private var edgeLink: CADisplayLink?

    init() {
        rl = CGRect(x: pad + 4, y: pad + 22, width: 34, height: 106)
        rr = CGRect(x: pad + 112, y: pad + 22, width: 34, height: 106)
        super.init(frame: CGRect(x: 0, y: 0, width: SolVirtualMouse.side, height: SolVirtualMouse.side))
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        contentMode = .redraw
        accessibilityLabel = Sol.s("sol_sc_vmouse")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func isDown(_ r: Region) -> Bool {
        return fingers.values.contains { $0.region == r }
    }

    private func dist(_ p: CGPoint, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
        return hypot(p.x - x, p.y - y)
    }

    private func hit(_ p: CGPoint) -> Region? {
        let c = pad + 75
        if dist(p, pad + 143, pad + 9) <= 16 { return .mini }
        if dist(p, pad + 138, pad + 140) <= 13 { return .lock }
        if dist(p, c, c) <= 30 { return .pad }
        if dist(p, c, pad + 18) <= 17 { return .wheel }
        if dist(p, c, pad + 132) <= 17 { return .menu }
        if rl.insetBy(dx: -4, dy: 0).contains(p) { return .left }
        if rr.insetBy(dx: -4, dy: 0).contains(p) { return .right }
        return nil
    }

    /// Only its parts take a finger: one between them goes to the picture underneath.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let r = hit(point) else {
            return false
        }
        return !(scrolling && r != .wheel)
    }

    private func inParent(_ t: UITouch) -> CGPoint {
        return t.location(in: superview)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            guard let r = hit(p), !(scrolling && r != .wheel) else {
                continue
            }
            var f = Finger(region: r, down: inParent(t), last: inParent(t))
            if r == .left || r == .right {
                let b = r == .left ? 1 : 3
                let work = DispatchWorkItem { [weak self, weak t] in
                    guard let self = self, let t = t, var f = self.fingers[t], !f.held else {
                        return
                    }
                    f.held = true
                    self.fingers[t] = f
                    self.listener?.button(b, down: true)
                }
                f.hold = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
            } else if r == .wheel {
                scrolling = true
                lastAng = angle(p)
                glowAng = lastAng
                acc = 0
                notches = 0
            }
            fingers[t] = f
        }
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            guard var f = fingers[t] else {
                continue
            }
            let p = inParent(t)
            let dx = p.x - f.last.x, dy = p.y - f.last.y
            f.last = p
            switch f.region {
            case .pad:
                fingers[t] = f
                if !locked {
                    listener?.moveBy(dx, dy)
                    edgeMove(t, dx, dy)
                }
            case .left, .right:
                if !f.held && hypot(p.x - f.down.x, p.y - f.down.y) > 4 {
                    f.hold?.cancel()
                    f.held = true
                    fingers[t] = f
                    listener?.button(f.region == .left ? 1 : 3, down: true)
                } else {
                    fingers[t] = f
                }
                if f.held {
                    listener?.moveBy(dx, dy)
                    edgeMove(t, dx, dy)
                }
            case .wheel:
                if hypot(p.x - f.down.x, p.y - f.down.y) > 4 {
                    f.dragged = true
                }
                fingers[t] = f
                circle(t.location(in: self))
            default:
                fingers[t] = f
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            release(t, at: t.location(in: self), cancel: false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            release(t, at: .zero, cancel: true)
        }
    }

    private func angle(_ p: CGPoint) -> CGFloat {
        let c = pad + 75
        return atan2(p.y - c, p.x - c)
    }

    // 15 degrees per notch, clockwise = down
    private func circle(_ p: CGPoint) {
        let a = angle(p)
        var d = a - lastAng
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        lastAng = a
        glowAng = a
        acc += d
        let step = CGFloat.pi / 12
        while abs(acc) >= step {
            let dir = acc > 0 ? 1 : -1
            acc -= CGFloat(dir) * step
            notches += 1
            listener?.scroll(dir)
        }
        setNeedsDisplay()
    }

    private func release(_ t: UITouch, at p: CGPoint, cancel: Bool) {
        guard let f = fingers.removeValue(forKey: t) else {
            return
        }
        f.hold?.cancel()
        switch f.region {
        case .left, .right:
            let b = f.region == .left ? 1 : 3
            if f.held {
                listener?.button(b, down: false)
            } else if !cancel {
                listener?.click(b)
            }
        case .wheel:
            scrolling = false
            if !cancel && notches == 0 {
                listener?.click(2)
            }
        case .menu:
            if !cancel && hit(p) == .menu { listener?.menu() }
        case .mini:
            if !cancel && hit(p) == .mini { listener?.shrink() }
        case .lock:
            if !cancel && hit(p) == .lock {
                locked.toggle()
                UserDefaults.standard.set(locked, forKey: "sol.vmouse_locked")
            }
        case .pad:
            break
        }
        setNeedsDisplay()
    }

    /// Never leave a button stuck down on the host if the view goes away or hides mid-press.
    func releaseAll() {
        for t in Array(fingers.keys) {
            release(t, at: .zero, cancel: true)
        }
        stopEdge()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            releaseAll()
        }
    }

    // MARK: - Edge push

    private func dragging(_ t: UITouch) -> Bool {
        guard let f = fingers[t] else {
            return false
        }
        return (f.region == .pad && !locked) || ((f.region == .left || f.region == .right) && f.held)
    }

    /// -1.5...1.5: how deep `v` sits in the edge band of a side `size` long; 0 = outside it.
    static func push(_ v: CGFloat, _ size: CGFloat, _ e: CGFloat) -> CGFloat {
        if size <= 0 { return 0 }
        if v > size - e { return min(1.5, (v - (size - e)) / e) }
        if v < e { return -min(1.5, (e - v) / e) }
        return 0
    }

    private func edgePush(_ p: CGPoint) -> (CGFloat, CGFloat) {
        let size = superview?.bounds.size ?? .zero
        return (SolVirtualMouse.push(p.x, size.width, SolVirtualMouse.edgeBand), SolVirtualMouse.push(p.y, size.height, SolVirtualMouse.edgeBand))
    }

    private func edgeMove(_ t: UITouch, _ dx: CGFloat, _ dy: CGFloat) {
        guard let f = fingers[t] else {
            return
        }
        let v = edgePush(f.last)
        // moving back inward stops that axis; moving outward again resumes it
        if v.0 != 0 && dx * v.0 < -0.5 { edgeOff[0] = true } else if dx * v.0 > 0.5 || v.0 == 0 { edgeOff[0] = false }
        if v.1 != 0 && dy * v.1 < -0.5 { edgeOff[1] = true } else if dy * v.1 > 0.5 || v.1 == 0 { edgeOff[1] = false }
        let on = (v.0 != 0 && !edgeOff[0]) || (v.1 != 0 && !edgeOff[1])
        if on && edgeTouch !== t {
            edgeTouch = t
            if edgeLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(edgeTick))
                link.add(to: .main, forMode: .common)
                edgeLink = link
            }
        }
    }

    private func stopEdge() {
        edgeLink?.invalidate()
        edgeLink = nil
        edgeTouch = nil
    }

    @objc private func edgeTick() {
        guard let t = edgeTouch, dragging(t), let f = fingers[t] else {
            stopEdge()
            return
        }
        var v = edgePush(f.last)
        if edgeOff[0] { v.0 = 0 }
        if edgeOff[1] { v.1 = 0 }
        if v.0 == 0 && v.1 == 0 {
            stopEdge()
            return
        }
        func step(_ push: CGFloat) -> CGFloat {
            return push == 0 ? 0 : (push > 0 ? 1 : -1) * SolVirtualMouse.edgeSpeed
        }
        listener?.moveBy(step(v.0), step(v.1))
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else {
            return
        }
        let o = pad, cx = o + 75
        if scrolling {
            for i in 0..<24 {
                let a = CGFloat(i) / 24 * .pi * 2 - .pi / 2
                (i % 2 == 0 ? UIColor(hex: 0xFF888888) : UIColor(hex: 0xFFDDDDDD)).setFill()
                c.fillEllipse(in: CGRect(x: cx + cos(a) * 78 - 4.5, y: cx + sin(a) * 78 - 4.5, width: 9, height: 9))
            }
            let g = CGPoint(x: cx + cos(glowAng) * 78, y: cx + sin(glowAng) * 78)
            let colors = [UIColor(hex: 0xF2E0262E).cgColor, UIColor(hex: 0x00E0262E).cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.7]) {
                c.saveGState()
                c.addEllipse(in: CGRect(x: g.x - 17, y: g.y - 17, width: 34, height: 34))
                c.clip()
                c.drawRadialGradient(grad, startCenter: g, startRadius: 0, endCenter: g, endRadius: 17, options: [])
                c.restoreGState()
            }
            UIColor(hex: 0xE6E0262E).setFill()
            c.fillEllipse(in: CGRect(x: cx - 14, y: o + 18 - 14, width: 28, height: 28))
            return
        }
        // arcs: CSS border-radius 34/10 by 60/14 scaled to fit the 34x106 box
        arc(rl, left: true, on: isDown(.left))
        arc(rr, left: false, on: isDown(.right))
        part(c, cx, cx, 30, isDown(.pad))
        if locked {
            let ring = UIBezierPath(arcCenter: CGPoint(x: cx, y: cx), radius: 35, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            ring.lineWidth = 2
            ring.setLineDash([4, 3], count: 2, phase: 0)
            SolVirtualMouse.red.setStroke()
            ring.stroke()
        }
        part(c, cx, o + 18, 14, isDown(.wheel))
        part(c, cx, o + 132, 14, isDown(.menu))
        c.setLineWidth(2)
        UIColor(hex: 0xFF888888).setStroke()
        for k in -2...2 {
            let y = o + 132 + CGFloat(k) * 3
            c.move(to: CGPoint(x: cx - 6, y: y))
            c.addLine(to: CGPoint(x: cx + 6, y: y))
        }
        c.strokePath()
        // x to shrink, top right
        let mx = o + 143, my = o + 9
        UIColor(hex: 0x8C000000).setFill()
        c.fillEllipse(in: CGRect(x: mx - 13, y: my - 13, width: 26, height: 26))
        c.setLineWidth(2)
        UIColor(hex: 0xFF777777).setStroke()
        c.strokeEllipse(in: CGRect(x: mx - 12, y: my - 12, width: 24, height: 24))
        UIColor(hex: 0xFFCCCCCC).setStroke()
        c.setLineWidth(1.6)
        c.move(to: CGPoint(x: mx - 4, y: my - 4)); c.addLine(to: CGPoint(x: mx + 4, y: my + 4))
        c.move(to: CGPoint(x: mx - 4, y: my + 4)); c.addLine(to: CGPoint(x: mx + 4, y: my - 4))
        c.strokePath()
        // padlock, bottom right
        let lx = o + 138, ly = o + 140
        UIColor(hex: 0x8C000000).setFill()
        c.fillEllipse(in: CGRect(x: lx - 11, y: ly - 11, width: 22, height: 22))
        let ink = locked ? SolVirtualMouse.red : UIColor(hex: 0xFFCCCCCC)
        ink.setStroke()
        ink.setFill()
        c.setLineWidth(1.6)
        c.strokeEllipse(in: CGRect(x: lx - 11, y: ly - 11, width: 22, height: 22))
        UIBezierPath(roundedRect: CGRect(x: lx - 4.5, y: ly - 1, width: 9, height: 6), cornerRadius: 1).fill()
        let lift: CGFloat = locked ? 0 : 2.5
        let shackle = UIBezierPath(arcCenter: CGPoint(x: lx, y: ly - 3 - lift), radius: 3, startAngle: .pi, endAngle: 0, clockwise: true)
        shackle.lineWidth = 1.6
        shackle.stroke()
        if locked {
            c.move(to: CGPoint(x: lx - 3, y: ly - 3)); c.addLine(to: CGPoint(x: lx - 3, y: ly - 1))
            c.move(to: CGPoint(x: lx + 3, y: ly - 3)); c.addLine(to: CGPoint(x: lx + 3, y: ly - 1))
            c.strokePath()
        }
    }

    private func part(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ on: Bool) {
        SolVirtualMouse.shadow.setFill()
        c.fillEllipse(in: CGRect(x: x - r - 2, y: y - r - 2, width: 2 * r + 4, height: 2 * r + 4))
        (on ? SolVirtualMouse.fillOn : SolVirtualMouse.fill).setFill()
        c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        c.setLineWidth(2)
        SolVirtualMouse.edge.setStroke()
        c.strokeEllipse(in: CGRect(x: x - r + 1, y: y - r + 1, width: 2 * r - 2, height: 2 * r - 2))
    }

    /// A rounded rectangle whose outer corners are big ellipses and inner ones small (one radius pair per corner).
    private func arc(_ r: CGRect, left: Bool, on: Bool) {
        let f: CGFloat = 0.773
        let big = CGSize(width: 34 * f, height: 60 * f), small = CGSize(width: 10 * f, height: 14 * f)
        // top-left, top-right, bottom-right, bottom-left
        let radii = left ? [big, small, small, big] : [small, big, big, small]
        let k: CGFloat = 0.5523 // circle by cubic curves
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r.minX + radii[0].width, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - radii[1].width, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + radii[1].height),
                   controlPoint1: CGPoint(x: r.maxX - radii[1].width * (1 - k), y: r.minY),
                   controlPoint2: CGPoint(x: r.maxX, y: r.minY + radii[1].height * (1 - k)))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radii[2].height))
        p.addCurve(to: CGPoint(x: r.maxX - radii[2].width, y: r.maxY),
                   controlPoint1: CGPoint(x: r.maxX, y: r.maxY - radii[2].height * (1 - k)),
                   controlPoint2: CGPoint(x: r.maxX - radii[2].width * (1 - k), y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + radii[3].width, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.maxY - radii[3].height),
                   controlPoint1: CGPoint(x: r.minX + radii[3].width * (1 - k), y: r.maxY),
                   controlPoint2: CGPoint(x: r.minX, y: r.maxY - radii[3].height * (1 - k)))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radii[0].height))
        p.addCurve(to: CGPoint(x: r.minX + radii[0].width, y: r.minY),
                   controlPoint1: CGPoint(x: r.minX, y: r.minY + radii[0].height * (1 - k)),
                   controlPoint2: CGPoint(x: r.minX + radii[0].width * (1 - k), y: r.minY))
        p.close()
        (on ? SolVirtualMouse.fillOn : SolVirtualMouse.fill).setFill()
        p.fill()
        p.lineWidth = 2
        SolVirtualMouse.edge.setStroke()
        p.stroke()
    }
}

/// The small dark circle the shrunk mouse leaves: docked at the left or right edge, draggable, tap = mouse back.
final class SolMouseDot: UIView {
    var onRestore: (() -> Void)?
    private var right = UserDefaults.standard.string(forKey: "sol.vmouse_dot_side") != "left"
    private var yFrac: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "sol.vmouse_dot_y")
        return v > 0 ? CGFloat(v) : 0.62
    }()
    private var start = CGPoint.zero, origin = CGPoint.zero
    private var dragging = false, moved = false

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 46, height: 46))
        backgroundColor = .clear
        isOpaque = false
        accessibilityLabel = Sol.s("sol_vm_show")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Where it rests for the parent's size.
    func dock(_ size: CGSize, animate: Bool) {
        if dragging || size.width == 0 {
            return
        }
        let x = right ? size.width - 50 : 4
        let y = min(max(yFrac * size.height - 23, 8), size.height - 54)
        let move = { self.frame.origin = CGPoint(x: x, y: y) }
        if animate {
            UIView.animate(withDuration: 0.2, animations: move)
        } else {
            move()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        start = t.location(in: superview)
        origin = frame.origin
        dragging = true
        moved = false
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: superview)
        let dx = p.x - start.x, dy = p.y - start.y
        if abs(dx) + abs(dy) > 6 { moved = true }
        if moved { frame.origin = CGPoint(x: origin.x + dx, y: origin.y + dy) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        dragging = false
        guard moved, let par = superview else {
            onRestore?()
            return
        }
        right = frame.midX >= par.bounds.width / 2
        yFrac = frame.midY / max(1, par.bounds.height)
        UserDefaults.standard.set(right ? "right" : "left", forKey: "sol.vmouse_dot_side")
        UserDefaults.standard.set(Double(yFrac), forKey: "sol.vmouse_dot_y")
        dock(par.bounds.size, animate: true)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        dragging = false
        if let par = superview {
            dock(par.bounds.size, animate: true)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else {
            return
        }
        let m: CGFloat = 23
        UIColor(hex: 0xE00F0F0F).setFill()
        c.fillEllipse(in: CGRect(x: 1, y: 1, width: 2 * m - 2, height: 2 * m - 2))
        c.setLineWidth(1)
        UIColor(hex: 0xFF333333).setStroke()
        c.strokeEllipse(in: CGRect(x: 1, y: 1, width: 2 * m - 2, height: 2 * m - 2))
        // a tilted mouse outline with a wheel notch
        UIColor.white.setStroke()
        c.saveGState()
        c.translateBy(x: m, y: m)
        c.rotate(by: -35 * .pi / 180)
        let body = UIBezierPath(roundedRect: CGRect(x: -6, y: -9, width: 12, height: 18), cornerRadius: 6)
        body.lineWidth = 1.8
        body.stroke()
        c.restoreGState()
        c.setLineWidth(1.8)
        c.setLineCap(.round)
        c.move(to: CGPoint(x: m - 1, y: m - 3))
        c.addLine(to: CGPoint(x: m + 1, y: m - 1))
        c.strokePath()
    }
}
