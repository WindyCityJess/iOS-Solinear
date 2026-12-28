//
//  SolSettingsViewController.swift
//  Solinear for iOS
//
//  Solinear's own options: a heading, kickers,
//  and glass lists of rows (label + value, switch, or a few choices side by side), with the tab bar over the end.
//  Rows for things iOS does not have yet (drag speed, pad presets, phone approval, the updater) are left out.
//

import UIKit

final class SolSettingsViewController: UIViewController {
    private let page = UIStackView()
    private var group: UIStackView?
    private var actions: [() -> Void] = []
    private var toggles: [(Bool) -> Void] = []
    private var themeCells: [UILabel] = []
    private let tabs = SolTabBar(selected: 1)
    // set from the layout template (SolLayout) whenever the space changes
    private var shownSize = CGSize.zero
    private var rootWidth: NSLayoutConstraint!
    private var rootTop: NSLayoutConstraint!
    private var rootBottom: NSLayoutConstraint!
    private var tabsLeading: NSLayoutConstraint!
    private var tabsTrailing: NSLayoutConstraint!
    private var tabsBottom: NSLayoutConstraint!
    private static let themes = ["", "light", "dark"]

    override func viewDidLoad() {
        super.viewDidLoad()
        let backdrop = SolBackdrop(frame: view.bounds)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let root = UIStackView(arrangedSubviews: [Sol.heading(Sol.s("sol_settings")), page])
        root.axis = .vertical
        root.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(root)
        page.axis = .vertical

        tabs.onPick = { [weak self] index in
            if index == 0 {
                self?.navigationController?.popToRootViewController(animated: false) // a tab, not a new page: no slide
            }
        }
        tabs.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabs)

