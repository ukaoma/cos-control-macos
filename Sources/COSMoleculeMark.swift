import AppKit
import SwiftUI

/// Only the native rail opts into this composite. COSLockupView and the pet retain their existing behavior.
/// Parent supplies already-folded canonical session truth and lifecycle facts; this view does no I/O polling.
struct COSMoleculeRailMark: View {
    enum Form: Equatable { case full, compact }
    let form: Form
    let activity: COSMoleculeActivity
    let playback: COSMoleculePlayback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var mounted = false

    private var presentation: COSMoleculePresentation {
        // Parity with the web (lead 09:10): the window's own facts decide; whether COS is the front app does not.
        return COSMoleculePolicy.presentation(activity: activity, playback: playback,
                                       isMounted: mounted, reduceMotion: reduceMotion)
    }

    var body: some View {
        COSMoleculeRailLayout(form: form) {
            playbackArtwork
        }
        .onAppear { mounted = true }
        .onDisappear { mounted = false }
        .accessibilityHidden(true) // Existing parent header owns the single "COS Control" label.
        .allowsHitTesting(false)
    }

    @ViewBuilder private var playbackArtwork: some View {
        Group {
            if presentation == .animated {
                // The only moving clock lives in this artwork subtree, never around Today/the rail/its rows.
                // The conditional removes the schedule entirely on every ineligible lifecycle/state transition.
                TimelineView(.animation(minimumInterval: COSMoleculePolicy.frameInterval)) { context in
                    artwork(frame: COSMoleculePolicy.frame(at: context.date))
                }
            } else {
                switch presentation {
                case .glass: artwork(frame: nil)
                case .frame(let index): artwork(frame: index)
                case .animated: artwork(frame: COSMoleculePolicy.reducedMotionFrame)
                }
            }
        }
    }

    private func artwork(frame: Int?) -> some View {
        COSMoleculeArtwork(frame: frame, dark: colorScheme == .dark, highResolution: displayScale > 1,
                           width: form == .full ? CGFloat(COSMoleculeGeometry.fullMoleculeWidth) : CGFloat(COSMoleculeGeometry.compactWidth),
                           height: form == .full ? CGFloat(COSMoleculeGeometry.fullHeight) : CGFloat(COSMoleculeGeometry.compactHeight))
    }
}

// The rail is the only place the molecule is drawn in 0.5.402. Today's Running rows keep their 7 pt TodayPulse (the lead's
// 7 px condition, 09:2x: frame 03 in a 7 pt box is a speckle, not the mark), so there is no row mark here.

/// A static renderable leaf, also suitable for offscreen native fit checks. No local state or schedule.
struct COSMoleculeRailArtwork: View {
    let form: COSMoleculeRailMark.Form
    /// nil = glass rest; 00 = waiting; 03 = working while motion is suppressed.
    let frame: Int?
    let dark: Bool
    let highResolution: Bool

