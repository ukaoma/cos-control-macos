import AppKit
import SwiftUI
import Vision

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
    /// WCAG contrast of two sRGB colours (0 to 255).
    static func planContrast(_ a: [Int], _ b: [Int]) -> Double {
        func lum(_ c: [Int]) -> Double {
            let l = c.map { v -> Double in let s = Double(v) / 255; return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        let x = lum(a), y = lum(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    static func near(_ a: [Int], _ b: [Int], _ tolerance: Int = 3) -> Bool { a.count == 3 && b.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }

    static func pump(_ seconds: Double = 0.4) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// The colour of the middle pixel of a host view, drawn off screen through the window's caching bitmap. That read converts
    /// colour space (2026-11-17: a fixed sRGB #a8481a reads back as [173, 98, 52]), so drawings are only ever compared with a
    /// control of the expected colour read through this same path, never with raw hex.
    static func middlePixel(_ host: NSView) -> [Int] {
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    /// A plain AppKit swatch: a fixed sRGB colour filled by NSView.draw, with no SwiftUI and no theme (lead 2026-11-17 07:41).
    final class Swatch: NSView {
        let color: NSColor
        init(_ color: NSColor) { self.color = color; super.init(frame: NSRect(x: 0, y: 0, width: 40, height: 40)) }
        required init?(coder: NSCoder) { nil }
        override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
    }
    /// The swatch drawn in this window and read back the same way as the view under test.
    static func control(_ value: UInt32, in window: NSWindow) -> [Int] {
        let c = hex(value)
        let view = Swatch(NSColor(srgbRed: CGFloat(c[0]) / 255, green: CGFloat(c[1]) / 255, blue: CGFloat(c[2]) / 255, alpha: 1))
        window.contentView = view
        pump(0.6)
        let read = middlePixel(view)
        window.contentView = nil
        return read
    }

    /// Notices a rebuild: each mounted copy records its own @State object.
    final class Box {}
    nonisolated(unsafe) static var seen = Set<ObjectIdentifier>()
    struct StateProbe: View {
        @State private var box = Box()
        var body: some View {
            Rectangle().fill(TodayInk.accent).frame(width: 40, height: 40).onAppear { LookChecks.seen.insert(ObjectIdentifier(box)) }
        }
    }
    static func scrollView(in view: NSView) -> NSScrollView? {
        if let s = view as? NSScrollView { return s }
        for sub in view.subviews { if let s = scrollView(in: sub) { return s } }
        return nil
    }

    // MARK: The real Settings page (lead 2026-11-17 08:2x, after Codex's source read)

    /// A model that never reaches a server: the helper is /usr/bin/false, so every load fails at once.
    static func offlineModel() -> ControllerModel {
        ControllerModel(startBackgroundWork: false, helper: HelperClient(executableOverride: URL(fileURLWithPath: "/usr/bin/false")))
    }
    /// The Settings page as Activity draws it (the hub fixture, themed as the window is), in an off-screen window.
    static func page(_ panel: ControlPanel, width: CGFloat, height: CGFloat) -> (NSWindow, NSHostingView<AnyView>) {
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(panel.frame(width: width, height: height).cosControlTheme()))
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        pump(2.0)
        return (window, host)
    }
    static func allScrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { allScrollViews(in: $0) }
    }
    /// The page's own scroll view: the widest one whose content is taller than what it shows.
    static func pageScroll(_ host: NSView) -> NSScrollView? {
        allScrollViews(in: host).filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1 }.max { $0.frame.width < $1.frame.width }
    }
    /// Every editable text field under a view (SwiftUI's TextField on the Mac is one).
    static func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).flatMap { $0.isEditable ? [$0] : nil } ?? []) + view.subviews.flatMap { textFields(in: $0) }
    }
    /// Text read off a drawing, each with its box in the whole drawing's normalized, bottom-origin coordinates. `region` limits
    /// the read to a band of the drawing: a 3200 pt page is scaled down too far for an 11 pt line to read whole (run 11).
    struct Read { let text: String; let box: CGRect }
    static func ocr(_ rep: NSBitmapImageRep, region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [Read] {
        guard let image = rep.cgImage else { return [] }
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
        request.regionOfInterest = region
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { o in
            guard let text = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            return Read(text: text, box: CGRect(x: region.minX + b.minX * region.width, y: region.minY + b.minY * region.height,
                                                width: b.width * region.width, height: b.height * region.height))
        }
    }
    static func snapshot(_ host: NSView) -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }
    /// The pixel rows that differ between two drawings of the same view, top first, in points from the top. `skip` is a band of
    /// columns, in points from the left, left out of the comparison: the page's overlay scroller, which AppKit shows after a
    /// scroll and fades over the next second (run 10's PNGs, 2026-11-17), whatever the page does.
    static func changedRows(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, height: CGFloat, skip: ClosedRange<CGFloat>? = nil) -> [Double] {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, a.bytesPerRow == b.bytesPerRow,
              let pa = a.bitmapData, let pb = b.bitmapData else { return [-1] }
        let scale = Double(a.pixelsHigh) / Double(height), bytes = a.bitsPerPixel / 8, width = a.pixelsWide * bytes
        let x0 = skip.map { min(width, max(0, Int(Double($0.lowerBound) * scale) * bytes)) } ?? width
        let x1 = skip.map { min(width, max(0, Int((Double($0.upperBound) * scale).rounded(.up)) * bytes)) } ?? width
        return (0..<a.pixelsHigh).filter { y in
            let ra = pa + y * a.bytesPerRow, rb = pb + y * b.bytesPerRow
            return memcmp(ra, rb, x0) != 0 || (x1 < width && memcmp(ra + x1, rb + x1, width - x1) != 0)
        }.map { Double($0) / scale }
    }

    /// The tap on the real Settings pages: a task folder typed and not saved survives a trip through General and a look tap; the
    /// Look row keeps its height (only the row's own pixels change, and the page keeps its offset) at a narrow and a wide window,
    /// in the hub and in classic Settings. Run first by Tests/run-look.sh, so a kill here names these checks.
    static func hubChecks() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: COSLook.defaultsKey); defaults.removeObject(forKey: COSLook.appliedKey)
        defaults.set(false, forKey: SettingsHub.classicKey)
        defaults.removeObject(forKey: SettingsHub.lastCategoryKey)

        // The reserve (merge run's reserve-removed mutant survived, 2026-11-17 11:31): at the shipped widths all three wordings
        // happen to wrap alike, so only a sweep of widths shows what the hidden tallest wording is for. At every width from
        // 100 to 400 pt the line is one height whatever it says; at least one width wraps the wordings differently, or the sweep
        // proves nothing.
        do {
            func height(_ chosen: COSLook, _ applied: COSLook, _ width: CGFloat, reserve: Bool = true) -> CGFloat {
                defaults.set(applied.rawValue, forKey: COSLook.appliedKey)
                let line = COSLook.helperLine(chosen: chosen, applied: applied)
                let view: AnyView = reserve ? AnyView(COSLookHelperLine(chosenRaw: chosen.rawValue).frame(width: width))
                    : AnyView(Text(line).font(COSType.body(11)).lineLimit(nil).fixedSize(horizontal: false, vertical: true).frame(width: width))
                let host = NSHostingView(rootView: view)
                return host.fittingSize.height
            }
            var uneven: [CGFloat] = [], wrapsApart: [CGFloat] = []
            for width in stride(from: CGFloat(100), through: 400, by: 4) {
                let states = [(COSLook.amber, COSLook.amber), (.espresso, .amber), (.amber, .espresso)]
                if Set(states.map { height($0.0, $0.1, width) }).count != 1 { uneven.append(width) }
                if Set(states.map { height($0.0, $0.1, width, reserve: false) }).count != 1 { wrapsApart.append(width) }
            }
            check(!wrapsApart.isEmpty, "[reserve] the sweep reaches widths where the bare wordings wrap differently (else it proves nothing)")
            check(uneven.isEmpty, "[reserve] the line under Look is one height at every width whatever it says: differs at \(uneven.prefix(6)) pt (bare wordings differ at \(wrapsApart.prefix(6)))")
            defaults.removeObject(forKey: COSLook.defaultsKey); defaults.removeObject(forKey: COSLook.appliedKey)
        }

        // The typed draft (lead 08:2x): Work, edit a task folder without Save, General, tap the other look, back to Work.
        do {
            let model = offlineModel()
            model.domainOptions = ["quilt", "personal"].compactMap { DomainOption(.object(["name": .string($0)])) }
            var status = model.status; status.tasksGate = "fixture"; model.status = status
            let (window, host) = page(ControlPanel.hubFixture(model: model, category: .work), width: 1280, height: 1600)
            let field = textFields(in: host).first { $0.stringValue == "quilt" }
            check(field != nil, "[draft] the Work page draws the task folders as fields: \(textFields(in: host).map(\.stringValue))")
            if let field {
                check(window.makeFirstResponder(field), "[draft] the task folder field takes focus")
                pump(0.2)
                (field.currentEditor() as? NSTextView)?.insertText("-unsaved", replacementRange: NSRange(location: 5, length: 0))
                pump(0.4)
                window.makeFirstResponder(nil); pump(0.4)
            }
            check(textFields(in: host).contains { $0.stringValue == "quilt-unsaved" } && model.domainOptions.map(\.name) == ["quilt", "personal"],
                  "[draft] the edit is typed and not saved: \(textFields(in: host).map(\.stringValue))")
            // To General through the product's own opener route (model.settingsHubTarget, as an "Open in Settings" link uses):
            // no synthetic event and no call to a view's event handler (Tests/desktop-safety-check.py, T1 12:03).
            model.settingsHubTarget = "hub.general.app"; pump(1.2)
            check(model.settingsHubTarget == nil, "[draft] the opener route was followed (its target is cleared once landed)")
            check(!textFields(in: host).contains { $0.stringValue == "quilt-unsaved" }, "[draft] General is open and the Work fields are gone")
            COSLook.set(.espresso); pump(1.0)
            check(COSLook.chosen == .espresso && COSLook.current == .amber, "[draft] the tap on General saved Espresso; the window still draws Amber")
            model.settingsHubTarget = "hub.work.domains"; pump(1.2)
            check(model.settingsHubTarget == nil, "[draft] the opener route back to Work was followed")
            check(textFields(in: host).contains { $0.stringValue == "quilt-unsaved" },
                  "[draft] back on Work after the tap, the unsaved task folder edit is still there: \(textFields(in: host).map(\.stringValue))")
            COSLook.set(.amber); COSLook.applyChosen()
            window.contentView = nil; window.close()
        }

        // The row's height (lead 08:2x): the tap redraws only the Look row's own pixels, and the page keeps its offset.
        for (route, classic) in [("hub", false), ("classic", true)] {
            for (size, width) in [("narrow", CGFloat(800)), ("wide", CGFloat(1280))] {
                defaults.removeObject(forKey: COSLook.defaultsKey); defaults.removeObject(forKey: COSLook.appliedKey)
                defaults.set(classic, forKey: SettingsHub.classicKey)
                let height: CGFloat = classic ? 3200 : 640
                let (window, host) = page(ControlPanel.hubFixture(model: offlineModel(), category: .general), width: width, height: height)
                // Scrolled so the Look row sits mid-window with rows below it in view: a page that shifted would show there.
                let scroll = classic ? nil : pageScroll(host)
                if let scroll { scroll.contentView.scroll(to: NSPoint(x: 0, y: 300)); scroll.reflectScrolledClipView(scroll.contentView); pump(0.4) }
                let scroller = pageScroll(host).map { $0.convert($0.bounds, to: host) }.map { ($0.maxX - 20)...$0.maxX }
                let offset = scroll?.contentView.bounds.origin.y
                let before = snapshot(host)
                // Control: with no tap, the page is still for a second (else the band below measures something else).
                pump(1.0)
                let quiet = changedRows(before, snapshot(host), height: height, skip: scroller)
                COSLook.set(.espresso); pump(1.0)
                let after = snapshot(host)
                let offsetAfter = pageScroll(host)?.contentView.bounds.origin.y
                let rows = changedRows(before, after, height: height, skip: scroller)
                let band = (rows.last ?? 0) - (rows.first ?? 0)
                if let dir = ProcessInfo.processInfo.environment["LOOK_SHOTS"] {
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    try? before.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(route)-\(size)-before.png"))
                    try? after.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(route)-\(size)-after.png"))
                }
                print("look diagnostic [row \(route) \(size)]: still \(quiet.isEmpty ? "yes" : "no, rows \(quiet.first ?? -1) to \(quiet.last ?? -1)"); offset \(offset ?? -1) then \(offsetAfter ?? -1); changed \(rows.first ?? -1) to \(rows.last ?? -1)")
                check(quiet.isEmpty, "[row \(route) \(size)] the page is still for a second with no tap: rows \(quiet.first ?? -1) to \(quiet.last ?? -1) changed")
                if !classic {
                    check(scroll != nil && offset == 300 && offsetAfter == offset,
                          "[row \(route) \(size)] the page keeps its scroll offset after the tap: \(offset ?? -1) then \(offsetAfter ?? -1)")
                }
                // The line under Look, read whole (Q1 09:57): the text holding "applies when you", joined with the text right below
                // it when it wraps, ends "leave Settings."; and that line is in the window with page drawn below it.
                // Read the band the tap changed, 80 pt either side (rows are points from the top; Vision's band is bottom-origin).
                let top = max(0, (rows.first ?? 0) - 80), bottom = min(Double(height), (rows.last ?? Double(height)) + 80)
                let seen = ocr(after, region: CGRect(x: 0, y: 1 - bottom / Double(height), width: 1, height: (bottom - top) / Double(height)))
                let anchor = seen.first { $0.text.contains("applies when you") }
                var line = anchor?.text ?? ""
                if let a = anchor?.box, !line.hasSuffix("Settings."),
                   let next = seen.filter({ $0.box.maxY <= a.minY + 0.002 && $0.box.maxX > a.minX && $0.box.minX < a.maxX })
                                  .max(by: { $0.box.maxY < $1.box.maxY }) {
                    line += " " + next.text
                }
                check(line.hasSuffix("leave Settings."), "[row \(route) \(size)] the line under Look reads whole, to 'leave Settings.', never cut off: '\(line)'")
                let below = Double(anchor?.box.minY ?? 0) * Double(height)
                check(anchor != nil && below >= 120, "[row \(route) \(size)] the Look line is in the window with page drawn below it: \(Int(below)) pt below, at least 120")
                check(!rows.isEmpty && band <= 72,
                      "[row \(route) \(size)] the tap redraws only the Look row (its pick and its line): changed rows \(rows.first ?? -1) to \(rows.last ?? -1) pt, \(band) pt tall")
                COSLook.set(.amber); pump(1.0)
                check(changedRows(before, snapshot(host), height: height, skip: scroller).isEmpty, "[row \(route) \(size)] choosing Amber again draws the page exactly as before")
                window.contentView = nil; window.close()
            }
        }
        defaults.removeObject(forKey: SettingsHub.classicKey); defaults.removeObject(forKey: SettingsHub.lastCategoryKey)
        defaults.removeObject(forKey: COSLook.defaultsKey); defaults.removeObject(forKey: COSLook.appliedKey)
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        // First run (Tests/run-look.sh): the real Settings pages.
        if CommandLine.arguments.contains("--hub") {
            hubChecks()
            print("look hub checks: \(passed) passed")
            print("PASS: look hub checks complete")
            return
        }
        // Second run (Tests/run-look.sh): a choice left waiting at quit is drawn at the next launch, before anything else reads it.
        if CommandLine.arguments.contains("--launch") {
            defaults.set("espresso", forKey: COSLook.defaultsKey); defaults.set("amber", forKey: COSLook.appliedKey)
            check(COSLook.current == .espresso && COSLook.chosen == .espresso && COSLook.pendingLine == nil,
                  "[launch] a look chosen before quit is drawn at the next launch")
            defaults.removeObject(forKey: COSLook.defaultsKey); defaults.removeObject(forKey: COSLook.appliedKey)
            print("look launch checks: \(passed) passed")
            print("PASS: look launch checks complete")
            return
        }
        defaults.removeObject(forKey: COSLook.defaultsKey); defaults.removeObject(forKey: COSLook.appliedKey)

        // The stored choice and the drawn look (option B, lead 2026-11-17 08:1x).
        check(COSLook.defaultsKey == "cos.look" && COSLook.appliedKey == "cos.look.applied", "[key] the choice is kept under cos.look, the drawn look under cos.look.applied")
        check(COSLook.current == .amber && COSLook.chosen == .amber, "[default] with nothing stored the look is Amber")
        for raw in ["amber", "", "Espresso", "ESPRESSO", "dark", "espresso "] { check(COSLook.parse(raw) == .amber, "[default] anything but espresso is Amber: \(raw)") }
        check(COSLook.parse("espresso") == .espresso && COSLook.parse(nil) == .amber, "[parse] espresso is Espresso; missing is Amber")
        let token = NotificationCenter.default.addObserver(forName: COSLook.didChange, object: nil, queue: nil) { _ in LookChecks.heard += 1 }
        COSLook.set(.espresso)
        check(defaults.string(forKey: COSLook.defaultsKey) == "espresso" && COSLook.chosen == .espresso && COSLook.current == .amber && heard == 1,
              "[pending] the tap saves Espresso and announces it; the windows still draw Amber")
        check(COSLook.pendingLine == "Espresso applies when you leave Settings.", "[pending] the row says the look applies when he leaves Settings: \(COSLook.pendingLine ?? "none")")
        COSLook.applyChosen()
        check(COSLook.current == .espresso && COSLook.pendingLine == nil, "[apply] leaving Settings draws the chosen look")
        COSLook.set(.amber); COSLook.applyChosen()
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
            COSLook.set(look); COSLook.applyChosen()
            for (name, color, amber, espresso) in cases {
                let want = look == .amber ? amber : espresso
                check(near(rgb(NSColor(color), .aqua), hex(want.0)), "[\(look.rawValue) light] \(name)")
                check(near(rgb(NSColor(color), .darkAqua), hex(want.1)), "[\(look.rawValue) dark] \(name)")
            }
        }

        // Plan-only Claude ink (403 proposal): both ids, in both looks and appearances. These are separate
        // from SessionUsageChart.seriesColor: changing chart colours cannot satisfy these checks.
        for look in COSLook.allCases {
            COSLook.set(look); COSLook.applyChosen()
            for provider in ["claude", "claude_desktop"] {
                let ink = NSColor(PlanRulerStyle.color(provider))
                check(near(rgb(ink, .aqua), [180, 95, 38], 1), "[plan \(look.rawValue) light] \(provider) orange")
                // The lead 12:1x: 4.5:1 or better against the plan ruler's card (COSPalette.card), in each look and appearance.
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    let r = planContrast(rgb(ink, appearance), rgb(NSColor(COSPalette.card), appearance))
                    check(r >= 4.5, "[plan \(look.rawValue) \(appearance == .aqua ? "light" : "dark")] \(provider) orange \(String(format: "%.2f", r)):1 on the card, under 4.5")
                }
                check(near(rgb(ink, .darkAqua), [226, 146, 92], 1), "[plan \(look.rawValue) dark] \(provider) orange")
                for state in ["fresh", "older", "limit", "reading", "not_read", "failed", "paused"] {
                    let line = PlanLine(provider: provider, name: provider, state: state, usedPct: 48, gonePct: 17,
                                        windowWords: "", short: "", shortLong: "", long: "Older reading: yesterday 10:50 PM.",
                                        quiet: "", readAt: nil, estimate: nil)
                    check(PlanRulerStyle.fillOpacity(line) == (state == "older" ? 0.55 : 1), "[plan] \(provider) \(state) opacity")
                    if state == "limit" {
                        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                            check(near(rgb(NSColor(PlanRulerStyle.fill(line, color: PlanRulerStyle.color(provider))), appearance),
                                       rgb(NSColor(COSPalette.danger), appearance), 1), "[plan] \(provider) limit keeps native danger fill")
                        }
                    }
                }
            }
            for provider in ["codex", "cursor"] {
                for state in ["fresh", "older", "limit"] {
                    let line = PlanLine(provider: provider, name: provider, state: state, usedPct: 48, gonePct: nil,
                                        windowWords: "", short: "", shortLong: "", long: "", quiet: "", readAt: nil, estimate: nil)
                    check(PlanRulerStyle.fillOpacity(line) == 1, "[plan] \(provider) \(state) unchanged")
                }
            }
        }
        // The plan block above leaves the last look (Espresso) applied; the drawn checks below start from Amber (U1 12:12).
        COSLook.set(.amber); COSLook.applyChosen()
        check(COSLook.current == .amber && COSLook.chosen == .amber, "[plan] the plan checks leave Amber drawn for the checks after them")

        // The tap and leaving Settings, drawn. After the tap nothing is rebuilt (a typed draft and the page stay); after leaving,
        // the same view draws the new look. Each drawing is compared with a plain AppKit control read the same way. A window that
        // follows the system (nil appearance, as his windows do) is drawn too.
        COSLook.set(.amber); COSLook.applyChosen()
        for appearance in [NSAppearance.Name.aqua, .darkAqua, nil] {
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = appearance.flatMap { NSAppearance(named: $0) }
            let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let side = (appearance == nil ? "system " : "") + (dark ? "dark" : "light")
            let amberControl = control(dark ? 0xf29a45 : 0xa8481a, in: window), espressoControl = control(dark ? 0xd9b06a : 0x89662d, in: window)
            check(zip(amberControl, espressoControl).contains { abs($0 - $1) > 12 }, "[repaint \(side)] the Amber and Espresso controls read apart: \(amberControl) and \(espressoControl)")
            seen = []
            let host = NSHostingView(rootView: StateProbe().cosControlTheme())
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
            pump(1.0)
            var got = middlePixel(host)
            print("look diagnostic [\(side)]: Amber control \(amberControl), Espresso control \(espressoControl), accent view \(got)")
            check(near(got, amberControl, 2), "[repaint \(side)] the first drawing is Amber (control \(amberControl)), drew \(got)")
            COSLook.set(.espresso); pump(1.0)
            got = middlePixel(host)
            check(near(got, amberControl, 2) && seen.count == 1, "[tap \(side)] after the tap, still Amber and not rebuilt (what he typed stays); drew \(got), copies \(seen.count)")
            COSLook.applyChosen(); pump(1.0)
            got = middlePixel(host)
            check(near(got, espressoControl, 2), "[repaint \(side)] after leaving Settings the same view draws Espresso (control \(espressoControl)); drew \(got)")
            COSLook.set(.amber); COSLook.applyChosen(); pump(1.0)
            got = middlePixel(host)
            check(near(got, amberControl, 2), "[repaint \(side)] and back to Amber (control \(amberControl)); drew \(got)")
            check(window.appearance?.name == appearance, "[repaint \(side)] the window keeps its own appearance (nil stays nil)")
            window.contentView = nil
            window.close()
        }

        // The page does not move: a scrolled page keeps its offset after the tap.
        do {
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 60, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: ScrollView { VStack(spacing: 0) { ForEach(0..<40, id: \.self) { _ in Rectangle().fill(TodayInk.panel).frame(height: 40) } } }
                .frame(width: 60, height: 200).cosControlTheme())
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 60, height: 200)
            pump(1.0)
            let scroll = scrollView(in: host)
            scroll?.contentView.scroll(to: NSPoint(x: 0, y: 300)); if let scroll { scroll.reflectScrolledClipView(scroll.contentView) }
            pump(0.4)
            let before = scroll?.contentView.bounds.origin.y ?? -1
            COSLook.set(.espresso); pump(1.0)
            let after = scrollView(in: host)?.contentView.bounds.origin.y ?? -2
            check(scroll != nil && before == 300 && after == before, "[tap] the page keeps its scroll offset after the tap: \(before) then \(after)")
            COSLook.set(.amber); COSLook.applyChosen()
            window.contentView = nil
            window.close()
        }

        // Leaving Settings: the panel carrying the hook is unmounted (Back, Home, another section), or its window closes.
        for route in ["panel unmounted", "window closed"] {
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(StateProbe().onDisappear { COSLook.applyChosen() }))
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
            pump(0.8)
            COSLook.set(.espresso); pump(0.3)
            if route == "panel unmounted" { host.rootView = AnyView(EmptyView()) } else { window.close(); window.contentView = nil }
            pump(0.8)
            check(COSLook.current == .espresso, "[leave] \(route): the chosen look is drawn")
            COSLook.set(.amber); COSLook.applyChosen()
            window.contentView = nil
            window.close()
        }

        defaults.removeObject(forKey: COSLook.defaultsKey); defaults.removeObject(forKey: COSLook.appliedKey)
        print("look checks: \(passed) passed")
        print("PASS: look checks complete")
    }
}