        let safe = view.safeAreaLayoutGuide
        rootTop = root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor)
        rootBottom = root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor) // the tab bar floats over the end
        rootWidth = root.widthAnchor.constraint(equalToConstant: 300)
        tabsLeading = tabs.leadingAnchor.constraint(equalTo: safe.leadingAnchor)
        tabsTrailing = tabs.trailingAnchor.constraint(equalTo: safe.trailingAnchor)
        tabsBottom = tabs.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            root.centerXAnchor.constraint(equalTo: scroll.contentLayoutGuide.centerXAnchor),
            rootTop, rootBottom, rootWidth, tabsLeading, tabsTrailing, tabsBottom,
        ])
        build()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.size == shownSize {
            return
        }
        shownSize = view.bounds.size
        let layout = SolLayout.current(for: view)
        let room = view.safeAreaLayoutGuide.layoutFrame.width
        // a list of settings reads badly when very wide: the template's page width, at most 720
        let wide = min(room, layout.pageMaxWidth > 0 ? min(layout.pageMaxWidth, 720) : 720)
        rootWidth.constant = max(200, wide - 2 * layout.pageMargin)
        rootTop.constant = layout.pageMargin
        rootBottom.constant = -(layout.pageEndRoom - 54) // only the tab bar floats here, no status strip
        tabsLeading.constant = layout.dockMargin
        tabsTrailing.constant = -layout.dockMargin
        tabsBottom.constant = -layout.dockMargin
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    /// Asks the Releases page for a newer build. This app is signed and installed by hand, so it can only say
    /// that one exists and open its page.
    private func checkForUpdates() {
        let wait = UIAlertController(title: nil, message: Sol.s("sol_upd_checking"), preferredStyle: .alert)
        present(wait, animated: true)
        SolUpdate.check { [weak self] offer, failed in
            wait.dismiss(animated: true) {
                let text = offer.map { Sol.s("sol_build_ready", $0.build) + "\n\n" + Sol.s("sol_upd_ios_how") }
                    ?? Sol.s(failed ? "sol_upd_cant_check" : "sol_upd_latest", SolUpdate.build)
                let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
                if let offer = offer {
                    alert.addAction(UIAlertAction(title: Sol.s("sol_update"), style: .default) { _ in UIApplication.shared.open(offer.page) })
                    alert.addAction(UIAlertAction(title: Sol.s("sol_later"), style: .cancel))
                } else {
                    alert.addAction(UIAlertAction(title: Sol.s("sol_ok"), style: .default))
                }
                self?.present(alert, animated: true)
            }
        }
    }

    // MARK: - The rows

    private func build() {
        let prefs = UserDefaults.standard
        segmented(Sol.s("sol_theme"), [Sol.s("sol_lang_system"), Sol.s("sol_theme_light"), Sol.s("sol_theme_dark")],
                  selected: SolSettingsViewController.themes.firstIndex(of: Sol.theme) ?? 0)

        kicker(Sol.s("sol_kicker_privacy"))
        // sent with the next connect; the PC applies them when the stream starts
        toggle(Sol.s("sol_blackout"), prefs.bool(forKey: "sol.privacy_blackout")) { prefs.set($0, forKey: "sol.privacy_blackout") }
        toggle(Sol.s("sol_lock_leave"), prefs.bool(forKey: "sol.privacy_lock")) { prefs.set($0, forKey: "sol.privacy_lock") }

        kicker(Sol.s("sol_kicker_app"))
        // Moonlight's own settings and PC list (resolution, frame rate, bitrate, codec, on-screen controls)
        row(Sol.s("sol_advanced"), "›") { [weak self] in self?.openMoonlight() }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        row(Sol.s("sol_about", build), "›") { [weak self] in
            let size = self?.view.bounds.size ?? .zero
            let about = Sol.s("sol_build_line", build) + "\n" + version + "\n" + SolDevices.current.name + " · " + SolLayout.current(for: size).name
            let alert = UIAlertController(title: "Solinear", message: about, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Sol.s("sol_ok"), style: .default))
            self?.present(alert, animated: true)
        }

        row(Sol.s("sol_check_upd"), "›") { [weak self] in self?.checkForUpdates() }

        kicker(Sol.s("sol_kicker_account"))
        row(Sol.s("sol_sign_out"), "›") { [weak self] in
            let alert = UIAlertController(title: nil, message: Sol.s("sol_confirm_sign_out"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Sol.s("sol_sign_out"), style: .destructive) { _ in
                DispatchQueue.global().async {
                    _ = SolNet.shared.call("POST", "/logout", body: [:], timeout: 15)
                    DispatchQueue.main.async {
                        self?.navigationController?.popToRootViewController(animated: false)
                    }
                }
            })
            alert.addAction(UIAlertAction(title: Sol.s("sol_cancel"), style: .cancel))
            self?.present(alert, animated: true)
        }
    }

    /// Moonlight's own screen (PCs added by address, its settings), as upstream shows it.
    private func openMoonlight() {
        let name = Bundle.main.object(forInfoDictionaryKey: "UIMainStoryboardFile") as? String ?? "iPhone"
        guard let moonlight = UIStoryboard(name: name, bundle: nil).instantiateInitialViewController() else {
            return
        }
        moonlight.modalPresentationStyle = .fullScreen
        present(moonlight, animated: true) { [weak self, weak moonlight] in
            if let moonlight = moonlight { self?.addMoonlightBack(to: moonlight) }
        }
    }

    /// iOS has no hardware Back button and Moonlight's screen is presented full screen, so without this the user
    /// is stranded in it. Moonlight's screen is an SWRevealViewController (a slide-out drawer holds its settings),
    /// so the control lives on the reveal controller's own view: it stays above both the front screen and the
    /// drawer, pinned to the bottom-leading corner, clear of Moonlight's top nav bar, hamburger and + button.
    private func addMoonlightBack(to moonlight: UIViewController) {
        guard let host = moonlight.viewIfLoaded, host.viewWithTag(9931) == nil else { return }
        let back = UIButton(type: .system)
        back.tag = 9931
        var cfg = UIButton.Configuration.filled()
        cfg.title = Sol.s("sol_back")
        cfg.image = UIImage(systemName: "chevron.backward")
        cfg.imagePadding = 5
        cfg.baseBackgroundColor = UIColor(hex: 0xE61A1A1C)
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 15, bottom: 11, trailing: 17)
        back.configuration = cfg
        back.accessibilityLabel = Sol.s("sol_back")
        back.layer.borderWidth = 1
        back.layer.borderColor = UIColor(hex: 0x40FFFFFF).cgColor
        back.layer.masksToBounds = true
        back.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(back)
        host.bringSubviewToFront(back)
        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            back.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
    }

    private func kicker(_ s: String) {
        let k = Sol.kicker(s)
        let holder = UIView()
        k.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(k)
        NSLayoutConstraint.activate([
            k.topAnchor.constraint(equalTo: holder.topAnchor, constant: 22),
            k.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8),
            k.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 4),
            k.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        ])
        page.addArrangedSubview(holder)
        group = nil
    }

    /// Puts a row into the current glass list, under a hairline if it is not the first.
    private func add(_ row: UIView) {
        if group == nil {
            let glass = SolGlass(radius: 16)
            let list = UIStackView()
            list.axis = .vertical
            list.translatesAutoresizingMaskIntoConstraints = false
            glass.content.addSubview(list)
            NSLayoutConstraint.activate([
                list.topAnchor.constraint(equalTo: glass.topAnchor),
                list.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
                list.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                list.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            ])
            if page.arrangedSubviews.isEmpty {
                let gap = UIView()
                gap.heightAnchor.constraint(equalToConstant: 14).isActive = true
                page.addArrangedSubview(gap)
            }
            page.addArrangedSubview(glass)
            group = list
        } else {
            let rule = UIView()
            rule.backgroundColor = Sol.line
            rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            group?.addArrangedSubview(rule)
        }
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        group?.addArrangedSubview(row)
    }

    private func line(_ label: String, _ right: UIView, pad: CGFloat) -> UIStackView {
        let l = Sol.label(label, 14, Sol.text)
        l.numberOfLines = 0
        right.setContentHuggingPriority(.required, for: .horizontal)
        right.setContentCompressionResistancePriority(.required, for: .horizontal)
        let r = UIStackView(arrangedSubviews: [l, right])
        r.axis = .horizontal
        r.alignment = .center
        r.spacing = 10
        r.isLayoutMarginsRelativeArrangement = true
        r.layoutMargins = UIEdgeInsets(top: pad, left: 16, bottom: pad, right: 14)
        return r
    }

    /// Label on the left, a grey value on the right.
    private func row(_ label: String, _ value: String, _ click: @escaping () -> Void) {
        let r = line(label, Sol.label(value, 13, Sol.muted), pad: 12)
        let hit = UIControl()
        hit.tag = actions.count
        actions.append(click)
        hit.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
        hit.translatesAutoresizingMaskIntoConstraints = false
        r.addSubview(hit)
        NSLayoutConstraint.activate([
            hit.topAnchor.constraint(equalTo: r.topAnchor),
            hit.bottomAnchor.constraint(equalTo: r.bottomAnchor),
            hit.leadingAnchor.constraint(equalTo: r.leadingAnchor),
            hit.trailingAnchor.constraint(equalTo: r.trailingAnchor),
        ])
        add(r)
    }

    @objc private func rowTapped(_ sender: UIControl) {
        actions[sender.tag]()
    }

    private func toggle(_ label: String, _ on: Bool, _ changed: @escaping (Bool) -> Void) {
        let s = UISwitch()
        s.isOn = on
        s.onTintColor = Sol.red // the switch: red when on
        s.accessibilityLabel = label
        s.tag = toggles.count
        toggles.append(changed)
        s.addTarget(self, action: #selector(switched(_:)), for: .valueChanged)
        add(line(label, s, pad: 8))
    }

    @objc private func switched(_ sender: UISwitch) {
        toggles[sender.tag](sender.isOn)
    }

    /// The Theme row: its three choices side by side in a soft well, the selected cell raised.
    private func segmented(_ label: String, _ names: [String], selected: Int) {
        let well = UIStackView()
        well.axis = .horizontal
        well.distribution = .fillEqually
        well.isLayoutMarginsRelativeArrangement = true
        well.layoutMargins = UIEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)
        let back = UIView()
        back.backgroundColor = Sol.pressed
        back.layer.cornerRadius = 10
        back.translatesAutoresizingMaskIntoConstraints = false
        well.insertSubview(back, at: 0)
        NSLayoutConstraint.activate([
            back.topAnchor.constraint(equalTo: well.topAnchor),
            back.bottomAnchor.constraint(equalTo: well.bottomAnchor),
            back.leadingAnchor.constraint(equalTo: well.leadingAnchor),
            back.trailingAnchor.constraint(equalTo: well.trailingAnchor),
            well.widthAnchor.constraint(equalToConstant: 210),
        ])
        for (i, name) in names.enumerated() {
            let cell = UILabel()
            cell.text = name
            cell.textAlignment = .center
            cell.layer.cornerRadius = 8
            cell.layer.masksToBounds = true
            cell.isUserInteractionEnabled = true
            cell.tag = i
            cell.heightAnchor.constraint(equalToConstant: 32).isActive = true
            cell.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(themeTapped(_:))))
            well.addArrangedSubview(cell)
            themeCells.append(cell)
        }
        paintTheme(selected)
        add(line(label, well, pad: 8))
    }

    private func paintTheme(_ selected: Int) {
        for (i, cell) in themeCells.enumerated() {
            cell.backgroundColor = i == selected ? Sol.segOn : .clear
            cell.textColor = i == selected ? Sol.text : Sol.muted
            cell.font = i == selected ? Sol.bold(13) : Sol.sans(13)
        }
    }

    @objc private func themeTapped(_ g: UITapGestureRecognizer) {
        guard let i = g.view?.tag else {
            return
        }
        paintTheme(i)
        Sol.theme = SolSettingsViewController.themes[i]
    }
}
