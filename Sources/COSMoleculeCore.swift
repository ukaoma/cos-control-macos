import Foundation

/// Session truth only. The parent evaluates TodayHome.isWorking/isWaiting against its trusted current session read.
/// This type deliberately has no Work/job/Ask-busy input, timestamp inference, network read or refresh mechanism.
struct COSMoleculeActivity: Equatable {
    let hasTrustedCurrentSessionRead: Bool
    let isWorking: Bool
    let isWaiting: Bool
}

/// The hosting window supplies every lifecycle fact. Unknown facts must not be optimistically passed as active.
/// One owner per window is selected by the parent; a duplicate/static mark passes isPlaybackOwner: false.
/// The lead's ruling 2026-11-17 09:10 (parity with the web): the mark plays whenever its window is actually visible, also
/// when COS Control is not the front app, so there is no app-active fact. It stops when the window is hidden or fully
/// covered, the screen is locked, the display sleeps, Reduce Motion is on, or nothing is working.
struct COSMoleculePlayback: Equatable {
    let isVisible: Bool
    let isLocked: Bool
    let isDisplayAsleep: Bool
    let isPlaybackOwner: Bool
}

enum COSMoleculeState: Equatable { case rest, waiting, working }
enum COSMoleculePresentation: Equatable { case glass, frame(Int), animated }

enum COSMoleculePolicy {
    static let frameCount = 24
    static let cycleSeconds: TimeInterval = 2
    static let frameInterval: TimeInterval = cycleSeconds / Double(frameCount)
    static let waitingFrame = 0
    static let reducedMotionFrame = 3

    static func state(_ activity: COSMoleculeActivity) -> COSMoleculeState {
        guard activity.hasTrustedCurrentSessionRead else { return .rest }
        if activity.isWorking { return .working }
        if activity.isWaiting { return .waiting }
        return .rest
    }

    static func presentation(activity: COSMoleculeActivity, playback: COSMoleculePlayback,
                             isMounted: Bool, reduceMotion: Bool) -> COSMoleculePresentation {
        switch state(activity) {
        case .rest: return .glass
        case .waiting: return .frame(waitingFrame)
        case .working:
            guard isMounted, playback.isVisible,
                  !playback.isLocked, !playback.isDisplayAsleep,
                  playback.isPlaybackOwner, !reduceMotion else { return .frame(reducedMotionFrame) }
            return .animated
        }
    }

    /// Fixed shared phase needs no stored timer/epoch and does not restart when full/compact or the owner changes.
    /// The caller evaluates this only inside the local, eligible TimelineView.
    static func frame(at date: Date) -> Int {
        frame(elapsed: date.timeIntervalSinceReferenceDate)
    }

    static func frame(elapsed: TimeInterval) -> Int {
        guard elapsed.isFinite else { return waitingFrame }
        let remainder = elapsed.truncatingRemainder(dividingBy: cycleSeconds)
        let phase = remainder < 0 ? remainder + cycleSeconds : remainder
        return min(frameCount - 1, max(0, Int((phase / frameInterval).rounded(.down))))
    }
}

/// Preserve the combined SVG's exact rail geometry; never replace its wordmark with separately typeset text.
enum COSMoleculeGeometry {
    static let lockupWidth = 1944.0
    static let lockupHeight = 517.0
    static let moleculeWidth = 471.2
    static let fullHeight = 20.0
    static let fullWidth = lockupWidth / lockupHeight * fullHeight
    static let fullMoleculeWidth = moleculeWidth / lockupHeight * fullHeight
    static let compactWidth = 22.0
    static let compactHeight = 24.0
}
