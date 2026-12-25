//
//  SolLayout.swift
//  Solinear for iOS
//
//  The iOS devices Solinear is laid out for, and the layout templates its screens are built from. A screen asks
//  SolLayout.current(for:) for the template that fits the space it has (not the device it runs on: an iPad in a
//  narrow split view gets the phone template) and takes its margins, columns and sizes from it, so every screen
//  changes the same way when the phone turns or the window is resized.
//

import UIKit

/// One iOS screen, in points, held upright.
struct SolDevice {
    let name: String
    let width: CGFloat
    let height: CGFloat
    let pad: Bool
}

enum SolDevices {
    /// The device list: every screen size iOS 15 and later runs on, smallest first.
    static let all: [SolDevice] = [
        SolDevice(name: "iPhone SE", width: 375, height: 667, pad: false),
        SolDevice(name: "iPhone mini", width: 375, height: 812, pad: false),
        SolDevice(name: "iPhone 14 / 15 / 16", width: 393, height: 852, pad: false),
        SolDevice(name: "iPhone 16 Pro / 17", width: 402, height: 874, pad: false),
        SolDevice(name: "iPhone Plus / Pro Max", width: 430, height: 932, pad: false),
        SolDevice(name: "iPhone 16 / 17 Pro Max", width: 440, height: 956, pad: false),
        SolDevice(name: "iPad mini", width: 744, height: 1133, pad: true),
        SolDevice(name: "iPad", width: 820, height: 1180, pad: true),
        SolDevice(name: "iPad Air 11 / Pro 11", width: 834, height: 1210, pad: true),
        SolDevice(name: "iPad Air 13 / Pro 13", width: 1032, height: 1376, pad: true),
    ]

    /// The listed device whose screen is closest to `size` (either way up). For the About box and diagnostics.
    static func nearest(to size: CGSize) -> SolDevice {
        let w = min(size.width, size.height), h = max(size.width, size.height)
        return all.min { abs($0.width - w) + abs($0.height - h) < abs($1.width - w) + abs($1.height - h) } ?? all[0]
    }

    /// The device this app runs on, by its whole screen.
    static var current: SolDevice {
        return nearest(to: UIScreen.main.bounds.size)
    }
}

/// A layout template: the numbers a screen is built from.
struct SolLayout {
    let name: String

    // pages (Devices, Settings)
    /// Space between the page's content and the screen's safe edges.
    let pageMargin: CGFloat
    /// Space left under the page's last row, for what floats over its end (status strip, tab bar).
    let pageEndRoom: CGFloat
    /// Pages never grow wider than this; wider screens centre them. 0 = no limit.
    let pageMaxWidth: CGFloat
    /// A device card is at least this wide: as many columns as fit.
    let cardMinWidth: CGFloat
    let cardGap: CGFloat
    /// The tab bar and the status strip: at most this wide, this far from the edges.
    let dockMaxWidth: CGFloat
    let dockMargin: CGFloat

    // the stream
    /// Height of one key of Solinear's keyboard, and how much smaller its text is than on an upright phone.
    let keyHeight: CGFloat
    let keyFontTrim: CGFloat
    /// Shortcut chips per row on the keyboard's Shortcut and Custom pages.
    let shortcutColumns: Int
    /// The menu sheet: at most this wide and this share of the height; tiles per row.
    let sheetMaxWidth: CGFloat
    let sheetMaxHeight: CGFloat
    let sheetColumns: Int
    /// The floating toolbar: distance from the bottom edge.
    let toolbarBottom: CGFloat

    func columns(for width: CGFloat) -> Int {
        let usable = min(width, pageMaxWidth > 0 ? pageMaxWidth : width) - 2 * pageMargin
        return max(1, Int((usable + cardGap) / (cardMinWidth + cardGap)))
    }

    // MARK: - The templates

    /// A phone held upright (also an iPad in a narrow split view): one column, everything full width.
    static let phoneUpright = SolLayout(
        name: "phone upright", pageMargin: 16, pageEndRoom: 150, pageMaxWidth: 0, cardMinWidth: 300, cardGap: 12,
        dockMaxWidth: 420, dockMargin: 14, keyHeight: 34, keyFontTrim: 0, shortcutColumns: 3,
        sheetMaxWidth: 720, sheetMaxHeight: 0.78, sheetColumns: 4, toolbarBottom: 16)

    /// A phone on its side: little height, so two card columns, shorter keys and a lower sheet.
    static let phoneSideways = SolLayout(
        name: "phone sideways", pageMargin: 16, pageEndRoom: 130, pageMaxWidth: 0, cardMinWidth: 300, cardGap: 12,
        dockMaxWidth: 420, dockMargin: 10, keyHeight: 26, keyFontTrim: 1, shortcutColumns: 6,
        sheetMaxWidth: 720, sheetMaxHeight: 0.86, sheetColumns: 6, toolbarBottom: 10)

    /// An iPad held upright: two or three card columns, a centred page.
    static let padUpright = SolLayout(
        name: "iPad upright", pageMargin: 24, pageEndRoom: 150, pageMaxWidth: 1000, cardMinWidth: 320, cardGap: 14,
        dockMaxWidth: 420, dockMargin: 18, keyHeight: 40, keyFontTrim: -1, shortcutColumns: 6,
        sheetMaxWidth: 720, sheetMaxHeight: 0.7, sheetColumns: 6, toolbarBottom: 20)

    /// An iPad on its side: three or four card columns.
    static let padSideways = SolLayout(
        name: "iPad sideways", pageMargin: 28, pageEndRoom: 150, pageMaxWidth: 1240, cardMinWidth: 320, cardGap: 14,
        dockMaxWidth: 420, dockMargin: 18, keyHeight: 40, keyFontTrim: -1, shortcutColumns: 7,
        sheetMaxWidth: 720, sheetMaxHeight: 0.7, sheetColumns: 6, toolbarBottom: 20)

    static let all = [phoneUpright, phoneSideways, padUpright, padSideways]

    /// The template for a space of `size` points.
    static func current(for size: CGSize) -> SolLayout {
        let wide = size.width > size.height
        if min(size.width, size.height) >= 700 {
            return wide ? padSideways : padUpright
        }
        // a phone, or an iPad window as narrow as one
        return wide && size.height < 500 ? phoneSideways : phoneUpright
    }

    static func current(for view: UIView) -> SolLayout {
        return current(for: view.bounds.size)
    }
}
