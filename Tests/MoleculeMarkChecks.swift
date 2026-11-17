import AppKit
import Darwin
import SwiftUI

/// 0.5.402 native molecule (Miles 2026-11-17 08:37, "get the Mac animation in today without skipping QA"), run by
/// Tests/run-molecule-mark.sh: the whole app compiled with this file and Resources/MoleculeMarks beside the binary (as
/// Contents/Resources in the app). Every view sits in a borderless window at -20000 that is never ordered in; the process
/// never becomes active; nothing is clicked or typed.
///
/// What it settles: the six PNGs load and are cut once; 24 distinct working frames; the full lockup's wordmark and gap are
/// pixel for pixel the plain COSLockupView's; the rail mark steps through frames only while it is the eligible owner, and
/// holds one still frame when hidden or not the owner (every Settings page); a CPU reading with one mark running against
/// the same mark held still. Reduce Motion is the pure policy's (Tests/molecule-policy-checks.swift): SwiftUI gives no
/// public setter for that environment value, so it is not driven here.
@main @MainActor struct MoleculeMarkChecks {
    static var failures: [String] = []
    static func check(_ ok: Bool, _ what: String) {
        if ok { print("ok: \(what)") } else { failures.append(what); print("check FAILED: \(what)") }
    }

    static let working = COSMoleculeActivity(hasTrustedCurrentSessionRead: true, isWorking: true, isWaiting: false)
    static func playback(visible: Bool = true, owner: Bool = true) -> COSMoleculePlayback {
        COSMoleculePlayback(isVisible: visible, isLocked: false, isDisplayAsleep: false, isPlaybackOwner: owner)
    }

    @MainActor final class Host {
        let window: NSWindow
        let view: NSView
        init<V: View>(_ root: V, width: CGFloat, height: CGFloat, dark: Bool) {
            let hosting = NSHostingView(rootView: root.frame(width: width, height: height).background(TodayInk.page))
            window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.appearance = appearance; hosting.appearance = appearance
            window.contentView = hosting
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            view = hosting
        }
        func bitmap() -> NSBitmapImageRep {
            view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }
        func png() -> Data { bitmap().representation(using: .png, properties: [:])! }
        func close() { window.contentView = nil; window.close() }
    }

