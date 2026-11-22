import AppKit
import ApplicationServices
import AVFoundation
import Darwin
import Foundation
import ServiceManagement
import UniformTypeIdentifiers
import UserNotifications
import os

/// 0.5.229. Meeting-audio alert telemetry in the open. 0.5.228 used NSLog, which the unified log
/// redacts to <private> for this app; read it with `log show --predicate 'subsystem == "com.gotcos.control"'`.
private let meetingAudioLog = Logger(subsystem: "com.gotcos.control", category: "meeting-audio")
/// Onboarding P1: Sign in, Pass to, the poll limit, helper errors and voice setup, with the values that tell cases apart.
let onboardingLog = Logger(subsystem: "com.gotcos.control", category: "onboarding")
/// The header's manual update check (2026-10-09): a failure's own words, which the subtitle keeps as its tooltip.
private let appUpdateLog = Logger(subsystem: "com.gotcos.control", category: "app-update")

private actor MediaFetchGate {
    private var available = 2
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { available = min(2, available + 1) }
        else { waiters.removeFirst().resume() }
    }
}

private enum MediaFetchError: LocalizedError {
    case unavailable(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        // "image" was wrong copy the moment a turn could carry a video or a
        // file: clicking a .mov reported "This image is unavailable", which
        // named the wrong thing AND hid the real cause.
        case .unavailable(let state):
            switch state {
            case "expired": return "This attachment has expired."
            case "missing": return "This attachment is no longer available."
            case "unauthorized": return "Attachment access is unauthorized. Refresh the pairing token."
            case "offline": return "The COS server is offline."
            case "invalid": return "COS could not verify this attachment's contents."
            default: return "This attachment is unavailable."
            }
        case .invalidResponse: return "COS returned an invalid attachment response."
        }
    }
}

/// 0.5.227. macOS notifications for meeting audio that stops reaching this Mac.
/// 0.5.228: every permission answer and posting error is logged (0.5.229: to meetingAudioLog, in the
/// open), and the center is created on first use, so a model built outside an app bundle never touches it.
final class MeetingAudioNotifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private lazy var center: UNUserNotificationCenter = {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()

    /// Asked at launch so the prompt appears before the first drop needs it, and again while macOS
    /// has no answer on record: the first 0.5.227 launch on 2026-09-14 got an error back.
    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            let detail = error.map { String(describing: $0) } ?? "none"
            meetingAudioLog.notice("authorization granted=\(granted, privacy: .public) error=\(detail, privacy: .public)")
        }
    }

    /// Whether macOS will show COS Control's alerts: the authorization, and whether alerts are switched on.
    func alertsAllowed() async -> (authorization: UNAuthorizationStatus, alertsOn: Bool) {
        let settings = await center.notificationSettings()
        return (settings.authorizationStatus, settings.alertSetting == .enabled)
    }

    func post(_ watch: MeetingAudioWatch) {
        let content = UNMutableNotificationContent()
        content.title = watch.notificationTitle
        if let subtitle = watch.notificationSubtitle { content.subtitle = subtitle }
        content.body = watch.notificationBody
        content.sound = .default
        let identifier = "meeting-audio-\(watch.sessionId)"
        let state = watch.state
        let silence = watch.silenceSeconds
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
            let detail = error.map { String(describing: $0) } ?? "none"
            meetingAudioLog.notice("post \(identifier, privacy: .public) state=\(state, privacy: .public) silence=\(silence, privacy: .public) error=\(detail, privacy: .public)")
        }
    }

    /// QA 0.5.313: a Mac recording stopped without the person stopping it (limit, sleep, capture failure).
    func postRecordingStopped(_ reason: String) {
        let text = MacRecordingInterruption.notification(reason)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        let identifier = "mac-recording-stopped-\(UUID().uuidString)"
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
            let detail = error.map { String(describing: $0) } ?? "none"
            meetingAudioLog.notice("post \(identifier, privacy: .public) error=\(detail, privacy: .public)")
        }
    }

    /// 0.5.351 (QA W6): a Mac recording stopped receiving audio and could not recover. The recording is still open, so
    /// the person is told while the call may still be going; the text is MacRecordingWatchdog.notification.
    func postRecordingStalled(captureId: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // One identifier per capture (QA2): a later notice for the same recording replaces the earlier one.
        let identifier = "mac-recording-stalled-\(captureId)"
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
            let detail = error.map { String(describing: $0) } ?? "none"
            meetingAudioLog.notice("post \(identifier, privacy: .public) error=\(detail, privacy: .public)")
        }
    }

    /// QA2: the stall ended (audio came back, or the person stopped): remove that recording's stall notification.
    func removeRecordingStalled(captureId: String) {
        center.removeDeliveredNotifications(withIdentifiers: ["mac-recording-stalled-\(captureId)"])
    }

    /// Audio reached this Mac again: take the out-of-date notification out of Notification Center.
    func removeDelivered(sessionIds: [String]) {
        guard !sessionIds.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: sessionIds.map { "meeting-audio-\($0)" })
    }

    /// COS Control is a menu-bar app: show the banner even while its panel is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// 0.5.247: Work tracking notices (received, done, needs input, blocked). Clicking one opens its Work item.
    var onOpenWork: (@MainActor @Sendable (String) -> Void)?
    func postWork(_ notice: WorkProgressNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.userInfo = ["workID": notice.workID]
        content.threadIdentifier = "work"
        let identifier = "work-\(notice.receiptID)-\(notice.key)"
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
            let detail = error.map { String(describing: $0) } ?? "none"
            meetingAudioLog.notice("post \(identifier, privacy: .public) error=\(detail, privacy: .public)")
        }
    }
    /// 0.5.372 (Drop it P2): a COS chat banner or a reminder's local backup. A notice with `fireAt` waits for that time; one
    /// with the same identifier replaces it (the server's reminder banner and the backup share `reminder-<dropId>`).
    var onOpenDropIt: (@MainActor @Sendable () -> Void)?
    func postDropIt(_ notice: DropItP2.Notice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.userInfo = notice.userInfo
        content.threadIdentifier = "cos-chat"
        var trigger: UNNotificationTrigger?
        if let at = notice.fireAt {
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: at)
            trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        }
        let identifier = notice.identifier
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { error in
            let detail = error.map { String(describing: $0) } ?? "none"
            meetingAudioLog.notice("post \(identifier, privacy: .public) error=\(detail, privacy: .public)")
        }
    }
    /// The COS chat notifications in Notification Center now, by identifier.
    func deliveredDropItIdentifiers() async -> Set<String> {
        Set(await center.deliveredNotifications().filter { $0.request.content.userInfo["cosChat"] != nil }.map(\.request.identifier))
    }
    /// The reminder backups waiting to fire, with their times.
    func pendingDropItReminders() async -> [String: Date] {
        var out: [String: Date] = [:]
        for request in await center.pendingNotificationRequests() where request.identifier.hasPrefix("reminder-") {
            if let trigger = request.trigger as? UNCalendarNotificationTrigger, let next = trigger.nextTriggerDate() { out[request.identifier] = next }
        }
        return out
    }
    func removePendingDropIt(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.userInfo["cosChat"] != nil {
            let open = onOpenDropIt
            await MainActor.run { open?() }
            return
        }
        guard let workID = response.notification.request.content.userInfo["workID"] as? String, !workID.isEmpty else { return }
        let open = onOpenWork
        await MainActor.run { open?(workID) }
    }
}

@MainActor
final class ControllerModel: ObservableObject {
    /// Install / Adopt / Update Server always resolve npm `@latest` — the panel
    /// footer shows the *live* managed server version from status. The old
    /// `releaseServerVersion` "QA'd against" constant was removed 2026-08-02:
    /// nothing referenced it, and a hardcoded server version is exactly the
    /// stale-pin class the 0.2.8 footer fix retired — it read "6.20.1" forever
    /// while npm latest moves on without a Control rebuild.
    static let managedServerInstallVersion = "latest"

    @Published var status = ServerStatus() {
        // 0.5.344 QA (W5): the server is back, or a newer one came up: Your style reads it again (a pending Off goes).
        // 0.5.345 (QA4 15): a changed version or runtime generation always reloads the options (the picker's line).
        willSet {
            let changed = status.version != newValue.version || status.activeWorkDirectory != newValue.activeWorkDirectory
            if newValue.running, !status.running || changed { DictationStyleStore.shared.serverCameBack(changed: changed) }
        }
        didSet { recordingCountChanged(); statusDetailsBytes = nil }
    }
    /// 0.5.337 (performance audit W5): the status answer `status` was built from, so an unchanged answer is not
    /// published again. Any other write to `status` clears it.
    private var statusDetailsBytes: Data?
    private var lastRefreshAt: Date?
    /// The Activity window is on screen (any tab), for the refresh cadence. Starts false: nothing is on screen at launch.
    private(set) var activityOnScreen = false
    /// The screen is locked (com.apple.screenIsLocked) or the displays sleep: no one sees the pet or a window.
    @Published private(set) var screenLocked = false
    @Published private(set) var displayAsleep = false
    /// The pet's panel is fully covered or off the active space (its occlusion state).
    @Published private(set) var petOccluded = false
    func setPetOccluded(_ occluded: Bool) { if petOccluded != occluded { petOccluded = occluded } }
    var refreshSeconds: TimeInterval {
        RefreshCadence.seconds(panelVisible: panelVisible, activityOnScreen: activityOnScreen, locked: screenLocked || displayAsleep,
                               recording: macRecording.isRecording || (status.liveTranscriptionSessions ?? status.activeTranscriptionSessions ?? 0) > 0)
    }
    /// The status answer's bytes, keys sorted, to tell an unchanged answer from a new one. nil: always publish.
    nonisolated static func statusBytes(_ details: [String: JSONValue]) -> Data? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(details)
    }
    private var screenObservers: [NSObjectProtocol] = []
    private func observeScreenState() {
        let distributed = DistributedNotificationCenter.default()
        screenObservers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.screenLocked != true { self?.screenLocked = true } }
        })
        screenObservers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.screenLocked != false { self?.screenLocked = false } }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        screenObservers.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.displayAsleep != true { self?.displayAsleep = true } }
        })
        screenObservers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.displayAsleep != false { self?.displayAsleep = false } }
        })
    }
    private var lastRecordingCount = 0
    /// QA 0.5.313: any recording starting (Mac or glasses) while dictation has other apps muted gets their sound back,
    /// or the recording would capture the mute. Dictation's quiet and sounds already treat both kinds alike.
    private func recordingCountChanged() {
        let count = recordingCount
        if count > 0, lastRecordingCount == 0 { dictation.recordingStarted() }
        lastRecordingCount = count
        recordingStatusChanged?(count)
    }
    /// Wired only by the app; headless models never touch the Dock.
    var recordingStatusChanged: ((Int) -> Void)?
    var recordingCount: Int {
        let serverCount = status.running ? max(0, status.liveTranscriptionSessions ?? status.activeTranscriptionSessions ?? 0) : 0
        // The server already counts Mac captures once received. A local recording must
        // show immediately, including before the first chunk, without counting it twice.
        return max(serverCount, macRecordingActive ? 1 : 0)
    }
    var recordingLabel: String { recordingCount == 1 ? "Meeting recording" : "\(recordingCount) meetings recording" }
    var recordingDockBadge: String? { recordingCount > 0 ? (recordingCount == 1 ? "REC" : "REC \(recordingCount)") : nil }
    var activityOpenRecording = false
    /// 0.5.309: the pet's "Dictionary…" asks Activity to open on Meetings with the Dictionary pane, after the section loads.
    var activityOpenDictionary = false
    /// 0.5.312: the pet's "All dictations" and Dictation → History… open the history pane after Meetings loads.
    var activityOpenDictationHistory = false
    var activityOpenDictationSettings = false
    /// 0.5.313: a live transcript to open once the Activity window has switched to Meetings. Opening it before the switch
    /// lost it: the section change clears every detail route (Miles 2026-10-15 22:40, Open live meeting did nothing).
    var activityOpenLiveTranscriptID: String?
    private var recordingShortcutDeadline: Date?

    /// A user gesture only. Open Meetings before asking its visible poll to select a fresh live session.
    func showRecordingTranscript() {
        guard recordingCount > 0, liveTranscriptEnabled else { return }
        if macRecordingActive, recordingCount == 1, let id = macRecording.manifest?.captureId {
            openActivity?(.meetings)
            openLiveTranscript(id)
            return
        }
        activityOpenRecording = true
        openActivity?(.meetings)
    }

    func beginRecordingTranscriptShortcut() {
        guard recordingCount > 0, liveTranscriptEnabled else { return }
        closeLiveTranscript()
        recordingShortcutDeadline = Date().addingTimeInterval(30)
        liveTranscriptImmediate = true
        liveTranscriptKick()
    }

    private func resolveRecordingTranscriptShortcut(now: Date) {
        guard let deadline = recordingShortcutDeadline else { return }
        guard now < deadline, recordingCount > 0, liveTranscriptEnabled else {
            recordingShortcutDeadline = nil
            return
        }
        let live = liveTranscriptRows.filter { $0.phase == .live }
        guard !live.isEmpty else { return }
        recordingShortcutDeadline = nil
        // Multiple recordings stay in the chooser; never guess which conversation the user wants.
        if live.count == 1, recordingCount == 1 { openLiveTranscript(live[0].sessionId) }
    }
    @Published var doctorChecks: [DoctorCheck] = []
    @Published var busy = false
    @Published var operationProgress: String?
    @Published var notice: String?
    @Published var error: String?
    @Published var meetingLibraryGuidance: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// The global shortcut that opens Activity; nil when the user turned it off.
    @Published var activityHotKey: HotKeyCombo? = HotKeyCombo.load()
    @Published var recentMessages: [GlassesTurn] = []
    @Published var recentGlassesExpanded = false
    @Published var recentGlassesStatus: RecentGlassesStatus = .idle
    @Published var recentGlassesDate: String?
    /// Every writer of the check result goes through here, so the banner and the icon (appUpdateFlow) follow each one.
    @Published var appUpdate = AppUpdateInfo() {
        didSet {
            appUpdateFlow.offer(appUpdate, currentVersion: Self.currentVersion, currentBuild: Self.currentBuild)
            restoreRecentUpdateFailure()
        }
    }
    /// 2026-10-09 (Miles, like Vorssant): none, ready, staging, applying or failed. The panel's top banner and the
    /// menu-bar glasses read this, never `appUpdate` directly.
    @Published private(set) var appUpdateFlow = AppUpdateFlow()
    /// Launch, every 6 hours, panel open after 15 minutes, the header's refresh button: one check at a time.
    private var appUpdateSchedule = AppUpdateCheckSchedule()
    private var appUpdateCheckRunning: Task<Void, Never>?

    /// Dismissed notice ids. Keyed by id so a NEW notice appears even though an
    /// older one was dismissed, and re-reading the same one never nags.
    @Published var dismissedNoticeIds: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "dismissedNoticeIds") ?? [])

    var visibleNotice: AppUpdateInfo? {
        guard appUpdate.hasNotice, let id = appUpdate.noticeId,
              !dismissedNoticeIds.contains(id) else { return nil }
        return appUpdate
    }

    func dismissNotice(_ id: String) {
        dismissedNoticeIds.insert(id)
        UserDefaults.standard.set(Array(dismissedNoticeIds), forKey: "dismissedNoticeIds")
    }
    /// True only while a MANUAL check is in flight, so the button can show it is
    /// working. The 6-hourly background check deliberately shows nothing.
    @Published var updateCheckInFlight = false
    /// The panel header's subtitle after a check from its refresh button (HeaderUpdateStatus). A result goes back to
    /// idle on its own; the reset task is cancelled by the next click, so rapid clicks never stack timers.
    @Published private(set) var headerUpdateStatus: HeaderUpdateStatus = .idle
    /// The last header check's failure in its own words, shown as the subtitle's tooltip while it says Couldn't check.
    @Published private(set) var headerUpdateFailureDetail: String?
    private var headerUpdateStatusReset: Task<Void, Never>?
    /// Menu-bar chip → Activity tab. Consumed by the window, then cleared so the
    /// same chip can be pressed again. Nil means "just show the window."
    @Published var activityOpenSection: ActivitySection?
    /// 0.5.247: a Work item to open (a tracking notification was clicked). Consumed by `applyLaunchSection`.
    @Published var activityOpenWorkID: String?
    /// Opens the Activity window at a section. Set by the app, which owns the window presenter.
    var openActivity: ((ActivitySection?) -> Void)?
    var openSetup: (() -> Void)?
    /// 2026-10-09: the What's New window (WhatsNewWindowPresenter, wired in COSControlApp). Nil in a test or render
    /// model, so nothing there can open a window; a check sets its own to count the requests.
    var showWhatsNew: (() -> Void)?
    /// Which What's New: an offer (Update, or the refresh button finding one) or the build just installed (once, after
    /// an update).
    @Published private(set) var whatsNewMode: WhatsNewMode = .offer
    /// The words on screen when Download and install was pressed, shown until the install ends, so a check that lands
    /// mid-install cannot swap them (QA 2026-10-09).
    @Published private(set) var whatsNewFrozen: WhatsNewContent?
    /// The last build that showed (or, on a first run, skipped) the after-update window. UserDefaults in the app,
    /// memory in a test or render model; a check may replace it.
    var whatsNewSeen = WhatsNewSeenStore(defaults: nil)
    /// The updater's success record (the swap writes it; complete-app-update keeps it). A check may point it elsewhere.
    var updateSuccessRecord = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/COS Control/updates/success.json")
    /// 0.5.319: the helper's refusal record (busy, quitTimeout, notStaged). A check may point it elsewhere.
    var updateFailureRecord = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/COS Control/updates/last-failure.json")
    private var restoredUpdateFailureAt: Date?
    /// This launch's after-update decision (WhatsNewAfterUpdate.launch), made by beginPostUpdateWhatsNew.
    private(set) var postUpdateLaunch: WhatsNewAfterUpdate.Launch = .seen
    /// A check this launch reached the feed (not unreachable or malformed), so the after-update window can show.
    private(set) var postUpdateCheckReached = false
    private var firstRunPresented = false
    /// The Welcome window opened for a first run in this launch (the Permissions step follows Get started only then).
    var firstRunPresentedThisLaunch: Bool { firstRunPresented }
    /// The first status read finished (a Dock click before it opens Welcome, not an empty Activity).
    @Published private(set) var statusReadOnce = false
    /// The menu-bar panel is on screen (ControlPanel's appear and disappear, not the Settings window's copy).
    @Published var panelVisible = false
    /// 0.5.247: the one Work handoff journal and its tracker, shared with the Activity window so tracking keeps
    /// running while the window is closed. Nil in previews and checks (no background work).
    private(set) var workHandoffStore: WorkHandoffStore?
    /// 0.5.317: sends queued Work chat assignments for cards not open in a Work chat view.
    private var workChatQueuePump: WorkChatQueuePump?
    private var workLensPlansPump: WorkLensPlansPump?
    /// 0.5.258: an older server answered the card-link lookup with 404; it is not asked again this launch.
    private var meetingKeysRouteAbsent = false
    /// The sessions Work handoffs name, so Sessions shows them as work rather than as COS server jobs (0.5.247).
    var workSessionIDs: Set<String> { Set(workHandoffStore?.receipts.compactMap(\.sessionID) ?? []).union(workHandoffStore.map { Array($0.confirmedSessionCards.keys) } ?? []) }
    /// 0.5.250: sessions of Work New sessions the COS server is still running; nothing else writes to them until they finish.
    var runningWorkSessionIDs: Set<String> {
        Set(workHandoffStore?.receipts.filter(WorkHandoffStore.serverHolds).compactMap(\.sessionID) ?? [])
    }
    private(set) var workTracker: WorkProgressTracker?
    nonisolated static let workNotificationsKey = "cos.workNotifications"
    nonisolated static let workOpensTabsKey = "cos.workOpensTabs"
    @Published var mediaPreviewStates: [String: RecentMediaPreviewState] = [:]
    @Published var selectedMediaPreview: SelectedMediaPreview?
    @Published var previewingMediaID: String?
    @Published var mediaExportingTurnIDs: Set<String> = []

    // MARK: Speaker review (0.4.0)
    @Published var reviewableMeetings: [ReviewableMeeting] = []
    @Published var meetingsLoading = false
    @Published var meetingsRefreshNeeded = false
    @Published var pendingNewMeetingCount = 0
    @Published var speakerListMemory = SpeakerListMemory.load()
    @Published var hideReviewedMeetings = UserDefaults.standard.bool(forKey: ControllerModel.hideReviewedKey)
    private static let hideReviewedKey = "cos.speakerHideReviewed"
    /// Persisted beside hideReviewed, the control it sits next to in the same
    /// toolbar. A sort choice that resets every launch is worse than not
    /// offering one. An absent or unrecognised stored value falls back to
    /// review priority rather than silently reordering the work queue.
    @Published var meetingReviewSort = MeetingReviewSort(
        rawValue: UserDefaults.standard.string(forKey: ControllerModel.meetingSortKey) ?? ""
    ) ?? .reviewPriority
    private static let meetingSortKey = "cos.speakerMeetingSort"
    private static let petEnabledKey = "cos.sessionPetEnabled"
    private static let petSizeKey = "cos.sessionPetSize"
    private static let petSizePixelsKey = "cos.sessionPetSizePixels"
    private static let petCharacterPercentKey = "cos.sessionPetCharacterPercent"
    private static let petAnimationSpeedPercentKey = "cos.sessionPetAnimationSpeedPercent"
    private static let petCalmMotionKey = "cos.sessionPetCalmMotion"
    private static let petNoMotionKey = "cos.sessionPetNoMotion"
    private static let semanticSearchKey = "cos.archiveSemanticSearch"
    private static let petCharacterScaleGenerationKey = "cos.sessionPetCharacterScaleGeneration"
    private static let petCharacterScaleGeneration = 2
    private static let petDefaultSeededKey = "cos.sessionPetDefaultSeeded"
    private static let petDismissedKey = "cos.sessionPetDismissed"
    private static let petDefaultArtGenerationKey = "cos.sessionPetDefaultArtGeneration"
    private static let petDefaultArtGeneration = 30

    private static func loadPetCharacterPercent(defaults: UserDefaults = .standard) -> Int {
        PetCharacterScale.loadPersistedPercent(
            defaults: defaults,
            percentKey: petCharacterPercentKey,
            generationKey: petCharacterScaleGenerationKey,
            generation: petCharacterScaleGeneration
        )
    }

    private static func loadPetAnimationSpeedPercent(defaults: UserDefaults = .standard) -> Int {
        PetAnimationSpeed.loadPersistedPercent(
            defaults: defaults,
            percentKey: petAnimationSpeedPercentKey
        )
    }
    @Published var openReview: SpeakerReview?
    /// Anand fix c (2026-11-12): Update Server's result, shown beside the button it was started from (ServerUpdateResultLine).
    @Published private(set) var serverUpdateResult: ServerUpdateResult?
    /// The button an update is running from, while it runs: its progress shows there.
    @Published private(set) var serverUpdateCaller: String?
    /// The readable meeting beside the speaker rows. nil when the server is
    /// older than 6.21.28 or the fetch failed — the review still renders.
    @Published var openContent: MeetingContent?
    @Published var copyNote: String?
    /// Which Speakers copy button says Copied right now (MeetingCopyWords.summary or .full), for copiedSeconds.
    @Published private(set) var copiedMeetingKind: String?
    private var copiedMeetingReset: Task<Void, Never>?
    /// 0.5.259: why Open meeting found no Meetings row for this review. Cleared whenever a review opens or closes.
    @Published var openMeetingNote: String?
    /// Why the write-up is absent: "route_absent" (server too old) or an error
    /// string. nil when content loaded. Previously a 404 and a real failure both
    /// rendered as silence, with no way to tell the user to update the server.
    @Published var contentUnavailable: String?
    @Published var reviewLoading = false
    @Published var reviewError: String?
    @Published var voiceProfiles: [VoiceProfileOption] = []
    @Published var voiceDirectory: [VoiceDirectoryPerson] = []
    @Published var voiceDirectoryLoading = false
    @Published var voiceDirectoryError: String?
    @Published var voiceDirectoryRouteAvailable: Bool?
    @Published var voiceDirectoryGeneratedAt: String?
    @Published var voiceDirectoryMeetingsScanned = 0
    @Published var voiceDirectoryUnresolvedMeetings = 0
    @Published var voiceDirectoryUnresolvedSegments = 0
    @Published var voiceDirectoryTruncated = false
    /// 0.5.222 — the last directory load FAILED (not "nothing enrolled"), so the empty
    /// state offers Retry instead of the zero-profile guidance.
    @Published var voiceDirectoryLoadFailed = false
    /// Which voice row has its naming field open. One at a time: two open fields
    /// invite naming the wrong row.
    @Published var namingVoice: String?
    /// 0.5.340: the voice a saved Mac meeting's Rename voice asked to name, applied once its review loads.
    var pendingNameVoice: String?

    // ── Add a voice ────────────────────────────────────────────────────────
    // Held unrecognized audio, and the in-flight state of naming one of them.
    @Published var extAudioSessions: [ExtAudioSession] = []
    @Published var extAudioLoading = false
    /// 0.5.222 — the last held-sessions call failed, as opposed to answering "nothing held".
    @Published var extAudioLoadFailed = false
    @Published var extAudioError: String?
    /// The session the user is currently naming, if any. Mirrors `namingVoice`.
    @Published var addingVoiceSession: String?
    /// 0.5.219 — held samples grouped by voice (glasses-server 6.45.4). State is
    /// nil until the first load, "ready" on a server that has the route, and
    /// "route_absent" on an older one — then the panel keeps the per-session rows.
    @Published var heldGroups: [HeldVoiceGroup] = []
    @Published var heldLoose: [HeldSampleRef] = []
    @Published var heldGroupsState: String?
    @Published var heldGroupsPending = 0
    @Published var heldGroupsLoading = false
    @Published var heldGroupsError: String?
    /// The group (or loose sample) whose name field is open.
    @Published var namingHeldGroup: String?
    /// What the server holds and could group, so the panel can say "N samples
    /// cannot be grouped yet" instead of "nothing is held" (QA 2026-09-12).
    @Published var heldGroupsSamples = 0
    @Published var heldGroupsEmbedded = 0
    @Published var heldGroupsUnusable = 0
    @Published var heldGroupsSpeakerModel = true
    /// Bumped after every naming or discard so the panel drops its cursors and
    /// armed confirmations, which would otherwise point at samples that are gone.
    @Published var heldNamingAvailable = false
    @Published var heldNamingPreview: HeldNamingReceipt?
    @Published var heldNamingResult: HeldNamingReceipt?
    @Published var heldNamingBatches: [HeldNamingBatch] = []
    @Published var heldNamingHistoryError: String?
    @Published var heldNamingOwnerAck = false
    @Published var heldNamingListened = false
    @Published var heldNamingShowReview = false
    private var heldNamingMembers: [HeldSampleRef] = []
    @Published var heldGroupsGeneration = 0
    /// 0.5.222 — a refresh asked for while the directory is loading is queued, not
    /// dropped. Switching to Voices while a naming saved used to swallow the naming's
    /// refresh and leave SAMPLES on the old count.
    private var voiceDirectoryRefreshQueued = false
    /// 0.5.222 — same for the held sessions: a reload asked for mid-load runs after it.
    private var extAudioReloadRequested = false
    /// A discard goes to the server in slices this size: the server caps one
    /// request, and "discard all loose" on a busy week is hundreds of samples.
    static let heldDiscardBatchSize = 200
    @Published var addVoiceBusy = false

    // MARK: Archive (0.5.72)
    @Published var archiveDays: [ArchiveDay] = []
    @Published var archiveHits: [ArchiveHit] = []
    /// The term archiveHits actually answer. The two surfaces share one box, so
    /// Recent shows the archive's count as you type; without this it would show
    /// the PREVIOUS term's count beside the new term and read as a live answer.
    @Published var archiveHitsQuery = ""
    @Published var archiveLoading = false
    @Published var archiveSearching = false
    @Published var archiveQuery = ""
    @Published var archiveNotice: String?
    /// True when the server predates the archive routes. Rendered as guidance, not
    /// as an error: COS Control updates independently of the npm server.
    @Published var archiveRouteAbsent = false
    @Published var archiveSearchMeta: String?

    // MARK: Archive drill-through (0.5.128)
    // The day list could count months of history it could never open. These hold
    // the two rungs below it: a day's chats, and one chat's paired Q&A.
    @Published var archiveChats: [ArchiveChat] = []
    @Published var archiveChatsLoading = false
    @Published var archiveChatsNotice: String?
    /// Set once a day's chats have actually been requested, so the day pane can
    /// tell "still loading" from "this day really is empty".
    @Published var archiveDayRouteActive = false
    @Published var archiveMessages: [ArchiveMessage] = []
    @Published var archiveMessagesLoading = false
    @Published var archiveMessagesNotice: String?
    @Published var archiveChatRouteActive = false
    @Published var addVoiceResult: String?
    @Published var pendingCorrection: PendingCorrection?
    @Published var pendingSpeakerGroupName: PendingSpeakerGroupName?
    @Published var pendingIntervalWordName: PendingIntervalWordName?
    /// 0.5.357 (server 6.96.3): a merged Speakers row previewed for naming, one label at a time, nothing written yet.
    @Published var pendingVoiceGroupName: PendingVoiceGroupName?
    /// "Naming Voice 7, 3 of 13" while a merged row is previewed or saved.
    @Published var voiceGroupNamingProgress: String?
    /// How the last group naming ended, in plain words. Stays until dismissed or a new meeting opens.
    @Published var voiceGroupNamingOutcome: VoiceGroupNamingOutcome?
    /// Which merged rows are open, and the Short voices fold. Kept here so they survive the reread after a name and reset on a new meeting.
    @Published var voiceDisplayExpandedRows: Set<String> = []
    @Published var voiceDisplayShortExpanded = false
    /// Suggest names: what the server said for the open review.
    @Published var voiceSuggestions = VoiceSuggestionState()
    /// The one-click batch of high-confidence names: its ticks, its last answer, and what can still be undone.
    @Published var voiceBatch = VoiceBatchState()
    private var voiceSuggestionTask: Task<Void, Never>?
    private var voiceBatchFollowTask: Task<Void, Never>?
    var voiceSuggestionPollInterval: Duration = .milliseconds(1500)
    @Published var intervalWordRecoveryArmed = false
    @Published var intervalOriginalViewArmed = false
    /// 0.5.351 QA: the person pressed "Add anyway" on a flagged Mac voice and has not yet confirmed it. Only then can the forced assignment be sent.
    @Published var forceAssignArmed = false
    /// Scope the reviewer has chosen for the next rename. Defaults to this
    /// meeting — the whole point of 0.5.0.
    @Published var correctionScope: CorrectionScope = .thisMeeting
    /// Which voice's audio is playing, so one row at a time shows a stop control.
    @Published var playingVoice: String?
    /// Why playback could not happen — shown on the row rather than as a dialog,
    /// because "no longer held" is ordinary information after the retention
    /// window, not an error the user did anything to cause.
    /// Keyed so a failure prints under the row that caused it, not all of them.
    @Published var playbackNote: (key: String, voice: String, text: String)?
    /// Raw chunk indices this meeting still has audio for. Empty until asked, and
    /// empty forever for meetings recorded before retention existed.
    @Published var retainedAudioChunks: Set<Int> = []
    /// How long audio is kept, straight from the server rather than assumed.
    @Published var audioRetentionDays: Int?
    @Published var mergeInFlight = false
    /// The session the open review asked for. Held separately from `openReview`
    /// because a retry has to work when the review failed to load and there is
    /// no review object to read the id back out of.
    ///
    /// @Published because the view's route condition reads it. As a plain
    /// private var SwiftUI could not observe it, so the route could read a stale
    /// value and never re-render — a real defect independent of the sheet issue.
    @Published private var lastReviewSession: String?
    private var selectedReviewRecordID: String?
    private var reviewSelectionGeneration = 0

    /// Whether the panel should show the review instead of the main content.
    /// Includes the error case so a failed load is visible in place rather than
    /// silently doing nothing when a meeting row is clicked.
    var reviewRouteActive: Bool {
        openReview != nil || reviewLoading || (reviewError != nil && lastReviewSession != nil)
    }

    /// 0.5.343: the meeting the review pane was last asked to show (read only), so its build-up treats the next meeting
    /// as a new open.
    var reviewRequest: String? { lastReviewSession }

    /// This build's identity, handed to the helper so the answer can never depend on
    /// WHICH helper copy ran (bundled vs stable, HelperClient.helperURL():55-64).
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
    static var currentBuild: Int { parseBuild(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) }
    /// 0.5.342: a local build stamped "394.2" read as build 0, so Update offered the older public 0.5.339 as an
    /// upgrade. Keep the leading whole number ("394.2" is 394); only a string with no leading digits is 0.
    static func parseBuild(_ raw: String?) -> Int {
        Int((raw ?? "").trimmingCharacters(in: .whitespaces).prefix(while: \.isNumber)) ?? 0
    }

    let meetingAsk = MeetingAskStore()
    lazy var meetingPrep: MeetingPrepStore = {
        let store = MeetingPrepStore()
        store.run = { [weak self] arguments, input in
            guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
            return try await self.runHelper(arguments, timeout: 220, stdinData: input)
        }
        store.plainAsk = { [weak self] words, files in
            guard let self else { return false }
            return await self.dropIt.ask(words, files: files)
        }
        store.plainUpload = { [weak self] arguments, input in
            guard let self else { throw CancellationError() }
            return try await self.runHelper(arguments, timeout: 220, stdinData: input)
        }
        store.revealComposer = { [weak self] in
            self?.openDropItChat()
            self?.openActivity?(.messages)
        }
        return store
    }()
    /// 0.5.366 (server 6.99.0): renaming a live recording (TitleSteerStore, Sources/MeetingAskCore.swift).
    let titleSteer = TitleSteerStore()
    /// PH plan P1: macOS Calendar through EventKit, written as the server's calendar snapshot (Sources/CalendarSource.swift).
    let calendarSource = CalendarSourceStore()
    /// 0.5.371 (server Drop it P1): the pinned COS chat in Messages, its composer, History and the Settings switch
    /// (DropItStore, Sources/DropIt.swift). Every new piece shows only while `status.dropIt.available`.
    lazy var dropIt: DropItStore = {
        let store = DropItStore()
        store.run = { [weak self] arguments, input in
            guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
            // A drop runs the router before it answers; the helper's own request waits 30 s at most.
            return try await self.runHelper(arguments, timeout: 40, stdinData: input)
        }
        return store
    }()
    /// Reply in the message reader (D4): its own files and Asks, through the same helper and the same Today Work run as the COS
    /// chat's Ask, so the chat's composer is never touched by a reply. Wired by the reader (wireMessageReply).
    lazy var sessionFiles: DropItStore = {
        let store = makeFileStore(folder: "cos-session-attachments")
        store.sessionByteLimit = { [weak self] in self?.status.sessionFileByteLimit ?? 0 }
        store.attachmentLimit = { [weak self] in self?.status.sessionAttachmentLimit ?? 0 }
        store.isSecret = { WorkCardFiles.looksSecret(name: $0) }
        return store
    }()
    lazy var messageReply = makeFileStore(folder: "cos-message-reply-attachments")
    private func makeFileStore(folder: String) -> DropItStore {
        let store = DropItStore()
        store.stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        store.run = { [weak self] arguments, input in
            guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
            return try await self.runHelper(arguments, timeout: arguments.first == "session-file-upload" ? 190 : 40, stdinData: input)
        }
        return store
    }
    /// 0.5.372 (server Drop it P2): COS reaching out. Banners from the server's outbox, the reminders' local backup and the
    /// P2 settings (DropItP2Store, Sources/DropItP2.swift). Runs only while `status.dropIt.available`.
    /// Wired in a method, not in the lazy initializer: its closures mix isolations, which Swift 6 refuses in an initializer.
    lazy var dropItP2: DropItP2Store = makeDropItP2()
    private func makeDropItP2() -> DropItP2Store {
        let store = DropItP2Store()
        store.run = { [weak self] arguments, input in
            guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
            return try await self.runHelper(arguments, timeout: 20, stdinData: input)
        }
        store.available = { [weak self] in self?.status.dropIt.available ?? false }
        let notifier = meetingAudioNotifier
        store.post = { notice in notifier.postDropIt(notice) }
        store.delivered = { await notifier.deliveredDropItIdentifiers() }
        store.scheduled = { await notifier.pendingDropItReminders() }
        store.removePending = { ids in notifier.removePendingDropIt(ids) }
        return store
    }
    let macRecording = MacRecordingStore()
    let dictation = MacDictationStore.shared
    /// 0.5.309: the one COS dictionary (vocabulary and corrections) and what Fix a word taught it.
    let dictionary = TranscriptionDictionaryStore.shared
    @Published private(set) var macRecordingActive = false
    /// Transcription switcher (server 6.72.0): the Settings card's store. The server owns the choices.
    let transcriptionSettings = TranscriptionSettingsStore()
    @Published var meetingAskOpenRecordID: String?
    @Published var meetingAskOpenMemory: ContextRecord?
    let sessionUsage = SessionUsageStore()
    private let helper: HelperClient

    /// The Memories web host runs the same helper commands the native panes do,
    /// through this one door, so the page cannot reach the client directly.
    /// The Mac recording transport outside the Meetings panel (0.5.313: the pet's meeting card records too).
    var macRecordingBridge: MacRecordingStore.Bridge {
        { [weak self] operation, payload in
            guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
            let data = try JSONEncoder().encode(JSONValue.object(["operation": .string(operation), "payload": .object(payload)]))
            // 0.5.351: answers, so a refusal reaches MacRecordingStore.invoke with its status and reason (quick save's
            // transient test, 0.5.334's nothing_to_save and discard answers); a helper that exits non-zero still throws.
            return try await self.runHelper(["mac-recording"], timeout: 90, stdinData: data, answers: true)
        }
    }
    func runHelper(_ arguments: [String], timeout: TimeInterval, stdinData: Data? = nil, answers: Bool = false) async throws -> HelperResponse {
        try await helper.run(arguments, timeout: timeout, stdinData: stdinData, answers: answers)
    }
    /// 0.5.329: one helper verb as a Sendable call that never touches the main actor (the HelperClient actor runs it), for
    /// work started from detached tasks: dictation's early polish at the key press.
    func detachedHelper(_ verb: String, timeout: TimeInterval) -> @Sendable (Data) async throws -> HelperResponse {
        let helper = self.helper
        return { input in try await helper.run([verb], timeout: timeout, stdinData: input, answers: true) }
    }
    private let mediaFetchGate = MediaFetchGate()
    /// 0.5.380 (preview engine phase 1): the open session's file and image cards (Sources/SessionPreviews.swift), fetched
    /// through the helper into a private copy that Quick Look shows.
    /// Built in init, right after `helper` (a `lazy var` whose initializer reads self.helper does not compile under Swift 6:
    /// "default argument cannot be both main actor-isolated and actor-isolated", 0.5.380 first compile).
    let sessionPreviews: SessionPreviewStore
    private var refreshTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?
    private var speakerReviewTask: Task<Void, Never>?
    private var contextDetailTask: Task<Void, Never>?
    private var libraryDetailTask: Task<Void, Never>?
    private var claudeSessionDetailTask: Task<Void, Never>?
    /// 0.5.233: the live feed's helper process, one per open pane, cancelled on close.
    private var sessionStreamTask: Task<Void, Never>?
    private var librarySearchTask: Task<Void, Never>?
    private var memorySearchTask: Task<Void, Never>?
    private var threadSearchTask: Task<Void, Never>?
    private var sessionSearchTask: Task<Void, Never>?
    private let petSessionReads = TodayReadQueue()
    private var meetingAudioLedger = MeetingAudioAlertLedger()
    private var meetingAudioGeneration = 0
    private var meetingAudioAskedAgainAt: Date?
    /// 0.5.228. macOS is not showing COS Control's alerts: denied, or alerts switched off.
    @Published var meetingAlertsOff = false
    private let meetingAudioNotifier = MeetingAudioNotifier()
    /// The permission guide (Sources/PermissionGuideModel.swift): every row, the panel card, the Welcome step and the
    /// just-in-time hook `permissionGuide.need(_:for:)`. Live probes only inside an app bundle; a model built by a check
    /// reads nothing from macOS. Settable so a render can hand it fixture facts.
    lazy var permissionGuide: PermissionGuide = makePermissionGuide()
    /// The drag flow under System Settings (Sources/PermissionDragFlow.swift).
    let permissionDragFlow = PermissionDragFlow()
    /// Connect your AI (Sources/ProviderConnectModel.swift): per-provider install and sign-in from the helper's
    /// `provider-status`, the Welcome step, the panel card and Pass to an AI app. Inert in a model built by a check:
    /// it runs no helper, opens no Terminal and no link.
    lazy var providerGuide: ProviderGuide = makeProviderGuide()
    /// The setup guide's own state (skips, Hide, the in-app voice setup). Rows come from SetupGuideRules.
    lazy var setupGuide: SetupGuideState = makeSetupGuide()
    /// The setup guide's Glasses section (Tailscale rows and the pairing QR). Inert in a model built by a check.
    lazy var glassesPairing: GlassesPairingState = makeGlassesPairing()
    /// 0.5.367 (server 6.99.3): Open COS on your phone, the QR and code that sign the phone's browser in to Control Web. Inert
    /// in a model built by a check. It holds a link or a code only while its row is on screen (PhoneSignInState.run).
    lazy var phoneSignIn: PhoneSignInState = makePhoneSignIn()
    /// Phone approvals (server 6.99.31, COS_WEB_KEY_AUTHORITY): the anchor, the enrollment card, Control's revocation record.
    /// Inert in a model built by a check, and hidden in Settings unless the server says the flag is on (WebKeyState.refresh).
    lazy var webKey: WebKeyState = makeWebKey()
    /// Opens the setup guide window (the Welcome window, which shows the full guide once COS is set up).
    var showSetupGuide: (() -> Void)?
    /// Opens the menu-bar panel on its settings (the pet's and the Dock's Settings…).
    var showSettings: (() -> Void)?
    /// 0.5.337 (loop audit W9): Settings opened on Decision models, where the Jev and SubQ key fields are.
    var showDecisionKeySettings: (() -> Void)?
    /// 0.5.317: opens Settings on COS's Transcription card (a dictation card's action), never macOS Privacy.
    var showTranscriptionSettings: (() -> Void)?
    /// 0.5.387: opens Settings on an anchor (SettingsOpener's route). The Dictation menu's Settings… uses it.
    var showSettingsAt: ((String) -> Void)?
    /// The panel scrolls here when it appears ("settings"); the panel clears it.
    @Published var panelScrollTarget: String?
    /// 2026-10-28: where the Settings hub opens (an opener's anchor, routed by SettingsHubRoute), apart from the menu-bar
    /// panel's target so an open panel never takes it. The hub clears it.
    @Published var settingsHubTarget: String?
    /// 2026-10-28: Activity shows Settings (the hub) when it next applies its launch state; consumed there.
    @Published var activityOpenSettings = false
    /// The Settings hub's own Escape (QA 2026-10-28 S9), set while it shows: true when it cleared a search or closed an
    /// inline confirm, so Activity's window-level Escape leaves Settings only after those.
    var settingsHubEscape: (@MainActor () -> Bool)?
    /// F4: the one-line session pet introduction, once, for anyone who never touched the pet settings.
    @Published var petIntroVisible = false
    /// F3: COS Control shows in the Dock unless "Show in menu bar only" is on (DockPresence in ProviderConnectModel).
    @Published var showInDock = DockPresence.mode(stored: UserDefaults.standard.string(forKey: DockPresence.modeKey)) == .dock
    private var backgroundJobsNeedSignature = ""
    private var workNotificationPermissionChecked = false
    private var mediaPreviewTask: Task<Void, Never>?
    private var thumbnailTasks: [String: Task<Void, Never>] = [:]
    private var thumbnailLoadIDs: [String: UUID] = [:]
    private let openPetsThumbGate = MediaFetchGate()
    private var openPetsThumbTasks: [String: Task<Void, Never>] = [:]

    let backgroundWorkEnabled: Bool
    let activityLoadsEnabled: Bool
    /// 0.5.259: when Control last changed each card's stage (Work's Recent activity order).
    let workActivity: WorkActivityJournal
    init(startBackgroundWork: Bool = true, allowActivityLoads: Bool = false, helper: HelperClient = HelperClient()) {
        self.helper = helper
        sessionPreviews = SessionPreviewStore { arguments, stdin in try await helper.run(arguments, timeout: 45, stdinData: stdin).details }
        backgroundWorkEnabled = startBackgroundWork
        activityLoadsEnabled = startBackgroundWork || allowActivityLoads
        workActivity = WorkActivityJournal(url: WorkActivityJournal.defaultURL(background: startBackgroundWork))
        macRecording.stoppedOnItsOwn = { [weak self] reason in self?.meetingAudioNotifier.postRecordingStopped(reason) }
        macRecording.stallNotice = { [weak self] captureId, title, body in self?.meetingAudioNotifier.postRecordingStalled(captureId: captureId, title: title, body: body) }
        macRecording.stallCleared = { [weak self] captureId in self?.meetingAudioNotifier.removeRecordingStalled(captureId: captureId) }
        // 0.5.336 (server 6.86.0): live cues on a Mac recording, and its grey line (ControllerModel, Live meeting view).
        macRecording.liveCuesWanted = { [weak self] in self?.liveMeetingCapability.sendsMacLiveCues == true }
        macRecording.previewWanted = { [weak self] id in self?.liveMeetingPreviewWanted(id) == true }
        macRecording.previewDelivered = { [weak self] id, line in self?.liveProvisional.set(id, line) }
        // 0.5.366: a renamed Mac recording saves under the name the person gave it.
        macRecording.steerTitle = { [weak self] id in self?.liveTranscriptFeeds[id]?.titleSteer }
        // 0.5.334: a discard re-reads the stranded list, so a Save that could never work leaves with it.
        macRecording.discarded = { [weak self] _ in guard let self else { return }; Task { await self.loadOrphans(quiet: true) } }
        macRecording.activeChanged = { [weak self] active in
            guard let self else { return }
            self.macRecordingActive = active
            // 0.5.313: a recording that stopped any way at all needs no "Meeting ended? Stop and save".
            if !active { MeetingDetectorStore.shared.recordingStopped() }
            self.recordingCountChanged()
        }
        guard startBackgroundWork else { return }
        // 0.5.322: the detached swap reads the Mac recording's phase before it may force a quit.
        recordMacCaptureState(to: MacCaptureStateFile.url())
        sessionUsage.start()
        whatsNewSeen = WhatsNewSeenStore(defaults: .standard)
        beginPostUpdateWhatsNew()
        try? Self.pruneMediaHandoffs()
        // 0.5.380: preview copies a quit or a crash left behind (each is deleted when Quick Look closes).
        SessionPreviewStore.sweep()
        observeScreenState()
        refreshTask = Task { [weak self] in
            await self?.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(RefreshCadence.tick))
                guard let model = self else { return }
                guard RefreshCadence.due(last: model.lastRefreshAt, now: Date(), every: model.refreshSeconds) else { continue }
                await model.refresh(quiet: true)
            }
        }
        // Update check: once at launch, then every 6h (and on panel open after 15 minutes, panelOpenedForUpdates).
        // Deliberately NOT on the 12s status loop -- this is a network call to a static file, not live state. The loop
        // naps at most 15 minutes and asks the schedule, so a check from the panel pushes the next periodic one back
        // and a Mac that slept through the 6-hour mark checks soon after it wakes.
        updateCheckTask = Task { [weak self] in
            await self?.completeAppUpdateIfNeeded()
            await self?.checkStagedAppUpdate()
            await self?.runScheduledAppUpdateCheck(.launch)
            while !Task.isCancelled {
                guard let nap = self?.appUpdateSchedule.nextNap(now: Date()) else { return }
                try? await Task.sleep(for: .seconds(nap))
                await self?.runScheduledAppUpdateCheck(.periodic)
            }
        }
        loadPetDismissals()
        loadPetCompletions()
        loadScheduledJobRuns()
        loadPetSprite()
        hydrateClaudeSessionsFromCache()
        evaluatePetIntro()
        // Ask for notification permission when a live meeting needs alerts,
        // not before a fresh install has even shown its welcome window.
        startWorkTracking()
        startPermissionWatch()
        // 0.5.278: after sleep the live transcript reads again at once rather than at its next tick.
        liveTranscriptWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.liveTranscriptWoke() }
        }
    }

    private func makeProviderGuide() -> ProviderGuide {
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        let inApp = bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil && backgroundWorkEnabled
        let helper = self.helper
        let guide = ProviderGuide(home: FileManager.default.homeDirectoryForCurrentUser.path) { arguments in
            guard inApp else { throw ProviderGuideError.unreadable }
            let response = try await helper.run(arguments, timeout: ProviderGuide.statusTimeout)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            return try JSONEncoder().encode(response.details)
        }
        guard inApp else { return guide }
        guide.log = { line in onboardingLog.info("\(line, privacy: .public)") }
        // osascript's exit status decides: a denied Automation permission returns non-zero, and then Sign in falls
        // back to the clipboard and Terminal itself. Waited for off the main thread.
        guide.runInTerminal = { script in
            await Task.detached {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return false }
                process.waitUntilExit()
                return process.terminationStatus == 0
            }.value
        }
        guide.openTerminalApp = {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return false }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        guide.openURL = { url in NSWorkspace.shared.open(url) }
        guide.copy = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        guide.appInstalled = { scheme in
            guard let url = URL(string: "\(scheme)://") else { return false }
            return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        }
        guide.makeFolder = { path in
            do {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                return (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == true
            } catch { return false }
        }
        return guide
    }

    private func makeSetupGuide() -> SetupGuideState {
        let guide = SetupGuideState()
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil, backgroundWorkEnabled else { return guide }
        let helper = self.helper
        guide.readVoice = {
            let response = try await helper.run(["voice-status"], timeout: 30)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            return try JSONEncoder().encode(response.details)
        }
        guide.readTranscription = {
            let response = try await helper.run(["stt-settings"], timeout: 20)
            guard response.ok, let settings = response.details["settings"] else { return nil }
            return try JSONEncoder().encode(settings)
        }
        guide.runVoiceSetup = { tier, progress in
            // Hours at worst on a slow network (the server allows 1 h per model); Cancel ends it at any time.
            let response = try await helper.run(["voice-setup", tier], timeout: 4 * 60 * 60, progress: progress)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            return response.message
        }
        guide.applyTier = { [weak self] tier in self?.setTranscriptionTier(tier) }
        guide.applyRecommendation = {
            let response = try await helper.run(["voice-apply-recommendation"], timeout: 180)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
        }
        guide.log = { line in onboardingLog.info("\(line, privacy: .public)") }
        // 0.5.317: dictation's proof and the engine step.
        guide.runDictationCheck = {
            // A full decode of 30 s through the dictation route: 35 s for the transcribe call, plus the capability read.
            let response = try await helper.run(["dictation-check"], timeout: 60)
            return response.message
        }
        guide.runEngineTest = {
            // The server limits the test to 150 s for both engines; the helper waits 160 s.
            let response = try await helper.run(["dictation-benchmark"], timeout: 180)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            return response.message
        }
        guide.setDictationEngine = { [weak self] id in
            guard let self else { return false }
            let run = TranscriptionSettingsCard.run(self)
            if !self.transcriptionSettings.visible { await self.transcriptionSettings.load(run) }
            await self.transcriptionSettings.set("dictation", .string(id), run: run)
            return self.transcriptionSettings.settings?.dictation?.selected == id
        }
        guide.installParakeet = { [weak self] in self?.installParakeet() }
        guide.afterRefresh = { [weak self, weak guide] in
            guard let self, let guide else { return }
            guide.backgroundCheckIfNeeded(self.setupFacts(provider: self.providerGuide, guide: guide), recording: self.recordingCount > 0 || self.macRecordingActive)
        }
        return guide
    }

    private func makeGlassesPairing() -> GlassesPairingState {
        let pairing = GlassesPairingState()
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil, backgroundWorkEnabled else { return pairing }
        let helper = self.helper
        pairing.runHelper = { arguments in
            // The helper bounds each call itself (Tailscale 6 s, the server 5 s); 20 s covers a slow start.
            let response = try await helper.run(arguments, timeout: 20)
            return PairingHelperAnswer(ok: response.ok, message: response.message, details: try JSONEncoder().encode(response.details))
        }
        pairing.log = { line in onboardingLog.info("pairing \(line, privacy: .public)") }
        return pairing
    }

    private func makePhoneSignIn() -> PhoneSignInState {
        let state = PhoneSignInState()
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil, backgroundWorkEnabled else { return state }
        let helper = self.helper
        state.runHelper = { arguments in
            // The helper checks the managed server first (its health read waits up to 12 s), then asks the server (8 s).
            let response = try await helper.run(arguments, timeout: 40)
            return PairingHelperAnswer(ok: response.ok, message: response.message, details: try JSONEncoder().encode(response.details))
        }
        // Stage names only: never the link, its ticket or the code.
        state.log = { line in onboardingLog.info("phone sign-in \(line, privacy: .public)") }
        return state
    }

    private func makeWebKey() -> WebKeyState {
        let state = WebKeyState()
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil, backgroundWorkEnabled else { return state }
        let helper = self.helper
        state.runHelper = { arguments, body in
            // The listener audit runs lsof three times (about 2 s each); every server call is 10 s at most.
            let response = try await helper.run(arguments, timeout: arguments.last == "listeners" ? 120 : 30, stdinData: body)
            return WebKeyHelperAnswer(ok: response.ok, message: response.message, details: try JSONEncoder().encode(response.details))
        }
        // Stage names only: never a signature, a key or a code.
        state.log = { line in onboardingLog.info("\(line, privacy: .public)") }
        return state
    }

    /// F4: shown once, while the pet is on, to anyone who never changed a pet setting.
    func evaluatePetIntro(defaults: UserDefaults = .standard) {
        let touched = PetIntro.touchedCount(defaults)
        petIntroVisible = PetIntro.shouldShow(seen: defaults.bool(forKey: PetIntro.seenKey), touchedKeys: touched, petEnabled: petEnabled)
    }

    enum PetIntroAnswer { case keep, calm, hide }

    func answerPetIntro(_ answer: PetIntroAnswer) {
        UserDefaults.standard.set(true, forKey: PetIntro.seenKey)
        petIntroVisible = false
        switch answer {
        case .keep: break
        case .calm: setPetCalmMotion(true)
        case .hide: setPetEnabled(false)
        }
    }

    /// F3: Dock or menu bar only, applied now and remembered.
    func setShowInDock(_ show: Bool) {
        showInDock = show
        UserDefaults.standard.set(show ? DockPresence.Mode.dock.rawValue : DockPresence.Mode.menuBarOnly.rawValue,
                                  forKey: DockPresence.modeKey)
        DockPresence.apply(show ? .dock : .menuBarOnly)
    }

    private func makePermissionGuide() -> PermissionGuide {
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        let inApp = bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil && backgroundWorkEnabled
        // The drag source is the RUNNING bundle, so the copy that asked is the copy macOS adds.
        let guide = PermissionGuide(
            probes: inApp ? .live() : .inert, appName: "COS Control", appPath: bundleURL.path,
            bundleID: Bundle.main.bundleIdentifier ?? "com.gotcos.control", currentBuild: Self.currentBuild)
        // 0.5.318: dictation needs Accessibility too (Queen's Mac, 2026-10-17). With the pet off the row read "Not needed
        // yet" while every dictation fell back to Copy.
        guide.accessibilityWanted = { [weak self] in guard let self else { return false }; return self.petEnabled || self.dictation.enabled }
        guide.turnOnLoginItem = { [weak self] in self?.setLaunchAtLogin(true) }
        guide.openLoginItems = { SMAppService.openSystemSettingsLoginItems() }
        guide.openURL = { url in NSWorkspace.shared.open(url) }
        guide.launchApp = { path in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration, completionHandler: nil)
        }
        guide.startDragFlow = { [weak self] request in self?.permissionDragFlow.start(request) }
        // The 0.5.267 repair (tccutil reset for this bundle id, then the pane, which opens the drag flow).
        guide.resetOwnAccessibility = { [weak self] in self?.resetAccessibilityAndAddAgain() }
        permissionDragFlow.guide = guide
        return guide
    }

    /// Background jobs cannot ask macOS for anything: launchd stops them with exit 78 instead. Read their records at
    /// launch and every ten minutes, and open the guide on that row (in the panel, never a window) when a new set stops.
    private func startPermissionWatch() {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.permissionGuide.refresh()
                let stopped = self.permissionGuide.rows
                    .filter { $0.kind == .backgroundJobs && $0.status == .needsYou }
                    .map { $0.id + "|" + ($0.detail ?? "") }.joined(separator: ";")
                if stopped != self.backgroundJobsNeedSignature {
                    self.backgroundJobsNeedSignature = stopped
                    if !stopped.isEmpty {
                        self.permissionGuide.need(.backgroundJobs, for: "Your scheduled COS jobs", interactive: false)
                    }
                }
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    private func startWorkTracking() {
        let store = WorkHandoffStore()
        let tracker = WorkProgressTracker(store: store, board: .init(
            tasks: { [weak self] in self?.workTasks ?? [] },
            writable: { [weak self] in self?.workBoardWritable ?? false },
            reload: { [weak self] in await self?.loadWorkTasks(force: true) },
            move: { [weak self] task, stage in
                guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
                try await self.setWorkStage(task, stage: stage)
            },
            readFresh: { [weak self] in await self?.reloadWorkTasksFresh() ?? false }),
            notify: { [weak self] notice in self?.postWorkNotice(notice) })
        store.opensInApp = workOpensTabs
        // 0.5.254: card files load, and copies a relaunch interrupted start again (with background work only). A card's
        // identity is stamped on its task before its first file is saved (fix pass 1, QA W1).
        store.cardFiles.stampIdentity = { [weak self] workID in await self?.stampWorkIdentity(workID) ?? false }
        store.cardFiles.taskSnapshot = { [weak self] workID in
            guard let task = self?.workTasks.first(where: { $0.workSourceID == workID }) else { return nil }
            return (text: task.text, doneWhen: task.doneWhen)
        }
        store.cardFiles.applySuggestion = { [weak self] workID, suggestion in
            guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
            guard let task = self.workTasks.first(where: { $0.workSourceID == workID }) else {
                throw HelperClientError.invalidResponse("This card is not on the board. Refresh before applying.")
            }
            guard task.agentState != "running" else {
                throw HelperClientError.invalidResponse("This task is running. Apply after it finishes.")
            }
            var nextText = task.text
            var nextFinish = task.doneWhen
            for step in WorkFileSuggestion.writes(canonicalID: task.id, currentText: task.text, suggestion: suggestion) {
                switch step {
                case .doneWhen(let line, _): nextFinish = line
                case .text(let text, _): nextText = text
                }
            }
            try await self.saveWorkTaskEdits(task, text: nextText, doneWhen: nextFinish)
            guard let landed = self.workTasks.first(where: { $0.workSourceID == workID }) else {
                throw HelperClientError.invalidResponse("This card left the board. Refresh before applying.")
            }
            if let done = suggestion.doneWhen, !done.isEmpty, landed.doneWhen != done {
                throw HelperClientError.invalidResponse("The finish line did not land. The suggestion is still here.")
            }
            if let due = suggestion.due, !landed.text.contains(due) {
                throw HelperClientError.invalidResponse("The due date did not land. The suggestion is still here.")
            }
        }
        store.cardFiles.start()
        // 0.5.258: a card's send carries the files of every meeting it links to (Miles, decision 1), found by the keys the
        // server gave for each linked record and by the record ids each meeting folder remembers.
        store.cardFiles.meetingGroups = { [weak self, weak store] workID in
            guard let self, let store, let task = self.workTasks.first(where: { $0.workSourceID == workID }), !task.meetingRefs.isEmpty else { return [] }
            return store.meetingFiles.meetingGroups(for: task.meetingRefs)
        }
        // QA B1: before a send, the keys of the card's links the server has not yet given are asked for by record id, so a
        // card finds the files whichever record id it was linked under (a capture's, the synced file's, a renamed one's).
        store.cardFiles.prepareMeetingGroups = { [weak self] workID in
            guard let self, let task = self.workTasks.first(where: { $0.workSourceID == workID }) else { return }
            await self.resolveMeetingKeys(for: [task], all: true)
        }
        store.meetingFiles.onFilesAdded = { [weak self] in
            guard let self else { return }
            Task { await self.resolveMeetingKeys(for: self.workTasks) }
        }
        store.cardFiles.follow(store.meetingFiles)
        store.meetingFiles.start()
        meetingAsk.observeFiles(store.meetingFiles, model: self)
        // 0.5.252: the glasses request inbox is asked about again whenever the server's version changes.
        tracker.requests.serverVersion = { [weak self] in
            guard let status = self?.status else { return nil }
            return (status.version ?? "") + "|" + (status.installedVersion ?? "")
        }
        // 0.5.250: a New session linked while it runs is Work in Sessions and on the pet at once, under its own title, and
        // opens to the app once its run finishes.
        store.onWorkSessionsChanged = { [weak self] in self?.remarkWorkSessions() }
        workHandoffStore = store
        workTracker = tracker
        // 0.5.317: queued Work chat sends for cards whose chat is not open go out while COS Control runs (WorkChatQueue.swift).
        if Bundle.main.object(forInfoDictionaryKey: "COSWorkChatEnabled") as? Bool == true
            || ProcessInfo.processInfo.environment["COS_WORK_ORCHESTRATION_CANDIDATE"] == "1" {
            let background = WorkTaskChatStore()
            let pump = WorkChatQueuePump(handoff: store, sources: { [weak self] in (self?.workTasks ?? []).map(WorkSource.taskSnapshot) }, store: background)
            // 0.5.337 (loop audit W2, W11): the board's "Queued N" and "From glasses N", and a notice when queued work stops.
            pump.onCounts = { [weak self] counts in if self?.workChatCounts != counts { self?.workChatCounts = counts } }
            pump.onNotice = { [weak self] notice in self?.postWorkNotice(notice) }
            pump.start()
            workChatQueuePump = pump
            // 0.5.333 lens plans: pulls the lens inbox every 5 s, only from a server that advertises lensPlans (WorkLensPlansPump.swift).
            let lens = WorkLensPlansPump(handoff: store, sources: { [weak self] in (self?.workTasks ?? []).map(WorkSource.taskSnapshot) }, enabled: true, store: background)
            lens.onNotice = { [weak self] notice in self?.postWorkNotice(notice) }
            lens.start()
            workLensPlansPump = lens
        }
        meetingAudioNotifier.onOpenWork = { [weak self] workID in self?.openWorkItem(workID) }
        // 0.5.372 (Drop it P2): a COS chat notification opens Messages on the pinned chat.
        meetingAudioNotifier.onOpenDropIt = { [weak self] in self?.openDropItFromNotice() }
        dropItP2.start()
        tracker.start()
    }
    /// Work notifications are on unless you turned them off in Settings.
    var workNotificationsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.workNotificationsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.workNotificationsKey); objectWillChange.send() }
    }
    /// New sessions open in their app (on unless turned off; the key is from 0.5.248, when they opened as a prefilled
    /// tab). Since 0.5.249 the COS server starts the session and it opens in Claude, Codex or Terminal (Cursor) once its
    /// first reply is done. Off, it stays in the background on the COS server, as in 0.5.247.
    var workOpensTabs: Bool {
        get { UserDefaults.standard.object(forKey: Self.workOpensTabsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.workOpensTabsKey); workHandoffStore?.opensInApp = newValue; objectWillChange.send() }
    }
    private func postWorkNotice(_ notice: WorkProgressNotice) {
        guard workNotificationsEnabled else { return }
        meetingAudioNotifier.postWork(notice)
        // Just in time, once per launch: the first Work notice asks macOS (a Mac with no answer) or opens the guide on
        // Notifications in the panel (alerts refused or switched off).
        guard !workNotificationPermissionChecked else { return }
        workNotificationPermissionChecked = true
        Task {
            await permissionGuide.refresh()
            guard let row = permissionGuide.row(kind: .notifications), row.status != .allowed else { return }
            permissionGuide.need(.notifications, for: "Work updates", interactive: row.action == .askNotifications)
        }
    }
    func openWorkItem(_ workID: String) {
        activityOpenWorkID = workID
        // No section here: the item routes itself to Work, and a section change arriving after it could clear it.
        openActivity?(nil)
    }

    /// P1 check. Silent on helper crash. The helper itself returns ok:true with
    /// reason unreachable/malformed when the appcast miss is a network or JSON
    /// miss, and that payload would wipe a live offer if assigned wholesale.
    /// Merge keeps a surfacing offer across those ticks; upToDate and killSwitch
    /// still replace.
    func checkForAppUpdate() async {
        do {
            let response = try await helper.run([
                "check-app-update",
                "--current-version", Self.currentVersion,
                "--current-build", String(Self.currentBuild),
            ], timeout: AppUpdateCheckSchedule.helperTimeout)
            let incoming = AppUpdateInfo(response.details)
            appUpdate = AppUpdateInfo.merging(previous: appUpdate, incoming: incoming)
            noteCheckReached(incoming)
        } catch {
            // Intentionally swallowed: a helper crash is not a user-facing problem.
        }
    }

    /// A check answered from the feed: the after-update window may show now (it still waits for a meeting to end).
    private func noteCheckReached(_ incoming: AppUpdateInfo) {
        guard incoming.reason != "unreachable", incoming.reason != "malformed", incoming.reason != "idle" else { return }
        postUpdateCheckReached = true
        considerPostUpdateWhatsNew()
    }

    /// At launch: the first launch ever remembers this build and shows nothing; a newer build than the one remembered,
    /// or nothing remembered but the updater's record says it just installed this build (every update from 0.5.274),
    /// waits for considerPostUpdateWhatsNew; the same build does nothing.
    func beginPostUpdateWhatsNew() {
        let updater = WhatsNewAfterUpdate.updaterBuild(try? Data(contentsOf: updateSuccessRecord))
        postUpdateLaunch = WhatsNewAfterUpdate.launch(lastSeen: whatsNewSeen.lastSeenBuild, running: Self.currentBuild,
                                                      installedByUpdater: updater)
        if postUpdateLaunch == .firstRun { whatsNewSeen.lastSeenBuild = Self.currentBuild }
    }

    /// After a check reached the feed, and on every status refresh (so a window held back by a meeting shows once the
    /// meeting ends): What's New for the build that is running, once. The build is remembered as it shows, so it can
    /// never show twice. Not while an install runs.
    func considerPostUpdateWhatsNew() {
        let meeting = (status.activeTranscriptionSessions ?? 0) > 0
        guard WhatsNewAfterUpdate.shouldShow(postUpdateLaunch, checkReached: postUpdateCheckReached, meetingActive: meeting),
              !appUpdateFlow.installing else { return }
        postUpdateLaunch = .seen
        whatsNewSeen.lastSeenBuild = Self.currentBuild
        let bundled = Bundle.main.url(forResource: "WhatsNew", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        let content = WhatsNewAfterUpdate.content(appcast: appUpdate, bundled: bundled, version: Self.currentVersion, build: Self.currentBuild)
        whatsNewMode = .installed(content: content, version: Self.currentVersion, build: Self.currentBuild)
        showWhatsNew?()
    }

    /// The background checks (launch, periodic, panel open). Dropped when one is already running or the schedule says
    /// it is not due; silent either way, so a failed check never tints the icon and never raises anything.
    func runScheduledAppUpdateCheck(_ trigger: AppUpdateCheckSchedule.Trigger) async {
        guard appUpdateSchedule.begin(trigger, now: Date()) else { return }
        // The task frees its own slot before its value resolves (QA 2026-10-09). Freed after `await check.value`
        // instead, a manual check waiting on that value could find the task done and the slot still held, and
        // spin on the main actor without ever letting this continuation run.
        let check = Task { @MainActor [weak self] () -> Void in
            await self?.checkForAppUpdate()
            // U1: the Usage price file rides the same schedule and host. It keeps its own 6-hour floor, so a check
            // from the panel does not fetch it again, and it never runs in a test or render model.
            if self?.backgroundWorkEnabled == true { await UsagePriceFeed.refreshIfDue() }
            self?.appUpdateCheckRunning = nil
            self?.appUpdateSchedule.finish()
        }
        // No suspension between the Task above and this line, so the task cannot have finished yet.
        appUpdateCheckRunning = check
        await check.value
    }

    /// The panel (or the Settings window) opened. Checks again only when the last check is older than 15 minutes, and
    /// never in a test or render model (no background work).
    func panelOpenedForUpdates() {
        guard backgroundWorkEnabled, appUpdateSchedule.shouldStart(.panelOpen, now: Date()) else { return }
        Task { await runScheduledAppUpdateCheck(.panelOpen) }
    }

    /// The same check, but ASKED FOR — so it must answer.
    ///
    /// WHY THIS IS NOT JUST `checkForAppUpdate()`. That one runs once at launch
    /// and every 6 hours, and is deliberately silent: a background check that
    /// raises errors is noise. Silence is the wrong contract for a button. A
    /// user who clicks and sees nothing cannot tell "you are up to date" from
    /// "the check failed" from "the button is broken" -- which is the same
    /// indistinguishable-outcomes problem that has cost this project real days.
    ///
    /// Measured 2026-08-24: a Control running since the previous afternoon was
    /// two builds behind and showed no banner, because every 6-hourly tick had
    /// landed before the release. There was no way to ask.
    ///
    /// Every path here reports, through the returned outcome: an update (the banner shows, What's New opens), up to
    /// date, or the failure in its own words. The header's subtitle says which (2026-10-09; the notice line and the
    /// alert it used to raise went with the version card).
    @discardableResult
    func checkForAppUpdateManually() async -> ManualUpdateCheckOutcome {
        guard !updateCheckInFlight else { return .skipped }
        updateCheckInFlight = true
        defer { updateCheckInFlight = false }
        // Never two checks at once: a background check in flight finishes first (it frees the slot itself), then this
        // one asks for the slot again. Bounded: two attempts, then it runs anyway rather than leave the button waiting,
        // and frees only a slot it holds.
        var holdsSlot = appUpdateSchedule.begin(.manual, now: Date())
        if !holdsSlot, let running = appUpdateCheckRunning {
            await running.value
            holdsSlot = appUpdateSchedule.begin(.manual, now: Date())
        }
        defer { if holdsSlot { appUpdateSchedule.finish() } }
        do {
            let response = try await helper.run([
                "check-app-update",
                "--current-version", Self.currentVersion,
                "--current-build", String(Self.currentBuild),
            ], timeout: AppUpdateCheckSchedule.helperTimeout)
            let incoming = AppUpdateInfo(response.details)
            if incoming.reason == "unreachable" || incoming.reason == "malformed" {
                appUpdate = AppUpdateInfo.merging(previous: appUpdate, incoming: incoming)
                return .failed("Could not reach the update feed (\(incoming.reason ?? "unavailable")).")
            }
            appUpdate = incoming
            noteCheckReached(incoming)
            // Found means the BANNER shows: the flow decides newer by build and version, so an offer the helper calls
            // available but that is not newer than this build is up to date (QA 2026-10-09, W1).
            if appUpdateFlow.showsBanner {
                // 2026-10-09: a check that was ASKED for and found an update opens What's New right away (the
                // background checks never do; they only tint the glasses and raise the banner).
                if appUpdateFlow.phase == .ready { presentWhatsNew() }
                return .updateFound
            } else {
                return .upToDate
            }
        } catch let checkError {
            // A manual check REPORTS its failure. The background one does not.
            return .failed(checkError.localizedDescription)
        }
    }

    /// The panel header's refresh button (and Settings' in Activity), 2026-10-09: the server status AND a manual update
    /// check, side by side. The status refresh never waits on the appcast.
    /// The update half is skipped while an install runs or the panel is busy (QA 2026-10-09, W2): the refresh still
    /// runs, and the line never says Checking. Decided before the refresh starts, since the refresh sets busy itself.
    func refreshAndCheckForUpdates() async {
        let checks = HeaderUpdateStatus.checkAllowed(phase: appUpdateFlow.phase, busy: busy)
        let status = Task { await self.refresh() }
        if checks { await checkForUpdatesFromHeader() }
        await status.value
    }

    /// The update half of the header's refresh button. Never a second check: while one runs (an earlier click) this
    /// starts nothing, and the line already says Checking. A background check that is running is waited for by
    /// checkForAppUpdateManually itself (once, then it runs), so the button never hangs on it (0.5.275).
    func checkForUpdatesFromHeader() async {
        guard !updateCheckInFlight else { return }
        // A pending reset from the last result is left to run: while the check runs the line reads Checking from
        // updateCheckInFlight whatever it does, and the result below cancels it (one cancel site, so its isCancelled
        // guard is what stops a stale timer clearing the new result).
        headerUpdateStatus = .checking
        let outcome = await checkForAppUpdateManually()
        guard outcome != .skipped else { return }
        if case .failed(let detail) = outcome {
            headerUpdateFailureDetail = detail
            appUpdateLog.error("manual update check failed: \(detail, privacy: .public)")
        } else {
            headerUpdateFailureDetail = nil
        }
        showHeaderUpdateStatus(HeaderUpdateStatus.after(outcome))
    }

    /// One result on the line, then back to idle after its hold. The previous reset is cancelled first.
    private func showHeaderUpdateStatus(_ next: HeaderUpdateStatus) {
        headerUpdateStatusReset?.cancel()
        headerUpdateStatusReset = nil
        headerUpdateStatus = next
        // VoiceOver hears the result, which otherwise changes silently in a subtitle (QA 2026-10-09, N3).
        if let announcement = next.announcement {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        guard let hold = next.hold else { return }
        headerUpdateStatusReset = Task { @MainActor [weak self] in
            try? await Task.sleep(for: hold)
            guard !Task.isCancelled else { return }
            self?.headerUpdateStatus = .idle
            self?.headerUpdateStatusReset = nil
        }
    }

    /// 0.5.322: Control writes the Mac recording's phase and its own PID (MacCaptureStateFile) now and on every phase
    /// change. The detached swap never forces a quit while that phase is starting, recording or stopping, and signals
    /// nothing when the record is missing or names another process.
    func recordMacCaptureState(to url: URL) {
        let write: (String) -> Void = { phase in
            do { try MacCaptureStateFile.write(phase: phase, to: url) } catch {
                appUpdateLog.error("Mac recording state not written: \(error.localizedDescription, privacy: .public)")
            }
        }
        macRecording.phaseRecorder = write
        write(macRecording.phase)
    }

    /// 0.5.322: at launch, before the first check: a build already downloaded and checked whose install could not close
    /// Control (quitTimeout or recording, in the last 30 minutes) is offered as Finish installing (AppUpdateFinishOffer).
    func checkStagedAppUpdate() async {
        guard let response = try? await helper.run([
            "staged-app-update",
            "--current-version", Self.currentVersion,
            "--current-build", String(Self.currentBuild),
            "--failure-window", String(Int(AppUpdateFinishOffer.window)),
        ], timeout: 90), let offer = AppUpdateFinishOffer.offer(response.details, currentBuild: Self.currentBuild) else { return }
        appUpdateFlow.offerFinish(version: offer.version, build: offer.build, currentBuild: Self.currentBuild)
    }

    /// Close the handshake after a swap. Does not touch the glasses server.
    func completeAppUpdateIfNeeded() async {
        do {
            _ = try await helper.run([
                "complete-app-update",
                "--current-version", Self.currentVersion,
                "--current-build", String(Self.currentBuild),
            ])
        } catch {
            // Pending-absent is success; a real failure stays on disk as last-failure.json.
        }
    }

    /// The banner's Update (and Try again), and the refresh button when it finds an update: the What's New window. Its
    /// Download and install is the confirmation, and runs installAppUpdate below.
    func presentWhatsNew() {
        whatsNewMode = .offer
        showWhatsNew?()
    }

    /// Download, SHA-256, unpack, then detach the swap and quit. The glasses server
    /// stays running. The detached helper reopens this app.
    ///
    /// 2026-10-09: the banner shows each step (appUpdateFlow: staging with the helper's progress line, applying) and a
    /// failure in the helper's own words with Try again, which calls this again. The failure is not raised as an alert
    /// as well: the banner already says it, where the Update button was. The What's New window's footer follows the
    /// same flow, so closing that window never stops an install that is already running.
    func installAppUpdate() {
        // 0.5.322: on a staged offer, What's New's Finish installing applies that build (no download).
        if appUpdateFlow.finishesStaged { finishStagedAppUpdate(); return }
        guard !busy, appUpdateFlow.beginInstall() else { return }
        busy = true
        operationProgress = "Downloading update…"
        notice = nil
        error = nil
        whatsNewMode = .offer
        whatsNewFrozen = WhatsNewContent(appUpdate)
        let offeredBuild = appUpdateFlow.build
        let live = Bundle.main.bundleURL.path
        Task {
            do {
                let staged = try await helper.run([
                    "stage-app-update",
                    "--current-version", Self.currentVersion,
                    "--current-build", String(Self.currentBuild),
                    "--live-bundle", live,
                ]) { [weak self] message in
                    Task { @MainActor in
                        self?.operationProgress = message
                        self?.appUpdateFlow.progress(message)
                    }
                }
                // QA 2026-10-09: only a stage that proves it staged the offered build is applied. Otherwise the
                // failure in words, no apply and no quit (0.5.274 quit here and never reopened).
                if let refusal = AppUpdateStageCheck.refusal(staged.details, offeredBuild: offeredBuild) {
                    appUpdateFlow.fail(refusal)
                    busy = false
                    operationProgress = nil
                    return
                }
                operationProgress = "Installing…"
                appUpdateFlow.staged()
                try await applyStagedAppUpdate(stagedBuild: staged.details["latestBuild"]?.int, live: live)
            } catch {
                appUpdateFlow.fail(error.localizedDescription)
                busy = false
                operationProgress = nil
            }
        }
    }

    /// 0.5.322: Finish installing (the launch offer after an install that could not close Control). The build named in
    /// updates/pending.json is already downloaded and checked, so it is applied at once, through the same path as
    /// Download and install; the swap checks its signature and build again before it installs anything.
    func finishStagedAppUpdate() {
        guard !busy, let build = appUpdateFlow.build, appUpdateFlow.beginFinish() else { return }
        busy = true
        operationProgress = "Installing…"
        notice = nil
        error = nil
        whatsNewMode = .offer
        whatsNewFrozen = WhatsNewContent(appUpdate)
        let live = Bundle.main.bundleURL.path
        Task {
            do {
                try await applyStagedAppUpdate(stagedBuild: build, live: live)
            } catch {
                appUpdateFlow.fail(error.localizedDescription)
                busy = false
                operationProgress = nil
            }
        }
    }

    /// apply-app-update --detach, then quit: the detached swap installs the staged build and reopens Control.
    private func applyStagedAppUpdate(stagedBuild: Int?, live: String) async throws {
        let applyStarted = Date()
        var apply = [
            "apply-app-update",
            "--detach",
            "--live-bundle", live,
            "--current-version", Self.currentVersion,
            "--current-build", String(Self.currentBuild),
        ]
        // The helper refuses a pending stage of any other build (a stale pending.json never installs).
        if let stagedBuild { apply += ["--expected-build", String(stagedBuild)] }
        _ = try await helper.run(apply, preferStable: true)
        notice = "Installing. Control will reopen."
        // 0.5.319: watch BEFORE asking to quit. 0.5.320: never terminate(nil) here, inside this Task: with a
        // deferred quit it deadlocked (AppQuit), so Control never quit and the window sat on Installing.
        watchAppUpdateApply(since: applyStarted)
        AppQuit.request()
    }

    /// 0.5.319: while installing, say what Control is finishing before it can quit; at the deadline (AppUpdateFlow
    /// .applyDeadline), cancel a quit still waiting and show the helper's reason with Try again, instead of "Installing"
    /// forever (Miles 2026-10-17: it hung there for five minutes). 0.5.322: as soon as the swap records that it gave up
    /// with Control still open (a Mac recording, or a quit it could not force), the same, without waiting for the deadline.
    private func watchAppUpdateApply(since started: Date) {
        Task { @MainActor [weak self] in
            while let self, case .applying = self.appUpdateFlow.phase {
                self.appUpdateFlow.waitingToQuit(on: MacRecordingTermination.pending ? "the Mac recording" : nil)
                let record = self.readUpdateFailure(since: started)
                if record?.endsApply == true || self.appUpdateFlow.applyOverdue() {
                    MacRecordingTermination.cancelPendingQuit()
                    self.appUpdateFlow.fail(record?.words ?? AppUpdateFailureRecord.quitTimeoutWords)
                    self.busy = false
                    self.operationProgress = nil
                    self.notice = nil
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The helper's last refusal, only when it was written at or after `since`.
    private func readUpdateFailure(since: Date) -> AppUpdateFailureRecord? {
        guard let data = try? Data(contentsOf: updateFailureRecord), let record = AppUpdateFailureRecord.parse(data),
              let at = record.at, at >= since.addingTimeInterval(-2) else { return nil }
        return record
    }

    /// After the helper refused and reopened this (old) build, show its reason once on the standing offer: a refusal
    /// from the last 15 minutes, newer than the last successful install.
    private func restoreRecentUpdateFailure() {
        guard appUpdateFlow.phase == .ready, let record = readUpdateFailure(since: Date().addingTimeInterval(-15 * 60)),
              let at = record.at, restoredUpdateFailureAt != at else { return }
        if let success = try? Data(contentsOf: updateSuccessRecord),
           let object = try? JSONSerialization.jsonObject(with: success) as? [String: Any],
           let doneAt = (object["appliedAt"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }), doneAt >= at { return }
        restoredUpdateFailureAt = at
        appUpdateFlow.restoreFailure(record.words)
    }

    func openUpdatePage() {
        let target = appUpdate.url.flatMap(URL.init(string:))
            ?? URL(string: "https://www.gotcos.com/control/")
        if let target { NSWorkspace.shared.open(target) }
    }

    deinit {
        refreshTask?.cancel()
        updateCheckTask?.cancel()
        speakerReviewTask?.cancel()
        contextDetailTask?.cancel()
        libraryDetailTask?.cancel()
        claudeSessionDetailTask?.cancel()
        librarySearchTask?.cancel()
        memorySearchTask?.cancel()
        threadSearchTask?.cancel()
        sessionSearchTask?.cancel()
        mediaPreviewTask?.cancel()
        thumbnailTasks.values.forEach { $0.cancel() }
        learningDetailTask?.cancel()
        graphSearchTask?.cancel()
        graphEntityTask?.cancel()
        graphBuildTask?.cancel()
    }

    func refresh(quiet: Bool = false) async {
        if !quiet { busy = true }
        defer { if !quiet { busy = false } }
        lastRefreshAt = Date()
        do {
            // 0.5.217: a helper blocked in a TCC prompt (Documents access on the meetings
            // library) hung this call forever and left every row at its decode default.
            let response = try await helper.run(["status"], timeout: 45)
            // 0.5.337 (performance audit W5): an answer the same as the one `status` came from is not published again.
            let bytes = Self.statusBytes(response.details)
            if bytes == nil || bytes != statusDetailsBytes {
                status = ServerStatus(response.details)
                statusDetailsBytes = bytes
            }
            statusReadOnce = true
            // A What's New held back by a recording meeting shows once the meeting ends (cheap when nothing waits).
            considerPostUpdateWhatsNew()
            if SetupJourneyStage.shouldPresent(needsFirstRun: status.needsFirstRun,
                                               started: setupGuide.journeyStarted, finished: setupGuide.journeyFinished,
                                               presentedThisLaunch: firstRunPresented), let openSetup {
                firstRunPresented = true
                openSetup()
            }
            if !quiet, error != nil { error = nil }
            let recording = macRecording.isRecording || (status.liveTranscriptionSessions ?? status.activeTranscriptionSessions ?? 0) > 0
            let extras = !quiet || RefreshCadence.readsExtras(panelVisible: panelVisible, activityOnScreen: activityOnScreen, recording: recording)
            if extras { await loadOrphans(quiet: true) }
            await loadMeetingAudioWatch()
            // 0.5.278: a meeting the server now reports live starts the live transcript poll, if anyone is looking.
            liveTranscriptKick()
            await loadActivitySignals(force: !quiet)
            if extras { await loadYourMove() }
        } catch {
            status.running = false
            meetingAudioGeneration += 1
            meetingAudio = []
            if !quiet { self.error = error.localizedDescription }
        }
    }

    func setRecentGlassesExpanded(_ expanded: Bool) {
        recentGlassesExpanded = expanded
        if expanded {
            Task { await refreshRecentMessages() }
        } else {
            cancelAllThumbnailLoads()
        }
    }

    func refreshRecentMessages(quiet: Bool = false) async {
        cancelAllThumbnailLoads()
        if !quiet { recentGlassesStatus = .loading }
        do {
            let response = try await helper.run(["recent-messages", "--limit", "30"])
            let messages = Self.parseMessages(response.details["messages"])
            recentMessages = messages
            reconcilePreviewCache(with: messages)
            recentGlassesDate = response.details["date"]?.string
            if messages.isEmpty || response.details["state"]?.string == "empty" {
                recentGlassesStatus = .empty
            } else {
                recentGlassesStatus = .ready
            }
            if !quiet { error = nil }
        } catch {
            recentMessages = []
            let message = error.localizedDescription
            if message.localizedCaseInsensitiveContains("Server stopped") {
                recentGlassesStatus = .serverStopped
            } else if message.localizedCaseInsensitiveContains("Unauthorized") {
                recentGlassesStatus = .unauthorized
            } else {
                recentGlassesStatus = .error
            }
            if !quiet { notice = message }
        }
    }

    func copyTurn(_ turn: GlassesTurn) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(turn.turnClipboardText, forType: .string)
        notice = "Copied"
    }

    func loadThumbnail(_ attachment: GlassesAttachmentRef) {
        guard mediaPreviewStates[attachment.id] == nil, thumbnailTasks[attachment.id] == nil else { return }
        let loadID = UUID()
        thumbnailLoadIDs[attachment.id] = loadID
        mediaPreviewStates[attachment.id] = .loading
        thumbnailTasks[attachment.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if thumbnailLoadIDs[attachment.id] == loadID {
                    thumbnailTasks[attachment.id] = nil
                    thumbnailLoadIDs[attachment.id] = nil
                }
            }
            do {
                let file = try await fetchMediaFile(attachment, variant: "thumb", purpose: "preview")
                defer { try? FileManager.default.removeItem(at: file.url) }
                guard !Task.isCancelled, thumbnailLoadIDs[attachment.id] == loadID,
                      let image = RecentMediaImageDecoder.decode(url: file.url, expectedBytes: file.bytes) else {
                    if !Task.isCancelled, thumbnailLoadIDs[attachment.id] == loadID {
                        mediaPreviewStates[attachment.id] = .unavailable("Invalid image")
                    }
                    return
                }
                mediaPreviewStates[attachment.id] = .ready(image)
            } catch {
                if !Task.isCancelled, thumbnailLoadIDs[attachment.id] == loadID {
                    mediaPreviewStates[attachment.id] = .unavailable(error.localizedDescription)
                }
            }
        }
    }

    func cancelThumbnail(_ attachment: GlassesAttachmentRef) {
        guard case .loading? = mediaPreviewStates[attachment.id] else { return }
        thumbnailLoadIDs.removeValue(forKey: attachment.id)
        thumbnailTasks.removeValue(forKey: attachment.id)?.cancel()
        mediaPreviewStates.removeValue(forKey: attachment.id)
    }

    func openMediaPreview(_ attachment: GlassesAttachmentRef) {
        mediaPreviewTask?.cancel()
        previewingMediaID = attachment.id
        mediaPreviewTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if previewingMediaID == attachment.id {
                    previewingMediaID = nil
                    mediaPreviewTask = nil
                }
            }
            do {
                let file = try await fetchMediaFile(attachment, variant: "phone", purpose: "preview")
                guard !Task.isCancelled, previewingMediaID == attachment.id else {
                    try? FileManager.default.removeItem(at: file.url)
                    return
                }
                // A video or a document cannot become an NSImage. Decoding one
                // as an image is how they used to fail, so they hand off to the
                // system opener instead -- QuickTime for a .mov, Preview for a
                // .pdf -- and the temp file must OUTLIVE this function for that
                // to work, which is why only the inline path deletes it here.
                guard attachment.opensInline else {
                    try openExternally(file: file.url, attachment: attachment)
                    return
                }
                defer { try? FileManager.default.removeItem(at: file.url) }
                guard let image = RecentMediaImageDecoder.decode(url: file.url, expectedBytes: file.bytes) else {
                    throw MediaFetchError.invalidResponse
                }
                selectedMediaPreview = SelectedMediaPreview(attachment: attachment, image: image)
            } catch {
                guard !Task.isCancelled, previewingMediaID == attachment.id else { return }
                self.error = error.localizedDescription
            }
        }
    }

    /// Hand a fetched non-image attachment to the system opener.
    ///
    /// The file is renamed to carry the extension implied by its MIME before
    /// opening: LaunchServices routes on the extension, and the fetched temp
    /// file has none, so without this a .mov opens in a text editor. The name
    /// is derived from the mime and the media id, never from the server's
    /// `label`, which is untrusted text that could carry path separators.
    private func openExternally(file: URL, attachment: GlassesAttachmentRef) throws {
        let named = file.deletingLastPathComponent()
            .appendingPathComponent("\(attachment.id).\(attachment.fileExtension)")
        try? FileManager.default.removeItem(at: named)
        try FileManager.default.moveItem(at: file, to: named)
        NSWorkspace.shared.open(named)
    }

    func closeMediaPreview() {
        mediaPreviewTask?.cancel()
        mediaPreviewTask = nil
        previewingMediaID = nil
        selectedMediaPreview = nil
    }

    func copyTurnWithImages(_ turn: GlassesTurn) {
        guard !turn.attachments.isEmpty, mediaExportingTurnIDs.insert(turn.id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { mediaExportingTurnIDs.remove(turn.id) }
            do {
                let manifest = try await exportMediaHandoff(for: turn)
                let copy = "Continue from this COS Glasses handoff:\n\(manifest.path)\n\nOpen the handoff and inspect only its generated image-NN.jpg/png files before responding."
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copy, forType: .string)
                notice = "Image handoff copied · pruned after 24h on next launch or export"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func cancelAllThumbnailLoads() {
        for (id, task) in thumbnailTasks {
            task.cancel()
            if case .loading? = mediaPreviewStates[id] { mediaPreviewStates.removeValue(forKey: id) }
        }
        thumbnailTasks.removeAll()
        thumbnailLoadIDs.removeAll()
    }

    private func reconcilePreviewCache(with turns: [GlassesTurn]) {
        let activeIDs = Set(turns.flatMap { $0.attachments.map(\.id) })
        mediaPreviewStates = mediaPreviewStates.filter { id, state in
            guard activeIDs.contains(id) else { return false }
            if case .ready = state { return true }
            return false
        }
    }

    private func fetchMediaFile(
        _ attachment: GlassesAttachmentRef,
        variant: String,
        purpose: String
    ) async throws -> (url: URL, mime: String, bytes: Int) {
        await mediaFetchGate.acquire()
        let response: HelperResponse
        do {
            try Task.checkCancellation()
            response = try await helper.run([
                "fetch-media", "--id", attachment.id,
                "--variant", variant,
                "--purpose", purpose,
            ])
            await mediaFetchGate.release()
        } catch {
            await mediaFetchGate.release()
            throw error
        }
        let state = response.details["state"]?.string ?? "invalid"
        guard state == "ready" else { throw MediaFetchError.unavailable(state) }
        guard let path = response.details["path"]?.string,
              let mime = response.details["mime"]?.string,
              GlassesAttachmentRef.acceptsFetchedMime(mime),
              let bytes = response.details["bytes"]?.int, bytes > 0 else {
            throw MediaFetchError.invalidResponse
        }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.gotcos.COSControl/MediaTransfers", isDirectory: true)
            .standardizedFileURL
        guard file.path.hasPrefix(root.path + "/") else { throw MediaFetchError.invalidResponse }
        let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true,
              values.fileSize == bytes else { throw MediaFetchError.invalidResponse }
        return (file, mime, bytes)
    }

    private func exportMediaHandoff(for turn: GlassesTurn) async throws -> URL {
        try Self.pruneMediaHandoffs()
        let fm = FileManager.default
        let root = try Self.privateHandoffRoot()
        let suffix = String(UUID().uuidString.lowercased().prefix(8))
        let number = turn.no.map(String.init) ?? "turn"
        let staging = root.appendingPathComponent(".staging-\(suffix)", isDirectory: true)
        let final = root.appendingPathComponent("msg-\(number)-\(suffix)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var committed = false
        defer { if !committed { try? fm.removeItem(at: staging) } }

        var imageLines: [String] = []
        var totalBytes = 0
        for (index, attachment) in turn.attachments.prefix(5).enumerated() {
            do {
                // A handoff exists so another agent can LOOK at the bytes, and
                // no agent can look at a .mov. For anything that is not an
                // image, the poster frame is exported instead: it is a real
                // JPEG, it survives the decode guard below, and it is the only
                // inspectable thing a video has. Fetching the full video here
                // would write a container out under an image extension.
                let variant = attachment.opensInline ? "phone" : "thumb"
                let file = try await fetchMediaFile(attachment, variant: variant, purpose: "handoff")
                defer { if fm.fileExists(atPath: file.url.path) { try? fm.removeItem(at: file.url) } }
                guard totalBytes + file.bytes <= 25 * 1_024 * 1_024 else {
                    imageLines.append("- \(attachment.displayLabel) (\(attachment.mime), \(attachment.width)×\(attachment.height)): omitted (25 MiB handoff limit)")
                    continue
                }
                guard RecentMediaImageDecoder.decode(url: file.url, expectedBytes: file.bytes) != nil else {
                    throw MediaFetchError.invalidResponse
                }
                let ext = file.mime == "image/png" ? "png" : "jpg"
                let stem = attachment.opensInline ? "image" : "poster"
                let name = String(format: "%@-%02d.%@", stem, index + 1, ext)
                let destination = staging.appendingPathComponent(name)
                try fm.moveItem(at: file.url, to: destination)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                totalBytes += file.bytes
                let safeLabel = Self.safeManifestLabel(attachment.label ?? attachment.displayLabel)
                imageLines.append("- \(attachment.displayLabel) (\(attachment.mime), \(attachment.width)×\(attachment.height), \(safeLabel))\n\n  ![\(attachment.displayLabel)](\(name))")
            } catch {
                imageLines.append("- \(attachment.displayLabel) (\(attachment.mime), \(attachment.width)×\(attachment.height)): unavailable (\(error.localizedDescription))")
            }
        }

        let label = turn.no.map { "Msg \($0)" } ?? "Msg"
        let manifest = """
        # COS Glasses image handoff

        Temporary local export. Bundles older than 24 hours are pruned on the
        next COS Control launch or image export.

        ## \(label)

        **User**

        \(Self.inertManifestText(turn.query))

        **COS**

        \(Self.inertManifestText(turn.text))

        ## Images

        \(imageLines.isEmpty ? "- No image bytes were available." : imageLines.joined(separator: "\n"))
        """
        let manifestURL = staging.appendingPathComponent("handoff.md")
        try manifest.write(to: manifestURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifestURL.path)
        try fm.moveItem(at: staging, to: final)
        committed = true
        return final.appendingPathComponent("handoff.md")
    }

    private static func inertManifestText(_ value: String) -> String {
        let normalized = value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "    \($0)" }
            .joined(separator: "\n")
    }

    private static func safeManifestLabel(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "-_."))
        let sanitized = String(value.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : " " })
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((sanitized.isEmpty ? "image" : sanitized).prefix(120))
    }

    private static func privateHandoffRoot() throws -> URL {
        let fm = FileManager.default
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.gotcos.COSControl", isDirectory: true)
        let root = cache.appendingPathComponent("Handoffs", isDirectory: true)
        for directory in [cache, root] {
            if fm.fileExists(atPath: directory.path) {
                let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { throw MediaFetchError.invalidResponse }
            } else {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        return root.standardizedFileURL
    }

    private static func pruneMediaHandoffs(now: Date = Date()) throws {
        let fm = FileManager.default
        let root = try privateHandoffRoot()
        let cutoff = now.addingTimeInterval(-24 * 60 * 60)
        let entries = try fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: []
        )
        for entry in entries {
            let normalized = entry.standardizedFileURL
            guard normalized.path.hasPrefix(root.path + "/") else { continue }
            let values = try normalized.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
            guard values.isDirectory == true, values.isSymbolicLink != true,
                  (values.contentModificationDate ?? .distantFuture) < cutoff else { continue }
            try? fm.removeItem(at: normalized)
        }
    }

    func copyHandoff() {
        let day = recentGlassesDate ?? String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        var lines: [String] = [
            "COS Glasses handoff · \(day) · last \(recentMessages.count) turns",
            "Continue from this context. Global msg numbers refer to glasses history.",
            "",
        ]
        // Handoff reads oldest→newest for chat continuity (list UI is newest-first).
        for turn in recentMessages.reversed() {
            let label = turn.no.map { "Msg \($0)" } ?? "Msg"
            lines.append("[\(label)] User: \(turn.query)")
            lines.append("[\(label)] COS: \(turn.text)")
            lines.append("")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        notice = "Copied"
    }

    func openCursor() {
        let cursorApp = URL(fileURLWithPath: "/Applications/Cursor.app")
        guard FileManager.default.fileExists(atPath: cursorApp.path) else {
            error = "Cursor.app not found in /Applications"
            return
        }
        if let work = status.workDirectory, !work.isEmpty {
            let folder = URL(fileURLWithPath: work, isDirectory: true)
            if FileManager.default.fileExists(atPath: folder.path) {
                let configuration = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.open([folder], withApplicationAt: cursorApp, configuration: configuration) { [weak self] _, openError in
                    Task { @MainActor in
                        if let openError {
                            self?.error = openError.localizedDescription
                        } else {
                            self?.notice = "Opened work folder in Cursor"
                        }
                    }
                }
                return
            }
        }
        NSWorkspace.shared.openApplication(at: cursorApp, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, openError in
            Task { @MainActor in
                if let openError {
                    self?.error = openError.localizedDescription
                } else {
                    self?.notice = "Opened Cursor"
                }
            }
        }
    }

    /// Settings Release A: the last Apply of the nine server-restart rows that failed, and why. Set after the helper's answer and
    /// the status re-read, cleared by the next command. Settings reads it to put the row back on the server's value and say so.
    struct RestartApplyFailure: Equatable {
        let command: String
        let message: String
    }
    @Published var restartApplyFailure: RestartApplyFailure?   // set by perform; the render fixtures set it too

    func perform(_ command: String, arguments: [String] = [], stdinData: Data? = nil) {
        guard !busy else { return }
        busy = true
        operationProgress = "Starting \(command.replacingOccurrences(of: "-", with: " "))…"
        notice = nil
        error = nil
        restartApplyFailure = nil
        // Doctor and Copy Report name this build. Injected here, not at the call
        // sites, so a new caller cannot ship a report that omits its version.
        let identity = ["doctor", "report"].contains(command)
            ? ["--current-version", Self.currentVersion, "--current-build", String(Self.currentBuild)]
            : []
        Task {
            defer {
                busy = false
                operationProgress = nil
            }
            do {
                let response = try await helper.run([command] + arguments + identity, stdinData: stdinData) { [weak self] message in
                    Task { @MainActor in self?.operationProgress = message }
                }
                notice = response.message
                if command == "update" {
                    // The result shows where the update was started, not as a second line in Settings.
                    notice = nil
                    finishServerUpdate(message: response.message, error: nil)
                }
                if command == "doctor" {
                    doctorChecks = Self.parseChecks(response.details["checks"])
                }
                if let report = response.details["report"]?.string {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    notice = "Redacted report copied"
                }
                if command == "reset-message-era" {
                    await refreshRecentMessages(quiet: true)
                }
                if let nestedStatus = response.details["status"]?.object {
                    status = ServerStatus(nestedStatus)
                } else if response.details["running"] != nil {
                    status = ServerStatus(response.details)
                }
                await refresh(quiet: true)
            } catch {
                if command == "set-operations-dir" {
                    self.meetingLibraryGuidance = error.localizedDescription
                } else if command == "update" {
                    // Anand fix c: the alert says it in plain words; the helper's own text stays under the button.
                    finishServerUpdate(message: nil, error: error.localizedDescription)
                    self.error = serverUpdateResult?.line
                } else {
                    self.error = error.localizedDescription
                }
                KeyLanesStore.shared.noteInstallRefusal(error.localizedDescription, command: command, arguments: arguments)
                await refresh(quiet: true)
                // After the re-read, so a row that reseeds from the status shows the server's value, not the refused one.
                if RestartApply.row(forCommand: command) != nil {
                    self.restartApplyFailure = RestartApplyFailure(command: command, message: error.localizedDescription)
                }
            }
        }
    }

    func installCurrentRelease() {
        perform("install", arguments: ["--version", Self.managedServerInstallVersion])
    }

    /// Update Server from one place (ServerUpdateCaller): the result shows there, in plain words, and is announced.
    func updateServer(from caller: String) {
        guard !busy else { return }
        serverUpdateCaller = caller
        serverUpdateResult = nil
        perform("update")
    }

    private func finishServerUpdate(message: String?, error: String?) {
        let caller = serverUpdateCaller ?? ServerUpdateCaller.settings
        serverUpdateCaller = nil
        let result = error.map { ServerUpdateWords.failure($0, caller: caller) } ?? ServerUpdateWords.success(message ?? "", caller: caller)
        serverUpdateResult = result
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: result.line, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Stop recognized legacy (if needed) and install the current npm latest managed server.
    func installLatestManagedFromLegacy() {
        perform("adopt", arguments: ["--version", Self.managedServerInstallVersion])
    }

    func selectWorkFolder() {
        let panel = NSOpenPanel()
        panel.title = "Work folder"
        panel.message = "The folder Claude, Codex and Cursor work in, for their tools and edits. It is not your meetings folder."
        panel.prompt = "Use as work folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("set-workdir", arguments: [url.path])
    }

    func selectOperationsFolder() {
        let panel = NSOpenPanel()
        panel.title = "Meetings folder"
        panel.message = "Choose the folder you already use for meetings. Most people should choose "
            + "the folder that directly contains month folders such as 2026-08. If you organize meetings "
            + "into several named folders, choose their parent instead; each named folder only needs its "
            + "own meetings folder. Your names are entirely up to you. COS never moves or reorganizes files."
        panel.prompt = "Use as meetings folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("set-operations-dir", arguments: [url.path])
    }

    func selectContextFolder() {
        let panel = NSOpenPanel()
        panel.title = "Notes folder"
        panel.message = "Choose your COS workspace, or its operations/scripts folder. It is separate from your work folder and meetings folder. COS checks the workspace bridge before changing the server."
        panel.prompt = "Use as notes folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("set-context-dir", arguments: [url.path])
    }

    func openLogs() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/COS Glasses", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func openSetupGuide() {
        if let url = URL(string: "https://gotcos.com/control/") { NSWorkspace.shared.open(url) }
    }

    func openHealth() {
        if let url = URL(string: "http://127.0.0.1:3141/api/health") { NSWorkspace.shared.open(url) }
    }

    func setTranscriptionTier(_ tier: String) {
        perform("set-transcription-tier", arguments: [tier])
    }

    func setBackgroundJobsEnabled(_ enabled: Bool) {
        perform("set-background-jobs", arguments: [enabled ? "on" : "off"])
    }

    func setMeetingPreviewEnabled(_ enabled: Bool) {
        perform("set-meeting-preview", arguments: [enabled ? "on" : "off"])
    }

    /// Option A, Settings PK-02: phone approvals on for one phone, or off, after the row's confirmation. The arguments come
    /// only from PhoneApprovalsSwitch.request, which refuses on unless the server's last status proved the SR-15 fix and,
    /// before a first certificate, the person agreed to that exact name going public (PA-C); the helper reads the server again
    /// and decides for itself (PhoneApprovalsCore.onRefusal). `run` is for the checks and renders only, so they can execute
    /// this method without a helper; the app passes nothing and the call goes to perform.
    func setPhoneApprovals(on: Bool, phone: PhoneApprovalsSwitch.Phone?, disclosedName: String? = nil, run: ((String, [String]) -> Void)? = nil) {
        guard let arguments = PhoneApprovalsSwitch.request(on: on, phone: phone, readiness: webKey.onReadiness, disclosedName: disclosedName) else { return }
        if let run { run("set-phone-approvals", arguments); return }
        guard on else { perform("set-phone-approvals", arguments: arguments); return }
        guard !busy, let phone, let disclosedName else { return }
        busy = true; error = nil; notice = nil
        operationProgress = "Confirm phone approvals with Touch ID…"
        Task {
            do {
                let body = try await webKey.signActivation(phone: phone, disclosedName: disclosedName)
                busy = false
                perform("set-phone-approvals", arguments: arguments, stdinData: body)
            } catch {
                busy = false; operationProgress = nil
                self.error = "Touch ID did not authorize these phone approvals, or the server checks changed. Nothing was turned on. Try again."
            }
        }
    }

    // ── Morning brief (server 6.43.0) ──
    //
    // The server owns the schedule and the source list; Control is a settings
    // surface over GET/PUT /api/morning-brief. Load is quiet and idempotent, so
    // the card can call it on appear and after every save without a spinner
    // storm; save and run-now go through the same busy/notice/error path as
    // every other action so a refused change reads as a sentence, not silence.
    @Published var morningBrief: MorningBriefSettings?
    /// "" | loading | ready | unsupported | error:<message>
    @Published var morningBriefState = ""

    func loadMorningBrief(quiet: Bool = false) async {
        guard status.morningBriefSupported else {
            morningBrief = nil
            morningBriefState = "unsupported"
            return
        }
        if !quiet { morningBriefState = "loading" }
        do {
            let response = try await helper.run(["morning-brief"], timeout: 30)
            if let parsed = MorningBriefSettings(response.details) {
                morningBrief = parsed
                morningBriefState = "ready"
            } else {
                morningBriefState = "error:The server answered with an unexpected shape."
            }
        } catch {
            morningBriefState = "error:\(error.localizedDescription)"
        }
    }

    func saveMorningBrief(_ settings: MorningBriefSettings) {
        guard !busy else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: settings.patch()) else {
            error = "The morning brief change could not be encoded."
            return
        }
        busy = true
        operationProgress = "Saving morning brief…"
        notice = nil
        error = nil
        Task {
            defer {
                busy = false
                operationProgress = nil
            }
            do {
                let response = try await helper.run(["set-morning-brief"], timeout: 30, stdinData: data)
                if let parsed = MorningBriefSettings(response.details) {
                    morningBrief = parsed
                    morningBriefState = "ready"
                }
                notice = response.message
                await refresh(quiet: true)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func runMorningBriefNow() {
        guard !busy else { return }
        busy = true
        operationProgress = "Starting the brief…"
        notice = nil
        error = nil
        Task {
            defer {
                busy = false
                operationProgress = nil
            }
            do {
                let response = try await helper.run(["run-morning-brief"], timeout: 40)
                notice = response.message
                await loadMorningBrief(quiet: true)
                await refresh(quiet: true)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func setThreadAttachEnabled(_ enabled: Bool) {
        perform("set-thread-attach", arguments: [enabled ? "on" : "off"])
    }

    // ── Local model picker (0.5.79) ──
    @Published var ollamaTags: [String] = []
    @Published var ollamaTagsState = ""

    /// The daemon's tag list, for the picker. An unreachable daemon is a
    /// rendered state ("Ollama is not running"), never an error banner.
    func loadOllamaTags() {
        Task { [weak self] in
            do {
                let response = try await self?.helper.run(["ollama-tags"], timeout: 12)
                self?.ollamaTags = (response?.details["tags"]?.array ?? []).compactMap(\.string)
                self?.ollamaTagsState = response?.details["state"]?.string ?? ""
            } catch {
                self?.ollamaTags = []
                self?.ollamaTagsState = "daemon_down"
            }
        }
    }

    /// Pin the local model, or return to automatic (nil). Restarts the server
    /// through the same transaction machinery every other setting uses.
    func setOllamaModel(_ tag: String?) {
        perform("set-ollama-model", arguments: [tag ?? "automatic"])
    }

    func setVideoUploadV2Enabled(_ enabled: Bool) {
        perform("set-video-upload-v2", arguments: [enabled ? "on" : "off"])
    }

    /// The helper has shipped `set-claude-sessions` (and written both
    /// COS_CLAUDE_SESSIONS_ENABLED and _SHOW_NAMES through the manifest) for some
    /// time; nothing in the app ever called it. The feature was therefore only
    /// reachable by knowing an undocumented env var, which read as "sessions are
    /// broken" to a beta tester. It routes through applyManagedProviderEnvironment,
    /// so unlike a hand-set launchctl value it survives Control rewriting the plist.
    func setClaudeSessionsEnabled(_ enabled: Bool) {
        perform("set-claude-sessions", arguments: [enabled ? "on" : "off"])
    }

    func clearStrandedVideoUploads() {
        perform("clear-stranded-video-uploads")
    }

    func resetMessageEra() {
        perform("reset-message-era")
    }

    func recoverOrphan(_ sessionId: String) {
        guard !sessionId.isEmpty, !busy, !orphanBusy else { return }
        orphanBusy = true
        Task {
            defer { orphanBusy = false }
            do {
                let response = try await helper.run(["meeting-orphan-recover", "--session", sessionId])
                notice = response.message
                await loadOrphans(quiet: true)
                await refresh(quiet: true)
            } catch {
                self.error = error.localizedDescription
                await loadOrphans(quiet: true)
            }
        }
    }

    func recoverAllOrphans() {
        perform("meeting-orphan-recover-all")
    }

    /// 0.5.334: Discard on a stranded Mac row the server found no speech in (inline confirm in Meetings).
    func discardStrandedMac(_ sessionId: String) {
        guard sessionId.hasPrefix("mac_"), !busy, !orphanBusy else { return }
        orphanBusy = true
        Task { [weak self] in
            guard let self else { return }
            let line = await self.macRecording.discardStranded(sessionId, bridge: self.macRecordingBridge)
            self.notice = line
            self.orphanBusy = false
            await self.loadOrphans(quiet: true)
        }
    }

    func saveStranded(_ sessionId: String) {
        guard !PhoneMeetingCapture.protected(sessionId) else { notice = "Stop on iPhone. Its retained uploads finish there."; return }
        guard !sessionId.isEmpty, !busy, !orphanBusy else { return }
        // A Mac capture saves only once every chunk on this Mac has reached the server; a server-side save of what
        // arrived so far would be partial (2026-10-15: 52 of 1,200). Finish delivering it instead.
        if sessionId.hasPrefix("mac_") {
            if macRecording.manifest?.captureId == sessionId { macRecording.deliverPending(); notice = "Delivering this Mac recording’s retained audio. It saves when every chunk has arrived." }
            // 0.5.313 (QA): the old copy named a "Set up recording" button that 0.5.313 removed. Recover it directly, from
            // a fresh read of this Mac's spool (the in-memory list can be stale or unread), with the transport passed in
            // (Meetings may never have been opened), and the notice says what actually happened.
            else {
                notice = "Looking for this Mac recording’s audio…"
                Task { [weak self] in
                    guard let self else { return }
                    guard let retained = await self.macRecording.retainedCaptures() else {
                        self.notice = "COS couldn’t read this Mac’s recording folder. Try Save again."; return
                    }
                    guard let capture = retained.first(where: { $0.captureId == sessionId }) else {
                        meetingAudioLog.notice("stranded save: \(sessionId, privacy: .public) has no retained audio on this Mac")
                        self.notice = "This Mac recording’s audio is not on this Mac, so COS can’t finish saving it here."; return
                    }
                    switch await self.macRecording.recover(capture, bridge: self.macRecordingBridge) {
                    case .started: self.notice = "Recovering this Mac recording’s retained audio. It saves when every chunk has arrived."
                    case .busy: self.notice = "Another Mac recording is recording or saving. Recover this one when it finishes."
                    case .failed(let reason): self.notice = "Couldn’t recover this Mac recording: \(reason)"
                    }
                }
            }
            return
        }
        orphanBusy = true
        Task {
            defer { orphanBusy = false }
            do {
                let response = try await helper.run(["meeting-stranded-save", "--session", sessionId])
                notice = response.message
                await loadOrphans(quiet: true)
                await refresh(quiet: true)
            } catch {
                self.error = error.localizedDescription
                await loadOrphans(quiet: true)
            }
        }
    }

    /// 0.5.321: the glasses meeting stop Control is following (G2MeetingStop in Sources/LiveTranscript.swift). One at a time.
    @Published var glassesMeetingStop: G2MeetingStopProgress?

    /// The live glasses meeting a row shows, when there is exactly one (the panel's card offers Stop for it).
    var soleLiveGlassesMeetingID: String? {
        let live = liveTranscriptRows.filter { $0.phase == .live && G2MeetingStop.isGlassesSession($0.sessionId) }
        return live.count == 1 ? live[0].sessionId : nil
    }

    /// The line to show for `sessionId`, if Control has asked about it.
    func glassesMeetingStopLine(_ sessionId: String?) -> String? {
        guard let sessionId, let stop = glassesMeetingStop, stop.sessionId == sessionId else { return nil }
        return stop.phase.line
    }

    func glassesMeetingStopping(_ sessionId: String?) -> Bool {
        guard let sessionId, let stop = glassesMeetingStop else { return false }
        return stop.sessionId == sessionId && stop.phase.isActive
    }

    /// 0.5.321: after the inline confirmation only. Asks the glasses to stop and save; never saves a live glasses meeting
    /// from the Mac (that would leave the glasses recording and split the meeting).
    func stopGlassesMeeting(_ sessionId: String) {
        guard G2MeetingStop.isGlassesSession(sessionId), glassesMeetingStop?.phase.isActive != true else { return }
        glassesMeetingStop = G2MeetingStopProgress(sessionId: sessionId, phase: .asking)
        Task { [weak self] in await self?.followGlassesMeetingStop(sessionId) }
    }

    private func followGlassesMeetingStop(_ sessionId: String) async {
        let first = try? await helper.run(["meeting-stop-request", "--session", sessionId], timeout: 20)
        let asked = G2MeetingStop.afterRequest(first?.details)
        glassesMeetingStop = G2MeetingStopProgress(sessionId: sessionId, phase: asked.phase)
        meetingAudioLog.notice("glasses stop: \(sessionId, privacy: .public) \(String(describing: asked.phase), privacy: .public)")
        guard asked.phase.isActive, let requestId = asked.requestId else {
            if case .saved = asked.phase { await refresh(quiet: true) }
            return
        }
        let started = Date()
        var claimed = false
        var phase = asked.phase
        while phase.isActive, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(claimed ? 2 : 1))
            let polled = try? await helper.run(["meeting-stop-request", "--session", sessionId, "--request", requestId], timeout: 15)
            let next = G2MeetingStop.afterPoll(polled?.details, elapsed: Date().timeIntervalSince(started),
                                               claimWindowSeconds: asked.claimWindowSeconds, claimed: claimed)
            if next == .stopping || next == .finalizing { claimed = true }
            if next != phase {
                meetingAudioLog.notice("glasses stop: \(sessionId, privacy: .public) \(String(describing: next), privacy: .public)")
            }
            phase = next
            glassesMeetingStop = G2MeetingStopProgress(sessionId: sessionId, phase: next)
        }
        if case .saved = phase { await refresh(quiet: true) }
    }

    func saveAllStranded() {
        guard !busy, !orphanBusy else { return }
        orphanBusy = true
        Task {
            defer { orphanBusy = false }
            do {
                let response = try await helper.run(["meeting-stranded-save-all"])
                notice = response.message
                await loadOrphans(quiet: true)
                await refresh(quiet: true)
            } catch {
                self.error = error.localizedDescription
                await loadOrphans(quiet: true)
            }
        }
    }

    func setIdleMetalHqEnabled(_ enabled: Bool) {
        perform("set-idle-metal-hq", arguments: [enabled ? "on" : "off"])
    }

    func setAdaptiveAudioCleanupEnabled(_ enabled: Bool) {
        perform("set-adaptive-audio-cleanup", arguments: [enabled ? "on" : "off"])
    }

    func runGuidedSetup(tier: String) {
        let normalized = tier.lowercased() == "max" ? "max" : "balanced"
        // Onboarding P1: a fresh Mac has no npx in Terminal (Node ships only inside COS Control). Use the helper's
        // command, which names COS Control's own npx by path; bare npx is the last resort.
        let command = setupGuide.voice?.terminalCommand[normalized]
            ?? "npx --yes @gotcos/glasses-server@latest --setup-transcription --transcription-tier \(normalized) --prepare-only"
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\" to do script \"\(escaped)\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
        notice = "\(normalized == "max" ? "Max" : "Balanced") setup opened in Terminal. When provisioning finishes, install or update the server if needed, then Apply that tier so Control can restart and verify it transactionally."
    }

    /// Persist and re-register in one step, so the setting and the live chord never disagree.
    func setActivityHotKey(_ combo: HotKeyCombo?) {
        guard combo.map({ !dictation.uses($0) }) ?? true else {
            error = "That shortcut is used for dictation. Choose a different Activity shortcut."; return
        }
        activityHotKey = combo
        HotKeyCombo.save(combo)
        HotKeyCenter.shared.register(combo)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            self.error = "Launch at Login could not be changed: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private static func parseChecks(_ value: JSONValue?) -> [DoctorCheck] {
        value?.array?.compactMap { item in
            guard let object = item.object, let name = object["name"]?.string,
                  let state = object["state"]?.string, let detail = object["detail"]?.string else { return nil }
            return DoctorCheck(name: name, state: state, detail: detail)
        } ?? []
    }

    private static func parseMessages(_ value: JSONValue?) -> [GlassesTurn] {
        value?.array?.compactMap { item in
            guard let object = item.object else { return nil }
            return GlassesTurn(object)
        } ?? []
    }
    // MARK: - Speaker review

    /// Why the review list is empty.
    ///
    /// The old text said "N recent meeting(s) predate speaker review. Update the
    /// server to review new ones." That named the ONE action that cannot help.
    /// `skipped` counts rows the helper dropped for having no sessionId; it has
    /// nothing to do with the server version. Chelsie hit this on 2026-08-24
    /// while already running the latest server and spent hours on it.
    ///
    /// The real cause, for a new user, is that no voices are enrolled. With zero
    /// profiles the server's identifySpeaker finds no match and labels every
    /// segment `Ext`, so there is genuinely nothing to review. It cannot fix
    /// itself either: autoEnroll needs a match against an existing profile and
    /// explicitly skips `Ext`, so it can never create the first one.
    ///
    /// This asks the server for the enrolled count rather than reading
    /// `voiceDirectory`, which is loaded by a different subview and may never
    /// have run. Only on the empty path, so the normal case costs nothing. If
    /// the count cannot be established we say the honest thing instead of
    /// guessing — an unanswered probe is not evidence of zero.
    /// One sentence per class of skipped row, with the rows named. A meeting from
    /// Fireflies or Granola has no G2 audio and was never reviewable here; a G2
    /// recording with no session id was saved without its speaker sidecar, which
    /// is a fault to report, not a version to update. Names go in the message so
    /// the user can say which file rather than "3 recent meetings".
    static func skippedReviewSentence(skipped: Int, rows: [[String: JSONValue]]) -> String {
        let label: ([String: JSONValue]) -> String = { row in
            let title = row["title"]?.string ?? "Untitled meeting"
            let date = row["date"]?.string ?? ""
            return date.isEmpty ? "\"\(title)\"" : "\"\(title)\" (\(date))"
        }
        let g2 = rows.filter { $0["isG2"]?.bool == true }
        let other = rows.filter { $0["isG2"]?.bool != true }
        var parts: [String] = []
        if !other.isEmpty {
            let sources = Set(other.compactMap { $0["source"]?.string }.filter { !$0.isEmpty }).sorted().joined(separator: ", ")
            parts.append("\(other.count) came from \(sources.isEmpty ? "another source" : sources) and have no G2 audio to review")
        }
        if !g2.isEmpty {
            parts.append("\(g2.count) G2 recording\(g2.count == 1 ? "" : "s") \(g2.count == 1 ? "was" : "were") saved without a speaker sidecar, so identity review is not available: \(g2.map(label).joined(separator: "; ")). Send the meeting's filename and date to support; this is not a server version problem")
        }
        if parts.isEmpty { return "\(skipped) recent meeting(s) cannot be reviewed here. This is not a server version problem." }
        return "\(skipped) recent meeting(s) cannot be reviewed here: " + parts.joined(separator: "; ") + "."
    }

    private func emptyReviewReason(skipped: Int, skippedRows: [[String: JSONValue]] = []) async -> String? {
        var enrolled: Int? = nil
        if let r = try? await helper.run(["voice-directory"]),
           (r.details["state"]?.string ?? "ready") != "route_absent" {
            enrolled = (r.details["profiles"]?.array ?? []).count
        }

        if enrolled == 0 {
            return "No voices are enrolled yet, so every speaker is recorded as Ext and there is nothing to review. Name a held voice under Samples to review, or say \"enroll my voice\" on the glasses to record a 30-second sample."
        }
        if skipped > 0 {
            return Self.skippedReviewSentence(skipped: skipped, rows: skippedRows)
        }
        return nil
    }

    func loadReviewableMeetings() async {
        meetingsLoading = true
        defer { meetingsLoading = false }
        do {
            // Over-request: the helper drops rows without a sessionId, so asking for
                // 15 returned 10-12 depending on how much of the day was G2-captured.
                // Ask 30, show the first MEETING_LIST_VISIBLE survivors.
                let response = try await helper.run(["meetings", "--limit", "30"])
            reviewableMeetings = (response.details["meetings"]?.array ?? []).compactMap(ReviewableMeeting.init)
            persistSpeakerList { memory in
                memory.seedIfEmpty(reviewableMeetings.map(\.sessionId))
            }
            meetingsRefreshNeeded = false
            pendingNewMeetingCount = 0
            // A row without a sessionId is filtered out by the helper, because the
            // review is keyed on the session. Say so rather than showing an empty
            // list that looks like "no meetings".
            let skipped = response.details["skipped"]?.int ?? 0
            let skippedRows = (response.details["skippedRows"]?.array ?? []).compactMap { $0.object }
            reviewError = reviewableMeetings.isEmpty
                ? await emptyReviewReason(skipped: skipped, skippedRows: skippedRows)
                : nil
        } catch {
            reviewableMeetings = []
            reviewError = error.localizedDescription
        }
    }

    /// Quiet poll. Does not replace the list — that would shuffle while Miles
    /// is working a meeting. Sets the Refresh cue when new sessionIds appear.
    func peekReviewableMeetings() async {
        guard !meetingsLoading else { return }
        do {
            let response = try await helper.run(["meetings", "--limit", "30"])
            let ids = (response.details["meetings"]?.array ?? [])
                .compactMap(ReviewableMeeting.init)
                .map(\.sessionId)
            let loaded = Set(reviewableMeetings.map(\.sessionId))
            let incoming = ids.filter { !loaded.contains($0) }
            pendingNewMeetingCount = incoming.count
            meetingsRefreshNeeded = !incoming.isEmpty
        } catch {
            // A failed peek is not a list failure. Keep the last-good rows.
        }
    }

    func isNewReviewableMeeting(_ sessionId: String) -> Bool {
        speakerListMemory.isNew(sessionId)
    }

    /// NEW only for the Speakers inbox. Older library rows are not in the
    /// acknowledged baseline, so treating them as new would paint the calendar.
    func isInboxNew(_ sessionId: String) -> Bool {
        reviewableMeetings.contains { $0.sessionId == sessionId }
            && speakerListMemory.isNew(sessionId)
    }

    func voiceTag(for meeting: ReviewableMeeting) -> MeetingVoiceTag? {
        speakerListMemory.voiceTag(for: meeting)
    }

    func voiceTag(sessionId: String) -> MeetingVoiceTag? {
        if let meeting = reviewableMeetings.first(where: { $0.sessionId == sessionId }) {
            return voiceTag(for: meeting)
        }
        return speakerListMemory.voiceTag(sessionId: sessionId)
    }

    var rankedReviewableMeetings: [ReviewableMeeting] {
        speakerListMemory.ranked(reviewableMeetings)
    }

    var visibleReviewableMeetings: [ReviewableMeeting] {
        speakerListMemory.visible(
            reviewableMeetings,
            hideReviewed: hideReviewedMeetings,
            sort: meetingReviewSort
        )
    }

    func nextUnnamedMeeting(after sessionId: String) -> ReviewableMeeting? {
        speakerListMemory.nextUnnamed(after: sessionId, in: reviewableMeetings)
    }

    func setHideReviewed(_ hide: Bool) {
        hideReviewedMeetings = hide
        UserDefaults.standard.set(hide, forKey: Self.hideReviewedKey)
    }

    /// Display order only. `nextUnnamed` deliberately keeps using `ranked`, so
    /// re-sorting the list to browse by date never reshuffles the naming queue
    /// that Next unnamed walks.
    func setMeetingReviewSort(_ sort: MeetingReviewSort) {
        meetingReviewSort = sort
        UserDefaults.standard.set(sort.rawValue, forKey: Self.meetingSortKey)
    }

    private func persistSpeakerList(_ mutate: (inout SpeakerListMemory) -> Void) {
        var next = speakerListMemory
        mutate(&next)
        speakerListMemory = next
        next.save()
    }

    // MARK: Meeting library (Activity)

    @Published var libraryMeetings: [LibraryMeeting] = []
    @Published var libraryMonths: [String] = []
    @Published var libraryDays: [LibraryMeetingDay] = []
    @Published var libraryMonth = ControllerModel.currentMeetingMonth()
    @Published var libraryDay: String?
    @Published var libraryDomainFilter = "all"
    /// Shared across Meetings / Sessions / Memories / Threads lookup.
    @Published var searchRecency: SearchRecency = .newest
    @Published var libraryLoading = false
    @Published var libraryError: String?
    @Published var openLibraryRow: LibraryMeeting?
    @Published var libraryDetail: LibraryMeetingDetail?
    @Published var libraryDetailLoading = false
    @Published var libraryDetailError: String?
    @Published var libraryQuery = ""
    @Published var librarySearchHits: [LibrarySearchHit] = []
    @Published var librarySearching = false
    @Published var librarySearchError: String?
    @Published var librarySemanticAvailable = true
    @Published var librarySemanticReason: String?
    @Published var orphanCaptures: [OrphanCapture] = []
    @Published var strandedCaptures: [StrandedCapture] = []
    /// 0.5.227. Live meetings and whether their audio still reaches this Mac.
    @Published var meetingAudio: [MeetingAudioWatch] = []
    @Published var orphanBusy = false
    @Published var claudeSessions: [ClaudeSession] = []
    @Published var claudeSessionsEnabled = false
    @Published var claudeSessionsReason = ""
    @Published var claudeSessionsLoading = false
    @Published var claudeSessionsError: String?
    /// Read outcome is independent of retained rows: stale rows must never certify a complete Today summary.
    @Published var claudeSessionsReadState: ActivityHome.SourceState = .pending
    private var claudeSessionsReadGeneration = 0
    @Published var tasks: [TaskRow] = []
    /// Empty until the server answers. The Tasks picker falls back to whatever
    /// the user last saw rather than emptying itself against an older server.
    @Published var domainOptions: [DomainOption] = []
    @Published var tasksLoading = false
    @Published var tasksError: String?
    private var tasksLoadInFlight: Task<Void, Never>?
    private var tasksLoadGeneration = 0
    @Published var petEnabled = UserDefaults.standard.object(forKey: ControllerModel.petEnabledKey) as? Bool ?? true
    /// 0.5.234: how the Meetings tab draws a clock time. Twelve-hour by default.
    @Published var clockStyle = ClockStyle.load(UserDefaults.standard.string(forKey: ClockStyle.defaultsKey))
    /// Character dial, independent of petSize: pet size is the card, this is
    /// the figure inside it.
    @Published var petCharacterPercent = ControllerModel.loadPetCharacterPercent()
    /// Playback rate only. Sprite size, panel geometry, and authored frame
    /// intervals remain independent so this preference cannot distort a pack.
    @Published var petAnimationSpeedPercent = ControllerModel.loadPetAnimationSpeedPercent()
    /// Calm motion: the character rests through the escalation ladder while
    /// the ledger keeps reporting every count.
    @Published var petCalmMotion = UserDefaults.standard.bool(forKey: ControllerModel.petCalmMotionKey)
    /// No motion (0.5.238): the figure holds one frame and the pet's own
    /// animations stop, as under macOS Reduce Motion. See PetMotion.
    @Published var petNoMotion = UserDefaults.standard.bool(forKey: ControllerModel.petNoMotionKey)
    var petMotion: PetMotion { PetMotion.resolve(calm: petCalmMotion, still: petNoMotion) }
    @Published var petSize = PetSize.load(
        preset: UserDefaults.standard.string(forKey: ControllerModel.petSizeKey),
        pixels: UserDefaults.standard.object(forKey: ControllerModel.petSizePixelsKey) as? Int
    )
    @Published var petCustomSprite: NSImage?
    @Published var petSpriteKit = PetSpriteKit()
    /// 0.5.328 (Version 15): the pet window's backingScaleFactor. At 2 or more the pack's retina strips play (same size
    /// on screen, every 2x pixel drawn); below it the 1x strips. The presenter reports it whenever the window changes
    /// screen or backing; until then, the main screen's.
    private(set) var petDisplayScale: CGFloat = NSScreen.main?.backingScaleFactor ?? 1
    /// 0.5.329 memory gate: retina strips stay off. With the old state animating while the new one decodes, two cast
    /// states at 2x peaked at +589 MB over the bare app (bar: V14's +215 plus 150); 1x peaked at +225. Retina returns
    /// once casts load one variant at a time; until then this caps the art at 1x on every screen.
    static let petRetinaArtScaleCeiling: CGFloat = 1
    /// The scale the art is decoded for: the window's, capped by the ceiling above.
    var petArtScale: CGFloat { min(petDisplayScale, Self.petRetinaArtScaleCeiling) }

    /// Reloads the art only when the choice of strip set changes (1x on one side of 2, retina on the other).
    func setPetDisplayScale(_ scale: CGFloat) {
        guard scale.isFinite, scale > 0 else { return }
        let before = petArtScale >= 2
        petDisplayScale = scale
        if (petArtScale >= 2) != before { loadPetSprite() }
    }

    /// 0.5.329 memory gate: cast art is decoded for one state at a time, off the main thread, and the previous state's
    /// casts are released when the new state's land. Every cast decoded at once measured 798 MB at 2x (V14: 219 MB).
    private var petCastPoses: Set<PetSpritePose> = []
    private(set) var petRotationPose: PetSpritePose?
    private var petRotationLoad: Task<Void, Never>?
    private var petRotationGeneration = 0
    private var petRotationRetryAfter = 0.0
    /// The pose the sprite draws. It follows `petSpritePose`, except that a change to a cast state waits for that state's
    /// casts: the old state keeps animating until they are decoded (about 0.4 s at 1x, 1.8 s for swarm at 2x).
    @Published private(set) var petShownPose: PetSpritePose?
    var petDisplayPose: PetSpritePose { petShownPose ?? petSpritePose }

    /// Called whenever the pet may have changed pose. `synchronously` is for tests.
    func ensurePetRotation(for pose: PetSpritePose, synchronously: Bool = false) {
        let want: PetSpritePose? = petCastPoses.contains(pose) ? pose : nil
        let hasArt = petSpriteKit.rotations[pose] != nil
        guard PetRotationLoadPolicy.shouldRequest(wanted: want, requested: petRotationPose, hasArt: hasArt,
            loading: petRotationLoad != nil, retryAfter: petRotationRetryAfter, now: ProcessInfo.processInfo.systemUptime) else {
            if petShownPose != pose && (want == nil || hasArt) { petShownPose = pose }
            return
        }
        petRotationLoad?.cancel()
        petRotationGeneration += 1
        petRotationPose = want
        petRotationLoad = nil
        petRotationRetryAfter = 0
        guard let want else {
            // A state without casts shows at once and holds none.
            if !petSpriteKit.rotations.isEmpty { petSpriteKit.rotations = [:] }
            petShownPose = pose
            return
        }
        let directory = PetSpriteStore.supportDirectory()
        let scale = petArtScale
        if synchronously {
            petSpriteKit.rotations = [:]
            petSpriteKit.rotations = PetSpriteStore.loadRotations(in: directory, displayScale: scale, only: [want])
            if petSpriteKit.rotations[want] == nil { petRotationRetryAfter = ProcessInfo.processInfo.systemUptime + 5 }
            petShownPose = want
            return
        }
        let generation = petRotationGeneration
        petRotationLoad = Task.detached(priority: .userInitiated) { [weak self] in
            let loaded = PetRotationBox(PetSpriteStore.loadRotations(in: directory, displayScale: scale, only: [want]))
            await self?.applyPetRotation(loaded, pose: want, generation: generation)
        }
    }

    /// Lands a background decode only if the pet is still headed to that pose (no newer request since); the previous
    /// state's casts are released by this assignment, and the sprite switches state in the same update.
    private func applyPetRotation(_ loaded: PetRotationBox, pose: PetSpritePose, generation: Int) {
        guard !Task.isCancelled, petRotationGeneration == generation else { return }
        petRotationLoad = nil
        petRotationRetryAfter = loaded.value[pose] == nil ? ProcessInfo.processInfo.systemUptime + 5 : 0
        if loaded.value[pose] == nil {
            NSLog("COSControl pet rotation unavailable for %@; keeping fallback and retrying on a later refresh", pose.rawValue)
        }
        petSpriteKit.rotations = loaded.value
        petShownPose = pose
    }
    let petEncounterPlayback = PetEncounterPlayback()
    @Published var petFrameIntervals: [PetSpritePose: Double] = [:]
    private var petStateMap: [PetSpritePose: (file: String, frames: Int)] = [:]
    @Published var petRenderScales: [PetSpritePose: CGFloat] = [:]
    @Published var petCompleting = false
    private var petCompletionTask: Task<Void, Never>?
    @Published var petSessions: [ClaudeSession] = []
    /// Kept rows stay visible after a failed read, but cannot certify Today's current count.
    @Published var petSessionsReadState: ActivityHome.SourceState = .pending
    /// Unfiltered snapshot. `dismissPetSession` re-applies from THIS, because
    /// re-applying from `petSessions` would prune against a list the dismissed
    /// row is already missing from and hand it straight back.
    private var petSessionsRaw: [ClaudeSession] = []
    @Published var petDismissals = PetDismissals()
    /// Finished sessions, D2: a completion now outlives its 2-second flash.
    @Published var petCompletions: [PetCompletion] = []
    /// 0.5.229. Today's finished scheduled job runs, for the Sessions tab.
    @Published var scheduledJobRuns: [ScheduledJobRun] = []
    @Published var petCompletionsExpanded = false
    /// Which list a double-tap on the figure reopens. The gesture is a toggle,
    /// so closing from DONE must reopen DONE — snapping back to RUNNING loses
    /// the place the user was actually in.
    @Published var petLastOpenList: PetListTab = .running
    /// Baseline for the per-id completion diff. ONLY the authoritative poll
    /// writes it; dismiss/restore replays must not shift the baseline or a
    /// finish landing between replays would emit twice or never.
    private var lastAuthoritativeRaw: [ClaudeSession]?
    @Published var petExpanded = false
    /// Hover reveal for the ledger design. Lives on the MODEL, not view
    /// @State, so hit-testing and the crossfade survive the presenter's
    /// rootView reassignments (view identity churn on every poll). Hover
    /// changes no layout — the pills cross-fade inside the bar's fixed slot —
    /// so no panel refit hangs off this flag. Written ONLY by setPetHover
    /// (and the pet-disable reset).
    @Published var petHoverRevealed = false
    private var petHoverTask: Task<Void, Never>?

    /// Asymmetric hover intent, mirroring the approved prototype: a beat
    /// before expanding so a cursor skimming across the pet triggers nothing,
    /// and a longer grace before collapsing so wobbling off the edge does not
    /// flicker. Values are the CSS prototype's, verified by measurement.
    static let petHoverExpandDelay: TimeInterval = 0.12
    static let petHoverCollapseDelay: TimeInterval = 0.40

    func setPetHover(_ inside: Bool) {
        petHoverTask?.cancel()
        if inside == petHoverRevealed { return }
        let delay = inside ? Self.petHoverExpandDelay : Self.petHoverCollapseDelay
        petHoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.petHoverRevealed = inside
        }
    }
    @Published var petFocusID: String?
    /// Reveal/jump copy when Activity and the menu extra are both closed.
    ///
    /// Expires on its own. `petSpritePose` treats a non-empty notice as the
    /// attention state, and attention outranks every escalation pose, so a
    /// notice that never cleared pinned the pet in "alert, blade ignited"
    /// after a single failed jump — and the bubble carries no dismiss control.
    @Published var petNotice: String? { didSet { schedulePetNoticeExpiry() } }
    private var petNoticeTask: Task<Void, Never>?
    /// Success/partial-success line for the terminal jump. Rendered in the same
    /// bubble slot as petNotice but NEVER feeds the attention pose — a success
    /// message through petNotice would ignite the blade for 12s and suppress a
    /// concurrent completion .done.
    @Published var petTerminalHint: String?
    private var petTerminalHintTask: Task<Void, Never>?
    // ── Pet composer (0.5.234) ──────────────────────────────────────
    //
    // A message typed in the pet and sent into ONE live session, over the same
    // binding routes the Sessions pane and the glasses' Continue ride. The pet
    // keeps its own small state rather than borrowing the pane's: the pane's
    // state is keyed to `openClaudeRow`, and the pet targets a session that is
    // usually NOT open in Control.
    /// The session the pet composer is aimed at; nil closes the card.
    @Published var petComposeTarget: ClaudeSession?
    @Published var petComposeDraft = ""
    @Published var petSendPhase: PetSendPhase = .idle
    /// The message as it left the field: it rises out of the field into a chip
    /// the moment Send is pressed, so the field is empty while the turn is in
    /// flight and the chip is what the acceptance lands on. A refusal puts the
    /// text back in the field to fix and resend.
    @Published var petSentText: String?
    /// One line from the attachability probe that a send should know before it
    /// goes (another app holds the thread). Never a gate — the user picked the row.
    @Published var petComposeHint: String?
    private var petSendTask: Task<Void, Never>?
    private var petComposeProbeTask: Task<Void, Never>?
    /// The probe said the thread is busy for a reason that clears on its own
    /// (`native_thread_working`, `native_target_busy`). A send then goes to the
    /// server's queue first, where the lens has always sent it, instead of
    /// attaching into a refusal. Nil when the thread was free at probe time.
    private var petComposeParkReason: String?
    private var petComposeCloseTask: Task<Void, Never>?
    /// Bindings by `provider:sessionId`, shared with the Sessions pane. Attaching
    /// twice to one thread is refused as `target_busy` against our OWN binding —
    /// a self-inflicted 30-minute dead end — so both paths read this before
    /// they attach and both drop it when the server says the binding is gone.
    private var sessionBindings: [String: SessionChatBinding] = [:]
    // ── Queued turns (0.5.235) ─────────────────────────────────────
    /// What is parked behind the pet composer's target and behind the open
    /// session, from the server's queued-turns list. Loaded when a surface
    /// opens, after a park, after a cancel, and whenever the row's queued count
    /// moves; refreshed every 15 s while a surface shows a non-empty list.
    @Published var petQueuedTurns: [QueuedSessionTurn] = []
    @Published var chatQueuedTurns: [QueuedSessionTurn] = []
    /// A cancel's one-line result on the surface that asked for it.
    @Published var petQueueNote: String?
    @Published var chatQueueNote: String?
    private var petQueueTask: Task<Void, Never>?
    private var chatQueueTask: Task<Void, Never>?
    private var petQueueTicker: Task<Void, Never>?
    private var chatQueueTicker: Task<Void, Never>?
    /// The full text of every turn THIS Mac parked, by clientTurnId, so the
    /// list can show what was said rather than the server's 80-character head.
    /// Pruned to the ids the server still lists on every load.
    private var queuedPromptLedger: [String: String] = ControllerModel.loadQueuedPromptLedger()
    // ── Queued turns: expand and edit (0.5.236) ─────────────────────
    /// The card row opened to its full text; one at a time, tap to toggle.
    @Published var petExpandedTurnID: String?
    /// A waiting turn whose text is in the composer field. Return replaces it:
    /// cancel, then park the new text (or send it, if the thread freed).
    @Published var petEditingTurn: QueuedSessionTurn?
    @Published var chatEditingTurn: QueuedSessionTurn?
    /// What was in the field before Edit borrowed it; Escape puts it back.
    private var petDraftBeforeEdit = ""
    private var chatDraftBeforeEdit = ""
    private static let queuedPromptLedgerKey = "cos.sessionQueuedPrompts"

    private func postPetTerminalHint(_ text: String) {
        petTerminalHint = text
        petTerminalHintTask?.cancel()
        petTerminalHintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.petTerminalHint = nil
        }
    }
    @Published var openPetsRows: [OpenPetsCatalogRow] = []
    @Published var openPetsLoading = false
    @Published var openPetsUnavailable = false
    @Published var openPetsStale = false
    @Published var openPetsThumbs: [String: NSImage] = [:]
    /// Waveform on the pet opens this session inside Activity. Consumed by
    /// `applyLaunchSection` the same way chips consume `activityOpenSection`.
    @Published var activityOpenSessionID: String?
    @Published var sessionClock: SessionClock = .updated
    @Published var sessionListDropped = SessionListDropped()
    @Published var sessionQuery = ""
    @Published var sessionSearchHits: [SessionSearchHit] = []
    @Published var sessionSearching = false
    @Published var sessionSearchError: String?
    @Published var sessionSemanticAvailable = true
    @Published var sessionSemanticReason: String?
    @Published var openClaudeRow: ClaudeSession?
    @Published var platformOpenSessionID: String?
    @Published var platformOpenNotice: String?
    @Published var platformOpening = false
    /// The last platform open ended with something the person has to read (a refusal, an app that did not open the session). A good Codex open
    /// sets `petNotice` too ("Asked Codex to open this session"), so the notice alone cannot say.
    @Published var platformOpenFailed = false
    private var petRevealSucceeded = false
    @Published var claudeSessionDetail: ClaudeSessionDetail?
    @Published var claudeSessionDetailLoading = false
    /// 0.5.233: the Claude Code hooks install state as the server reports it. Five
    /// states: installed, drift, missing (show Install), route_absent (a server before
    /// 6.48.0: say update, never "not installed"), unreachable (no banner).
    @Published var sessionHooksState: String = "unreachable"
    @Published var sessionHooksInstalling = false
    @Published var sessionHooksNote: String? = nil
    private var sessionHooksCheckedAt: Date = .distantPast

    func refreshSessionHooksStatus(force: Bool = false) async {
        if !force, Date().timeIntervalSince(sessionHooksCheckedAt) < 60 { return }
        sessionHooksCheckedAt = Date()
        guard let response = try? await helper.run(["session-hooks-status"], timeout: 15) else {
            sessionHooksState = "unreachable"; return
        }
        sessionHooksState = response.details["state"]?.string ?? "unreachable"
    }

    func installSessionHooks() {
        guard !sessionHooksInstalling else { return }
        sessionHooksInstalling = true
        sessionHooksNote = nil
        Task { [weak self] in
            defer { self?.sessionHooksInstalling = false }
            do {
                let response = try await self?.helper.run(["session-hooks-install"], timeout: 40)
                self?.sessionHooksState = response?.details["state"]?.string ?? "installed"
                self?.sessionHooksNote = "Hooks installed. Open tabs report from their next event; Claude may show a one-time \"hooks modified externally\" notice."
            } catch {
                self?.sessionHooksNote = error.localizedDescription
            }
        }
    }

    /// 0.5.233: what the open session is doing right now, from the server's stream.
    /// nil until the first frame; `fallbackReason` set when the stream is not available
    /// (an older server, `stream_capacity`, a dead socket) and the polled turns stand.
    @Published var sessionFeed: SessionLiveFeed?
    @Published var claudeSessionDetailError: String?
    // ── Session Chat (0.5.75) ──
    @Published var chatDraft = "" {
        // Any edit that is not the placed words ends the block on Return (0.5.362).
        didSet { chatPrefill.draftChanged(chatDraft) }
    }
    /// Words ⌘K's "Continue in" placed in the composer. While they stand, Return in the composer sends nothing.
    @Published var chatPrefill = SetupAssistant.Center.Prefill()
    @Published var chatMessages: [SessionChatMessage] = []
    @Published var chatBinding: SessionChatBinding?
    @Published var chatVerdict: SessionChatVerdict?
    private var chatDraftAskID: String?
    @Published var chatRefusal: String?
    /// Control-owned second line for refusals whose server copy names an
    /// action Control does not have (detach, fork). Never replaces the copy.
    @Published var chatSupplement: String?
    @Published var chatSending = false
    @Published var chatPolling = false
    /// Set only by a native_thread_changed refusal; enables Continue Anyway.
    @Published var chatChangedRevision: String?
    /// Pending caution confirm: the verdict was attachable with ownerCount>0.
    @Published var chatCautionPending = false
    @Published var chatRetryAvailable = false
    /// True when the rendered refusal copy recommends forking — the button
    /// appears exactly where the instruction does.
    @Published var chatForkAvailable = false
    @Published var chatForking = false
    /// 0.5.238: the probe saw the thread mid-turn (a queueable reason). The pane
    /// shows this line instead of a refusal, and Send parks the message on the
    /// server queue, the way the pet and the lens already do.
    @Published var chatParkHint: String?
    private var chatParkReason: String?
    /// The reason the last attach refused with, so a send can park after it.
    private var lastAttachRefusalReason: String?
    private var chatForkOperation = UUID()
    private var chatPendingTurn: SessionChatPendingTurn?
    private var chatPollTask: Task<Void, Never>?
    private var chatDidReattach = false
    private var libraryLoadID = UUID()
    private var librarySearchID = UUID()
    private var sessionSearchID = UUID()
    private var libraryDayAutoApplied = false

    var isLibraryQueryActive: Bool {
        libraryQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    var visibleLibrarySearchHits: [LibrarySearchHit] {
        SearchRecency.sorted(
            librarySearchHits,
            recency: searchRecency,
            date: { $0.meeting.recencyDate },
            score: { $0.score }
        )
    }

    var visibleSessionSearchHits: [SessionSearchHit] {
        SearchRecency.sorted(
            sessionSearchHits,
            recency: searchRecency,
            date: { $0.session.updatedDate ?? $0.session.createdDate },
            score: { $0.score }
        )
    }

    var visibleMemorySearchHits: [ContextSearchHit] {
        SearchRecency.sorted(
            memorySearchHits,
            recency: searchRecency,
            date: { SearchRecency.parseStamp($0.record.createdAt) },
            score: { $0.score }
        )
    }

    var visibleThreadSearchHits: [ContextSearchHit] {
        SearchRecency.sorted(
            threadSearchHits,
            recency: searchRecency,
            date: { SearchRecency.parseStamp($0.record.createdAt) },
            score: { $0.score }
        )
    }

    func scheduleLibrarySearch() {
        librarySearchTask?.cancel()
        let trimmed = libraryQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 2 {
            librarySearchHits = []
            librarySearchError = nil
            librarySearching = false
            librarySemanticReason = nil
            return
        }
        let id = UUID()
        librarySearchID = id
        librarySearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, self?.librarySearchID == id else { return }
            await self?.runLibrarySearch(trimmed, id: id)
        }
    }

    private func runLibrarySearch(_ query: String, id: UUID) async {
        librarySearching = true
        defer { if librarySearchID == id { librarySearching = false } }
        do {
            var args = ["meetings-library-search", "--query", query, "--limit", "20"]
            if libraryDomainFilter != "all" { args += ["--domain", libraryDomainFilter] }
            let response = try await helper.run(args)
            guard librarySearchID == id else { return }
            librarySearchHits = (response.details["hits"]?.array ?? []).compactMap(LibrarySearchHit.init)
            librarySemanticAvailable = response.details["semanticAvailable"]?.bool ?? false
            let reason = response.details["semanticReason"]?.string ?? ""
            librarySemanticReason = reason.isEmpty ? nil : reason
            librarySearchError = nil
        } catch is CancellationError {
            return
        } catch {
            guard librarySearchID == id else { return }
            librarySearchHits = []
            librarySearchError = error.localizedDescription
        }
    }

    var libraryRouteActive: Bool {
        openLibraryRow != nil || libraryDetail != nil || libraryDetailLoading || libraryDetailError != nil
    }

    // MARK: - Import and merge meetings (server 6.47.0, WS6)
    //
    // EVERY FIELD BELOW HAS A WRITER, and a run.sh pin counts them. 0.5.229's
    // `state.taskLensStage` on the glasses was read in four places and assigned
    // nowhere, so a whole three-stage board rendered one stage forever; a
    // @Published var with no assignment site is a feature that does not exist.

    /// True while the Import meetings pane should be the Meetings route.
    /// Written by `openMeetingImport()` / `closeMeetingImport()`, and by nothing else.
    @Published var meetingImportOpen = false
    @Published var meetingImport = MeetingImportState()
    @Published var meetingImportLoading = false
    @Published var meetingImportError: String?
    @Published var firefliesKey = FirefliesKeyState()
    @Published var firefliesKeyBusy = false
    /// What the last key check or save said, shown on the card rather than as a dialog.
    @Published var firefliesKeyNote: String?
    @Published var meetingRecorders: [MeetingRecorder] = []
    /// The window the next Import now uses. 7, 30 or 90, the only ones the server takes.
    @Published var meetingImportWindow = 30

    /// True while the Dictionary pane (0.5.309, mock 07) should be the Meetings route.
    /// Written by `openDictionary()` / `closeDictionary()`, and by nothing else.
    @Published var dictionaryOpen = false
    /// True while the Dictation history pane (0.5.312) should be the Meetings route.
    /// Written by `openDictationHistory()` / `closeDictationHistory()`, and by nothing else.
    @Published var dictationHistoryOpen = false
    /// 0.5.330: Activity → Dictation → Settings, written only by openDictationSettings and closeDictationSettings.
    @Published var dictationSettingsOpen = false
    /// 0.5.371: Activity → Messages → the pinned COS chat. Written by `openDropItChat()` / `closeDropItChat()`, and by nothing else.
    @Published private(set) var dropItChatOpen = false
    /// 0.5.371: the chat's History. Written by `openDropItHistory()` / `closeDropItHistory()`, and by nothing else.
    @Published private(set) var dropItHistoryOpen = false
    /// 0.5.327: which cue review view is the Memories route (CueReviewPane), or nil while the Memories page shows.
    /// Written by `openCueReview(_:)` / `closeCueReview()`, and by nothing else.
    @Published private(set) var cueReview: CueVerdicts.Review?

    /// True while the Suggested merges pane should be the Meetings route.
    @Published var meetingSuggestionsOpen = false
    @Published var meetingSuggestions: [MeetingSuggestion] = []
    /// `ready`, `route_absent` or `refused`. Nil until the first load, so the
    /// pane can tell "not asked yet" from "asked, and there is nothing".
    @Published var meetingSuggestionsState: String?
    @Published var meetingSuggestionsLoading = false
    @Published var meetingSuggestionsError: String?
    /// The suggestion whose answer is in flight, so one row at a time is busy.
    @Published var decidingSuggestion: String?

    @Published var meetingEngineStatus = MeetingEngineStatus()
    @Published var meetingEngineBusy = false
    @Published var meetingEngineError: String?
    /// The mode change awaiting confirmation, or nil. The sheet reads THIS rather
    /// than the picker, so dismissing the sheet cannot leave a half-applied switch.
    @Published var pendingEngineMode: MeetingEngineMode?

    @Published var mergeActions: [MergeAction] = []
    @Published var mergeActionsLoading = false
    @Published var mergeActionsError: String?
    /// The dry run an Undo is showing. Applying requires its `previewHash`.
    @Published var mergeRevertPreview: MergeRevertPreview?
    @Published var mergeRevertBusy = false
    @Published var mergeRevertNote: String?

    /// Mounted when the Import meetings pane is open, or loading, or failed.
    /// INCLUDES THE ERROR CASE on purpose: a failed load has to be visible in
    /// place rather than looking like a click that did nothing.
    var meetingImportRouteActive: Bool {
        meetingImportOpen || (meetingImportLoading && meetingImportError == nil) || meetingImportError != nil
    }

    /// Mounted while the Dictionary pane is open. Its load errors show inside the pane, so the flag alone is the route.
    var dictionaryRouteActive: Bool {
        dictionaryOpen
    }

    /// Mounted when the Suggested merges pane is open, or loading, or failed.
    var meetingSuggestionsRouteActive: Bool {
        meetingSuggestionsOpen || meetingSuggestionsLoading || meetingSuggestionsError != nil
    }

    /// The suggestions the pane lists: open ones, newest first.
    var pendingMeetingSuggestions: [MeetingSuggestion] {
        meetingSuggestions.filter(\.isOpen).sorted { $0.at > $1.at }
    }

    /// Advise mode splits the list in two: what COS would have merged on its own,
    /// and what it is unsure about. They ask for different things from a reader.
    var wouldMergeSuggestions: [MeetingSuggestion] {
        pendingMeetingSuggestions.filter(\.isWouldMerge)
    }

    var undecidedSuggestions: [MeetingSuggestion] {
        pendingMeetingSuggestions.filter { !$0.isWouldMerge }
    }

    /// The action behind an open merged or split record, when COS made it.
    func mergeAction(for row: LibraryMeeting?) -> MergeAction? {
        guard let id = row?.actionId, !id.isEmpty else { return nil }
        return mergeActions.first { $0.id == id }
    }

    func openMeetingImport() {
        closeLiveTranscript()
        meetingSuggestionsOpen = false
        dictionaryOpen = false
        dictationHistoryOpen = false
        dictationSettingsOpen = false
        closeLibraryDetail()
        meetingImportOpen = true
        meetingImportError = nil
        Task { await loadMeetingImport() }
    }

    func closeMeetingImport() {
        meetingImportOpen = false
        meetingImportError = nil
        firefliesKeyNote = nil
    }

    func openMeetingSuggestions() {
        closeLiveTranscript()
        meetingImportOpen = false
        dictionaryOpen = false
        dictationHistoryOpen = false
        dictationSettingsOpen = false
        closeLibraryDetail()
        meetingSuggestionsOpen = true
        meetingSuggestionsError = nil
        Task { await loadMeetingSuggestions() }
    }

    func closeMeetingSuggestions() {
        meetingSuggestionsOpen = false
        meetingSuggestionsError = nil
        decidingSuggestion = nil
    }

    /// COS Activity → Meetings → Dictionary. The opener fires the load, so the pane never guesses whether it was asked.
    func openDictionary() {
        closeLiveTranscript()
        meetingImportOpen = false
        meetingSuggestionsOpen = false
        dictationHistoryOpen = false
        dictationSettingsOpen = false
        closeLibraryDetail()
        dictionaryOpen = true
        Task { await dictionary.load() }
    }

    func closeDictionary() {
        dictionaryOpen = false
    }

    /// Mounted while the Dictation history pane is open. The history is in memory already, so there is nothing to load.
    var dictationHistoryRouteActive: Bool {
        dictationHistoryOpen
    }

    /// COS Activity → Meetings → Dictation history (0.5.312): every dictation kept on this Mac, by day, searchable.
    func openDictationHistory() {
        closeLiveTranscript()
        meetingImportOpen = false
        meetingSuggestionsOpen = false
        dictionaryOpen = false
        dictationSettingsOpen = false
        closeLibraryDetail()
        dictationHistoryOpen = true
    }

    func closeDictationHistory() {
        dictationHistoryOpen = false
    }

    /// 0.5.330 (Miles 2026-10-19): every dictation setting inside the Dictation tab. The same MacDictationSettings the
    /// menu-bar panel shows, mounted on this flag; Back closes it.
    var dictationSettingsRouteActive: Bool {
        dictationSettingsOpen
    }

    func openDictationSettings() {
        closeLiveTranscript()
        meetingImportOpen = false
        meetingSuggestionsOpen = false
        dictionaryOpen = false
        dictationHistoryOpen = false
        closeLibraryDetail()
        dictationSettingsOpen = true
    }

    func closeDictationSettings() {
        dictationSettingsOpen = false
    }

    /// 0.5.371: the pinned COS chat is the Messages route. Mounted only while the server has Drop it on.
    var dropItChatRouteActive: Bool {
        dropItChatOpen && status.dropIt.available
    }

    /// 0.5.371: History is the Messages route, one rung above the chat (its Back lands on the chat).
    var dropItHistoryRouteActive: Bool {
        dropItHistoryOpen && status.dropIt.available
    }

    func openDropItChat() {
        guard status.dropIt.available else { return }
        closeMediaPreview()
        closeArchiveDay()
        closeArchiveChat()
        dropItHistoryOpen = false
        dropItChatOpen = true
    }

    /// 0.5.372: a COS chat banner or reminder was clicked.
    func openDropItFromNotice() {
        guard status.dropIt.available else { openActivity?(nil); return }
        openDropItChat()
        openActivity?(.messages)
    }

    func closeDropItChat() {
        dropItHistoryOpen = false
        dropItChatOpen = false
    }

    func openDropItHistory() {
        guard status.dropIt.available else { return }
        closeMediaPreview()
        dropItChatOpen = true
        dropItHistoryOpen = true
    }

    func closeDropItHistory() {
        dropItHistoryOpen = false
    }

    /// Settings, Work chat, Drop it (DI-01): PUT /api/drops/settings, then the capability follows the server's answer at once
    /// (the next status read confirms it). Turning it off closes the chat.
    func setDropItEnabled(_ on: Bool) async {
        guard let now = await dropIt.setEnabled(on) else { return }
        status.dropIt.enabled = now
        if !now { closeDropItChat() }
    }

    /// 0.5.387 (audit A3): the Dictation menu's Settings… opens the Settings hub's Dictation page, the place a search for
    /// dictation lands. With classic Settings on it keeps its old route, the Dictation tab's own settings pane.
    func openDictationSettingsFromMenu() {
        if let target = SettingsHub.dictationMenuTarget(classic: UserDefaults.standard.bool(forKey: SettingsHub.classicKey)),
           let open = showSettingsAt {
            open(target)
        } else {
            openDictationSettingsInActivity()
        }
    }

    /// From anywhere (a pane's "Dictation settings" button): Activity opens on Dictation, then Settings.
    func openDictationSettingsInActivity() {
        activityOpenDictationSettings = true
        openActivity?(.dictation)
    }

    /// Mounted while a cue review view is open. Its load errors show inside the pane, so the flag alone is the route.
    var cueReviewRouteActive: Bool {
        cueReview != nil
    }

    /// COS Activity → Memories → Cues to rate or Rated cues (0.5.327): from the Memories page's two entries, the
    /// fallback pane's button, and the pane's own rail. The pane loads what its view shows when it appears.
    func openCueReview(_ view: CueVerdicts.Review) {
        cueReview = view
    }

    func closeCueReview() {
        cueReview = nil
    }

    /// From the pet's "All dictations" and Dictation → History…: Activity opens on Meetings, then the pane.
    func openDictationHistoryInActivity() {
        activityOpenDictationHistory = true
        openActivity?(.dictation)
    }

    /// 0.5.318: Activity → Dictation, to review what Learn from my edits suggested.
    func openDictationInActivity() {
        openActivity?(.dictation)
    }

    /// 0.5.317: Install Parakeet from anywhere (Settings, the menu bar panel, a dictation card, the setup guide's engine
    /// step). One store, so its progress and Cancel show in every place at once. It reads the settings first when no
    /// place has yet; the store refuses while a recording is live and checks free disk before anything downloads.
    func installParakeet() {
        let run = TranscriptionSettingsCard.run(self)
        Task {
            if !transcriptionSettings.visible { await transcriptionSettings.load(run) }
            await transcriptionSettings.install(run, recording: recordingCount > 0)
        }
    }

    /// 0.5.317: the Dictation engine set to Whisper (a card's Use Whisper). True when the server took it.
    func useWhisperForDictation() async -> Bool {
        let run = TranscriptionSettingsCard.run(self)
        if !transcriptionSettings.visible { await transcriptionSettings.load(run) }
        await transcriptionSettings.set("dictation", .string("whisper"), run: run)
        return transcriptionSettings.settings?.dictation?.selected == "whisper"
    }

    /// 0.5.317: About COS Control, whose credits (Resources/Credits.html) name FluidAudio and the Parakeet Ultra model.
    func openLicenses() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    /// From the pet's Fix a word: Activity opens on Meetings, then ActivityWindow.applyLaunchSection opens the pane.
    func openDictionaryInActivity() {
        activityOpenDictionary = true
        openActivity?(.dictation)
    }

    /// Everything the Import card needs: which recorders are on this Mac, the key,
    /// the importer, and the engine's mode.
    func loadMeetingImport() async {
        meetingImportLoading = true
        defer { meetingImportLoading = false }
        await loadMeetingRecorders()
        await loadFirefliesKey()
        do {
            let response = try await helper.run(["meeting-import-status"], timeout: 40)
            meetingImport = MeetingImportState(response.details)
            meetingImportWindow = meetingImport.windowDays
            meetingImportError = nil
        } catch {
            meetingImportError = error.localizedDescription
        }
        await loadMeetingEngineStatus()
    }

    func loadMeetingRecorders() async {
        do {
            let response = try await helper.run(["meeting-recorders-detect"], timeout: 15)
            meetingRecorders = (response.details["recorders"]?.array ?? []).compactMap(MeetingRecorder.init)
        } catch {
            // A failed LaunchServices lookup is not worth an error banner: the card
            // simply does not claim anything about what is installed.
            meetingRecorders = []
        }
    }

    func loadFirefliesKey() async {
        do {
            let response = try await helper.run(["fireflies-key-status"], timeout: 25)
            firefliesKey = FirefliesKeyState(response.details)
        } catch {
            firefliesKey = FirefliesKeyState()
            meetingImportError = error.localizedDescription
        }
    }

    /// Store a key. IT GOES OVER STDIN, never as an argument: `ps` shows every
    /// argument of every process on this Mac to every user on it.
    func saveFirefliesKey(_ key: String) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else {
            firefliesKeyNote = "That does not look like a Fireflies API key."
            return
        }
        firefliesKeyBusy = true
        defer { firefliesKeyBusy = false }
        do {
            let response = try await helper.run(["fireflies-key-set"], timeout: 60, stdinData: Data(trimmed.utf8))
            firefliesKeyNote = response.message
            await loadFirefliesKey()
            await loadMeetingImportStatusOnly()
        } catch {
            firefliesKeyNote = error.localizedDescription
        }
    }

    func checkFirefliesKey() async {
        firefliesKeyBusy = true
        defer { firefliesKeyBusy = false }
        do {
            let response = try await helper.run(["fireflies-key-check"], timeout: 60)
            firefliesKeyNote = response.message
            await loadFirefliesKey()
        } catch {
            firefliesKeyNote = error.localizedDescription
        }
    }

    func deleteFirefliesKey() async {
        firefliesKeyBusy = true
        defer { firefliesKeyBusy = false }
        do {
            let response = try await helper.run(["fireflies-key-delete"], timeout: 25)
            firefliesKeyNote = response.message
            await loadFirefliesKey()
            await loadMeetingImportStatusOnly()
        } catch {
            firefliesKeyNote = error.localizedDescription
        }
    }

    private func loadMeetingImportStatusOnly() async {
        do {
            let response = try await helper.run(["meeting-import-status"], timeout: 40)
            meetingImport = MeetingImportState(response.details)
            meetingImportError = nil
        } catch {
            meetingImportError = error.localizedDescription
        }
    }

    func runMeetingImport() async {
        meetingImportLoading = true
        defer { meetingImportLoading = false }
        do {
            let response = try await helper.run(
                ["meeting-import-run", "--window", String(meetingImportWindow)], timeout: 60)
            firefliesKeyNote = response.message
            meetingImportError = nil
        } catch {
            meetingImportError = error.localizedDescription
        }
        await loadMeetingImportStatusOnly()
    }

    func setMeetingImportSettings(keepImporting: Bool? = nil, planCap: String? = nil) async {
        var args = ["meeting-import-settings"]
        if let keepImporting { args += ["--keep-importing", keepImporting ? "true" : "false"] }
        if let planCap { args += ["--plan", planCap] }
        guard args.count > 1 else { return }
        do {
            let response = try await helper.run(args, timeout: 25)
            meetingImport = MeetingImportState(response.details)
            firefliesKeyNote = response.message
        } catch {
            meetingImportError = error.localizedDescription
        }
    }

    /// THE MODE IS READ FIRST, then the rows.
    ///
    /// Every label on this pane is chosen by the mode: "Merge" writes a record,
    /// "Looks right" remembers an answer. Loading the rows first and the status
    /// after meant one render with the rows on screen and no mode, which drew the
    /// imports surface on a pipeline Mac in advise mode.
    func loadMeetingSuggestions() async {
        meetingSuggestionsLoading = true
        defer { meetingSuggestionsLoading = false }
        await loadMeetingEngineStatus()
        do {
            let response = try await helper.run(["meeting-suggestions", "--state", "open"], timeout: 60)
            meetingSuggestions = (response.details["suggestions"]?.array ?? []).compactMap(MeetingSuggestion.init)
            meetingSuggestionsState = response.details["routeState"]?.string ?? "ready"
            meetingSuggestionsError = nil
        } catch {
            meetingSuggestions = []
            meetingSuggestionsState = nil
            meetingSuggestionsError = error.localizedDescription
        }
    }

    /// Answer one suggestion.
    ///
    /// THE VERB IS CHOSEN BY THE MODE, not by the button. In imports mode "yes"
    /// writes a merged record (accept); in advise mode the server may not write
    /// into the operations tree at all, so "yes" is remembered (confirm). One verb
    /// doing both would make an advise answer look like it did something.
    func decideSuggestion(_ suggestion: MeetingSuggestion, agree: Bool) async {
        let verb: String
        if !agree {
            verb = "meeting-suggestion-dismiss"
        } else {
            verb = meetingEngineStatus.mode == .imports ? "meeting-suggestion-accept" : "meeting-suggestion-confirm"
        }
        decidingSuggestion = suggestion.id
        defer { decidingSuggestion = nil }
        do {
            let response = try await helper.run([verb, "--id", suggestion.id], timeout: 120)
            let state = MergeRouteState(response.details["routeState"]?.string)
            if state == .refused || state == .routeAbsent {
                meetingSuggestionsError = response.message
            } else {
                meetingSuggestionsError = nil
            }
        } catch {
            meetingSuggestionsError = error.localizedDescription
        }
        await loadMeetingSuggestions()
        await loadMergeActions()
    }

    func loadMeetingEngineStatus() async {
        do {
            let response = try await helper.run(["meeting-engine-status"], timeout: 90)
            // A REFUSAL CARRIES NO MODE, so decoding it would read as imports —
            // and the row would tell a pipeline Mac that COS merges what it
            // imports. Keep the last known status and show why it is stale.
            if MergeRouteState(response.details["routeState"]?.string) == .refused {
                meetingEngineError = response.message
                return
            }
            meetingEngineStatus = MeetingEngineStatus(response.details)
            meetingEngineError = nil
        } catch {
            meetingEngineError = error.localizedDescription
        }
    }

    /// Arm the confirmation. The switch itself never happens from the picker.
    ///
    /// AN UNKNOWN MODE ARMS NOTHING. Switching away from a mode COS could not
    /// read is a change whose starting point nobody knows.
    func armEngineMode(_ mode: MeetingEngineMode) {
        guard let current = meetingEngineStatus.mode, mode != current, mode != .imports else { return }
        pendingEngineMode = mode
    }

    func cancelEngineMode() {
        pendingEngineMode = nil
    }

    func setEngineMode(_ mode: MeetingEngineMode) async {
        meetingEngineBusy = true
        defer { meetingEngineBusy = false }
        do {
            let response = try await helper.run(["meeting-engine-mode", "--mode", mode.rawValue], timeout: 45)
            let state = MergeRouteState(response.details["routeState"]?.string)
            meetingEngineError = (state == .refused || state == .routeAbsent) ? response.message : nil
        } catch {
            meetingEngineError = error.localizedDescription
        }
        await loadMeetingEngineStatus()
    }

    func loadMergeActions() async {
        mergeActionsLoading = true
        defer { mergeActionsLoading = false }
        do {
            let response = try await helper.run(["meeting-actions", "--limit", "100"], timeout: 40)
            mergeActions = (response.details["actions"]?.array ?? []).compactMap(MergeAction.init)
            mergeActionsError = nil
        } catch {
            mergeActionsError = error.localizedDescription
        }
    }

    /// One action by id, for a merge older than the list's 100-row window.
    ///
    /// The list is the cheap read and it is bounded. A detail whose action fell
    /// off the end of it rendered with no state line and no Undo, which reads as
    /// "COS did not make this" rather than "COS has not fetched it yet".
    func loadMergeAction(id: String) async {
        guard !id.isEmpty, !mergeActions.contains(where: { $0.id == id }) else { return }
        mergeActionsLoading = true
        defer { mergeActionsLoading = false }
        do {
            let response = try await helper.run(["meeting-action", "--id", id], timeout: 30)
            let state = MergeRouteState(response.details["routeState"]?.string)
            guard state == .ready, let action = MergeAction(response.details["action"]) else {
                mergeActionsError = state == .ready ? nil : response.message
                return
            }
            mergeActions.removeAll { $0.id == action.id }
            mergeActions.append(action)
            mergeActionsError = nil
        } catch {
            mergeActionsError = error.localizedDescription
        }
    }

    /// Whether "Undo all merges" has anything to act on.
    ///
    /// The engine's own counts first, because the action list is capped at 100
    /// rows and an install with more merges than that would otherwise lose the
    /// affordance exactly when it is most wanted.
    var canRevertAllMerges: Bool {
        guard !meetingEngineStatus.routeAbsent else { return false }
        return meetingEngineStatus.appliedMergeCount > 0
            || meetingEngineStatus.mergesRemainApplied
            || mergeActions.contains(where: \.isRevertible)
    }

    /// Step one of Undo all, from the engine status row. THE SAME TWO-CALL FLOW:
    /// the dry run names every record it would remove, and only that preview can
    /// be applied. Rollback tells a person to run this before downgrading, and
    /// 0.5.230 shipped the code path with no way to reach it.
    func previewRevertAllMerges() async {
        await previewMergeRevert(actionId: "")
    }

    /// Step one of Undo: ask for the dry run and SHOW it.
    ///
    /// Never merged with step two. The preview hash covers the outputs' current
    /// bytes, so a person confirms the thing they were shown or nothing at all.
    func previewMergeRevert(actionId: String) async {
        mergeRevertBusy = true
        defer { mergeRevertBusy = false }
        var args = actionId.isEmpty ? ["meeting-actions-revert-all"] : ["meeting-action-revert", "--id", actionId]
        args.append("--dry-run")
        do {
            let response = try await helper.run(args, timeout: 120)
            let state = MergeRouteState(response.details["routeState"]?.string)
            guard state == .preview || state == .ready,
                  let preview = MergeRevertPreview(response.details, actionId: actionId) else {
                mergeRevertNote = response.message
                mergeRevertPreview = nil
                return
            }
            mergeRevertPreview = preview
            mergeRevertNote = nil
        } catch {
            mergeRevertPreview = nil
            mergeRevertNote = error.localizedDescription
        }
    }

    func cancelMergeRevert() {
        mergeRevertPreview = nil
        mergeRevertNote = nil
    }

    /// Step two: apply the preview that is on screen.
    func applyMergeRevert() async {
        guard let preview = mergeRevertPreview else { return }
        mergeRevertBusy = true
        defer { mergeRevertBusy = false }
        var args = preview.isAll ? ["meeting-actions-revert-all"] : ["meeting-action-revert", "--id", preview.actionId]
        args += ["--preview-hash", preview.previewHash]
        do {
            let response = try await helper.run(args, timeout: 300)
            mergeRevertNote = response.message
            mergeRevertPreview = nil
        } catch {
            mergeRevertNote = error.localizedDescription
        }
        await loadMergeActions()
        await loadMeetingEngineStatus()
        if let row = openLibraryRow { openLibraryMeeting(row) }
        await loadLibraryMeetings()
    }

    /// Re-drive an action that failed, or an undo the server parked.
    ///
    /// THIS IS A ROUTE, NOT A RELOAD. 0.5.230 shipped a Retry that only refreshed
    /// the list, under a comment claiming the runner re-drove failed actions on
    /// its next pass. It did not: a merge that failed twice was terminal from the
    /// UI, and a deferred undo sat until the server restarted. `POST
    /// /api/meeting-actions/:id/retry` returns the action to ITS OWN direction's
    /// pending state, so a failed undo is queued as an undo, and it answers 409
    /// `apply_in_flight` while a run is going, which is a wait, not a failure.
    func retryMergeAction(_ action: MergeAction) async {
        mergeRevertBusy = true
        defer { mergeRevertBusy = false }
        do {
            let response = try await helper.run(["meeting-action-retry", "--id", action.id], timeout: 90)
            let state = MergeRouteState(response.details["routeState"]?.string)
            mergeRevertNote = response.message
            if state == .ready, let updated = MergeAction(response.details["action"]) {
                mergeActions.removeAll { $0.id == updated.id }
                mergeActions.append(updated)
            }
        } catch {
            mergeRevertNote = error.localizedDescription
        }
        await loadMergeActions()
        await loadMeetingEngineStatus()
    }

    func copyMergeDiagnostics(_ action: MergeAction) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(action.diagnostics, forType: .string)
        mergeRevertNote = "Diagnostics copied."
    }

    var visibleLibraryMeetings: [LibraryMeeting] {
        libraryMeetings.filter { meeting in
            if let libraryDay, meeting.date != libraryDay { return false }
            if libraryDomainFilter != "all", meeting.domain != libraryDomainFilter { return false }
            return true
        }
    }

    var libraryDomainOptions: [String] {
        ["all"] + Array(Set(libraryMeetings.map(\.domain).filter { !$0.isEmpty })).sorted()
    }

    var librarySearchDomainOptions: [String] {
        // Was a hardcoded ["quilt","sprocket_rocket","hermit_crabs","personal"].
        // The server's resolved list is the authority; meetings already on disk
        // are unioned in so a folder made by hand never becomes unsearchable.
        let known = domainOptions.map(\.name)
        let present = libraryMeetings.map(\.domain).filter { !$0.isEmpty }
        return ["all"] + Array(Set(known + present)).sorted()
    }

    /// Resolved domains. Fails SOFT on purpose: an older server has no
    /// /api/domains, and emptying the picker would take away the only way to
    /// file a task. Keeps the previous list and records nothing as an error.
    func loadDomains(force: Bool = false) async {
        if !force && !domainOptions.isEmpty { return }
        do {
            let response = try await helper.run(["domains"], timeout: 15)
            let parsed = (response.details["domains"]?.array ?? []).compactMap(DomainOption.init)
            if !parsed.isEmpty {
                domainOptions = parsed
                return
            }
        } catch {
            // /api/domains landed in server 6.44.2. Fall through rather than
            // surfacing an error: an empty picker is worse than a derived one.
        }
        if domainOptions.isEmpty { domainOptions = derivedDomainOptions() }
    }

    /// Fallback for a server without /api/domains.
    ///
    /// Derived from the board's own rows, which each carry their domain, so this
    /// needs no baked-in list — the previous picker hardcoded four names and a
    /// second install had nothing it could file against. If there are no rows
    /// either, the two generic defaults are all anyone can honestly offer.
    func derivedDomainOptions() -> [DomainOption] {
        let present = Array(Set(tasks.map(\.domain).filter { !$0.isEmpty })).sorted()
        let names = present.isEmpty ? ["personal", "business"] : present
        return names.compactMap { name in
            DomainOption(JSONValue.object([
                "name": .string(name),
                "label": .string(Self.humanDomainLabel(name)),
                "abbr": .string(Self.derivedDomainAbbr(name)),
            ]))
        }
    }

    /// Same derivation the server does, so the two agree when the route is absent.
    static func humanDomainLabel(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == "_" || $0 == "-" }).map(String.init)
        guard !words.isEmpty else { return name }
        return words.map { word in
            word == word.lowercased() ? word.prefix(1).uppercased() + word.dropFirst() : word
        }.joined(separator: " ")
    }

    static func derivedDomainAbbr(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == "_" || $0 == "-" })
        let initials = words.prefix(2).compactMap { $0.first }.map { String($0).uppercased() }
        return initials.isEmpty ? String(name.prefix(2)).uppercased() : initials.joined()
    }

    var recoverableOrphans: [OrphanCapture] {
        orphanCaptures.filter(\.recoverable)
    }

    func loadOrphans(quiet: Bool = true) async {
        do {
            let response = try await helper.run(["meeting-orphans"])
            orphanCaptures = (response.details["items"]?.array ?? []).compactMap(OrphanCapture.init)
            // 0.5.337 (loop audit W16): a capture discarded on this Mac never comes back as an unsaved row.
            strandedCaptures = StrandedCapture.shown((response.details["stranded"]?.array ?? []).compactMap(StrandedCapture.init),
                                                     discarded: macRecording.noMeetingCaptureIDs)
        } catch {
            if !quiet { self.error = error.localizedDescription }
            if status.unsavedCaptures == 0 {
                orphanCaptures = []
                strandedCaptures = []
            }
        }
    }

    // MARK: - Live meeting transcript (0.5.278)
    //
    // While a glasses meeting records, Meetings pins a "Live now" row and can open the transcript so far. The helper's
    // `live-transcript` reads the server's live session file (no stream); this polls it every 1.5 s, ONE read at a
    // time, only while the setting is on, a Meetings view is on screen and the server reports a live session (or one
    // that just ended still waits for its saved meeting). The setting off spawns no helper at all.
    //
    // SECRET BOUNDARY: transcript text goes from the helper's answer into `liveTranscriptFeeds` and the pane, and to
    // the clipboard on Copy. It never reaches a Logger, print, NSLog, `error`, `notice` or a report: a failure keeps
    // only a reason code (`liveTranscriptReason`).

    /// Every live session Control holds, by session id. The transcript stays after the file is gone, for Copy.
    @Published var liveTranscriptFeeds: [String: LiveTranscriptFeed] = [:]
    /// The live session files the last poll listed (a stat each).
    @Published var liveTranscriptFiles: [LiveTranscriptFileRow] = []
    /// The live transcript pane's route. Written by `openLiveTranscript` and `closeLiveTranscript` only.
    @Published var liveTranscriptOpenID: String?
    /// The last poll's failure, as a reason code. Never message text.
    @Published var liveTranscriptReason: String?
    /// The saved meeting the open live pane hands off to; Activity opens it in place and clears this.
    @Published var liveTranscriptHandoff: LibraryMeeting?
    @Published var liveTranscriptCopyNote: String?
    /// Polls run since launch (the checks count helper spawns through this and the stand-in's log).
    private(set) var liveTranscriptPolls = 0
    private var liveTranscriptViewers: Set<String> = []
    private var liveTranscriptTask: Task<Void, Never>?
    private var liveTranscriptLoopID: UUID?
    /// The Activity window is on screen: visible, not miniaturized, not fully covered (QA N4). The presenter writes it
    /// from the window's occlusion and miniaturize notifications; a view mounted is not a view seen.
    private(set) var liveTranscriptWindowOnScreen = true
    private var liveTranscriptImmediate = false
    private var liveTranscriptErrorSince: Date?
    /// Looked up by the first read of each poll loop (it spawns `launchctl print`), then passed back.
    private var liveTranscriptDataDir: String?
    private var liveTranscriptSavedRows: [String: LibraryMeeting] = [:]
    private var liveTranscriptWakeObserver: NSObjectProtocol?
    var liveTranscriptDefaults: UserDefaults = .standard

    var liveTranscriptEnabled: Bool { LiveTranscript.enabled(liveTranscriptDefaults) }
    var liveTranscriptRouteActive: Bool { liveTranscriptOpenID != nil }
    /// The server's count of live recordings: its own split, or the older total.
    var liveTranscriptServerLive: Int? { status.liveTranscriptionSessions ?? status.activeTranscriptionSessions }
    /// The red dot on the Meetings chip and tab: the setting on and the server recording.
    var liveTranscriptDot: Bool { liveTranscriptEnabled && (liveTranscriptServerLive ?? 0) > 0 }
    var liveTranscriptPollRunning: Bool { liveTranscriptTask != nil }

    var liveTranscriptRows: [LiveTranscriptRow] {
        guard liveTranscriptEnabled else { return [] }
        // 0.5.334: a Mac capture with no sound (no speech, discarded) never pins a row: there is no meeting to wait for.
        let noMeeting = macRecording.noMeetingCaptureIDs
        let rows = LiveTranscript.rows(files: liveTranscriptFiles, feeds: liveTranscriptFeeds, serverLive: liveTranscriptServerLive,
                                       stale: Set(status.staleTranscriptionSessionIds), stranded: Set(strandedCaptures.map(\.sessionId)),
                                       now: Date()).filter { !MacRecordingNoMeeting.endsHandoff(sessionId: $0.sessionId, noMeeting: noMeeting) }
        guard let mac = macRecording.manifest,
              let label = MacRecordingLiveRow.label(stopped: mac.stopped, saved: mac.saved, acknowledged: mac.acknowledged, chunks: mac.chunks.count,
                                                    paused: macRecording.deliveryPaused, slow: macRecording.slowSave)
        else { return rows }
        return rows.map { row in
            guard row.sessionId == mac.captureId else { return row }
            var stopped = row; stopped.deliveryLabel = label; return stopped
        }
    }

    var openLiveTranscriptFeed: LiveTranscriptFeed? { liveTranscriptOpenID.flatMap { liveTranscriptFeeds[$0] } }

    /// Something held still needs the poll even when the server's count says no meeting: a session that ended and
    /// waits for its saved meeting, or one that was live and has not been seen to end. The server drops a saved
    /// session from its count and deletes its file in one step, so a status tick can report 0 before any poll sees
    /// the file gone (QA B1); stopping then would leave the pane on "Live meeting" with no hand-off. Not for a session
    /// the server calls stale or the stranded banner holds, and not while the server is down.
    var liveTranscriptPendingHandoff: Bool {
        let stale = Set(status.staleTranscriptionSessionIds), stranded = Set(strandedCaptures.map(\.sessionId))
        return liveTranscriptFeeds.values.contains { feed in
            feed.phase == .finalizing
                || (status.running && feed.seenLive && !feed.ended && !stale.contains(feed.sessionId) && !stranded.contains(feed.sessionId))
        }
    }

    private var liveTranscriptShouldPoll: Bool {
        LiveTranscript.errorPollingAllowed(serverLive: liveTranscriptServerLive, errorSince: liveTranscriptErrorSince, now: Date()) &&
        LiveTranscript.shouldPoll(enabled: liveTranscriptEnabled, visible: !liveTranscriptViewers.isEmpty && liveTranscriptWindowOnScreen,
                                  serverLive: liveTranscriptServerLive, pendingHandoff: liveTranscriptPendingHandoff)
    }

    /// A Meetings view (the list or the live pane) came on screen or went away.
    func liveTranscriptViewer(_ id: String, visible: Bool) {
        if visible { liveTranscriptViewers.insert(id) } else { liveTranscriptViewers.remove(id) }
        if visible { liveTranscriptImmediate = true }
        liveTranscriptKick()
    }

    /// Starts the poll loop when it should run and is not running. Never a second loop.
    func liveTranscriptKick() {
        guard liveTranscriptTask == nil, liveTranscriptShouldPoll else { return }
        // A loop cancelled by the setting must not clear the handle of the loop that replaced it.
        let loop = UUID()
        liveTranscriptLoopID = loop
        liveTranscriptTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.liveTranscriptShouldPoll else { break }
                await self.pollLiveTranscriptOnce()
                var waited = 0.0
                while waited < LiveTranscript.pollSeconds, !Task.isCancelled, !self.liveTranscriptImmediate {
                    try? await Task.sleep(for: .milliseconds(250))
                    waited += 0.25
                }
                self.liveTranscriptImmediate = false
            }
            guard let self, self.liveTranscriptLoopID == loop else { return }
            self.liveTranscriptTask = nil
            self.liveTranscriptDataDir = nil
        }
    }

    /// The Activity window came on screen or left it. Coming back reads at once.
    func setLiveTranscriptWindowOnScreen(_ onScreen: Bool) {
        activityOnScreen = onScreen
        guard onScreen != liveTranscriptWindowOnScreen else { return }
        liveTranscriptWindowOnScreen = onScreen
        if onScreen { liveTranscriptImmediate = true; liveTranscriptKick() }
    }

    /// NSWorkspace didWake: read again now rather than at the next tick.
    func liveTranscriptWoke() {
        liveTranscriptImmediate = true
        liveTranscriptKick()
    }

    /// Settings, "Show live meeting transcript". Off stops the loop and drops everything held.
    func liveTranscriptSettingChanged() {
        if liveTranscriptEnabled { liveTranscriptImmediate = true; liveTranscriptKick(); return }
        liveTranscriptTask?.cancel()
        liveTranscriptTask = nil
        liveTranscriptLoopID = nil
        liveTranscriptDataDir = nil
        recordingShortcutDeadline = nil
        liveTranscriptFeeds = [:]
        liveTranscriptFiles = []
        liveTranscriptOpenID = nil
        liveTranscriptHandoff = nil
        liveTranscriptCopyNote = nil
        liveTranscriptReason = nil
        liveTranscriptSavedRows = [:]
    }

    /// The Activity window closed: nobody is looking.
    func liveTranscriptWindowClosed() {
        liveTranscriptViewers.removeAll()
        closeLiveTranscript()
    }

    func openLiveTranscript(_ sessionId: String) {
        guard liveTranscriptEnabled else { return }
        closeLibraryDetail()
        closeMeetingImport()
        closeMeetingSuggestions()
        closeDictionary()
        closeDictationHistory()
        liveTranscriptCopyNote = nil
        liveTranscriptOpenID = sessionId
        liveTranscriptErrorSince = nil
        liveTranscriptImmediate = true
        liveTranscriptKick()
    }

    func closeLiveTranscript() {
        recordingShortcutDeadline = nil
        liveProvisional.clear()
        LiveChunkLevelFeed.live.clear()
        liveTranscriptOpenID = nil
        liveTranscriptCopyNote = nil
    }

    /// Which session this poll reads: the open one, else one with no start time yet, else the newest live one. Never a
    /// leftover file (0.5.288) or one quiet past the server's idle retention.
    private func liveTranscriptReadTarget() -> String? {
        if let open = liveTranscriptOpenID, liveTranscriptFeeds[open]?.ended != true { return open }
        let now = Date()
        let live = liveTranscriptFiles.filter { file in
            liveTranscriptFeeds[file.sessionId]?.leftover != true
                && !LiveTranscript.pastServerRetention(quiet: LiveTranscript.quietFor(file, feed: liveTranscriptFeeds[file.sessionId], now: now))
        }.map(\.sessionId).filter { !Set(status.staleTranscriptionSessionIds).contains($0) }
        if let unread = live.first(where: { liveTranscriptFeeds[$0]?.startTime == nil }) { return unread }
        return live.first
    }

    /// One poll: one helper run, then the hand-off checks for sessions whose file is gone.
    func pollLiveTranscriptOnce() async {
        guard liveTranscriptEnabled else { return }
        var args = ["live-transcript"]
        let requestedSession = liveTranscriptReadTarget()
        if let dir = liveTranscriptDataDir { args += ["--data-dir", dir] }
        if let target = requestedSession {
            let feed = liveTranscriptFeeds[target]
            args += ["--session", target, "--since", String(feed?.cursor ?? -1)]
            if let stamp = feed?.stamp { args += ["--stamp", stamp] }
            if let revision = feed?.speakerRevision { args += ["--speaker-revision", String(revision)] }
        }
        liveTranscriptPolls += 1
        do {
            let response = try await helper.run(args, timeout: 10)
            guard liveTranscriptEnabled else { return }
            guard let data = try? JSONEncoder().encode(response.details), let reply = LiveTranscriptReply.decode(data) else {
                liveTranscriptReason = "invalid_reply"
                if (liveTranscriptServerLive ?? 0) == 0, liveTranscriptErrorSince == nil { liveTranscriptErrorSince = Date() }
                return
            }
            if let dir = reply.dataDir, !dir.isEmpty { liveTranscriptDataDir = dir }
            liveTranscriptErrorSince = nil
            applyLiveTranscript(reply, now: Date())
            if liveTranscriptReason != nil { liveTranscriptReason = nil }
        } catch is CancellationError {
            return
        } catch {
            guard liveTranscriptEnabled else { return }
            liveTranscriptReason = Self.liveTranscriptReasonCode(error)
            if liveTranscriptReason == "speaker_projection_invalid", let requestedSession {
                var feeds = liveTranscriptFeeds
                if feeds[requestedSession]?.invalidateSpeakerProjection() == true { liveTranscriptFeeds = feeds }
            }
            if (liveTranscriptServerLive ?? 0) == 0, liveTranscriptErrorSince == nil { liveTranscriptErrorSince = Date() }
        }
        await pollLiveProvisionalOnce()
        await checkLiveTranscriptHandoffs(now: Date())
    }

    /// A reason code for a failed run. Never the error's description: an invalid response carries the helper's output.
    static func liveTranscriptReasonCode(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        guard let helperError = error as? HelperClientError else { return "helper_failed" }
        switch helperError {
        case .commandFailed(let message): return LiveTranscript.reasonCode(fromMessage: message)
        case .timedOut: return "timed_out"
        case .invalidResponse: return "invalid_response"
        case .helperMissing: return "helper_missing"
        case .outputLimitExceeded, .progressLimitExceeded: return "too_large"
        case .streamDidNotClose: return "helper_failed"
        }
    }

    /// Applies one reply, publishing each store at most once.
    func applyLiveTranscript(_ reply: LiveTranscriptReply, now: Date) {
        var feeds = liveTranscriptFeeds
        let listed = Set(reply.sessions.map(\.sessionId))
        for id in listed where feeds[id] == nil { feeds[id] = LiveTranscriptFeed(sessionId: id) }
        // Live by the server's count, not stale, not stranded: this session is one a row shows, so the poll follows
        // it to its end (liveTranscriptPendingHandoff). The file's mtime keeps its quiet clock current.
        let stale = Set(status.staleTranscriptionSessionIds), stranded = Set(strandedCaptures.map(\.sessionId))
        let serverLive = (liveTranscriptServerLive ?? 0) > 0
        for file in reply.sessions {
            let mtime = Date(timeIntervalSince1970: file.mtimeMs / 1000)
            // 0.5.288: a leftover written after the server's answer is asked again once quiet.
            feeds[file.sessionId]?.fileWrittenAfterVerdict(mtime)
            feeds[file.sessionId]?.noteFileActivity(mtime)
            // A file quiet past the server's idle retention is never followed: it would hold the poll open forever.
            if LiveTranscript.pastServerRetention(quiet: LiveTranscript.quietFor(file, feed: feeds[file.sessionId], now: now)) {
                feeds[file.sessionId]?.seenLive = false
            } else if serverLive, !stale.contains(file.sessionId), !stranded.contains(file.sessionId) {
                feeds[file.sessionId]?.seenLive = true
            }
        }
        if let read = reply.read {
            var feed = feeds[read.sessionId] ?? LiveTranscriptFeed(sessionId: read.sessionId)
            feed.apply(read, now: now)
            feeds[read.sessionId] = feed
            // 0.5.339 (server 6.87.0): a glasses meeting's chunk levels go to the strip's own object (LiveChunkLevelFeed,
            // the Mac audiogram's pattern), never this model's published state, so a new level redraws the strip alone.
            if let levels = read.levels, read.sessionId == liveTranscriptOpenID, G2MeetingStop.isGlassesSession(read.sessionId),
               liveMeetingCapability.levelStrip {
                LiveChunkLevelFeed.live.set(read.sessionId, levels)
            }
        }
        // A file that left the list ended, whether or not this poll read it.
        for id in Array(feeds.keys) where !listed.contains(id) && feeds[id]?.ended == false && reply.read?.sessionId != id {
            feeds[id]?.markEnded(now: now)
        }
        // Forget what is done: a saved hand-off, an unsaved ending past its lifetime. The open one stays, and so does a
        // leftover whose file is still listed (forgotten, it would be asked about and shown again).
        for (id, feed) in feeds where id != liveTranscriptOpenID && !(feed.leftover && listed.contains(id)) {
            if feed.phase == .saved || feed.phase == .ended { feeds[id] = nil }
            if feed.phase == .endedUnsaved, let ended = feed.endedAt, now.timeIntervalSince(ended) > LiveTranscript.endedRowLifetime { feeds[id] = nil }
        }
        if feeds != liveTranscriptFeeds { liveTranscriptFeeds = feeds }
        if reply.sessions != liveTranscriptFiles { liveTranscriptFiles = reply.sessions }
        resolveRecordingTranscriptShortcut(now: now)
    }

    /// For each session whose file is gone and that still finalizes: ask the server (every few seconds), and when it
    /// says saved, look for the saved row by session id (a merged meeting by g2SessionIds), never by filename.
    func checkLiveTranscriptHandoffs(now: Date) async {
        guard liveTranscriptEnabled else { return }
        let due = liveTranscriptFeeds.values.filter { feed in
            feed.phase == .finalizing && (feed.lastStatusCheck.map { now.timeIntervalSince($0) >= LiveTranscript.statusInterval } ?? true)
        }
        for snapshot in due {
            let id = snapshot.sessionId
            liveTranscriptFeeds[id]?.lastStatusCheck = now
            let state = await liveTranscriptServerState(id)
            guard liveTranscriptEnabled, var feed = liveTranscriptFeeds[id], let endedAt = feed.endedAt else { continue }
            feed.serverState = state ?? feed.serverState
            var found = liveTranscriptSavedRows[id]
            // A leftover file may be a session the server saved and forgot: look for its saved row before any
            // "ended without saving".
            if found == nil, LiveTranscript.savesMeeting(state) || state == "unknown" || state == "quarantined" || state == nil || feed.leftover {
                found = await findSavedLiveMeeting(sessionId: id, start: feed.startTime, now: now)
                if let found { liveTranscriptSavedRows[id] = found }
            }
            guard liveTranscriptEnabled, liveTranscriptFeeds[id] != nil else { continue }
            feed.phase = LiveTranscript.handoff(serverState: feed.serverState, endedAt: endedAt, now: now, savedRowFound: found != nil,
                                                lastActivity: feed.lastActivityAt, leftover: feed.leftover,
                                                recorded: feed.startTime.map { endedAt.timeIntervalSince($0) })
            // 0.5.334: nothing will ever be saved for a no-sound Mac capture; end the hand-off, never "not found yet".
            if found == nil, MacRecordingNoMeeting.endsHandoff(sessionId: id, noMeeting: macRecording.noMeetingCaptureIDs) { feed.phase = .ended }
            liveTranscriptFeeds[id] = feed
            if feed.phase == .saved, let found {
                if liveTranscriptOpenID == id { liveTranscriptHandoff = found }
                else if !(feed.leftover && liveTranscriptFiles.contains { $0.sessionId == id }) { liveTranscriptFeeds[id] = nil }
                if libraryMonth == found.month { await loadLibraryMeetings() }
            }
        }
        await checkQuietLiveTranscriptFiles(now: now)
    }

    /// The server's word on one session (`live-transcript-status`, the helper's token route): `active`, `saved`,
    /// `closed`, `missing` or `unknown` (a state this build does not know, such as a later server's terminal one); nil
    /// when the call fails or the server has no status route (`route_absent`), which is no answer, not a state. One
    /// spawn site for the hand-off and the quiet check.
    private func liveTranscriptServerState(_ sessionId: String) async -> String? {
        guard let response = try? await helper.run(["live-transcript-status", "--session", sessionId], timeout: 12) else { return nil }
        if response.details["reason"]?.string == "route_absent" { return nil }
        return response.details["state"]?.string
    }

    /// 0.5.288 (Miles, 2026-10-13: a second Live now row, 17 h 34 min, No audio for 1054m, for a capture the server had
    /// already receipted; a late chunk had rewritten its file). A file still there but quiet past the No audio mark asks
    /// the server, on the hand-off cadence, whether it still holds the session. `active` keeps the row; `missing`,
    /// `closed` or `saved` make the file a leftover that takes the hand-off; no answer keeps today's row. Only while the
    /// row could show (the server counts a live session), and never past the server's idle retention.
    func checkQuietLiveTranscriptFiles(now: Date) async {
        guard liveTranscriptEnabled, (liveTranscriptServerLive ?? 0) > 0 else { return }
        let stale = Set(status.staleTranscriptionSessionIds), stranded = Set(strandedCaptures.map(\.sessionId))
        let due = liveTranscriptFiles.compactMap { file -> String? in
            guard let feed = liveTranscriptFeeds[file.sessionId], !feed.ended,
                  !stale.contains(file.sessionId), !stranded.contains(file.sessionId),
                  LiveTranscript.asksQuietFileStatus(quiet: LiveTranscript.quietFor(file, feed: feed, now: now)),
                  feed.lastStatusCheck.map({ now.timeIntervalSince($0) >= LiveTranscript.statusInterval }) ?? true else { return nil }
            return file.sessionId
        }
        for id in due {
            liveTranscriptFeeds[id]?.lastStatusCheck = now
            let state = await liveTranscriptServerState(id)
            guard liveTranscriptEnabled, var feed = liveTranscriptFeeds[id], !feed.ended else { continue }
            if feed.applyQuietFileStatus(state, now: now) { liveTranscriptFeeds[id] = feed }
        }
    }

    /// Refresh on "Saved meeting not found yet": ask once more, past the deadline.
    func refreshLiveTranscriptHandoff(_ sessionId: String) {
        guard var feed = liveTranscriptFeeds[sessionId], feed.ended else { return }
        feed.phase = .finalizing
        feed.lastStatusCheck = nil
        liveTranscriptFeeds[sessionId] = feed
        Task { [weak self] in
            guard let self else { return }
            await self.checkLiveTranscriptHandoffs(now: Date())
            // Still nothing: back to the deadline's word rather than Finalizing forever.
            if var after = self.liveTranscriptFeeds[sessionId], after.phase == .finalizing, let ended = after.endedAt,
               Date().timeIntervalSince(ended) >= LiveTranscript.finalizingDeadline(recorded: after.startTime.map { ended.timeIntervalSince($0) }) {
                after.phase = .notFoundYet
                self.liveTranscriptFeeds[sessionId] = after
            }
            self.liveTranscriptKick()
        }
    }

    /// The saved row for a live session, read by day without touching the Meetings list (any month).
    private func findSavedLiveMeeting(sessionId: String, start: Date?, now: Date) async -> LibraryMeeting? {
        // Nothing here is logged: the live transcript section sends nothing to a log (live-transcript-pins.py).
        for day in LiveTranscript.handoffDays(start: start, now: now) {
            guard case .rows(let rows) = await libraryRows(day: day) else { continue }
            if let row = rows.first(where: { Self.liveTranscriptMatches($0, sessionId: sessionId) }) { return row }
        }
        return nil
    }

    nonisolated static func liveTranscriptMatches(_ meeting: LibraryMeeting, sessionId: String) -> Bool {
        meeting.sessionId == sessionId || meeting.g2SessionIds.contains(sessionId)
    }

    /// What Activity's Meetings selection becomes when the live pane hands off: the saved meeting selected in place,
    /// and no way back to Work or Speakers (the live pane was not opened from either).
    struct LiveTranscriptHandoffSelection: Equatable, Sendable {
        let recordID: String
        let returnWorkID: String? = nil
        let returnToWork = false
        let returnSpeakerSessionID: String? = nil
        let workLoaded = false
    }

    /// The pane's saved meeting, taken: the live route closes, the saved meeting opens, and Activity applies the
    /// returned selection. Nil when there is nothing to hand off.
    func acceptLiveTranscriptHandoff() -> LiveTranscriptHandoffSelection? {
        guard let meeting = liveTranscriptHandoff else { return nil }
        liveTranscriptHandoffTaken()
        openLibraryMeeting(meeting)
        return LiveTranscriptHandoffSelection(recordID: meeting.id)
    }

    /// Activity opened the saved meeting in place.
    func liveTranscriptHandoffTaken() {
        if let id = liveTranscriptOpenID { liveTranscriptFeeds[id] = nil }
        liveTranscriptHandoff = nil
        closeLiveTranscript()
    }

    /// Copy transcript, from what Control holds (it works while the meeting finalizes, after the file is gone).
    var liveTranscriptCopyText: String? {
        guard let feed = openLiveTranscriptFeed, !feed.turns.isEmpty else { return nil }
        return LiveTranscript.copyText(turns: feed.turns, startTime: feed.startTime, twentyFourHour: clockStyle == .twentyFourHour)
    }

    func copyLiveTranscript() {
        guard let text = liveTranscriptCopyText else { liveTranscriptCopyNote = "Nothing to copy yet"; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        liveTranscriptCopyNote = "Copied preliminary transcript"
    }

    /// 0.5.227. Is live meeting audio still reaching this Mac? Runs after each successful status
    /// refresh and notifies once per drop. 0.5.228: a failed check clears its rows instead of leaving a
    /// stale "Reaching this Mac", a check that finishes after a newer one is ignored, and the panel
    /// says when macOS is not showing COS Control's alerts.
    func loadMeetingAudioWatch() async {
        meetingAudioGeneration += 1
        let generation = meetingAudioGeneration
        guard status.running else {
            meetingAudio = []
            return
        }
        do {
            let response = try await helper.run(["meeting-audio-watch"], timeout: 20)
            guard generation == meetingAudioGeneration else { return }
            let watches = (response.details["sessions"]?.array ?? []).compactMap(MeetingAudioWatch.init)
            meetingAudio = watches
            let update = meetingAudioLedger.update(watches)
            for watch in update.post {
                meetingAudioNotifier.post(watch)
            }
            meetingAudioNotifier.removeDelivered(sessionIds: update.resolved)
        } catch {
            guard generation == meetingAudioGeneration else { return }
            let detail = String(describing: error)
            meetingAudioLog.error("check failed: \(detail, privacy: .public)")
            meetingAudio = []
            return
        }
        await loadMeetingAlertPermission()
    }

    // MARK: - Live meeting view (0.5.336, server 6.86.0)
    //
    // The live meeting window's new parts, gated on what the server advertises (status.liveMeeting), never on a status
    // code: the grey line for the open glasses meeting (GET /api/transcribe-stream/provisional through the helper's
    // `live-provisional`, read beside the live transcript at its 1.5 s cadence, only while the view is open), the Mac
    // recording's grey line (MacRecordingStore's previews, delivered here) and the title's calendar event.
    // SECRET BOUNDARY: the grey text goes from the helper's answer into `liveProvisional` and the view, and nowhere else:
    // no log, print, error, notice, report or file. A failed read shows nothing and keeps no text.

    /// The grey line, per live session, in memory only. Its own object: a new preview redraws the line, not the window.
    let liveProvisional = LiveProvisionalFeed()
    /// The Today home's next calendar event (TodayHomeStore writes it on each calendar read). The live view's title takes
    /// it when it started near the recording. Not published: the header reads it when it redraws.
    var liveMeetingCalendarEvent: TodayHome.NextEvent?

    var liveMeetingCapability: LiveMeetingCapability { status.liveMeeting }

    /// The rail's Meetings badge while something records: the Mac recording's start (with its live level glyph), else
    /// the newest live glasses meeting's start once read.
    var liveMeetingRailBadge: (start: Date?, mac: Bool) {
        if macRecording.isRecording, let manifest = macRecording.manifest { return (Date(timeIntervalSince1970: manifest.startTime / 1000), true) }
        return (liveTranscriptRows.first { $0.phase == .live }?.startTime, false)
    }

    /// The open glasses meeting's grey line: one read, only when the setting is on, the server advertises the line and
    /// the view is open on a session still live. A Mac recording's line comes from its own previews instead.
    func pollLiveProvisionalOnce() async {
        guard liveTranscriptEnabled, liveMeetingCapability.greyLine, let open = liveTranscriptOpenID, !open.hasPrefix("mac_"), !PhoneMeetingCapture.protected(open),
              liveTranscriptFeeds[open]?.ended != true else { return }
        guard let response = try? await helper.run(["live-provisional", "--session", open], timeout: 6),
              liveTranscriptEnabled, liveTranscriptOpenID == open else { return }
        guard let answer = LiveMeeting.provisional(response.details, sessionId: open) else { return }
        liveProvisional.set(open, answer.live ? answer.line : nil)
    }

    /// A Mac recording's previews post only while its live view is open, the setting is on and the server advertises
    /// the grey line.
    func liveMeetingPreviewWanted(_ captureId: String) -> Bool {
        liveTranscriptEnabled && liveMeetingCapability.greyLine && liveTranscriptOpenID == captureId && liveTranscriptWindowOnScreen
    }

    /// The live view's title for a session: a typed Mac title, else the calendar event near its start, else the automatic one.
    func liveMeetingTitle(_ sessionId: String, start: Date?) -> String {
        // 0.5.366: the name the person gave the recording while it ran beats every other title, and is never kept: Rename can
        // change or clear it, and the title underneath comes back.
        if let steer = liveTranscriptFeeds[sessionId]?.titleSteer, !steer.isEmpty { return steer }
        // 0.5.337 (loop audit N10): a calendar title, once taken, stays for that meeting. The next event changes when this
        // one passes, so the title could flip mid-meeting.
        if let kept = liveMeetingTitlesKept[sessionId] { return kept }
        let mac = macRecording.manifest.flatMap { $0.captureId == sessionId ? $0 : nil }
        let begun = start ?? mac.map { Date(timeIntervalSince1970: $0.startTime / 1000) }
        let title = LiveMeeting.title(sessionId: sessionId, macTitle: mac?.title, calendar: liveMeetingCalendarEvent.map { ($0.title, $0.start) }, start: begun)
        if (mac?.title ?? "").isEmpty, let event = liveMeetingCalendarEvent, title == event.title {
            if liveMeetingTitlesKept.count > 50 { liveMeetingTitlesKept.removeAll() }
            liveMeetingTitlesKept[sessionId] = title
        }
        return title
    }
    private var liveMeetingTitlesKept: [String: String] = [:]

    /// 0.5.366 (server 6.99.0): Rename on the live header. Hidden on a server that does not advertise the route and on an iPhone
    /// microphone recording; disabled once the recording has stopped (a Mac recording not recording any more, a glasses meeting
    /// being stopped, or its file gone).
    func titleSteerAvailability(_ sessionId: String?) -> TitleSteer.Availability {
        guard let sessionId else { return .hidden }
        let feed = liveTranscriptFeeds[sessionId]
        let macStopped = macRecording.manifest?.captureId == sessionId && !macRecording.isRecording
        return TitleSteer.availability(capable: liveMeetingCapability.titleSteer, sessionId: sessionId, hasFeed: feed != nil, ended: feed?.ended == true,
                                       saving: macStopped || glassesMeetingStopping(sessionId))
    }

    private var titleSteerRun: TitleSteerStore.Run {
        { [weak self] arguments, input in
            guard let self else { throw HelperClientError.commandFailed("COS Control is closing.") }
            return try await self.runHelper(arguments, timeout: 12, stdinData: input)
        }
    }

    /// Open the title field on a live recording. The field's first text is the steer, else the title on screen.
    func beginTitleSteer(_ sessionId: String) {
        guard titleSteerAvailability(sessionId) == .open else { return }
        let feed = liveTranscriptFeeds[sessionId]
        titleSteer.begin(session: sessionId, steer: feed?.titleSteer, shown: liveMeetingTitle(sessionId, start: feed?.startTime), run: titleSteerRun)
    }

    /// Save the field. The server's answer goes into the live feed, so the header, the switcher and a Mac save use it at once.
    func saveTitleSteer(draft: String, session: String? = nil) {
        // The recording may have stopped since the field opened: a Mac save may already have read the old name, so a late
        // rename would be filed under it. The field closes instead.
        guard let id = session ?? titleSteer.editing, titleSteerAvailability(id) == .open else { titleSteer.cancel(); return }
        Task { await titleSteer.save(draft: draft, run: titleSteerRun) { [weak self] id, title in self?.liveTranscriptFeeds[id]?.titleSteer = title } }
    }
    /// 0.5.337 (loop audit N11): files dropped on a live meeting are filed under its real title and day, not "Live meeting"
    /// with no date.
    func liveMeetingFileInfo(_ sessionId: String) -> WorkMeetingInfo {
        let feed = liveTranscriptFeeds[sessionId]
        let mac = macRecording.manifest.flatMap { $0.captureId == sessionId ? $0 : nil }
        let start = feed?.startTime ?? mac.map { Date(timeIntervalSince1970: $0.startTime / 1000) }
        return WorkMeetingInfo(recordId: "", title: liveMeetingTitle(sessionId, start: start), date: ActivityHome.dayKey(start ?? Date()))
    }

    /// 0.5.228. Checked only while a meeting is live. A Mac with no answer on record is asked again at
    /// most every ten minutes; denied, or alerts switched off, shows as a panel row.
    private func loadMeetingAlertPermission() async {
        guard !meetingAudio.isEmpty else { return }
        let allowed = await meetingAudioNotifier.alertsAllowed()
        if allowed.authorization == .notDetermined, meetingAudioAskedAgainAt.map({ Date().timeIntervalSince($0) >= 600 }) ?? true {
            meetingAudioAskedAgainAt = Date()
            meetingAudioNotifier.requestAuthorization()
        }
        let off = allowed.authorization == .denied || (allowed.authorization == .authorized && !allowed.alertsOn)
        if off != meetingAlertsOff {
            let word = off ? "off" : "on"
            let authorization = allowed.authorization.rawValue
            let alertsOn = allowed.alertsOn
            meetingAudioLog.notice("alerts \(word, privacy: .public) authorization=\(authorization, privacy: .public) alertsOn=\(alertsOn, privacy: .public)")
            meetingAlertsOff = off
            // Just in time: a live meeting with alerts off opens the guide on Notifications in the panel.
            if off {
                await permissionGuide.refresh()
                permissionGuide.need(.notifications, for: "Meeting alerts", interactive: false)
            }
        }
    }

    func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? "com.gotcos.control"
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Marks the listed sessions Work receipts name, again, when a receipt links its session between list loads.
    func remarkWorkSessions() {
        claudeSessions = ClaudeSession.markingWork(claudeSessions, workSessionIDs: workSessionIDs, runningWorkSessionIDs: runningWorkSessionIDs)
        applyPetSessions(petSessionsRaw)
    }

    func hydrateClaudeSessionsFromCache() {
        guard claudeSessions.isEmpty else { return }
        guard let cache = SessionListCache.load() else { return }
        claudeSessionsEnabled = cache.enabled
        claudeSessionsReason = cache.reason
        claudeSessions = ClaudeSession.markingWork(cache.sessions, workSessionIDs: workSessionIDs, runningWorkSessionIDs: runningWorkSessionIDs)
        sessionListDropped = cache.dropped
        claudeSessionsCacheSavedAt = cache.savedAt
        claudeSessionsError = nil
    }

    func loadClaudeSessions(force: Bool = false) async {
        Task { [weak self] in await self?.refreshSessionHooksStatus(force: force) }
        hydrateClaudeSessionsFromCache()
        if force {
            if let inflight = claudeSessionsLoadInFlight {
                await inflight.value
            }
            await fetchClaudeSessions(quick: false)
            return
        }
        if claudeSessions.isEmpty {
            await fetchClaudeSessions(quick: true)
        }
        if claudeSessionsLoadInFlight == nil, sessionListNeedsFreshWalk {
            let work = Task { @MainActor [weak self] in
                await self?.fetchClaudeSessions(quick: false)
                self?.claudeSessionsLoadInFlight = nil
            }
            claudeSessionsLoadInFlight = work
        }
    }

    private var sessionListNeedsFreshWalk: Bool {
        guard let saved = claudeSessionsCacheSavedAt else { return true }
        return Date().timeIntervalSince(saved) > SessionListCache.staleAfter
    }

    private func fetchClaudeSessions(quick: Bool) async {
        claudeSessionsReadGeneration += 1
        let generation = claudeSessionsReadGeneration
        claudeSessionsReadState = .pending
        claudeSessionsLoading = true
        defer { if generation == claudeSessionsReadGeneration { claudeSessionsLoading = false } }
        let args = quick ? ["claude-sessions", "--quick"] : ["claude-sessions", "--fresh"]
        let timeout = quick ? Self.claudeSessionsQuickTimeout : Self.claudeSessionsFreshTimeout
        do {
            let response = try await helper.run(args, timeout: timeout)
            guard generation == claudeSessionsReadGeneration else { return }
            guard response.ok, let rows = response.details["sessions"]?.array else {
                throw HelperClientError.invalidResponse("The session inventory could not be read.")
            }
            let next = rows.compactMap(ClaudeSession.init)
            let partial = response.details["partial"]?.bool ?? false
            let cached = response.details["cached"]?.bool ?? false
            if !next.isEmpty || !partial {
                claudeSessionsEnabled = response.details["enabled"]?.bool ?? claudeSessionsEnabled
                claudeSessionsReason = response.details["reason"]?.string ?? claudeSessionsReason
                claudeSessions = ClaudeSession.markingWork(next, workSessionIDs: workSessionIDs, runningWorkSessionIDs: runningWorkSessionIDs)
                recordWorkObservation("sessions", values: ["ids": Array(next.map(\.id).prefix(2000))])
                sessionListDropped = SessionListDropped(response.details["dropped"])
                if !quick, !partial, !cached {
                    claudeSessionsCacheSavedAt = Date()
                }
                // 0.5.235: the open pane's queue follows the row's queued count.
                if let open = openClaudeRow,
                   let row = next.first(where: { $0.id == open.id }),
                   row.queuedTurns != chatQueuedTurns.filter(\.isWaiting).count {
                    loadChatQueue()
                }
            }
            claudeSessionsError = nil
            claudeSessionsReadState = TodaySummary.sessionReadState(partial: partial, cached: cached, fresh: !quick)
        } catch is CancellationError {
            if generation == claudeSessionsReadGeneration { claudeSessionsReadState = .failed }
        } catch {
            guard generation == claudeSessionsReadGeneration else { return }
            claudeSessionsReadState = .failed
            if claudeSessions.isEmpty {
                claudeSessionsError = error.localizedDescription
            }
        }
    }

    /// 0.5.254 resize pass: every change to the board's tasks bumps `workTasksEpoch`, the Work view's cue to rebuild its
    /// rows (WorkBoardMemo). A resize changes no epoch, so it never rebuilds them.
    @Published var workTasks: [TaskRow] = [] { didSet { workTasksEpoch &+= 1 } }
    private(set) var workTasksEpoch = 0
    /// Local counters only; no task text, prompt, or model invocation.
    func recordWorkObservation(_ kind: String, values: [String: Any]) {
        let base = ProcessInfo.processInfo.environment["COS_CONTROL_TEST_HOME"].map { URL(fileURLWithPath: $0).appendingPathComponent("work-handoffs") }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/COS Control/work-handoffs")
        WorkLoopMetrics.record(kind, values: values, root: base)
    }
    @Published var workYourMove: [WorkYourMove] = []
    @Published var workYourMoveAvailable = false
    @Published var workYourMoveTotal = 0
    /// 0.5.379 (root QA): the last your-move read failed or answered unavailable. Today reads Work as failed then (Control
    /// Web's workState), so nothing says no Work handoff waits and the summary is never told Needs you is complete.
    @Published var workYourMoveFailed = false
    /// An older server without the your-move route (the helper's 404, tagged `older_server`). Off, not failed and not
    /// pending: Today settles without it. Any other {available:false} is failed (workYourMoveFailed).
    @Published var workYourMoveOff = false
    /// The helper's own request waits HelperSources' `workYourMoveRequestTimeout` (10 s, past the server route's 8 s
    /// loopback read); this leaves room for the helper to launch and answer.
    static let workYourMoveHelperTimeout: TimeInterval = 14
    private var yourMoveGeneration = 0
    /// Activity Today home (plan v2): its one helper call per home tick (`activity-today`) and its one-at-a-time intake
    /// accept. Read-only apart from that accept; no LLM.
    func todayHelper(_ arguments: [String], timeout: TimeInterval = 30, stdinData: Data? = nil) async throws -> HelperResponse {
        try await helper.run(arguments, timeout: timeout, stdinData: stdinData)
    }

    func loadYourMove() async {
        yourMoveGeneration += 1
        let generation = yourMoveGeneration
        do {
            let response = try await helper.run(["work-your-move"], timeout: Self.workYourMoveHelperTimeout)
            guard generation == yourMoveGeneration else { return }
            workYourMoveAvailable = response.ok && response.details["available"]?.bool == true
            workYourMoveTotal = workYourMoveAvailable ? max(0, response.details["total"]?.int ?? 0) : 0
            if workYourMoveAvailable { recordWorkObservation("yourMove", values: ["count": workYourMoveTotal, "heldForWeekday": response.details["heldForWeekday"]?.int ?? 0]) }
            workYourMove = workYourMoveAvailable ? (response.details["items"]?.array ?? []).compactMap(WorkYourMove.init) : []
            // QA 0.5.379: only a server without the route (older than 6.99: the helper tags its 404 `older_server`) has
            // Work's your move OFF, so Today still settles. A server that answered {available:false} could not read its
            // board (its own 8 s lookup failed or the journal is off): FAILED, as Control Web's workState reads it, so
            // nothing says no Work handoff waits and the summary is never told Needs you is complete.
            workYourMoveOff = !workYourMoveAvailable && response.details["reason"]?.string == "older_server"
            workYourMoveFailed = !workYourMoveAvailable && !workYourMoveOff
        } catch {
            guard generation == yourMoveGeneration else { return }
            workYourMoveAvailable = false; workYourMove = []; workYourMoveTotal = 0
            workYourMoveOff = false
            workYourMoveFailed = true
        }
    }
    @Published var workTasksLoading = false
    @Published var workTasksError: String?
    @Published var workTasksComplete = false
    @Published var workBoardWritable = false
    @Published var workTaskEditAvailable = false
    @Published var workBatchAvailable = false
    private var workTasksRequested = false
    private var workTasksLoadInFlight: Task<Void, Never>?
    /// 0.5.253: which load the rows and the error on record come from (WorkBoardReads).
    private var workBoardReads = WorkBoardReads()

    func loadWorkTasks(force: Bool = false) async {
        workTasksRequested = true
        if let pending = workTasksLoadInFlight {
            await pending.value
            if !force { return }
        }
        let generation = workBoardReads.begin()
        let pending = Task { await performLoadWorkTasks(generation: generation) }
        workTasksLoadInFlight = pending
        await pending.value
        if workBoardReads.current(generation) { workTasksLoadInFlight = nil }
        await loadYourMove()
    }

    /// 0.5.253 (QA, deferred from 0.5.252): reloads the board for a glasses request and says whether the rows now come
    /// from a read that began after this call and read the board. A newer load that started meanwhile is waited for
    /// (its rows are the ones on record); one that superseded this load never makes this load's failure read as OK.
    func reloadWorkTasksFresh() async -> Bool {
        let mark = workBoardReads.started
        await loadWorkTasks(force: true)
        while workBoardReads.pending, let pending = workTasksLoadInFlight { await pending.value }
        return workBoardReads.readOK(since: mark)
    }

    private func performLoadWorkTasks(generation: Int) async {
        workTasksLoading = true
        defer { if workBoardReads.current(generation) { workTasksLoading = false } }
        do {
            let response = try await helper.run(["work-tasks"], timeout: 30)
            guard workBoardReads.current(generation) else { return }
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            guard let values = response.details["tasks"]?.array else { throw HelperClientError.invalidResponse("Work task inventory is missing its task array.") }
            let parsed = values.compactMap(TaskRow.init)
            guard parsed.count == values.count, Set(parsed.map(\.workSourceID)).count == parsed.count else {
                throw HelperClientError.invalidResponse("Work task inventory contains invalid or duplicate identities. Refresh before changing work.")
            }
            workTasks = parsed
            // 0.5.258: the linked meetings' keys, so "Files to send" shows their files before a send asks again.
            if parsed.contains(where: { !$0.meetingRefs.isEmpty }) { Task { [weak self] in await self?.resolveMeetingKeys(for: parsed) } }
            workTasksComplete = response.details["complete"]?.bool == true
            let capabilities = response.details["capabilities"]?.object ?? [:]
            workBoardWritable = capabilities["version"]?.int == 1 && capabilities["writable"]?.bool == true
            workTaskEditAvailable = workBoardWritable && capabilities["editTasks"]?.int == 1
            workBatchAvailable = workBoardWritable && capabilities["workBatch"]?.int == 1
            workTasksError = nil
            workBoardReads.record(generation, ok: true)
        } catch {
            guard workBoardReads.current(generation) else { return }
            workTasksError = error.localizedDescription; workTasksComplete = false; workBoardWritable = false; workTaskEditAvailable = false
            workBoardReads.record(generation, ok: false)
        }
    }

    @Published var workIntake: WorkIntakeSnapshot = .unavailable
    @Published var workIntakeLoading = false
    @Published var workIntakeError: String?
    @Published var workIntakeBusyIDs: Set<String> = []
    /// 0.5.337: items a single resolve dismissed on this Mac. Today and Work's Sort leave them out at once
    /// (TodayHome.isShown), so a dismissed item never shows again or moves to Work at midnight on a stale read. An undo of
    /// that resolve gives the item back (TodayDismissals.afterUndo).
    @Published var workIntakeDismissedIDs: Set<String> = []
    /// 0.5.337 (loop audit W2, W11): per card, what its Work chat holds that the board shows (the queue pump counts it).
    @Published var workChatCounts: [String: WorkChatBoardCount] = [:]
    /// Intake shows in Work on server 6.57.0+, including when its store is down or a load failed (with the reason);
    /// only an older server (404) hides it.
    var workIntakeVisible: Bool { workIntake.available || workIntake.storeUnavailable || workIntakeError != nil }

    /// Meeting-derived suggestions, asks and review items (server 6.57.0). Never blanks on an older server.
    func loadWorkIntake() async {
        workIntakeLoading = true
        defer { workIntakeLoading = false }
        do {
            let response = try await helper.run(["work-intake"], timeout: 30)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            workIntake = WorkIntakeSnapshot(details: response.details)
            if !workIntake.available { workIntake.message = response.message }
            workIntakeError = nil
        } catch {
            workIntakeError = error.localizedDescription
        }
    }

    @Published var workExpiryEnabled = false
    @Published var workExpiryAvailable = false
    @Published var workExpired: [WorkIntakeItem] = []
    @Published var workExpiredWeekly = 0
    @Published var workExpiredYours = 0
    func loadWorkExpiry() async {
        await probeWorkLoopIfNeeded()
        if let settings = await workLoop("settings"), let enabled = settings["expiryEnabled"]?.bool {
            workExpiryEnabled = enabled; workExpiryAvailable = true
        }
        if let details = await workLoop("expired") {
            workExpired = (details["items"]?.array ?? []).compactMap(WorkIntakeItem.init)
            workExpiredWeekly = details["weekly"]?.object?["total"]?.int ?? 0
            workExpiredYours = details["weekly"]?.object?["yours"]?.int ?? 0
        }
    }
    func setWorkExpiry(_ enabled: Bool) async {
        if await workLoop("set-settings", body: ["expiryEnabled": enabled]) != nil { workExpiryEnabled = enabled }
    }
    func restoreExpiredWork(_ item: WorkIntakeItem) async {
        if await workLoop("restore", body: ["ids": [item.id]]) != nil { await loadWorkExpiry(); await loadWorkIntake() }
    }

    @Published var waitingWork: [JSONValue] = []
    @Published var waitingLoaded = false
    @Published var droppedWork: [JSONValue] = []
    func loadDroppedWork() async {
        if let details = await workLoop("dropped"), let items = details["items"]?.array { droppedWork = items }
    }
    @Published var workBatchBusy = false
    func loadWaitingWork() async {
        if let details = await workLoop("waiting"), let items = details["items"]?.array {
            waitingWork = items; waitingLoaded = true
        } else { waitingLoaded = false }
    }
    func changeWorkCard(_ task: TaskRow, action: String, fields: [String: String] = [:]) async -> Bool {
        guard workBatchAvailable, !workBatchBusy else { return false }
        workBatchBusy = true
        defer { workBatchBusy = false }
        var current = task
        for attempt in 0...1 {
            var op: [String: String] = ["id": current.id, "action": action, "expectedText": current.text, "expectedRevision": current.workRevision]
            op.merge(fields) { _, new in new }
            if await workLoop("batch", body: ["domain": current.domain, "ops": [op]]) != nil {
                if let stage = fields["workStage"] { workActivity.recordStageChange(current, to: stage) }
                if fields["workStage"] == "complete" { workHandoffStore?.settleCompleted(workID: current.workSourceID) }
                await loadWorkTasks(force: true); await loadWaitingWork(); await loadDroppedWork()
                return true
            }
            guard attempt == 0, workLoopError?.contains("task_revision_changed") == true || workLoopError?.contains("Task file changed") == true else { return false }
            await loadWorkTasks(force: true); await loadWaitingWork(); await loadDroppedWork()
            let all = workTasks + (waitingWork + droppedWork).compactMap(TaskRow.init)
            guard let fresh = all.first(where: { $0.workSourceID == task.workSourceID }), fresh.text == task.text, fresh.workStage == task.workStage else {
                workLoopError = "This card changed. Review it before applying the decision."; return false
            }
            current = fresh
        }
        return false
    }

    @Published var workUndoBatch: String?
    @Published var workLoopError: String?
    /// 0.5.337 (loop audit W1): the work-loop actions this server answered 404 for. The shipped server has only the four
    /// Intake routes, so these are a missing feature there, never an error; the views hide what needs them.
    @Published var workLoopUnsupported: Set<String> = []
    /// The server has the work-loop routes (read once per server version from `decisions`, a read-only GET). nil: not
    /// known yet. Undo is offered only when true.
    @Published var workLoopAvailable: Bool?
    private var workLoopProbedFor: String?
    var workUndoAvailable: Bool { WorkLoopSupport.undoOffered(available: workLoopAvailable, unsupported: workLoopUnsupported) }
    /// `acceptUnsupported`: the caller reads `unsupported` itself (Skip all's single-item fallback); every other caller gets
    /// nil, with no error, so an older server never shows a red line.
    func workLoop(_ action: String, body: [String: Any]? = nil, acceptUnsupported: Bool = false) async -> [String: JSONValue]? {
        do {
            let payload = try body.map { try JSONSerialization.data(withJSONObject: $0) }
            let response = try await helper.run(["work-loop", "--action", action], timeout: 40, stdinData: payload)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            if WorkLoopSupport.unsupported(response.details) {
                workLoopUnsupported.insert(action); workLoopError = nil
                return acceptUnsupported ? response.details : nil
            }
            workLoopError = nil
            return response.details
        } catch { workLoopError = error.localizedDescription; return nil }
    }
    /// Once per server version: does this server have the work-loop routes? A transport failure leaves it unknown.
    func probeWorkLoopIfNeeded() async {
        let server = status.version ?? ""
        guard workLoopAvailable == nil || workLoopProbedFor != server else { return }
        let kept = workLoopError
        let answer = await workLoop("decisions", acceptUnsupported: true)
        workLoopError = kept
        guard let answer else { return }
        workLoopProbedFor = server
        workLoopAvailable = !WorkLoopSupport.unsupported(answer)
        if workLoopAvailable == true { workLoopUnsupported.remove("undo") }
    }
    func undoWorkIntake() async {
        guard let batch = workUndoBatch else { return }
        await undoWorkIntake(batchId: batch)
    }

    /// One decision's undo through `/api/work-intake/undo` (work-loop `undo`). nil when the server confirmed it, else why
    /// not. 0.5.337: Today's "Dismissed. Undo" sends its own row's undo id here, never whatever was decided last.
    @discardableResult
    func undoWorkIntake(batchId: String) async -> String? {
        guard await workLoop("undo", body: ["batchId": batchId]) != nil else {
            if workLoopUnsupported.contains("undo") { return WorkLoopSupport.undoMissing }
            return workLoopError ?? "Undo did not go through. Refresh and try again."
        }
        if workUndoBatch == batchId { workUndoBatch = nil }
        workIntakeDismissedIDs = TodayDismissals.afterUndo(workIntakeDismissedIDs, batchId: batchId)
        await loadWorkIntake(); await loadWorkTasks(force: true)
        return nil
    }

    /// Accept makes the link or the card on the server (one locked write); dismiss is remembered there. 0.5.337: returns
    /// the answer (WorkIntakeResolveResult) for Today's rows; Work's own callers ignore it, and its behaviour is unchanged.
    @discardableResult
    func resolveWorkIntake(_ item: WorkIntakeItem, accept: Bool) async -> WorkIntakeResolveResult {
        guard !workIntakeBusyIDs.contains(item.id) else { return .busy }
        workIntakeBusyIDs.insert(item.id)
        defer { workIntakeBusyIDs.remove(item.id) }
        var failure: String?
        var result = WorkIntakeResolveResult.busy
        do {
            let payload = try JSONSerialization.data(withJSONObject: ["id": item.id, "action": accept ? "accept" : "dismiss"])
            // Longer than the helper's own 60-second request, so the helper can report a timeout itself.
            let response = try await helper.run(["work-intake-resolve"], timeout: 75, stdinData: payload)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            if let at = response.details["item"]?.object?["resolution"]?.object?["at"]?.string {
                workUndoBatch = item.id + ":" + at
            }
            result = WorkIntakeResolveResult(details: response.details, message: response.message, itemID: item.id, accept: accept)
            if !accept, case .changed = result { workIntakeDismissedIDs.insert(item.id) }
        } catch {
            failure = error.localizedDescription
            // The code is what Today logs (never the reason's words): the server said no, or the helper got no answer.
            var code = "transport"
            if let helperError = error as? HelperClientError, case .commandFailed = helperError { code = "refused" }
            result = .refused(error.localizedDescription, code: code)
        }
        await loadWorkIntake()
        if let failure { workIntakeError = failure }  // the refresh must not hide why the change was refused
        else if accept { await loadWorkTasks(force: true) }
        return result
    }

    // MARK: Optional decision provider. No selection or key is persisted in Control.
    private var decisionReadGeneration = UUID()
    @Published var decisionSettings: DecisionProviderSettings?
    @Published var decisionSettingsAvailable: Bool?
    @Published var decisionBusy = false
    @Published var decisionMessage: String?
    @Published var subQKeyStatus: SubQKeyStatus?
    @Published var subQKeyBusy = false
    @Published var subQKeyMessage: String?

    /// `quiet`: a read the ⌘K panel makes (0.5.362). It says nothing in Settings, leaves what Settings shows alone when the server cannot answer
    /// or says it has no decision settings, and never supersedes a read or a change that Settings has in flight: it takes the generation as it
    /// is, so a later Settings read or change discards it instead of the other way round.
    func loadDecisionSettings(quiet: Bool = false) async {
        if !quiet { decisionMessage = nil }
        let generation = quiet ? decisionReadGeneration : UUID()
        if !quiet { decisionReadGeneration = generation }
        do {
            let response = try await helper.run(["decision-provider-status"], timeout: 25)
            guard decisionReadGeneration == generation else { return }
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            if response.details["available"]?.bool == false {
                if !quiet { decisionSettingsAvailable = false; decisionSettings = nil }
                return
            }
            guard let settings = DecisionProviderSettings(details: response.details) else {
                throw HelperClientError.commandFailed("The server returned unsupported decision settings.")
            }
            decisionSettings = settings; decisionSettingsAvailable = true
        } catch {
            guard decisionReadGeneration == generation, !quiet else { return }
            decisionSettings = nil; decisionSettingsAvailable = nil
            decisionMessage = error.localizedDescription
        }
    }

    func setDecisionProvider(workflow: String?, selection: String) async {
        guard !decisionBusy, let settings = decisionSettings, let body = settings.patch(workflow: workflow, selection: selection) else { return }
        decisionBusy = true; decisionMessage = nil; decisionReadGeneration = UUID()
        defer { decisionBusy = false }
        do {
            let data = try JSONEncoder().encode(JSONValue.object(body))
            let response = try await helper.run(["decision-provider-set"], timeout: 25, stdinData: data)
            if response.details["reason"]?.string == "decision_settings_conflict" {
                await loadDecisionSettings()
                decisionMessage = decisionSettings == nil
                    ? "Settings changed elsewhere and could not be reloaded. Refresh before choosing again."
                    : "Settings changed elsewhere. Latest settings are shown; review and select again."
                return
            }
            guard response.ok, let saved = DecisionProviderSettings(details: response.details) else {
                throw HelperClientError.commandFailed(response.message)
            }
            decisionReadGeneration = UUID(); decisionSettings = saved; decisionSettingsAvailable = true
            decisionMessage = "Saved. The next decision request uses these settings. Existing assessments keep their original source."
        } catch {
            await loadDecisionSettings()
            decisionMessage = "Could not confirm the change: " + error.localizedDescription
        }
    }

    func loadSubQKeyStatus() async {
        do {
            let response = try await helper.run(["subq-status"], timeout: 20)
            guard response.ok, response.details["available"]?.bool != false else {
                throw HelperClientError.commandFailed(response.message)
            }
            subQKeyStatus = SubQKeyStatus(details: response.details)
        } catch { subQKeyStatus = nil; subQKeyMessage = error.localizedDescription }
    }

    func saveSubQKey(_ key: String) async -> Bool {
        guard !subQKeyBusy else { return false }
        subQKeyBusy = true; subQKeyMessage = nil
        defer { subQKeyBusy = false }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["key": key.trimmingCharacters(in: .whitespacesAndNewlines)])
            let response = try await helper.run(["subq-key-set"], timeout: 45, stdinData: data)
            guard response.ok, response.details["available"]?.bool != false else { throw HelperClientError.commandFailed(response.message) }
            subQKeyStatus = SubQKeyStatus(details: response.details)
            await loadDecisionSettings()
            subQKeyMessage = "Key accepted and saved. Provider choices were not changed."
            return true
        } catch { subQKeyMessage = error.localizedDescription; return false }
    }

    func removeSubQKey() async {
        guard !subQKeyBusy else { return }
        subQKeyBusy = true; subQKeyMessage = nil
        defer { subQKeyBusy = false }
        do {
            let response = try await helper.run(["subq-key-clear"], timeout: 20)
            guard response.ok, response.details["available"]?.bool != false else { throw HelperClientError.commandFailed(response.message) }
            subQKeyStatus = SubQKeyStatus(details: response.details)
            await loadDecisionSettings()
            subQKeyMessage = subQKeyStatus?.configured == true ? "Saved key removed. A server environment key is still active." : "Saved SubQ key removed."
        } catch { subQKeyMessage = error.localizedDescription }
    }

    // MARK: Jev key (server 6.57.0). The key goes to the server once and is never read back.
    @Published var jevStatus: JevStatus?
    @Published var jevBusy = false
    @Published var jevMessage: String?

    func loadJevStatus() async {
        do {
            let response = try await helper.run(["jev-status"], timeout: 20)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            jevStatus = JevStatus(details: response.details)
            if jevStatus?.available == false { jevMessage = response.message }
        } catch { jevMessage = error.localizedDescription }
    }

    /// Validated live by the server before it is saved. Returns true when saved.
    func saveJevKey(_ key: String) async -> Bool {
        guard !jevBusy else { return false }
        jevBusy = true; jevMessage = nil
        defer { jevBusy = false }
        do {
            let payload = try JSONSerialization.data(withJSONObject: ["key": key.trimmingCharacters(in: .whitespacesAndNewlines)])
            let response = try await helper.run(["jev-key-set"], timeout: 45, stdinData: payload)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            jevStatus = JevStatus(details: response.details.merging(["available": .bool(true)]) { old, _ in old })
            // Server 6.57.0: a saved key wins over any .env, so a successful save is the key in use.
            jevMessage = jevStatus?.source == "config" ? "Key accepted and saved. It is in use now."
                : "Key accepted and saved, but the server reports another key in use."
            return true
        } catch { jevMessage = error.localizedDescription; return false }
    }

    func removeJevKey() async {
        guard !jevBusy else { return }
        jevBusy = true; defer { jevBusy = false }
        do {
            let response = try await helper.run(["jev-key-clear"], timeout: 20)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            jevStatus = JevStatus(details: response.details.merging(["available": .bool(true)]) { old, _ in old })
            jevMessage = jevStatus?.configured == true ? "Saved key removed. A key from a .env file is in use now." : "Saved key removed."
        } catch { jevMessage = error.localizedDescription }
    }

    // MARK: People on a Work task's source meetings (attendees and action-item owners).
    @Published var workMeetingPeople: [String: WorkMeetingPeople] = [:]
    @Published var workMeetingPeopleFailed: Set<String> = []
    private var workMeetingPeopleLoading: Set<String> = []
    private var workMeetingPeopleGeneration: [String: UUID] = [:]

    func loadWorkMeetingPeople(_ reference: WorkMeetingReference, force: Bool = false) async {
        let key = reference.recordId
        guard force || (workMeetingPeople[key] == nil && !workMeetingPeopleLoading.contains(key)) else { return }
        let generation = UUID(); workMeetingPeopleGeneration[key] = generation
        workMeetingPeopleLoading.insert(key)
        if force { workMeetingPeople.removeValue(forKey: key); workMeetingPeopleFailed.remove(key) }
        defer { if workMeetingPeopleGeneration[key] == generation { workMeetingPeopleLoading.remove(key) } }
        do {
            let response = try await helper.run(["meeting-library-detail", "--domain", reference.domain, "--month", reference.month,
                                                 "--filename", reference.filename], timeout: 30)
            // Only the exact saved record: a renamed or merged meeting must not lend its people to this task.
            guard !Task.isCancelled, workMeetingPeopleGeneration[key] == generation else { return }
            guard response.ok, let detail = LibraryMeetingDetail(.object(response.details)), detail.recordId == reference.recordId else {
                workMeetingPeopleFailed.insert(key); return
            }
            workMeetingPeople[key] = WorkMeetingPeople(recordID: key, attendees: detail.attendees, actionItems: detail.actionItems)
            workMeetingPeopleFailed.remove(key)
        } catch {
            // Scrolling the row away cancels the read; that is not a failure, and the row asks again when shown.
            guard !(error is CancellationError), !Task.isCancelled, workMeetingPeopleGeneration[key] == generation else { return }
            workMeetingPeopleFailed.insert(key)
        }
    }

    /// "Try again" on a meeting whose people could not be read.
    func retryWorkMeetingPeople(_ reference: WorkMeetingReference) async {
        workMeetingPeopleFailed.remove(reference.recordId)
        await loadWorkMeetingPeople(reference, force: true)
    }

    /// Dismiss several items (Review → "Skip all from older meetings"), then refresh once. Stops at the first refusal.
    func dismissWorkIntake(_ items: [WorkIntakeItem]) async {
        let ids = Array(Set(items.map(\.id)).subtracting(workIntakeBusyIDs)).sorted()
        guard !ids.isEmpty else { return }
        workIntakeBusyIDs.formUnion(ids)
        defer { workIntakeBusyIDs.subtract(ids) }
        for offset in stride(from: 0, to: ids.count, by: 200) {
            let batch = UUID().uuidString
            let chunk = Array(ids[offset..<min(offset + 200, ids.count)])
            guard let result = await workLoop("dismiss", body: ["ids": chunk, "action": "dismiss", "batchId": batch], acceptUnsupported: true) else { break }
            if result["unsupported"]?.bool == true {
                // Only the helper's actual HTTP 404 enables the old single-item route.
                for id in chunk {
                    do {
                        let payload = try JSONSerialization.data(withJSONObject: ["id": id, "action": "dismiss"])
                        let response = try await helper.run(["work-intake-resolve"], timeout: 75, stdinData: payload)
                        guard response.ok else { throw HelperClientError.commandFailed(response.message) }
                    } catch { workIntakeError = error.localizedDescription; await loadWorkIntake(); return }
                }
            } else { workUndoBatch = batch }
        }
        await loadWorkIntake()
    }

    /// 0.5.254 fix pass 1 (QA W1, Miles approved Q1): stamps a card's work identity on its task before the card's first
    /// file is saved, so a later rename outside COS keeps the card's id and its files. It is the Work stage write the
    /// board already makes, with the stage the card has: task_write runs `metadata.setdefault("workIdentity", ...)` on
    /// every Work write. No server change. A task already carrying an identity other than its row id was stamped by an
    /// earlier rename through COS, and is left alone. False when the card is not on the board or the write failed.
    /// QA round 2: on a read-only board nothing is written (the file comes in with a note instead), and the board is read
    /// once afterwards, in the background (the task's revision changed), never twice and never before the file is in.
    func stampWorkIdentity(_ workID: String) async -> Bool {
        guard workBoardWritable, let task = workTasks.first(where: { $0.workSourceID == workID }),
              task.workMetadataError == nil, !task.workRevision.isEmpty else { return false }
        if task.workIdentity != task.id { return true }
        let payload: [String: Any] = ["domain": task.domain, "id": task.id, "expectedText": task.text, "expectedRevision": task.workRevision,
                                      "workStage": task.checked ? "complete" : task.workStage]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let response = try? await helper.run(["work-set-stage"], timeout: 30, stdinData: body), response.ok else { return false }
        Task { [weak self] in await self?.loadWorkTasks(force: true) }
        return true
    }

    func setWorkStage(_ task: TaskRow, stage: String) async throws {
        guard TaskRow.workStages.contains(stage) else { throw HelperClientError.invalidResponse("Unsupported Work stage.") }
        // 0.5.259: noted for Recent activity once the write is accepted, before the board is read again.
        try await mutateWorkTask(task, command: "work-set-stage", extra: ["workStage": stage]) { [weak self] in
            self?.workActivity.recordStageChange(task, to: stage)
        }
        if stage == "complete" { workHandoffStore?.settleCompleted(workID: task.workSourceID) }
    }

    func createMeetingTask(domain: String, text: String, meeting: WorkMeetingReference) async throws -> String {
        let payload: [String: Any] = ["domain": domain, "text": text, "meeting": meeting.json]
        let response = try await helper.run(["work-create-meeting-task"], timeout: 35,
            stdinData: try JSONSerialization.data(withJSONObject: payload))
        guard response.ok, response.details["linked"]?.bool == true,
              let id = response.details["id"]?.string, id.range(of: "^[a-f0-9]{12}$", options: .regularExpression) != nil,
              let identity = response.details["workIdentity"]?.string ?? response.details["id"]?.string,
              identity.range(of: "^[a-f0-9]{12}$", options: .regularExpression) != nil,
              response.details["workID"]?.string == "task:\(domain):\(identity)" else {
            throw HelperClientError.invalidResponse("Task creation could not be verified. Keep the same name and meeting when retrying.")
        }
        // Save acknowledgement survives a failed list refresh; never create a second task to repair a read.
        await loadWorkTasks(force: true)
        return "task:\(domain):\(identity)"
    }

    func linkWorkMeeting(_ task: TaskRow, meeting: WorkMeetingReference) async throws {
        try await mutateWorkTask(task, command: "work-link-meeting", extra: ["meeting": meeting.json])
    }

    private func mutateWorkTask(_ task: TaskRow, command: String, extra: [String: Any], saved: (() -> Void)? = nil) async throws {
        guard workBoardWritable else { throw HelperClientError.invalidResponse("This server does not support Work board changes. Update the server and refresh.") }
        guard task.workMetadataError == nil, !task.workRevision.isEmpty else {
            throw HelperClientError.invalidResponse(task.workMetadataError ?? "This task has no current Work revision. Refresh before changing it.")
        }
        var payload: [String: Any] = ["domain": task.domain, "id": task.id, "expectedText": task.text, "expectedRevision": task.workRevision]
        for (key, value) in extra { payload[key] = value }
        let response = try await helper.run([command], timeout: 30, stdinData: try JSONSerialization.data(withJSONObject: payload))
        guard response.ok else { throw HelperClientError.commandFailed(response.message) }
        saved?()
        await loadWorkTasks(force: true)
        if let error = workTasksError {
            throw HelperClientError.commandFailed("Change saved, but refreshing Work failed: " + error)
        }
        await loadTasks(force: true)
    }

    func loadTasks(force: Bool = false) async {
        if let inflight = tasksLoadInFlight {
            if !force { return }
            await inflight.value
        }
        tasksLoadGeneration += 1
        let generation = tasksLoadGeneration
        let work = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoadTasks()
        }
        tasksLoadInFlight = work
        await work.value
        if tasksLoadGeneration == generation {
            tasksLoadInFlight = nil
        }
    }

    /// The tasks read's helper timeout (0.5.343: named, so the Tasks build-up waits at least this long).
    static let tasksHelperTimeout: TimeInterval = 30

    private func performLoadTasks() async {
        tasksLoading = true
        defer { tasksLoading = false }
        do {
            let response = try await helper.run(["tasks", "--limit", "30"], timeout: Self.tasksHelperTimeout)
            tasks = (response.details["tasks"]?.array ?? []).compactMap(TaskRow.init)
            tasksError = nil
        } catch {
            tasksError = error.localizedDescription
        }
    }

    func captureTask(domain: String, text: String, runAt: String? = nil) async throws {
        var args = ["task-capture", "--domain", domain, "--section", "inbox"]
        if let runAt, !runAt.isEmpty { args += ["--run-at", runAt] }
        do {
            _ = try await helper.run(args, timeout: 30, stdinData: Data(text.utf8))
            tasksError = nil
            await loadTasks(force: true)
            if workTasksRequested { await loadWorkTasks(force: true) }
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    func scheduleTask(id: String, domain: String, runAt: String) async throws {
        do {
            _ = try await helper.run(
                ["task-schedule", "--id", id, "--domain", domain, "--run-at", runAt],
                timeout: 30
            )
            tasksError = nil
            await loadTasks(force: true)
            if workTasksRequested { await loadWorkTasks(force: true) }
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    func saveWorkTaskEdits(_ task: TaskRow, text: String, doneWhen: String) async throws {
        guard workTaskEditAvailable else {
            throw HelperClientError.commandFailed("Task editing is unavailable. Refresh availability; if it stays unavailable, update the configured task bridge.")
        }
        guard task.workMetadataError == nil, !task.workRevision.isEmpty else {
            throw HelperClientError.commandFailed("This task’s saved details need refreshing or repair. Your draft has not been saved.")
        }
        let body = try JSONSerialization.data(withJSONObject: ["domain": task.domain, "id": task.id,
            "expectedText": task.text, "expectedRevision": task.workRevision, "text": text, "doneWhen": doneWhen])
        let response = try await helper.run(["work-edit-task"], timeout: 30, stdinData: body)
        guard response.ok, response.details["workIdentity"]?.string == task.workIdentity,
              response.details["id"]?.string?.count == 12, response.details["workRevision"]?.string?.count == 64 else {
            throw HelperClientError.commandFailed("Task save could not be verified. Refresh before trying again.")
        }
        await loadWorkTasks(force: true)
        if let error = workTasksError { throw HelperClientError.commandFailed("Task changes were saved, but refreshing Work failed: " + error) }
        await loadTasks(force: true)
    }

    func setTaskText(id: String, domain: String, text: String) async throws {
        do {
            _ = try await helper.run(
                ["task-set-text", "--id", id, "--domain", domain, "--text", text],
                timeout: 30
            )
            tasksError = nil
            await loadTasks(force: true)
            if workTasksRequested { await loadWorkTasks(force: true) }
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    func setTaskStage(id: String, domain: String, stage: String) async throws {
        do {
            _ = try await helper.run(
                ["task-set-stage", "--id", id, "--domain", domain, "--stage", stage],
                timeout: 30
            )
            tasksError = nil
            await loadTasks(force: true)
            if workTasksRequested { await loadWorkTasks(force: true) }
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    /// Empty clears the finish line, which re-blocks Run now.
    func setTaskDoneWhen(id: String, domain: String, doneWhen: String) async throws {
        do {
            _ = try await helper.run(
                ["task-set-done-when", "--id", id, "--domain", domain, "--done-when", doneWhen],
                timeout: 30
            )
            tasksError = nil
            await loadTasks(force: true)
            if workTasksRequested { await loadWorkTasks(force: true) }
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    func setTaskChecked(id: String, domain: String, checked: Bool) async throws {
        do {
            var args = ["task-check", "--id", id, "--domain", domain]
            if !checked { args.append("--uncheck") }
            _ = try await helper.run(args, timeout: 30)
            tasksError = nil
            await loadTasks(force: true)
            if workTasksRequested { await loadWorkTasks(force: true) }
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    func moveTask(id: String, domain: String, section: String) async throws {
        do {
            _ = try await helper.run(
                ["task-move", "--id", id, "--domain", domain, "--section", section],
                timeout: 30
            )
            tasksError = nil
            await loadTasks(force: true)
            if workTasksRequested { await loadWorkTasks(force: true) }
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    /// Replace the configured domain list. Names go as repeated --name flags so a
    /// domain containing a space needs no escaping.
    func saveDomains(_ names: [String]) async throws {
        do {
            var args = ["set-domains"]
            for name in names { args.append(contentsOf: ["--name", name]) }
            let response = try await helper.run(args, timeout: 30)
            let parsed = (response.details["domains"]?.array ?? []).compactMap(DomainOption.init)
            if !parsed.isEmpty { domainOptions = parsed }
            tasksError = nil
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    func runTask(id: String, domain: String) async throws {
        do {
            _ = try await helper.run(["task-run", "--id", id, "--domain", domain], timeout: 30)
            tasksError = nil
            await loadTasks(force: true)
        } catch {
            tasksError = error.localizedDescription
            throw error
        }
    }

    /// Helper `session-pet-live` reads the session-list cache and overlays
    /// `/api/claude-sessions` (timeout+2). It no longer waits on the 7-day walk.
    private static let petLiveHelperTimeout: TimeInterval = 12 + 2 + 5
    private static let claudeSessionsQuickTimeout: TimeInterval = 8
    static let claudeSessionsFreshTimeout: TimeInterval = 60
    private var claudeSessionsLoadInFlight: Task<Void, Never>?
    private var claudeSessionsCacheSavedAt: Date?

    /// Whether the pet's jump-to-session can work right now. Published so the
    /// toggle can say so BEFORE a click fails rather than after.
    @Published var petJumpTrusted = AXIsProcessTrusted()

    func refreshPetJumpTrust() {
        petJumpTrusted = AXIsProcessTrusted()
    }

    /// Ask for Accessibility at the moment the pet is switched on.
    ///
    /// `ensureAccessibilityTrust` also asks, but it lives inside the jump, so
    /// the first time anyone hears about this permission is a click that
    /// already failed with an error. Queen hit exactly that. Anyone enabling
    /// the pet wants the jump, and they are already in Settings, so ask here.
    func requestPetJumpAccessibility() {
        refreshPetJumpTrust()
        guard !petJumpTrusted else { return }
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        refreshPetJumpTrust()
        guard !petJumpTrusted else { return }
        openAccessibilitySettings()
    }

    func setPetEnabled(_ enabled: Bool) {
        petEnabled = enabled
        petSessionsReadState = enabled ? .pending : .off
        UserDefaults.standard.set(enabled, forKey: Self.petEnabledKey)
        if enabled {
            requestPetJumpAccessibility()
            Task { await loadPetSessions() }
        } else {
            petSessions = []
            petExpanded = false
            petCompletionsExpanded = false
            petHoverTask?.cancel()
            petHoverRevealed = false
            // Baseline dies with the poll: the next enable must seed, not diff
            // against a snapshot from before the gap. Persisted chips stay.
            lastAuthoritativeRaw = nil
            petFocusID = nil
            petNotice = nil
            petCompleting = false
            petCompletionTask?.cancel()
            petCompletionTask = nil
            cancelOpenPetsThumbs()
        }
    }

    func setPetSizePreset(_ preset: PetSizePreset) {
        var next = petSize
        if preset == .custom, next.preset != .custom {
            next.customPixels = next.pixels
        }
        next.preset = preset
        persistPetSize(next)
    }

    func setPetCustomPixels(_ pixels: Int) {
        var next = petSize
        next.preset = .custom
        next.customPixels = PetSize.clamp(pixels)
        persistPetSize(next)
    }

    private func persistPetSize(_ size: PetSize) {
        petSize = size
        UserDefaults.standard.set(size.preset.rawValue, forKey: Self.petSizeKey)
        UserDefaults.standard.set(size.customPixels, forKey: Self.petSizePixelsKey)
    }

    private func schedulePetNoticeExpiry() {
        petNoticeTask?.cancel()
        petNoticeTask = nil
        guard let notice = petNotice, !notice.isEmpty else { return }
        petNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.petNotice == notice else { return }
                self.petNotice = nil
            }
        }
    }

    var petCharacterFactor: CGFloat { PetCharacterScale.factor(petCharacterPercent) }
    var petAnimationSpeedFactor: Double { PetAnimationSpeed.factor(petAnimationSpeedPercent) }

    /// Select a shipped animated character. Kept separate from the OpenPets
    /// install path because that gallery's attribution and licence note cover
    /// its own still art, not COS's bundled packs.
    func useBundledCharacter(_ character: BundledPetCharacter) {
        let directory = PetSpriteStore.supportDirectory()
        guard PetSpriteStore.bundledCharacterURL(character) != nil else {
            petNotice = "This build does not carry \(character.displayName)."
            NSLog("COSControl bundled-character install failed: missing %@", character.folderName)
            return
        }
        PetSpriteStore.removeAll(from: directory)
        if PetSpriteStore.installBundledCharacter(id: character.id, into: directory) {
            UserDefaults.standard.set(
                Self.petDefaultArtGeneration,
                forKey: Self.petDefaultArtGenerationKey
            )
            petNotice = nil
        } else {
            petNotice = "Could not use \(character.displayName)."
            NSLog("COSControl bundled-character install failed after clearing %@", directory.path)
        }
        loadPetSprite()
    }

    func restoreDefaultCharacter() {
        resetPetSprite()
        if !PetSpriteStore.seedStarterDefault(into: PetSpriteStore.supportDirectory()) {
            petNotice = "Could not restore Cloud Puff. Try again."
        }
        loadPetSprite()
    }

    /// Always the BUNDLED art, and one FRAME of it. Reading the installed idle
    /// pose showed whichever pack owns idle right now, so the row labelled
    /// "Jedi Miles Windu" displayed a different character; reading the bundled
    /// file raw showed the whole strip squeezed into 44pt. Resolve its filename
    /// AND frame count from the same state-map entry, then cache the first frame.
    private var bundledCharacterThumbCache: [String: NSImage] = [:]
    func bundledCharacterThumb(for character: BundledPetCharacter) -> NSImage? {
        if let cached = bundledCharacterThumbCache[character.id] { return cached }
        let made: NSImage? = {
            guard let folder = PetSpriteStore.bundledCharacterURL(character) else { return nil }
            return PetSpriteStore.galleryThumbnail(in: folder)
        }()
        if let made { bundledCharacterThumbCache[character.id] = made }
        return made
    }

    /// Exact secondary clips for the one ambient playlist pose. Running and
    /// duel carry their complete causal stories in their own strips. Using an
    /// exact lookup prevents a missing calm clip from resolving through a
    /// live-state fallback into signal or higher-session artwork.
    func petRestClips(for pose: PetSpritePose) -> [PetSpriteClip] {
        return PetSpriteStore.restPoses(for: pose, stateMap: petStateMap)
            .map { PetSpriteClip(frames: petSpriteKit.exactFrames(for: $0), frameInterval: petFrameInterval(for: $0)) }
            .filter { $0.frames.count > 1 }
    }

    func petFrameInterval(for pose: PetSpritePose) -> Double {
        let count = petSpriteKit.frames(for: pose).count
        return petFrameIntervals[pose] ?? pose.frameInterval(forFrames: count)
    }

    func petRenderScale(for pose: PetSpritePose) -> CGFloat {
        petRenderScales[pose] ?? 1
    }

    func setPetCharacterPercent(_ value: Int) {
        let clamped = PetCharacterScale.clamp(value)
        guard clamped != petCharacterPercent else { return }
        petCharacterPercent = clamped
        UserDefaults.standard.set(clamped, forKey: Self.petCharacterPercentKey)
    }

    func setPetCalmMotion(_ enabled: Bool) {
        guard enabled != petCalmMotion else { return }
        petCalmMotion = enabled
        UserDefaults.standard.set(enabled, forKey: Self.petCalmMotionKey)
    }

    /// One choice across both flags, so the menu and settings can never show
    /// Calm checked while No motion is what the pet is doing.
    func setPetMotion(_ motion: PetMotion) {
        setPetCalmMotion(motion.calm)
        guard motion.still != petNoMotion else { return }
        petNoMotion = motion.still
        UserDefaults.standard.set(motion.still, forKey: Self.petNoMotionKey)
    }

    func setClockStyle(_ style: ClockStyle) {
        guard style != clockStyle else { return }
        clockStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: ClockStyle.defaultsKey)
    }

    func setPetAnimationSpeedPercent(_ value: Int) {
        let clamped = PetAnimationSpeed.clamp(value)
        guard clamped != petAnimationSpeedPercent else { return }
        petAnimationSpeedPercent = clamped
        UserDefaults.standard.set(clamped, forKey: Self.petAnimationSpeedPercentKey)
    }

    func loadPetSprite() {
        let directory = PetSpriteStore.supportDirectory()
        // Bundle starter art for offline first launch. A previous choice,
        // including the empty drawn-robot selection, stays chosen.
        if !UserDefaults.standard.bool(forKey: Self.petDefaultSeededKey),
           PetSpriteStore.seedStarterDefault(into: directory) {
            UserDefaults.standard.set(true, forKey: Self.petDefaultSeededKey)
        }
        if UserDefaults.standard.integer(forKey: Self.petDefaultArtGenerationKey)
            < Self.petDefaultArtGeneration {
            let refresh = PetSpriteStore.refreshRecognizedBundledDefault(into: directory)
            // Generation 4 landed four-frame combat strips on the three
            // bundled Jedi; generation 5 upgraded recognized Miles V7 installs
            // to V15. Generation 7 promotes the retained four-frame Jedi packs
            // to their complete stories. Generation 8 promotes recognized Miles
            // V15 installs to V15.1 and lands its pack-owned idle scale.
            // Generation 9 removes Elara V1's oversized white saber matte.
            // Generation 10 raises the stock Miles idle presentation from 2x
            // to 3x while leaving a manually-authored scale untouched.
            // Generation 11 installs the approved V15.2 combat stories,
            // including the complete 23-frame counterclockwise swarm sequence.
            // Generation 13 promotes the approved 25-frame V15.3 clockwise
            // spin into a continuous reverse-grip strike and visible saber flip.
            // Generation 14 lands the 26-frame V15.4 continuity polish and
            // normalizes recognized stock 2x/3x idle to the approved 1.30x.
            // Generation 15 promotes all three exact-stock Jedi to their
            // approved eight-frame idle and four authored combat stories.
            // Generation 18 keeps every V15 checkpoint, adds four approved
            // 110ms bridge poses across Three and Four-plus, and raises the
            // recognized stock Miles idle from 1.30x to 1.45x.
            // Generation 19 lands the approved Three-session footwork and
            // strike repair, including the immediate severed-droid beat.
            // Generation 20 (0.5.316) promotes any recognized stock Miles pack
            // to the whole V12.6 pack (all ten poses); an install that already
            // IS V12.6 reports .current and is left untouched.
            // Generation 22 (0.5.325) promotes the EXACT stock V12.6 map (or any earlier recognized stock Miles pack)
            // to V14 timing-v2 with its three shuffled casts per combat state, every rotation layer copied and checked
            // before the map changes. V14 already installed, under flat or rotation/ subfolder names, is .current.
            // Generation 23 (0.5.328, Miles 2026-10-19) promotes a stock V14 (its four strips byte-identical to the retained
            // ones, layers flat or under rotation/) or V12.6 to Jedi V1.5: four Session 1 casts, traveling bolts and the
            // 18/14-frame signal bridges. Nothing is deleted; V14's files stay on disk. V1.5 already installed is .current.
            // Generation 24 (0.5.341) promotes exact stock Nia, Elara and Rowan to Jedi 360 V2,
            // including validated Retina rotation layers. Custom art, cadence and Windu stay chosen.
            // Generation 25 promotes exact stock Miles V15 to Illustrated V1.1,
            // with all thirteen casts and full 50fps recovery/entrance timing.
            // Generation 26 refreshes exact stock Illustrated V1.1 with the
            // matching illustrated idle, meditation and relaxed patrol art.
            // Generation 27 retimes the two Windu run bursts as one consistent cadence;
            // the impact, recovery, cast entrances, and ambient art remain unchanged.
            // Generation 28 (0.5.360) moves exact stock Windu Motion V1 (0.5.350 to 0.5.359, generation 27) to Motion V2,
            // which drops the stray wreck fragment after the strike. Installs already on 27 skip this block, so the
            // number must rise whenever a bundled state map changes. Tests/pet-art-generation-pins.py fails when it does not.
            // Generation 29 (0.5.368) moves exact stock Windu Motion V2 (0.5.360 to 0.5.367, generation 28), and every earlier
            // recognized stock map, to Motion V13: the working strike cuts through the droid and each half flies off its own
            // way, and trio takes the approved Session 3 V4 strips. Only the working and trio rows change; the V2 files stay.
            // Generation 30 (0.5.371, Miles 2026-11-05 "looks great lets install it") moves exact stock Motion V13 (0.5.368 to
            // 0.5.370, generation 29), and every earlier recognized stock map, to Windu V25 Session 1: the 0.5.365 run and
            // deflection with right-facing recovery art for frames 92 to 113. Only the working row changes (20 new strips; its
            // body and entry layers are the existing Motion V2 and Illustrated V1 ones); the V13 files stay for rollback.
            // Re-running the block is a no-op for every current pack, a chosen still, a custom cast or interval,
            // and the drawn robot; only an exact retained stock map of a bundled character is promoted.
            let bundledRefresh = PetSpriteStore.refreshRecognizedBundledCharacter(
                into: directory
            )
            if case let .refreshed(upgraded) = bundledRefresh {
                NSLog("COSControl landed complete story art on %@", upgraded)
            }
            if refresh != .failed && bundledRefresh != .failed {
                UserDefaults.standard.set(
                    Self.petDefaultArtGeneration,
                    forKey: Self.petDefaultArtGenerationKey
                )
            }
        }
        if let url = PetSpriteStore.existingSpriteURL(in: directory) {
            petCustomSprite = NSImage(contentsOf: url)
        } else {
            petCustomSprite = nil
        }
        petStateMap = PetSpriteStore.loadStateMap(in: directory)
        petCastPoses = PetSpriteStore.castPoses(in: directory)
        let poses = PetSpriteStore.loadPoseFrames(in: directory, stateMap: petStateMap, displayScale: petArtScale,
                                                  castPoses: petCastPoses)
        petFrameIntervals = PetSpriteStore.loadFrameIntervals(in: directory)
        petRenderScales = PetSpriteStore.loadRenderScales(in: directory)
        var cinematic: [NSImage] = []
        let cinematicURL = directory.appendingPathComponent(PetSpriteStore.cinematicFileName)
        if let image = NSImage(contentsOf: cinematicURL),
           let cg = PetSpriteStrip.raster(image) {
            // The stored count is truth; the aspect guess (996/256 -> 3 over a
            // 4-cell strip) sliced every frame mid-cell and bled half-droids.
            let frames = PetSpriteStore.cinematicFrameCount(in: directory)
                ?? PetSpriteStrip.clampFrames(max(2, cg.width / max(cg.height, 1)))
            cinematic = PetSpriteStrip.slice(image, frames: frames)
        }
        // New art (or a new display scale): the casts reload for the pose on screen only.
        petRotationLoad?.cancel()
        petRotationGeneration += 1
        petRotationPose = nil
        petRotationLoad = nil
        petRotationRetryAfter = 0
        petShownPose = nil
        petSpriteKit = PetSpriteKit(fallback: petCustomSprite, poses: poses, cinematic: cinematic, rotations: [:])
        ensurePetRotation(for: petSpritePose)
    }

    var petLedger: PetLedger {
        PetLedger.resolve(sessions: petSessions, completions: petCompletions)
    }

    var petSpritePose: PetSpritePose {
        PetSpritePose.resolve(
            sessionCount: petSessions.count,
            workingCount: petSessions.filter(\.isPetWorking).count,
            waitingCount: petSessions.filter(ClaudeSession.needsAPerson).count,
            focusState: petFocusSession?.state,
            completing: petCompleting,
            attention: !(petNotice ?? "").isEmpty,
            errored: petFocusSession?.state == "error",
            calm: petCalmMotion
        )
    }

    func petSpriteFrameCount(_ pose: PetSpritePose) -> Int {
        PetSpriteStore.loadStateMap(in: PetSpriteStore.supportDirectory())[pose]?.frames
            ?? pose.defaultFrameCount
    }

    func choosePetSprite() {
        let panel = NSOpenPanel()
        panel.title = "Session pet sprite"
        panel.message = "One PNG for every state that has no strip. Pixel art stays sharp."
        panel.prompt = "Use sprite"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .gif, .jpeg, .tiff, .webP]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installPetSprite(from: url)
    }

    func choosePetSprite(for pose: PetSpritePose) {
        let panel = NSOpenPanel()
        panel.title = "\(pose.title) sprite"
        panel.message = "PNG strip for \(pose.title.lowercased()). Horizontal frames play as a loop."
        panel.prompt = "Use sprite"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .gif, .jpeg, .tiff, .webP]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installPetSprite(from: url, pose: pose)
    }

    func choosePetSpritePack() {
        let panel = NSOpenPanel()
        panel.title = "Sprite pack"
        panel.message = "Folder with a manifest, V2 Windu boards, or idle/search/combat strips."
        panel.prompt = "Install pack"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .directory, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installPetSpritePack(from: url)
    }

    func installPetSprite(from url: URL, pose: PetSpritePose? = nil) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let directory = PetSpriteStore.supportDirectory()
            if let pose {
                // A named pose is a deliberate single-pose override. Everything
                // else the user installed stays.
                _ = try PetSpriteStore.installPose(
                    pose,
                    from: url,
                    frames: pose.defaultFrameCount,
                    into: directory
                )
            } else {
                // No pose means "this image IS my pet now". The plain sprite is
                // only the last-resort fallback in PetSpriteKit.frames(for:),
                // so any pose an earlier pack owns would keep rendering and the
                // pick would silently do nothing. Clear first, then install.
                // Validate the SOURCE before clearing. install() ran its own
                // size/type guards after the copy, so rejecting an oversized
                // PNG deleted the user's character and gave them nothing back.
                try PetSpriteStore.assertInstallable(url)
                PetSpriteStore.removeAll(from: directory)
                let dest = try PetSpriteStore.install(from: url, into: directory)
                petCustomSprite = NSImage(contentsOf: dest)
            }
            loadPetSprite()
        } catch {
            self.error = error.localizedDescription
            petNotice = error.localizedDescription
        }
    }

    func installPetSpritePack(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            try PetSpriteStore.installPack(from: url)
            loadPetSprite()
        } catch {
            self.error = error.localizedDescription
            petNotice = error.localizedDescription
        }
    }

    func setPetSpriteFrames(_ pose: PetSpritePose, frames: Int) {
        PetSpriteStore.setFrames(pose, frames: frames, in: PetSpriteStore.supportDirectory())
        loadPetSprite()
    }

    func resetPetSprite() {
        PetSpriteStore.removeAll(from: PetSpriteStore.supportDirectory())
        // Dismissals persist across relaunch, so a reset that left them in
        // place would hide rows on a pet the user just reset.
        petDismissals = PetDismissals()
        savePetDismissals()
        lastAuthoritativeRaw = nil
        petCompletionsExpanded = false
        petCustomSprite = nil
        petSpriteKit = PetSpriteKit()
        petCompleting = false
        petCompletionTask?.cancel()
        petCompletionTask = nil
    }

    private static let openPetsHelperTimeout: TimeInterval = 12

    func loadOpenPetsCatalog() async {
        guard !openPetsLoading else { return }
        if !openPetsRows.isEmpty { return }
        openPetsLoading = true
        openPetsUnavailable = false
        defer { openPetsLoading = false }
        do {
            let response = try await helper.run([
                "openpets-catalog",
                "--current-version", Self.currentVersion,
            ], timeout: Self.openPetsHelperTimeout)
            openPetsRows = (response.details["rows"]?.array ?? []).compactMap(OpenPetsCatalogRow.init)
            openPetsStale = response.details["stale"]?.bool == true
            openPetsUnavailable = openPetsRows.isEmpty
        } catch is CancellationError {
            return
        } catch {
            if openPetsRows.isEmpty { openPetsUnavailable = true }
        }
    }

    func prefetchOpenPetsThumb(id: String, preview: String) {
        guard openPetsThumbs[preview] == nil, openPetsThumbTasks[preview] == nil else { return }
        openPetsThumbTasks[preview] = Task { [weak self] in
            await self?.openPetsThumbGate.acquire()
            defer { Task { await self?.openPetsThumbGate.release() } }
            guard let self, !Task.isCancelled else { return }
            do {
                let response = try await self.helper.run([
                    "openpets-thumb",
                    "--id", id,
                    "--url", preview,
                    "--current-version", Self.currentVersion,
                ], timeout: Self.openPetsHelperTimeout)
                guard let path = response.details["path"]?.string,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let image = NSImage(data: data) else { return }
                await MainActor.run {
                    self.openPetsThumbs[preview] = image
                    self.openPetsThumbTasks[preview] = nil
                }
            } catch {
                await MainActor.run { self.openPetsThumbTasks[preview] = nil }
            }
        }
    }

    func cancelOpenPetsThumbs() {
        openPetsThumbTasks.values.forEach { $0.cancel() }
        openPetsThumbTasks.removeAll()
    }

    func installOpenPetsThumb(id: String, preview: String) async {
        do {
            let response = try await helper.run([
                "openpets-thumb",
                "--id", id,
                "--url", preview,
                "--current-version", Self.currentVersion,
            ], timeout: Self.openPetsHelperTimeout)
            guard let path = response.details["path"]?.string else {
                petNotice = "Pet gallery unavailable right now."
                return
            }
            installPetSprite(from: URL(fileURLWithPath: path))
        } catch is CancellationError {
            return
        } catch {
            petNotice = "Pet gallery unavailable right now."
        }
    }

    func loadPetSessions(force: Bool = false) async {
        await petSessionReads.run(force: force) { await self.fetchPetSessions(force: force) }
    }

    private func fetchPetSessions(force: Bool) async {
        guard petEnabled else {
            petSessionsReadState = .off
            if !petSessions.isEmpty { petSessions = [] }
            return
        }
        // Activity may seed the figure before the first live reply, never certify it as a current live inventory.
        if lastAuthoritativeRaw == nil, petSessions.isEmpty, !claudeSessions.isEmpty {
            applyPetSessions(ClaudeSession.petVisibleSessions(in: claudeSessions))
        }
        // Periodic polls may coalesce with Activity; explicit Refresh waits and reads live state again.
        if !force, claudeSessionsLoading, !petSessions.isEmpty { return }
        petSessionsReadState = .pending
        do {
            let response = try await helper.run(["session-pet-live"], timeout: Self.petLiveHelperTimeout)
            guard !Task.isCancelled else { throw CancellationError() }
            guard petEnabled else { petSessionsReadState = .off; return }
            guard response.ok, let rows = response.details["sessions"]?.array else {
                throw HelperClientError.commandFailed(response.message)
            }
            let decoded = rows.compactMap(ClaudeSession.init)
            guard decoded.count == rows.count else { throw HelperClientError.commandFailed("Live sessions could not be read.") }
            let state = TodaySummary.liveSessionReadState(complete: response.details["liveReadComplete"]?.bool)
            petSessionsReadState = state
            // Partial local activity may still update the figure, but only a fresh server read retires stamps.
            let keepWarmIDs = Set(decoded.filter(\.isKeepWarm).map(\.id))
            applyPetSessions(
                ClaudeSession.petVisibleSessions(in: decoded),
                authoritative: state == .answered,
                suppressedIDs: keepWarmIDs
            )
        } catch {
            petSessionsReadState = petEnabled ? .failed : .off
            // Keep the last snapshot. A timeout must not flash the pet away or claim a complete Today read.
        }
    }

    /// `authoritative` gates the prune. `loadPetSessions` applies TWICE per
    /// poll: once from `claudeSessions`, which only ActivityWindow refreshes and
    /// which goes stale the moment Activity closes, and once from the live
    /// helper. Pruning on the stale pass deleted a dismissal because the row was
    /// merely absent from an old snapshot, and the live pass then handed the row
    /// straight back -- so a drop silently undid itself within one poll. Only a
    /// list we know is current may retire a stamp.
    private func applyPetSessions(
        _ sessions: [ClaudeSession],
        authoritative: Bool = false,
        suppressedIDs: Set<String> = []
    ) {
        // 0.5.250: the pet marks Work sessions too, so a Work New session is never a "Scheduled job" there, and the
        // ledger never records it as a scheduled run.
        let sessions = ClaudeSession.markingWork(sessions, workSessionIDs: workSessionIDs, runningWorkSessionIDs: runningWorkSessionIDs)
        petSessionsRaw = sessions
        // 0.5.235: the row's queued count is the server's word; when it moves
        // under an open card, the card's list follows without a click.
        if let target = petComposeTarget,
           let row = sessions.first(where: { $0.id == target.id }),
           row.queuedTurns != petQueuedTurns.filter(\.isWaiting).count {
            loadPetQueue()
        }
        if authoritative { petDismissals.prune(against: sessions) }
        if authoritative {
            // Suppress ids HIDDEN by hides() on either snapshot — never raw
            // stamp keys: a dismissed row that ran again has a leftover stamp
            // but hides() false, and that finish must still emit.
            let hidden = Set(((lastAuthoritativeRaw ?? []) + sessions)
                .filter { petDismissals.hides($0) }.map(\.id))
            let blocked = hidden.union(suppressedIDs)
            if let previous = lastAuthoritativeRaw {
                let fresh = PetCompletionDetector.diff(
                    previous: previous, current: sessions, suppressedIDs: blocked
                )
                mergeCompletions(fresh, previous: previous, current: sessions)
                // 0.5.229: a scheduled job run that stopped running joins Sessions' Scheduled jobs today.
                let runs = ScheduledJobLedger.record(existing: scheduledJobRuns, previous: previous, current: sessions)
                if runs != scheduledJobRuns {
                    scheduledJobRuns = runs
                    saveScheduledJobRuns()
                }
                let working = sessions.filter(\.isPetWorking).count
                let waiting = sessions.filter(ClaudeSession.needsAPerson).count
                if !fresh.isEmpty && working == 0 && waiting == 0 {
                    beginPetCompletion()
                } else if working > 0 {
                    petCompleting = false
                    petCompletionTask?.cancel()
                    petCompletionTask = nil
                }
            } else {
                // First authoritative poll after launch/enable: seed only.
                reconcilePersistedChips(with: sessions)
            }
            lastAuthoritativeRaw = sessions
        }
        petSessions = petDismissals.filter(sessions)
        // Matches the view's own reachability predicate: the list stays open
        // while dismissal stamps remain, because the restore row inside it is
        // the ONLY way back to a dropped session. Closing on petSessions
        // alone slammed it shut under the cursor every 20s (QA, 2026-08-31).
        if petSessions.isEmpty && petDismissals.stamps.isEmpty {
            petExpanded = false
        }
        if let petFocusID,
           !petSessions.contains(where: { $0.id == petFocusID }),
           !petCompletions.contains(where: { $0.id == petFocusID }) {
            self.petFocusID = nil
        }
    }

    private func mergeCompletions(
        _ fresh: [PetCompletion], previous: [ClaudeSession], current: [ClaudeSession]
    ) {
        petCompletions = PetCompletionDetector.apply(
            existing: petCompletions, fresh: fresh, previous: previous, current: current
        )
        savePetCompletions()
        if petCompletions.isEmpty { petCompletionsExpanded = false }
    }

    /// Launch-time seed: chips whose session is running or waiting again are
    /// stale — drop them. No new emits from a seed.
    private func reconcilePersistedChips(with sessions: [ClaudeSession]) {
        let active = Set(sessions.filter { $0.isPetWorking || ClaudeSession.needsAPerson($0) }.map(\.id))
        let before = petCompletions.count
        petCompletions.removeAll { active.contains($0.id) }
        if petCompletions.count != before { savePetCompletions() }
        if petCompletions.isEmpty { petCompletionsExpanded = false }
    }

    func markPetCompletionSeen(id: String) {
        guard let i = petCompletions.firstIndex(where: { $0.id == id }),
              !petCompletions[i].seen else { return }
        petCompletions[i].seen = true
        savePetCompletions()
    }

    /// The finished list's x, mirroring the live list's drop control (Miles,
    /// 2026-08-30). Clears ONE chip and persists; the detector's per-id diff
    /// only re-emits if that session runs and finishes again, so a cleared
    /// entry stays cleared. An emptied list closes rather than pinning an
    /// empty card over the figure.
    func clearPetCompletion(_ row: PetCompletion) {
        let before = petCompletions.count
        petCompletions.removeAll { $0.id == row.id }
        guard petCompletions.count != before else { return }
        savePetCompletions()
        if petCompletions.isEmpty { petCompletionsExpanded = false }
    }

    /// Clear the whole finished list at once. Same contract as the single-row
    /// clear: persist, and close a list that has nothing left to show rather
    /// than pinning an empty card over the figure.
    func clearAllPetCompletions() {
        guard !petCompletions.isEmpty else { return }
        petCompletions.removeAll()
        savePetCompletions()
        petCompletionsExpanded = false
    }

    /// Offered only once a row has been still for ten minutes, so the control
    /// never appears on a session mid-turn.
    func canDismissPetSession(_ session: ClaudeSession) -> Bool {
        PetDismissals.isDismissable(session)
    }

    func dismissPetSession(_ session: ClaudeSession) {
        guard canDismissPetSession(session) else { return }
        petDismissals.dismiss(session)
        savePetDismissals()
        applyPetSessions(petSessionsRaw)
    }

    func restorePetDismissals() {
        guard !petDismissals.stamps.isEmpty else { return }
        petDismissals = PetDismissals()
        savePetDismissals()
        applyPetSessions(petSessionsRaw)
    }

    private func savePetDismissals() {
        UserDefaults.standard.set(petDismissals.stamps, forKey: Self.petDismissedKey)
    }

    private func loadPetDismissals() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.petDismissedKey) as? [String: String]
        petDismissals = PetDismissals(stamps: stored ?? [:])
    }

    private static let scheduledJobRunsKey = "cos.scheduledJobRuns"

    func saveScheduledJobRuns(defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(scheduledJobRuns) else { return }
        defaults.set(data, forKey: Self.scheduledJobRunsKey)
    }

    /// 0.5.229. Only today's finished runs survive a relaunch.
    func loadScheduledJobRuns(defaults: UserDefaults = .standard) {
        guard let data = defaults.data(forKey: Self.scheduledJobRunsKey),
              let runs = try? JSONDecoder().decode([ScheduledJobRun].self, from: data) else {
            scheduledJobRuns = []
            return
        }
        scheduledJobRuns = ScheduledJobLedger.prune(runs)
    }

    private static let petCompletionsKey = "cos.sessionPetCompletions"

    /// Default Date strategy on purpose (timeIntervalSinceReferenceDate) — it
    /// matches the number already live under this key on Miles's machine.
    func savePetCompletions(defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(petCompletions) else { return }
        defaults.set(data, forKey: Self.petCompletionsKey)
    }

    func loadPetCompletions(defaults: UserDefaults = .standard) {
        let now = Date()
        guard let data = defaults.data(forKey: Self.petCompletionsKey),
              let rows = try? JSONDecoder().decode([PetCompletion].self, from: data) else {
            petCompletions = []
            return
        }
        var kept = rows.filter { !$0.id.isEmpty && !$0.sessionId.isEmpty }
        // The leaked test fixture predates the injected-suite rule; scrub it.
        kept.removeAll { $0.id == "claude:a" }
        // Collapse full/short-id twins persisted before canonicalization.
        kept = PetCompletionDetector.canonicalized(kept)
        kept.removeAll { now.timeIntervalSince($0.finishedAt) > PetCompletionDetector.maxAge }
        if kept.count > PetCompletionDetector.ringCap {
            kept.sort { $0.finishedAt > $1.finishedAt }
            kept = Array(kept.prefix(PetCompletionDetector.ringCap))
        }
        petCompletions = kept
    }

    private func beginPetCompletion() {
        petCompleting = true
        petCompletionTask?.cancel()
        petCompletionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2000))
            guard !Task.isCancelled else { return }
            self?.petCompleting = false
        }
    }

    var petFocusSession: ClaudeSession? {
        ClaudeSession.petPreferredFocus(in: petSessions, focusedID: petFocusID)
    }

    func openSessionInPlatform(_ session: ClaudeSession) {
        // 0.5.250: a session only the COS server may write (a scheduled job, or a Work New session still running its
        // first turn) opens in Control instead, whatever asked (the pet's figure, its Waiting jump, a row): importing it
        // into the app now would give it a second writer.
        guard !session.heldByServer else {
            if session.workRunning { petNotice = "Still running on the COS server. It opens in the app when the first reply is done." }
            openPetSessionInControl(session)
            return
        }
        if let line = KeyLanes.refusal(sessionID: session.sessionId) { platformOpenNotice = line; platformOpenFailed = true; return }
        guard !platformOpening else { return }
        platformOpenSessionID = session.id
        platformOpenNotice = "Opening session in its app…"
        platformOpenFailed = false
        platformOpening = true
        petFocusID = session.id
        markPetCompletionSeen(id: session.id)
        Task {
            await revealPetSession(session)
            platformOpenFailed = petNotice != nil && !petRevealSucceeded
            platformOpenNotice = petNotice ?? "Asked the app to open this session. If it did not appear, open the app and select the session there."
            platformOpening = false
        }
    }

    func openPetSessionInControl(_ session: ClaudeSession) {
        petFocusID = session.id
        markPetCompletionSeen(id: session.id)
        activityOpenSessionID = session.id
        activityOpenSection = .sessions
    }

    func petSession(id: String) -> ClaudeSession? {
        petSessions.first { $0.id == id }
            ?? claudeSessions.first { $0.id == id }
            ?? petCompletions.first { $0.id == id }.flatMap(ClaudeSession.fromCompletion)
    }

    // MARK: Session question card (0.5.388, D4 item 7)

    /// The questions live Claude sessions wait on (`waiting[]`, X1 contract v1). Empty on a server without it.
    @Published var sessionQuestions: [TodayHome.SessionQuestion] = []
    /// The last answer's outcome, by question key. Kept while the card shows; cleared with the question.
    @Published var sessionQuestionNotes: [String: TodayHome.AnswerOutcome] = [:]
    @Published var sessionQuestionSending: Set<String> = []
    /// One answer id per question and set of answers until the server settles it: a retry of the same answers replays,
    /// never doubles; different answers get a new id (TodayHome.reusableAnswerID).
    private var sessionQuestionAnswerIDs: [String: TodayHome.AnswerAttempt] = [:]
    private var sessionQuestionsReadAt: Date?
    /// The wait before the next read: 10 s while the server sends the list, 5 minutes when it does not.
    private var sessionQuestionsDelay: TimeInterval = TodayHome.questionsReadDelay(listPresent: true)
    static let sessionQuestionsMinSeconds: TimeInterval = 10

    func sessionQuestion(for session: ClaudeSession) -> TodayHome.SessionQuestion? {
        TodayHome.question(for: session, in: sessionQuestions)
    }

    /// Reads the list only while a Claude session is waiting, at most every 10 seconds. The helper lists WITHOUT a
    /// `client` (Tests/session-question-pins.py): Control never counts as an answering client, so it never changes
    /// when the server holds a question; it answers only what the glasses or phone already hold.
    func loadSessionQuestionsIfWaiting(force: Bool = false) async {
        let waiting = (claudeSessions + petSessionsRaw).contains { $0.provider == "claude" && TodayHome.isWaiting($0) }
        guard waiting else {
            if !sessionQuestions.isEmpty { sessionQuestions = [] }
            sessionQuestionNotes = [:]; sessionQuestionAnswerIDs = [:]
            return
        }
        if !force, let last = sessionQuestionsReadAt, Date().timeIntervalSince(last) < sessionQuestionsDelay { return }
        sessionQuestionsReadAt = Date()
        guard let response = try? await helper.run(["session-questions", "--op", "list"], timeout: 15), response.ok else { return }
        sessionQuestionsDelay = TodayHome.questionsReadDelay(listPresent: response.details["present"]?.bool == true)
        let next = (response.details["waiting"]?.array ?? []).compactMap(TodayHome.SessionQuestion.init)
        let keys = Set(next.map(\.key))
        sessionQuestionNotes = sessionQuestionNotes.filter { keys.contains($0.key) }
        sessionQuestionAnswerIDs = sessionQuestionAnswerIDs.filter { keys.contains($0.key) }
        if next != sessionQuestions { sessionQuestions = next }
    }

    /// `place`: where the prompt is ("in Claude", "in iTerm2", "at its prompt"), for the outcome lines.
    func answerSessionQuestion(_ question: TodayHome.SessionQuestion, picks: [TodayHome.QuestionPick], place: String) async {
        guard let held = question.heldId, !sessionQuestionSending.contains(question.key),
              let probe = TodayHome.answerBody(question, picks: picks, clientAnswerId: "control-probe"),
              let answers = TodayHome.answerSignature(probe) else { return }
        let answerID = TodayHome.reusableAnswerID(sessionQuestionAnswerIDs[question.key], answers: answers) ?? "control-" + UUID().uuidString.lowercased()
        guard let body = TodayHome.answerBody(question, picks: picks, clientAnswerId: answerID),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        sessionQuestionAnswerIDs[question.key] = TodayHome.AnswerAttempt(id: answerID, answers: answers)
        sessionQuestionSending.insert(question.key)
        defer { sessionQuestionSending.remove(question.key) }
        var outcome = TodayHome.AnswerOutcome.failed(TodayHome.answerUnconfirmed)
        if let response = try? await helper.run(["session-questions", "--op", "answer", "--id", held], timeout: 30, stdinData: data), response.ok {
            outcome = TodayHome.answerOutcome(status: response.details["httpStatus"]?.int ?? 0, error: response.details["error"]?.string,
                                              reason: response.details["reason"]?.string, place: place)
        }
        sessionQuestionNotes[question.key] = outcome
        if case .failed = outcome {} else { sessionQuestionAnswerIDs[question.key] = nil }
        await loadSessionQuestionsIfWaiting(force: true)
    }

    private func revealPetSession(_ session: ClaudeSession) async {
        petNotice = nil
        petRevealSucceeded = false
        var arguments = [
            "session-reveal",
            "--provider", session.provider,
            "--session", session.sessionId,
        ]
        if !session.workspace.isEmpty {
            arguments += ["--workspace", session.workspace]
        }
        do {
            let response = try await helper.run(arguments, timeout: 8)
            await jumpFromReveal(response, session: session)
        } catch {
            self.error = error.localizedDescription
            petNotice = error.localizedDescription
        }
    }

    /// Reveal must not use NSWorkspace completion handlers. Those run on
    /// `com.apple.launchservices.open-queue`. ControllerModel is @MainActor, so
    /// the 0.5.93 handler trapped (EXC_BREAKPOINT / dispatch_assert_queue) and
    /// quit Control instead of opening Cursor.
    ///
    /// Cursor `openMode=chat` must not open the workspace folder. That is the
    /// IDE. `--chat` is unused by Cursor's main process. `--glass` alone
    /// focuses the last window (the IDE). This path raises a Cursor Agents
    /// window when Accessibility can see one, then presses the Agents list
    /// row whose title matches the session name. It never matches that name
    /// against Cursor window titles. It does not activate every Cursor window.
    /// That raise is the IDE.
    ///
    /// Codex `openMode=thread` opens `codex://threads/<id>`. Opening the
    /// workspace folder only raises the last Codex tab.
    ///
    /// Claude `openMode=session` presses the Desktop sidebar row whose title
    /// matches the session name. Opening the workspace folder only raises the
    /// last Claude tab. Anthropic's Code link for an existing session is
    /// gated off; the documented Code link starts a new session.
    private func jumpFromReveal(_ response: HelperResponse, session: ClaudeSession) async {
        petNotice = nil
        let pid = response.details["pid"]?.int.map { pid_t($0) }
        let path = response.details["path"]?.string
        let appPath = response.details["app"]?.string
        let bundleId = response.details["bundleId"]?.string
        let openMode = response.details["openMode"]?.string ?? "app"
        let appURL = appPath.flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
        if openMode == "chat" {
            guard let appURL else {
                NSLog("COSControl cursor-jump: no Cursor.app path; did not open the folder")
                petNotice = "Could not find Cursor on this Mac, so this chat was not opened."
                return
            }
            // Pressing by NAME is only safe while the name identifies ONE agent.
            // The session index emits duplicates — measured 2026-09-01, two
            // Cursor rows both named "COS glasses session update" — and both
            // clear CursorAgentTabMatch.minimumCount, so the press takes
            // whichever row comes first and silently opens the wrong agent.
            // Opening the wrong session is worse than opening none: hand the
            // window over and say which one is theirs.
            let clash = PetRowIdentity.indistinguishable(
                petSessions.map { (id: $0.id, name: $0.name, workspace: $0.workspace) }
            ).contains(session.id)
            let clashHint: String? = clash
                ? session.createdDate.map {
                    "Opened Agents. Another agent shares this name — yours started \(PetRowIdentity.clockLabel($0))."
                  } ?? "Opened Agents. Another agent shares this name; pick it by hand."
                : nil
            await revealCursorAgentsWindow(
                appURL: appURL, bundleId: bundleId,
                agentTab: clash ? "" : session.name, clashHint: clashHint
            )
            return
        }
        if openMode == "thread" {
            await revealCodexThread(deepLink: response.details["deepLink"]?.string, appURL: appURL)
            return
        }
        // Terminal-hosted claude sessions jump to their TERMINAL, not Claude
        // Desktop. Classified on entrypoint + a terminal allowlist — NEVER on
        // tty presence (Claude Desktop itself owned ttys006 in the 2026-08-30
        // census). This branch TERMINATES: falling through past it would reach
        // the folder-open tail, the exact anti-pattern the claude reveal bans.
        let entrypoint = response.details["entrypoint"]?.string
        let procStart = response.details["procStart"]?.string
        if session.provider == "claude", let pid {
            let host = resolveHostApp(pid)
            let route = PetJumpRoute.route(
                entrypoint: entrypoint, hostBundleId: host?.bundleIdentifier
            )
            if route == .terminal, let host {
                // Recycled-pid gate: a stale session file whose pid now belongs
                // to something else must not raise it. nil = unknown = proceed.
                if PetJumpRoute.procStartMatches(
                    recorded: procStart, kernelSeconds: processStartSeconds(of: pid)
                ) == false {
                    NSLog("COSControl terminal-jump: pid %d failed the procStart gate; falling to sidebar", pid)
                } else {
                    let hostName = host.localizedName ?? "the terminal"
                    NSLog("COSControl terminal-jump: pid=%d entrypoint=%@ host=%@",
                          pid, entrypoint ?? "nil", host.bundleIdentifier ?? "nil")
                    if activateHostAppQuietly(host) {
                        postPetTerminalHint("Opened \(hostName). That session is in one of its tabs.")
                    } else {
                        petNotice = "Could not bring \(hostName) forward."
                    }
                    return
                }
            } else if entrypoint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "cli",
                      host == nil {
                // A live CLI pid whose chain resolves NO app: iTerm quit and
                // orphaned iTermServer, tmux, or sshd. Name the ancestor so
                // this never reads as a Desktop-sidebar miss.
                let comm = lastAncestorName(of: pid) ?? "its host"
                NSLog("COSControl terminal-jump: pid %d resolves no app; last ancestor %@", pid, comm)
                petNotice = "That session runs under \(comm), which Control cannot raise."
                return
            }
        }
        if openMode == "session" {
            // 0.5.241: Claude Desktop's own links, chosen by the helper (continue an existing Code
            // session, or import a finished transcript Work ran on the server). The sidebar press
            // stays for older Desktop builds and when no link applies.
            if let url = Self.claudeDesktopURL(response.details["deepLink"]?.string), NSWorkspace.shared.open(url) {
                return
            }
            if let notice = Self.claudeRevealNotice(response.details["revealReason"]?.string) {
                petNotice = notice
                return
            }
            await revealClaudeSession(appURL: appURL, bundleId: bundleId, sessionName: session.name)
            return
        }
        if let pid, activateProcess(pid) { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            if let path, FileManager.default.fileExists(atPath: path), let appURL {
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                _ = try await NSWorkspace.shared.open([folder], withApplicationAt: appURL, configuration: configuration)
                if let bundleId,
                   let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
                    _ = activateRunningApp(running)
                }
                return
            }
            if let appURL {
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
                if let bundleId,
                   let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
                    _ = activateRunningApp(running)
                }
                return
            }
        } catch {
            let message = error.localizedDescription
            self.error = message
            petNotice = message
            return
        }
        if let bundleId,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
            _ = activateRunningApp(running)
            return
        }
        let miss = "Could not open that session's app."
        error = miss
        petNotice = miss
    }

    /// Codex Desktop's documented local-thread jump. Do not open the workspace
    /// folder. That only raises the last tab. Do not start a blank Codex chat.
    private func revealCodexThread(deepLink: String?, appURL: URL?) async {
        if let raw = deepLink?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: raw),
           url.scheme?.lowercased() == "codex",
           codexThreadID(from: url) != nil,
           NSWorkspace.shared.open(url) {
            petNotice = "Asked Codex to open this session. If its tab did not appear, the conversation is available here in Control."
            petRevealSucceeded = true
            return
        }
        if let appURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            petNotice = "Could not open that thread in Codex. Its conversation is available here in Control."
            return
        }
        petNotice = "Could not open that Codex thread."
    }

    /// Claude Desktop has no working link for an existing Code session.
    /// Chromium hides the sidebar until AXManualAccessibility is on. Then
    /// press the Code radio, then the row whose title matches the session
    /// name. Do not match that name against Claude window titles. Do not
    /// open the workspace folder.
    /// Only the two Claude Desktop routes the helper builds; anything else is ignored.
    nonisolated static func claudeDesktopURL(_ link: String?) -> URL? {
        guard let link, let url = URL(string: link), url.scheme == "claude",
              (url.host == "code" && url.path == "/continue") || (url.host == "resume" && url.path.isEmpty) else { return nil }
        return url
    }

    /// Why Open in platform could not reach a Claude session, when the sidebar press cannot help either.
    nonisolated static func claudeRevealNotice(_ reason: String?) -> String? {
        switch reason {
        case "running": "This session is still running. Open it in Claude when it finishes."
        case "archived": "This session is archived in Claude. Unarchive it there to open it."
        case "no_transcript": "Claude has no transcript for this session anymore, so there is nothing to open."
        case "no_desktop": "Install and open Claude Desktop to open this session in its app."
        case "invalid": "This session has an incomplete ID. Refresh Sessions, then try again."
        default: nil
        }
    }

    private func revealClaudeSession(appURL: URL?, bundleId: String?, sessionName: String) async {
        func runningClaude() -> NSRunningApplication? {
            let ids = [bundleId, "com.anthropic.claudefordesktop"].compactMap { $0 }
            for id in ids {
                if let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                    return running
                }
            }
            return nil
        }
        if runningClaude() == nil, let appURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            try? await Task.sleep(for: .milliseconds(800))
        }
        guard let running = runningClaude() else {
            petNotice = "Could not open Claude."
            return
        }
        accessibilityResume = { [weak self] in
            Task { await self?.revealClaudeSession(appURL: appURL, bundleId: bundleId, sessionName: sessionName) }
        }
        guard ensureAccessibilityTrust() else { return }
        enableClaudeSidebarAccess(of: running)
        raiseFirstWindow(of: running)
        running.unhide()
        _ = running.activate(from: NSRunningApplication.current)
        try? await Task.sleep(for: .milliseconds(250))
        let firstCodeTab = pressClaudeCodeTab(of: running)
        try? await Task.sleep(for: .milliseconds(350))
        var scan = pressClaudeSessionRow(named: sessionName, of: running)
        if scan.pressed {
            running.unhide()
            _ = running.activate(from: NSRunningApplication.current)
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        let secondCodeTab = pressClaudeCodeTab(of: running)
        try? await Task.sleep(for: .milliseconds(250))
        scan = pressClaudeSessionRow(named: sessionName, of: running)
        if scan.pressed {
            running.unhide()
            _ = running.activate(from: NSRunningApplication.current)
            return
        }
        // Say which step failed. The old sentence was the same for a short
        // name, no AX windows, a too-deep sidebar, and a refused click, so a
        // report from another machine told us nothing.
        if !firstCodeTab && !secondCodeTab && scan.windows > 0 && scan.rowsSeen == 0 {
            NSLog("COSControl claude-jump: no Code radio and no rows; sidebar likely not exposed")
            petNotice = "Opened Claude but could not read its sidebar. \(Self.accessibilityRepairHint)"
            return
        }
        petNotice = scan.notice(want: sessionName.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func enableClaudeSidebarAccess(of app: NSRunningApplication) {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// macOS keys the Accessibility grant to this build's code signature, so
    /// after an update the Settings row can read ON while this process stays
    /// untrusted. Relaunching cannot repair that state, and toggling the row
    /// often does not either (0.5.267: the Developer ID switch re-keyed every
    /// grant). The repair that works is removing the entry and adding it again,
    /// which Settings > Session pet does in one click.
    ///
    /// Permission guide: in the app, the gate does not raise the system prompt; it hands the row to the guide, whose
    /// drag flow opens the pane with the floating bar, and the jump that asked (`accessibilityResume`, set by the caller
    /// just before the gate) runs again on its own once the grant is confirmed.
    private func ensureAccessibilityTrust() -> Bool {
        var trusted = AXIsProcessTrusted()
        if !trusted && !permissionGuideLive {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            trusted = AXIsProcessTrusted()
        }
        petJumpTrusted = trusted
        if !trusted {
            petNotice = "Drag COS Control into the Accessibility list that just opened. \(Self.accessibilityRepairHint)"
            openAccessibilitySettings()
        } else {
            accessibilityResume = nil
        }
        return trusted
    }

    /// The jump waiting on Accessibility, run again when the guide sees the grant.
    private var accessibilityResume: (@MainActor () -> Void)?
    /// What the bar names as waiting, when it is not the jump (0.5.318: dictation's Reset). Read once, with the resume.
    private var accessibilityFeature: String?
    /// The guide's live probes and drag flow exist only in the app, with background work on.
    private var permissionGuideLive: Bool {
        backgroundWorkEnabled && Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// One sentence for every place a stale Accessibility grant shows up.
    // "Session pet" is the classic section and the hub's card (in Pet), so it is right in both layouts.
    nonisolated static let accessibilityRepairHint = "Already on? Use Reset and add again in Settings, Session pet."

    /// 0.5.267: the repair for a grant that reads ON in System Settings while this build is untrusted. Removes COS
    /// Control's Accessibility entry (`tccutil reset Accessibility <bundle id>`, which touches only this app), asks
    /// macOS to add it again, and opens the pane so the person can turn the new entry on.
    func resetAccessibilityAndAddAgain() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.gotcos.control"
        Task { [weak self] in
            let status: Int32 = await Task.detached {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                process.arguments = ["reset", "Accessibility", bundleID]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return -1 }
                process.waitUntilExit()
                return process.terminationStatus
            }.value
            guard let self else { return }
            if status != 0 {
                NSLog("COSControl accessibility-reset: tccutil exited \(status) for \(bundleID)")
                self.notice = "Could not remove the old Accessibility entry. In the list that just opened, select COS Control, remove it with the minus button, then add it again with the plus button."
                self.openAccessibilitySettings()
                return
            }
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            self.refreshPetJumpTrust()
            self.openAccessibilitySettings()
            self.notice = self.petJumpTrusted
                ? "Accessibility is on again. Jump to session works."
                : "Removed COS Control's old Accessibility entry. Turn COS Control on in the list that just opened."
        }
    }

    /// Every "open the Accessibility pane" goes through the permission guide in the app: the exact pane plus the
    /// floating bar holding this copy's icon. A bare link only where the guide cannot run, or when already trusted.
    private func openAccessibilitySettings() {
        if permissionGuideLive {
            let resume = accessibilityResume
            accessibilityResume = nil
            let feature = accessibilityFeature ?? "Jump to your session"
            accessibilityFeature = nil
            if !permissionGuide.need(.accessibility, for: feature, resume: resume) { return }
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    /// What the floating bar says dictation is waiting for.
    nonisolated static let dictationAccessibilityFeature = "Dictate into Mac apps"

    /// 0.5.318: dictation's Allow… (the pet card, Settings). The same drag flow as the pet jump; `resume` runs once the
    /// bar sees the grant. Where the guide cannot run, macOS's prompt and then the bare pane.
    func requestDictationAccessibility(resume: @escaping @MainActor () -> Void) {
        switch PermissionAskRoute.decide(allowed: AXIsProcessTrusted(), guideLive: permissionGuideLive) {
        case .alreadyAllowed:
            resume()
        case .guide:
            if permissionGuide.need(.accessibility, for: Self.dictationAccessibilityFeature, resume: resume) { resume() }
        case .promptThenPane:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            if AXIsProcessTrusted() { resume(); return }
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
        }
    }

    /// 0.5.318: the dictation card's Reset, for a row that reads ON while this copy is not trusted. The 0.5.267 repair,
    /// which ends in the drag flow; dictation's `resume` waits on it beside any jump already waiting.
    func resetDictationAccessibility(resume: @escaping @MainActor () -> Void) {
        let waiting = accessibilityResume
        accessibilityResume = { waiting?(); resume() }
        accessibilityFeature = Self.dictationAccessibilityFeature
        resetAccessibilityAndAddAgain()
    }

    /// 0.5.318: THE System Audio Recording request, for Mute other apps, the mute fallback note and All Mac audio.
    /// macOS's own prompt first (SystemAudioPermission.request), since only an app that asked is listed under System
    /// Audio Recording Only; once that has been answered, the drag flow on the pane with this copy on the bar. Returns
    /// whether it is allowed now; `resume` runs once it is, now or when the bar sees it.
    @discardableResult
    func requestSystemAudio(for feature: String, wantsPane: Bool = false, resume: (@MainActor () -> Void)? = nil) async -> Bool {
        var fact = SystemAudioPermission.fact
        var step = SystemAudioAsk.step(fact, asked: false, wantsPane: wantsPane, guideLive: permissionGuideLive)
        if step == .prompt {
            let granted = await SystemAudioPermission.request()
            fact = granted ? .allowed : SystemAudioPermission.fact
            step = SystemAudioAsk.step(fact, asked: true, wantsPane: false, guideLive: permissionGuideLive)
        }
        switch step {
        case .done:
            resume?()
            return true
        case .guide:
            permissionGuide.drag(.systemAudio, for: feature, resume: resume)
        case .openPane, .prompt:
            NSWorkspace.shared.open(PermissionPane.systemAudio.settingsURL())
            if fact == .allowed { resume?() }
        }
        return fact == .allowed
    }

    @discardableResult
    private func raiseFirstWindow(of app: NSRunningApplication) -> Bool {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement],
              let window = windows.first else { return false }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return true
    }

    @discardableResult
    private func pressClaudeCodeTab(of app: NSRunningApplication) -> Bool {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        return pressClaudeCodeTab(from: element, depth: 0)
    }

    private func pressClaudeCodeTab(from element: AXUIElement, depth: Int) -> Bool {
        guard depth < 28 else { return false }
        let role = axString(element, kAXRoleAttribute as CFString) ?? ""
        if role == "AXMenuBar" { return false }
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                if pressClaudeCodeTab(from: child, depth: depth + 1) {
                    return true
                }
            }
        }
        guard role == "AXRadioButton" else { return false }
        let labels = [
            axString(element, kAXTitleAttribute as CFString),
            axString(element, kAXDescriptionAttribute as CFString),
            axString(element, kAXValueAttribute as CFString),
        ].compactMap { $0 }
        guard labels.contains(where: { $0.caseInsensitiveCompare("Code") == .orderedSame }) else {
            return false
        }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// Why a jump did not land. Four different failures used to return the same
    /// bare `false` and render the same sentence, so a report from another
    /// machine carried no information about which one happened. Queen hit this
    /// on 2026-08-29 with Accessibility correctly granted.
    struct ClaudeRowScan {
        var pressed = false
        var nameTooShort = false
        var windows = 0
        var rowsSeen = 0
        var deepestReached = 0
        var truncatedAtLimit = false
        var pressRefused = false
        var samples: [String] = []

        /// One short line for the pet bubble, naming the step that failed.
        func notice(want: String) -> String {
            if nameTooShort {
                return "\"\(want)\" is under the \(CursorAgentTabMatch.minimumCount)-character floor the matcher needs."
            }
            if windows == 0 {
                return "Claude returned no windows. \(ControllerModel.accessibilityRepairHint)"
            }
            if pressRefused {
                return "Found that session but Claude refused the click."
            }
            if truncatedAtLimit {
                return "Gave up \(deepestReached) levels into Claude's sidebar before finding \"\(want)\"."
            }
            return "Opened Claude. Scanned \(rowsSeen) rows, none matched \"\(want)\"."
        }

        static let depthLimit = 28
    }

    /// Press the Claude sidebar row for this session. Walk Claude windows
    /// only. Skip the window itself, the menu bar, text fields, and the
    /// row overflow menu. Never match the session name against window titles.
    @discardableResult
    private func pressClaudeSessionRow(named rawWant: String, of app: NSRunningApplication) -> ClaudeRowScan {
        var scan = ClaudeRowScan()
        let want = rawWant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard want.count >= CursorAgentTabMatch.minimumCount else {
            scan.nameTooShort = true
            NSLog("COSControl claude-jump: name %@ is under the %d-character match floor",
                  want, CursorAgentTabMatch.minimumCount)
            return scan
        }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            NSLog("COSControl claude-jump: AX returned no windows for pid %d", app.processIdentifier)
            return scan
        }
        scan.windows = windows.count
        for window in windows {
            if pressClaudeSessionRow(named: want, from: window, depth: 0, scan: &scan) {
                scan.pressed = true
                break
            }
        }
        NSLog("COSControl claude-jump: want=%@ windows=%d rows=%d deepest=%d truncated=%@ pressed=%@ samples=%@",
              want, scan.windows, scan.rowsSeen, scan.deepestReached,
              scan.truncatedAtLimit ? "YES" : "no", scan.pressed ? "YES" : "no",
              scan.samples.prefix(6).joined(separator: " | "))
        return scan
    }

    private func pressClaudeSessionRow(
        named want: String, from element: AXUIElement, depth: Int, scan: inout ClaudeRowScan
    ) -> Bool {
        if depth > scan.deepestReached { scan.deepestReached = depth }
        guard depth < ClaudeRowScan.depthLimit else {
            // The walk stopped here rather than because nothing matched. Without
            // this flag a too-deep sidebar is indistinguishable from a bad name.
            scan.truncatedAtLimit = true
            return false
        }
        let role = axString(element, kAXRoleAttribute as CFString) ?? ""
        if role == "AXMenuBar" || role == "AXTextField" || role == "AXTextArea"
            || role == "AXSearchField" || role == "AXPopUpButton" {
            return false
        }
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                if pressClaudeSessionRow(named: want, from: child, depth: depth + 1, scan: &scan) {
                    return true
                }
            }
        }
        if role == "AXWindow" || role == "AXApplication" || role == "AXStaticText"
            || role == "AXRadioButton" {
            return false
        }
        let labels = [
            axString(element, kAXTitleAttribute as CFString),
            axString(element, kAXDescriptionAttribute as CFString),
            axString(element, kAXValueAttribute as CFString),
        ].compactMap { $0 }
        if labels.contains(where: { $0.localizedCaseInsensitiveContains("More options")
            || $0.localizedCaseInsensitiveContains("New session in") }) {
            return false
        }
        // Count what we actually considered, and keep a few labels. "Scanned 0
        // rows" and "scanned 40 and none matched" are different bugs.
        if let first = labels.first(where: { !$0.isEmpty }) {
            scan.rowsSeen += 1
            if scan.samples.count < 6 {
                scan.samples.append(ClaudeSessionRowMatch.displayLabel(first))
            }
        }
        guard labels.contains(where: { ClaudeSessionRowMatch.matches($0, want: want) }) else {
            return false
        }
        if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success { return true }
        scan.pressRefused = true
        return false
    }

    private func codexThreadID(from url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        let thread: String
        if url.host?.lowercased() == "threads" {
            thread = parts.last ?? ""
        } else if parts.first?.lowercased() == "threads" {
            thread = parts.dropFirst().last ?? ""
        } else {
            return nil
        }
        let id = thread.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.count >= 8, id.lowercased() != "new" else { return nil }
        guard id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return id
    }

    /// Try Agents first, then activate Cursor, then click the Agents row whose
    /// title matches this session. Do not match that title against Cursor
    /// window titles. Do not spawn `--glass --new-window` while Cursor is
    /// already running.
    private func revealCursorAgentsWindow(
        appURL: URL, bundleId: String?, agentTab: String, clashHint: String? = nil
    ) async {
        func runningCursor() -> NSRunningApplication? {
            bundleId.flatMap {
                NSRunningApplication.runningApplications(withBundleIdentifier: $0).first
            }
        }
        if let running = runningCursor() {
            accessibilityResume = { [weak self] in
                Task { await self?.revealCursorAgentsWindow(appURL: appURL, bundleId: bundleId, agentTab: agentTab, clashHint: clashHint) }
            }
            guard ensureAccessibilityTrust() else { return }
            // Window EXISTENCE and activation success are different facts.
            // raiseCursorAgentsWindow returns activate()'s result, and
            // cooperative activation can be refused (see cursorFrontmostVerified),
            // so keying the New Agent press off it opened a composer against an
            // Agents window that was already on screen.
            let agentsWindowExists = cursorAgentsWindow(
                from: AXUIElementCreateApplication(running.processIdentifier)
            ) != nil
            var raised = raiseCursorAgentsWindow(of: running)
            if !agentsWindowExists {
                // Current Cursor (menu bar probed 2026-08-27) has no persistent
                // open-Agents-window command: "Window > Cursor Agents" is only the
                // open-window list entry. "File > New Agent" is the one command
                // that opens the Agents window.
                if pressCursorMenuItems(["New Agent", "Cursor Agents"], of: running) {
                    try? await Task.sleep(for: .milliseconds(700))
                    raised = raiseCursorAgentsWindow(of: running)
                }
            }
            _ = activateCursorAgentsApp(running)
            let fronted = await cursorFrontmostVerified(running)
            logCursorJump("running-branch", raised: raised, fronted: fronted, want: agentTab, of: running)
            guard raised || fronted else {
                petNotice = "Could not bring the Agents window forward."
                return
            }
            try? await Task.sleep(for: .milliseconds(350))
            // An ambiguous name never presses: the window is up, the user picks.
            if let clashHint {
                petNotice = clashHint
                return
            }
            if pressCursorAgentTab(named: agentTab, of: running) { return }
            if await searchAndPressCursorAgentTab(named: agentTab, of: running) { return }
            let want = agentTab.trimmingCharacters(in: .whitespacesAndNewlines)
            if want.count >= CursorAgentTabMatch.minimumCount {
                // The guard above already proved raised || fronted, so the
                // window IS up: the tab press is what failed. Saying otherwise
                // sends the user to fix a window that is on screen.
                petNotice = "Opened Agents. Could not select that tab."
            }
            return
        }
        spawnCursorAgentsWindow(appURL: appURL)
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(250))
            if let running = runningCursor(), raiseCursorAgentsWindow(of: running) {
                try? await Task.sleep(for: .milliseconds(350))
                _ = pressCursorAgentTab(named: agentTab, of: running)
                return
            }
        }
        if runningCursor() == nil {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.arguments = ["--glass", "--new-window"]
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(250))
                if let running = runningCursor(), raiseCursorAgentsWindow(of: running) {
                    try? await Task.sleep(for: .milliseconds(350))
                    _ = pressCursorAgentTab(named: agentTab, of: running)
                    return
                }
            }
        }
        petNotice = cursorAgentsMissNotice(
            trusted: AXIsProcessTrusted(),
            titles: runningCursor().map { cursorWindowTitles(of: $0) } ?? [],
            branch: "cold-start",
            spawned: true
        )
    }

    private func cursorWindowTitles(of app: NSRunningApplication) -> [String] {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return [] }
        var titles: [String] = []
        for window in windows {
            var titleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
                  let title = titleRef as? String, !title.isEmpty else { continue }
            titles.append(String(title.prefix(40)))
            if titles.count == 6 { break }
        }
        return titles
    }

    private func cursorAgentsMissNotice(
        trusted: Bool,
        titles: [String],
        branch: String,
        spawned: Bool
    ) -> String {
        // The detail is for a report, not for the person: it goes to the log, and the bubble says what to do.
        let ax = trusted ? "AX on" : "AX off"
        let titleBit = titles.isEmpty ? "no titles" : titles.joined(separator: " | ")
        let spawnBit = spawned ? "spawned" : "no spawn"
        NSLog("COSControl cursor-jump: Agents miss (\(branch); \(ax); \(titleBit); \(spawnBit))")
        if !trusted {
            return "Opened Cursor, but COS Control needs Accessibility to find this chat. \(Self.accessibilityRepairHint)"
        }
        return "Opened Cursor, but could not find this chat in its Agents window. Pick it from the Agents list in Cursor."
    }

    private func spawnCursorAgentsWindow(appURL: URL) {
        let cli = appURL.appendingPathComponent("Contents/Resources/app/bin/cursor")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { return }
        let proc = Process()
        proc.executableURL = cli
        proc.arguments = ["--glass", "--new-window"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    @discardableResult
    private func raiseCursorAgentsWindow(of app: NSRunningApplication) -> Bool {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = cursorAgentsWindow(from: element) else {
            return false
        }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return app.activate(from: NSRunningApplication.current)
    }

    private func cursorAgentsWindow(from app: AXUIElement) -> AXUIElement? {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return nil }
        for window in windows {
            var titleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
                  let title = titleRef as? String else {
                continue
            }
            if title.localizedCaseInsensitiveContains("Cursor Agents")
                || title.localizedCaseInsensitiveContains("Agents Window") {
                return window
            }
        }
        return nil
    }

    private func axString(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return ref as? String
    }

    /// Press the Agents list row for this session. Walk the Agents window
    /// only. Skip the window itself, the menu bar, and text fields. Never
    /// match the session name against Cursor window titles.
    @discardableResult
    private func pressCursorAgentTab(named rawWant: String, of app: NSRunningApplication) -> Bool {
        let want = rawWant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard want.count >= CursorAgentTabMatch.minimumCount else { return false }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = cursorAgentsWindow(from: element) else { return false }
        return pressCursorAgentTab(named: want, from: window, depth: 0)
    }

    private func pressCursorAgentTab(named want: String, from element: AXUIElement, depth: Int) -> Bool {
        guard depth < 24 else { return false }
        let role = axString(element, kAXRoleAttribute as CFString) ?? ""
        if role == "AXMenuBar" || role == "AXTextField" || role == "AXTextArea"
            || role == "AXSearchField" {
            return false
        }
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                if pressCursorAgentTab(named: want, from: child, depth: depth + 1) {
                    return true
                }
            }
        }
        if role == "AXWindow" || role == "AXApplication" {
            return false
        }
        let labels = [
            axString(element, kAXTitleAttribute as CFString),
            axString(element, kAXDescriptionAttribute as CFString),
            axString(element, kAXValueAttribute as CFString),
        ].compactMap { $0 }
        guard labels.contains(where: { CursorAgentTabMatch.matches($0, want: want) }) else {
            return false
        }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    @discardableResult
    private func pressCursorMenuItems(_ names: [String], of app: NSRunningApplication) -> Bool {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXMenuBarAttribute as CFString, &barRef) == .success else {
            return false
        }
        return pressMenuItem(named: names, from: barRef as! AXUIElement, depth: 0)
    }

    private func pressMenuItem(named names: [String], from element: AXUIElement, depth: Int) -> Bool {
        guard depth < 5 else { return false }
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef) == .success,
           let title = titleRef as? String,
           names.contains(where: { title.caseInsensitiveCompare($0) == .orderedSame }) {
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return false }
        for child in children {
            if pressMenuItem(named: names, from: child, depth: depth + 1) { return true }
        }
        return false
    }

    /// Raise Cursor without activating every window. That option brings the
    /// IDE forward on top of Agents.
    @discardableResult
    private func activateCursorAgentsApp(_ app: NSRunningApplication) -> Bool {
        app.unhide()
        return app.activate(from: NSRunningApplication.current)
    }

    /// Cooperative activation can be refused; only the frontmost check proves
    /// the window actually came forward. Retry briefly before reporting.
    private func cursorFrontmostVerified(_ app: NSRunningApplication) async -> Bool {
        for _ in 0..<8 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                return true
            }
            app.unhide()
            _ = app.activate(from: NSRunningApplication.current)
            try? await Task.sleep(for: .milliseconds(120))
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    /// The Agents list is Electron-virtualized: rows scrolled out of view are
    /// ABSENT from the AX tree, so a missing row is driven through the window's
    /// own Search affordance instead of a walk that cannot see it.
    private func searchAndPressCursorAgentTab(named rawWant: String, of app: NSRunningApplication) async -> Bool {
        let want = rawWant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard want.count >= CursorAgentTabMatch.minimumCount else { return false }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = cursorAgentsWindow(from: element),
              let search = findCursorSearchButton(from: window, depth: 0),
              AXUIElementPerformAction(search, kAXPressAction as CFString) == .success else {
            return false
        }
        // NEVER type on a timer alone. postToPid addresses the PROCESS, so if
        // the palette has not taken focus the session name lands wherever
        // Cursor is focused — including the user's open source file, which no
        // Escape undoes. Require a text-entry element first, and give up
        // silently rather than type into a document.
        guard await cursorTextFocusReady(app) else {
            postEscape(to: app.processIdentifier)
            return false
        }
        postKeyboardText(want, to: app.processIdentifier)
        try? await Task.sleep(for: .milliseconds(600))
        if let refreshed = cursorAgentsWindow(from: element),
           pressCursorAgentTab(named: want, from: refreshed, depth: 0) {
            // Leave Cursor's own Agents search as we found it; the query was
            // ours, and the user should not inherit a filtered list.
            try? await Task.sleep(for: .milliseconds(250))
            postEscape(to: app.processIdentifier)
            return true
        }
        postEscape(to: app.processIdentifier)
        return false
    }

    /// True only once Cursor's focused element is somewhere text can be typed.
    private func cursorTextFocusReady(_ app: NSRunningApplication) async -> Bool {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let entryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
        for _ in 0..<12 {
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
               let focused = focusedRef, CFGetTypeID(focused) == AXUIElementGetTypeID() {
                let focusedElement = focused as! AXUIElement
                var roleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(focusedElement, kAXRoleAttribute as CFString, &roleRef) == .success,
                   let role = roleRef as? String, entryRoles.contains(role) {
                    return true
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        NSLog("COSControl cursor-jump search-focus-timeout")
        return false
    }

    /// Depth matches pressCursorAgentTab's walker, which is the one probed to
    /// reach rows in this window; a shallower cap fails indistinguishably from
    /// "no search button".
    private func findCursorSearchButton(from element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 24 else { return nil }
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String, role == kAXButtonRole as String {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String,
               title.hasPrefix("Search") {
                return element
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        for child in children {
            if let hit = findCursorSearchButton(from: child, depth: depth + 1) { return hit }
        }
        return nil
    }

    /// Post UTF-16 units, not scalars: truncating a scalar to one UniChar
    /// corrupts every non-BMP character, so an emoji in a session title used
    /// to send garbage into Cursor's search box and match nothing.
    private func postKeyboardText(_ text: String, to pid: pid_t) {
        for unit in Array(text.utf16) {
            var chars = [unit]
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { continue }
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &chars)
            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &chars)
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }

    private func postEscape(to pid: pid_t) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) else { return }
        down.postToPid(pid)
        up.postToPid(pid)
    }

    /// Console breadcrumb so a field miss names its own cause
    /// (`log show --process "COS Control"`).
    private func logCursorJump(_ branch: String, raised: Bool, fronted: Bool, want: String, of app: NSRunningApplication) {
        let titles = cursorWindowTitles(of: app)
        NSLog("COSControl cursor-jump %@ raised=%d fronted=%d want=%@ windows=%@",
              branch, raised ? 1 : 0, fronted ? 1 : 0, want, titles.joined(separator: " | "))
    }

    @discardableResult
    func activateProcess(_ pid: pid_t) -> Bool {
        resolveHostApp(pid).map(activateRunningApp) ?? false
    }

    /// The ppid walk extracted from activateProcess so routing can CLASSIFY
    /// before anything activates. Preserves BOTH of the original success
    /// paths: the first `.regular` ancestor, else the pid's own app regardless
    /// of policy, else nil — behaviour-identical to the pre-split function.
    func resolveHostApp(_ pid: pid_t) -> NSRunningApplication? {
        var current = pid
        var seen = Set<pid_t>()
        for _ in 0..<12 {
            if !seen.insert(current).inserted { break }
            // Onboarding P1: COS Control is a regular (Dock) app now; it is never a session's host.
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                return app
            }
            guard let parent = parentProcessID(of: current), parent > 1 else { break }
            current = parent
        }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// Terminal-branch activation, deliberately WITHOUT sendReopenEvent (an
    /// NSAppleScript Apple Event at a never-granted target, synchronous on the
    /// main actor) and WITHOUT .activateAllWindows (raising every iTerm window
    /// is hostile in a 20-process setup, and two test slices already treat it
    /// as a smell).
    private func activateHostAppQuietly(_ app: NSRunningApplication) -> Bool {
        app.unhide()
        deminiaturizeWindows(of: app)
        return app.activate(from: NSRunningApplication.current, options: [])
    }

    /// kinfo_proc start time for the procStart liveness gate. Same sysctl
    /// idiom as parentProcessID below. nil = unknown = fail OPEN.
    private func processStartSeconds(of pid: pid_t) -> Int? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_un.__p_starttime
        guard tv.tv_sec > 0 else { return nil }
        return Int(tv.tv_sec)
    }

    @discardableResult
    private func activateRunningApp(_ app: NSRunningApplication) -> Bool {
        app.unhide()
        if let bundleId = app.bundleIdentifier {
            sendReopenEvent(bundleIdentifier: bundleId)
        }
        deminiaturizeWindows(of: app)
        return app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
    }

    /// Dock-click equivalent. `unhide()` does not restore miniaturized windows.
    private func sendReopenEvent(bundleIdentifier: String) {
        let escaped = bundleIdentifier
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application id "\(escaped)"
          reopen
          activate
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
    }

    private func deminiaturizeWindows(of app: NSRunningApplication) {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return }
        for window in windows {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }

    /// Name of the last non-app ancestor, for the no-host diagnostic
    /// (iTermServer / tmux / sshd). Best-effort.
    private func lastAncestorName(of pid: pid_t) -> String? {
        var current = pid
        var seen = Set<pid_t>()
        var lastName: String?
        for _ in 0..<12 {
            if !seen.insert(current).inserted { break }
            var name = [CChar](repeating: 0, count: 1024)
            if proc_name(current, &name, UInt32(name.count)) > 0 {
                lastName = String(cString: name)
            }
            guard let parent = parentProcessID(of: current), parent > 1 else { break }
            current = parent
        }
        return lastName
    }

    private func parentProcessID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let result = mib.withUnsafeMutableBufferPointer { buf -> Int32 in
            sysctl(buf.baseAddress, 4, &info, &size, nil, 0)
        }
        guard result == 0, size >= MemoryLayout<kinfo_proc>.stride else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 0 ? parent : nil
    }

    var isSessionQueryActive: Bool {
        sessionQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    func scheduleSessionSearch() {
        sessionSearchTask?.cancel()
        let trimmed = sessionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 2 {
            sessionSearchHits = []
            sessionSearchError = nil
            sessionSearching = false
            sessionSemanticReason = nil
            return
        }
        sessionSearchHits = SessionSearchHit.keywordHits(query: trimmed, sessions: claudeSessions)
        sessionSearchError = nil
        let id = UUID()
        sessionSearchID = id
        sessionSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, self?.sessionSearchID == id else { return }
            await self?.runSessionSearch(trimmed, id: id)
        }
    }

    private func mergeSessionHits(_ instant: [SessionSearchHit], _ remote: [SessionSearchHit]) -> [SessionSearchHit] {
        SessionSearchHit.merged(instant, remote)
    }

    private func runSessionSearch(_ query: String, id: UUID) async {
        sessionSearching = sessionSearchHits.isEmpty
        defer { if sessionSearchID == id { sessionSearching = false } }
        do {
            let response = try await helper.run(
                ["claude-sessions-search", "--query", query, "--limit", "20"],
                timeout: 12
            )
            guard sessionSearchID == id else { return }
            let remote = (response.details["hits"]?.array ?? []).compactMap(SessionSearchHit.init)
            sessionSearchHits = mergeSessionHits(sessionSearchHits, remote)
            sessionSemanticAvailable = response.details["semanticAvailable"]?.bool ?? false
            let reason = response.details["semanticReason"]?.string ?? ""
            sessionSemanticReason = reason.isEmpty ? nil : reason
            sessionSearchError = nil
        } catch is CancellationError {
            return
        } catch {
            guard sessionSearchID == id else { return }
            if sessionSearchHits.isEmpty {
                sessionSearchError = error.localizedDescription
            }
        }
    }

    var claudeSessionRouteActive: Bool {
        openClaudeRow != nil || claudeSessionDetail != nil || claudeSessionDetailLoading || claudeSessionDetailError != nil
    }

    func openClaudeSession(_ session: ClaudeSession) {
        claudeSessionDetailTask?.cancel()
        openClaudeRow = session
        claudeSessionDetail = nil
        claudeSessionDetailError = nil
        copyNote = nil
        resetSessionChat()
        // 0.5.229: a scheduled job keeps no transcript and nothing to continue; the pane shows its facts.
        guard !session.isScheduledJob else {
            claudeSessionDetailLoading = false
            sessionPreviews.clear()
            return
        }
        claudeSessionDetailTask = Task { [weak self] in
            await self?.fetchClaudeSessionDetail(session)
        }
        // 0.5.380: the session's file and image cards, from the server's own descriptors (no cards on an older server).
        sessionPreviews.load(provider: session.provider, sessionID: session.sessionId)
        prepareSessionChat(session)
        startSessionStream(session)
    }

    // MARK: - Live feed (0.5.233)
    //
    // One helper process per open pane (`session-stream`), read line by line off the
    // progress channel. Reconnect is bounded (three tries, 2/4/8 s) and resumes with
    // the last `id` so the server replays only what was missed; a seed clears the feed
    // (`SessionLiveFeed.applying`). Anything the stream cannot do (older server, capacity,
    // a socket that died and stayed dead) leaves the polled turns in charge and says so
    // in one line. Never a hot loop against a chatty session.
    static let sessionStreamRetryDelays: [UInt64] = [2, 4, 8]

    private func startSessionStream(_ session: ClaudeSession) {
        sessionStreamTask?.cancel()
        sessionFeed = nil
        sessionStreamTask = Task { [weak self] in
            var attempt = 0
            var after: String? = nil
            while !Task.isCancelled {
                let outcome = await self?.runSessionStream(session, after: after) ?? .stop("closed")
                guard !Task.isCancelled, self?.openClaudeRow?.id == session.id else { return }
                switch outcome {
                case .done:
                    return
                case .stop(let reason):
                    self?.markSessionFeedFallback(reason)
                    return
                case .retry(let lastID):
                    guard attempt < Self.sessionStreamRetryDelays.count else {
                        self?.markSessionFeedFallback("stream_lost")
                        return
                    }
                    after = lastID
                    let delay = Self.sessionStreamRetryDelays[attempt]
                    attempt += 1
                    self?.noteSessionFeedReconnecting()
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                }
            }
        }
    }

    private enum SessionStreamOutcome { case done, stop(String), retry(lastID: String?) }

    private func runSessionStream(_ session: ClaudeSession, after: String?) async -> SessionStreamOutcome {
        var args = ["session-stream", "--provider", session.provider, "--session", session.sessionId]
        if let after { args += ["--after", after] } else { args += ["--seed", "turn"] }
        do {
            let response = try await helper.run(args, timeout: nil) { [weak self] line in
                guard let event = SessionLiveEvent(line: line) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.openClaudeRow?.id == session.id else { return }
                    var feed = self.sessionFeed ?? SessionLiveFeed()
                    feed = feed.applying(event)
                    feed.connected = true
                    feed.fallbackReason = nil
                    self.sessionFeed = feed
                }
            }
            let reason = response.details["reason"]?.string ?? "closed"
            switch reason {
            case "done": return .done
            case "heartbeat_gap", "closed", "max_seconds": return .retry(lastID: sessionFeed?.lastID)
            default:
                // http_404 (an older server, or a session with no transcript), http_503
                // (stream_capacity): the poll is the honest surface.
                return .stop(reason)
            }
        } catch is CancellationError {
            return .stop("cancelled")
        } catch {
            return .retry(lastID: sessionFeed?.lastID)
        }
    }

    private func markSessionFeedFallback(_ reason: String) {
        var feed = sessionFeed ?? SessionLiveFeed()
        feed.connected = false
        feed.fallbackReason = reason
        sessionFeed = feed
    }

    private func noteSessionFeedReconnecting() {
        var feed = sessionFeed ?? SessionLiveFeed()
        feed.connected = false
        feed.fallbackReason = "reconnecting"
        sessionFeed = feed
    }

    func stopSessionStream() {
        sessionStreamTask?.cancel()
        sessionStreamTask = nil
        sessionFeed = nil
    }

    private func fetchClaudeSessionDetail(_ session: ClaudeSession) async {
        guard !Task.isCancelled else { return }
        claudeSessionDetailLoading = true
        defer {
            if !Task.isCancelled, openClaudeRow?.id == session.id { claudeSessionDetailLoading = false }
        }
        do {
            let response = try await helper.run([
                "claude-session-detail",
                "--session", session.sessionId,
                "--provider", session.provider,
            ])
            guard !Task.isCancelled, openClaudeRow?.id == session.id else { return }
            guard let detail = ClaudeSessionDetail(.object(response.details)) else {
                claudeSessionDetailError = "The helper returned a session this build cannot read."
                return
            }
            claudeSessionDetail = detail
            sessionPreviews.noteLocalTurns(detail.turns.map { .init(id: $0.id, role: $0.role, timestamp: $0.timestamp) })
        } catch {
            guard !Task.isCancelled, openClaudeRow?.id == session.id else { return }
            claudeSessionDetailError = error.localizedDescription
        }
    }

    func closeClaudeSession() {
        stopSessionStream()
        sessionPreviews.clear()
        claudeSessionDetailTask?.cancel()
        claudeSessionDetailTask = nil
        claudeSessionDetailLoading = false
        openClaudeRow = nil
        claudeSessionDetail = nil
        claudeSessionDetailError = nil
        copyNote = nil
        resetSessionChat()
    }

    // ── Session Chat (0.5.75) ────────────────────────────────────────
    //
    // Text-only continue into the session on screen, over the same binding API
    // the glasses' Continue ships on. The turn is async server-side (202 +
    // poll, idempotent by clientTurnId); the RUNNING state polls as 404, so
    // anything non-terminal stays pending and only wall-clock time bounds it.

    private static let chatPendingTurnKey = "sessionChatPendingTurn"
    private static let chatPollCeiling: TimeInterval = 22 * 60
    /// Refusals whose copy is literally "Attach again": one silent re-attach,
    /// then re-POST the SAME clientTurnId. Never for stale_epoch or
    /// target_mismatch — those mean Control's own state is wrong, and a retry
    /// would hide the bug.
    private static let chatReattachReasons: Set<String> = [
        "binding_expired", "unknown_binding", "binding_detached", "binding_not_active",
    ]
    private static let chatWaitReasons: Set<String> = [
        "native_thread_working", "native_turn_in_progress",
    ]
    private var chatCautionAcknowledged = false

    /// Whether the composer renders at all for this session, and with which
    /// message when it cannot. Order: provider gate (server-published list,
    /// hardcoded set only as the old-server fallback), then the tri-state
    /// toggle. `nil` means "render the composer".
    func sessionChatGateMessage(for session: ClaudeSession) -> String? {
        let published = status.threadAttachProviders
        let allowed = published.isEmpty ? ["claude", "codex", "cursor"] : published
        guard allowed.contains(session.provider) else {
            return "Continue is not available for \(session.provider) sessions."
        }
        switch status.threadAttachEnabled {
        case .some(true): return nil
        case .some(false): return "Continue sessions is off in Settings."
        case .none: return "Update the COS server to continue a thread from here."
        }
    }

    private func removeSessionFiles(_ ids: [String]) {
        for file in sessionFiles.attachments where file.mediaId.map(ids.contains) == true {
            sessionFiles.removeAttachment(file.id)
        }
    }

    private func resetSessionChat() {
        for file in sessionFiles.attachments { sessionFiles.removeAttachment(file.id) }
        sessionFiles.line = nil
        clearChatQueue()
        chatPollTask?.cancel()
        chatPollTask = nil
        chatPrefill.clear()
        chatDraftAskID = nil
        chatDraft = ""
        chatMessages = []
        chatBinding = nil
        chatVerdict = nil
        chatRefusal = nil
        chatSupplement = nil
        chatSending = false
        chatPolling = false
        chatChangedRevision = nil
        chatCautionPending = false
        chatRetryAvailable = false
        chatForkAvailable = false
        chatForkOperation = UUID()
        chatForking = false
        chatPendingTurn = nil
        chatDidReattach = false
        chatCautionAcknowledged = false
        chatParkHint = nil
        chatParkReason = nil
        lastAttachRefusalReason = nil
    }

    private func prepareSessionChat(_ session: ClaudeSession) {
        guard sessionChatGateMessage(for: session) == nil else { return }
        // A relaunched or reopened panel resumes polling the SAME clientTurnId
        // rather than inviting a re-send — the idempotency key is the only
        // thing standing between a retry and a second copy in a real thread.
        if let data = UserDefaults.standard.data(forKey: Self.chatPendingTurnKey),
           let pending = try? JSONDecoder().decode(SessionChatPendingTurn.self, from: data),
           pending.sessionId == session.sessionId, pending.provider == session.provider {
            if Date().timeIntervalSince1970 - pending.sentAt < Self.chatPollCeiling {
                chatPendingTurn = pending
                chatMessages.append(SessionChatMessage(role: .user, text: pending.prompt))
                startChatPoll(session, pending: pending)
            } else {
                clearPendingTurn()
            }
        }
        Task { [weak self] in
            await self?.probeChatAttachability(session)
        }
        loadChatQueue()
    }

    private func probeChatAttachability(_ session: ClaudeSession) async {
        do {
            let response = try await helper.run([
                "session-chat-attachability",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
            ], timeout: 20)
            guard openClaudeRow?.id == session.id else { return }
            let state = response.details["state"]?.string ?? ""
            if state == "route_absent" {
                chatRefusal = "Update the COS server to continue a thread from here."
                return
            }
            chatVerdict = SessionChatVerdict(
                attachable: response.details["attachable"]?.bool ?? false,
                reason: response.details["reason"]?.string ?? "",
                reasonCopy: response.details["reasonCopy"]?.string ?? "",
                ownerCount: response.details["ownerCount"]?.int ?? 0
            )
            chatParkReason = nil
            chatParkHint = nil
            if chatVerdict?.attachable == false {
                let reason = chatVerdict?.reason ?? ""
                if Self.petQueueableReasons.contains(reason) {
                    // 0.5.238: mid-turn is not a refusal on a live session. Send parks the
                    // message and the server delivers it when the turn ends (the pet's and
                    // the lens's behaviour since 0.5.234). Retry and Fork come back if the
                    // queue will not take it.
                    chatParkReason = reason
                    chatParkHint = Self.petParkHint(for: session)
                    // Fork stays where it was (QA, 0.5.238): parking is added, nothing removed.
                    chatForkAvailable = Self.chatCopyRecommendsFork(chatVerdict?.reasonCopy ?? "")
                } else {
                    chatRefusal = chatVerdict?.reasonCopy
                    chatSupplement = Self.chatSupplementLine(
                        reason: reason, copy: chatVerdict?.reasonCopy ?? "")
                    chatForkAvailable = Self.chatCopyRecommendsFork(chatVerdict?.reasonCopy ?? "")
                }
            }
        } catch {
            guard openClaudeRow?.id == session.id else { return }
            chatRefusal = error.localizedDescription
        }
    }

    /// The refusal copy is the trigger: seventeen server strings recommend
    /// forking, in lowercase ("or fork it") and capitalised forms. Matching
    /// the copy case-insensitively ties the affordance to the instruction the
    /// user is actually reading — a reason-code allowlist would drift.
    static func chatCopyRecommendsFork(_ copy: String) -> Bool {
        return copy.range(of: "fork", options: .caseInsensitive) != nil
    }

    /// What a fork would run: a fresh draft wins (the user typed something
    /// new); otherwise the refused pending turn's prompt (the message that
    /// could not land in the original).
    var chatForkPrompt: String {
        let draft = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty { return draft }
        return chatPendingTurn?.prompt ?? ""
    }

    /// A Control-owned second line for server copy that names an action this
    /// surface does not have. The server copy itself always renders verbatim —
    /// suppressing or rewriting it would be a lie — but an instruction with no
    /// affordance and no alternative is a dead end.
    static func chatSupplementLine(reason: String, copy: String) -> String? {
        switch reason {
        case "native_target_busy":
            return "It frees itself within 30 minutes. Detaching is not available in Control yet."
        case "native_target_fenced":
            return "Fences can be released from the Fences card in this panel."
        default:
            // Fork-recommending copy gets the real Fork button, not a line.
            return nil
        }
    }

    /// Words placed in the open session's composer, unsent. Call after `openClaudeSession`, which clears the draft.
    func prefillChat(_ words: String) {
        chatDraftAskID = nil
        chatDraft = words
        chatPrefill.place(words)
    }

    /// Bind the answer to the question the person actually saw. No identity on an older server means answer in its app.
    func prefillTurnEndAnswer(_ words: String, askID: String?) {
        prefillChat(words)
        chatDraftAskID = TodayHome.validTurnEndAskID(askID)
    }
    func sendTurnEndAnswer(_ words: String, askID: String?) {
        prefillTurnEndAnswer(words, askID: askID)
        guard let askID = chatDraftAskID, openClaudeRow?.waitingAskID == askID else {
            chatRefusal = "Not sent. This question changed or its identity is unavailable. Refresh the session before answering."
            return
        }
        sendChatMessage()
    }

    /// Return in the composer. Placed words are not sent by it: the person edits them first, or presses Send.
    func submitChatFromReturn() {
        guard !chatPrefill.blocksReturn else { return }
        sendChatMessage()
    }

    private func sessionFileIDs() -> [String]? {
        let files = sessionFiles.attachments
        guard files.count <= status.sessionAttachmentLimit else { chatRefusal = "This server cannot take the selected files."; return nil }
        if files.contains(where: { $0.busy }) { chatRefusal = DropIt.filesWaitLine; return nil }
        let ids = DropIt.readyIDs(files)
        guard ids.count == files.count else { chatRefusal = DropIt.fileFailedLine; return nil }
        return ids
    }

    private func sessionInput(_ prompt: String, files: [String], args: inout [String]) throws -> Data {
        guard !files.isEmpty else { return Data(prompt.utf8) }
        args.append("--with-files")
        return try JSONSerialization.data(withJSONObject: ["prompt": prompt, "attachmentIds": files])
    }

    func sendChatMessage() {
        if chatEditingTurn != nil { replaceChatQueuedTurn(); return }
        guard let session = openClaudeRow, !chatSending, !chatForking else { return }
        if let line = KeyLanes.refusal(sessionID: session.sessionId) { chatRefusal = line; return }
        let prompt = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard prompt.count <= 32_000 else {
            chatRefusal = "That message is too long for one turn (32,000 characters max)."
            return
        }
        let turnEndAskID = prompt.hasPrefix(TodayHome.turnEndPrefix) ? chatDraftAskID : nil
        if prompt.hasPrefix(TodayHome.turnEndPrefix) {
            guard let turnEndAskID, session.waitingAskID == turnEndAskID else {
                chatRefusal = "Not sent. This question changed or its identity is unavailable. Refresh the session before answering."
                return
            }
        }
        if chatVerdict?.caution == true, !chatCautionAcknowledged {
            chatCautionPending = true
            return
        }
        chatRefusal = nil
        chatSupplement = nil
        chatChangedRevision = nil
        chatRetryAvailable = false
        guard let files = sessionFileIDs() else { return }
        chatSending = true
        if chatPolling {
            guard turnEndAskID == nil else {
                chatSending = false
                chatRefusal = "The session is working. An answer to a question cannot be queued."
                return
            }
            Task {
                let result = await parkPetTurn(session, clientTurnId: UUID().uuidString, prompt: prompt, files: files)
                guard openClaudeRow?.id == session.id else { return }
                defer { chatSending = false }
                switch result {
                case .parked(let phase):
                    removeSessionFiles(files)
                    await noteChatParked(session, prompt: prompt, phase: phase)
                case .threadFree: chatRefusal = "The turn just finished. Send your message when the reply appears."
                case .failed(let copy): chatRefusal = copy
                }
            }
            return
        }
        chatDidReattach = false
        Task { [weak self] in
            await self?.performChatSend(session, prompt: prompt, turnEndAskID: turnEndAskID, files: files)
        }
    }

    func confirmChatCaution() {
        chatCautionAcknowledged = true
        chatCautionPending = false
        sendChatMessage()
    }

    func cancelChatCaution() {
        chatCautionPending = false
    }

    /// Retry after a wait-class refusal: re-POST the SAME clientTurnId against
    /// the same binding. NEVER a re-attach — create() would refuse target_busy
    /// against our own live binding, a self-inflicted 30-minute dead end.
    func retryChatTurn() {
        guard let session = openClaudeRow, let pending = chatPendingTurn, !chatSending else { return }
        chatRefusal = nil
        chatRetryAvailable = false
        chatSending = true
        Task { [weak self] in
            await self?.postChatTurn(session, pending: pending, acknowledgedRevision: nil)
            await MainActor.run { self?.chatSending = false }
        }
    }

    /// The ONLY path that sends acknowledgedRevision — an explicit user
    /// gesture answering a native_thread_changed refusal, carrying the
    /// revision that refusal handed back. Auto-echoing it would be an
    /// un-consented write into a thread a human just edited.
    func continueChatAnyway() {
        guard let session = openClaudeRow, let pending = chatPendingTurn,
              let revision = chatChangedRevision, !chatSending else { return }
        chatRefusal = nil
        chatChangedRevision = nil
        chatSending = true
        Task { [weak self] in
            await self?.postChatTurn(session, pending: pending, acknowledgedRevision: revision)
            await MainActor.run { self?.chatSending = false }
        }
    }

    /// Fork: run the message in a COPY of this thread, leaving the original
    /// byte-identical. This is the action the refusal copy recommends — the
    /// server spawns the provider CLI seeded with the thread's history, runs
    /// the prompt there. The helper matches its opaque reference to the exact
    /// local child, so identical titles and pinned list order cannot misdirect it.
    func forkChatThread() {
        guard let session = openClaudeRow, !chatForking, !chatSending else { return }
        if let line = KeyLanes.refusal(sessionID: session.sessionId) { chatRefusal = line; return }
        let prompt = chatForkPrompt
        guard !prompt.isEmpty else { return }
        guard prompt.count <= 32_000 else {
            chatRefusal = "That message is too long for one turn (32,000 characters max)."
            return
        }
        guard let files = sessionFileIDs() else { return }
        let forkFiles = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty ? chatPendingTurn?.attachmentIds ?? [] : files
        let operation = UUID()
        chatForkOperation = operation
        chatForking = true
        chatRefusal = nil
        chatSupplement = nil
        Task { [weak self] in
            await self?.performChatFork(session, prompt: prompt, files: forkFiles, operation: operation)
        }
    }

    private func performChatFork(_ session: ClaudeSession, prompt: String, files: [String], operation: UUID) async {
        defer { if chatForkOperation == operation { chatForking = false } }
        do {
            var args = [
                "session-chat-fork",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
            ]
            let input = try sessionInput(prompt, files: files, args: &args)
            let response = try await helper.run(args, timeout: 310, stdinData: input)
            guard chatForkOperation == operation, openClaudeRow?.id == session.id else { return }
            switch response.details["state"]?.string ?? "" {
            case "forked":
                removeSessionFiles(files)
                let copy = response.details["reasonCopy"]?.string ?? "Copied into a new thread. Your original is untouched."
                let fork = ClaudeSession(response.details["forkSession"])
                chatMessages.append(SessionChatMessage(role: .status,
                    text: copy + (fork == nil ? " The child transcript is not available on this Mac yet. Refresh Sessions to check again." : " Opening the new session.")))
                // The original's pending turn is abandoned by choice — the
                // message went to the fork instead.
                chatPollTask?.cancel()
                chatPolling = false
                chatRetryAvailable = false
                chatForkAvailable = false
                clearPendingTurn()
                chatDraft = ""
                await loadClaudeSessions(force: true)
                guard chatForkOperation == operation, openClaudeRow?.id == session.id else { return }
                if let fork, fork.provider == session.provider, fork.id != session.id {
                    openClaudeSession(fork)
                }
            case "route_absent":
                chatRefusal = "Fork needs a newer COS server."
            default:
                let copy = response.details["reasonCopy"]?.string ?? "COS could not fork this thread."
                chatRefusal = copy
                chatForkAvailable = Self.chatCopyRecommendsFork(copy)
                // "orphan possible" means the server cannot prove no child
                // ran. Refresh the list so a maybe-created fork is visible
                // rather than narrated.
                if response.details["orphanPossible"]?.bool == true {
                    await loadClaudeSessions(force: true)
                }
            }
        } catch {
            guard chatForkOperation == operation, openClaudeRow?.id == session.id else { return }
            chatRefusal = error.localizedDescription
        }
    }

    func refreshChatTranscript() {
        guard let session = openClaudeRow else { return }
        chatChangedRevision = nil
        chatRefusal = nil
        claudeSessionDetailTask?.cancel()
        claudeSessionDetailTask = Task { [weak self] in
            await self?.fetchClaudeSessionDetail(session)
        }
        sessionPreviews.reload()
    }

    static func bindingKey(_ session: ClaudeSession) -> String {
        "\(session.provider):\(session.sessionId)"
    }

    /// A binding this process already holds for the session, if it is still
    /// live. Both composers ask here before they attach.
    private func cachedBinding(_ session: ClaudeSession) -> SessionChatBinding? {
        guard let binding = sessionBindings[Self.bindingKey(session)], !binding.expired else {
            sessionBindings[Self.bindingKey(session)] = nil
            return nil
        }
        return binding
    }

    private func performChatSend(_ session: ClaudeSession, prompt: String, turnEndAskID: String? = nil, files: [String]) async {
        defer { chatSending = false }
        // 0.5.238: THE PET'S ORDER. A probe that saw the thread mid-turn parks the
        // message instead of attaching into the refusal it already predicted. The queue
        // route re-runs the gate: a thread that freed meanwhile answers thread_free and
        // the ordinary send below takes over.
        if turnEndAskID != nil, chatParkReason != nil {
            chatRefusal = "Not sent. The session is working. An answer to a question is never sent late."
            return
        }
        if chatParkReason != nil {
            switch await parkPetTurn(session, clientTurnId: UUID().uuidString, prompt: prompt, files: files) {
            case .parked(let phase):
                guard openClaudeRow?.id == session.id else { return }
                removeSessionFiles(files)
                await noteChatParked(session, prompt: prompt, phase: phase)
                return
            case .failed(let copy):
                chatRefusal = copy
                return
            case .threadFree:
                chatParkReason = nil
                chatParkHint = nil
            }
        }
        if chatBinding == nil || chatBinding?.expired == true {
            chatBinding = cachedBinding(session)
        }
        if chatBinding == nil {
            lastAttachRefusalReason = nil
            guard await attachChatBinding(session) else {
                // The turn started in the gap between the probe and this send: park it
                // like the pet does. If the queue says the thread is free after all, the
                // attach's own refusal copy (with Retry and Fork) stays on screen.
                if turnEndAskID == nil, let reason = lastAttachRefusalReason, Self.petQueueableReasons.contains(reason) {
                    switch await parkPetTurn(session, clientTurnId: UUID().uuidString, prompt: prompt, files: files) {
                    case .parked(let phase):
                        guard openClaudeRow?.id == session.id else { return }
                        removeSessionFiles(files)
                        await noteChatParked(session, prompt: prompt, phase: phase)
                    case .failed(let copy):
                        chatRefusal = copy
                    case .threadFree:
                        break
                    }
                }
                return
            }
        }
        guard let binding = chatBinding else { return }
        let pending = SessionChatPendingTurn(
            provider: session.provider,
            sessionId: session.sessionId,
            bindingId: binding.bindingId,
            epoch: binding.epoch,
            boundTo: binding.boundTo,
            clientTurnId: UUID().uuidString,
            prompt: prompt,
            sentAt: Date().timeIntervalSince1970,
            turnEndAskID: turnEndAskID, attachmentIds: files
        )
        chatPendingTurn = pending
        persistPendingTurn(pending)
        chatMessages.append(SessionChatMessage(role: .user, text: prompt))
        if files.isEmpty { chatDraft = "" }
        await postChatTurn(session, pending: pending, acknowledgedRevision: nil)
    }

    private func attachChatBinding(_ session: ClaudeSession) async -> Bool {
        do {
            let response = try await helper.run([
                "session-chat-attach",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
            ], timeout: 35)
            guard openClaudeRow?.id == session.id else { return false }
            switch response.details["state"]?.string ?? "" {
            case "attached":
                chatBinding = SessionChatBinding(
                    bindingId: response.details["bindingId"]?.string ?? "",
                    epoch: response.details["epoch"]?.int ?? 0,
                    boundTo: response.details["boundTo"]?.string ?? "",
                    expiresAt: response.details["expiresAt"]?.double ?? 0
                )
                if let binding = chatBinding, !binding.bindingId.isEmpty {
                    sessionBindings[Self.bindingKey(session)] = binding
                }
                return chatBinding?.bindingId.isEmpty == false
            case "disabled":
                chatRefusal = "Continue sessions is off in Settings."
                await refresh()
                return false
            default:
                let copy = response.details["reasonCopy"]?.string ?? "COS could not attach to this thread."
                lastAttachRefusalReason = response.details["reason"]?.string
                chatRefusal = copy
                chatSupplement = Self.chatSupplementLine(
                    reason: response.details["reason"]?.string ?? "", copy: copy)
                chatForkAvailable = Self.chatCopyRecommendsFork(copy)
                return false
            }
        } catch {
            guard openClaudeRow?.id == session.id else { return false }
            chatRefusal = error.localizedDescription
            return false
        }
    }

    private func postChatTurn(
        _ session: ClaudeSession,
        pending: SessionChatPendingTurn,
        acknowledgedRevision: String?
    ) async {
        var args = [
            "session-chat-send",
            "--provider", pending.provider,
            "--thread-id", pending.sessionId,
            "--binding-id", pending.bindingId,
            "--epoch", String(pending.epoch),
            "--bound-to", pending.boundTo,
            "--client-turn-id", pending.clientTurnId,
        ]
        args += pending.questionArguments
        if let acknowledgedRevision { args += ["--acknowledged-revision", acknowledgedRevision] }
        do {
            let files = pending.attachmentIds ?? []
            let input = try sessionInput(pending.prompt, files: files, args: &args)
            let response = try await helper.run(args, timeout: 35, stdinData: input)
            guard openClaudeRow?.id == session.id else { return }
            let state = response.details["state"]?.string ?? ""
            if ["queued", "completed"].contains(state), !files.isEmpty {
                removeSessionFiles(files)
                if chatDraft.trimmingCharacters(in: .whitespacesAndNewlines) == pending.prompt { chatDraft = "" }
            }
            switch state {
            case "queued":
                startChatPoll(session, pending: pending)
            case "completed":
                await finishChatTurn(session)
            case "ambiguous":
                chatRefusal = response.details["reasonCopy"]?.string
                    ?? "COS cannot tell whether this turn landed. Check the transcript before sending again."
                clearPendingTurn()
            case "disabled":
                chatRefusal = "Continue sessions is off in Settings."
                clearPendingTurn()
                await refresh()
            default:
                await handleChatRefusal(session, pending: pending, details: response.details)
            }
        } catch {
            guard openClaudeRow?.id == session.id else { return }
            chatRefusal = error.localizedDescription
        }
    }

    private func handleChatRefusal(
        _ session: ClaudeSession,
        pending: SessionChatPendingTurn,
        details: [String: JSONValue]
    ) async {
        let reason = details["reason"]?.string ?? ""
        let copy = details["reasonCopy"]?.string ?? "The turn was refused."
        if pending.turnEndAskID != nil {
            chatDraft = pending.prompt
            chatDraftAskID = pending.turnEndAskID
            chatRefusal = reason == "turn_end_answer_not_queued" ? "Not sent. The session is working. An answer to a question is never sent late."
                : reason == "turn_end_ask_moved" ? "Not sent. The session has moved on from this question. Refresh it before answering."
                : copy
            chatRetryAvailable = false; chatForkAvailable = false; chatChangedRevision = nil
            clearPendingTurn()
            return
        }
        if Self.chatReattachReasons.contains(reason), !chatDidReattach {
            chatDidReattach = true
            chatBinding = nil
            sessionBindings[Self.bindingKey(session)] = nil
            guard await attachChatBinding(session), let binding = chatBinding else { return }
            let rebased = SessionChatPendingTurn(
                provider: pending.provider,
                sessionId: pending.sessionId,
                bindingId: binding.bindingId,
                epoch: binding.epoch,
                boundTo: binding.boundTo,
                clientTurnId: pending.clientTurnId,
                prompt: pending.prompt,
                sentAt: pending.sentAt, turnEndAskID: pending.turnEndAskID, attachmentIds: pending.attachmentIds
            )
            chatPendingTurn = rebased
            persistPendingTurn(rebased)
            await postChatTurn(session, pending: rebased, acknowledgedRevision: nil)
            return
        }
        if reason == "native_thread_changed" {
            chatChangedRevision = details["revision"]?.string
            chatRefusal = copy
            return
        }
        if Self.chatWaitReasons.contains(reason) {
            // 0.5.234: park it where the lens parks it. The server's queue takes a
            // turn behind a thread mid-turn and delivers it when the engine closes
            // the turn (6.48.1). Retry and Fork remain for the case the queue will
            // not take (a thread that freed in between, or a provider it cannot
            // queue), so nothing that worked before is gone.
            if Self.petQueueableReasons.contains(reason) {
                switch await parkPetTurn(session, clientTurnId: pending.clientTurnId, prompt: pending.prompt, files: pending.attachmentIds ?? []) {
                case .parked(let phase):
                    guard openClaudeRow?.id == session.id else { return }
                    removeSessionFiles(pending.attachmentIds ?? [])
                    if chatDraft.trimmingCharacters(in: .whitespacesAndNewlines) == pending.prompt { chatDraft = "" }
                    chatMessages.append(SessionChatMessage(role: .status, text: phase.statusLine ?? "Queued."))
                    clearPendingTurn()
                    loadChatQueue()
                    await loadClaudeSessions(force: true)
                    return
                case .threadFree, .failed:
                    break
                }
            }
            chatRefusal = copy
            chatRetryAvailable = true
            chatForkAvailable = Self.chatCopyRecommendsFork(copy)
            return
        }
        chatRefusal = copy
        chatSupplement = Self.chatSupplementLine(reason: reason, copy: copy)
        chatForkAvailable = Self.chatCopyRecommendsFork(copy)
        clearPendingTurn()
    }

    /// 0.5.238: a message the pane parked. It reads like the pet's: the words, then
    /// the queue's own line, and the queue list below picks it up.
    private func noteChatParked(_ session: ClaudeSession, prompt: String, phase: PetSendPhase) async {
        chatRefusal = nil
        chatSupplement = nil
        chatForkAvailable = false
        chatRetryAvailable = false
        // The queue list below now says what is waiting; a later send re-checks the
        // thread (a busy attach still parks), so a stale hint never outlives the turn.
        chatParkReason = nil
        chatParkHint = nil
        chatMessages.append(SessionChatMessage(role: .user, text: prompt))
        chatMessages.append(SessionChatMessage(role: .status, text: phase.statusLine ?? "Queued."))
        chatDraft = ""
        loadChatQueue()
        await loadClaudeSessions(force: true)
    }

    private func startChatPoll(_ session: ClaudeSession, pending: SessionChatPendingTurn) {
        chatPollTask?.cancel()
        chatPolling = true
        chatPollTask = Task { [weak self] in
            // Tiered so a short turn lands fast without forking a helper
            // Process every 2 seconds for a 20-minute run. Bounded by wall
            // clock from the ORIGINAL send, never by poll count — a reaped
            // binding polls as 404 forever, and 404 is pending by contract.
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince1970 - pending.sentAt
                if elapsed > Self.chatPollCeiling {
                    self?.chatMessages.append(SessionChatMessage(
                        role: .status,
                        text: "COS can no longer tell whether this turn is running. Check the transcript above before sending again."))
                    self?.chatPolling = false
                    self?.clearPendingTurn()
                    return
                }
                try? await Task.sleep(for: .seconds(elapsed < 30 ? 2 : 10))
                guard !Task.isCancelled else { return }
                let done = await self?.pollChatTurnOnce(session, pending: pending) ?? true
                if done { return }
            }
        }
    }

    /// One poll. Returns true when the loop should stop.
    private func pollChatTurnOnce(_ session: ClaudeSession, pending: SessionChatPendingTurn) async -> Bool {
        guard openClaudeRow?.id == session.id, chatPendingTurn?.clientTurnId == pending.clientTurnId else {
            chatPolling = false
            return true
        }
        do {
            let response = try await helper.run([
                "session-chat-turn",
                "--binding-id", pending.bindingId,
                "--client-turn-id", pending.clientTurnId,
            ], timeout: 20)
            guard openClaudeRow?.id == session.id else { chatPolling = false; return true }
            switch response.details["state"]?.string ?? "pending" {
            case "completed":
                chatPolling = false
                await finishChatTurn(session)
                return true
            case "refused", "ambiguous":
                chatPolling = false
                chatRefusal = response.details["reasonCopy"]?.string ?? "The turn did not land."
                clearPendingTurn()
                return true
            default:
                return false
            }
        } catch {
            // A helper failure is indistinguishable from a stopped server; the
            // turn may still be running. Stay pending — the ceiling bounds it.
            return false
        }
    }

    private func finishChatTurn(_ session: ClaudeSession) async {
        clearPendingTurn()
        do {
            let response = try await helper.run([
                "session-chat-reply",
                "--provider", session.provider,
                "--session-id", session.sessionId,
            ], timeout: 20)
            guard openClaudeRow?.id == session.id else { return }
            let reply = response.details["reply"]?.string ?? ""
            if reply.isEmpty {
                chatMessages.append(SessionChatMessage(
                    role: .status, text: "The turn completed. The reply is in the transcript above."))
            } else {
                chatMessages.append(SessionChatMessage(role: .assistant, text: reply))
            }
        } catch {
            guard openClaudeRow?.id == session.id else { return }
            chatMessages.append(SessionChatMessage(
                role: .status, text: "The turn completed. The reply is in the transcript above."))
        }
        refreshChatTranscript()
    }

    private func persistPendingTurn(_ pending: SessionChatPendingTurn) {
        if let data = try? JSONEncoder().encode(pending) {
            UserDefaults.standard.set(data, forKey: Self.chatPendingTurnKey)
        }
    }

    private func clearPendingTurn() {
        chatPendingTurn = nil
        UserDefaults.standard.removeObject(forKey: Self.chatPendingTurnKey)
    }

    // ── Pet composer: send into a session from the pet (0.5.234) ────────
    //
    // Same admission as the pane's send — attach once, POST the turn with a
    // fresh clientTurnId, one silent re-attach on a binding-gone refusal — but
    // the pet does not poll a queued turn to completion. What the pet promises
    // is that the message REACHED the session: a live Claude session takes it
    // into its own window (server 6.49.0, `via: live`, answered 200), anything
    // else is queued and the server opens the thread (202). The row's live
    // line then shows the session working, from the same poll it always ran.

    /// Whether a row may offer the composer: a real session (not a scheduled
    /// job, which has nothing to continue) whose provider the server publishes
    /// as bindable, with Continue on. `sessionChatGateMessage` is the pane's
    /// gate, reused so the two surfaces cannot disagree about a provider.
    func canMessagePetSession(_ session: ClaudeSession) -> Bool {
        // 0.5.250: nor a Work New session the COS server is still running (heldByServer).
        !session.heldByServer && sessionChatGateMessage(for: session) == nil
    }

    func openPetComposer(for session: ClaudeSession) {
        petComposeCloseTask?.cancel()
        petComposeCloseTask = nil
        petComposeProbeTask?.cancel()
        // Retargeting mid-send is refused: the in-flight turn belongs to the
        // old target and its result must land on the card that sent it.
        if case .sending = petSendPhase, petComposeTarget?.id != session.id { return }
        petComposeParkReason = nil
        if petComposeTarget?.id != session.id {
            petEditingTurn = nil
            petDraftBeforeEdit = ""
            petExpandedTurnID = nil
            petComposeDraft = ""
            petSentText = nil
            petSendPhase = .idle
            petComposeHint = nil
        } else if case .sending = petSendPhase {
            // Same target, already sending: leave the card exactly as it is.
        } else {
            petSendPhase = .idle
        }
        petComposeTarget = session
        petFocusID = session.id
        clearPetQueue()
        loadPetQueue()
        // The list gives way to the card: one target, named on the card, so the
        // pet grows by a card and not by a card AND a list (Miles: "without
        // adding a whole bunch of additional clutter").
        petExpanded = false
        petCompletionsExpanded = false
        petComposeProbeTask = Task { [weak self] in
            await self?.probePetComposeTarget(session)
        }
    }

    /// Escape on the field: an edit in progress folds back first; a second
    /// Escape closes the card.
    func escapePetComposer() {
        if petEditingTurn != nil { cancelEditingPetTurn() } else { closePetComposer() }
    }

    func closePetComposer() {
        petEditingTurn = nil
        petDraftBeforeEdit = ""
        petExpandedTurnID = nil
        petComposeCloseTask?.cancel()
        petComposeCloseTask = nil
        petComposeProbeTask?.cancel()
        petComposeProbeTask = nil
        petComposeTarget = nil
        petComposeHint = nil
        petComposeParkReason = nil
        clearPetQueue()
        if case .sending = petSendPhase {
            // The send keeps going — its result is real whether or not the
            // card is on screen — and lands as a notice instead.
            return
        }
        petSendPhase = .idle
        petComposeDraft = ""
        petSentText = nil
    }

    /// Outside-click rule for the card: a card with nothing typed and nothing in
    /// flight closes like a list; a draft or a send in progress stays.
    func petComposerYieldsToOutsideClick() -> Bool {
        guard petComposeTarget != nil else { return false }
        if case .sending = petSendPhase { return false }
        return petComposeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func probePetComposeTarget(_ session: ClaudeSession) async {
        do {
            let response = try await helper.run([
                "session-chat-attachability",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
            ], timeout: 20)
            guard petComposeTarget?.id == session.id else { return }
            let state = response.details["state"]?.string ?? ""
            if state == "route_absent" {
                petSendPhase = .blocked("Update the COS server to message a session from here.")
                return
            }
            let attachable = response.details["attachable"]?.bool ?? false
            let reason = response.details["reason"]?.string ?? ""
            let copy = response.details["reasonCopy"]?.string ?? ""
            let owners = response.details["ownerCount"]?.int ?? 0
            if !attachable {
                // A thread mid-turn is not a "no": the lens parks the turn on the
                // server's queue and the drainer delivers it when the turn ends.
                // The pet does the same (Miles, 2026-09-17: "Why can't we use the
                // same continue queued approach as we do on the G2?"). Only a
                // structural refusal disables the send.
                if Self.petQueueableReasons.contains(reason) {
                    petComposeParkReason = reason
                    petComposeHint = Self.petParkHint(for: session)
                    return
                }
                petSendPhase = .blocked(copy.isEmpty ? "COS cannot reach this session right now." : copy)
                return
            }
            if owners > 0 {
                // The pane's caution, as a line rather than a confirm: the user
                // aimed at this row on purpose. A live Claude session takes the
                // turn into its own window; anything else lands in the transcript.
                petComposeHint = session.provider == "claude"
                    ? "Open in another app. If COS cannot hand it to the live window, the reply lands in the transcript."
                    : "Open in another app. The reply lands in the transcript, not that window."
            }
        } catch {
            // A probe that cannot run is not a verdict; the send will say.
        }
    }

    func sendPetMessage() {
        guard let target = petComposeTarget else { return }
        if case .sending = petSendPhase { return }
        if case .blocked = petSendPhase { return }
        let prompt = petComposeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard prompt.count <= 32_000 else {
            petSendPhase = .failed("That message is too long for one turn (32,000 characters max).")
            return
        }
        petComposeCloseTask?.cancel()
        petComposeCloseTask = nil
        petSendPhase = .sending
        petSentText = prompt
        petComposeDraft = ""
        petSendTask?.cancel()
        if let editing = petEditingTurn {
            petSendTask = Task { [weak self] in
                await self?.performPetReplace(target, turn: editing, prompt: prompt)
            }
            return
        }
        petSendTask = Task { [weak self] in
            await self?.performPetSend(target, prompt: prompt)
        }
    }

    /// The server's QUEUEABLE_REFUSALS, mirrored: a turn may be parked behind
    /// these two and nothing else. The helper self-test pins the same pair.
    static let petQueueableReasons: Set<String> = ["native_thread_working", "native_target_busy"]

    static func petParkHint(for session: ClaudeSession) -> String {
        switch session.provider {
        // Server 6.51.0: only a composer its hooks show mid-turn is queueable, and the
        // message goes in through that turn's Stop hook.
        case "cursor": "Working right now. A message you send goes into this Cursor chat when its turn ends."
        case "codex": "Working right now. A message you send joins the Codex app's queue for this thread."
        default: "Working right now. A message you send waits and lands when this turn ends."
        }
    }

    static func petParkedCopy(position: Int) -> String {
        position > 1
            ? "Queued, \(position) in line. It lands when this turn ends."
            : "Queued. It lands when this turn ends."
    }

    private func performPetSend(_ session: ClaudeSession, prompt: String) async {
        let clientTurnId = UUID().uuidString
        // THE G2 PATH FIRST when the probe saw a busy thread: park it, do not
        // attach into the refusal the probe already predicted. The queue route
        // re-runs the gate; a thread that freed up meanwhile answers thread_free
        // and the ordinary send below takes over with the SAME clientTurnId.
        if petComposeParkReason != nil {
            switch await parkPetTurn(session, clientTurnId: clientTurnId, prompt: prompt) {
            case .parked(let phase): settlePetSend(session, phase); return
            case .failed(let copy): settlePetSend(session, .failed(copy)); return
            case .threadFree: petComposeParkReason = nil
            }
        }
        var binding = cachedBinding(session)
        if binding == nil {
            switch await attachPetBinding(session) {
            case .attached(let fresh): binding = fresh
            case .failed(let reason, let copy):
                if Self.petQueueableReasons.contains(reason) {
                    await parkAfterRefusal(session, clientTurnId: clientTurnId, prompt: prompt, copy: copy)
                } else {
                    settlePetSend(session, .failed(copy))
                }
                return
            }
        }
        guard let first = binding else { return }
        var pending = SessionChatPendingTurn(
            provider: session.provider, sessionId: session.sessionId,
            bindingId: first.bindingId, epoch: first.epoch, boundTo: first.boundTo,
            clientTurnId: clientTurnId, prompt: prompt,
            sentAt: Date().timeIntervalSince1970
        )
        var outcome = await postPetTurn(pending)
        // One silent re-attach when the server says OUR binding is gone; then
        // the SAME clientTurnId, so a retry can never be a second copy.
        if case .reattach = outcome {
            sessionBindings[Self.bindingKey(session)] = nil
            switch await attachPetBinding(session) {
            case .attached(let fresh):
                pending = SessionChatPendingTurn(
                    provider: pending.provider, sessionId: pending.sessionId,
                    bindingId: fresh.bindingId, epoch: fresh.epoch, boundTo: fresh.boundTo,
                    clientTurnId: pending.clientTurnId, prompt: pending.prompt, sentAt: pending.sentAt
                )
                outcome = await postPetTurn(pending)
            case .failed(let reason, let copy):
                outcome = Self.petQueueableReasons.contains(reason) ? .park(copy) : .settled(.failed(copy))
            }
        }
        switch outcome {
        case .settled(let phase): settlePetSend(session, phase)
        case .park(let copy): await parkAfterRefusal(session, clientTurnId: clientTurnId, prompt: prompt, copy: copy)
        case .reattach: settlePetSend(session, .failed("COS lost its hold on this session. Try again."))
        }
    }

    /// A send that met the busy thread AFTER the probe (the turn started in the
    /// gap) parks the same turn id. If the queue route then says the thread is
    /// free again, the honest answer is the refusal's own copy with the retry
    /// in the user's hands, not a third attempt behind their back.
    private func parkAfterRefusal(_ session: ClaudeSession, clientTurnId: String, prompt: String, copy: String) async {
        switch await parkPetTurn(session, clientTurnId: clientTurnId, prompt: prompt) {
        case .parked(let phase): settlePetSend(session, phase)
        case .failed(let parkCopy): settlePetSend(session, .failed(parkCopy))
        case .threadFree: settlePetSend(session, .failed(copy.isEmpty ? "The session was busy. Try again." : copy))
        }
    }

    private enum PetParkResult { case parked(PetSendPhase), threadFree, failed(String) }

    private func parkPetTurn(_ session: ClaudeSession, clientTurnId: String, prompt: String, files: [String] = []) async -> PetParkResult {
        do {
            var args = [
                "session-chat-queue",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
                "--client-turn-id", clientTurnId,
            ]
            let input = try sessionInput(prompt, files: files, args: &args)
            let response = try await helper.run(args, timeout: 35, stdinData: input)
            switch response.details["state"]?.string ?? "" {
            case "parked":
                rememberQueuedPrompt(clientTurnId, prompt)
                return .parked(.queued(Self.petParkedCopy(position: response.details["position"]?.int ?? 1)))
            case "thread_free":
                return .threadFree
            case "route_absent":
                return .failed("Update the COS server to queue a message behind a running turn.")
            default:
                switch response.details["reason"]?.string ?? "" {
                case "unsupported_provider":
                    // Cursor takes a queued message only through a turn's Stop hook, so a
                    // composer that already finished (or a server before 6.51) refuses.
                    return .failed(session.provider == "cursor"
                        ? "This Cursor chat is not mid-turn, so it cannot take a message from COS. Send it from Cursor."
                        : "COS cannot queue a message for this session.")
                case "turn_end_answer_not_queued":
                    return .failed("Not sent. The session is working. An answer to a question is never sent late.")
                case "duplicate_turn", "already_queued":
                    return .failed("That message is already queued for this session.")
                case let reason:
                    return .failed("COS could not queue this message (\(reason)).")
                }
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private enum PetAttachResult { case attached(SessionChatBinding), failed(reason: String, copy: String) }
    private enum PetTurnOutcome { case settled(PetSendPhase), reattach, park(String) }

    private func attachPetBinding(_ session: ClaudeSession) async -> PetAttachResult {
        do {
            let response = try await helper.run([
                "session-chat-attach",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
            ], timeout: 35)
            switch response.details["state"]?.string ?? "" {
            case "attached":
                let binding = SessionChatBinding(
                    bindingId: response.details["bindingId"]?.string ?? "",
                    epoch: response.details["epoch"]?.int ?? 0,
                    boundTo: response.details["boundTo"]?.string ?? "",
                    expiresAt: response.details["expiresAt"]?.double ?? 0
                )
                guard !binding.bindingId.isEmpty else { return .failed(reason: "", copy: "COS could not attach to this session.") }
                sessionBindings[Self.bindingKey(session)] = binding
                return .attached(binding)
            case "disabled":
                return .failed(reason: "disabled", copy: "Continue sessions is off in Settings.")
            default:
                return .failed(reason: response.details["reason"]?.string ?? "",
                               copy: response.details["reasonCopy"]?.string ?? "COS could not attach to this session.")
            }
        } catch {
            return .failed(reason: "", copy: error.localizedDescription)
        }
    }

    private func postPetTurn(_ pending: SessionChatPendingTurn) async -> PetTurnOutcome {
        do {
            let response = try await helper.run([
                "session-chat-send",
                "--provider", pending.provider,
                "--thread-id", pending.sessionId,
                "--binding-id", pending.bindingId,
                "--epoch", String(pending.epoch),
                "--bound-to", pending.boundTo,
                "--client-turn-id", pending.clientTurnId,
            ], timeout: 35, stdinData: Data(pending.prompt.utf8))
            let details = response.details
            let copy = details["reasonCopy"]?.string ?? ""
            switch details["state"]?.string ?? "" {
            case "completed":
                // 200 on a fresh clientTurnId is the live hand-off (6.49.0): the
                // session's own process took the message into its window.
                let live = details["via"]?.string == "live"
                return .settled(.landed(live
                    ? (copy.isEmpty ? "Landed in the live session." : copy)
                    : (copy.isEmpty ? "Sent." : copy)))
            case "queued":
                return .settled(.queued("Sent. COS is opening the thread; the reply lands in its transcript."))
            case "disabled":
                return .settled(.failed("Continue sessions is off in Settings."))
            case "ambiguous":
                return .settled(.failed(copy.isEmpty
                    ? "COS cannot tell whether this landed. Check the session before sending again." : copy))
            default:
                let reason = details["reason"]?.string ?? ""
                if Self.chatReattachReasons.contains(reason) { return .reattach }
                if Self.petQueueableReasons.contains(reason) { return .park(copy) }
                return .settled(.failed(copy.isEmpty ? "The message was refused." : copy))
            }
        } catch {
            return .settled(.failed(error.localizedDescription))
        }
    }

    // ── Queued turns: list and cancel (0.5.235) ──────────────────────

    private static func loadQueuedPromptLedger() -> [String: String] {
        (UserDefaults.standard.dictionary(forKey: queuedPromptLedgerKey) as? [String: String]) ?? [:]
    }

    private func rememberQueuedPrompt(_ clientTurnId: String, _ prompt: String) {
        queuedPromptLedger[clientTurnId] = prompt
        UserDefaults.standard.set(queuedPromptLedger, forKey: Self.queuedPromptLedgerKey)
    }

    /// Keep only what the server still lists; a delivered or pruned turn's text
    /// has no reader left and must not accumulate in defaults.
    private func pruneQueuedPromptLedger(keeping ids: Set<String>) {
        let before = queuedPromptLedger.count
        queuedPromptLedger = queuedPromptLedger.filter { ids.contains($0.key) }
        if queuedPromptLedger.count != before {
            UserDefaults.standard.set(queuedPromptLedger, forKey: Self.queuedPromptLedgerKey)
        }
    }

    /// The line a queued row draws: the full text when this Mac parked it, else
    /// the server's preview.
    func queuedTurnText(_ turn: QueuedSessionTurn) -> String {
        queuedPromptLedger[turn.clientTurnId] ?? turn.preview
    }

    /// Whether the text on screen is the whole message. False for a turn the
    /// glasses or the phone parked: only the server's 80-character head is here.
    func queuedTurnHasFullText(_ turn: QueuedSessionTurn) -> Bool {
        queuedPromptLedger[turn.clientTurnId] != nil
    }

    private func fetchQueuedTurns(_ session: ClaudeSession) async -> [QueuedSessionTurn]? {
        do {
            let response = try await helper.run([
                "session-chat-queued",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
            ], timeout: 20)
            guard response.details["state"]?.string == "listed" else { return nil }
            return (response.details["turns"]?.array ?? []).compactMap(QueuedSessionTurn.init)
        } catch {
            return nil
        }
    }

    enum QueueCancelResult: Equatable { case cancelled, alreadyDelivering, unknown, unavailable(String) }

    /// The server answers 200 to a cancel of a row that already settled, with
    /// that row's final status riding along. Only "cancelled" means the message
    /// will not be sent; "delivered" means the session has it, which for an
    /// edit is the too-late case and must read as one.
    static func cancelOutcome(state: String, status: String) -> QueueCancelResult {
        switch QueuedSessionTurn.cancelVerdict(state: state, status: status) {
        case "cancelled": return .cancelled
        case "already_delivering": return .alreadyDelivering
        case "unknown_turn": return .unknown
        default: return .unavailable("Update the COS server to cancel a queued message.")
        }
    }

    private func cancelQueuedTurn(_ session: ClaudeSession, _ turn: QueuedSessionTurn) async -> QueueCancelResult {
        do {
            let response = try await helper.run([
                "session-chat-queue-cancel",
                "--provider", session.provider,
                "--thread-id", session.sessionId,
                "--client-turn-id", turn.clientTurnId,
            ], timeout: 20)
            return Self.cancelOutcome(
                state: response.details["state"]?.string ?? "",
                status: response.details["status"]?.string ?? "")
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    static func queueCancelCopy(_ result: QueueCancelResult) -> String {
        switch result {
        case .cancelled: "Cancelled. It will not be sent."
        case .alreadyDelivering: "Too late to cancel: the session already has it."
        case .unknown: "That message is no longer queued."
        case .unavailable(let copy): copy
        }
    }

    // Pet surface

    func loadPetQueue() {
        guard let target = petComposeTarget else { return }
        petQueueTask?.cancel()
        petQueueTask = Task { [weak self] in
            guard let self, let turns = await self.fetchQueuedTurns(target) else { return }
            guard self.petComposeTarget?.id == target.id else { return }
            self.petQueuedTurns = turns.filter(\.showsInQueue)
            self.pruneQueuedPromptLedger(keeping: Set(turns.map(\.clientTurnId)))
            self.armPetQueueTicker()
        }
    }

    /// A 15 s refresh while the card shows a queue, so a delivery drops the row
    /// without a click. Stops itself when the list empties or the card closes.
    private func armPetQueueTicker() {
        petQueueTicker?.cancel()
        guard !petQueuedTurns.isEmpty, petComposeTarget != nil else { return }
        petQueueTicker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.loadPetQueue() }
        }
    }

    func cancelPetQueuedTurn(_ turn: QueuedSessionTurn) {
        guard let target = petComposeTarget, turn.cancellable else { return }
        petQueueNote = nil
        Task { [weak self] in
            guard let self else { return }
            let result = await self.cancelQueuedTurn(target, turn)
            guard self.petComposeTarget?.id == target.id else { return }
            self.petQueueNote = Self.queueCancelCopy(result)
            self.loadPetQueue()
            await self.loadPetSessions()
        }
    }

    /// Tap a card row to open it to its full text; tap again to fold it.
    func togglePetExpandedTurn(_ turn: QueuedSessionTurn) {
        petExpandedTurnID = petExpandedTurnID == turn.clientTurnId ? nil : turn.clientTurnId
    }

    /// Edit = the row's text into the field. Return then replaces the queued
    /// message; Escape puts the field back the way it was.
    func beginEditingPetTurn(_ turn: QueuedSessionTurn) {
        guard turn.cancellable, petComposeTarget != nil else { return }
        if petEditingTurn == nil { petDraftBeforeEdit = petComposeDraft }
        petEditingTurn = turn
        petComposeDraft = queuedTurnText(turn)
        petExpandedTurnID = nil
        petQueueNote = nil
        petComposeHint = queuedTurnHasFullText(turn)
            ? "Editing a queued message. Return replaces it; Escape keeps it as it was."
            : "Editing a queued message. Only its first 80 characters are on this Mac (it was queued from the glasses or phone); Return replaces the whole message with what is in the field."
    }

    func cancelEditingPetTurn() {
        guard petEditingTurn != nil else { return }
        petEditingTurn = nil
        petComposeDraft = petDraftBeforeEdit
        petDraftBeforeEdit = ""
        petComposeHint = petComposeParkReason != nil ? petComposeTarget.map { Self.petParkHint(for: $0) } : nil
    }

    /// Replace = cancel the waiting row, then park the new text with a fresh
    /// turn id (or send it now, if the thread freed meanwhile). The server
    /// appends, so with more than one waiting the edited message goes to the
    /// back of the line, and the card says so. A row the session already took
    /// cannot be replaced; the new text stays in the field to send fresh.
    private func editQueuedWords(_ session: ClaudeSession, turn: QueuedSessionTurn, prompt: String) async throws {
        let reply = try await helper.run(["session-chat-queue-edit", "--provider", session.provider,
                                          "--thread-id", session.sessionId, "--client-turn-id", turn.clientTurnId],
                                         timeout: 20, stdinData: Data(prompt.utf8))
        guard reply.details["state"]?.string == "updated" else { throw HelperClientError.commandFailed("Edit was not confirmed.") }
        rememberQueuedPrompt(turn.clientTurnId, prompt)
    }

    private func performPetReplace(_ session: ClaudeSession, turn: QueuedSessionTurn, prompt: String) async {
        if turn.attachmentCount > 0 {
            do {
                try await editQueuedWords(session, turn: turn, prompt: prompt)
                petEditingTurn = nil
                settlePetSend(session, .queued("Updated in place with its files."))
                loadPetQueue()
            } catch { settlePetSend(session, .failed(error.localizedDescription)) }
            return
        }
        let others = petQueuedTurns.filter { $0.isWaiting && $0.clientTurnId != turn.clientTurnId }.count
        switch await cancelQueuedTurn(session, turn) {
        case .cancelled:
            break
        case .alreadyDelivering, .unknown:
            petEditingTurn = nil
            petDraftBeforeEdit = ""
            petComposeDraft = prompt
            petSentText = nil
            settlePetSend(session, .failed("Too late to edit: the session already has it. Send this as a new message if you still want it."))
            loadPetQueue()
            return
        case .unavailable(let copy):
            petComposeDraft = prompt
            petSentText = nil
            settlePetSend(session, .failed(copy))
            return
        }
        petEditingTurn = nil
        petDraftBeforeEdit = ""
        let clientTurnId = UUID().uuidString
        switch await parkPetTurn(session, clientTurnId: clientTurnId, prompt: prompt) {
        case .parked:
            settlePetSend(session, .queued(others > 0
                ? "Replaced, now \(others + 1) in line. It lands when this turn ends."
                : "Replaced. It lands when this turn ends."))
        case .failed(let copy):
            petComposeDraft = prompt
            petSentText = nil
            settlePetSend(session, .failed("The old message was cancelled, but the new one was not queued: \(copy)"))
        case .threadFree:
            // The thread freed between cancel and park: the ordinary send path
            // takes the same text, with the same id, so it lands now.
            petComposeParkReason = nil
            await performPetSend(session, prompt: prompt)
        }
    }

    private func clearPetQueue() {
        petQueueTask?.cancel(); petQueueTask = nil
        petQueueTicker?.cancel(); petQueueTicker = nil
        petQueuedTurns = []
        petQueueNote = nil
        petExpandedTurnID = nil
    }

    // Pane surface

    func loadChatQueue() {
        guard let session = openClaudeRow else { return }
        chatQueueTask?.cancel()
        chatQueueTask = Task { [weak self] in
            guard let self, let turns = await self.fetchQueuedTurns(session) else { return }
            guard self.openClaudeRow?.id == session.id else { return }
            self.chatQueuedTurns = turns.filter(\.showsInQueue)
            self.pruneQueuedPromptLedger(keeping: Set(turns.map(\.clientTurnId)))
            self.armChatQueueTicker()
        }
    }

    private func armChatQueueTicker() {
        chatQueueTicker?.cancel()
        guard !chatQueuedTurns.isEmpty, openClaudeRow != nil else { return }
        chatQueueTicker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.loadChatQueue() }
        }
    }

    func cancelChatQueuedTurn(_ turn: QueuedSessionTurn) {
        guard let session = openClaudeRow, turn.cancellable else { return }
        chatQueueNote = nil
        Task { [weak self] in
            guard let self else { return }
            let result = await self.cancelQueuedTurn(session, turn)
            guard self.openClaudeRow?.id == session.id else { return }
            self.chatQueueNote = Self.queueCancelCopy(result)
            self.loadChatQueue()
            await self.loadClaudeSessions(force: true)
        }
    }

    func beginEditingChatTurn(_ turn: QueuedSessionTurn) {
        guard turn.cancellable, openClaudeRow != nil else { return }
        if chatEditingTurn == nil { chatDraftBeforeEdit = chatDraft }
        chatEditingTurn = turn
        chatDraft = queuedTurnText(turn)
        chatQueueNote = queuedTurnHasFullText(turn)
            ? "Editing a queued message. Send replaces it."
            : "Editing a queued message. Only its first 80 characters are on this Mac (it was queued from the glasses or phone); Send replaces the whole message with what is in the field."
    }

    func cancelEditingChatTurn() {
        guard chatEditingTurn != nil else { return }
        chatEditingTurn = nil
        chatDraft = chatDraftBeforeEdit
        chatDraftBeforeEdit = ""
        chatQueueNote = nil
    }

    /// The pane's replace: cancel, then park the new text; if the thread freed,
    /// the ordinary send takes it. Same honesty as the card about the line.
    func replaceChatQueuedTurn() {
        guard let session = openClaudeRow, let turn = chatEditingTurn, !chatSending else { return }
        let prompt = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard prompt.count <= 32_000 else {
            chatRefusal = "That message is too long for one turn (32,000 characters max)."
            return
        }
        chatRefusal = nil
        chatQueueNote = nil
        chatSending = true
        Task { [weak self] in
            guard let self else { return }
            if turn.attachmentCount > 0 {
                defer { self.chatSending = false }
                do {
                    try await self.editQueuedWords(session, turn: turn, prompt: prompt)
                    guard self.openClaudeRow?.id == session.id else { return }
                    self.cancelEditingChatTurn()
                    self.chatQueueNote = "Updated in place with its files."
                    self.loadChatQueue()
                } catch { self.chatQueueNote = error.localizedDescription }
                return
            }
            let others = self.chatQueuedTurns.filter { $0.isWaiting && $0.clientTurnId != turn.clientTurnId }.count
            switch await self.cancelQueuedTurn(session, turn) {
            case .cancelled:
                break
            case .alreadyDelivering, .unknown:
                self.chatEditingTurn = nil
                self.chatDraftBeforeEdit = ""
                self.chatQueueNote = "Too late to edit: the session already has it. Send this as a new message if you still want it."
                self.chatSending = false
                self.loadChatQueue()
                return
            case .unavailable(let copy):
                self.chatQueueNote = copy
                self.chatSending = false
                return
            }
            self.chatEditingTurn = nil
            self.chatDraftBeforeEdit = ""
            switch await self.parkPetTurn(session, clientTurnId: UUID().uuidString, prompt: prompt) {
            case .parked:
                self.chatMessages.append(SessionChatMessage(role: .status, text: others > 0
                    ? "Replaced, now \(others + 1) in line. It lands when this turn ends."
                    : "Replaced. It lands when this turn ends."))
                self.chatDraft = ""
                self.chatSending = false
                self.loadChatQueue()
                await self.loadClaudeSessions(force: true)
            case .failed(let copy):
                self.chatQueueNote = "The old message was cancelled, but the new one was not queued: \(copy)"
                self.chatSending = false
            case .threadFree:
                // Freed between cancel and park: the ordinary send takes the same
                // text now. It owns chatSending from here.
                self.chatSending = false
                if self.sessionFiles.attachments.isEmpty { self.sendChatMessage() }
                else { self.chatQueueNote = "The session is free. Review your files before sending." }
            }
        }
    }

    private func clearChatQueue() {
        chatQueueTask?.cancel(); chatQueueTask = nil
        chatQueueTicker?.cancel(); chatQueueTicker = nil
        chatQueuedTurns = []
        chatQueueNote = nil
        chatEditingTurn = nil
        chatDraftBeforeEdit = ""
    }

    /// The result lands on the card that sent it, or as a pet notice when that
    /// card has since closed — a send is never silently swallowed either way.
    private func settlePetSend(_ session: ClaudeSession, _ phase: PetSendPhase) {
        guard petComposeTarget?.id == session.id else {
            switch phase {
            case .landed(let copy), .queued(let copy): petNotice = "\(session.title): \(copy)"
            case .failed(let copy), .blocked(let copy): petNotice = "\(session.title): \(copy)"
            case .idle, .sending: break
            }
            if case .sending = petSendPhase, petComposeTarget == nil { petSendPhase = .idle; petSentText = nil }
            return
        }
        petSendPhase = phase
        switch phase {
        case .failed:
            // Back into the field, so the fix is one edit away.
            if petComposeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let sent = petSentText { petComposeDraft = sent }
            petSentText = nil
        case .landed, .queued:
            petComposeDraft = ""
            petComposeHint = nil
            loadPetQueue()
            // The row should read as working before the card leaves.
            Task { [weak self] in await self?.loadPetSessions() }
            petComposeCloseTask?.cancel()
            petComposeCloseTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(PetSendPhase.settleSeconds))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.petComposeTarget?.id == session.id else { return }
                    if case .sending = self.petSendPhase { return }
                    self.closePetComposer()
                }
            }
        case .blocked, .idle, .sending:
            break
        }
    }

    func copyClaudeSession() {
        let text = claudeSessionDetail?.copyText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { copyNote = "Nothing to copy"; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyNote = "Copied kickstart for another agent"
    }

    static func currentMeetingMonth(_ now: Date = Date()) -> String {
        let parts = Calendar.current.dateComponents([.year, .month], from: now)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    static func currentMeetingDay(_ now: Date = Date()) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func loadLibraryMeetings() async {
        let id = UUID()
        libraryLoadID = id
        libraryLoading = true
        defer { if libraryLoadID == id { libraryLoading = false } }
        do {
            let args = ["meetings-library", "--month", libraryMonth, "--limit", "200"]
            let response = try await helper.run(args)
            guard libraryLoadID == id else { return }
            libraryMeetings = (response.details["meetings"]?.array ?? []).compactMap(LibraryMeeting.init)
            // Only keys files may be added under: an ambiguous meeting's are never kept (QA B2).
            if let files = workHandoffStore?.meetingFiles, files.hasAnyMeetingFiles {
                files.rememberRecordKeys(libraryMeetings.map { (recordId: $0.recordId, keys: $0.resolvedContextKeys(detail: nil), supported: $0.resolvedContextSupported(detail: nil)) })
            }
            let months = response.details["months"]?.array?.compactMap(\.string) ?? []
            libraryMonths = months.isEmpty
                ? Array(Set(libraryMeetings.map(\.month))).sorted().reversed()
                : months
            let days = response.details["days"]?.array?.compactMap(LibraryMeetingDay.init) ?? []
            if days.isEmpty {
                var counts: [String: Int] = [:]
                for meeting in libraryMeetings { counts[meeting.date, default: 0] += 1 }
                libraryDays = counts.keys.sorted().map { LibraryMeetingDay(date: $0, count: counts[$0] ?? 0) }
            } else {
                libraryDays = days
            }
            // Anand parity item 4 (2026-11-12, as Control Web 7.0.30): Meetings opens on today, with or without meetings; an empty
            // today says so and offers the latest earlier day (MeetingTodayWords).
            if !libraryDayAutoApplied, libraryMonth == Self.currentMeetingMonth() {
                libraryDay = Self.currentMeetingDay()
                libraryDayAutoApplied = true
            }
            libraryError = nil
        } catch {
            guard libraryLoadID == id else { return }
            libraryMeetings = []
            libraryError = error.localizedDescription
        }
    }

    /// 0.5.259 (QA G-W1): one day of the library, read without touching the Meetings list (its month, rows, day or
    /// error). Speakers' Open meeting uses it, because a month read stops at 200 rows and a day read does not run out.
    func libraryRows(day: String) async -> SpeakersMeetingLink.DayRead {
        do {
            let response = try await helper.run(["meetings-library", "--day", day, "--limit", String(SpeakersMeetingLink.dayLimit)])
            return .rows((response.details["meetings"]?.array ?? []).compactMap(LibraryMeeting.init))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func selectLibraryDay(_ day: String?) {
        libraryDay = day
        libraryDayAutoApplied = true
    }

    func shiftLibraryMonth(_ delta: Int) {
        guard let date = MeetingMonth.parse(libraryMonth),
              let next = Calendar.current.date(byAdding: .month, value: delta, to: date) else { return }
        libraryMonth = Self.currentMeetingMonth(next)
        libraryDay = nil
        Task { await loadLibraryMeetings() }
    }

    func openWorkMeeting(_ reference: WorkMeetingReference) {
        guard let meeting = reference.libraryMeeting else { return }
        libraryDetailTask?.cancel()
        openLibraryRow = meeting; libraryDetail = nil; libraryDetailError = nil; copyNote = nil
        libraryDetailTask = Task { [weak self] in
            await self?.fetchLibraryDetail(meeting, expectedRecordID: reference.recordId)
        }
    }

    func openLibraryMeeting(_ meeting: LibraryMeeting) {
        closeLiveTranscript()
        libraryDetailTask?.cancel()
        openLibraryRow = meeting
        libraryDetail = nil
        libraryDetailError = nil
        copyNote = nil
        libraryDetailTask = Task { [weak self] in
            await self?.fetchLibraryDetail(meeting)
        }
    }

    private func fetchLibraryDetail(_ meeting: LibraryMeeting, expectedRecordID: String? = nil) async {
        libraryDetailLoading = true
        defer {
            if openLibraryRow?.id == meeting.id { libraryDetailLoading = false }
        }
        do {
            let response = try await helper.run([
                "meeting-library-detail",
                "--domain", meeting.domain,
                "--month", meeting.month,
                "--filename", meeting.filename,
            ])
            guard !Task.isCancelled, openLibraryRow?.id == meeting.id else { return }
            guard response.ok else { libraryDetailError = response.message; return }
            guard let detail = LibraryMeetingDetail(.object(response.details)) else {
                libraryDetailError = "The server returned a meeting this build cannot read."
                return
            }
            if let expectedRecordID, detail.recordId != expectedRecordID {
                libraryDetailError = "The saved meeting no longer matches this reference. Its content was not opened."
                return
            }
            libraryDetail = detail
            let fileRecord = PhoneMeetingCapture.protected(meeting.sessionId, sourceType: meeting.sourceType) ? meeting.recordId : detail.recordId
            workHandoffStore?.meetingFiles.rememberRecordKeys(fileRecord, keys: meeting.resolvedContextKeys(detail: detail), supported: meeting.resolvedContextSupported(detail: detail))
        } catch {
            guard !Task.isCancelled, openLibraryRow?.id == meeting.id else { return }
            libraryDetailError = error.localizedDescription
        }
    }

    func closeLibraryDetail() {
        libraryDetailTask?.cancel()
        libraryDetailTask = nil
        libraryDetailLoading = false
        openLibraryRow = nil
        libraryDetail = nil
        libraryDetailError = nil
        copyNote = nil
    }

    var canRevealLibraryMeeting: Bool {
        guard let row = openLibraryRow,
              let ops = status.operationsDirectory, !ops.isEmpty else { return false }
        return row.librarySource == "cos_operations"
            || (row.librarySource.isEmpty && row.domain != "library" && !row.domain.isEmpty)
    }

    func copyLibraryMeeting(kind: LibraryCopyKind) {
        guard let row = openLibraryRow else { return }
        let detail = libraryDetail
        let body: String
        switch kind {
        case .summary:
            body = detail?.summary ?? ""
        case .transcript:
            body = MeetingAskText.transcript(detail?.transcript ?? "").text
        case .context:
            let keys = row.resolvedContextKeys(detail: detail)
            let sessions = row.meetingAskSessions(keys: keys)
            let source = MeetingAskText.transcript(detail?.transcript ?? "")
            guard let snapshot = meetingAsk.captureCopy(title: row.title + (source.document ? " · meeting document" : "") + (row.derivedKind == "split" ? " · Ask history covers the whole original capture" : ""), transcript: source.text, sessions: sessions, localFiles: meetingAskFileSnapshots(keys: keys)) else { copyNote = meetingAsk.notice; return }
            Task {
                if let text = await meetingAsk.prepareCopy(snapshot, model: self) { meetingAsk.copyPrepared(text) }
                copyNote = meetingAsk.notice
            }
            return
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { copyNote = "Nothing to copy"; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(kind == .context ? body : trimmed, forType: .string)
        switch kind {
        case .summary: copyNote = "Copied summary"
        case .transcript: copyNote = "Copied transcript"
        case .context: copyNote = "Copied as grounded context"
        }
    }

    /// The open meeting's files as one block, with the guards a send applies (WorkCardFiles.meetingBlock), or "".
    func meetingFilesBlock(row: LibraryMeeting, detail: LibraryMeetingDetail?) -> String {
        guard let store = workHandoffStore?.meetingFiles else { return "" }
        let keys = row.resolvedContextKeys(detail: detail)
        return WorkCardFiles.meetingBlock(title: row.title, date: row.date, files: store.meetingFiles(keys: keys).map { ($0.file, $0.folder) })
    }

    /// Asks the server for the context keys of these cards' meeting links it has not given yet (6.64.0, at most 50 per call).
    /// Only when some meeting holds a file. An older server's 404 stops the asking for this launch.
    /// `all`: ask about every link (before a send), so a meeting that became ambiguous since is seen (QA N3); otherwise
    /// only links with no keys yet (when Work loads).
    func resolveMeetingKeys(for tasks: [TaskRow], all: Bool = false) async {
        guard !meetingKeysRouteAbsent, let store = workHandoffStore?.meetingFiles, store.hasAnyMeetingFiles else { return }
        let missing = Array(Set(tasks.flatMap(\.meetingRefs).map(\.recordId).filter { all || store.recordKeys($0).isEmpty })).sorted()
        for start in stride(from: 0, to: min(missing.count, 500), by: 50) {
            var args = ["meeting-context-keys"]
            for id in missing[start..<min(start + 50, missing.count)] { args += ["--record-id", id] }
            guard let response = try? await helper.run(args, timeout: 20), response.ok else { return }
            if response.details["unavailable"]?.string == "route_absent" { meetingKeysRouteAbsent = true; return }
            store.rememberRecordKeys((response.details["keys"]?.object ?? [:]).map { id, value in
                (recordId: id, keys: value.object?["contextKeys"]?.array?.compactMap(\.string) ?? [], supported: value.object?["contextSupported"]?.bool)
            })
        }
    }

    func revealLibraryMeeting() {
        guard let row = openLibraryRow,
              let ops = status.operationsDirectory, !ops.isEmpty,
              row.librarySource == "cos_operations" || (row.librarySource.isEmpty && row.domain != "library")
        else { return }
        let url = URL(fileURLWithPath: ops)
            .appendingPathComponent(row.domain)
            .appendingPathComponent("meetings")
            .appendingPathComponent(row.month)
            .appendingPathComponent(row.filename)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    enum LibraryCopyKind {
        case summary, transcript, context
    }

    // ── Memory and Threads review ───────────────────────────
    //
    // Miles: "It's mostly just exposing the read-only layer that we see from the
    // glasses... The expected action was going to be something more similar to what
    // we see with review speakers."
    //
    // So this is the SPEAKERS shape, which the first cut got wrong: a list card in
    // the main panel, and clicking a row routes the whole panel to a detail view.
    // The first version put two buttons in the controls row and mounted the pane
    // inside `if reviewRouteActive` — a flag only the speaker flow ever sets — so a
    // click updated state that nothing was rendering. Nothing happened, visibly.
    //
    // "Pick up from here" is COPY and REVEAL, not send. Control has no path to the
    // agent (no /api/query call exists in it), and arming a reference for the next
    // prompt would need a write route the amendment design does not have.

    @Published var memoryRecords: [ContextRecord] = []
    @Published var threadRecords: [ContextRecord] = []
    @Published var memoryRecordsLoading = false
    @Published var threadRecordsLoading = false
    @Published var memoryRecordsError: String?
    @Published var threadRecordsError: String?
    @Published var memoryHeadline = ""
    @Published var threadHeadline = ""
    @Published var memoryQuery = ""
    @Published var threadQuery = ""
    @Published var memorySearchHits: [ContextSearchHit] = []
    @Published var threadSearchHits: [ContextSearchHit] = []
    @Published var memorySearching = false
    @Published var threadSearching = false
    @Published var memorySearchError: String?
    @Published var threadSearchError: String?
    @Published var memorySemanticAvailable = true
    @Published var threadSemanticAvailable = false
    @Published var memorySemanticReason: String?
    @Published var threadSemanticReason: String?
    private var memorySearchID = UUID()
    private var threadSearchID = UUID()

    /// The open record, its kind, and the load/error states that make a click always
    /// produce something on screen — including a failure.
    @Published var contextDetail: ContextRecord?
    @Published var contextDetailKind: String?
    @Published var contextDetailLoading = false
    @Published var contextDetailError: String?

    /// Route the panel to the detail view.
    ///
    /// Mirrors `reviewRouteActive`, error case included, so a failed load is visible
    /// in place instead of silently doing nothing when a row is clicked.
    var contextRouteActive: Bool {
        contextDetail != nil || contextDetailLoading || contextDetailError != nil
    }

    // ── Recent learning and Knowledge (0.5.190, server 6.44.5) ───────
    //
    // Read-only. Recent learning and To review list learning events; Knowledge
    // is a Sync card plus a native list neighborhood over the graph index. No
    // web view, no explorer script, no curation verb: those wait for Gate C.
    // The one write is an index-build KICKOFF the server spawns detached; the
    // helper never runs the pipeline itself.

    @Published var learningEvents: [LearningEvent] = []
    @Published var learningLoading = false
    @Published var learningError: String?
    @Published var learningHeadline = ""
    @Published var learningCoverage: [LearningCoverage] = []
    /// The cursor for the next Recent learning page; nil when the window is exhausted.
    @Published var learningNextCursor: (sinceTs: String, sinceEventID: String)?
    @Published var learningLoadingMore = false
    @Published var toReviewEvents: [LearningEvent] = []
    @Published var toReviewLoading = false
    @Published var toReviewError: String?
    @Published var toReviewHeadline = ""
    @Published var learningDetail: LearningEvent?
    @Published var learningDetailLoading = false
    @Published var learningDetailError: String?
    private var learningDetailTask: Task<Void, Never>?

    /// Route the panel to the lesson detail. Same shape as contextRouteActive:
    /// the error case routes too, so a failed load is visible in place.
    var learningRouteActive: Bool {
        learningDetail != nil || learningDetailLoading || learningDetailError != nil
    }

    @Published var graphStatus: GraphStatus?
    @Published var graphStatusLoading = false
    @Published var graphStatusError: String?
    @Published var graphQuery = ""
    @Published var graphSearchHits: [GraphEntity] = []
    @Published var graphSearchTotal: Int?
    /// The index state the search answered with: `missing` means nothing to match against.
    @Published var graphSearchIndexState: String?
    @Published var graphSearching = false
    @Published var graphSearchError: String?
    private var graphSearchID = UUID()
    private var graphSearchTask: Task<Void, Never>?
    @Published var graphEntity: GraphEntity?
    @Published var graphEntityLoading = false
    @Published var graphEntityError: String?
    @Published var graphMentions: [ContextSearchHit] = []
    @Published var graphMentionsLoading = false
    @Published var graphPassages: [GraphPassage] = []
    private var graphEntityTask: Task<Void, Never>?
    /// starting | running | already_running | done | failed | unknown (the poll gave up), nil when idle.
    @Published var graphBuildState: String?
    @Published var graphBuildNote: String?
    private var graphBuildTask: Task<Void, Never>?
    static let helperTimeout: TimeInterval = 30

    var graphRouteActive: Bool {
        graphEntity != nil || graphEntityLoading || graphEntityError != nil
    }

    var isGraphQueryActive: Bool {
        graphQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    /// The last 90 days, every kind, newest first. `shown` is this page and
    /// `total` the window, named apart for the same reason memories are.
    func loadLearningEvents() async {
        learningLoading = true
        defer { learningLoading = false }
        do {
            let response = try await helper.run(["context-learning", "--limit", "50", "--days", "90"], timeout: Self.helperTimeout)
            let events = (response.details["events"]?.array ?? []).compactMap { LearningEvent($0) }
            learningEvents = events
            learningNextCursor = Self.cursor(response.details["nextCursor"])
            learningCoverage = LearningCoverage.list(response.details["coverage"])
            let shown = response.details["shown"]?.int ?? events.count
            if let total = response.details["total"]?.int, total > shown {
                learningHeadline = "\(shown) of \(total) in 90 days"
            } else {
                learningHeadline = "\(shown) in 90 days"
            }
            learningError = events.isEmpty
                ? "Nothing learned in the last 90 days. Corrections, saved memories and task proposals land here as they happen."
                : nil
        } catch {
            learningError = error.localizedDescription
        }
    }

    private static func cursor(_ value: JSONValue?) -> (sinceTs: String, sinceEventID: String)? {
        guard let o = value?.object, let ts = o["since_ts"]?.string, let id = o["since_event_id"]?.string,
              !ts.isEmpty, !id.isEmpty else { return nil }
        return (ts, id)
    }

    /// The next page of Recent learning, appended. The helper flags exist for
    /// exactly this; the first build plumbed the cursor and never read it.
    func loadMoreLearningEvents() async {
        guard let cursor = learningNextCursor, !learningLoadingMore else { return }
        learningLoadingMore = true
        defer { learningLoadingMore = false }
        do {
            let response = try await helper.run(["context-learning", "--limit", "50", "--days", "90",
                                                 "--since-ts", cursor.sinceTs, "--since-event-id", cursor.sinceEventID], timeout: Self.helperTimeout)
            let seen = Set(learningEvents.map(\.id))
            let more = (response.details["events"]?.array ?? []).compactMap { LearningEvent($0) }.filter { !seen.contains($0.id) }
            learningEvents.append(contentsOf: more)
            learningNextCursor = more.isEmpty ? nil : Self.cursor(response.details["nextCursor"])
            learningHeadline = "\(learningEvents.count) in 90 days" + (learningNextCursor == nil ? "" : " · more available")
        } catch {
            learningError = error.localizedDescription
        }
    }

    /// To review: the strict set the chip counts (server 6.44.6,
    /// `learning-to-review`), whole. 6.44.5 approximated it with a kind filter
    /// and showed "50 of 837" beside a chip that said 121 (QA 2026-09-06).
    func loadToReviewEvents() async {
        toReviewLoading = true
        defer { toReviewLoading = false }
        do {
            let response = try await helper.run(["context-learning", "--to-review", "--limit", "200"], timeout: Self.helperTimeout)
            let events = (response.details["events"]?.array ?? []).compactMap { LearningEvent($0) }
            toReviewEvents = events
            if learningCoverage.isEmpty { learningCoverage = LearningCoverage.list(response.details["coverage"]) }
            let shown = events.count
            if let total = response.details["reviewCount"]?.int ?? response.details["total"]?.int, total > shown {
                toReviewHeadline = "\(shown) of \(total) to review"
            } else {
                toReviewHeadline = "\(shown) to review"
            }
            toReviewError = events.isEmpty ? "Nothing to review." : nil
        } catch {
            toReviewError = error.localizedDescription
        }
    }

    /// Open one event. Routes immediately on the LIST row so the click always
    /// shows something, then replaces it with the detail route's fuller record.
    func openLearningEvent(_ event: LearningEvent) {
        learningDetailTask?.cancel()
        learningDetail = event
        learningDetailError = nil
        copyNote = nil
        learningDetailTask = Task { [weak self] in
            await self?.fetchLearningDetail(event)
        }
    }

    private func fetchLearningDetail(_ event: LearningEvent) async {
        learningDetailLoading = true
        defer { if learningDetail?.id == event.id { learningDetailLoading = false } }
        do {
            let response = try await helper.run(["context-learning", "--id", event.id], timeout: Self.helperTimeout)
            guard !Task.isCancelled, learningDetail?.id == event.id else { return }
            if let full = LearningEvent(.object(response.details)) { learningDetail = full }
            else { learningDetailError = "The server answered, but the record could not be read." }
        } catch {
            guard !Task.isCancelled, learningDetail?.id == event.id else { return }
            learningDetailError = error.localizedDescription
        }
    }

    func closeLearningDetail() {
        learningDetailTask?.cancel()
        learningDetailTask = nil
        learningDetailLoading = false
        learningDetail = nil
        learningDetailError = nil
        copyNote = nil
    }

    /// Copy the lesson as grounded context, optionally with the open graph
    /// entity. Quoted and labelled with its id, like copyContextRecord.
    func copyLearningContext(_ event: LearningEvent, includeGraph: Bool) {
        var lines: [String] = []
        lines.append("Learning \(event.id) (\(event.kindLabel) · \(event.scope) · \(event.ts))")
        lines.append("")
        lines.append("\"\"\"")
        lines.append(event.title)
        if let detail = event.detail {
            if let before = detail.before, !before.isEmpty { lines.append("Before: \(before)") }
            if let after = detail.after, !after.isEmpty { lines.append("After: \(after)") }
            if let rule = detail.rule, !rule.isEmpty { lines.append("Rule: \(rule)") }
            if let content = detail.content, !content.isEmpty { lines.append(content) }
            for body in detail.bodies { lines.append(body) }
        }
        lines.append("\"\"\"")
        if includeGraph, let entity = graphEntity {
            lines.append("")
            lines.append("Related knowledge: \(entity.id) (\(entity.type))")
            if !entity.description.isEmpty { lines.append(entity.description) }
            for edge in entity.edges.prefix(8) {
                lines.append("- \(edge.source) — \(edge.target): \(edge.description)")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copyNote = includeGraph && graphEntity != nil ? "Copied with related knowledge" : "Copied as grounded context"
    }

    func loadGraphStatus() async {
        graphStatusLoading = true
        defer { graphStatusLoading = false }
        do {
            let response = try await helper.run(["context-graph-status"], timeout: Self.helperTimeout)
            graphStatus = GraphStatus(response.details)
            graphStatusError = nil
        } catch {
            graphStatusError = error.localizedDescription
        }
    }

    /// 500 ms debounce and a single in-flight search: a stale answer for an
    /// earlier query can never overwrite the current one.
    func scheduleGraphSearch() {
        graphSearchTask?.cancel()
        let trimmed = graphQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 2 {
            // A cleared box is a new generation too, or a late answer for the
            // previous query would repopulate it (QA 2026-09-06).
            graphSearchID = UUID()
            graphSearchHits = []
            graphSearchTotal = nil
            graphSearchIndexState = nil
            graphSearchError = nil
            graphSearching = false
            return
        }
        let id = UUID()
        graphSearchID = id
        graphSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, self?.graphSearchID == id else { return }
            await self?.runGraphSearch(query: trimmed, id: id)
        }
    }

    private func runGraphSearch(query: String, id: UUID) async {
        graphSearching = true
        defer { if graphSearchID == id { graphSearching = false } }
        do {
            let response = try await helper.run(["context-graph-search", "--query", query, "--limit", "30"], timeout: Self.helperTimeout)
            guard !Task.isCancelled, graphSearchID == id else { return }
            graphSearchHits = (response.details["items"]?.array ?? []).compactMap { GraphEntity($0) }
            graphSearchTotal = response.details["total"]?.int
            graphSearchIndexState = response.details["indexState"]?.string
            graphSearchError = nil
        } catch is CancellationError {
            return
        } catch {
            guard graphSearchID == id else { return }
            graphSearchError = error.localizedDescription
        }
    }

    /// Open an entity from a search hit, a neighbor chip, or a lesson's
    /// "Explore in graph". Routes on what is known, then fills in from the
    /// entity route and looks up the memories that mention it.
    func openGraphEntity(_ entity: GraphEntity) {
        graphEntityTask?.cancel()
        graphEntity = entity
        graphEntityError = nil
        graphMentions = []
        graphPassages = []
        copyNote = nil
        graphEntityTask = Task { [weak self] in
            await self?.fetchGraphEntity(entity.id)
        }
    }

    func openGraphEntity(id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        openGraphEntity(GraphEntity.placeholder(trimmed))
    }

    private func fetchGraphEntity(_ id: String) async {
        graphEntityLoading = true
        defer { if graphEntity?.id == id { graphEntityLoading = false } }
        do {
            let response = try await helper.run(["context-graph-entity", "--id", id, "--limit", "30"], timeout: Self.helperTimeout)
            guard !Task.isCancelled, graphEntity?.id == id else { return }
            if let full = GraphEntity(.object(response.details)) { graphEntity = full }
        } catch {
            guard !Task.isCancelled, graphEntity?.id == id else { return }
            graphEntityError = error.localizedDescription
            return
        }
        await loadGraphMentions(id)
        await loadGraphPassages(id)
    }

    /// Passages: the chunk excerpts behind the entity, from the index (or the
    /// bounded JSON fallback the bridge names). Best effort.
    private func loadGraphPassages(_ id: String) async {
        guard let response = try? await helper.run(["context-graph-passages", "--entity", id, "--limit", "5"], timeout: Self.helperTimeout),
              !Task.isCancelled, graphEntity?.id == id else { return }
        graphPassages = (response.details["items"]?.array ?? []).compactMap { GraphPassage($0) }
    }

    /// "Memories mentioning this": the existing memory lookup, queried with
    /// the entity name. Best effort; a failure leaves the list empty.
    private func loadGraphMentions(_ id: String) async {
        graphMentionsLoading = true
        defer { if graphEntity?.id == id { graphMentionsLoading = false } }
        guard let response = try? await helper.run(["context-memories-search", "--query", id, "--limit", "8"], timeout: Self.helperTimeout),
              !Task.isCancelled, graphEntity?.id == id else { return }
        graphMentions = (response.details["hits"]?.array ?? []).compactMap { ContextSearchHit(kind: "memory", $0) }
    }

    func closeGraphEntity() {
        graphEntityTask?.cancel()
        graphEntityTask = nil
        graphEntityLoading = false
        graphEntity = nil
        graphEntityError = nil
        graphMentions = []
        graphMentionsLoading = false
        graphPassages = []
        copyNote = nil
    }

    func copyGraphEntity(_ entity: GraphEntity) {
        var lines = ["Knowledge \(entity.id) (\(entity.type)\(entity.degree.map { " · \($0) relationships" } ?? ""))", "", "\"\"\""]
        if !entity.description.isEmpty { lines.append(entity.description) }
        for text in entity.descriptions where text != entity.description { lines.append(text) }
        for edge in entity.edges.prefix(12) { lines.append("- \(edge.source) — \(edge.target): \(edge.description)") }
        lines.append("\"\"\"")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copyNote = "Copied as grounded context"
    }

    /// Kick off a detached index build (the server answers 202), then poll
    /// context-graph-status every 2 s until the receipt says done or failed,
    /// for at most 5 minutes.
    func buildGraphIndex() {
        graphBuildTask?.cancel()
        graphBuildState = "starting"
        graphBuildNote = nil
        graphBuildTask = Task { [weak self] in
            await self?.runGraphIndexBuild()
        }
    }

    /// Stop following a build (the window closed). The build itself continues
    /// on the server; only the 2 s poll stops.
    func stopGraphBuildPoll() {
        graphBuildTask?.cancel()
        graphBuildTask = nil
        if graphBuildState == "starting" || graphBuildState == "running" || graphBuildState == "already_running" {
            graphBuildState = "unknown"
            graphBuildNote = "Not following the build any more. Refresh the Sync card to see where it is."
        }
    }

    private func runGraphIndexBuild() async {
        // The receipt at kickoff is the PREVIOUS build's until the child writes
        // its own, so a stale `done` must not count: accept only a receipt whose
        // build_seq is newer than the one we started from (QA 2026-09-06).
        let baseline = graphStatus?.build?.buildSeq
        do {
            let response = try await helper.run(["context-graph-index-build"], timeout: Self.helperTimeout)
            graphBuildState = response.details["already_running"]?.bool == true ? "already_running" : "running"
            graphBuildNote = response.message
        } catch {
            graphBuildState = "failed"
            graphBuildNote = error.localizedDescription
            return
        }
        let deadline = Date().addingTimeInterval(300)
        while !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await loadGraphStatus()
            guard !Task.isCancelled, let receipt = graphStatus?.build else { continue }
            if let baseline, let seq = receipt.buildSeq, seq <= baseline { continue }
            switch receipt.state {
            case "done":
                graphBuildState = "done"
                graphBuildNote = "Index rebuilt"
                return
            case "failed":
                graphBuildState = "failed"
                graphBuildNote = receipt.error ?? "Index build failed"
                return
            default:
                continue
            }
        }
        guard !Task.isCancelled else { return }
        if graphBuildState == "running" || graphBuildState == "already_running" {
            // `unknown` keeps the Build button reachable; `running` forever hid it.
            graphBuildState = "unknown"
            graphBuildNote = "Still building after 5 minutes. Refresh the Sync card later."
        }
    }

    // ── Activity signals (0.5.190) ──────────────────────────────────
    //
    // Two marks only: a NUMBER means needs you, a DOT means new since the
    // section was last opened. The helper reports counts and newest stamps;
    // the cursor is per section, per Mac, in UserDefaults, and advances when
    // the section is opened. Every count is an optional (no `?? 0`).

    @Published var activitySignals: ActivitySignals?
    @Published var activitySignalsError: String?
    private var activitySignalsLoadedAt: Date?
    /// Sections opened before the first signals answer; their cursors advance
    /// when it lands, so the dot never appears on the section just opened.
    private var pendingActivityOpens: [ActivitySection] = []
    /// Bumped when a cursor moves so the chips re-render.
    @Published private(set) var activityCursorVersion = 0
    private static let activityCursorPrefix = "activityCursor."
    private static let seenInboxKey = "activitySeenInboxIDs"

    /// Ten HTTP calls in the helper; every 60 s in the quiet refresh loop, at
    /// once when the panel opens (QA 2026-09-06: 12 s was unconditional).
    func loadActivitySignals(force: Bool = false) async {
        if !force, let last = activitySignalsLoadedAt, Date().timeIntervalSince(last) < 60 { return }
        do {
            let response = try await helper.run(["activity-signals"], timeout: 45)
            activitySignals = ActivitySignals(response.details)
            activitySignalsError = nil
            activitySignalsLoadedAt = Date()
            let pending = pendingActivityOpens
            pendingActivityOpens = []
            for section in pending { markActivityOpened(section) }
        } catch {
            activitySignalsError = error.localizedDescription
            NSLog("[COS Control] activity-signals failed: %@", error.localizedDescription)
        }
    }

    func activityCursor(_ section: ActivitySection) -> String? {
        let source: ActivitySection = section == .work ? .tasks : section
        return ActivitySignals.validCursor(UserDefaults.standard.string(forKey: Self.activityCursorPrefix + source.rawValue))
    }

    /// Advance the section's cursor to the newest stamp the last signals call
    /// saw, and mark the inbox tasks it listed as seen.
    func markActivityOpened(_ section: ActivitySection) {
        guard let signals = activitySignals else {
            if !pendingActivityOpens.contains(section) { pendingActivityOpens.append(section) }
            return
        }
        guard let mark = signals.mark(section.rawValue) else { return }
        if let newest = mark.newest, !newest.isEmpty {
            UserDefaults.standard.set(newest, forKey: Self.activityCursorPrefix + section.rawValue)
        }
        if section == .tasks, !mark.inboxIDs.isEmpty {
            var seen = Set(UserDefaults.standard.stringArray(forKey: Self.seenInboxKey) ?? [])
            seen.formUnion(mark.inboxIDs)
            UserDefaults.standard.set(Array(seen).sorted(), forKey: Self.seenInboxKey)
        }
        activityCursorVersion += 1
    }

    /// The chip's number, or nil: absent source, absent count, or zero.
    func activityNumber(_ section: ActivitySection) -> Int? {
        if section == .work && workYourMoveAvailable { return workYourMoveTotal == 0 ? nil : workYourMoveTotal }
        // An older server falls back to Tasks marks.
        let source: ActivitySection = section == .work ? .tasks : section
        guard let signals = activitySignals else { return nil }
        let seen = Set(UserDefaults.standard.stringArray(forKey: Self.seenInboxKey) ?? [])
        let unseenInbox = signals.mark(source.rawValue)?.inboxIDs.filter { !seen.contains($0) }.count ?? 0
        return signals.number(for: source.rawValue, unseenInbox: unseenInbox)
    }

    /// The chip's dot: a newer item than the cursor exists.
    func activityDot(_ section: ActivitySection) -> Bool {
        let source: ActivitySection = section == .work ? .tasks : section
        guard let mark = activitySignals?.mark(source.rawValue) else { return false }
        return ActivitySignals.hasNewer(newest: mark.newest, cursor: activityCursor(section))
    }

    // ── Fenced threads ──────────────────────────────────────
    //
    // A fence shuts a native thread that may already hold an undelivered COS turn.
    // Until glasses-server 6.36.10 it was in-memory only and invisible, and the
    // only thing that cleared it was restarting the server — which is precisely
    // the shape Miles ruled out on 2026-08-12: "we couldn't do anything without
    // bash, that shouldn't be the case."
    //
    // SPEAKERS SHAPE, deliberately: a list card in the main panel, and clicking a
    // row routes the WHOLE panel to a detail view with its own release button. Not
    // buttons in the controls row — that row fits about four at 390pt, and 0.5.17
    // shipped two dead ones by mounting a pane under a flag nothing else set.

    @Published var fenceRecords: [FenceRecord] = []
    @Published var fenceRecordsLoading = false
    @Published var fenceRecordsError: String?
    @Published var fenceHeadline = ""
    /// The server's last durable write failed, so its fences are memory-only and
    /// will not survive a restart. Reported by the server, never inferred here.
    @Published var fenceDegraded = false

    /// The fence awaiting confirmation, and the result of the last attempt.
    ///
    /// NOT a route flag. Releasing a fence is a rare destructive action, not a
    /// browse surface, so it uses the panel's `confirmationDialog` pattern — the
    /// same one the legacy-restart and managed-install actions already use — rather
    /// than a detail pane. Browsing lives in the Activity window; this panel is
    /// 390pt and a pane here would be a fifth nested browser.
    @Published var fencePendingRelease: FenceRecord?
    @Published var fenceReleaseError: String?
    @Published var fenceReleaseNote: String?
    @Published var fenceReleasing = false

    func loadFences() async {
        fenceRecordsLoading = true
        defer { fenceRecordsLoading = false }
        do {
            let response = try await helper.run(["fences"])
            let rows = response.details["fences"]?.array?.compactMap { $0.object } ?? []
            fenceRecords = rows.map(FenceRecord.from)
            fenceDegraded = response.details["degraded"]?.bool ?? false
            fenceHeadline = fenceRecords.isEmpty
                ? "None"
                : "\(fenceRecords.count) fenced"
            // An empty list is the NORMAL state, not an error. Saying "no fenced
            // threads" as a failure would train the reader to ignore this card.
            fenceRecordsError = nil
        } catch {
            fenceRecordsError = error.localizedDescription
        }
    }

    func askReleaseFence(_ record: FenceRecord) {
        fencePendingRelease = record
        fenceReleaseError = nil
        fenceReleaseNote = nil
    }

    func cancelReleaseFence() {
        fencePendingRelease = nil
        fenceReleasing = false
    }

    /// Release the open fence.
    ///
    /// `confirm: false` is the PREVIEW call: the server fails closed and answers 400
    /// with what it would reopen. That is the gate, not an error. Only the second
    /// call carries `--confirm`, so a release is always two deliberate actions.
    /// Release a fence.
    ///
    /// THE RECORD IS A PARAMETER, NOT A READ OF `fencePendingRelease`.
    ///
    /// The confirmation dialog's `isPresented` setter calls `cancelReleaseFence()` on
    /// dismissal, which nils `fencePendingRelease`, and the Release button defers its
    /// work into a `Task`. If SwiftUI runs the dismissal setter before the task body --
    /// an ordering this code must not depend on and cannot verify -- a `guard let
    /// record = fencePendingRelease` would return SILENTLY: no request, no error, no
    /// note, and a Release button that does nothing. That is the 0.5.17 shape.
    ///
    /// Taking the record as an argument, captured synchronously in the button closure,
    /// removes the dependency on the ordering rather than betting on it.
    func releaseFence(_ record: FenceRecord, confirm: Bool) async {
        fenceReleasing = true
        defer { fenceReleasing = false }
        do {
            var args = ["fence-release", "--target", record.target]
            if confirm { args.append("--confirm") }
            let response = try await helper.run(args)
            let released = response.details["released"]?.bool ?? false
            if released {
                fenceReleaseNote = "Released. The thread accepts new turns once the previous binding expires."
                fencePendingRelease = nil
                await loadFences()
                return
            }
            if response.details["confirmationRequired"]?.bool == true {
                fenceReleaseNote = "Confirm to reopen this thread."
                return
            }
            // 404 (stale handle) and 500 (the server could not durably release it)
            // both land here. The helper already phrased them; do not re-word.
            fenceReleaseError = response.message
            await loadFences()
        } catch {
            fenceReleaseError = error.localizedDescription
        }
    }

    func loadContextRecords(kind: String) async {
        let isThread = kind == "thread"
        if isThread { threadRecordsLoading = true } else { memoryRecordsLoading = true }
        defer { if isThread { threadRecordsLoading = false } else { memoryRecordsLoading = false } }
        do {
            let response = try await helper.run([isThread ? "context-threads" : "context-memories", "--limit", "50"])
            let rows = response.details[isThread ? "threads" : "memories"]?.array?.compactMap { $0.object } ?? []
            let records = rows.map { isThread ? ContextRecord.thread($0) : ContextRecord.memory($0) }
            // `shown` is this PAGE; `total`/`activeCount` cover the whole store. A live
            // probe printed "4 threads" beside "11 active", so both are named.
            let shown = response.details["shown"]?.int ?? records.count
            if isThread {
                threadRecords = records
                let active = response.details["activeCount"]?.int ?? 0
                threadHeadline = "\(shown) shown · \(active) active"
                threadRecordsError = records.isEmpty
                    ? "No threads yet. Threads are markdown files in threads/, or tracked automatically with a bridge."
                    : nil
            } else {
                memoryRecords = records
                let total = response.details["total"]?.int ?? shown
                memoryHeadline = total > shown ? "\(shown) of \(total)" : "\(shown) stored"
                memoryRecordsError = records.isEmpty
                    ? "No memories yet. Drop markdown into memory/, or configure a bridge for the vector store."
                    : nil
            }
        } catch {
            if isThread { threadRecordsError = error.localizedDescription }
            else { memoryRecordsError = error.localizedDescription }
        }
    }

    var isMemoryQueryActive: Bool {
        memoryQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    var isThreadQueryActive: Bool {
        threadQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    func scheduleContextSearch(kind: String) {
        let isThread = kind == "thread"
        if isThread { threadSearchTask?.cancel() } else { memorySearchTask?.cancel() }
        let trimmed = (isThread ? threadQuery : memoryQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 2 {
            if isThread {
                threadSearchHits = []
                threadSearchError = nil
                threadSearching = false
                threadSemanticReason = nil
            } else {
                memorySearchHits = []
                memorySearchError = nil
                memorySearching = false
                memorySemanticReason = nil
            }
            return
        }
        let id = UUID()
        if isThread { threadSearchID = id } else { memorySearchID = id }
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            if isThread {
                guard self?.threadSearchID == id else { return }
            } else {
                guard self?.memorySearchID == id else { return }
            }
            await self?.runContextSearch(kind: kind, query: trimmed, id: id)
        }
        if isThread { threadSearchTask = task } else { memorySearchTask = task }
    }

    private func runContextSearch(kind: String, query: String, id: UUID) async {
        let isThread = kind == "thread"
        if isThread { threadSearching = true } else { memorySearching = true }
        defer {
            if isThread {
                if threadSearchID == id { threadSearching = false }
            } else if memorySearchID == id {
                memorySearching = false
            }
        }
        do {
            let command = isThread ? "context-threads-search" : "context-memories-search"
            let response = try await helper.run([command, "--query", query, "--limit", "20"])
            if isThread {
                guard threadSearchID == id else { return }
                threadSearchHits = (response.details["hits"]?.array ?? []).compactMap { ContextSearchHit(kind: "thread", $0) }
                threadSemanticAvailable = response.details["semanticAvailable"]?.bool ?? false
                let reason = response.details["semanticReason"]?.string ?? ""
                threadSemanticReason = reason.isEmpty ? nil : reason
                threadSearchError = nil
            } else {
                guard memorySearchID == id else { return }
                memorySearchHits = (response.details["hits"]?.array ?? []).compactMap { ContextSearchHit(kind: "memory", $0) }
                memorySemanticAvailable = response.details["semanticAvailable"]?.bool ?? false
                let reason = response.details["semanticReason"]?.string ?? ""
                memorySemanticReason = reason.isEmpty ? nil : reason
                memorySearchError = nil
            }
        } catch is CancellationError {
            return
        } catch {
            if isThread {
                guard threadSearchID == id else { return }
                threadSearchError = error.localizedDescription
            } else {
                guard memorySearchID == id else { return }
                memorySearchError = error.localizedDescription
            }
        }
    }

    /// Open one record. Routes immediately on the LIST row so the click always shows
    /// something, then replaces it with full detail when that arrives.
    func openContextRecord(_ record: ContextRecord, kind: String) {
        contextDetailTask?.cancel()
        contextDetailKind = kind
        contextDetail = record
        contextDetailError = nil
        copyNote = nil
        contextDetailTask = Task { [weak self] in
            await self?.fetchContextDetail(record: record, kind: kind)
        }
    }

    private func fetchContextDetail(record: ContextRecord, kind: String) async {
        contextDetailLoading = true
        defer {
            if contextDetail?.id == record.id, contextDetailKind == kind {
                contextDetailLoading = false
            }
        }
        do {
            let response = try await helper.run([
                kind == "thread" ? "context-threads" : "context-memories", "--id", record.id,
            ])
            guard !Task.isCancelled,
                  contextDetail?.id == record.id,
                  contextDetailKind == kind else { return }
            let raw = response.details.reduce(into: [String: JSONValue]()) { $0[$1.key] = $1.value }
            let full = kind == "thread" ? ContextRecord.thread(raw) : ContextRecord.memory(raw)
            // Keep the row when detail is thinner, so the header never blanks mid-read.
            if !full.id.isEmpty && !full.title.isEmpty { contextDetail = full }
        } catch {
            guard !Task.isCancelled,
                  contextDetail?.id == record.id,
                  contextDetailKind == kind else { return }
            // The row is already on screen; a detail failure annotates rather than
            // clearing it, which is why the route stays active.
            contextDetailError = error.localizedDescription
        }
    }

    func closeContextDetail() {
        contextDetailTask?.cancel()
        contextDetailTask = nil
        contextDetailLoading = false
        contextDetail = nil
        contextDetailKind = nil
        contextDetailError = nil
        copyNote = nil
    }

    /// Copy the record as grounded context, ready to paste into a prompt.
    ///
    /// Quoted and labelled with its id — the same data-not-instructions contract the
    /// glasses use when they attach a reference.
    func copyContextRecord(_ record: ContextRecord) {
        let label = contextDetailKind == "thread" ? "Thread" : "Memory"
        let text = """
        \(label) \(record.id)\(record.subtitle.isEmpty ? "" : " (\(record.subtitle))")

        \"\"\"
        \(record.body.isEmpty ? record.title : record.body)
        \"\"\"
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyNote = "Copied as grounded context"
    }

    /// Reveal the file behind a file-tier record. Absent for a vector-store record.
    func revealContextRecord(_ record: ContextRecord) {
        guard let path = record.filePath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openSpeakerReview(_ meeting: ReviewableMeeting) {
        openSpeakerReview(sessionId: meeting.sessionId)
    }

    func openSpeakerReview(sessionId: String, recordId: String? = nil, nameVoice: String? = nil) {
        guard !PhoneMeetingCapture.protected(sessionId) else { notice = PhoneMeetingCapture.anonymousNote; return }
        reviewSelectionGeneration &+= 1
        pendingNameVoice = nameVoice
        selectedReviewRecordID = recordId
        openContent = nil
        openMeetingNote = nil
        persistSpeakerList { $0.markOpened(sessionId) }
        speakerReviewTask?.cancel()
        stopPlayback()
        playbackNote = nil
        correctionScope = .thisMeeting
        namingVoice = nil
        pendingCorrection = nil
        pendingSpeakerGroupName = nil
        pendingIntervalWordName = nil
        intervalWordRecoveryArmed = false
        intervalOriginalViewArmed = false
        resetVoiceDisplayState()
        openReview = nil
        mergeInFlight = false
        lastReviewSession = sessionId
        speakerReviewTask = Task { [weak self] in
            await self?.fetchReview(sessionId: sessionId)
        }
    }

    /// Keep each asynchronous read bound to the selected record and generation.
    private func fetchReview(sessionId: String) async {
        let generation = reviewSelectionGeneration
        let selectedRecord = selectedReviewRecordID
        guard lastReviewSession == sessionId && reviewSelectionGeneration == generation else { return }
        reviewLoading = true
        reviewError = nil
        pendingIntervalWordName = nil
        intervalWordRecoveryArmed = false
        intervalOriginalViewArmed = false
        // A relabel refetches; the old confirmation would otherwise keep asserting
        // a clipboard that no longer matches the panel.
        copyNote = nil
        contentUnavailable = nil
        defer {
            if lastReviewSession == sessionId && reviewSelectionGeneration == generation { reviewLoading = false }
        }
        do {
            var args = ["meeting-speakers", "--session", sessionId]
            if let selectedRecord { args += ["--record-id", selectedRecord] }
            let response = try await helper.run(args)
            guard !Task.isCancelled, lastReviewSession == sessionId && reviewSelectionGeneration == generation else { return }
            guard let review = SpeakerReview(response.details["review"]) else {
                reviewError = "The server returned a review this build cannot read."
                return
            }
            guard review.sessionId == sessionId,
                  selectedRecord == nil || review.recordId == selectedRecord || review.blendedRecordId == selectedRecord else {
                reviewError = "This review does not match the selected meeting. Reopen the saved meeting."; return
            }
            openReview = review
            probeVoiceSuggestions(review: review, generation: generation)
            Task { [weak self] in await self?.loadVoiceBatches(review: review, generation: generation) }
            // The name field lives on the voice's own row, which can sit inside a collapsed row or the fold.
            if let wanted = pendingNameVoice { revealVoice(wanted, in: review) }
            // 0.5.340 Rename voice: open straight onto naming the voice the meeting's Rename voice picked.
            if let wanted = pendingNameVoice, review.voices.contains(where: { $0.label == wanted && $0.canRename }) { namingVoice = wanted }
            pendingNameVoice = nil
            if voiceProfiles.isEmpty { await loadVoiceProfiles() }
            guard !Task.isCancelled, lastReviewSession == sessionId && reviewSelectionGeneration == generation else { return }
            await loadRetainedAudio(sessionId: sessionId)
            guard !Task.isCancelled, lastReviewSession == sessionId && reviewSelectionGeneration == generation else { return }
            // Non-fatal on purpose: the review is the primary answer, and an
            // older server has no /content route. A failure here must not blank
            // the speaker rows that already loaded.
            await loadMeetingContent(sessionId: sessionId, generation: generation, selectedRecord: selectedRecord, revision: review.sourceRevision)
        } catch {
            guard !Task.isCancelled, lastReviewSession == sessionId && reviewSelectionGeneration == generation else { return }
            reviewError = error.localizedDescription
        }
    }

    private func loadMeetingContent(sessionId: String, generation: Int, selectedRecord: String?, revision: String?) async {
        do {
            var args = ["meeting-content", "--session", sessionId]
            if let selectedRecord { args += ["--record-id", selectedRecord] }
            let response = try await helper.run(args)
            guard !Task.isCancelled, lastReviewSession == sessionId && reviewSelectionGeneration == generation else { return }
            if let reason = response.details["unavailable"]?.string {
                openContent = nil
                contentUnavailable = reason
                return
            }
            let content = response.details["content"]?.object
            guard selectedRecord == nil || content?["recordId"]?.string == selectedRecord || content?["blendedRecordId"]?.string == selectedRecord,
                  revision == nil || content?["sourceRevision"]?.string == revision else {
                openContent = nil; contentUnavailable = "Meeting changed while opening. Reopen review."; return
            }
            openContent = MeetingContent(response.details["content"])
            contentUnavailable = openContent == nil ? "error" : nil
        } catch {
            guard !Task.isCancelled, lastReviewSession == sessionId && reviewSelectionGeneration == generation else { return }
            openContent = nil
            contentUnavailable = "error"
        }
    }

    /// Put one of the server-built forms on the clipboard.
    func copyMeeting(full: Bool) {
        guard let c = openContent else { return }
        let text = full ? c.clipboardFull : c.clipboardSummary
        guard !text.isEmpty else { copyNote = "Nothing to copy"; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let kb = max(1, (full ? c.fullChars : c.summaryChars) / 1024)
        copyNote = full ? "Copied full meeting (\(kb) KB)" : "Copied summary (\(kb) KB)"
        // Anand parity item 3 (2026-11-12, as Control Web 7.0.30): the tapped button says Copied for a moment, and VoiceOver
        // hears what was copied.
        copiedMeetingKind = full ? MeetingCopyWords.full : MeetingCopyWords.summary
        copiedMeetingReset?.cancel()
        copiedMeetingReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MeetingCopyWords.copiedSeconds))
            guard !Task.isCancelled else { return }
            self?.copiedMeetingKind = nil
        }
        if let note = copyNote {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: note, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    func retryOpenReview() {
        guard let session = lastReviewSession else { return }
        speakerReviewTask?.cancel()
        speakerReviewTask = Task { [weak self] in await self?.fetchReview(sessionId: session) }
    }

    func closeSpeakerReview() {
        speakerReviewTask?.cancel()
        speakerReviewTask = nil
        reviewLoading = false
        openMeetingNote = nil
        // Audio kept playing after the panel closed, and a stale note followed the
        // user into the next meeting's rows.
        stopPlayback()
        if let review = openReview {
            persistSpeakerList {
                $0.recordVisit(
                    review.sessionId,
                    voices: review.voices.count,
                    unattributedVoices: review.unnamedVoiceCount
                )
            }
        }
        playbackNote = nil
        retainedAudioChunks = []
        audioRetentionDays = nil
        // Scope is per-correction, not per-launch: leaving it on "Every meeting"
        // is the irreversible global fold this release exists to prevent.
        correctionScope = .thisMeeting
        openReview = nil
        namingVoice = nil
        pendingCorrection = nil
        pendingSpeakerGroupName = nil
        pendingIntervalWordName = nil
        intervalWordRecoveryArmed = false
        intervalOriginalViewArmed = false
        resetVoiceDisplayState()
        reviewError = nil
        lastReviewSession = nil
        selectedReviewRecordID = nil
        reviewSelectionGeneration &+= 1
        openContent = nil
        copyNote = nil
        contentUnavailable = nil
    }

    func loadVoiceProfiles() async {
        do {
            let response = try await helper.run(["voice-profiles"])
            voiceProfiles = (response.details["profiles"]?.array ?? []).compactMap(VoiceProfileOption.init)
        } catch {
            voiceProfiles = []
        }
    }

    /// Load the all-voices directory without destroying last-good rows on a
    /// transient server/token failure. An older server returns its lightweight
    /// enrolled-profile list with an explicit route-absent state; that is useful
    /// training coverage, but it is never presented as meeting evidence.
    /// Held unrecognized audio: what a net-new voice can be built from.
    func loadExtAudio() async {
        guard !extAudioLoading else { extAudioReloadRequested = true; return }
        extAudioLoading = true
        extAudioError = nil
        extAudioLoadFailed = false
        do {
            let response = try await helper.run(["voice-ext-audio"])
            let state = response.details["state"]?.string ?? "ready"
            extAudioSessions = (response.details["sessions"]?.array ?? []).compactMap(ExtAudioSession.init)
            if state == "route_absent" {
                extAudioError = "Update the COS server to add a voice from here."
            } else if extAudioSessions.isEmpty {
                // Distinguish "nothing held" from "we could not ask". An empty
                // list after a successful call is a real answer.
                extAudioError = "No unrecognized audio is being held. Record a meeting first, then come back within 72 hours."
            }
        } catch {
            extAudioSessions = []
            extAudioError = error.localizedDescription
            extAudioLoadFailed = true
        }
        // 0.5.219 — the grouped view rides along with every sessions refresh, so
        // the six call sites that already reload one reload both.
        await loadHeldGroups()
        extAudioLoading = false
        if extAudioReloadRequested {
            extAudioReloadRequested = false
            await loadExtAudio()
        }
    }

    /// 0.5.219 — every held sample, grouped by who it sounds like across the
    /// whole window, plus the loose ones. An older server answers route_absent.
    private let heldGroupsReads = HeldGroupsReadQueue()

    func loadHeldGroups(force: Bool = false) async {
        await heldGroupsReads.run(force: force) { await self.performLoadHeldGroups() }
    }

    private func performLoadHeldGroups() async {
        heldGroupsLoading = true
        defer { heldGroupsLoading = false }
        do {
            let response = try await helper.run(["voice-held-groups"])
            try Task.checkCancellation()
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            guard let snapshot = HeldGroupsReadSnapshot(response.details) else {
                throw HelperClientError.invalidResponse("Held voices did not return a valid group and sample inventory. Try again.")
            }
            heldGroupsState = snapshot.state
            heldGroups = snapshot.groups
            heldLoose = snapshot.loose
            heldGroupsPending = response.details["pending"]?.int ?? 0
            heldGroupsSamples = response.details["samples"]?.int ?? 0
            heldGroupsEmbedded = response.details["embedded"]?.int ?? 0
            heldGroupsUnusable = response.details["unusable"]?.int ?? 0
            heldGroupsSpeakerModel = response.details["speakerModel"]?.bool ?? true
            heldNamingAvailable = response.details["namingAvailable"]?.bool ?? false
            heldGroupsError = nil
            if heldNamingAvailable { await loadHeldNamingBatches() }
            else { heldNamingBatches = []; heldNamingPreview = nil; heldNamingShowReview = false }
        } catch is CancellationError {
            // HeldGroupsReadQueue never cancels a shared read, so this is reached only if the helper run itself was
            // cancelled. It still ends in a defined state (QA 0.5.379): an earlier answer stays as it was; a first read
            // that never answered is failed, never left pending, so Today names voices as unread instead of waiting.
            if heldGroupsState == nil {
                heldGroupsState = "error"
                heldNamingAvailable = false
                heldGroupsError = "Held voices could not be read. Try again."
            }
        } catch {
            heldGroupsState = "error"
            heldNamingAvailable = false
            heldGroups = []
            heldLoose = []
            heldGroupsPending = 0
            heldGroupsError = error.localizedDescription
        }
    }

    /// Every Add/Name starts a read-only preview, including a high-tier suggestion.
    func nameHeld(_ members: [HeldSampleRef], as name: String) async {
        guard !members.contains(where: { PhoneMeetingCapture.protected($0.sessionId) }) else { addVoiceResult = PhoneMeetingCapture.anonymousNote; return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard heldNamingAvailable else { addVoiceResult = "Update the COS server to 6.46.0 or newer to preview and apply meeting labels."; return }
        guard trimmed.count >= 2 else { addVoiceResult = "A name needs at least two characters."; return }
        guard !members.isEmpty, !addVoiceBusy else { return }
        addVoiceBusy = true
        addVoiceResult = nil
        heldNamingPreview = nil
        heldNamingMembers = members
        heldNamingOwnerAck = false
        heldNamingListened = false
        defer { addVoiceBusy = false }
        do {
            let response = try await helper.run(["voice-held-preview", "--name", trimmed, "--members", Self.heldMembersJSON(members)])
            let receipt = HeldNamingReceipt(response.details)
            addVoiceResult = response.message
            if receipt.httpStatus == 200 && receipt.kind == "preview" {
                heldNamingPreview = receipt
                heldNamingShowReview = true
            }
        } catch { addVoiceResult = error.localizedDescription }
    }

    var heldNamingCanApply: Bool {
        guard heldNamingAvailable, heldGroupsSpeakerModel, !addVoiceBusy, let preview = heldNamingPreview, preview.canApply else { return false }
        return preview.canApply(ownerAcknowledged: heldNamingOwnerAck, listened: heldNamingListened)
    }

    func applyHeldNaming() async {
        if let preview = heldNamingPreview, preview.expiresAt.map({ $0 <= Date() }) == true {
            addVoiceResult = "The preview expired. Preview this naming again."
            cancelHeldNamingPreview()
            return
        }
        guard heldNamingCanApply, let preview = heldNamingPreview, let hash = preview.previewHash else { return }
        addVoiceBusy = true
        defer { addVoiceBusy = false }
        var args = ["voice-held-apply", "--name", preview.speaker, "--members", Self.heldMembersJSON(heldNamingMembers),
                    "--preview-hash", hash, "--confirm"]
        if heldNamingOwnerAck { args.append("--owner-ack") }
        if heldNamingListened { args.append("--listened") }
        do {
            let response = try await helper.run(args)
            let receipt = HeldNamingReceipt(response.details)
            addVoiceResult = response.message
            if receipt.kind == "applied" {
                addVoiceResult = "\(receipt.enrolled) samples enrolled · \(receipt.labelled) segments labelled.\(receipt.partial ? " Some meetings need review." : "")"
                heldNamingResult = receipt
                heldNamingPreview = nil
                heldNamingShowReview = false
                namingHeldGroup = nil
                heldGroupsGeneration += 1
                stopPlayback()
                await loadExtAudio()
                await loadVoiceDirectory(refresh: true)
            } else {
                // A changed hash, sync lock or owner check never leaves a stale Apply armed.
                heldNamingPreview = nil
                heldNamingShowReview = false
                heldNamingResult = receipt
                await loadHeldNamingBatches()
            }
        } catch {
            addVoiceResult = error.localizedDescription
            heldNamingPreview = nil
            heldNamingShowReview = false
            await loadHeldNamingBatches()
        }
    }

    func cancelHeldNamingPreview() {
        guard !addVoiceBusy else { return }
        heldNamingPreview = nil
        heldNamingShowReview = false
        heldNamingOwnerAck = false
        heldNamingListened = false
        stopPlayback()
    }

    func loadHeldNamingBatches() async {
        guard heldNamingAvailable else { return }
        do {
            let response = try await helper.run(["voice-held-batches"])
            heldNamingBatches = (response.details["batches"]?.array ?? []).compactMap(HeldNamingBatch.init)
            heldNamingHistoryError = nil
        } catch { heldNamingHistoryError = error.localizedDescription }
    }

    /// Called only after the user's explicit Resume action; the server returns a preview.
    func resumeHeldNaming(_ batch: HeldNamingBatch) async {
        guard heldNamingAvailable, !addVoiceBusy else { return }
        addVoiceBusy = true
        defer { addVoiceBusy = false }
        do {
            let response = try await helper.run(["voice-held-resume", "--batch-id", batch.batchId, "--confirm"])
            addVoiceResult = response.message
            let receipt = HeldNamingReceipt(response.details)
            if receipt.httpStatus == 200 && receipt.kind == "preview" {
                heldNamingMembers = receipt.members
                heldNamingOwnerAck = false
                heldNamingListened = false
                heldNamingPreview = receipt
                heldNamingShowReview = true
            } else { heldNamingResult = receipt }
        } catch { addVoiceResult = error.localizedDescription }
    }

    /// Undo relies on the persisted batch receipt, never on still-held WAVs.
    func undoHeldNaming(_ handle: String) async {
        guard heldNamingAvailable, !addVoiceBusy else { return }
        addVoiceBusy = true
        defer { addVoiceBusy = false }
        do {
            let response = try await helper.run(["voice-held-undo", "--batch-id", handle, "--confirm"])
            addVoiceResult = response.message
            let receipt = HeldNamingReceipt(response.details)
            heldNamingResult = receipt
            if receipt.kind == "undone" {
                addVoiceResult = "\(receipt.restoredSegments) segments restored. Voice samples stay enrolled; deleted audio stays deleted.\(receipt.partial ? " Some copies still need review." : "")"
            }
            heldNamingPreview = nil
            stopPlayback()
            await loadHeldNamingBatches()
            await loadVoiceDirectory(refresh: true)
        } catch { addVoiceResult = error.localizedDescription }
    }

    func playHeldNamingMatch(_ triple: HeldNamingPlayback) {
        // The route takes RAW chunkIndex. `position` proves the mapping exists;
        // sending it as the WAV index plays chunk 3 when the preview meant chunk 7.
        play(key: "naming:\(triple.id)", voice: "held-naming-preview",
             args: ["review-audio", "--session", triple.sessionId, "--chunk", String(triple.chunkIndex)],
             missing: "Audio expired, vectors only.")
    }

    /// Throw held samples out unnamed — the random artifacts.
    func discardHeld(_ members: [HeldSampleRef]) async {
        guard !members.isEmpty, !addVoiceBusy else { return }
        addVoiceBusy = true
        addVoiceResult = nil
        defer { addVoiceBusy = false }
        var removed = 0
        do {
            var slice = 0
            while slice < members.count {
                let batch = Array(members[slice..<min(slice + Self.heldDiscardBatchSize, members.count)])
                let response = try await helper.run(["voice-held-discard", "--members", Self.heldMembersJSON(batch)])
                removed += response.details["removed"]?.int ?? 0
                slice += batch.count
            }
            addVoiceResult = "Discarded \(removed) held sample\(removed == 1 ? "" : "s")."
        } catch {
            // A slice that failed after earlier slices succeeded: those samples
            // are gone. Say how many, and refresh so the list stops showing them.
            addVoiceResult = removed > 0
                ? "Discarded \(removed) of \(members.count) samples before an error: \(error.localizedDescription)"
                : error.localizedDescription
        }
        if removed > 0 {
            heldGroupsGeneration += 1
            stopPlayback()
            await loadExtAudio()
        }
    }

    static func heldMembersJSON(_ members: [HeldSampleRef]) -> String {
        let rows = members.map { $0.payload }
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    func heldGroupSampleKey(_ ref: HeldSampleRef) -> String { heldSampleKey(ref.sessionId, chunkIndex: ref.chunkIndex) }

    /// Play one sample of a group (or a loose one) through the shared player.
    func playHeldGroupSample(_ ref: HeldSampleRef, voice: String) {
        play(key: heldGroupSampleKey(ref), voice: voice,
             args: ["review-audio", "--session", ref.sessionId, "--ext-chunk", String(ref.chunkIndex)],
             missing: "That sample is no longer held.")
    }

    /// Name one held session, creating a NEW voice profile from its audio.
    ///
    /// Scoped to a single session, always. The unscoped server form assumes one
    /// speaker across every held session and deletes them all, which the server
    /// itself calls a profile-poisoning default; the helper does not offer it.
    ///
    /// Even scoped, one session can hold more than one unknown speaker — the
    /// view says so before the user commits, because the audio is CONSUMED on
    /// success and there is no undo.
    func loadArchiveDays() async {
        archiveLoading = true
        defer { archiveLoading = false }
        do {
            let response = try await helper.run(["archive-dates"])
            archiveRouteAbsent = response.details["state"]?.string == "route_absent"
            archiveDays = (response.details["days"]?.array ?? []).compactMap(ArchiveDay.init)
            archiveNotice = archiveRouteAbsent ? response.message : nil
        } catch {
            archiveDays = []
            archiveNotice = error.localizedDescription
        }
    }

    /// Literal search across archived days. Deliberately NOT fired per keystroke:
    /// a wide window is a real multi-second scan on the server, so this runs on
    /// submit only.
    func runArchiveSearch() async {
        let q = archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else {
            archiveNotice = "Type at least two characters to search."
            archiveHits = []
            archiveHitsQuery = ""
            return
        }
        archiveSearching = true
        defer { archiveSearching = false }
        archiveNotice = nil
        do {
            let response = try await helper.run(["archive-search", "--q", q])
            archiveRouteAbsent = response.details["state"]?.string == "route_absent"
            if archiveRouteAbsent {
                archiveHits = []
                archiveHitsQuery = ""
                archiveNotice = response.message
                archiveSearchMeta = nil
                return
            }
            archiveHits = (response.details["hits"]?.array ?? []).compactMap(ArchiveHit.init)
            archiveHitsQuery = q
            let scanned = response.details["scannedDays"]?.int ?? 0
            let ms = response.details["elapsedMs"]?.int ?? 0
            let truncated = response.details["truncated"]?.bool ?? false
            archiveSearchMeta = archiveHits.isEmpty
                ? "No matches in \(scanned) day(s)."
                : "\(archiveHits.count) day(s)\(truncated ? "+" : "") · scanned \(scanned) · \(ms) ms"
        } catch {
            archiveHits = []
            archiveHitsQuery = ""
            archiveNotice = error.localizedDescription
            archiveSearchMeta = nil
        }
    }

    func clearArchiveSearch() {
        archiveQuery = ""
        archiveHits = []
        archiveHitsQuery = ""
        archiveSemanticHits = []
        archiveSemanticNotice = nil
        archiveSearchMeta = nil
        archiveNotice = nil
    }

    /// The query the loaded chats were scanned with, and how many matched. Kept
    /// separate from archiveQuery so editing the box does not silently relabel
    /// chats that were scanned for something else.
    @Published var archiveChatsQuery = ""
    @Published var archiveMatchingChats = 0
    @Published var archiveOnlyMatches = false
    /// Search by meaning: OFF until the user turns it on, because it is the
    /// only thing in Control that spends model tokens.
    @Published var semanticSearchEnabled =
        UserDefaults.standard.bool(forKey: ControllerModel.semanticSearchKey)
    @Published var archiveSemanticHits: [ArchiveSemanticHit] = []
    @Published var archiveSemanticRunning = false
    @Published var archiveSemanticNotice: String?
    /// The keyword answer was thin enough to be worth offering meaning for:
    /// nothing, or a single day out of a long window.
    var archiveResultIsThin: Bool {
        let q = archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return !q.isEmpty
            && !archiveSearching
            && archiveHitsQuery == q
            && archiveHits.count <= 1
    }

    func setSemanticSearchEnabled(_ enabled: Bool) {
        guard enabled != semanticSearchEnabled else { return }
        semanticSearchEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.semanticSearchKey)
    }

    /// Never automatic. The OFFER appears on its own; the call happens only
    /// when the user asks for it.
    func runArchiveSemantic() async {
        let q = archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2, semanticSearchEnabled else { return }
        archiveSemanticRunning = true
        archiveSemanticNotice = nil
        defer { archiveSemanticRunning = false }
        do {
            let response = try await helper.run(
                ["archive-semantic", "--q", q, "--enabled"], timeout: 180
            )
            archiveSemanticHits = (response.details["hits"]?.array ?? [])
                .compactMap(ArchiveSemanticHit.init)
            let state = response.details["state"]?.string ?? "ready"
            archiveSemanticNotice = state == "ready"
                ? (archiveSemanticHits.isEmpty ? "No day related to that." : nil)
                : response.message
        } catch {
            archiveSemanticHits = []
            archiveSemanticNotice = error.localizedDescription
        }
    }

    /// Open one archived DAY: load the chats it holds.
    ///
    /// State is cleared before the await, not after: the previous day's chats
    /// would otherwise stay on screen under the new day's title for the length of
    /// the request, which reads as the wrong day having loaded.
    func loadArchiveChats(date: String) async {
        archiveChats = []
        archiveChatsNotice = nil
        archiveChatsLoading = true
        archiveDayRouteActive = false
        // The search that found the day carries INTO the day. Finding the right
        // date and then losing the term is the dead end Miles hit: the day list
        // said which day, and the day said nothing about which chat.
        let query = archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        archiveChatsQuery = query
        archiveMatchingChats = 0
        defer { archiveChatsLoading = false }
        do {
            var args = ["archive-day", "--date", date]
            if query.count >= 2 { args += ["--q", query] }
            let response = try await helper.run(args)
            archiveChats = (response.details["chats"]?.array ?? []).compactMap(ArchiveChat.init)
            archiveMatchingChats = response.details["matchingChats"]?.int ?? 0
            // If you searched, you came for the matches. Showing all eleven
            // chats and making you flip a switch buries what you asked for
            // (Miles, 2026-08-31). No matches means no filter, so the day is
            // never mysteriously empty.
            archiveOnlyMatches = !query.isEmpty && archiveMatchingChats > 0
            // "absent" is the server saying the day file is gone, which is a real
            // answer and not a failure. An empty ready list is also a real answer.
            if response.details["state"]?.string == "absent" {
                archiveChatsNotice = response.message
            }
            archiveDayRouteActive = true
        } catch {
            archiveChats = []
            archiveChatsNotice = error.localizedDescription
            archiveDayRouteActive = true
        }
    }

    /// Open one archived CHAT: load its paired Q&A.
    func loadArchiveMessages(date: String, index: Int) async {
        archiveMessages = []
        archiveMessagesNotice = nil
        archiveMessagesLoading = true
        archiveChatRouteActive = false
        defer { archiveMessagesLoading = false }
        do {
            let response = try await helper.run(["archive-chat", "--date", date, "--index", String(index)])
            archiveMessages = (response.details["messages"]?.array ?? [])
                .enumerated()
                .compactMap { ArchiveMessage($0.element, ordinal: $0.offset) }
            if response.details["state"]?.string == "absent" {
                archiveMessagesNotice = response.message
            }
            archiveChatRouteActive = true
        } catch {
            archiveMessages = []
            archiveMessagesNotice = error.localizedDescription
            archiveChatRouteActive = true
        }
    }

    func closeArchiveDay() {
        archiveChats = []
        archiveChatsNotice = nil
        archiveDayRouteActive = false
    }

    func closeArchiveChat() {
        archiveMessages = []
        archiveMessagesNotice = nil
        archiveChatRouteActive = false
    }

    /// Copy one archived turn. Mirrors `copyTurn` for live messages, format and
    /// confirmation included, so the archive is not a read-only dead end beside a
    /// section that can hand its text onward.
    func copyArchiveMessage(_ message: ArchiveMessage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.clipboardText, forType: .string)
        notice = "Copied"
    }

    func addVoice(named name: String, from sessionId: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            addVoiceResult = "A name needs at least two characters."
            return
        }
        guard !addVoiceBusy else { return }
        addVoiceBusy = true
        addVoiceResult = nil
        defer { addVoiceBusy = false }
        do {
            let response = try await helper.run([
                "voice-enroll-ext", "--name", trimmed, "--session", sessionId,
            ])
            addVoiceResult = response.message
            addingVoiceSession = nil
            // The audio is gone on success and the directory has a new member,
            // so neither list is trustworthy any more. Reload both.
            await loadExtAudio()
            await loadVoiceDirectory(refresh: true)
        } catch {
            addVoiceResult = error.localizedDescription
        }
    }

    func loadVoiceDirectory(refresh: Bool = false) async {
        guard !voiceDirectoryLoading else {
            if refresh { voiceDirectoryRefreshQueued = true }
            return
        }
        voiceDirectoryLoading = true
        voiceDirectoryError = nil
        voiceDirectoryLoadFailed = false
        do {
            var args = ["voice-directory"]
            if refresh { args.append("--refresh") }
            let response = try await helper.run(args)
            let state = response.details["state"]?.string ?? "ready"
            let people = (response.details["profiles"]?.array ?? []).compactMap(VoiceDirectoryPerson.init)
            voiceDirectory = people
            voiceDirectoryRouteAvailable = state != "route_absent"
            voiceDirectoryGeneratedAt = response.details["generatedAt"]?.string
            voiceDirectoryMeetingsScanned = response.details["meetingsScanned"]?.int ?? 0
            voiceDirectoryUnresolvedMeetings = response.details["unresolvedMeetings"]?.int ?? 0
            voiceDirectoryUnresolvedSegments = response.details["unresolvedSegments"]?.int ?? 0
            voiceDirectoryTruncated = response.details["truncated"]?.bool ?? false
            if state == "route_absent" {
                voiceDirectoryError = "Update the COS server to add cross-meeting voice history. Training sample counts are still available."
            } else if people.isEmpty {
                // Name the action. The old text was accurate and unactionable:
                // Control's Speakers pane is view-only, so a user who reads it has
                // nowhere to click. Enrollment IS built and wired -- a guided
                // 30-second flow on the glasses (cos-glasses-app Main.ts
                // startVoiceEnrollment) reachable by the voice command below. It
                // was simply undiscoverable.
                voiceDirectoryError = "No voice profiles are enrolled yet. Name a held voice under Samples to review, or say \"enroll my voice\" on the glasses to record a 30-second sample. Until then every speaker is labelled Ext."
            }
        } catch {
            // Preserve last-good rows. Empty plus an error means unavailable;
            // non-empty plus an error means stale-but-readable.
            voiceDirectoryError = error.localizedDescription
            voiceDirectoryLoadFailed = true
        }
        voiceDirectoryLoading = false
        if voiceDirectoryRefreshQueued {
            voiceDirectoryRefreshQueued = false
            await loadVoiceDirectory(refresh: true)
        }
    }

    /// Ask the server what a correction WOULD do. Never applies it — the returned
    /// preview is what the confirmation is shown against, so the number the user
    /// agrees to is the number the server acted on.
    ///
    /// `scope` decides which endpoint answers. Until 0.5.0 only the global merge
    /// existed, so every rename rewrote every meeting; per-meeting is now the
    /// default and the global fold is an explicit opt-in.
    /// `isNameAssignment` marks the case where the row was never attributed to
    /// anyone. It changes no behaviour — only what the confirm card is allowed
    /// to say, so a click that labels an unverified cluster says so first.
    /// A derived call view cannot use the whole-label/profile correction route.
    /// Keep the exact server-issued membership and revision through both clicks.
    func previewSpeakerGroupName(_ scope: SpeakerGroupScope, rawChunkIndices: [Int], to: String) {
        let name = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mergeInFlight, let review = openReview, review.isMacRecording,
              review.groupScopes.contains(scope), let revision = review.sourceRevision,
              let args = scope.arguments(sessionId: review.sessionId, recordId: review.recordId, revision: revision,
                                         rawChunkIndices: rawChunkIndices, to: name, confirm: false) else {
            reviewError = "This voice group changed. Reopen the meeting before naming it."; return
        }
        let generation = reviewSelectionGeneration
        mergeInFlight = true; pendingSpeakerGroupName = nil; pendingCorrection = nil
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            do {
                let response = try await helper.run(args)
                guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId,
                      openReview?.sourceRevision == revision, openReview?.groupScopes.contains(scope) == true else { return }
                guard let preview = PendingSpeakerGroupName(scope: scope, review: review, rawChunkIndices: rawChunkIndices,
                                                            to: name, response: response) else {
                    reviewError = SpeakerRefusal.text(response.details["result"]?.object)
                        ?? "The server could not verify that exact group. Refresh the meeting and try again."; return
                }
                pendingSpeakerGroupName = preview; namingVoice = nil; reviewError = nil
            } catch {
                guard reviewSelectionGeneration == generation else { return }
                reviewError = "Could not check this group: \(error.localizedDescription)"
            }
        }
    }

    func confirmSpeakerGroupName(_ preview: PendingSpeakerGroupName) {
        guard !mergeInFlight, let review = openReview, review.sessionId == preview.sessionId,
              review.recordId == preview.recordId, review.sourceRevision == preview.revision,
              review.groupScopes.contains(preview.scope),
              pendingSpeakerGroupName?.scope == preview.scope, pendingSpeakerGroupName?.to == preview.to,
              pendingSpeakerGroupName?.rawChunkIndices == preview.rawChunkIndices,
              let args = preview.scope.arguments(sessionId: preview.sessionId, recordId: preview.recordId,
                  revision: preview.revision, rawChunkIndices: preview.rawChunkIndices, to: preview.to, confirm: true) else {
            pendingSpeakerGroupName = nil; reviewError = "This group changed. Reopen it before saving a name."; return
        }
        let generation = reviewSelectionGeneration
        mergeInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            do {
                let response = try await helper.run(args)
                guard reviewSelectionGeneration == generation, lastReviewSession == preview.sessionId else { return }
                let result = response.details["result"]?.object
                guard response.details["state"]?.string == "applied", result?["confirmed"]?.bool == true,
                      result?["enrollmentAllowed"]?.bool == false else {
                    pendingSpeakerGroupName = nil
                    reviewError = SpeakerRefusal.text(result)
                        ?? "The name was not saved. Refresh this meeting before trying again."; return
                }
                pendingSpeakerGroupName = nil
                notice = "Saved \(preview.to) for \(preview.rawChunkIndices.count) reviewed segments"
                await fetchReview(sessionId: preview.sessionId)
                await loadVoiceDirectory(refresh: true)
            } catch {
                guard reviewSelectionGeneration == generation else { return }
                // A lost reply might follow a successful write. Require a fresh
                // read rather than offering to repeat a potentially applied edit.
                pendingSpeakerGroupName = nil
                reviewError = "Check this meeting before retrying: \(error.localizedDescription)"
            }
        }
    }

    func previewIntervalWordName(_ scope: IntervalWordGroupScope, memberIds: [String], to: String) {
        let name = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mergeInFlight, let review = openReview, review.intervalGroupScopes.contains(scope),
              scope.kind != .human || review.intervalHumanAnnotation?.activeActions.contains(where: { review.humanScope(for: $0) == scope }) == true,
              let revision = review.sourceRevision,
              let data = scope.request(sessionId: review.sessionId, recordId: review.recordId, revision: revision,
                                       memberIds: memberIds, to: name, confirm: false) else {
            reviewError = "Select up to 20,000 current words and enter a name. Refresh if this group changed."; return
        }
        let generation = reviewSelectionGeneration
        mergeInFlight = true; pendingIntervalWordName = nil; pendingCorrection = nil; pendingSpeakerGroupName = nil
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            do {
                let response = try await helper.run(["meeting-interval-group-preview"], stdinData: data)
                guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId,
                      openReview?.recordId == review.recordId else { return }
                guard openReview?.sourceRevision == revision, openReview?.intervalGroupScopes.contains(scope) == true else {
                    await fetchReview(sessionId: review.sessionId)
                    guard reviewSelectionGeneration == generation else { return }
                    reviewError = "These words changed. Review the refreshed meeting and preview again."; return
                }
                guard let preview = PendingIntervalWordName(scope: scope, review: review, memberIds: memberIds, to: name, response: response) else {
                    let reason = SpeakerRefusal.text(response.details["result"]?.object) ?? "The exact words changed. Review the refreshed meeting before trying again."
                    await fetchReview(sessionId: review.sessionId)
                    guard reviewSelectionGeneration == generation else { return }
                    reviewError = reason; return
                }
                pendingIntervalWordName = preview; namingVoice = nil; reviewError = nil
            } catch {
                guard reviewSelectionGeneration == generation else { return }
                reviewError = "Could not check these words: \(error.localizedDescription)"
            }
        }
    }

    func confirmIntervalWordName(_ preview: PendingIntervalWordName) {
        guard !mergeInFlight, let review = openReview, review.sessionId == preview.sessionId,
              review.recordId == preview.recordId, review.sourceRevision == preview.revision,
              review.intervalGroupScopes.contains(preview.scope), pendingIntervalWordName?.scope == preview.scope,
              preview.scope.kind != .human || review.intervalHumanAnnotation?.activeActions.contains(where: { review.humanScope(for: $0) == preview.scope }) == true,
              pendingIntervalWordName?.memberIds == preview.memberIds, pendingIntervalWordName?.to == preview.to,
              let data = preview.scope.request(sessionId: preview.sessionId, recordId: preview.recordId,
                  revision: preview.revision, memberIds: preview.memberIds, to: preview.to, confirm: true) else {
            pendingIntervalWordName = nil; reviewError = "These words changed. Refresh and preview the selection again."; return
        }
        let generation = reviewSelectionGeneration
        mergeInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            var message: String?
            do {
                let response = try await helper.run(["meeting-interval-group-relabel"], stdinData: data)
                guard reviewSelectionGeneration == generation, lastReviewSession == preview.sessionId else { return }
                let result = response.details["result"]?.object
                if response.details["state"]?.string == "applied", result?["ok"]?.bool == true,
                   result?["confirmed"]?.bool == true, result?["enrollmentAllowed"]?.bool == false,
                   result?["sourceRevision"]?.string.map(SpeakerGroupScope.validHash) == true,
                   let correction = result?["correction"]?.object,
                   correction["correctionId"]?.string.map(IntervalWordGroupScope.validID) == true,
                   SpeakerGroupScope.exactInt(correction["revision"]).map({ (1...9_007_199_254_740_991).contains($0) }) == true,
                   SpeakerGroupScope.exactInt(correction["members"]) == preview.memberIds.count,
                   SpeakerGroupScope.exactInt(correction["fields"]) == preview.fields {
                    notice = "Saved \(preview.to) for \(preview.memberIds.count) reviewed words"
                } else { message = SpeakerRefusal.text(result) ?? "The name was not confirmed. Review the refreshed meeting before trying again." }
            } catch { message = "Check the refreshed meeting before retrying: \(error.localizedDescription)" }
            guard reviewSelectionGeneration == generation, lastReviewSession == preview.sessionId else { return }
            pendingIntervalWordName = nil
            await fetchReview(sessionId: preview.sessionId)
            guard reviewSelectionGeneration == generation else { return }
            if let message { reviewError = message }
        }
    }

    /// The explicit Undo button passes the action displayed on its own row and the current annotation guards.
    func undoIntervalWordName(_ action: IntervalHumanAnnotation.Action) {
        guard !mergeInFlight, let review = openReview, let annotation = review.intervalHumanAnnotation,
              let data = annotation.undoRequest(action: action, review: review) else {
            reviewError = "This naming action changed. Refresh before undoing it."; return
        }
        let generation = reviewSelectionGeneration
        mergeInFlight = true; pendingIntervalWordName = nil
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            var message: String?
            do {
                let response = try await helper.run(["meeting-interval-group-undo"], stdinData: data)
                guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId else { return }
                let result = response.details["result"]?.object
                if response.details["state"]?.string == "applied", result?["ok"]?.bool == true,
                   result?["confirmed"]?.bool == true, result?["enrollmentAllowed"]?.bool == false,
                   result?["sourceRevision"]?.string.map(SpeakerGroupScope.validHash) == true,
                   let correction = result?["correction"]?.object,
                   correction["correctionId"]?.string == action.actionId,
                   SpeakerGroupScope.exactInt(correction["revision"]).map({ $0 >= annotation.revision }) == true,
                   correction["undone"]?.bool != nil {
                    notice = correction["undone"]?.bool == true
                        ? "Undid naming for \(action.memberIds.count) reviewed words"
                        : "This word naming was already undone"
                } else { message = SpeakerRefusal.text(result) ?? "Undo was not confirmed. Review the refreshed meeting." }
            } catch { message = "Check the refreshed meeting before retrying Undo: \(error.localizedDescription)" }
            guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId else { return }
            await fetchReview(sessionId: review.sessionId)
            guard reviewSelectionGeneration == generation else { return }
            if let message { reviewError = message }
        }
    }

    /// Recovery finishes only the journal the server verified; it never repeats a name selection.
    func recoverIntervalWordNaming() {
        guard !mergeInFlight, intervalWordRecoveryArmed, let review = openReview,
              review.intervalHumanRecoveryRequired, review.sessionId.hasPrefix("mac_"), !review.recordId.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: ["sessionId": review.sessionId,
                  "recordId": review.recordId, "confirm": true]) else {
            reviewError = "Refresh and confirm the interrupted word naming before finishing it."; return
        }
        let generation = reviewSelectionGeneration
        mergeInFlight = true; pendingIntervalWordName = nil; intervalWordRecoveryArmed = false
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            var message: String?
            do {
                let response = try await helper.run(["meeting-interval-group-recover"], stdinData: data)
                guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId else { return }
                let result = response.details["result"]?.object
                if response.details["state"]?.string == "applied", result?["ok"]?.bool == true,
                   result?["confirmed"]?.bool == true, result?["enrollmentAllowed"]?.bool == false,
                   result?["sourceRevision"]?.string.map(SpeakerGroupScope.validHash) == true {
                    notice = "Finished interrupted word naming"
                } else { message = SpeakerRefusal.text(result) ?? "The interrupted naming could not be confirmed. Review the refreshed meeting." }
            } catch { message = "Check the refreshed meeting before trying recovery again: \(error.localizedDescription)" }
            guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId else { return }
            await fetchReview(sessionId: review.sessionId)
            guard reviewSelectionGeneration == generation else { return }
            if let message { reviewError = message }
        }
    }

    /// Return one recording to its original view only after the separate explicit confirmation.
    func useOriginalRecordingView() {
        guard !mergeInFlight, intervalOriginalViewArmed, let review = openReview,
              review.intervalOriginalViewAvailable, !review.intervalHumanRecoveryRequired,
              review.intervalHumanAnnotation?.activeActions.isEmpty != false,
              let revision = review.sourceRevision, SpeakerGroupScope.validHash(revision),
              let data = try? JSONSerialization.data(withJSONObject: ["sessionId": review.sessionId,
                  "recordId": review.recordId, "expectedRevision": revision, "confirm": true]) else {
            intervalOriginalViewArmed = false
            reviewError = "Undo reviewed word names and refresh before using the original recording view."; return
        }
        let generation = reviewSelectionGeneration
        mergeInFlight = true; pendingIntervalWordName = nil; intervalOriginalViewArmed = false
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            var message: String?
            do {
                let response = try await helper.run(["meeting-interval-group-original"], stdinData: data)
                guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId else { return }
                let result = response.details["result"]?.object
                if response.details["state"]?.string == "applied", result?["ok"]?.bool == true,
                   result?["confirmed"]?.bool == true, result?["enrollmentAllowed"]?.bool == false,
                   result?["sourceRevision"]?.string.map(SpeakerGroupScope.validHash) == true {
                    notice = "Using original recording view"
                } else { message = SpeakerRefusal.text(result) ?? "The original view was not confirmed. Review the refreshed meeting." }
            } catch { message = "Check the refreshed meeting before trying the original view again: \(error.localizedDescription)" }
            guard reviewSelectionGeneration == generation, lastReviewSession == review.sessionId else { return }
            await fetchReview(sessionId: review.sessionId)
            guard reviewSelectionGeneration == generation else { return }
            if let message { reviewError = message }
        }
    }

    private func reviewRevisionArgs(_ review: SpeakerReview) -> [String] {
        review.sourceRevision.map { ["--expected-revision", $0] } ?? []
    }

    /// `assignVoiceProfile` (0.5.351, server 6.93.0) is honored for a Mac recording only: `to` is then an enrolled person, and the
    /// preview reports the voice samples that would go to that profile. A typed new name never sets it.
    func previewRename(from: String, to: String, scope: CorrectionScope, isNameAssignment: Bool = false, assignVoiceProfile: Bool = false) {
        guard from != to else { return }
        guard let review = openReview, review.mutable, selectedReviewRecordID == nil || (review.identityVersion == 1 && review.sourceRevision?.count == 64) else {
            reviewError = "This review is read-only or needs a newer server to verify the selected meeting. Reopen it after updating."
            return
        }
        guard !PhoneMeetingCapture.protected(review.sessionId) else {
            reviewError = PhoneMeetingCapture.anonymousNote
            return
        }
        let session = review.sessionId
        let generation = reviewSelectionGeneration
        // 0.5.340: a Mac recording renames in this meeting only. The global fold is a profile merge, and a Mac voice
        // is never a profile.
        let scope: CorrectionScope = review.isMacRecording ? .thisMeeting : scope
        // 0.5.340: a Mac recording never makes a profile, so the card must never say it will.
        let createsProfile = !review.isMacRecording && !voiceProfiles.contains { $0.name.caseInsensitiveCompare(to) == .orderedSame }
        // 0.5.351: only an existing enrolled person can receive a Mac voice's samples; the exact stored name is what the server matches.
        let assigned = assignVoiceProfile && review.isMacRecording && MacVoiceLabel.isVoice(from) ? voiceProfiles.first { $0.name == to && !$0.isOwner }?.name : nil
        forceAssignArmed = false
        pendingVoiceGroupName = nil
        mergeInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            do {
                let args: [String] = scope == .thisMeeting
                    ? ["meeting-relabel", "--session", session, "--record-id", review.recordId, "--from", from, "--to", to] + reviewRevisionArgs(review) + (assigned != nil ? ["--assign-voice-profile"] : [])
                    : ["voice-merge", "--into", to, "--from", from]
                let response = try await helper.run(args)
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                pendingCorrection = Self.correction(
                    from: from, to: to, scope: scope, response: response, finalizingWords: status.meetingFinalizingWords(session: session),
                    isNameAssignment: isNameAssignment, createsProfile: createsProfile,
                    assignRequested: assigned != nil
                )
                namingVoice = nil
                reviewError = nil
            } catch {
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                // Never fail silently: a click that does nothing is worse than an
                // error, because the user cannot tell it was received.
                reviewError = "Could not check that name: \(error.localizedDescription)"
                pendingCorrection = nil
            }
        }
    }

    /// Vouch for a label the display floor demoted.
    ///
    /// No preview step, unlike rename and de-attribution. Those rewrite files;
    /// this rewrites nothing — the sidecar already carries the label, and the
    /// confirmation only records that a human stands behind it. A confirm
    /// dialog for a no-op edit trains people to click through the ones that
    /// matter.
    func confirmVoice(_ label: String) {
        guard let review = openReview, review.mutable, selectedReviewRecordID == nil || (review.identityVersion == 1 && review.sourceRevision?.count == 64) else {
            reviewError = "This review is read-only or needs a newer server to verify the selected meeting. Reopen it after updating."
            return
        }
        let session = review.sessionId
        let generation = reviewSelectionGeneration
        mergeInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            do {
                _ = try await helper.run(["meeting-confirm", "--session", session, "--record-id", review.recordId, "--label", label] + reviewRevisionArgs(review))
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                reviewError = nil
                // Re-fetch so the row re-renders as asserted from the SERVER's
                // view rather than a local guess about what the confirmation did.
                await fetchReview(sessionId: session)
                await loadVoiceDirectory(refresh: true)
            } catch {
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                reviewError = "Could not confirm that name: \(error.localizedDescription)"
            }
        }
    }

    /// Ask what removing a false attribution would do.
    ///
    /// Always per-meeting: "this person was not in THIS room" says nothing about
    /// any other meeting, so there is deliberately no global variant.
    func previewDeattribution(from: String) {
        guard let review = openReview, review.mutable, selectedReviewRecordID == nil || (review.identityVersion == 1 && review.sourceRevision?.count == 64) else {
            reviewError = "This review is read-only or needs a newer server to verify the selected meeting. Reopen it after updating."
            return
        }
        let session = review.sessionId
        let generation = reviewSelectionGeneration
        mergeInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            do {
                let response = try await helper.run([
                    "meeting-deattribute", "--session", session, "--record-id", review.recordId, "--from", from,
                ] + reviewRevisionArgs(review))
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                pendingCorrection = Self.correction(
                    from: from, to: nil, scope: .thisMeeting, response: response, finalizingWords: status.meetingFinalizingWords(session: session)
                )
                namingVoice = nil
                reviewError = nil
            } catch {
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                reviewError = "Could not check that: \(error.localizedDescription)"
                pendingCorrection = nil
            }
        }
    }

    /// Build the preview from whichever endpoint answered.
    ///
    /// The two shapes differ — the per-meeting routes return surfaces/training
    /// counts, the global merge returns a similarity report — so this is where
    /// they are reconciled into one thing the view can render.
    private static func correction(
        from: String,
        to: String?,
        scope: CorrectionScope,
        response: HelperResponse,
        finalizingWords: String,
        isNameAssignment: Bool = false,
        createsProfile: Bool = false,
        assignRequested: Bool = false
    ) -> PendingCorrection {
        let state = response.details["state"]?.string ?? ""
        let result = response.details["result"]?.object
        let refused = ["refused", "declined", "meeting_finalizing", "record_source_mismatch", "direct_library_read_only"].contains(state)
        let pendingEarlier = state == "pending_correction"
        let training = result?["training"]?.object

        // 0.5.351 polish: a server sentence that tells the caller to pass `{ force: true }` is API wording, and this card has no such
        // control. It is dropped here, so the branches below fall back to Control's own line.
        let serverMessage = MacVoiceCopy.withoutForceJargon(
            result?["message"]?.string
                ?? result?["error"]?.string
                ?? response.details["message"]?.string
                ?? "",
            fallback: "")
        let message: String
        if state == "meeting_finalizing" {
            message = finalizingWords
        } else if state == "record_source_mismatch" {
            message = "This meeting changed since you opened it. Reopen it, then try again."
        } else if state == "direct_library_read_only" {
            message = "This meeting comes from a read-only library, so its speakers cannot be corrected here."
        } else if pendingEarlier {
            message = MacVoiceCopy.earlierCorrectionNote
        } else if refused {
            message = serverMessage.isEmpty
                ? "The server declined this, so nothing was applied."
                : serverMessage
        } else if !serverMessage.isEmpty {
            message = serverMessage
        } else if to == nil {
            message = "Removes \(from) from this meeting."
        } else {
            message = scope == .thisMeeting
                ? "Renames \(from) to \(to ?? "") in this meeting only."
                : "Folds \(from) into \(to ?? "") across every meeting. This cannot be undone here."
        }

        return PendingCorrection(
            from: from,
            to: to,
            scope: scope,
            message: message,
            surfaces: CorrectionSurfaces(response.details["result"]?.object?["surfaces"]),
            similarity: result?["similarity"]?.object?[from]?.double,
            refused: refused || pendingEarlier,
            forceable: pendingEarlier,
            proseStale: result?["proseStale"]?.bool ?? false,
            isNameAssignment: isNameAssignment,
            createsProfile: createsProfile,
            wouldRetract: training?["wouldRetract"]?.int ?? 0,
            untraceable: training?["untraceable"]?.int ?? 0,
            macAssignment: assignRequested && !(refused || pendingEarlier) ? MacVoiceAssignment(result?["enrolment"]) : nil,
            macAssignUnsupported: assignRequested && !(refused || pendingEarlier) && MacVoiceAssignment(result?["enrolment"]) == nil
        )
    }

    /// Retry a correction the server refused because an EARLIER one never
    /// finished, passing --force.
    ///
    /// Without this the 409 was a permanent dead end: nothing in the panel ever
    /// passed --force, no route closes a stalled intent, and the message told the
    /// user to "re-open the meeting", which touches no server state. The only
    /// exit was a terminal.
    func forceCorrection(_ correction: PendingCorrection) {
        confirmCorrection(correction, force: true)
    }

    /// "Add anyway" is two steps on purpose: this arms it, and only a confirm after that sends the forced assignment.
    func armAddAnyway() {
        guard pendingCorrection?.needsForceToAddSamples == true else { return }
        forceAssignArmed = true
    }

    /// `renameOnly` (0.5.351 QA): rename in this meeting as text and add no voice sample, even when the server would have added some.
    /// `addAnyway`: send a flagged assignment with `--force`, only after `armAddAnyway()`.
    func confirmCorrection(_ correction: PendingCorrection, force: Bool = false, renameOnly: Bool = false, addAnyway: Bool = false) {
        // A refusal that is only a stalled predecessor CAN be forced; a genuine
        // decline cannot.
        guard !correction.refused || force else { pendingCorrection = nil; return }
        // A flagged Mac assignment is never sent by a plain Save.
        guard let assignFlags = MacAssignRequest.flags(for: correction, renameOnly: renameOnly, addAnyway: addAnyway, armed: forceAssignArmed) else { return }
        guard let review = openReview, review.mutable, selectedReviewRecordID == nil || (review.identityVersion == 1 && review.sourceRevision?.count == 64) else {
            reviewError = "This review is read-only or needs a newer server to verify the selected meeting. Reopen it after updating."
            return
        }
        guard !PhoneMeetingCapture.protected(review.sessionId) else { reviewError = PhoneMeetingCapture.anonymousNote; pendingCorrection = nil; return }
        let session = review.sessionId
        let generation = reviewSelectionGeneration
        mergeInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            do {
                var args: [String]
                if correction.isDeattribution {
                    args = ["meeting-deattribute", "--session", session, "--record-id", review.recordId, "--from", correction.from, "--confirm"]
                } else if correction.scope == .thisMeeting {
                    args = ["meeting-relabel", "--session", session, "--record-id", review.recordId,
                            "--from", correction.from, "--to", correction.to ?? "", "--confirm"]
                    // 0.5.351: the samples go to the profile only when the preview said some would be added, and a flagged plan only as a confirmed
                    // "Add anyway". Rename only, or a plan that adds nothing, is the text rename it was.
                    args += assignFlags
                } else {
                    args = ["voice-merge", "--into", correction.to ?? "", "--from", correction.from, "--confirm"]
                }
                if correction.scope == .thisMeeting { args += reviewRevisionArgs(review) }
                if force { args.append("--force") }
                let response = try await helper.run(args)
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                // READ the outcome. The helper deliberately does not throw on
                // 400/409/422 — it reports them as a state — so discarding the
                // response reported "Removed X from this meeting" for a server
                // that refused and changed nothing. Same defect 0.4.2 fixed one
                // layer down, reintroduced here.
                let state = response.details["state"]?.string ?? ""
                guard state == "applied" else {
                // 0.5.351 polish: the server's sentence for a stalled earlier correction says to pass `{ force: true }`, and the
                // assignment variant says to do a text-only rename with it first. Control offers neither, so that text never reaches
                // the person; see MacVoiceCopy.withoutForceJargon.
                let rawDetail = response.details["result"]?.object?["message"]?.string
                        ?? response.details["result"]?.object?["error"]?.string
                        ?? response.details["message"]?.string
                let detailText = MacVoiceCopy.withoutForceJargon(rawDetail, fallback: "")
                let detail: String? = detailText.isEmpty ? nil : detailText
                    // 0.5.351 QA: the server flagged the voice at confirm (the profile or the audio moved since the preview). Show the
                    // numbers it measured now, with Rename only as the default and "Add anyway" as the separate choice.
                    if let gate = response.details["reason"]?.string, MacAssignRequest.gateReasons.contains(gate),
                       let fresh = MacVoiceAssignment(response.details["result"]?.object?["enrolment"]) {
                        pendingCorrection = correction.replacingAssignment(fresh)
                        forceAssignArmed = false
                        reviewError = detail
                        return
                    }
                    switch state {
                    case "route_missing":
                        reviewError = "This needs COS server 6.21.18 or newer. Use Update Server."
                    case "pending_correction":
                        reviewError = MacVoiceCopy.earlierCorrectionNote
                    case "meeting_finalizing":
                        reviewError = status.meetingFinalizingWords(session: session)
                    default:
                        reviewError = detail ?? "The server did not apply that (\(state))."
                    }
                    // The card STAYS so the user can retry or cancel deliberately.
                    return
                }
                let enrolment = response.details["result"]?.object?["enrolment"]?.object
                let created = enrolment?["created"]?.bool ?? false
                let enrolled = enrolment?["enrolled"]?.int ?? 0
                let skipped = enrolment?["skipped"]?.string
                if created, let to = correction.to, !to.isEmpty {
                    notice = "\(to) added to voice profiles (\(enrolled) sample\(enrolled == 1 ? "" : "s"))"
                } else if enrolled > 0, let to = correction.to {
                    notice = "\(correction.from) is now \(to) in this meeting · \(enrolled) samples added"
                } else if correction.isDeattribution {
                    notice = "Removed \(correction.from) from this meeting"
                } else if correction.scope == .thisMeeting {
                    let reason = MacVoiceCopy.appliedNoteForSkip(skipped)
                    notice = "\(correction.from) is now \(correction.to ?? "") in this meeting\(reason)"
                } else {
                    notice = "Saved — \(correction.from) is now \(correction.to ?? "") everywhere"
                }
                for key in [review.recordId, review.blendedRecordId ?? ""].filter({ !$0.isEmpty }) {
                    workMeetingPeople.removeValue(forKey: key)
                    workMeetingPeopleFailed.remove(key)
                    workMeetingPeopleGeneration[key] = UUID()
                    workMeetingPeopleLoading.remove(key)
                }
                pendingCorrection = nil
                correctionScope = .thisMeeting
                await loadVoiceProfiles()
                if created, let to = correction.to,
                   !voiceProfiles.contains(where: { $0.name.caseInsensitiveCompare(to) == .orderedSame }) {
                    voiceProfiles.append(VoiceProfileOption(name: to, embeddings: enrolled))
                }
                // The review is now stale — a label may have changed or gone, so
                // re-read it rather than leave a row describing the old state.
                await fetchReview(sessionId: session)
                await loadVoiceDirectory(refresh: true)
            } catch {
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                reviewError = error.localizedDescription
                pendingCorrection = nil
            }
        }
    }

    /// Which segments of this meeting can actually be played.
    ///
    /// Asked up front so a play button appears only where it will work. Before
    /// this, every row offered playback and 92% of clicks failed — the affordance
    /// was where the data was not.
    private func loadRetainedAudio(sessionId: String) async {
        guard lastReviewSession == sessionId else { return }
        retainedAudioChunks = []
        audioRetentionDays = nil
        do {
            let response = try await helper.run(["review-audio-list", "--session", sessionId])
            guard !Task.isCancelled, lastReviewSession == sessionId else { return }
            let chunks = (response.details["chunks"]?.array ?? []).compactMap { $0.int }
            retainedAudioChunks = Set(chunks)
            audioRetentionDays = response.details["retentionDays"]?.int
        } catch {
            guard !Task.isCancelled, lastReviewSession == sessionId else { return }
            // An older server has no such route. Silence is right here: the
            // buttons simply do not appear, rather than an error for something
            // the user did not ask for.
            retainedAudioChunks = []
        }
    }

    // MARK: - Review playback (0.5.0)

    /// Held so playback is not garbage-collected mid-sound, and so a second click
    /// can stop the first. AVAudioPlayer stops the moment its last reference
    /// drops, which makes a local variable silently play nothing.
    private var audioPlayer: AVAudioPlayer?
    private var playbackTask: Task<Void, Never>?
    private var playbackRequestID: UUID?

    /// Play THIS line's audio, from the meeting under review.
    ///
    /// Miles: "profile playback is for the stored audio for the chunk we're
    /// training on." Hearing the actual segment is what settles an identity
    /// question — a stored profile sample answers a different, weaker question,
    /// and for 71 of 77 profiles no such sample exists, because train-g2 deletes
    /// the audio it enrolls from.
    func playPhrase(_ phrase: SpeakerPhrase, voice: String) {
        guard let session = openReview?.sessionId, let index = phrase.chunkIndex else { return }
        play(key: "\(voice)#\(index)", voice: voice,
             args: ["review-audio", "--session", session, "--chunk", String(index)],
             missing: "That segment's audio is no longer held.")
    }

    /// 0.5.218 — hear one chunk of a HELD, unnamed session from the Add-a-voice
    /// panel. Queen, 2026-09-12: "There is no way to listen to the voices that
    /// are here and add them from the top panel." Naming a session is a guess
    /// until you have heard it; this plays through the same player the meeting
    /// review uses. Needs glasses-server 6.45.3 for `chunkIndices` and `?chunk=`.
    func heldSampleKey(_ sessionId: String, chunkIndex: Int) -> String { "held:\(sessionId)#\(chunkIndex)" }

    func playHeldSample(_ session: ExtAudioSession, chunkIndex: Int) {
        play(key: heldSampleKey(session.sessionId, chunkIndex: chunkIndex), voice: "held:\(session.sessionId)",
             args: ["review-audio", "--session", session.sessionId, "--ext-chunk", String(chunkIndex)],
             missing: "That sample is no longer held.")
    }

    /// Whether this line can be played: the server must still hold its chunk.
    func canPlay(_ phrase: SpeakerPhrase) -> Bool {
        guard let index = phrase.chunkIndex else { return false }
        return retainedAudioChunks.contains(index)
    }

    func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        playbackRequestID = nil
        audioPlayer?.stop()
        audioPlayer = nil
        playingVoice = nil
    }

    private func play(key: String, voice: String, args: [String], missing: String) {
        // A second click on the row that is already playing means stop.
        if playingVoice == key { stopPlayback(); return }
        stopPlayback()
        playbackNote = nil
        playingVoice = key
        let requestID = UUID()
        playbackRequestID = requestID
        playbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let response = try await helper.run(args)
                let state = response.details["state"]?.string ?? ""
                guard !Task.isCancelled,
                      self.playbackRequestID == requestID,
                      self.playingVoice == key else {
                    if state == "ready", let path = response.details["path"]?.string {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                    return
                }
                guard state == "ready", let path = response.details["path"]?.string else {
                    // `expired` is the ordinary outcome once retention has passed;
                    // `route_missing` means the server predates this panel and must
                    // say so rather than claim the audio is gone.
                    let text: String
                    switch state {
                    case "expired": text = missing
                    case "route_missing": text = "This needs COS server 6.21.18 or newer. Use Update Server."
                    default: text = "Audio unavailable (\(state))."
                    }
                    playbackNote = (key: key, voice: voice, text: text)
                    playingVoice = nil
                    playbackTask = nil
                    playbackRequestID = nil
                    return
                }
                let url = URL(fileURLWithPath: path)
                let player = try AVAudioPlayer(contentsOf: url)
                guard !Task.isCancelled,
                      self.playbackRequestID == requestID,
                      self.playingVoice == key else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                audioPlayer = player
                player.play()
                let playbackMode = response.details["playbackMode"]?.string
                let playbackBypass = response.details["playbackBypass"]?.string
                if playbackBypass == "live_recording" {
                    playbackNote = (key: key, voice: voice, text: "Played raw to protect the active meeting.")
                } else if playbackBypass == "cleanup_busy" {
                    playbackNote = (key: key, voice: voice, text: "Played raw because another cleanup was already running.")
                } else if playbackMode == "raw", status.adaptiveAudioCleanupEnabled == true {
                    playbackNote = (key: key, voice: voice, text: "Adaptive cleanup fell back safely to raw audio.")
                }
                // Clear the playing state when the sound ends. Polling the player
                // rather than using its delegate keeps this off the main-actor
                // delegate dance for what is a two-second clip.
                let duration = player.duration
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(0.2, duration) * 1_000_000_000))
                    guard let self,
                          self.playbackRequestID == requestID,
                          self.playingVoice == key else { return }
                    self.playingVoice = nil
                    self.audioPlayer = nil
                    self.playbackRequestID = nil
                }
                // The helper wrote this into its transfer directory; it is ours to
                // remove once loaded into the player.
                try? FileManager.default.removeItem(at: url)
                playbackTask = nil
            } catch {
                guard !Task.isCancelled,
                      self.playbackRequestID == requestID,
                      self.playingVoice == key else { return }
                playbackNote = (key: key, voice: voice, text: "Could not play that: \(error.localizedDescription)")
                playingVoice = nil
                playbackTask = nil
                playbackRequestID = nil
            }
        }
    }

    func cancelCorrection() {
        pendingCorrection = nil
        forceAssignArmed = false
        correctionScope = .thisMeeting
    }

    // MARK: - 0.5.357 Speakers display and Suggest names (server 6.96.3)

    private func resetVoiceDisplayState() {
        pendingVoiceGroupName = nil
        voiceGroupNamingProgress = nil
        voiceGroupNamingOutcome = nil
        voiceDisplayExpandedRows = []
        voiceDisplayShortExpanded = false
        voiceSuggestionTask?.cancel()
        voiceSuggestionTask = nil
        voiceSuggestions = VoiceSuggestionState()
        voiceBatchFollowTask?.cancel()
        voiceBatchFollowTask = nil
        voiceBatch = VoiceBatchState()
    }

    private func revealVoice(_ label: String, in review: SpeakerReview) {
        switch review.voiceDisplayLayout?.collapsedHolder(of: label) {
        case .merged(let id): voiceDisplayExpandedRows.insert(id)
        case .short: voiceDisplayShortExpanded = true
        case nil: break
        }
    }

    /// Preview naming a merged row: the same `meeting-relabel` dry run a single VoiceRow sends, once per member, all at the revision
    /// on screen. Reads only. The first refusal ends it with nothing named.
    func previewVoiceGroupName(_ row: VoiceDisplayLayout.MergedRow, to rawName: String, assignVoiceProfile: Bool) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mergeInFlight, name.count >= 2, let review = openReview, review.canNameTogether(row),
              selectedReviewRecordID == nil || (review.identityVersion == 1 && review.sourceRevision?.count == 64) else {
            reviewError = "This voice group changed. Reopen the meeting before naming it."; return
        }
        guard !PhoneMeetingCapture.protected(review.sessionId) else { reviewError = PhoneMeetingCapture.anonymousNote; return }
        let session = review.sessionId, generation = reviewSelectionGeneration, labels = row.labels
        // Only an existing person other than the wearer can receive samples, exactly as previewRename decides for one voice.
        let assigned = assignVoiceProfile && voiceProfiles.contains { $0.name == name && !$0.isOwner }
        mergeInFlight = true
        pendingCorrection = nil
        pendingVoiceGroupName = nil
        voiceGroupNamingOutcome = nil
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false; voiceGroupNamingProgress = nil } }
            var corrections: [PendingCorrection] = []
            for (index, voice) in row.members.enumerated() {
                voiceGroupNamingProgress = "Checking \(voice.label), \(index + 1) of \(labels.count)"
                let args = ["meeting-relabel", "--session", session, "--record-id", review.recordId, "--from", voice.label, "--to", name]
                    + reviewRevisionArgs(review) + (assigned ? ["--assign-voice-profile"] : [])
                do {
                    let response = try await helper.run(args)
                    guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                    let correction = Self.correction(from: voice.label, to: name, scope: .thisMeeting, response: response, finalizingWords: status.meetingFinalizingWords(session: session),
                                                     isNameAssignment: voice.isNameAssignment, assignRequested: assigned)
                    let state = response.details["state"]?.string ?? ""
                    guard !correction.refused, state == "preview" else {
                        let reason = correction.refused ? correction.message : Self.groupStepRefusal(state: state, response: response, finalizingWords: status.meetingFinalizingWords(session: session))
                        voiceGroupNamingOutcome = VoiceGroupNamingOutcome(to: name, labels: labels, namedCount: 0, stoppedAt: voice.label, reason: reason)
                        return
                    }
                    corrections.append(correction)
                } catch {
                    guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                    voiceGroupNamingOutcome = VoiceGroupNamingOutcome(to: name, labels: labels, namedCount: 0, stoppedAt: voice.label, reason: error.localizedDescription)
                    return
                }
            }
            guard openReview?.sourceRevision == review.sourceRevision else {
                voiceGroupNamingOutcome = VoiceGroupNamingOutcome(to: name, labels: labels, namedCount: 0, stoppedAt: nil, reason: "This meeting changed while it was being checked.")
                return
            }
            namingVoice = nil
            reviewError = nil
            pendingVoiceGroupName = PendingVoiceGroupName(rowId: row.id, sessionId: session, recordId: review.recordId, revision: review.sourceRevision, to: name, corrections: corrections)
        }
    }

    /// Save a previewed group, one label at a time, through the route and flags a single row's Save uses. Each write changes the source
    /// revision, so the review is read again between writes and the next call binds to what that read returned. The first refusal stops
    /// the run, and the outcome says which labels were named and which were not.
    func confirmVoiceGroupName(_ plan: PendingVoiceGroupName) {
        guard !mergeInFlight, pendingVoiceGroupName?.rowId == plan.rowId, pendingVoiceGroupName?.to == plan.to,
              let start = openReview, start.mutable, start.sessionId == plan.sessionId, start.recordId == plan.recordId,
              start.sourceRevision == plan.revision, !PhoneMeetingCapture.protected(start.sessionId),
              selectedReviewRecordID == nil || (start.identityVersion == 1 && start.sourceRevision?.count == 64) else {
            pendingVoiceGroupName = nil
            reviewError = "This voice group changed. Reopen the meeting before saving a name."; return
        }
        let session = start.sessionId, generation = reviewSelectionGeneration, selectedRecord = selectedReviewRecordID, labels = plan.labels
        mergeInFlight = true
        pendingVoiceGroupName = nil
        voiceGroupNamingOutcome = nil
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false; voiceGroupNamingProgress = nil } }
            var review = start, namedCount = 0, samples = 0
            var stop: String?, skips: [String] = []
            steps: for (index, correction) in plan.corrections.enumerated() {
                guard review.voices.contains(where: { $0.label == correction.from && $0.canRename }) else {
                    stop = "It is no longer in this meeting."; break steps
                }
                voiceGroupNamingProgress = "Naming \(correction.from), \(index + 1) of \(labels.count)"
                var args = ["meeting-relabel", "--session", session, "--record-id", review.recordId,
                            "--from", correction.from, "--to", plan.to, "--confirm"]
                args += plan.saveFlags(for: correction)
                args += reviewRevisionArgs(review)
                do {
                    let response = try await helper.run(args)
                    let state = response.details["state"]?.string ?? ""
                    guard state == "applied" else {
                        stop = Self.groupStepRefusal(state: state, response: response, finalizingWords: status.meetingFinalizingWords(session: session)); break steps
                    }
                    namedCount += 1
                    samples += response.details["result"]?.object?["enrolment"]?.object?["enrolled"]?.int ?? 0
                    // A name can land while its samples do not. The single row's Save warns of this, and so must this one.
                    if let skipped = response.details["result"]?.object?["enrolment"]?.object?["skipped"]?.string, !skipped.isEmpty { skips.append(skipped) }
                    guard index < plan.corrections.count - 1 else { break steps }
                    guard reviewSelectionGeneration == generation, lastReviewSession == session else {
                        stop = "Another meeting was opened, so the rest were left."; break steps
                    }
                    var reread = ["meeting-speakers", "--session", session]
                    if let selectedRecord { reread += ["--record-id", selectedRecord] }
                    let fresh = try await helper.run(reread)
                    guard reviewSelectionGeneration == generation, lastReviewSession == session else {
                        stop = "Another meeting was opened, so the rest were left."; break steps
                    }
                    guard let next = SpeakerReview(fresh.details["review"]), next.sessionId == session, next.mutable,
                          selectedRecord == nil || next.recordId == selectedRecord || next.blendedRecordId == selectedRecord else {
                        stop = "The meeting could not be read again after that name."; break steps
                    }
                    review = next
                    openReview = next
                } catch {
                    stop = error.localizedDescription; break steps
                }
            }
            let outcome = VoiceGroupNamingOutcome(to: plan.to, labels: labels, namedCount: namedCount, stoppedAt: stop == nil ? nil : labels[namedCount], reason: stop, skipped: skips)
            // The person moved to another meeting while this ran. What happened still has to reach them.
            guard reviewSelectionGeneration == generation, lastReviewSession == session else { notice = outcome.line; return }
            if namedCount > 0 {
                for key in [review.recordId, review.blendedRecordId ?? ""].filter({ !$0.isEmpty }) {
                    workMeetingPeople.removeValue(forKey: key)
                    workMeetingPeopleFailed.remove(key)
                    workMeetingPeopleGeneration[key] = UUID()
                    workMeetingPeopleLoading.remove(key)
                }
                await loadVoiceProfiles()
                await fetchReview(sessionId: session)
                await loadVoiceDirectory(refresh: true)
                guard reviewSelectionGeneration == generation else { notice = outcome.line; return }
            }
            if stop == nil {
                notice = outcome.line + (samples > 0 ? " \(samples) voice sample\(samples == 1 ? "" : "s") added." : "")
            } else {
                voiceGroupNamingOutcome = outcome
            }
        }
    }

    /// Why one label's save did not apply, using the same words the single row's card uses.
    private static func groupStepRefusal(state: String, response: HelperResponse, finalizingWords: String) -> String {
        let result = response.details["result"]?.object
        let detail = MacVoiceCopy.withoutForceJargon(SpeakerRefusal.text(result) ?? response.details["message"]?.string, fallback: "")
        switch state {
        case "route_missing": return "This needs a newer COS server. Use Update Server."
        case "pending_correction": return MacVoiceCopy.earlierCorrectionNote
        case "meeting_finalizing": return finalizingWords
        default: return detail.isEmpty ? "The server did not apply that (\(state))." : detail
        }
    }

    /// The suggestions this row holds and may use. A Mac voice is never offered the wearer's own profile.
    func voiceNameSuggestions(heldBy labels: [String]) -> [VoiceNameSuggestion] {
        guard let review = openReview else { return [] }
        return voiceSuggestions.suggestions(heldBy: labels, in: review).filter { suggestion in
            !voiceProfiles.contains { $0.name == suggestion.name && $0.isOwner }
        }
    }

    /// Use this name: exactly the suggestion's labels, never the rest of a merged row. From here it is the normal naming path, so
    /// nothing is saved until that card's Save.
    func useVoiceNameSuggestion(_ suggestion: VoiceNameSuggestion, rowLabels: [String]) {
        guard voiceNameSuggestions(heldBy: rowLabels).contains(suggestion), let review = openReview else { return }
        let members = suggestion.labels.compactMap { label in review.voices.first { $0.label == label } }
        guard members.count == suggestion.labels.count, let first = members.first else { return }
        if members.count == 1 {
            previewRename(from: first.label, to: suggestion.name, scope: .thisMeeting, isNameAssignment: first.isNameAssignment, assignVoiceProfile: true)
        } else {
            previewVoiceGroupName(VoiceDisplayLayout.MergedRow(id: "suggestion:" + suggestion.id, members: members, seconds: nil), to: suggestion.name, assignVoiceProfile: true)
        }
    }

    /// What the batch offers right now. Empty as soon as the suggestions behind it are bound to another revision.
    var voiceBatchCandidates: [VoiceBatchCandidate] {
        guard let review = openReview, voiceBatch.showsControls(for: review) else { return [] }
        return voiceSuggestions.batchCandidates(for: review, excluding: Set(voiceProfiles.filter(\.isOwner).map(\.name)))
    }

    /// Which batches can still be undone, asked on every review so the Undo survives closing and reopening. A 404 hides the controls.
    private func loadVoiceBatches(review: SpeakerReview, generation: Int) async {
        guard review.canSuggestNames else { return }
        guard let response = try? await helper.run(["meeting-voice-batch", "--session", review.sessionId]),
              reviewSelectionGeneration == generation, lastReviewSession == review.sessionId else { return }
        voiceBatch = voiceBatch.applyingList(response.details)
        if voiceBatch.hasRunningBatch { followRunningVoiceBatch(session: review.sessionId, generation: generation) }
    }

    /// A batch that outlived its reply, or was already running when the review opened. Poll until it ends, then read everything again,
    /// because until then the rows are stale and its Undo has not appeared. Bounded: 30 minutes at the default interval.
    private func followRunningVoiceBatch(session: String, generation: Int) {
        guard voiceBatchFollowTask == nil else { return }
        voiceBatchFollowTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<1200 {
                try? await Task.sleep(for: voiceSuggestionPollInterval)
                guard !Task.isCancelled, reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                guard let response = try? await helper.run(["meeting-voice-batch", "--session", session]),
                      !Task.isCancelled, reviewSelectionGeneration == generation, lastReviewSession == session else { continue }
                voiceBatch = voiceBatch.applyingList(response.details)
                guard voiceBatch.hasRunningBatch else {
                    voiceBatchFollowTask = nil
                    await refreshAfterVoiceBatch(session: session, generation: generation)
                    return
                }
            }
            voiceBatchFollowTask = nil
        }
    }

    /// Confirm: the ticked rows and nothing else. The server does the whole batch, so this path never loops a relabel from here.
    func confirmVoiceBatch() {
        let candidates = voiceBatchCandidates
        guard !mergeInFlight, voiceBatch.previewOpen, !voiceBatch.hasRunningBatch, let review = openReview,
              !PhoneMeetingCapture.protected(review.sessionId), let body = voiceBatch.applyBody(candidates, review: review) else { return }
        let session = review.sessionId, generation = reviewSelectionGeneration
        mergeInFlight = true
        pendingCorrection = nil
        pendingVoiceGroupName = nil
        voiceBatch.previewOpen = false
        voiceBatch.result = nil
        voiceBatch.undoResult = nil
        voiceBatch.note = nil
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            var result: VoiceBatchResult?, note: String?, routeGone = false
            do {
                let response = try await helper.run(["meeting-voice-batch-apply"], stdinData: body)
                guard reviewSelectionGeneration == generation, lastReviewSession == session else {
                    notice = VoiceBatchResult(response.details["result"])?.line(saveStopped: status.meetingSaveStopped(session: session)) ?? VoiceDisplayCopy.batchLostReply
                    return
                }
                routeGone = response.details["unavailable"]?.string == "route_absent"
                result = VoiceBatchResult(response.details["result"])
                if result == nil && !routeGone { note = VoiceDisplayCopy.batchLostReply }
            } catch {
                // A lost reply may follow a batch that ran. The refresh below shows the truth, and nothing offers to repeat it blind.
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { notice = VoiceDisplayCopy.batchLostReply; return }
                note = VoiceDisplayCopy.batchLostReply
            }
            voiceBatch.result = result
            voiceBatch.note = note
            if routeGone { voiceBatch.routeAbsent = true; voiceBatch.batches = [] }
            await refreshAfterVoiceBatch(session: session, generation: generation)
        }
    }

    /// Undo these names: the batch the server last said can be undone, and it reports what it could not put back.
    func undoVoiceBatch() {
        guard !mergeInFlight, let review = openReview, voiceBatch.showsControls(for: review), let batch = voiceBatch.undoableBatch else { return }
        let session = review.sessionId, generation = reviewSelectionGeneration
        mergeInFlight = true
        voiceBatch.result = nil
        voiceBatch.undoResult = nil
        voiceBatch.note = nil
        Task { [weak self] in
            guard let self else { return }
            defer { if reviewSelectionGeneration == generation { mergeInFlight = false } }
            var undo: VoiceBatchUndoResult?, note: String?
            do {
                let response = try await helper.run(["meeting-voice-batch-undo", "--session", session, "--batch", batch.batchId])
                guard reviewSelectionGeneration == generation, lastReviewSession == session else {
                    notice = VoiceBatchUndoResult(response.details["result"])?.line(saveStopped: status.meetingSaveStopped(session: session)) ?? VoiceDisplayCopy.batchLostReply
                    return
                }
                undo = VoiceBatchUndoResult(response.details["result"])
                if undo == nil { note = VoiceDisplayCopy.batchLostReply }
            } catch {
                guard reviewSelectionGeneration == generation, lastReviewSession == session else { notice = VoiceDisplayCopy.batchLostReply; return }
                note = VoiceDisplayCopy.batchLostReply
            }
            voiceBatch.undoResult = undo
            voiceBatch.note = note
            await refreshAfterVoiceBatch(session: session, generation: generation)
        }
    }

    /// Both Confirm and Undo end here: names, samples and the source revision may all have moved. Suggestions bound to the old revision drop.
    private func refreshAfterVoiceBatch(session: String, generation: Int) async {
        await loadVoiceProfiles()
        guard reviewSelectionGeneration == generation, lastReviewSession == session else { return }
        await fetchReview(sessionId: session)
        await loadVoiceDirectory(refresh: true)
    }

    /// Read the check's state when a review lands. An older server's 404 hides the button, silently.
    private func probeVoiceSuggestions(review: SpeakerReview, generation: Int) {
        guard review.canSuggestNames else { return }
        // A check already being followed keeps its own loop; the reread after a name must not start a second one.
        guard voiceSuggestionTask == nil else { return }
        let session = review.sessionId
        voiceSuggestionTask = Task { [weak self] in
            guard let self else { return }
            await readVoiceSuggestions(["meeting-voice-suggestions", "--session", session], session: session, generation: generation)
        }
    }

    /// Suggest names: the click that starts the check. It reads shared profiles and writes nothing to this meeting.
    func startVoiceSuggestions() {
        guard !mergeInFlight, let review = openReview, voiceSuggestions.showsButton(for: review), !voiceSuggestions.isRunning else { return }
        let session = review.sessionId, generation = reviewSelectionGeneration
        voiceSuggestionTask?.cancel()
        voiceSuggestions.note = nil
        voiceSuggestions.job = nil
        voiceSuggestionTask = Task { [weak self] in
            guard let self else { return }
            await readVoiceSuggestions(["meeting-voice-suggestions", "--session", session, "--start"], session: session, generation: generation)
        }
    }

    /// One read, then polling while the server says running. Bound to the meeting that asked: a late answer for another meeting is dropped.
    private func readVoiceSuggestions(_ first: [String], session: String, generation: Int) async {
        var args = first, failures = 0
        // 30 minutes at the default interval, and three misses in a row, so a dead server cannot poll forever. Progress standing still
        // is not a miss: dictation pauses a job.
        for _ in 0..<1200 {
            guard !Task.isCancelled, reviewSelectionGeneration == generation, lastReviewSession == session else { return }
            do {
                let response = try await helper.run(args)
                guard !Task.isCancelled, reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                failures = 0
                let next = voiceSuggestions.applying(response.details)
                // The count above the list must not point at a fold that hides what it counts.
                if next.job?.state == .done, voiceSuggestions.job?.state != .done, let review = openReview, next.holdsShortSuggestion(in: review) { voiceDisplayShortExpanded = true }
                if next != voiceSuggestions { voiceSuggestions = next }
                guard next.isRunning else { voiceSuggestionTask = nil; return }
            } catch {
                guard !Task.isCancelled, reviewSelectionGeneration == generation, lastReviewSession == session else { return }
                failures += 1
                guard failures >= 3 else { try? await Task.sleep(for: voiceSuggestionPollInterval); continue }
                // Quiet when nothing has been asked yet: only a check the person started owes them a sentence.
                if voiceSuggestions.probed { voiceSuggestions.note = VoiceDisplayCopy.didNotFinish; voiceSuggestions.job = nil }
                voiceSuggestionTask = nil
                return
            }
            args = ["meeting-voice-suggestions", "--session", session]
            try? await Task.sleep(for: voiceSuggestionPollInterval)
        }
        guard !Task.isCancelled, reviewSelectionGeneration == generation else { return }
        // Stop asking, but never call a job that may only be paused a failure. A second click picks the same job back up.
        voiceSuggestions.note = VoiceDisplayCopy.stillChecking
        voiceSuggestions.job = nil
        voiceSuggestionTask = nil
    }
}
