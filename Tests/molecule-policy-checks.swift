import Foundation

/// Source-only candidate: register/run via the existing compile guard; no UI, timers, networking or application state.
@main struct MoleculePolicyChecks {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static func need(_ value: Bool, _ description: String) throws {
        if !value { throw Failure(description: description) }
    }
    static func activity(trusted: Bool = true, working: Bool = true, waiting: Bool = false) -> COSMoleculeActivity {
        COSMoleculeActivity(hasTrustedCurrentSessionRead: trusted, isWorking: working, isWaiting: waiting)
    }
    // Parity with the web (lead 09:10): four facts, no app-active one. 15 is visible, unlocked, awake and the owner.
    static func playback(mask: Int = 15) -> COSMoleculePlayback {
        COSMoleculePlayback(isVisible: mask & 1 != 0, isLocked: mask & 2 == 0, isDisplayAsleep: mask & 4 == 0,
                            isPlaybackOwner: mask & 8 != 0)
    }
    static func main() throws {
        // Canonical truth precedence: stale retained working/waiting rows never assert live activity.
        for trusted in [false, true] {
            for working in [false, true] {
                for waiting in [false, true] {
                    let input = activity(trusted: trusted, working: working, waiting: waiting)
                    let expected: COSMoleculeState = !trusted ? .rest : working ? .working : waiting ? .waiting : .rest
                    try need(COSMoleculePolicy.state(input) == expected,
                             "selector trusted=\(trusted), working=\(working), waiting=\(waiting)")
                }
            }
        }
        // Every lifecycle combination: a single missing fact must remove the schedule, including the owner. There is no
        // app-active fact (parity with the web, lead 09:10): a visible window plays when COS is not the front app.
        try need(COSMoleculePolicy.presentation(activity: activity(), playback: COSMoleculePlayback(isVisible: true, isLocked: false,
                                               isDisplayAsleep: false, isPlaybackOwner: true), isMounted: true, reduceMotion: false) == .animated,
                 "parity: a visible, unlocked, awake owner plays whatever app is in front")
        for mask in 0..<16 {
            for mounted in [false, true] {
                for reduced in [false, true] {
                    let expected: COSMoleculePresentation = mask == 15 && mounted && !reduced ? .animated : .frame(3)
                    let result = COSMoleculePolicy.presentation(activity: activity(), playback: playback(mask: mask),
                                                               isMounted: mounted, reduceMotion: reduced)
                    try need(result == expected, "lifecycle mask=\(mask), mounted=\(mounted), reduced=\(reduced)")
                    try need(COSMoleculePolicy.presentation(activity: activity(working: false, waiting: true),
                                                           playback: playback(mask: mask), isMounted: mounted,
                                                           reduceMotion: reduced) == .frame(0), "waiting is00 with no animation")
                    try need(COSMoleculePolicy.presentation(activity: activity(working: false), playback: playback(mask: mask),
                                                           isMounted: mounted, reduceMotion: reduced) == .glass,
                             "idle uses glass with no animation")
                    try need(COSMoleculePolicy.presentation(activity: activity(trusted: false, waiting: true),
                                                           playback: playback(mask: mask), isMounted: mounted,
                                                           reduceMotion: reduced) == .glass, "untrusted cannot animate or assert waiting")
                }
            }
        }
        // Exactly24 frame cells across2s; sample inside each cell rather than relying on binary-rounded boundaries.
        try need(COSMoleculePolicy.frameCount == 24, "accepted strip has24 frames")
        try need(COSMoleculePolicy.cycleSeconds == 2, "accepted cycle is2 seconds")
        try need(abs(COSMoleculePolicy.frameInterval - 1.0 / 12) < 1e-12, "local cadence is12fps")
        for index in 0..<24 {
            let time = (Double(index) + 0.5) / 12
            try need(COSMoleculePolicy.frame(elapsed: time) == index, "cell\(index)")
            try need(COSMoleculePolicy.frame(elapsed: time + 200) == index, "phase survives100 cycles")
            try need(COSMoleculePolicy.frame(at: Date(timeIntervalSinceReferenceDate: time)) == index, "date phase cell\(index)")
        }
        try need(COSMoleculePolicy.frame(elapsed: 0) == 0, "cycle begins00")
        try need(COSMoleculePolicy.frame(elapsed: 2) == 0, "cycle wraps to00")
        try need(COSMoleculePolicy.frame(elapsed: 2 - 1e-6) == 23, "last cell stays23 before wrap")
        try need(COSMoleculePolicy.frame(elapsed: -0.01) == 23, "negative phase normalized")
        try need(COSMoleculePolicy.frame(elapsed: .nan) == 0, "nonfinite phase safe")
        try need(COSMoleculePolicy.frame(elapsed: .infinity) == 0, "infinite phase safe")
        // Live transition decisions do not retain a former animation state or manufacture an ownership clock.
        let steps: [(COSMoleculeActivity, COSMoleculePlayback, Bool, Bool, COSMoleculePresentation)] = [
            (activity(), playback(), false, false, .frame(3)),
            (activity(), playback(), true, false, .animated),
            (activity(), playback(), true, true, .frame(3)),
            (activity(), playback(), true, false, .animated),
            (activity(), playback(mask: 14), true, false, .frame(3)),   // hidden
            (activity(), playback(mask: 7), true, false, .frame(3)),    // not the owner
            (activity(), playback(), true, false, .animated),
            (activity(working: false, waiting: true), playback(), true, false, .frame(0)),
            (activity(trusted: false), playback(), true, false, .glass),
            (activity(working: false), playback(), true, false, .glass),
        ]
        for (index, step) in steps.enumerated() {
            try need(COSMoleculePolicy.presentation(activity: step.0, playback: step.1, isMounted: step.2,
                                                   reduceMotion: step.3) == step.4, "live transition\(index)")
        }
        try need(abs(COSMoleculeGeometry.fullWidth - 75.2030947776) < 1e-9, "full combined lockup width unchanged")
        try need(abs(COSMoleculeGeometry.fullMoleculeWidth - 18.2282398453) < 1e-9, "only original molecule subregion masked")
        try need(COSMoleculeGeometry.fullHeight == 20 && COSMoleculeGeometry.compactWidth == 22
                 && COSMoleculeGeometry.compactHeight == 24,
                 "native rail geometry unchanged")
        print("PASS molecule pure selector/frame/lifecycle policy")
    }
}
