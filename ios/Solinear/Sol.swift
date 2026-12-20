//
//  Sol.swift
//  Solinear for iOS
//
//  Solinear's look, ported from the Android client's com.solinear.ui.Sol: the website's off-white or near-black,
//  Geist, one red accent, glass panels. Palette, fonts, words and small view factories for the native screens.
//  The fonts, strings and icons themselves come from the Android client (ios/tools/import_android.py).
//

import UIKit
import CoreText

enum Sol {
    // MARK: - Palette (Sol.java palette())

    static let red = UIColor(hex: 0xFFFF3B24)
    static let red2 = UIColor(hex: 0xFFFF7A1A)
    static let green = UIColor(hex: 0xFF1FA35B)

    private static func pick(_ night: UInt32, _ day: UInt32) -> UIColor {
        return UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: day) : UIColor(hex: night) }
    }

    static let bg = pick(0xFF0B0B0D, 0xFFF5F5F4)
    static let surface = pick(0xFF151518, 0xFFFFFFFF)
    static let well = pick(0xFF101013, 0xFFFFFFFF)
    static let pressed = pick(0x1FFFFFFF, 0x1A0B0B0D)
    static let line = pick(0x24FFFFFF, 0x1F0B0B0D)
    static let borderHi = pick(0x38FFFFFF, 0x330B0B0D)
    static let text = pick(0xFFF2F2F2, 0xFF0B0B0D)
    static let muted = pick(0xFF8A8A8E, 0xFF6F6F72)
    static let glassTop = pick(0x1AFFFFFF, 0xF5FFFFFF)
    static let glassBottom = pick(0x08FFFFFF, 0xB8FFFFFF)
    static let glassEdge = pick(0x24FFFFFF, 0x1F0B0B0D)
    static let shine = pick(0x24FFFFFF, 0xFFFFFFFF)
    static let glow1 = pick(0x47FF3B24, 0x38FF3B24)
    static let glow2 = pick(0x30FF7A1A, 0x2BFF7A1A)
    static let primaryDown = pick(0xFFD8D8D8, 0xFF2A2A2E)
    static let segOn = pick(0x33FFFFFF, 0xFFFFFFFF)

    // MARK: - Theme (Settings → Theme: "" follows the phone, "light", "dark")

    static var theme: String {
        get { return UserDefaults.standard.string(forKey: "sol.theme") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "sol.theme")
            applyTheme()
        }
    }

    static func applyTheme() {
        let style: UIUserInterfaceStyle = theme == "light" ? .light : theme == "dark" ? .dark : .unspecified
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    // MARK: - Words (SolRes/<lang>.lproj/Sol.strings, the Android client's sol_* strings)

    static let resources: Bundle = {
        if let path = Bundle.main.path(forResource: "SolRes", ofType: nil), let b = Bundle(path: path) {
            return b
        }
        return Bundle.main
    }()

    /// The string for an Android resource name, e.g. Sol.s("sol_connecting", host.name).
    static func s(_ key: String, _ args: CVarArg...) -> String {
        let format = resources.localizedString(forKey: key, value: key, table: "Sol")
        if args.isEmpty {
            return format
        }
        // %1$d reads a 32-bit number
        let fixed: [CVarArg] = args.map { arg -> CVarArg in
            if let n = arg as? Int {
                return Int32(truncatingIfNeeded: n)
            }
            return arg
        }
        return String(format: format, arguments: fixed)
    }

    // MARK: - Fonts (the files in SolRes/fonts, registered once; the system's if one is missing)

    private static let fontNames: [String: String] = {
        var names: [String: String] = [:]
        for file in ["geist_regular", "geist_semibold", "jetbrains_mono_regular", "jetbrains_mono_semibold", "dotgothic16"] {
            guard let url = resources.url(forResource: file, withExtension: "ttf", subdirectory: "fonts") else {
                continue
            }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if let all = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], let first = all.first,
               let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String {
                names[file] = name
            }
        }
        return names
    }()

    private static func font(_ file: String, _ size: CGFloat, _ fallback: UIFont) -> UIFont {
        if let name = fontNames[file], let f = UIFont(name: name, size: size) {
            return f
        }
        return fallback
    }

    static func sans(_ size: CGFloat) -> UIFont { return font("geist_regular", size, .systemFont(ofSize: size)) }
    static func bold(_ size: CGFloat) -> UIFont { return font("geist_semibold", size, .systemFont(ofSize: size, weight: .semibold)) }
    static func mono(_ size: CGFloat) -> UIFont { return font("jetbrains_mono_regular", size, .monospacedSystemFont(ofSize: size, weight: .regular)) }
    static func monoBold(_ size: CGFloat) -> UIFont { return font("jetbrains_mono_semibold", size, .monospacedSystemFont(ofSize: size, weight: .semibold)) }
    /// The dot-matrix face, for device names and addresses.
    static func dots(_ size: CGFloat) -> UIFont { return font("dotgothic16", size, .monospacedSystemFont(ofSize: size, weight: .regular)) }

    // MARK: - Small views

    static func label(_ s: String, _ size: CGFloat, _ color: UIColor, bold isBold: Bool = false) -> UILabel {
        let l = UILabel()
        l.text = s
        l.font = isBold ? bold(size) : sans(size)
        l.textColor = color
        return l
    }

    /// A page heading: big and tight, like the website's.
    static func heading(_ s: String) -> UILabel {
        let l = label(s, 30, text, bold: true)
        l.attributedText = NSAttributedString(string: s, attributes: [.kern: -0.04 * 30])
        return l
    }

    /// "01 / YOUR DEVICES" style label.
    static func kicker(_ s: String) -> UILabel {
        let l = UILabel()
        l.attributedText = NSAttributedString(string: s.uppercased(), attributes: [.kern: 0.04 * 12, .font: mono(12), .foregroundColor: muted])
        return l
    }

    /// A small pill.
    static func tag(_ s: String) -> SolPill {
        let p = SolPill()
        p.label.text = s
        return p
    }

    /// A vector icon from SolAssets (sol_screen, sol_sliders…), tinted.
    static func icon(_ name: String, _ color: UIColor) -> UIImageView {
        let v = UIImageView(image: UIImage(named: name)?.withRenderingMode(.alwaysTemplate))
        v.tintColor = color
        v.contentMode = .scaleAspectFit
        return v
    }

    static func primaryButton(_ s: String) -> SolButton { return SolButton(s, primary: true) }
    static func outlineButton(_ s: String) -> SolButton { return SolButton(s, primary: false) }
}