    /// A cut cell's exact pixels (drawn into its own RGBA buffer, since a cropped CGImage shares the whole strip's data).
    static func cellKey(_ image: NSImage?) -> Data {
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return Data() }
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? Data(bytes) : Data()
    }

    static func pump(_ seconds: Double) { let end = Date().addingTimeInterval(seconds); while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }

    static func cpuSeconds() -> Double {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        // 1. The six PNGs load from MoleculeMarks and are decoded and cut once.
        for dark in [true, false] {
            check(COSMoleculeImages.glass(dark: dark) != nil, "[resources] the \(dark ? "dark" : "light") glass still loads")
            for hi in [true, false] {
                check((0..<24).allSatisfy { COSMoleculeImages.frame($0, dark: dark, highResolution: hi) != nil }, "[resources] 24 frames, \(dark ? "dark" : "light") \(hi ? 128 : 64) px")
            }
        }
        let reads = COSMoleculeImages.diskReads
        for _ in 0..<3 { for dark in [true, false] { _ = COSMoleculeImages.glass(dark: dark); for hi in [true, false] { for i in 0..<24 { _ = COSMoleculeImages.frame(i, dark: dark, highResolution: hi) } } } }
        check(reads == 6 && COSMoleculeImages.diskReads == 6, "[resources] six disk reads in all, none per frame (\(reads) then \(COSMoleculeImages.diskReads))")

        // 2. Frame stepping (full lockup, 2x). The accepted strip (hash-pinned by molecule-resource-checks.py) is three pulses
        //    out of a rest pose: 24 cells, 10 distinct (rest 0, 6-8, 14-16, 22-23; 1=5, 2=4, 9=13, 10=12, 17=21, 18=20; 3, 11 and
        //    19 alone). So the rendered frames must group exactly as the strip's own cells group, 10 distinct, and the glass is
        //    none of them. A slice that repeats, shifts or drops a cell changes the grouping and fails here.
        for dark in [true, false] {
            let cells = (0..<24).map { cellKey(COSMoleculeImages.frame($0, dark: dark, highResolution: true)) }
            var rendered: [Data] = []
            for i in 0..<24 {
                let host = Host(COSMoleculeRailArtwork(form: .full, frame: i, dark: dark, highResolution: true).foregroundStyle(TodayInk.ink),
                                width: 75.2030947776, height: 20, dark: dark)
                rendered.append(host.png()); host.close()
            }
            let glass = Host(COSMoleculeRailArtwork(form: .full, frame: nil, dark: dark, highResolution: true).foregroundStyle(TodayInk.ink), width: 75.2030947776, height: 20, dark: dark)
            let glassPNG = glass.png(); glass.close()
            var mismatched = 0
            for i in 0..<24 { for j in (i + 1)..<24 where (cells[i] == cells[j]) != (rendered[i] == rendered[j]) { mismatched += 1 } }
            // Q1 10:44: the slicer must cut the strip at the right cells, not just any 10. Two guards independent of
            // PetSpriteStrip.slice. (a) The literal grouping of the hash-pinned strip: an offset of 1 to 7 cells fails it.
            // (b) Each cut cell equals column i cropped straight from the raw strip PNG: this also fails an offset of 8 or 16,
            // which keeps the grouping (the strip repeats every 8 cells) but would hold pulse 2's peak instead of cell 3 (the
            // Reduce Motion, hidden and Settings frame, the first pulse's peak).
            let literal: [[Int]] = [[0, 6, 7, 8, 14, 15, 16, 22, 23], [1, 5], [2, 4], [3], [9, 13], [10, 12], [11], [17, 21], [18, 20], [19]]
            var group = [Int](repeating: -1, count: 24)
            for (g, members) in literal.enumerated() { for m in members { group[m] = g } }
            for i in 0..<24 { for j in (i + 1)..<24 where (cells[i] == cells[j]) != (group[i] == group[j]) { mismatched += 1 } }
            var offCells = 24
            if let url = Bundle.main.url(forResource: "work_\(dark ? "dark" : "light")_128_strip", withExtension: "png", subdirectory: "MoleculeMarks"),
               let strip = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil), strip.width == 128 * 24, strip.height == 128 {
                offCells = (0..<24).filter { i in
                    cellKey(strip.cropping(to: CGRect(x: i * 128, y: 0, width: 128, height: 128)).map { NSImage(cgImage: $0, size: NSSize(width: 64, height: 64)) }) != cells[i]
                }.count
            }
            let sourceDistinct = Set(cells).count, renderedDistinct = Set(rendered).count
            check(!cells.contains(Data()) && sourceDistinct == 10 && renderedDistinct == 10 && mismatched == 0 && offCells == 0 && !rendered.contains(glassPNG),
                  "[frames] each cell is the strip's own column, the cells group as the literal grouping, and the 24 rendered frames group as the cells (\(sourceDistinct) distinct in the strip, \(renderedDistinct) rendered, \(mismatched) pairs differ, \(offCells) cells off their column) and the glass is none of them, \(dark ? "dark" : "light")")
        }

        // 3. The wordmark and its gap are the plain lockup's, pixel for pixel (only the molecule region changes).
        for dark in [true, false] {
            let plain = Host(COSLockupView(height: 20).foregroundStyle(TodayInk.ink), width: 75.2030947776, height: 20, dark: dark).bitmap()
            let rail = Host(COSMoleculeRailArtwork(form: .full, frame: 3, dark: dark, highResolution: true).foregroundStyle(TodayInk.ink), width: 75.2030947776, height: 20, dark: dark).bitmap()
            let scale = CGFloat(plain.pixelsWide) / 75.2030947776
            let firstWordColumn = Int((18.2282398453 * scale).rounded(.up)) + 1
            var differing = 0, compared = 0
            if plain.pixelsWide == rail.pixelsWide && plain.pixelsHigh == rail.pixelsHigh {
                for x in firstWordColumn..<plain.pixelsWide { for y in 0..<plain.pixelsHigh {
                    compared += 1
                    if plain.colorAt(x: x, y: y) != rail.colorAt(x: x, y: y) { differing += 1 }
                } }
            }
            check(compared > 0 && differing == 0, "[wordmark] columns \(firstWordColumn)... identical to COSLockupView, \(dark ? "dark" : "light") (\(differing) of \(compared) differ)")
        }

        // 4. Live: the eligible owner steps through frames; hidden or not the owner holds frame 03 (every Settings page).
        func frames(_ play: COSMoleculePlayback, seconds: Double) -> (distinct: Int, png: Data, still: Data) {
            let host = Host(COSMoleculeRailMark(form: .full, activity: working, playback: play).foregroundStyle(TodayInk.ink), width: 75.2030947776, height: 20, dark: true)
            pump(0.3)
            var seen = Set<Data>()
            let first = host.png()
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { pump(1.0 / 24); seen.insert(host.png()) }
            let last = host.png(); host.close()
            return (seen.count, first, last)
        }
        let still3 = Host(COSMoleculeRailArtwork(form: .full, frame: 3, dark: true, highResolution: true).foregroundStyle(TodayInk.ink), width: 75.2030947776, height: 20, dark: true)
        let still3PNG = still3.png(); still3.close()
        // Lead 10:42 (owed): no check here may depend on how many frames a loaded Mac draws in wall-clock time.
        // (a) The clock with no wall clock: at 25 fixed injected times, each the middle of a cell's slot, the policy the view's
        //     TimelineView reads (COSMoleculePolicy.frame(at:)) picks cells 0 to 23 in order, then cell 0 again.
        // (b) The mounted owner moves at all: read until a frame differs from the first, for up to 10 s. Load can slow
        //     that, but only a view that never ticks fails it. The 2.5 s count is printed as a measure, never checked.
        let cycleStart = 3600.0   // 1,800 whole 2 s cycles after the reference date: phase 0
        let clock = (0...24).map { k in
            COSMoleculePolicy.frame(at: Date(timeIntervalSinceReferenceDate: cycleStart + (Double(k) + 0.5) * COSMoleculePolicy.frameInterval))
        }
        let measured = frames(playback(), seconds: 2.5)
        print("measure: the live owner showed \(measured.distinct) distinct frames in 2.5 s offscreen")
        func movesWithin(_ seconds: Double) -> (moved: Bool, after: Double) {
            let host = Host(COSMoleculeRailMark(form: .full, activity: working, playback: playback()).foregroundStyle(TodayInk.ink), width: 75.2030947776, height: 20, dark: true)
            pump(0.3)
            let first = host.png(), start = Date()
            var moved = false
            while !moved && Date().timeIntervalSince(start) < seconds { pump(1.0 / 24); moved = host.png() != first }
            let after = Date().timeIntervalSince(start); host.close()
            return (moved, after)
        }
        let motion = movesWithin(10)
        check(clock == Array(0..<24) + [0] && motion.moved,
              "[live] the clock picks cells 0 to 23 in order at fixed injected times, then 0 again, and the mounted owner moves (\(clock == Array(0..<24) + [0] ? "clock right" : "clock \(clock)"); moved after \(String(format: "%.2f", motion.after)) s of 10)")
        let hidden = frames(playback(visible: false), seconds: 0.6)
        check(hidden.distinct == 1 && hidden.png == hidden.still && hidden.png == still3PNG, "[hidden] one still frame 03 over 0.6 s (\(hidden.distinct) distinct)")
        let notOwner = frames(playback(owner: false), seconds: 0.6)
        check(notOwner.distinct == 1 && notOwner.png == notOwner.still && notOwner.png == still3PNG, "[settings] not the owner (any Settings page): one still frame 03 over 0.6 s (\(notOwner.distinct) distinct)")

        // 5. CPU over 10 s: one mark running, then the same mark held still (not the owner).
        func cpu(_ play: COSMoleculePlayback) -> Double {
            let host = Host(COSMoleculeRailMark(form: .full, activity: working, playback: play).foregroundStyle(TodayInk.ink), width: 75.2030947776, height: 20, dark: true)
            pump(0.5)
            let c0 = cpuSeconds(), t0 = Date()
            pump(10)
            let used = (cpuSeconds() - c0) / Date().timeIntervalSince(t0) * 100
            host.close()
            return used
        }
        let still = cpu(playback(owner: false)), running = cpu(playback())
        print(String(format: "measure: CPU over 10 s, one rail mark: still %.2f%%, running %.2f%% of one core (offscreen harness, not the installed app)", still, running))

        // 6. Review renders: the full lockup and the compact mark at glass, 00, 03 and 12, dark and light.
        for dark in [true, false] {
            for (label, frame) in [("glass", nil), ("00", 0), ("03", 3), ("12", 12)] as [(String, Int?)] {
                let full = Host(HStack(spacing: 10) {
                    COSMoleculeRailArtwork(form: .full, frame: frame, dark: dark, highResolution: true).foregroundStyle(TodayInk.ink)
                    Text("Control").font(COSType.display(20, weight: .medium)).foregroundStyle(TodayInk.ink)
                }.padding(12), width: 200, height: 48, dark: dark)
                try? full.png().write(to: out.appendingPathComponent("rail-full-\(label)-\(dark ? "dark" : "light").png")); full.close()
                let compact = Host(COSMoleculeRailArtwork(form: .compact, frame: frame, dark: dark, highResolution: true).padding(8), width: 40, height: 40, dark: dark)
                try? compact.png().write(to: out.appendingPathComponent("rail-compact-\(label)-\(dark ? "dark" : "light").png")); compact.close()
            }
        }

        if failures.isEmpty { print("molecule mark checks: all passed") } else { print("molecule mark checks: \(failures.count) FAILED"); exit(1) }
    }
}
