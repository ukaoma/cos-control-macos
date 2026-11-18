import AppKit
import SwiftUI
import Foundation

/// 0.5.403 (Miles 2026-11-18 09:14, "why did we add this outline to the status bar"): the session pet draws the same pixels in
/// Amber and in Espresso, light and dark. Espresso is 0.5.401's palette exactly (activity-today-pins), so an Amber render that
/// equals the Espresso one is 0.5.401's pet. Same render path as PetComposerUI (SessionPetCanary.column, a real
/// ControllerModel with background work off), drawn windowless and read with cacheDisplay.
///   1. CONTROL: a look-following swatch (COSPalette.line) must DIFFER between the looks, so a look switch that never reached
///      the renderer cannot pass this check.
///   2. RING: a capsule stroked with COSPalette.espressoLine in Amber equals one stroked with 0.5.401's literal line colour.
///   3. PET: the pet column at rest (ledger bar and caption, sprite) in Amber equals Espresso on every pixel that is stable
///      between two renders of the same look (animation is masked out, and the mask must cover most of the image).
///   4. DICTATION (0.5.403): the listening pill (as the pet builds it) and the dictation card equal across the looks. The
///      fix editor needs a stored record and is held by pet-fixed-colours-pins.py only.
/// Run: Tests/run-pet-look-pixels.sh [output dir]
@main @MainActor
struct PetLookPixels {
    static func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.16)) }

    static func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String) {
        if !ok { print("check failed [\(what)]: \(detail())"); exit(1) }
    }

    static func setLook(_ look: COSLook) {
        UserDefaults.standard.set(look.rawValue, forKey: COSLook.defaultsKey)
        UserDefaults.standard.set(look.rawValue, forKey: COSLook.appliedKey)
        check(COSLook.current == look, "look", "the run draws \(COSLook.current.rawValue), not \(look.rawValue)")
    }

    struct Pixels { let width: Int; let height: Int; let rgba: [UInt8] }

    static func draw<V: View>(_ view: V, size: NSSize, dark: Bool, name: String, output: URL) -> Pixels {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        pump(); host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); pump(); pump()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("no bitmap for \(name)") }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: output.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
        // Normalise to 8-bit sRGB RGBA so two renders compare byte for byte.
        let w = rep.pixelsWide, h = rep.pixelsHigh
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let image = rep.cgImage else { fatalError("no context for \(name)") }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return Pixels(width: w, height: h, rgba: buffer)
    }

    /// Pixels that differ by more than `tolerance` in any channel, counted over `mask` (nil: every pixel).
    static func differing(_ a: Pixels, _ b: Pixels, mask: [Bool]? = nil, tolerance: Int = 2) -> Int {
        precondition(a.width == b.width && a.height == b.height, "render sizes differ")
        var n = 0
        for i in 0..<(a.width * a.height) where mask?[i] ?? true {
            let o = i * 4
            for c in 0..<4 where abs(Int(a.rgba[o + c]) - Int(b.rgba[o + c])) > tolerance { n += 1; break }
        }
        return n
    }

    static func stableMask(_ a: Pixels, _ b: Pixels) -> [Bool] {
        (0..<(a.width * a.height)).map { i in
            let o = i * 4
            return (0..<4).allSatisfy { abs(Int(a.rgba[o + $0]) - Int(b.rgba[o + $0])) <= 2 }
        }
    }

    static func session(_ id: String, provider: String, name: String, state: String) -> ClaudeSession {
        guard let s = ClaudeSession(.object([
            "id": .string(id), "sessionId": .string(id), "provider": .string(provider),
            "name": .string(name), "workspace": .string("MU-Chief-Staff"),
            "state": .string(state), "alive": .bool(true), "waitingFor": .string(state == "waiting" ? "permission" : ""),
            "createdAt": .string("2026-09-17T18:40:00Z"), "updatedAt": .string("2026-09-17T18:58:00Z"),
            "discussionSummary": .string("Pet look pixels"),
        ])) else { fatalError("session fixture failed to parse") }
        return s
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/cos-pet-look-pixels")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let model = ControllerModel(startBackgroundWork: false)
        precondition(!model.backgroundWorkEnabled)
        let presenter = SessionPetPresenter()
        model.petEnabled = true
        // A waiting row and a running row: the ledger draws both segments, its caption, and the ring round it.
        model.petSessions = [
            session("11111111-1111-4111-8111-111111111111", provider: "claude", name: "Pet look pixels", state: "waiting"),
            session("codex-2026-11-18-pet", provider: "codex", name: "Pet look pixels two", state: "running"),
        ]
        model.petExpanded = false
        model.petComposeTarget = nil
        let column = NSSize(width: 412, height: 420)
        let swatch = NSSize(width: 60, height: 24)
        let ringLiteral = Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(red: 0.79, green: 0.66, blue: 0.43, alpha: 0.16)
                : NSColor(red: 0.45, green: 0.34, blue: 0.16, alpha: 0.20)
        })
        func ring(_ color: Color) -> some View {
            ZStack { Color.white; Capsule().stroke(color, lineWidth: 1).padding(4) }
        }

        var summary: [String] = []
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            setLook(.espresso)
            let controlE = draw(Rectangle().fill(COSPalette.line), size: swatch, dark: dark, name: "control-espresso", output: output)
            let ringE = draw(ring(ringLiteral), size: swatch, dark: dark, name: "ring-0.5.401", output: output)
            let petE1 = draw(SessionPetCanary.column(model: model, presenter: presenter), size: column, dark: dark, name: "pet-espresso-1", output: output)
            let petE2 = draw(SessionPetCanary.column(model: model, presenter: presenter), size: column, dark: dark, name: "pet-espresso-2", output: output)
            setLook(.amber)
            let controlA = draw(Rectangle().fill(COSPalette.line), size: swatch, dark: dark, name: "control-amber", output: output)
            let ringA = draw(ring(COSPalette.espressoLine), size: swatch, dark: dark, name: "ring-amber", output: output)
            let petA1 = draw(SessionPetCanary.column(model: model, presenter: presenter), size: column, dark: dark, name: "pet-amber-1", output: output)
            let petA2 = draw(SessionPetCanary.column(model: model, presenter: presenter), size: column, dark: dark, name: "pet-amber-2", output: output)

            let control = differing(controlE, controlA)
            check(control > controlE.width * controlE.height / 2, "look control",
                  "\(mode): COSPalette.line drew the same in Amber and Espresso (\(control) px differ), so the look switch never reached the renderer")
            let ringDiff = differing(ringE, ringA)
            check(ringDiff == 0, "ring colour", "\(mode): the espressoLine ring in Amber differs from 0.5.401's line on \(ringDiff) px")

            var mask = stableMask(petE1, petE2)
            let maskA = stableMask(petA1, petA2)
            for i in mask.indices { mask[i] = mask[i] && maskA[i] }
            let stable = mask.filter { $0 }.count, total = petE1.width * petE1.height
            check(stable * 10 >= total * 9, "stable pixels", "\(mode): only \(stable) of \(total) pixels are stable between two renders of one look")
            let drawn = (0..<total).filter { mask[$0] && petE1.rgba[$0 * 4 + 3] > 0 }.count
            check(drawn > 2000, "pet drawn", "\(mode): the pet column drew only \(drawn) opaque stable pixels")
            let pet = differing(petE1, petA1, mask: mask)
            check(pet == 0, "pet colours", "\(mode): the pet in Amber differs from Espresso (0.5.401) on \(pet) of \(stable) stable px (PNGs in \(output.path))")
            summary.append("\(mode): control \(control) px differ, ring 0, pet 0 of \(stable) stable px (\(drawn) drawn)")

            // 4. 0.5.403 (lead 09:5x, option A): the dictation views the pet mounts (and the Dock pill mounts) keep 0.5.401's
            //    colours: the listening pill as the pet builds it (floating: false) and the dictation card match across looks.
            let petSize = PetSize(preset: .medium, customPixels: PetSize.mediumPixels)
            // No clock in the frame (12:2x run: the listening timer read 0:00 then 0:01 and the ring moved between the looks):
            // a countdown paused at a fixed point, and the transcribing pill, which draws the same chrome and no time.
            let fixedStart = Date(timeIntervalSince1970: 1_800_000_000)
            var countdown = DictationCountdown(start: fixedStart)
            countdown.pause(at: fixedStart.addingTimeInterval(5))
            let failure = DictationCard(kind: .failed("No speech engine is set up on this Mac.", action: .openTranscriptionSettings),
                                        recordID: nil, text: "", countdown: countdown)
            let meter = DictationMeterFeed()
            let dictationViews = VStack(spacing: 12) {
                DictationListeningPill(pill: .transcribing, meter: meter, floating: false, size: petSize, reduceMotion: true)
                DictationCardView(store: model.dictation, card: failure, size: petSize, reduceMotion: true)
            }.padding(12).background(Color.white)
            let dsize = NSSize(width: 360, height: 220)
            setLook(.espresso)
            let dE = (1...2).map { draw(dictationViews, size: dsize, dark: dark, name: "dictation-espresso-\($0)", output: output) }
            setLook(.amber)
            let dA = (1...2).map { draw(dictationViews, size: dsize, dark: dark, name: "dictation-amber-\($0)", output: output) }
            var dmask = stableMask(dE[0], dE[1]); let dmaskA = stableMask(dA[0], dA[1])
            for i in dmask.indices { dmask[i] = dmask[i] && dmaskA[i] }
            let dstable = dmask.filter { $0 }.count
            check(dstable * 10 >= dmask.count * 8, "dictation stable pixels", "\(mode): only \(dstable) of \(dmask.count) dictation pixels are stable")
            let dpet = differing(dE[0], dA[0], mask: dmask)
            check(dpet == 0, "dictation on the pet", "\(mode): the pet's dictation pill and card differ between the looks on \(dpet) of \(dstable) stable px")
            summary.append("\(mode) dictation: pill and card 0 of \(dstable) stable px")
        }
        print("PASS: pet look pixels: the session pet draws 0.5.401's colours in Amber and Espresso; " + summary.joined(separator: "; "))
    }
}