extension UIColor {
    /// 0xAARRGGBB, as Android writes colours.
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: CGFloat((hex >> 24) & 0xFF) / 255)
    }
}

/// A pill of small mono text on the soft "pressed" fill (Sol.tag).
final class SolPill: UIView {
    let label = UILabel()

    init() {
        super.init(frame: .zero)
        backgroundColor = Sol.pressed
        label.font = Sol.mono(12)
        label.textColor = Sol.muted
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// Sol.primaryButton / Sol.outlineButton: flat, 12 pt corners, a darker fill while pressed.
final class SolButton: UIButton {
    private let primary: Bool

    init(_ title: String, primary: Bool) {
        self.primary = primary
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        titleLabel?.font = Sol.bold(14)
        setTitleColor(primary ? Sol.bg : Sol.text, for: .normal)
        layer.cornerRadius = 12
        layer.borderWidth = primary ? 0 : 1
        contentEdgeInsets = UIEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isHighlighted: Bool {
        didSet { paint() }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        paint()
    }

    private func paint() {
        if primary {
            backgroundColor = isHighlighted ? Sol.primaryDown : Sol.text
        } else {
            backgroundColor = isHighlighted ? Sol.pressed : .clear
            layer.borderColor = Sol.borderHi.resolvedColor(with: traitCollection).cgColor
        }
    }
}

/// A glass panel (Sol.glass): a see-through fill from top left to bottom right, a hairline edge and a highlight
/// along the top. With `frost` it also blurs what is behind it (Sol.Frost).
class SolGlass: UIView {
    private let fill = CAGradientLayer()
    private let hi = CAGradientLayer()
    private let radius: CGFloat
    private let dark: Bool
    private var blur: UIVisualEffectView?
    /// Put content here, not on the panel itself.
    let content = UIView()

    /// dark: over the stream picture or a wallpaper, the same in either theme (Sol.glassDark).
    init(radius: CGFloat, frost: Bool = false, dark: Bool = false) {
        self.radius = radius
        self.dark = dark
        super.init(frame: .zero)
        layer.cornerRadius = radius
        layer.masksToBounds = true
        layer.borderWidth = 1
        if frost {
            let b = UIVisualEffectView(effect: UIBlurEffect(style: dark ? .systemUltraThinMaterialDark : .systemUltraThinMaterial))
            b.frame = bounds
            b.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(b)
            blur = b
        }
        fill.startPoint = CGPoint(x: 0, y: 0)
        fill.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(fill)
        hi.startPoint = CGPoint(x: 0.5, y: 0)
        hi.endPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(hi)
        content.frame = bounds
        content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.backgroundColor = .clear
        addSubview(content)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        fill.frame = bounds
        hi.frame = CGRect(x: 1, y: 1, width: max(0, bounds.width - 2), height: min(radius, 10))
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        paint()
    }

    private func paint() {
        func c(_ color: UIColor) -> CGColor { return color.resolvedColor(with: traitCollection).cgColor }
        if dark {
            fill.colors = [UIColor(hex: 0x800B0B0D).cgColor, UIColor(hex: 0x660B0B0D).cgColor]
            layer.borderColor = UIColor(hex: 0x2EFFFFFF).cgColor
            hi.colors = [UIColor(hex: 0x1FFFFFFF).cgColor, UIColor(hex: 0x00FFFFFF).cgColor]
        } else {
            fill.colors = [c(Sol.glassTop), c(Sol.glassBottom)]
            layer.borderColor = c(Sol.glassEdge)
            hi.colors = [c(Sol.shine), c(Sol.shine.withAlphaComponent(0))]
        }
    }
}

/// The page background (Sol.backdrop): the theme colour with a warm glow top right and bottom left, for the glass to sit on.
final class SolBackdrop: UIView {
    private let top = CAGradientLayer()
    private let bottom = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Sol.bg
        for g in [top, bottom] {
            g.type = .radial
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 1)
            layer.addSublayer(g)
        }
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // radius 300 around (95 %, 0) and radius 260 around (20 %, 100 %)
        top.frame = CGRect(x: bounds.width * 0.95 - 300, y: -300, width: 600, height: 600)
        bottom.frame = CGRect(x: bounds.width * 0.2 - 260, y: bounds.height - 260, width: 520, height: 520)
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        paint()
    }

    private func paint() {
        let a = Sol.glow1.resolvedColor(with: traitCollection), b = Sol.glow2.resolvedColor(with: traitCollection)
        top.colors = [a.cgColor, a.withAlphaComponent(0).cgColor]
        bottom.colors = [b.cgColor, b.withAlphaComponent(0).cgColor]
    }
}

/// The glass tab bar under Devices and Settings (Tabs.java).
final class SolTabBar: UIView {
    /// 0 = Devices, 1 = Settings.
    var onPick: ((Int) -> Void)?
    private let glass = SolGlass(radius: 20, frost: true)
    private var cells: [SolGlass] = []
    private var icons: [UIImageView] = []
    private var labels: [UILabel] = []