    var body: some View {
        COSMoleculeRailLayout(form: form) {
            COSMoleculeArtwork(frame: frame, dark: dark, highResolution: highResolution,
                               width: form == .full ? CGFloat(COSMoleculeGeometry.fullMoleculeWidth) : CGFloat(COSMoleculeGeometry.compactWidth),
                               height: form == .full ? CGFloat(COSMoleculeGeometry.fullHeight) : CGFloat(COSMoleculeGeometry.compactHeight))
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Static combined SVG sits outside the timeline: only the leading molecule image updates at12fps.
private struct COSMoleculeRailLayout<Mark: View>: View {
    let form: COSMoleculeRailMark.Form
    private let mark: Mark

    init(form: COSMoleculeRailMark.Form, @ViewBuilder mark: () -> Mark) {
        self.form = form
        self.mark = mark()
    }

    var body: some View {
        if form == .full {
            let width = CGFloat(COSMoleculeGeometry.fullWidth)
            let height = CGFloat(COSMoleculeGeometry.fullHeight)
            let markWidth = CGFloat(COSMoleculeGeometry.fullMoleculeWidth)
            Image(nsImage: COSBrand.svg("COSLockup"))
                .renderingMode(.template).resizable()
                .frame(width: width, height: height)
                .mask(alignment: .leading) {
                    // Keep precisely the original wordmark and gap, removing only the old leading molecule.
                    HStack(spacing: 0) {
                        Color.clear.frame(width: markWidth)
                        Rectangle().frame(width: width - markWidth)
                    }
                    .frame(width: width, height: height)
                }
                .overlay(alignment: .leading) { mark }
        } else {
            mark
        }
    }
}

private struct COSMoleculeArtwork: View {
    let frame: Int?
    let dark: Bool
    let highResolution: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        // Overlay does not participate in layout; full/compact retain their exact old slot and parent gap.
        Color.clear.frame(width: width, height: height)
            .overlay {
                if let frame, let image = COSMoleculeImages.frame(frame, dark: dark, highResolution: highResolution) {
                    // Source PNG alpha-union bounds across24 cells:128px =>100x109,64px =>52x57.
                    // Fit uniformly inside every slot, including the native7px Today leaf; never stretch or crop it.
                    // Actual native optical fit remains a release gate at1x/2x in both themes.
                    let pixels: CGFloat = highResolution ? 128 : 64
                    let visibleWidth: CGFloat = highResolution ? 100 : 52
                    let visibleHeight: CGFloat = highResolution ? 109 : 57
                    let scale = min(width / visibleWidth, height / visibleHeight)
                    let side = pixels * scale
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: side, height: side)
                } else if let image = COSMoleculeImages.glass(dark: dark) {
                    // Fit the authored550x602 visible region uniformly, then retain the original644x696 canvas.
                    // Never stretch accepted artwork to the slightly different full/compact SVG slot aspect ratios.
                    let scale = min(width / 550, height / 602)
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: 644 * scale, height: 696 * scale)
                } else {
                    // Missing assets fail to an existing local static mark, never an empty header or a spinner.
                    Image(nsImage: COSBrand.svg("COSMark")).renderingMode(.template).resizable().scaledToFit()
                        .frame(width: width, height: height)
                }
            }
            .clipped() // Artwork cannot paint over the preserved wordmark/gap or enlarge the native rail slot.
    }
}

/// Lazy decoded, sliced NSImages are shared by every mark. Failed loads are memoized too, so a missing packaged
/// resource cannot cause repeated disk reads every frame. The images retain their authored colors (not templates).
@MainActor enum COSMoleculeImages {
    private struct Still { let image: NSImage? }
    private static var stills: [String: Still] = [:]
    private static var strips: [String: [NSImage]] = [:]
    private(set) static var diskReads = 0

    static func glass(dark: Bool) -> NSImage? {
        let name = "mark_glass_\(dark ? "dark" : "light")_2x"
        if let cached = stills[name] { return cached.image }
        let image = load(name)
        stills[name] = Still(image: image)
        return image
    }

    static func frame(_ index: Int, dark: Bool, highResolution: Bool) -> NSImage? {
        let pixels = highResolution ? 128 : 64
        let name = "work_\(dark ? "dark" : "light")_\(pixels)_strip"
        if strips[name] == nil {
            if let image = load(name), let raster = PetSpriteStrip.raster(image),
               raster.width == pixels * COSMoleculePolicy.frameCount, raster.height == pixels {
                strips[name] = PetSpriteStrip.slice(image, frames: COSMoleculePolicy.frameCount,
                                                    scale: highResolution ? 2 : 1)
            } else {
                strips[name] = []
            }
        }
        guard let frames = strips[name], frames.count == COSMoleculePolicy.frameCount else { return nil }
        return frames[min(max(index, 0), frames.count - 1)]
    }

    private static func load(_ name: String) -> NSImage? {
        diskReads += 1
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "MoleculeMarks"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = false
        return image
    }
}
