import AppKit
import SwiftUI

/// 0.5.402 the look (COSLook in Sources/Views.swift): Amber by default, Espresso the 0.5.401 palette, kept only in this app's
/// defaults. Compiled with the whole app by Tests/run-look.sh under a scratch home; never puts a window on screen (the window it
/// draws in sits at -20000 and is never ordered in). Prints "look checks: N passed" then "PASS: look checks complete".
/// Every failure names its behaviour in brackets.
@main @MainActor struct LookChecks {
    nonisolated(unsafe) static var passed = 0
    nonisolated(unsafe) static var heard = 0

    static func check(_ condition: Bool, _ what: String) {
        guard condition else { print("look check FAILED: \(what)"); exit(1) }
        passed += 1
    }

    /// One colour as sRGB 0 to 255, resolved the way AppKit draws it under this appearance.
    static func rgb(_ color: NSColor, _ appearance: NSAppearance.Name) -> [Int] {
        var out: [Int] = []
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            out = [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        return out
    }
    static func hex(_ value: UInt32) -> [Int] { [Int((value >> 16) & 0xff), Int((value >> 8) & 0xff), Int(value & 0xff)] }
    static func near(_ a: [Int], _ b: [Int], _ tolerance: Int = 3) -> Bool { a.count == 3 && b.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }

    static func pump(_ seconds: Double = 0.4) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// The colour of the middle pixel of a host view, drawn off screen. With `srgb`, into a bitmap tagged sRGB, so the value read
    /// back is sRGB whatever the window's colour space (2026-11-17: the window's own caching bitmap read #a8481a back as
    /// [173, 98, 52]); without it, through the window's own caching bitmap, printed for the record only.
    static func middlePixel(_ host: NSView, srgb: Bool = true) -> [Int] {
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        let rep: NSBitmapImageRep
        if srgb {
            rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width), pixelsHigh: Int(host.bounds.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                .retagging(with: .sRGB)!
        } else {
            rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: COSLook.defaultsKey)

        // The stored choice.
        check(COSLook.defaultsKey == "cos.look", "[key] the look is kept under cos.look")
        check(COSLook.current == .amber, "[default] with nothing stored the look is Amber")
        for raw in ["amber", "", "Espresso", "ESPRESSO", "dark", "espresso "] { check(COSLook.parse(raw) == .amber, "[default] anything but espresso is Amber: \(raw)") }
        check(COSLook.parse("espresso") == .espresso && COSLook.parse(nil) == .amber, "[parse] espresso is Espresso; missing is Amber")
        let token = NotificationCenter.default.addObserver(forName: COSLook.didChange, object: nil, queue: nil) { _ in LookChecks.heard += 1 }
        COSLook.set(.espresso)
        check(defaults.string(forKey: COSLook.defaultsKey) == "espresso" && COSLook.current == .espresso && heard == 1, "[stored] Espresso is stored, read back and announced")
        COSLook.set(.amber)
        check(defaults.string(forKey: COSLook.defaultsKey) == "amber" && COSLook.current == .amber && heard == 2,
              "[stored] Amber is stored explicitly, so a later default never overrides the choice")
        NotificationCenter.default.removeObserver(token)
        check(COSLook.allCases.map(\.title) == ["Amber", "Espresso"], "[words] the two looks read Amber and Espresso, the web's words")

        // Resolution by look and appearance: Amber is amber.css, Espresso is 0.5.401 exactly.
        let cases: [(String, Color, (UInt32, UInt32), (UInt32, UInt32))] = [
            ("page", TodayInk.page, (0xf5f0e6, 0x1a0f09), (0xf5f0e6, 0x17120e)),
            ("accent", TodayInk.accent, (0xa8481a, 0xf29a45), (0x89662d, 0xd9b06a)),
            ("panel", TodayInk.panel, (0xffffff, 0x22140c), (0xffffff, 0x221b15)),
            ("ink", TodayInk.ink, (0x1f1712, 0xf6e7d6), (0x1f1712, 0xefe7dc)),
            ("onAccent", TodayInk.onAccent, (0xffffff, 0x2a1206), (0xffffff, 0x17120e)),
            ("mark", TodayInk.mark, (0xc06230, 0xd3773d), (0x1f1712, 0xefe7dc)),
            ("gold", COSPalette.gold, (0xa8481a, 0xf29a45), (0xc9a86e, 0xc9a86e)),
            ("onGold", COSPalette.onGold, (0xffffff, 0x2a1206), (0x1f1712, 0x1f1712)),
            ("espressoGold", COSPalette.espressoGold, (0xc9a86e, 0xc9a86e), (0xc9a86e, 0xc9a86e)),
            ("ok", TodayInk.ok, (0x1f6b3d, 0x6ccf8f), (0x1f6b3d, 0x6ccf8f)),
        ]
        for look in COSLook.allCases {
            COSLook.set(look)
            for (name, color, amber, espresso) in cases {
                let want = look == .amber ? amber : espresso
                check(near(rgb(NSColor(color), .aqua), hex(want.0)), "[\(look.rawValue) light] \(name)")
                check(near(rgb(NSColor(color), .darkAqua), hex(want.1)), "[\(look.rawValue) dark] \(name)")
            }
        }

        // The repaint: a drawn view takes the new look after the Settings row's set and refresh, with no rebuild. A window that
        // follows the system (nil appearance, as his windows do) is drawn too, and keeps following it after the refresh.
        COSLook.set(.amber)
        for appearance in [NSAppearance.Name.aqua, .darkAqua, nil] {
            let host = NSHostingView(rootView: Rectangle().fill(TodayInk.accent).frame(width: 40, height: 40).cosControlTheme())
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = appearance.flatMap { NSAppearance(named: $0) }
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
            pump(1.0)
            let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let side = (appearance == nil ? "system " : "") + (dark ? "dark" : "light")
            // The control (lead 2026-11-17 07:2x): a fixed sRGB #a8481a, in the same window, read through both bitmaps. The sRGB read must
            // give it back exactly; the window's own caching bitmap is printed so a colour-space shift is visible as such.
            let control = NSHostingView(rootView: Rectangle().fill(Color(nsColor: NSColor(srgbRed: 168 / 255, green: 72 / 255, blue: 26 / 255, alpha: 1)))
                .frame(width: 40, height: 40).cosControlTheme())
            window.contentView = control
            control.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
            pump(0.6)
            let controlSRGB = middlePixel(control), controlCache = middlePixel(control, srgb: false)
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
            pump(0.6)
            print("look diagnostic [\(side)]: control #a8481a reads \(controlSRGB) through the sRGB bitmap and \(controlCache) through the window's caching bitmap; "
                  + "the Amber accent view reads \(middlePixel(host)) and \(middlePixel(host, srgb: false))")
            check(near(controlSRGB, [168, 72, 26], 2), "[read \(side)] a fixed sRGB #a8481a reads back as itself through the sRGB bitmap; read \(controlSRGB)")
            let amberWant = hex(dark ? 0xf29a45 : 0xa8481a), espressoWant = hex(dark ? 0xd9b06a : 0x89662d)
            var got = middlePixel(host)
            check(near(got, amberWant, 6), "[repaint \(side)] the first drawing is Amber \(amberWant), drew \(got)")
            COSLook.set(.espresso); COSLook.refreshOpenWindows(); pump(1.0)
            got = middlePixel(host)
            check(near(got, espressoWant, 6), "[repaint \(side)] after choosing Espresso the same view draws Espresso \(espressoWant), no rebuild; drew \(got)")
            COSLook.set(.amber); COSLook.refreshOpenWindows(); pump(1.0)
            got = middlePixel(host)
            check(near(got, amberWant, 6), "[repaint \(side)] and back to Amber \(amberWant); drew \(got)")
            check(window.appearance?.name == appearance, "[repaint \(side)] the window keeps its own appearance (nil stays nil) after the refresh")
            window.contentView = nil
            window.close()
        }

        defaults.removeObject(forKey: COSLook.defaultsKey)
        print("look checks: \(passed) passed")
        print("PASS: look checks complete")
    }
}