    init(selected: Int) {
        super.init(frame: .zero)
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.content.addSubview(row)
        let tabs = [("sol_screen", Sol.s("sol_tab_devices")), ("sol_sliders", Sol.s("sol_settings"))]
        for (i, tab) in tabs.enumerated() {
            let cell = SolGlass(radius: 14)
            let icon = Sol.icon(tab.0, Sol.muted)
            let label = Sol.label(tab.1, 11, Sol.muted)
            label.textAlignment = .center
            let col = UIStackView(arrangedSubviews: [icon, label])
            col.axis = .vertical
            col.alignment = .center
            col.spacing = 1
            col.isUserInteractionEnabled = false
            col.translatesAutoresizingMaskIntoConstraints = false
            let holder = UIControl()
            holder.tag = i
            holder.accessibilityLabel = tab.1
            holder.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            cell.translatesAutoresizingMaskIntoConstraints = false
            cell.isUserInteractionEnabled = false
            holder.addSubview(cell)
            holder.addSubview(col)
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 20),
                icon.heightAnchor.constraint(equalToConstant: 20),
                cell.topAnchor.constraint(equalTo: holder.topAnchor),
                cell.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                cell.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                cell.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                col.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                col.topAnchor.constraint(equalTo: holder.topAnchor, constant: 6),
                col.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -6),
                holder.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            ])
            row.addArrangedSubview(holder)
            cells.append(cell)
            icons.append(icon)
            labels.append(label)
        }
        let wide = glass.widthAnchor.constraint(equalTo: widthAnchor)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.centerXAnchor.constraint(equalTo: centerXAnchor),
            glass.widthAnchor.constraint(lessThanOrEqualToConstant: 420), // phone-wide at most, also on an iPad or sideways
            wide,
            row.topAnchor.constraint(equalTo: glass.content.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: glass.content.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: glass.content.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: glass.content.trailingAnchor, constant: -6),
        ])
        select(selected)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func select(_ index: Int) {
        for i in 0..<cells.count {
            let on = i == index
            cells[i].isHidden = !on
            icons[i].tintColor = on ? Sol.text : Sol.muted
            labels[i].textColor = on ? Sol.text : Sol.muted
            labels[i].font = on ? Sol.bold(11) : Sol.sans(11)
        }
    }

    @objc private func tapped(_ sender: UIControl) {
        onPick?(sender.tag)
    }
}
