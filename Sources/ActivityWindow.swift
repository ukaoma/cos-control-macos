import OSLog
import AppKit
import AVFoundation
import SwiftUI

/// A draft belongs to the editor, not the Activity window. The parent holds this
/// reference in @State without observing it; only the small editor subscribes.
@MainActor final class WorkTaskEditorState: ObservableObject {
    let task: TaskRow
    @Published var text: String
    @Published var doneWhen: String
    @Published var busy = false
    @Published var error = ""
    @Published var confirmingDismiss = false
    @Published var runAt: Date

    init(task: TaskRow) {
        self.task = task
        text = task.text.isEmpty ? task.title : task.text
        doneWhen = task.doneWhen
        runAt = task.runAtDate ?? Date()
    }

    var dirty: Bool { text != (task.text.isEmpty ? task.title : task.text) || doneWhen != task.doneWhen }
    var validationMessage: String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "Enter a task name." }
        if clean.utf16.count > 2000 { return "Keep the task name under 2,001 characters." }
        if doneWhen.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 500 { return "Keep the finish line under 501 characters." }
        return nil
    }

    /// Escape cancels the confirmation first. A failed/busy save never discards a draft.
    func requestClose() -> Bool {
        guard !busy else { return false }
        if confirmingDismiss { confirmingDismiss = false; return false }
        if dirty { confirmingDismiss = true; return false }
        return true
    }

    /// Return success only after the write verifies; callers close on success.
    func perform(_ work: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true; error = ""; confirmingDismiss = false
        defer { busy = false }
        do { try await work(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
}

struct WorkTaskEditor: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var state: WorkTaskEditorState
    let close: () -> Void

    private var task: TaskRow { state.task }
    private var unavailableReason: String? {
        if !model.workTaskEditAvailable { return "Task editing is unavailable. Refresh availability; if it stays unavailable, update the configured task bridge." }
        if let error = task.workMetadataError { return "This task’s saved details need repair: \(error)" }
        if task.workRevision.isEmpty { return "This task has no saved revision. Keep your draft and reopen the task after refreshing Work." }
        return nil
    }
    private var canSave: Bool { !state.busy && unavailableReason == nil && state.validationMessage == nil }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                COSPalette.ink.opacity(0.22).ignoresSafeArea().contentShape(Rectangle())
                    .onTapGesture { requestClose() }
                VStack(spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("WORK / TASK").font(COSType.mono(9, weight: .semibold)).tracking(1.2).foregroundStyle(COSPalette.accent)
                            Text("Edit task").font(COSType.display(24, weight: .medium))
                        }
                        Spacer()
                        Button("Close") { requestClose() }.disabled(state.busy)
                    }.padding(20)
                    Rectangle().fill(COSPalette.line).frame(height: 1)
                    ScrollView { taskDetailSheet }
                    Rectangle().fill(COSPalette.line).frame(height: 1)
                    VStack(alignment: .leading, spacing: 10) {
                        if !state.error.isEmpty {
                            Text(state.error).font(COSType.body(11.5)).foregroundStyle(COSPalette.danger).textSelection(.enabled)
                            Text("Your draft is still here.").font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                        }
                        if let reason = unavailableReason {
                            Text(reason).font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                            Button("Refresh availability") { refreshAvailability() }.disabled(state.busy)
                        } else if let validation = state.validationMessage {
                            Text(validation).font(COSType.body(11)).foregroundStyle(COSPalette.danger)
                        }
                        HStack(spacing: 10) {
                            Button("Cancel") { requestClose() }.disabled(state.busy)
                            Spacer()
                            if state.busy { ProgressView().controlSize(.small) }
                            Button("Save changes") { saveTaskEdits() }
                                .buttonStyle(COSPrimaryButtonStyle()).disabled(!canSave || !state.dirty)
                        }
                    }.padding(20).background(COSPalette.raised)
                }
                .frame(width: min(600, max(320, geometry.size.width - 40)), height: min(660, max(320, geometry.size.height - 40)))
                .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.line))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .cosControlTheme()
        .cosConfirm("Save task changes?", isPresented: $state.confirmingDismiss,
            message: "Save your task name and finish line, discard these edits, or keep editing.",
            actions: [.normal("Save") { saveTaskEdits() }, .destructive("Discard") { close() }, .cancel("Keep editing")])
    }

    private var taskDetailSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Task name").font(COSType.body(11, weight: .semibold)).foregroundStyle(COSPalette.muted)
                TextEditor(text: $state.text)
                    .accessibilityLabel("Task name").font(COSType.body(14)).cosEditor()
                    .disabled(state.busy).frame(height: 108)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Done when").font(COSType.body(11, weight: .semibold)).foregroundStyle(COSPalette.muted)
                TextField("What does finished look like?", text: $state.doneWhen)
                    .accessibilityLabel("Done when").font(COSType.body(13)).textFieldStyle(.plain).cosField().disabled(state.busy)
                Text("Saved with the task name. Add a finish line before running this task.")
                    .font(COSType.body(11)).foregroundStyle(COSPalette.muted)
            }
            VStack(alignment: .leading, spacing: 6) {
                detailLine("Domain", task.domain)
                detailLine("Stage", task.workStage.capitalized)
                if !task.source.isEmpty { detailLine("Source", task.source) }
            }
            DisclosureGroup("More task actions") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Button(task.checked ? "Reopen" : "Done") {
                            runDetailAction { try await model.setTaskChecked(id: task.id, domain: task.domain, checked: !task.checked) }
                        }
                        Button("To inbox") {
                            runDetailAction { try await model.moveTask(id: task.id, domain: task.domain, section: "inbox") }
                        }.disabled(task.section == "inbox")
                    }.disabled(state.busy || state.dirty)
                    Text("Save your edits before changing status or scheduling.").font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                    detailLine("Lane", task.column)
                    detailLine("Section", task.section)
                    detailLine("Ref", task.ref)
                    if !task.agentState.isEmpty { detailLine("Agent", task.agentState) }
                    Text("Legacy schedule for").font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                    DatePicker("Schedule for", selection: $state.runAt, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden().disabled(state.busy)
                    HStack(spacing: 8) {
                        Button("Schedule") {
                            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
                            runDetailAction { try await model.scheduleTask(id: task.id, domain: task.domain, runAt: formatter.string(from: state.runAt)) }
                        }
                        Button("Legacy run now") { runDetailAction { try await model.runTask(id: task.id, domain: task.domain) } }
                            .disabled(task.agentState == "running" || task.doneWhen.isEmpty)
                    }.disabled(state.busy || state.dirty)
                    Text("Uses the existing task dispatcher. Choose a session from Work’s agent workspace for a directed handoff.")
                        .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                    HStack(spacing: 8) {
                        Text("Move to").font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                        ForEach(["planning", "active", "review"], id: \.self) { stage in
                            Button(stage.capitalized) { runDetailAction { try await model.setTaskStage(id: task.id, domain: task.domain, stage: stage) } }
                                .disabled(task.stage == stage)
                        }
                    }.disabled(state.busy || state.dirty)
                }.padding(.top, 10)
            }.font(COSType.body(11, weight: .medium))
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).font(COSType.body(11)).foregroundStyle(COSPalette.muted).frame(width: 64, alignment: .leading)
            Text(value).font(COSType.body(11.5)).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
    private func requestClose() { if state.requestClose() { close() } }
    private func saveTaskEdits() {
        guard canSave else { state.error = unavailableReason ?? state.validationMessage ?? "Wait for the current save to finish."; return }
        let text = state.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let finish = state.doneWhen.trimmingCharacters(in: .whitespacesAndNewlines)
        runDetailAction { try await model.saveWorkTaskEdits(task, text: text, doneWhen: finish) }
    }
    private func runDetailAction(_ work: @escaping () async throws -> Void) {
        Task {
            if await state.perform(work) { close() }
        }
    }
    private func refreshAvailability() {
        guard !state.busy else { return }
        state.busy = true
        Task {
            defer { state.busy = false }
            await model.loadWorkTasks(force: true)
            state.error = model.workTasksError ?? ""
            // Only capabilities refresh: never rebase an unsaved draft onto a newer revision.
        }
    }
}
import WebKit

/// Click-only host for Activity on every supported macOS release.
///
/// SwiftUI's `defaultLaunchBehavior(.suppressed)` begins at macOS 15, while
/// COS Control supports macOS 14. A retained AppKit window keeps Activity from
/// appearing at login and preserves its navigation state when the user closes
/// and reopens it from the menu-bar console.
@MainActor
final class ActivityWindowPresenter: NSObject, ObservableObject, NSWindowDelegate {
    private var windowController: NSWindowController?
    private weak var model: ControllerModel?

    /// 0.5.254 (Miles, 2026-10-01: resizing Work lagged): the window's content limits are set here, and the hosting
    /// controller no longer works them out. Its default sizing (.standardBounds) measured the whole Activity tree for its
    /// minimum and maximum on every layout pass, about half of each resize step. Measured with that sizing for home and
    /// every tab (Tests/run-activity-sizing.sh measure): minimum 760 x 560, the root frame's own, and no maximum. The
    /// window holds that minimum itself (ActivityHostWindow); Tests/run-activity-sizing.sh check holds it to what every
    /// tab needs.
    static let contentMinSize = NSSize(width: 760, height: 560)
    static let hostingSizing: NSHostingSizingOptions = []

    /// The Activity window, built and not shown: show() puts it on screen, and the sizing check measures it.
    static func makeWindow(model: ControllerModel) -> NSWindow {
        let hostingController = NSHostingController(rootView: ActivityWindow.live(model: model))
        hostingController.sizingOptions = hostingSizing
        let window = ActivityHostWindow(contentViewController: hostingController)
        window.contentFloor = contentMinSize
        window.title = "COS Activity"
        window.setContentSize(NSSize(width: 920, height: 680))
        // 0.5.222 — a CONTENT minimum. `minSize` counts the title bar, so the content could
        // shrink to about 532 pt while the root view asks for 560, and the root overflowed.
        window.contentMinSize = contentMinSize
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        return window
    }

    func show(model: ControllerModel, section: ActivitySection? = nil) {
        self.model = model
        if let section {
            model.activityOpenSection = section
        }
        if let window = windowController?.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            model.setLiveTranscriptWindowOnScreen(true)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = Self.makeWindow(model: model)
        window.delegate = self
        window.setFrameAutosaveName("COSActivityWindow")
        window.center()

        let controller = NSWindowController(window: window)
        self.model = model
        windowController = controller
        // 0.5.278 (QA N4): the live transcript polls only while this window is on screen.
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(liveTranscriptVisibilityChanged(_:)), name: name, object: window)
        }
        controller.showWindow(nil)
        model.setLiveTranscriptWindowOnScreen(true)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// On screen: visible, not miniaturized, and not fully covered (the same test the Settings window uses).
    static func onScreen(_ window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    @objc private func liveTranscriptVisibilityChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        model?.setLiveTranscriptWindowOnScreen(Self.onScreen(window))
    }

    func windowWillClose(_ notification: Notification) {
        model?.closeMediaPreview()
        model?.closeSpeakerReview()
        model?.stopGraphBuildPoll()
        model?.closeContextDetail()
        model?.closeLibraryDetail()
        // 0.5.278: nobody is looking, so the live transcript stops polling.
        model?.liveTranscriptWindowClosed()
        // 0.5.337 (performance audit W5): and the status refresh slows to its idle cadence.
        model?.setLiveTranscriptWindowOnScreen(false)
        if let window = notification.object as? NSWindow {
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                NotificationCenter.default.removeObserver(self, name: name, object: window)
            }
        }
        // Session chat holds a poll Task and a live binding reference; a
        // window close must not leave either running against a stale row.
        model?.closeClaudeSession()
        windowController = nil
    }
}

/// 0.5.254: the Activity window never takes a content minimum below its floor. With the hosting controller's size
/// tracking off, the hosting view writes a zero minimum to its window as it lays out (measured: three times while the
/// window opens and resizes), which let the window shrink to 100 x 100 when asked; before, its own tracking wrote
/// SwiftUI's 760 x 560 over the explicit minimum each time instead.
final class ActivityHostWindow: NSWindow {
    var contentFloor = NSSize.zero { didSet { contentMinSize = super.contentMinSize } }
    override var contentMinSize: NSSize {
        get { super.contentMinSize }
        set { super.contentMinSize = NSSize(width: max(newValue.width, contentFloor.width), height: max(newValue.height, contentFloor.height)) }
    }
}

enum ActivitySection: String, CaseIterable, Identifiable {
    case messages
    case speakers
    case meetings
    case memories
    case threads
    case sessions
    case tasks
    case work
    /// 0.5.318 (Miles 2026-10-16): dictations, what Learn from my edits suggested and saved, and the dictionary.
    case dictation

    /// The same collection drives menu chips, Activity home and its peer rail.
    /// Work is the production Tasks home. A rollback switch preserves the old pane.
    static func visibleSections(environment: [String: String]) -> [ActivitySection] {
        let existing: [ActivitySection] = [.messages, .speakers, .meetings, .memories, .threads, .sessions, .tasks]
        return (environment["COS_CONTROL_WORK_DISABLED"] == "1" ? existing : existing.map { $0 == .tasks ? .work : $0 }) + [.dictation]
    }
    static var allCases: [ActivitySection] { visibleSections(environment: ProcessInfo.processInfo.environment) }

    /// Keep old task launch links and session-pet actions useful after Work takes
    /// over the top-level slot. The caller still knows this requested Tasks.
    static func resolvedLaunch(_ requested: ActivitySection, environment: [String: String]) -> ActivitySection {
        requested == .tasks && environment["COS_CONTROL_WORK_DISABLED"] != "1" ? .work : requested
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .messages: "Messages"
        case .speakers: "Speakers"
        case .meetings: "Meetings"
        case .memories: "Memories"
        case .threads: "Threads"
        case .sessions: "Sessions"
        case .tasks: "Tasks"
        case .work: "Work"
        case .dictation: "Dictation"
        }
    }

    var icon: String {
        switch self {
        case .messages: "message"
        case .speakers: "waveform"
        case .meetings: "calendar"
        case .memories: "sparkles"
        case .threads: "point.3.connected.trianglepath.dotted"
        case .sessions: "terminal"
        case .tasks: "checklist"
        case .work: "tray.full"
        case .dictation: "mic"
        }
    }

    var tint: Color {
        switch self {
        case .messages: Color(red: 0.24, green: 0.48, blue: 0.78)
        case .speakers: Color(red: 0.78, green: 0.34, blue: 0.39)
        case .meetings: Color(red: 0.82, green: 0.52, blue: 0.22)
        case .memories: Color(red: 0.48, green: 0.36, blue: 0.72)
        case .threads: Color(red: 0.22, green: 0.57, blue: 0.39)
        case .sessions: Color(red: 0.36, green: 0.36, blue: 0.40)
        case .tasks: Color(red: 0.18, green: 0.45, blue: 0.52)
        case .work: COSPalette.gold
        case .dictation: Color(red: 0.66, green: 0.42, blue: 0.24)
        }
    }

    var summary: String {
        switch self {
        case .messages: "Questions, answers, and image context from your glasses."
        case .speakers: "See enrolled voices, match quality, appearances, and meetings to review."
        case .meetings: "Browse saved calls by day, with transcript, summary, and copy."
        case .memories: "Browse the durable context your COS can recall."
        case .threads: "Follow work that develops across meetings and time."
        case .sessions: "Claude, Codex, and Cursor sessions on this Mac."
        case .tasks: "Capture, schedule, and run the work sitting in tasks.md."
        case .work: "Manage your tasks and turn meeting decisions into prepared work."
        case .dictation: "Your dictations, the corrections COS learned from your edits, and the dictionary."
        }
    }
}

enum ActivityWorkSubview: String, CaseIterable, Identifiable {
    case tasks
    case meetingFollowUp
    var id: String { rawValue }
    var title: String { self == .tasks ? "Tasks" : "Meeting follow-up" }
}


private enum MessagesSubview: String, CaseIterable, Identifiable {
    case recent
    case archive

    var id: String { rawValue }
    var title: String { self == .archive ? "Archive" : "Recent" }
}

/// Memories is four peer views behind one picker (0.5.190). All memories is the
/// 0.5.189 list unchanged; the other three read server 6.44.5. Knowledge is a
/// PEER segment, not a nested browser.
private enum MemoriesSubview: String, CaseIterable, Identifiable {
    case recentLearning
    case allMemories
    case toReview
    case knowledge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentLearning: "Recent learning"
        case .allMemories: "All memories"
        case .toReview: "To review"
        case .knowledge: "Knowledge"
        }
    }
}

/// 0.5.222 — three views (Miles, 2026-09-13: "meetings to review, voice samples to
/// review, and voices would show us the active speakers"). Add a voice used to sit on top
/// of the voice directory, where it could not shrink: it squeezed the enrolled speakers to
/// nothing and pushed the toolbar and breadcrumbs off the window.
private enum SpeakerSubview: String, CaseIterable, Identifiable {
    case meetings
    case samples
    case voices

    var id: String { rawValue }
    /// The segmented control's label.
    var title: String {
        switch self {
        case .meetings: "Meetings to review"
        case .samples: "Samples to review"
        case .voices: "Voices"
        }
    }
    /// The pane hero's title.
    var headerTitle: String {
        switch self {
        case .meetings: "Meetings to review"
        case .samples: "Samples to review"
        case .voices: "Voice directory"
        }
    }
}

private enum VoiceDirectorySort: String, CaseIterable, Identifiable {
    case attention
    case recent
    case meetings
    case samples
    case confidence
    case name

    var id: String { rawValue }
    var title: String {
        switch self {
        case .attention: "Needs attention"
        case .recent: "Recently heard"
        case .meetings: "Most meetings"
        case .samples: "Most samples"
        case .confidence: "Lowest confidence"
        case .name: "Name"
        }
    }
}

/// Persistent activity browser for the review surfaces.
///
/// Navigation is deliberately window-local. The controller owns data and
/// mutations; this view owns where the user is. That keeps opening a record here
/// from silently replacing the 390pt menu-bar console when it is opened later.
struct ActivityWindow: View {
    @ObservedObject var model: ControllerModel
    var isolatedWorkPreview = false
    @StateObject private var handoffStore = WorkHandoffStore()
    @StateObject private var reviewStore = WorkReviewStore()
    @StateObject private var workWorkspaceState = WorkWorkspaceState()
    @State private var showingLinkedSession = false
    @State private var historicalWorkID: String?
    private var connectedWorkTest: Bool {
        !isolatedWorkPreview && ProcessInfo.processInfo.environment["COS_WORK_CONNECTED_TEST"] == "1"
    }
    /// In-chat search: the term and which match the cursor is on.
    @Environment(\.colorScheme) private var colorScheme
    /// Recent-view search. Recent turns are already in memory, so this filters
    /// locally — the archive is the only side that needs the server.
    /// Recent and Archive search the SAME term. This mirrors it rather than
    /// holding a second one: a term absent from the last few turns is usually
    /// months back, and retyping it to find that out was the whole complaint.
    private var recentQuery: String { model.archiveQuery }
    @State private var chatQuery = ""
    @State private var chatMatchCursor = 0
    @State private var section: ActivitySection?
    /// Back by path (Anand parity item 1): the steps between sections, and whether the move in flight is Back's own.
    @State private var backPath: [ActivityBackStep] = []
    @State private var backMoving = false
    /// A sidebar or Home pick in flight: where it goes. Arriving there clears the path instead of making a step.
    @State private var backPick: ActivityPlace?
    /// 0.5.278: Settings, "Show live meeting transcript" (the Meetings tab's live dot reads it).
    @AppStorage(LiveTranscript.enabledKey) private var showLiveTranscript = true
    @State private var showingSettings = false
    @State private var sessionsPane: SessionsPane = .sessions
    @State private var showsSessionStart = false
    @State private var sessionStartReceiptID: String?
    private var showingSessionUsage: Bool { sessionsPane != .sessions }
    @State private var workSubview: ActivityWorkSubview = .tasks
    @State private var selectedTurnID: String?
    /// The archive drill-through: a date, then a chat index inside that date.
    /// Two flags rather than one enum because they nest — the chat pane needs its
    /// parent date to load, and Back has to land on the day, not the day list.
    @State private var selectedArchiveDate: String?
    @State private var selectedArchiveChat: Int?
    @State private var selectedSpeakerSessionID: String?
    @State private var selectedVoiceName: String?
    @State private var voiceParentName: String?
    @State private var speakerSubview: SpeakerSubview = .meetings
    @State private var messagesSubview: MessagesSubview = .recent
    @State private var showDetachedPrepDrafts = false
    @State private var askWorkPlanRequest: AskWorkPlan.Request?
    /// The default stays .allMemories in 0.5.190; the flip to Recent learning
    /// is 0.5.191 (open decision 1), so today's Memories tab renders as before.
    @State private var memoriesSubview: MemoriesSubview = .allMemories
    @State private var selectedLearningID: String?
    @State private var selectedGraphEntityID: String?
    /// Name being typed into Add a voice. Local to the view: it is transient and
    /// must not survive a tab switch.
    @State private var addVoiceName = ""
    /// 0.5.218 — which held chunk each Add-a-voice row is positioned on.
    @State private var heldSampleCursor: [String: Int] = [:]
    /// 0.5.219 — Listen cursor per held GROUP (and "loose"), the name being typed
    /// for a group, and the armed Discard. All transient to the view.
    @State private var heldGroupCursor: [String: Int] = [:]
    @State private var heldGroupName = ""
    @State private var confirmingHeldDiscard: String?
    @State private var heldNamingHistoryOpen = false
    @State private var heldNamingResultOpen = false
    @State private var heldNamingUndoHandle: String?
    @State private var voiceSearch = ""
    @State private var voiceSort: VoiceDirectorySort = .attention
    @State private var selectedContextID: String?
    @State private var selectedLibraryRecordID: String?
    @State private var meetingReturnWorkID: String?
    @State private var meetingReturnToWork = false
    /// 0.5.259: the speaker review a meeting was opened from, so Back returns to it.
    @State private var meetingReturnSpeakerSessionID: String?
    @State private var meetingTaskLink: LibraryMeeting?
    @State private var meetingTaskCreate = false
    @State private var meetingWorkLoaded = false
    @State private var selectedSessionID: String?
    @State private var taskCapture = ""
    @State private var taskDomain = "quilt"
    /// The task whose detail is open. Its own route flag, written only by
    /// openTaskDetail, so a board refresh cannot close the sheet under the user.
    // The route owns a reference; only WorkTaskEditor observes its draft publications.
    // Keystrokes must never invalidate the full Activity/Work window.
    @State private var taskDetail: WorkTaskEditorState?
    /// Stamp used only by Schedule. Capture files to inbox with no time.
    @State private var taskRunAt = Date()
    /// Which row's Schedule popover is open. The picker used to sit above the
    /// list as a board-level "Run at", which read as a filter it was not.
    @State private var schedulePopoverID: String?
    @State private var taskBusy = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Drives the gateway paint-in. Flips once on appear; every tile reads it with its
    /// own delay, which is how `anime.stagger` translates into SwiftUI.
    @State private var painted = false
    @State private var hoveredSection: ActivitySection?
    /// 0.5.259: the Needs you item Next ⌘] opened last, so the next press opens the one after it.
    @State private var homeNextCursor: ActivityHome.NextCursor?
    /// 0.5.259: how each source's load on opening came back, for the quiet line (ActivityHome.line).
    @State private var homeLoads: [ActivityHome.Source: ActivityHome.SourceState] = [:]
    /// 0.5.384: the words in "Ask about this" under the Today summary.
    @State private var todayAskAboutDraft = ""
    /// 0.5.385: Next up's Prep panels: at most one open, each meeting's context and files kept by title and start, so a
    /// Today refresh (which rebuilds the rows) keeps them (TodayPrep.Panels).
    @State private var todayPrep = TodayPrep.Panels()
    /// Activity Today home (plan v2): the opt-in switch (the integrated candidate; off keeps the 0.5.259 home and the
    /// top lens rail), its store, the Ask box, and Needs you's expansions and Next ⌘] cursor.
    /// 0.5.387 (lane D1): the person's value, else ON for a new install only (TodayHome.enabledKey's note).
    @CohortDefault(TodayHome.enabledKey, newInstall: true) private var todayEnabled
    /// Settings hub (Miles, 2026-10-27): Settings draws as the hub unless General, Advanced, Use classic Settings is on.
    @AppStorage(SettingsHub.classicKey) private var classicSettings = false
    @StateObject private var today = TodayHomeStore()
    /// 0.5.387 (D4): the app holding the open session's prompt, from Today's host read. A property, because inside
    /// activityContent its `today` parameter (the Frame) shadows this store.
    private var openSessionHost: TodayHome.Host? { model.openClaudeRow.flatMap { today.hosts[$0.id] } }
    /// The ⌘K command center (Miles, 2026-10-31). Only whether it is open lives here: its words and highlight are the panel's
    /// own state, so typing never composes the window again.
    @State private var commandOpen = false
    @State private var commandKeys = CommandCenterKeys()
    /// Offscreen fixtures only (Tests/CommandCenterRender.swift).
    var commandFixture: CommandCenterFixture? = nil
    @State private var todayShowAll = false
    @State private var todayShowTomorrow = false
    @State private var todayNextIndex = 0
    @State private var todayRetrying = false
    /// 0.5.259: the view Memories opens on when an item asks for one ("review"); cleared by the next tab choice.
    @State private var memoriesOpenView: String?
    /// 0.5.371: set by a deep link from the COS chat (dropItOpen); the strip on the pane it opened, and the way back.
    @State private var dropItCameBack: String?
    /// 0.5.402 (Codex 12:17): the newest route tap from the COS chat. A new tap or any section change (select) moves it on,
    /// so a live-list read that finishes late, after he went elsewhere or tapped again, opens nothing and says nothing.
    @State private var dropItRouteRequest = 0
    /// 0.5.362: counts the times ⌘K asked the Memories page for a view, so the page, already open and read once, is told again.
    @State private var memoriesViewRequest = 0
    /// One indicator that travels between tabs instead of six that blink.
    @Namespace private var railIndicator

    /// Fixture-only native render: uses the actual window tree without fetching live data.
    static func heldSamplesCanary(model: ControllerModel) -> ActivityWindow {
        var view = ActivityWindow(model: model)
        view._section = State(initialValue: .speakers)
        view._speakerSubview = State(initialValue: .samples)
        return view
    }

    /// Build-up geometry fixture (Tests/BuildUpGeometry.swift, Tests/BuildUpViewChecks.swift): the production window opened on
    /// one section and, by raw value, one Speakers or Memories subview. Nothing else differs from the app's window.
    static func buildUpFixture(model: ControllerModel, section: ActivitySection, speakers: String? = nil, memories: String? = nil) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = ActivityWindow(model: model)
        view._section = State(initialValue: section)
        if let speakers, let sub = SpeakerSubview(rawValue: speakers) { view._speakerSubview = State(initialValue: sub) }
        if let memories, let sub = MemoriesSubview(rawValue: memories) { view._memoriesSubview = State(initialValue: sub) }
        return view
    }

    /// Activity Today (plan v2) offscreen fixture: the production window with a filled Today store and Work journal, and no
    /// live loads (Tests/ActivityTodayRender.swift).
    static func todayFixture(model: ControllerModel, store: TodayHomeStore, handoff: WorkHandoffStore,
                             loads: [ActivityHome.Source: ActivityHome.SourceState] = [.sessions: .answered, .voices: .answered, .memories: .answered, .work: .answered],
                             prep: TodayPrep.Panels? = nil) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = ActivityWindow(model: model)
        view._today = StateObject(wrappedValue: store)
        view._handoffStore = StateObject(wrappedValue: handoff)
        view._homeLoads = State(initialValue: loads)
        if let prep { view._todayPrep = State(initialValue: prep) }
        return view
    }

    /// The command center open over the Today frame, on a fixture (Tests/CommandCenterRender.swift): no live loads.
    static func commandCenterFixture(model: ControllerModel, store: TodayHomeStore, handoff: WorkHandoffStore, fixture: CommandCenterFixture,
                                     section: ActivitySection? = nil, settings: Bool = false, open: Bool = true,
                                     loads: [ActivityHome.Source: ActivityHome.SourceState] = [.sessions: .answered, .voices: .answered, .memories: .answered, .work: .answered]) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = todayFixture(model: model, store: store, handoff: handoff, loads: loads)
        view.commandFixture = fixture
        view._commandOpen = State(initialValue: open)
        view._section = State(initialValue: section)
        view._showingSettings = State(initialValue: settings)
        return view
    }

    /// Reply in the message reader (D4): one message open in Messages, on a fixture (Tests/MessageReplyRender.swift).
    static func messageFixture(model: ControllerModel, handoff: WorkHandoffStore, turnID: String) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = ActivityWindow(model: model)
        view._handoffStore = StateObject(wrappedValue: handoff)
        view._section = State(initialValue: .messages)
        view._selectedTurnID = State(initialValue: turnID)
        return view
    }

    /// Anand parity renders (D4, Tests/AnandParityRender.swift): a section, the message open in it and a recorded path, so the
    /// trail row draws as it does after real jumps.
    static func pathFixture(model: ControllerModel, section: ActivitySection, turnID: String? = nil, backPath: [ActivityBackStep]) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = ActivityWindow(model: model)
        view._section = State(initialValue: section)
        view._selectedTurnID = State(initialValue: turnID)
        view._backPath = State(initialValue: backPath)
        return view
    }

    /// 0.5.393 Meetings scroll (D4, Tests/MeetingsScrollCheck.swift): Work with "Review a meeting" open, as its button opens it.
    static func workMeetingPickerFixture(model: ControllerModel) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = ActivityWindow(model: model)
        view._section = State(initialValue: .work)
        let state = WorkWorkspaceState()
        state.meetingPicker = true
        view._workWorkspaceState = StateObject(wrappedValue: state)
        return view
    }

    /// Full Activity shell for the offscreen settings regression fixture.
    static func settingsFixture(model: ControllerModel) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = ActivityWindow(model: model)
        view._showingSettings = State(initialValue: true)
        return view
    }

    /// 0.5.247: the app's window, on the app's Work journal, which the tracker keeps current while this window is closed.
    static func live(model: ControllerModel) -> ActivityWindow {
        var view = ActivityWindow(model: model)
        if let store = model.workHandoffStore { view._handoffStore = StateObject(wrappedValue: store) }
        return view
    }

    /// Uses the actual app shell; other sections are visible but cannot load live data.
    static func workPreview(model: ControllerModel) -> ActivityWindow {
        var view = ActivityWindow(model: model, isolatedWorkPreview: true)
        view._section = State(initialValue: .work)
        let store = WorkHandoffStore(isolated: true)
        store.selectedWorkID = ProcessInfo.processInfo.environment["COS_WORK_SESSION_HUB_PREVIEW"] == "1" ? nil : "task:Website:sample-task-website"
        view._handoffStore = StateObject(wrappedValue: store)
        view._reviewStore = StateObject(wrappedValue: WorkWorkspaceProjection.previewReviewStore())
        return view
    }

    /// Explicit connected candidate. Its caller enables only foreground Activity loads.
    static func workConnectedTest(model: ControllerModel) -> ActivityWindow {
        var view = ActivityWindow(model: model)
        view._section = State(initialValue: .work)
        return view
    }

    /// Offscreen regression harness: the production Activity tree with an open draft.
    static func taskEditorFixture(model: ControllerModel, state: WorkTaskEditorState) -> ActivityWindow {
        precondition(!model.backgroundWorkEnabled)
        var view = ActivityWindow(model: model)
        view._section = State(initialValue: .work)
        view._taskDetail = State(initialValue: state)
        view._handoffStore = StateObject(wrappedValue: WorkHandoffStore(transport: { _, _ in
            HelperResponse(ok: true, message: "Fixture", details: ["sessions": .array([])])
        }))
        view._reviewStore = StateObject(wrappedValue: WorkReviewStore(transport: { _, _ in
            HelperResponse(ok: true, message: "Fixture", details: ["reviews": .array([])])
        }))
        return view
    }

    static func allowsLiveSectionLoads(isolatedWorkPreview: Bool, backgroundWorkEnabled: Bool) -> Bool {
        !isolatedWorkPreview && backgroundWorkEnabled
    }

    static func workSubviewForLaunch(_ requested: ActivitySection, current: ActivityWorkSubview) -> ActivityWorkSubview {
        requested == .tasks ? .tasks : current
    }

    private var selectedTurn: GlassesTurn? {
        guard let selectedTurnID else { return nil }
        return model.recentMessages.first { $0.id == selectedTurnID }
    }

    private var selectedVoice: VoiceDirectoryPerson? {
        guard let selectedVoiceName else { return nil }
        return model.voiceDirectory.first { $0.name == selectedVoiceName }
    }

    private var visibleVoices: [VoiceDirectoryPerson] {
        let needle = voiceSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = needle.isEmpty
            ? model.voiceDirectory
            : model.voiceDirectory.filter { person in
                person.name.lowercased().contains(needle)
                    || person.sources.keys.contains { $0.lowercased().contains(needle) }
            }
        return filtered.sorted { a, b in
            switch voiceSort {
            case .attention:
                if a.needsAttention != b.needsAttention { return a.needsAttention && !b.needsAttention }
                if a.reviewMeetingCount != b.reviewMeetingCount { return a.reviewMeetingCount > b.reviewMeetingCount }
                if a.meetingCount != b.meetingCount { return a.meetingCount > b.meetingCount }
            case .recent:
                if (a.lastSeen ?? "") != (b.lastSeen ?? "") { return (a.lastSeen ?? "") > (b.lastSeen ?? "") }
            case .meetings:
                if a.meetingCount != b.meetingCount { return a.meetingCount > b.meetingCount }
            case .samples:
                if a.embeddings != b.embeddings { return a.embeddings > b.embeddings }
            case .confidence:
                // Weakest profile first among voices with enough scored speech to judge; a thin
                // basis sorts after them and a voice never matched goes last, since one segment
                // swings a share from 0 to 100 (QA 2026-09-13, live data).
                let ra = confidenceRank(a), rb = confidenceRank(b)
                if ra.tier != rb.tier { return ra.tier < rb.tier }
                if let x = ra.share, let y = rb.share, x != y { return x < y }
                if a.observedMatchSegments != b.observedMatchSegments { return a.observedMatchSegments > b.observedMatchSegments }
            case .name:
                break
            }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private var hasDetail: Bool {
        switch section {
        case .messages:
            model.selectedMediaPreview != nil || selectedTurnID != nil
                || selectedArchiveDate != nil || selectedArchiveChat != nil
                || model.dropItChatRouteActive || model.dropItHistoryRouteActive
        case .speakers: selectedVoiceName != nil || selectedSpeakerSessionID != nil
        case .meetings:
            selectedLibraryRecordID != nil || model.meetingImportRouteActive || model.meetingSuggestionsRouteActive
                || model.liveTranscriptRouteActive || model.dictionaryRouteActive || model.dictationHistoryRouteActive
        case .memories: selectedContextID != nil || selectedLearningID != nil || selectedGraphEntityID != nil || model.cueReviewRouteActive
        case .threads: selectedContextID != nil
        case .sessions: selectedSessionID != nil
        case .tasks: taskDetail != nil
        case .work: !isolatedWorkPreview && workSubview == .tasks && taskDetail != nil
        case .dictation: model.dictionaryRouteActive || model.dictationHistoryRouteActive || model.dictationSettingsRouteActive
        case nil: false
        }
    }

    private var canGoBack: Bool { showingSettings || section != nil || hasDetail }

    // MARK: Back by path (Anand parity item 1, 2026-11-12, as Control Web 7.0.30)

    /// Where the window is now, for Back by path (ActivityBackPath in Models.swift).
    private var currentPlace: ActivityPlace {
        var place = ActivityPlace(section: section?.rawValue, turnID: selectedTurnID, archiveDate: selectedArchiveDate,
                                  speakerSessionID: selectedSpeakerSessionID, voiceName: selectedVoiceName,
                                  libraryRecordID: selectedLibraryRecordID, sessionID: selectedSessionID)
        // Q1 FIX 2: an open detail the path does not track makes this place differ from the list a jump arrived at.
        place.detail = hasDetail && place.item == nil
        return place
    }

    /// The step Back takes now, when it goes back along the path instead of the section's parent chain. Never in the isolated
    /// Work preview, nor for a meeting opened from Work or a speaker review (those return to it already).
    private var backStep: ActivityBackStep? {
        guard !showingSettings, !isolatedWorkPreview, !showingLinkedSession, !meetingReturnToWork, meetingReturnSpeakerSessionID == nil else { return nil }
        return ActivityBackPath.step(backPath, current: currentPlace, hasDetail: hasDetail)
    }

    /// Where Back goes after a recorded jump, for help and VoiceOver; nil keeps "Back". The visible text stays "Back" on the Mac:
    /// the trail beside it says where (Miles's pick B, lead 10:54).
    private var backWord: String? {
        backStep.map { step in
            ActivityBackPath.word(step, titles: { ActivitySection(rawValue: $0)?.title }, home: todayEnabled && !isolatedWorkPreview ? "Today" : "Home")
        }
    }

    /// The Back button's help and VoiceOver label: "Back to <where>" after a recorded jump.
    /// Help and VoiceOver for Back, as the web (Q1 FIX 3): "Back to <where>", by the recorded jump, else the parent (the
    /// section's list from a detail, the home from a list); "Back" only where there is nowhere to go.
    private var backLabel: String {
        if let word = backWord { return "Back to " + word }
        let home = todayEnabled && !isolatedWorkPreview ? "Today" : "Home"
        if showingSettings { return "Back to " + (section?.title ?? home) }
        if hasDetail, let section { return "Back to " + section.title }
        if section != nil { return "Back to " + home }
        return "Back"
    }

    /// A pick from the sidebar, the home's cards, Home or a number shortcut: a fresh path (lead 2026-11-12).
    private func pickSection(_ item: ActivitySection?) {
        backPath = []
        // Already there: nothing will move, so no pick is left waiting to clear a later Back.
        let target = ActivityPlace(section: item?.rawValue)
        backPick = currentPlace == target ? nil : target
        let before = currentPlace
        if let item { select(item) } else { goHome() }
        // Q1 lower: select and goHome return early with a task detail open; nothing moved, so the pick must not wait to clear a
        // later real path.
        if currentPlace == before { backPick = nil }
    }

    /// Back along the path: the section it came from, and the item that was open there when it reopens by its ID.
    private func returnTo(_ place: ActivityPlace) {
        clearDetail()
        let target = place.section.flatMap(ActivitySection.init(rawValue:))
        withOptionalAnimation { section = target }
        guard let target else { return }
        switch target {
        case .messages:
            if let id = place.turnID { selectedTurnID = id }
            else if let day = place.archiveDate { openArchiveDay(day) }
        case .speakers:
            if let id = place.speakerSessionID {
                selectedSpeakerSessionID = id
                if model.openReview?.sessionId != id { model.openSpeakerReview(sessionId: id) }
            } else if let name = place.voiceName {
                selectedVoiceName = name
            }
        case .meetings:
            if let id = place.libraryRecordID, let row = model.libraryMeetings.first(where: { $0.id == id }) {
                selectedLibraryRecordID = id
                model.openLibraryMeeting(row)
            }
        case .sessions:
            if let id = place.sessionID, let row = model.claudeSessions.first(where: { $0.id == id }) {
                selectedSessionID = id
                model.openClaudeSession(row)
            }
        default:
            break
        }
        Task { await load(target) }
    }

    private var activityFrame: some View {
        VStack(spacing: 0) {
            navigationBar
            if connectedWorkTest {
                HStack(spacing: 8) {
                    Image(systemName: "network")
                    Text("Connected Work candidate").font(COSType.body(11.5, weight: .semibold))
                    Text("Real tasks and sessions. Sending uses the selected agent’s existing permissions.")
                        .font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 18).padding(.vertical, 8).background(COSPalette.raised)
            }
            lensRail
            Divider()
            activityContent(today: nil, width: 0, now: Date())
            // 0.5.222 — THE TOOLBAR STAYS PUT. The content region takes exactly the space
            // left under the navigation bar and the lens rail (minWidth and minHeight 0),
            // aligned to the top, and clips what does not fit. A pane that cannot shrink
            // otherwise made the column taller than the window, and the window centered the
            // overflow: Home, Back and the breadcrumbs slid off the top (Add a voice,
            // 2026-08-26 and again 2026-09-13).
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
    }

    /// The window's content region, shared by the classic frame and the Today frame (whose rail sits beside it). `today`:
    /// the Today home's frame when that home is on.
    @ViewBuilder
    private func activityContent(today: TodayHome.Frame?, width: CGFloat, now: Date) -> some View {
          VStack(spacing: 0) {
            // 0.5.371: a deep link from the COS chat leaves the way back on the pane it opened.
            if let line = dropItCameBack, !showingSettings, !(section == .messages && model.dropItChatRouteActive) {
                DropItCameBackStrip(line: line, back: dropItBackToChat)
            }
            Group {
                if showingSettings {
                    // The hub takes the whole region (its own sidebar and On this page); the classic panel keeps its 780.
                    ControlPanel(model: model, openActivity: { destination in
                        if let destination { select(destination) } else { goHome() }
                    }, hostedInWindow: true, hostedInActivity: true, hub: settingsHubHost)
                        .frame(maxWidth: classicSettings ? 780 : .infinity, maxHeight: .infinity)
                        // 0.5.402 (option B): every way out of Settings unmounts this panel (Back, Home, another section, the window
                        // closing), and that is when a look chosen in it is drawn.
                        .onDisappear { COSLook.applyChosen() }
                } else if section == .sessions && (isolatedWorkPreview || showingLinkedSession) {
                    WorkSessionsView(store: handoffStore, isPreview: isolatedWorkPreview, onOpenWork: openHandoffWork, onOpenFullSession: openFullHandoffSession)
                } else if isolatedWorkPreview, let selected = section, selected != .work, !(selected == .meetings && selectedLibraryRecordID != nil) {
                    previewOnlySection(selected)
                // 0.5.371: the pinned COS chat and its History, each on its own flag (openDropItChat / openDropItHistory write them).
                } else if section == .messages, model.dropItHistoryRouteActive {
                    DropItHistoryPane(store: model.dropIt, onBack: { model.closeDropItHistory() }, onOpen: dropItOpenDrop)
                } else if section == .messages, model.dropItChatRouteActive {
                    DropItChatPane(store: model.dropIt, prep: model.meetingPrep, hooks: dropItHooks, onAllMessages: {
                        closeMeetingPrepRoute()
                        model.closeDropItChat()
                    },
                                   onHistory: { model.openDropItHistory() }, onOpen: dropItOpen,
                                   // 0.5.401 (typing lag): the chat's rows read `now` only for day labels (Today, Yesterday, a
                                   // weekday), so it gets the start of the day, not this tick's second, and the 30-second frame
                                   // clock no longer hands it a new value. Past midnight the next tick gives it the new day.
                                   now: Calendar.current.startOfDay(for: now))
                } else if section == .messages, let preview = model.selectedMediaPreview {
                    mediaDetail(preview)
                } else if section == .messages, let selectedTurn {
                    messageDetail(selectedTurn)
                } else if section == .messages,
                          let date = selectedArchiveDate, let chat = selectedArchiveChat {
                    archiveChatDetail(date: date, index: chat)
                } else if section == .messages, let date = selectedArchiveDate {
                    archiveDayDetail(date: date)
                } else if section == .speakers, let selectedVoice {
                    voiceDirectoryDetail(selectedVoice)
                } else if section == .speakers, selectedSpeakerSessionID != nil {
                    if model.reviewRouteActive {
                        SpeakerReviewPane(
                            model: model,
                            showsBackButton: false,
                            onNextUnnamed: openNextUnnamedReview,
                            nextUnnamedAvailable: nextUnnamedReview != nil,
                            onOpenMeeting: openMeetingFromSpeakers,
                            onLinkTask: workConnectionsEnabled && !isolatedWorkPreview ? { openMeetingFromSpeakers(linkTask: true) } : nil,
                            onOpenWork: meetingWorkOpenAction
                        )
                        .task(id: model.openReview?.recordId) {
                            if workConnectionsEnabled && !isolatedWorkPreview { await model.loadWorkTasks(force: true) }
                        }
                    } else {
                        centeredProgress("Loading meeting…")
                    }
                // 0.5.327: Cues to rate and Rated cues, on their own flag (written by openCueReview and closeCueReview).
                } else if section == .memories, model.cueReviewRouteActive {
                    CueReviewPane(model: model, store: model.meetingAsk.cueVerdicts, openMemories: openMemoriesView)
                } else if section == .memories, selectedLearningID != nil {
                    if model.learningRouteActive {
                        LearningDetailPane(
                            model: model,
                            showsBackButton: false,
                            onOpenSource: openLearningSource,
                            onExploreInGraph: exploreInGraph
                        )
                    } else {
                        centeredProgress("Loading lesson…")
                    }
                } else if section == .memories, selectedGraphEntityID != nil {
                    if model.graphRouteActive {
                        GraphEntityPane(model: model, showsBackButton: false, onOpenMemory: openMemoryFromGraph)
                    } else {
                        centeredProgress("Loading entity…")
                    }
                } else if (section == .memories || section == .threads), selectedContextID != nil {
                    if model.contextRouteActive {
                        ContextDetailPane(model: model, showsBackButton: false)
                    } else {
                        centeredProgress("Loading record…")
                    }
                } else if section == .meetings, selectedLibraryRecordID != nil {
                    if model.libraryRouteActive {
                        connectedMeetingDetailSurface
                    } else {
                        centeredProgress("Loading meeting…")
                    }
                // 6.47.0 — each of these is mounted on its OWN flag, which its own
                // opener writes. Placed after the detail so a meeting a person
                // actually opened wins; the model openers close the detail first,
                // so the two can never both be true.
                // 0.5.278: the live transcript, on its own flag (written by openLiveTranscript and closeLiveTranscript).
                } else if section == .meetings, model.liveTranscriptRouteActive {
                    LiveTranscriptPane(model: model)
                } else if section == .meetings, model.meetingImportRouteActive {
                    MeetingImportPane(model: model)
                } else if section == .meetings, model.meetingSuggestionsRouteActive {
                    MeetingSuggestionsPane(model: model)
                // 0.5.309: the Dictionary pane (mock 07), on its own flag, written by openDictionary and closeDictionary.
                } else if section == .meetings, model.dictionaryRouteActive {
                    TranscriptionDictionaryPane(model: model)
                // 0.5.312: Dictation history, on its own flag, written by openDictationHistory and closeDictationHistory.
                } else if section == .meetings, model.dictationHistoryRouteActive {
                    DictationHistoryPane(model: model)
                // 0.5.318: the same two panes from the Dictation tab, on the same flags.
                } else if section == .dictation, model.dictionaryRouteActive {
                    TranscriptionDictionaryPane(model: model)
                } else if section == .dictation, model.dictationHistoryRouteActive {
                    DictationHistoryPane(model: model)
                // 0.5.330: Dictation settings in the tab, on its own flag (openDictationSettings / closeDictationSettings).
                } else if section == .dictation, model.dictationSettingsRouteActive {
                    DictationSettingsPane(model: model)
                } else if section == .sessions, selectedSessionID != nil {
                    if model.claudeSessionRouteActive {
                        VStack(spacing: 0) {
                            // 0.5.241: a session Work started names its Work item however it was opened.
                            let workReceipt = workConnectionsEnabled
                                ? selectedSessionID.flatMap { WorkHandoffStore.latestReceipt(forSession: $0, in: handoffStore.receipts) }
                                : nil
                            if workReceipt == nil, let workID = handoffStore.selectedWorkID,
                               handoffStore.selectedSessionID == selectedSessionID {
                                Button("Back to linked work") { model.closeClaudeSession(); openHandoffWork(workID) }
                                    .buttonStyle(COSQuietButtonStyle()).padding(10)
                            }
                            if workConnectionsEnabled, workReceipt == nil, let sessionID = selectedSessionID {
                                if let link = handoffStore.confirmedSessionCards[sessionID] {
                                    Button("Linked to \(link.title)") { model.closeClaudeSession(); openHandoffWork(link.workID) }.buttonStyle(COSQuietButtonStyle()).padding(10)
                                } else if let row = model.openClaudeRow,
                                          let task = WorkSessionCardSuggestion.best(title: row.title, summary: row.discussionSummary, tasks: model.workTasks) {
                                    HStack {
                                        Text("This looks like: " + task.text).font(COSType.body(12)).lineLimit(2)
                                        Button("Link to card") { _ = handoffStore.confirmSessionCard(sessionID: sessionID, source: WorkSource.taskSnapshot(task)) }
                                    }.padding(10)
                                }
                            }
                            ClaudeSessionDetailPane(model: model, workReceipt: workReceipt,
                                                    onOpenWork: { id in model.closeClaudeSession(); openHandoffWork(id) },
                                                    host: openSessionHost)
                                .task { if workConnectionsEnabled { await model.loadWorkTasks() } }
                        }
                    } else {
                        centeredProgress("Loading session…")
                    }
                } else if let section {
                    sectionList(section)
                } else if let today {
                    todayHomeView(today, width: width, now: now)
                } else {
                    activityHome
                }
            }
            .overlay {
                if section == .messages, !showingSettings, !isolatedWorkPreview, !model.dropItChatRouteActive {
                    DetachedMeetingPrepPane(store: model.meetingPrep, ordinary: model.dropIt, wireAsk: wireDropItComposer,
                                            showDrafts: $showDetachedPrepDrafts)
                }
            }
          }
    }

    /// Settings opened as the hub, which brings its own sidebar in place of the Today rail and its own back control.
    private var settingsHubShowing: Bool { showingSettings && !classicSettings }

    /// What the hub's "‹" says and does: back to the tab Settings was opened over, or to Today (Home in the classic frame).
    private var settingsHubHost: SettingsHubHost {
        // The classic frame keeps its toolbar, whose Back already has ⌘←; the Today frame hides it, so the hub's ‹ has it.
        SettingsHubHost(backTitle: section?.title ?? (todayEnabled && !isolatedWorkPreview ? "Today" : "Home"),
                        back: { showingSettings = false }, backShortcut: todayEnabled && !isolatedWorkPreview)
    }

    @ViewBuilder
    private var rootFrame: some View {
        if todayEnabled && !isolatedWorkPreview { todayFrameView } else { activityFrame }
    }

    var body: some View {
        let _ = WorkBoardMetrics.countActivityBody()
        rootFrame
        .frame(minWidth: 760, minHeight: 560)
        .font(COSType.body(13))
        .background(COSPalette.panel)
        // 0.5.251: GOTCOS progress, disclosure and tint for every control in the window.
        .cosControlTheme()
        .sheet(item: $askWorkPlanRequest) { request in
            AskWorkPlanSheet(model: model, handoff: handoffStore, request: request, onOpenWork: { id in
                openHandoffWork(id)
                dropItCameBack = DropIt.cameBackCard
            })
        }
        .sheet(item: $meetingTaskLink) { meeting in
            MeetingTaskLinkSheet(model: model, meeting: meeting, onOpenWork: openConnectedWork, initiallyCreating: meetingTaskCreate)
        }
        .task {
            if connectedWorkTest {
                await model.refresh(quiet: true)
                await load(.work)
            } else {
                await loadOverviewIfNeeded()
            }
        }
        .task(id: speakerPeekKey) { await peekMeetingsIfNeeded() }
        // 0.5.278: the live meeting the pane shows was saved: open the saved meeting in place, where the live one was.
        .onChange(of: model.liveTranscriptHandoff?.id) { _, id in
            guard id != nil, let selection = model.acceptLiveTranscriptHandoff() else { return }
            meetingReturnWorkID = selection.returnWorkID
            meetingReturnToWork = selection.returnToWork
            meetingReturnSpeakerSessionID = selection.returnSpeakerSessionID
            meetingWorkLoaded = selection.workLoaded
            selectedLibraryRecordID = selection.recordID
        }
        .onChange(of: model.meetingAskOpenMemory) { _, record in
            guard let record else { return }
            model.meetingAskOpenMemory = nil
            section = .memories
            openMemoryFromGraph(record)
        }
        .onChange(of: model.meetingAskOpenRecordID) { _, id in
            guard let id, let row = model.libraryMeetings.first(where: { $0.recordId == id }) else { return }
            model.meetingAskOpenRecordID = nil
            selectedLibraryRecordID = row.id
            section = .meetings
            model.openLibraryMeeting(row)
        }
        .alert("COS Control", isPresented: Binding(
            // While the command center is open its result line says this, in place, and the field keeps its focus.
            get: { model.error != nil && !commandOpen },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        // Inline, like the task detail: the Tests/run.sh overlay guard forbids sheet
        // presentations in this view tree, and a refresh underneath cannot dismiss it.
        .overlay {
            if heldNamingOverlayOpen {
                ZStack {
                    Color.black.opacity(0.16).ignoresSafeArea()
                        .onTapGesture { if !model.addVoiceBusy { closeHeldNamingOverlay() } }
                    Group {
                        if model.heldNamingShowReview {
                            HeldNamingReviewSheet(model: model)
                        } else if heldNamingResultOpen {
                            HeldNamingResultSheet(model: model, onClose: { heldNamingResultOpen = false })
                        } else {
                            HeldNamingHistorySheet(model: model, onClose: { heldNamingHistoryOpen = false })
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(COSPalette.panel))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(COSPalette.line, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(24)
                }
            }
        }
        .overlay { taskEditorOverlay }
        .cosConfirm(
            "Restore this naming’s previous labels?",
            isPresented: Binding(get: { heldNamingUndoHandle != nil }, set: { if !$0 { heldNamingUndoHandle = nil } }),
            message: "Later naming is protected. Voice samples stay enrolled; deleted audio stays deleted.",
            actions: [
                // cosConfirm clears the binding before it runs an action, so the handle is
                // captured when the actions are built, not read afterwards.
                .destructive("Undo labels") { [handle = heldNamingUndoHandle] in
                    if let handle { Task { await model.undoHeldNaming(handle) } }
                },
                .cancel("Keep labels"),
            ]
        )
        .background(ActivityEscapeHandler(onEscape: handleActivityEscape).frame(width: 0, height: 0))
        .onExitCommand { if !handleActivityEscape() { goBack() } }
        // Back by path: every change of section is a step, unless Back made it.
        .onChange(of: currentPlace) { old, new in
            let recorded = ActivityBackPath.record(backPath, old: old, new: new, goingBack: backMoving, pick: backPick)
            backPath = recorded.path
            backPick = recorded.pick
            // Back's own move has landed (one change per move): the next change is a step again.
            backMoving = false
        }
        // 0.5.385: the Prep composer took a Start prep's words and files; that meeting's Today draft goes.
        .onReceive(model.meetingPrep.$carriedLaunch) { launch in if let launch { todayPrep.carried(launch: launch) } }
        .onAppear { applyLaunchSection() }
        .onChange(of: model.activityOpenSection) { _, _ in applyLaunchSection() }
        .onChange(of: model.activityOpenSettings) { _, _ in applyLaunchSection() }
        .onChange(of: model.activityOpenSessionID) { _, _ in applyLaunchSection() }
        .onChange(of: model.activityOpenWorkID) { _, _ in applyLaunchSection() }
    }

    private func applyLaunchSection() {
        // A Settings opener (SettingsOpener, the hub's route): Settings over whatever tab is showing, landing where
        // model.settingsHubTarget says.
        if model.activityOpenSettings {
            model.activityOpenSettings = false
            openActivitySettings()
            return
        }
        if isolatedWorkPreview {
            model.activityOpenSection = nil
            model.activityOpenSessionID = nil
            model.activityOpenWorkID = nil
            return
        }
        if let workID = model.activityOpenWorkID {
            model.activityOpenWorkID = nil
            model.activityOpenSection = nil
            openHandoffWork(workID)
            return
        }
        let sessionID = model.activityOpenSessionID
        let next = model.activityOpenSection
        if next == nil && sessionID == nil { return }
        model.activityOpenSection = nil
        model.activityOpenSessionID = nil
        let staged = sessionID.flatMap { model.petSession(id: $0) }
        let openRecording = model.activityOpenRecording
        model.activityOpenRecording = false
        let openDictionary = model.activityOpenDictionary
        model.activityOpenDictionary = false
        let openDictationHistory = model.activityOpenDictationHistory
        model.activityOpenDictationHistory = false
        let openDictationSettings = model.activityOpenDictationSettings
        model.activityOpenDictationSettings = false
        let openLiveTranscript = model.activityOpenLiveTranscriptID
        model.activityOpenLiveTranscriptID = nil
        if let next { select(next) }
        if let openLiveTranscript, section == .meetings { model.openLiveTranscript(openLiveTranscript) }
        if openRecording, section == .meetings { model.beginRecordingTranscriptShortcut() }
        if openDictionary, section == .meetings { model.openDictionary() }
        if openDictationHistory, section == .meetings { model.openDictationHistory() }
        if openDictionary, section == .dictation { model.openDictionary() }
        if openDictationHistory, section == .dictation { model.openDictationHistory() }
        if openDictationSettings, section == .dictation { model.openDictationSettings() }
        if let staged {
            selectedSessionID = staged.id
            model.openClaudeSession(staged)
        }
    }

    // MARK: - Navigation

    private var navigationBar: some View {
        HStack(spacing: 10) {
            COSLockupView(height: 12)
                // Adaptive, like the header lockup. COSPalette.ink is a fixed dark meant
                // for the brand tile; on the toolbar it renders black on espresso.
                .foregroundStyle(.primary)
            Button { pickSection(nil) } label: {
                Label("Home", systemImage: "house")
            }
            .buttonStyle(COSQuietButtonStyle())
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .help("Activity home")

            Button { goBack() } label: {
                Label("Back", systemImage: "chevron.left")
            }
            .buttonStyle(COSQuietButtonStyle())
            .disabled(!canGoBack)
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .help(backLabel)
            .accessibilityLabel(backLabel)

            if showingSettings {
                Text("COS Control › Settings").font(COSType.body(12, weight: .semibold))
            } else { breadcrumb }
            Spacer()
            Button(action: openActivitySettings) { Label("Settings", systemImage: "gearshape") }
                .buttonStyle(COSQuietButtonStyle())
                .accessibilityLabel("Open Activity settings")
                .disabled(isolatedWorkPreview)
            // Activity Today: the rail's footer says it (once, with the same reachability as the home).
            if !(todayEnabled && !isolatedWorkPreview) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isolatedWorkPreview ? COSPalette.gold : (model.status.running ? COSPalette.green : COSPalette.amber))
                    .frame(width: 7, height: 7)
                Text(isolatedWorkPreview ? "Isolated Work preview" : (model.status.running ? "Server connected" : "Server offline"))
                    .font(COSType.mono(10.5))
                    .foregroundStyle(.secondary)
            }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(COSPalette.card.opacity(0.72))
    }

    /// Miles's pick B (2026-11-12, the trail row): while Back would go along the recorded path, the bar shows the way here, each
    /// earlier place a link back to it and this page last; otherwise the location, as before.
    @ViewBuilder private var breadcrumb: some View {
        let trail = backStep == nil ? [] : ActivityBackPath.trail(backPath, current: currentPlace, hasDetail: hasDetail)
        if trail.isEmpty { locationCrumb } else {
            // One line, never wraps (as the web, 7.0.30): when it is too wide, steps leave from the middle; the first, the step
            // before this page and this page always stay.
            // One step leaves at a time, as the web's trailCut (Q1 FIX 3).
            ViewThatFits(in: .horizontal) {
                trailRow(trail, room: trail.count)
                trailRow(trail, room: 12)
                trailRow(trail, room: 11)
                trailRow(trail, room: 10)
                trailRow(trail, room: 9)
                trailRow(trail, room: 8)
                trailRow(trail, room: 7)
                trailRow(trail, room: 6)
                trailRow(trail, room: 5)
                trailRow(trail, room: 4)
            }
        }
    }

    private func trailRow(_ trail: [ActivityPlace], room: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(ActivityBackPath.shortened(trail.count, room: room).enumerated()), id: \.offset) { position, index in
                if position > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                if let index, index == trail.count - 1 {
                    Text(trailWord(trail[index])).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                } else if let index {
                    let word = trailWord(trail[index])
                    Button(word) { goBackAlongPath(to: index) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .underline()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help("Back to " + word)
                        .accessibilityLabel("Back to " + word)
                } else {
                    Text("…").font(.system(size: 11)).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("How you got here")
        // Steps left out of the line stay readable by VoiceOver (the web's rule), in order.
        .accessibilityValue(trail.map(trailWord).joined(separator: ", "))
    }

    /// A place's word in the trail, by kind, as server 7.0.30 names them (W1, COORD 13:40): a pane's list by its title, a
    /// meeting "Meeting", a session "Session", the Speakers review "Naming voices", a message "Message #N", a day its raw date;
    /// this page the same way, in bold.
    private func trailWord(_ place: ActivityPlace) -> String {
        let target = place.section.flatMap(ActivitySection.init(rawValue:))
        guard let target else { return todayEnabled && !isolatedWorkPreview ? "Today" : "Home" }
        if let id = place.turnID { return model.recentMessages.first { $0.id == id }?.no.map { "Message #\($0)" } ?? "Message" }
        // A day by its raw date, as the web's crumb (messages.js:527; Q1 FIX 3 reverted c6f93c9's "Nov 10").
        if let day = place.archiveDate { return day }
        if let name = place.voiceName { return name }
        if place.speakerSessionID != nil { return "Naming voices" }
        if place.libraryRecordID != nil { return "Meeting" }
        if place.sessionID != nil { return "Session" }
        return target.title
    }

    /// A link in the trail: back to that place, dropping the steps after it.
    private func goBackAlongPath(to index: Int) {
        guard backPath.indices.contains(index) else { return }
        let place = backPath[index].from
        let placeBefore = currentPlace
        backMoving = true
        backPath = Array(backPath.prefix(index))
        returnTo(place)
        if currentPlace == placeBefore { backMoving = false }
    }

    private var locationCrumb: some View {
        HStack(spacing: 6) {
            Text("COS Control")
                .font(COSType.body(11, weight: .semibold))
            if let section {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(section.title)
                    .font(.system(size: 11, weight: hasDetail ? .regular : .semibold))
                    .foregroundStyle(hasDetail ? .secondary : .primary)
                if section == .work, !isolatedWorkPreview {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                    Text(workSubview.title).font(COSType.body(11, weight: .semibold))
                }
            }
            if let detailTitle {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(detailTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
    }

    private var detailTitle: String? {
        if section == .messages, let preview = model.selectedMediaPreview {
            return preview.attachment.displayLabel
        }
        if section == .messages, let turn = selectedTurn {
            return turn.no.map { "Message #\($0)" } ?? "Message"
        }
        if section == .messages, let date = selectedArchiveDate {
            guard let chat = selectedArchiveChat else { return date }
            return "\(date) · chat \(chat + 1)"
        }
        if section == .speakers, selectedVoiceName != nil { return selectedVoiceName }
        if section == .speakers, selectedSpeakerSessionID != nil {
            if let review = model.openReview, review.sessionId == selectedSpeakerSessionID { return review.title }
            if model.reviewLoading { return "Loading meeting" }
        }
        if section == .meetings, selectedLibraryRecordID != nil {
            if let row = model.openLibraryRow, row.id == selectedLibraryRecordID { return row.title }
            if model.libraryDetailLoading { return "Loading meeting" }
        }
        if section == .sessions, selectedSessionID != nil {
            if let detail = model.claudeSessionDetail { return detail.title }
            if let row = model.openClaudeRow, row.id == selectedSessionID { return row.title }
            if model.claudeSessionDetailLoading { return "Loading session" }
        }
        if section == .memories, selectedLearningID != nil {
            if let lesson = model.learningDetail, lesson.id == selectedLearningID { return lesson.title }
            if model.learningDetailLoading { return "Loading lesson" }
        }
        if section == .memories, selectedGraphEntityID != nil {
            if let entity = model.graphEntity, entity.id == selectedGraphEntityID { return "Knowledge · \(entity.id)" }
            if model.graphEntityLoading { return "Knowledge · loading entity" }
        }
        if section == .memories, memoriesSubview == .knowledge, selectedContextID == nil, selectedLearningID == nil {
            return "Knowledge"
        }
        if (section == .memories || section == .threads),
           selectedContextID != nil,
           let context = model.contextDetail,
           context.id == selectedContextID {
            return context.title
        }
        if (section == .memories || section == .threads), selectedContextID != nil, model.contextDetailLoading {
            return "Loading record"
        }
        return nil
    }

    /// The peer tabs form one continuous lens rail. Color identifies the data
    /// surface; position and label carry the navigation meaning.
    private var lensRail: some View {
        HStack(spacing: 6) {
            ForEach(Array(ActivitySection.allCases.enumerated()), id: \.element.id) { index, item in
                Button {
                    if reduceMotion { pickSection(item) }
                    else { withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { pickSection(item) } }
                } label: {
                    VStack(spacing: 7) {
                        HStack(spacing: 7) {
                            SectionGlyph(section: item)
                                .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                                .frame(width: 13, height: 13)
                            Text(item.title)
                            // 0.5.278: a meeting is recording (the server's count), unless the live transcript is off.
                            if item == .meetings, showLiveTranscript, model.liveTranscriptDot {
                                // 0.5.336: the dot, a level glyph and the elapsed time, in a view of its own (its clock and
                                // the Mac level redraw the badge only).
                                let badge = model.liveMeetingRailBadge
                                LiveRailBadge(start: badge.start, mac: badge.mac)
                            }
                        }
                        .font(COSType.body(11.5, weight: !showingSettings && section == item ? .semibold : .medium))
                        .foregroundStyle(!showingSettings && section == item ? .primary : .secondary)
                        // The indicator is ONE view that moves between tabs, not six that
                        // toggle. `matchedGeometryEffect` interpolates its frame across the
                        // change, so switching reads as travel rather than a hard cut.
                        ZStack {
                            Capsule().fill(Color.clear).frame(height: 3)
                            if !showingSettings && section == item {
                                Capsule()
                                    .fill(COSPalette.gold)
                                    .frame(height: 2.5)
                                    .matchedGeometryEffect(id: "railIndicator", in: railIndicator)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .accessibilityLabel("Open \(item.title)")
                .accessibilityValue(!showingSettings && section == item ? "Selected" : "Not selected")
                .accessibilityAddTraits(!showingSettings && section == item ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .background(COSPalette.card.opacity(0.50))
    }

    private func openActivitySettings() {
        // An opener's target is for this open only: when Settings does not open, a later manual open must not jump to
        // it (QA delta N2).
        guard !isolatedWorkPreview else { model.settingsHubTarget = nil; return }
        if taskDetail != nil { model.settingsHubTarget = nil; requestCloseTaskDetail(); return }
        showingSettings = true
    }

    private func select(_ requested: ActivitySection) {
        showingSettings = false
        dropItCameBack = nil
        dropItRouteRequest += 1
        if taskDetail != nil { requestCloseTaskDetail(); return }
        memoriesOpenView = nil
        if !isolatedWorkPreview { showingLinkedSession = false; historicalWorkID = nil }
        let next = ActivitySection.resolvedLaunch(requested, environment: ProcessInfo.processInfo.environment)
        guard ActivitySection.allCases.contains(next) else { return }
        if isolatedWorkPreview { withOptionalAnimation { section = next }; return }
        clearDetail()
        workSubview = Self.workSubviewForLaunch(requested, current: workSubview)
        withOptionalAnimation { section = next }
        // Opening a section is what clears its dot: the cursor moves to the
        // newest stamp the last signals call saw.
        model.markActivityOpened(next == .work && workSubview == .tasks ? .tasks : next)
        Task { await load(next) }
    }

    private func goHome() {
        showingSettings = false
        dropItCameBack = nil
        if !workWorkspaceState.startSending { workWorkspaceState.startItemID = nil } // A send being handed over keeps its overlay; it shows the result back in Work.
        if taskDetail != nil { requestCloseTaskDetail(); return }
        if isolatedWorkPreview { withOptionalAnimation { section = nil }; return }
        clearDetail()
        withOptionalAnimation { section = nil }
    }

    /// Escape reaches these window-owned routes before TextEditor/ScrollView can
    /// consume it. Other child panes retain their own cancellation semantics.
    private func handleActivityEscape() -> Bool {
        // ⌘K first: it floats over everything below. It undoes one thing at a time, then closes.
        if commandOpen {
            if commandKeys.escape?() != true { closeCommandCenter() }
            return true
        }
        if showingSettings {
            // The hub first: a search to clear, then an inline confirm to close. Then Escape leaves Settings.
            if model.settingsHubEscape?() == true { return true }
            showingSettings = false
            return true
        }
        // 0.5.366: an open title field on the live recording takes Escape first: it closes the field, not the live pane.
        if model.titleSteer.escape() { return true }
        // 0.5.385: an open Prep panel on Today's Next up closes first; its words stay.
        if section == nil, todayPrep.open != nil { todayPrep.close(); return true }
        // 0.5.244: Work's Start work overlay sits above everything in Work; Escape closes it first (not mid-send).
        if workWorkspaceState.startItemID != nil {
            if !workWorkspaceState.startSending { workWorkspaceState.startItemID = nil }
            return true
        }
        if heldNamingUndoHandle != nil { heldNamingUndoHandle = nil; return true }
        if taskDetail != nil { requestCloseTaskDetail(); return true }
        if heldNamingOverlayOpen {
            if !model.addVoiceBusy { closeHeldNamingOverlay() }
            return true
        }
        // 0.5.259: on the Work board, Escape clears an active search before it goes back anywhere.
        if section == .work, workWorkspaceState.escapeClearsSearch() { return true }
        if section == .sessions, showingLinkedSession { goBack(); return true }
        if section == .meetings, meetingReturnToWork { goBack(); return true }
        if section == .meetings, selectedLibraryRecordID != nil, meetingReturnSpeakerSessionID != nil { goBack(); return true }
        return false
    }

    private func goBack() {
        if showingSettings { showingSettings = false; return }
        // Back by path: Back's own moves are not steps, and a parent-chain move across sections (a linked session back to
        // Work) also drops the step it undid.
        let sectionBefore = section
        let placeBefore = currentPlace
        var tookStep = false
        backMoving = true
        defer {
            // Nothing moved: no change will arrive to clear the flag, so clear it here.
            if currentPlace == placeBefore { backMoving = false }
            if section != sectionBefore, !tookStep { backPath = ActivityBackPath.settle(backPath, before: sectionBefore?.rawValue, after: section?.rawValue) }
        }
        if let step = backStep {
            tookStep = true
            backPath.removeLast()
            returnTo(step.from)
            return
        }
        if !workWorkspaceState.startSending { workWorkspaceState.startItemID = nil } // A send being handed over keeps its overlay; it shows the result back in Work.
        // The linked receipt reader is a child of Work in both the integrated
        // candidate and production. Header Back and Escape keep that context.
        if section == .sessions, showingLinkedSession {
            if let workID = handoffStore.selectedWorkID ?? workWorkspaceState.selectedID {
                openConnectedWork(workID)
            } else {
                showingLinkedSession = false
                section = .work
            }
            return
        }
        if isolatedWorkPreview, section == .meetings, meetingReturnToWork {
            selectedLibraryRecordID = nil; model.closeLibraryDetail()
            returnFromMeetingToWork(); return
        }
        if isolatedWorkPreview { withOptionalAnimation { section = nil }; return }
        if (section == .tasks || (section == .work && workSubview == .tasks)), taskDetail != nil {
            requestCloseTaskDetail()
        } else if section == .work, workWorkspaceState.selectedID != nil || reviewStore.selectedMeeting != nil || workWorkspaceState.meetingPicker {
            workWorkspaceState.selectedID = nil; handoffStore.selectedWorkID = nil
            reviewStore.selectedMeeting = nil; workWorkspaceState.meetingPicker = false
        } else if section == .messages, !model.dropItHistoryRouteActive,
                  model.meetingPrep.isOpen || model.meetingPrep.launch != nil {
            closeMeetingPrepRoute()
        } else if section == .messages, showDetachedPrepDrafts {
            showDetachedPrepDrafts = false
        } else if section == .messages, model.dropItHistoryRouteActive {
            model.closeDropItHistory()
        } else if section == .messages, model.dropItChatRouteActive {
            model.closeDropItChat()
        } else if section == .messages, model.selectedMediaPreview != nil {
            model.closeMediaPreview()
        } else if section == .messages, selectedTurnID != nil {
            selectedTurnID = nil
        } else if section == .messages, selectedArchiveChat != nil {
            // One rung only: a chat's Back lands on its day, not the day list.
            selectedArchiveChat = nil
            model.closeArchiveChat()
        } else if section == .messages, selectedArchiveDate != nil {
            selectedArchiveDate = nil
            model.closeArchiveDay()
        } else if section == .speakers, selectedVoiceName != nil {
            selectedVoiceName = nil
        } else if section == .speakers, selectedSpeakerSessionID != nil {
            selectedSpeakerSessionID = nil
            model.closeSpeakerReview()
            if let parent = voiceParentName {
                selectedVoiceName = parent
                voiceParentName = nil
            }
            Task { await model.peekReviewableMeetings() }
        } else if section == .memories, model.cueReviewRouteActive {
            model.closeCueReview()
        } else if section == .memories, selectedLearningID != nil {
            selectedLearningID = nil
            model.closeLearningDetail()
        } else if section == .memories, selectedGraphEntityID != nil {
            selectedGraphEntityID = nil
            model.closeGraphEntity()
        } else if (section == .memories || section == .threads), selectedContextID != nil {
            selectedContextID = nil
            model.closeContextDetail()
        } else if section == .meetings, selectedLibraryRecordID != nil {
            selectedLibraryRecordID = nil
            model.closeLibraryDetail()
            if meetingReturnToWork { returnFromMeetingToWork() }
            else if let sessionId = meetingReturnSpeakerSessionID { returnFromMeetingToSpeakers(sessionId) }
        } else if section == .meetings, model.liveTranscriptRouteActive {
            model.closeLiveTranscript()
        } else if section == .meetings, model.meetingImportRouteActive {
            model.closeMeetingImport()
        } else if section == .meetings, model.meetingSuggestionsRouteActive {
            model.closeMeetingSuggestions()
        } else if section == .meetings, model.dictionaryRouteActive {
            model.closeDictionary()
        } else if section == .meetings, model.dictationHistoryRouteActive {
            model.closeDictationHistory()
        } else if section == .dictation, model.dictionaryRouteActive {
            model.closeDictionary()
        } else if section == .dictation, model.dictationHistoryRouteActive {
            model.closeDictationHistory()
        } else if section == .dictation, model.dictationSettingsRouteActive {
            model.closeDictationSettings()
        } else if section == .sessions, selectedSessionID != nil {
            selectedSessionID = nil
            model.closeClaudeSession()
        } else {
            withOptionalAnimation { section = nil }
        }
    }

    /// Open one archived day. The load is fired here, at the opener, so the pane
    /// never has to guess whether its data was requested.
    private func openArchiveDay(_ date: String) {
        selectedArchiveChat = nil
        model.closeArchiveChat()
        withOptionalAnimation { selectedArchiveDate = date }
        Task { await model.loadArchiveChats(date: date) }
    }

    private func openArchiveChat(date: String, index: Int) {
        withOptionalAnimation { selectedArchiveChat = index }
        Task { await model.loadArchiveMessages(date: date, index: index) }
    }

    private func clearDetail() {
        model.closeLiveTranscript()
        // A send being handed over keeps its overlay; it shows the result when you come back to Work.
        if !workWorkspaceState.startSending { workWorkspaceState.startItemID = nil }; workWorkspaceState.focusOverride = false
        guard !isolatedWorkPreview else { return }
        if taskDetail?.busy != true { closeTaskDetail() }
        model.closeMediaPreview()
        selectedTurnID = nil
        selectedArchiveDate = nil
        selectedArchiveChat = nil
        model.closeArchiveDay()
        model.closeArchiveChat()
        selectedVoiceName = nil
        voiceParentName = nil
        selectedSpeakerSessionID = nil
        selectedContextID = nil
        selectedLearningID = nil
        selectedGraphEntityID = nil
        selectedLibraryRecordID = nil
        meetingReturnWorkID = nil
        meetingReturnToWork = false
        meetingReturnSpeakerSessionID = nil
        selectedSessionID = nil
        model.closeSpeakerReview()
        model.closeContextDetail()
        model.closeLearningDetail()
        model.closeGraphEntity()
        model.closeLibraryDetail()
        model.closeClaudeSession()
        // 0.5.318: the Dictionary and history panes are reached from two tabs; a tab switch closes them like any detail.
        model.closeDictionary()
        model.closeDictationHistory()
        // 0.5.361: Dictation's settings are the third such pane. Left open, a later Open Dictation landed on Settings.
        model.closeDictationSettings()
        model.closeCueReview()
        // 0.5.371: the COS chat and History are Messages routes; a tab switch closes them like any detail.
        model.closeDropItChat()
        showDetachedPrepDrafts = false
    }

    /// From the cue review rail back to the Memories page, open on one of its own views ("review", "recent").
    private func openMemoriesView(_ view: String) {
        memoriesOpenView = view
        model.closeCueReview()
    }

    private func withOptionalAnimation(_ changes: () -> Void) {
        if reduceMotion { changes() }
        else { withAnimation(.easeOut(duration: 0.16), changes) }
    }

    // MARK: - Home

    private var activityHome: some View {
        ScrollView {
            // 0.5.259: one clock for the Needs you line, the cards and the desks, so a quiet session reads the same in all
            // three. It ticks each minute for the ages ("12 min").
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let now = timeline.date
                let seats = homeSeats(now: now)
                let desks = seats.map(ActivityHome.desks)
                let sources = homeNeedSources(desks: desks)
                let needs = ActivityHome.needs(sources)
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .center, spacing: 12) {
                        COSLockupView(height: 17)
                            // NOT COSPalette.ink: that is a fixed dark, correct on the brand
                            // tile and black-on-black on the espresso panel in dark mode.
                            .foregroundStyle(.primary)
                        Spacer()
                        // Settings and the setup guide are reachable from here too (menu bar only, icon hidden).
                        Button("Setup guide") { model.showSetupGuide?() }.buttonStyle(COSTextButtonStyle())
                        Button("Settings…", action: openActivitySettings).buttonStyle(COSTextButtonStyle())
                        COSGotcosCaption(size: 12)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Activity")
                            .font(COSType.display(28, weight: .medium))
                        Text("Views into the work your COS already holds.")
                            .font(COSType.display(13, italic: true))
                            .foregroundStyle(.secondary)
                    }
                    // Early users: Finish setup at the top of Activity too (it opens the setup guide window).
                    FinishSetupCard(model: model, provider: model.providerGuide, guide: model.setupGuide, permissions: model.permissionGuide) {
                        model.showSetupGuide?()
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                    needsYouLine(needs, states: homeSourceStates(desks: desks), now: now)
                    homeGrid(homeInputs(now: now, seats: seats), desks: desks, now: now)
                }
                .padding(28)
                // 0.5.259: wider than the 900 pt of before, so a card's lead line has room (the mock's home fills the
                // window); a very wide window still keeps the cards a readable width.
                .frame(maxWidth: 1120, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        // 0.5.259 (QA U-N9): with the pet off nothing else refreshes the sessions list, so a session that finished could
        // still read as quiet. While the home shows, read it once a minute; the task ends when the home goes.
        .task { await refreshHomeSessions() }
    }

    private func refreshHomeSessions() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            guard Self.allowsLiveSectionLoads(isolatedWorkPreview: isolatedWorkPreview, backgroundWorkEnabled: model.activityLoadsEnabled),
                  section == nil, !model.petEnabled else { continue }
            await model.loadClaudeSessions()
        }
    }

    /// 0.5.259 board 1: what waits on Miles. Sessions first, in full (three at most, then "+N sessions"); then the
    /// backlog as one short segment of counts (ActivityHome.parts). Next ⌘] opens the first item, then the next one each
    /// press (ActivityHome.nextTarget). ⌘] is also Speakers' Next to name;
    /// the two never both respond, because this line lives only on the home and the speaker review only on its own route
    /// of the same if/else chain (activityContent). Tests/activity-home-pins.py pins both.
    @ViewBuilder
    private func needsYouLine(_ needs: [ActivityHome.Need], states: [ActivityHome.Source: ActivityHome.SourceState], now: Date) -> some View {
        switch ActivityHome.line(needs, states: states) {
        case .hidden:
            EmptyView()
        case .quiet:
            Text(ActivityHome.quietLine)
                .font(COSType.body(12.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .overlay(alignment: .top) { needsRule }
                .overlay(alignment: .bottom) { needsRule }
        case .items:
            HStack(alignment: .center, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("Needs you")
                    Text(needs.count.formatted()).foregroundStyle(COSPalette.amber).monospacedDigit()
                }
                .font(COSType.display(15.5, weight: .medium))
                .fixedSize()
                // A session item starts with its dot, which is what separates it from the one before, also where a row
                // wraps. The backlog is one segment, so it never splits across rows.
                let parts = ActivityHome.parts(needs)
                NeedsFlowLayout(spacing: 18, lineSpacing: 7) {
                    ForEach(parts.shown) { need in
                        needRow(need, in: needs, single: parts.sessions.count == 1, now: now)
                            .layoutValue(key: NeedsFlowShrinks.self, value: true)
                    }
                    if parts.moreSessions > 0 {
                        Button { select(.sessions) } label: {
                            Text(ActivityHome.moreSessionsLabel(parts.moreSessions)).font(COSType.body(12.5)).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("Open Sessions")
                    }
                    if !parts.backlog.isEmpty {
                        backlogSegment(parts, in: needs)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    if let next = ActivityHome.nextTarget(needs, after: homeNextCursor) { openNeed(next, in: needs) }
                } label: {
                    HStack(spacing: 7) {
                        Text(ActivityHome.nextLabel(needs)).font(COSType.body(12, weight: .semibold))
                        Text("⌘]")
                            .font(COSType.mono(10))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(COSPalette.line, lineWidth: 1))
                    }
                    .foregroundStyle(COSPalette.accent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(COSPalette.gold.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(COSPalette.gold, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("]", modifiers: .command)
                .help("Open the first thing waiting on you (⌘]). Press again for the next.")
                .fixedSize()
            }
            .padding(.vertical, 11)
            .overlay(alignment: .top) { needsRule }
            .overlay(alignment: .bottom) { needsRule }
        }
    }

    private var needsRule: some View { Rectangle().fill(COSPalette.gold.opacity(0.28)).frame(height: 1) }

    /// One session item: a filled amber dot when it is a fact (need.isFact: it asked, or failed), an open one when it
    /// is only quiet ("may need you", never a fact). Click opens it the way Sessions does.
    /// `single`: the only session item, which shows what it asked; it has the line's room, and its title never gives
    /// way to that text.
    private func needRow(_ need: ActivityHome.Need, in needs: [ActivityHome.Need], single: Bool, now: Date) -> some View {
        Button { openNeed(need, in: needs) } label: {
            HStack(spacing: 6) {
                Group {
                    if need.isFact {
                        Circle().fill(COSPalette.amber)
                    } else {
                        Circle().strokeBorder(COSPalette.amber, lineWidth: 1.4)
                    }
                }
                .frame(width: 7, height: 7)
                if let desk = need.desk {
                    ActivityProviderMark(session: desk.session, size: 11).foregroundStyle(.secondary)
                }
                // What a session did ("asked you a question") is the fact; its title gives way first. With one session,
                // what it asked is the extra, so that text gives way and the title stays.
                Text(need.what)
                    .font(COSType.body(12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(single ? 1 : 0)
                if !need.why.isEmpty {
                    Text(need.why).font(COSType.body(12.5)).foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(single ? 0 : 1)
                }
                if let age = need.age(now: now) {
                    Text(age).font(COSType.mono(10.5)).foregroundStyle(.tertiary).fixedSize()
                }
            }
            .frame(maxWidth: single ? 560 : 360, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(need.desk.map { $0.help(now: now) } ?? [need.what, need.why].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    /// The backlog as one segment of counts: "Also · 1 voice to name · 3 memories · 7 work items" after session items,
    /// the counts alone when there are none (ActivityHome.backlogPieces). Each count opens its section; its help text
    /// says the rest.
    private func backlogSegment(_ parts: ActivityHome.LineParts, in needs: [ActivityHome.Need]) -> some View {
        HStack(spacing: 6) {
            ForEach(ActivityHome.backlogPieces(parts)) { piece in
                switch piece {
                case .also: Text(piece.text).foregroundStyle(.secondary)
                case .dot: Text(piece.text).foregroundStyle(.tertiary)
                case .count(let need):
                    Button { openNeed(need, in: needs) } label: {
                        Text(piece.text).foregroundStyle(.primary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help([need.what, need.why].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            }
        }
        .font(COSType.body(12.5))
        .lineLimit(1)
        .fixedSize()
    }

    /// Each item in its own section: a session as Sessions opens it, the newest meeting with voices to name in Speakers'
    /// review, Memories on To review, and Work on what needs attention. It becomes where Next ⌘] carries on from.
    private func openNeed(_ need: ActivityHome.Need, in needs: [ActivityHome.Need]) {
        homeNextCursor = ActivityHome.NextCursor(id: need.id, index: needs.firstIndex { $0.id == need.id } ?? 0)
        switch need.kind {
        case .asked, .maybe:
            if let desk = need.desk { openDesk(desk) }
        case .voices:
            select(.speakers)
            guard let meeting = need.meeting else { return }
            speakerSubview = .meetings
            voiceParentName = nil
            selectedSpeakerSessionID = meeting.sessionId
            model.openSpeakerReview(meeting)
        case .memories:
            select(.memories)
            memoriesSubview = .toReview
            memoriesOpenView = "review"
        case .work:
            select(.work)
            workWorkspaceState.query = ""
            workWorkspaceState.domain = nil
            workWorkspaceState.scope = .attention
            workWorkspaceState.focusOverride = true
        }
    }

    /// A desk, or a session item, opens its session the way a Sessions row does.
    private func openDesk(_ desk: ActivityHome.Desk) {
        select(.sessions)
        selectedSessionID = desk.openRow.id
        model.openClaudeSession(desk.openRow)
    }

    /// Four columns, two rows: the seven visible tiles (Work, or Tasks when Work is off) stay above the fold. Three columns
    /// would put Work on a third row at the minimum window height. 0.5.259: each row is as tall as its tallest card (a
    /// card's body now varies), and a tap on a card opens its tab while its desks take their own clicks (a Button card
    /// would swallow them). `desks` is nil until the session list has loaded.
    private func homeGrid(_ inputs: ActivityHome.CardInputs, desks: [ActivityHome.Desk]?, now: Date) -> some View {
        let tiles = Array(ActivitySection.allCases.enumerated())
        let rows = stride(from: 0, to: tiles.count, by: 4).map { Array(tiles[$0..<min($0 + 4, tiles.count)]) }
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(alignment: .top, spacing: 14) {
                    ForEach(rows[row], id: \.element.id) { index, item in
                        activityHomeCard(item, index: index, body: homeCardBody(item, inputs),
                                         desks: item == .sessions ? desks : nil, now: now)
                            .onTapGesture { pickSection(item) }
                            .accessibilityElement(children: .contain)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("Open \(item.title)")
                            .accessibilityAction { pickSection(item) }
                            // The description the card used to print, now its help text.
                            .help(item.summary)
                            // Plain and explicit. The earlier one-liner also cleared state for
                            // a tile that was no longer hovered, which races the enter event of
                            // the tile you just moved onto.
                            .onHover { inside in
                                if inside { hoveredSection = item }
                                else if hoveredSection == item { hoveredSection = nil }
                            }
                    }
                    ForEach(rows[row].count..<4, id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { painted = true }
    }

    /// One gateway tile.
    ///
    /// The accent bar this replaced was a `RoundedRectangle(cornerRadius: 2)` overlaid on a
    /// 16pt-radius card: a CSS `border-left` moved into SwiftUI without reconciling the
    /// geometry, so the card curved away and the bar stayed straight. Nothing sits on the
    /// edge now. The stipple is the card's paper — gotcos `.chapcard` 9pt gold dots, a
    /// child clipped by the tile — not a corner glyph sitting on espresso.
    ///
    /// 0.5.259: the card says what is true now (ActivityHome.card): a lead line, amber when it waits on Miles, at most two
    /// sub lines, and a quiet footer naming what the big number counts. The mono caps caption is gone (it read as an
    /// eyebrow kicker) and the description moved to the card's help text.
    private func activityHomeCard(_ item: ActivitySection, index: Int, body: ActivityHome.CardBody,
                                  desks: [ActivityHome.Desk]?, now: Date) -> some View {
        let hot = hoveredSection == item
        // anime.stagger(45) is just an index-scaled delay.
        let step = Double(index) * 0.045

        let glyph = SectionGlyph(section: item)
            .trim(from: 0, to: (reduceMotion || painted) ? 1 : 0)
            .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .foregroundStyle(hot ? COSPalette.gold : Color.secondary)
            .frame(width: 17, height: 17)
            .animation(reduceMotion ? nil
                       : .timingCurve(0.42, 0, 0.22, 1, duration: 0.60).delay(step + 0.14),
                       value: painted)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18).delay(hot ? 0.04 : 0),
                       value: hot)
        // One line, never a mid-word break: "Meetings" beside "2,346" rendered as
        // "Meeting / s" in the four-column grid (Miles, 2026-09-06). At the default
        // 920 pt window a tile row is about 168 pt and the pair needs about 160, so
        // the one-line layout wins; at the 760 pt minimum the row is about 133 pt,
        // and ViewThatFits drops the metric under the title instead of truncating.
        let title = Text(item.title)
            .font(COSType.body(14.5, weight: .semibold))
            .foregroundStyle(hot ? COSPalette.gold : Color.primary)
            .lineLimit(1)
            .fixedSize()
            .wipeIn(painted, delay: step + 0.33, reduceMotion: reduceMotion)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18).delay(hot ? 0.07 : 0),
                       value: hot)
        // No number until its source has loaded: never a placeholder that reads as a value.
        let metric = Text(body.count ?? "")
            .font(COSType.display(22, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(hot ? COSPalette.gold : Color.primary)
            .lineLimit(1)
            .fixedSize()
            .wipeIn(painted, delay: step + 0.47, reduceMotion: reduceMotion)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18).delay(hot ? 0.10 : 0),
                       value: hot)
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    glyph
                    title
                    Spacer(minLength: 8)
                    metric
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        glyph
                        title
                    }
                    metric
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                // The Sessions card keeps its one-row strip once the list has loaded, desks or not, so its height never
                // moves with the number of sessions.
                if let desks {
                    deskStrip(desks, now: now).padding(.bottom, 3)
                }
                if !body.lead.isEmpty {
                    leadLine(body.lead)
                        .font(COSType.body(12.5, weight: .medium))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(body.subs.prefix(2).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(COSType.body(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.top, 2)

            Spacer(minLength: 0)

            if let footer = body.footer {
                // What the big number counts, in sentence case and quiet.
                Text(footer)
                    .font(COSType.mono(10))
                    .foregroundStyle(Color.secondary.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 138, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .background(hot ? COSPalette.gold.opacity(0.07) : Color.clear)
        .background {
            HalftonePlate(strong: hot)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: hot)
        }
        .background(COSPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))   // clips the stipple to the radius
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(hot ? COSPalette.gold : COSPalette.line, lineWidth: 1))
        .shadow(color: .black.opacity(hot ? 0.16 : 0), radius: hot ? 9 : 0, x: 0, y: hot ? 4 : 0)
        .offset(y: hot ? -1 : 0)
        .opacity((reduceMotion || painted) ? 1 : 0)
        .offset(y: (reduceMotion || painted) ? 0 : 9)
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.88).delay(step),
                   value: painted)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hot)
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    /// A lead line whose waiting part alone is amber ("2 working · 1 waiting on you").
    private func leadLine(_ spans: [ActivityHome.Span]) -> Text {
        spans.reduce(Text("")) { line, span in
            line + Text(span.text).foregroundStyle(span.waits ? COSPalette.amber : Color.primary)
        }
    }

    /// 0.5.259 board 3: a desk per running, waiting or finished-today session, at most 12, then "+N".
    private func deskStrip(_ desks: [ActivityHome.Desk], now: Date) -> some View {
        // One row, sized to the card (ActivityHome.deskFit): the desks that fit, then "+N" for the rest.
        GeometryReader { geometry in
            let fit = ActivityHome.deskFit(count: desks.count, width: geometry.size.width)
            HStack(spacing: ActivityHome.deskGap) {
                ForEach(desks.prefix(fit.shown)) { desk in
                    ActivityDeskMark(desk: desk, now: now, reduceMotion: reduceMotion) { openDesk(desk) }
                }
                if fit.more > 0 {
                    Button { select(.sessions) } label: {
                        Text("+\(fit.more)")
                            .font(COSType.mono(10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: ActivityHome.deskMoreWidth, height: ActivityHome.deskHeight, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(fit.more) more in Sessions")
                }
            }
        }
        .frame(height: ActivityHome.deskHeight)
    }

    /// The count and what it counts, read from the model rather than scraped out of
    /// prose.
    ///
    /// The first cut DID scrape it, taking leading digits and calling the remainder the
    /// unit. That turned "50 of 5528" into `50 / OF 5528` and "30 shown · 11 active" into
    /// `30 / SHOWN · 11 ACTIVE` — the smaller number promoted and the label a
    /// fragment. `status.memoryCount` and `status.threadCount` were there the whole time.
    private func formatted(_ value: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func homeCardBody(_ item: ActivitySection, _ inputs: ActivityHome.CardInputs) -> ActivityHome.CardBody {
        ActivityHome.Card(rawValue: item.rawValue).map { ActivityHome.card($0, inputs) } ?? ActivityHome.CardBody()
    }

    /// 0.5.259: the sessions the home reads, nil until a session list has loaded. With the pet on, its live list decides
    /// what is running or waiting: the rows the pet draws, so the two never disagree.
    private func homeSeats(now: Date) -> [ActivityHome.Seat]? {
        let live: [ClaudeSession]? = model.petEnabled ? model.petSessions : nil
        guard !model.claudeSessions.isEmpty || !(live ?? []).isEmpty else { return nil }
        return ActivityHome.seats(list: model.claudeSessions, live: live, now: now)
    }

    /// Voices to name, from the Speakers meetings to review (nil until they load).
    private var homeVoices: ActivityHome.VoicesToName? {
        ActivityHome.voicesToName(model.reviewableMeetings) { model.voiceTag(for: $0) }
    }

    /// Work's rows, the ones its header counts; nil until the board has loaded.
    private var homeWorkItems: [WorkWorkspaceItem]? {
        guard workConnectionsEnabled, !isolatedWorkPreview, model.workTasksError == nil,
              model.workTasksComplete || !model.workTasks.isEmpty else { return nil }
        return workWorkspaceState.board(model: model, handoffStore: handoffStore, reviewStore: reviewStore).items
    }

    /// When the oldest item to review was written, once the review list has loaded.
    private var homeOldestReview: Date? {
        model.toReviewEvents.compactMap { ActivityHome.stamp($0.ts) }.min()
    }

    private func homeNeedSources(desks: [ActivityHome.Desk]?) -> ActivityHome.NeedSources {
        ActivityHome.NeedSources(desks: desks, voices: homeVoices, memoriesToReview: model.status.learningToReview,
                                 memoriesOldest: homeOldestReview, workAttention: homeWorkItems?.filter(\.needsAttention).count)
    }

    /// Each source's state for the quiet line: the load on opening (homeLoads), or rows already in hand.
    private func homeSourceStates(desks: [ActivityHome.Desk]?) -> [ActivityHome.Source: ActivityHome.SourceState] {
        [
            .sessions: ActivityHome.sourceState(enabled: true, loaded: homeLoads[.sessions], hasData: desks != nil),
            .voices: ActivityHome.sourceState(enabled: true, loaded: homeLoads[.voices], hasData: !model.reviewableMeetings.isEmpty),
            .memories: ActivityHome.sourceState(enabled: true, loaded: homeLoads[.memories], hasData: model.status.learningToReview != nil),
            .work: ActivityHome.sourceState(enabled: workConnectionsEnabled && !isolatedWorkPreview, loaded: homeLoads[.work], hasData: homeWorkItems != nil),
        ]
    }

    private func homeInputs(now: Date, seats: [ActivityHome.Seat]?) -> ActivityHome.CardInputs {
        var input = ActivityHome.CardInputs()
        input.now = now
        input.clock = model.clockStyle
        input.messages = model.recentMessages
        input.messagesStatus = model.recentGlassesStatus
        input.enrolled = model.voiceDirectory.isEmpty ? nil : model.voiceDirectory.count
        input.voices = homeVoices
        if !model.libraryMeetings.isEmpty {
            input.monthCount = model.libraryMeetings.count
            input.monthTitle = MeetingMonth.title(model.libraryMonth)
        }
        input.storedMeetings = model.status.meetingLibraryCount > 0 ? model.status.meetingLibraryCount : nil
        input.recentMeetings = model.reviewableMeetings
        input.toReview = model.status.learningToReview
        input.oldestReview = homeOldestReview
        input.memories = model.status.memoryAvailable == true ? model.status.memoryCount : nil
        input.memorySetupNeeded = model.status.memoryAvailable == false
        input.threads = model.status.threadsAvailable == true ? model.status.threadCount : nil
        input.threadSetupNeeded = model.status.threadsAvailable == false
        input.activeThreads = model.status.activeThreadCount
        input.latestThread = model.threadRecords.filter { !$0.isResolved }.max { $0.createdAt < $1.createdAt }?.title
        input.sessions = seats.map(ActivityHome.tally)
        if let items = homeWorkItems {
            input.workAttention = items.filter(\.needsAttention).count
            input.workInProgress = items.filter(\.inProgress).count
            if model.workIntake.available, model.workIntakeError == nil {
                input.newToSort = model.workIntake.newCount + WorkSortGroup.mentioned(model.workTasks, catchUp: false, domain: nil).count
            }
        }
        input.tasks = model.tasks.isEmpty ? nil : model.tasks
        input.dictations = model.dictation.recent.isEmpty ? nil : model.dictation.recent.count
        input.dictationSuggestions = model.dictation.suggestions.suggestions.count
        input.lastDictation = model.dictation.recent.first?.createdAt
        return input
    }

    // MARK: - Lists

    @ViewBuilder
    private func sectionList(_ item: ActivitySection) -> some View {
        switch item {
        case .messages: messagesList
        case .speakers: speakersList
        case .meetings: meetingsList
        case .memories: memoriesSurface()
        case .threads: contextList(kind: "thread")
        case .sessions: sessionsList
        case .tasks: tasksList
        case .work: workSurface
        case .dictation: DictationActivityPane(model: model)
        }
    }

    @ViewBuilder private var workSurface: some View {
        WorkWorkspaceView(model: model, handoffStore: handoffStore, reviewStore: reviewStore,
            state: workWorkspaceState, onOpenSession: openHandoffSession, onOpenPlatform: openWorkInPlatform,
            onEditTask: openTaskDetail, onReviewMeeting: openMeetingWorkReview, onOpenMeeting: openWorkMeeting)
    }

    private var connectedMeetingDetailSurface: some View {
        MeetingLibraryDetailPane(model: model, onReviewVoices: openVoiceReviewFromLibrary,
            onRenameVoice: { session, record, label in openVoiceReviewFromLibrary(session, record, nameVoice: label) },
            onOpenSource: openLibrarySource, onReviewFollowUp: meetingWorkReviewAction,
            onLinkTask: workConnectionsEnabled && !isolatedWorkPreview ? { meetingTaskCreate = false; meetingTaskLink = $0 } : nil,
            onCreateTask: workConnectionsEnabled && !isolatedWorkPreview ? { meetingTaskCreate = true; meetingTaskLink = $0 } : nil,
            workConnections: meetingConnections, onOpenWork: meetingWorkOpenAction,
            onOpenSession: meetingSessionOpenAction)
            .task(id: selectedLibraryRecordID) { await loadMeetingConnections() }
    }

    private var meetingWorkOpenAction: ((String) -> Void)? {
        guard workConnectionsEnabled else { return nil }
        return { id in openConnectedWork(id) }
    }
    private var meetingSessionOpenAction: ((String, String) -> Void)? {
        guard workConnectionsEnabled else { return nil }
        return { sessionID, workID in
            handoffStore.selectedWorkID = workID
            openHandoffSession(sessionID)
        }
    }

    private var workConnectionsEnabled: Bool {
        isolatedWorkPreview || ActivitySection.visibleSections(environment: ProcessInfo.processInfo.environment).contains(.work)
    }

    private var meetingConnections: MeetingWorkConnections? {
        guard workConnectionsEnabled, let meeting = model.openLibraryRow else { return nil }
        let errors = [model.workTasksError, reviewStore.error, handoffStore.error].compactMap { $0 }
        let tasks = isolatedWorkPreview ? WorkWorkspaceProjection.previewRows(handoffStore.previewTasks, stages: workWorkspaceState.previewStages) : model.workTasks
        return MeetingWorkConnections.project(meeting: meeting, tasks: tasks, reviews: reviewStore.reviews,
            receipts: handoffStore.receipts, sessions: handoffStore.observedSessions(),
            loading: !meetingWorkLoaded || model.workTasksLoading || reviewStore.busy,
            complete: isolatedWorkPreview || model.workTasksComplete, errors: errors)
    }

    private func loadMeetingConnections() async {
        guard workConnectionsEnabled else { return }
        if isolatedWorkPreview { meetingWorkLoaded = true; return }
        meetingWorkLoaded = false
        await model.loadWorkTasks()
        await reviewStore.refresh()
        await handoffStore.refresh()
        meetingWorkLoaded = true
    }

    private var meetingWorkReviewAction: ((LibraryMeeting) -> Void)? {
        guard workConnectionsEnabled else { return nil }
        return { meeting in openMeetingWorkReview(meeting) }
    }

    private func openMeetingWorkReview(_ meeting: LibraryMeeting) {
        if isolatedWorkPreview {
            if let review = reviewStore.reviews.first(where: { $0.canonicalMeetingId == meeting.recordId }) {
                openConnectedWork("meeting-review:" + review.id)
            }
            return
        }
        reviewStore.selectedMeeting = meeting
        workWorkspaceState.selectedID = nil
        handoffStore.selectedWorkID = nil
        workWorkspaceState.meetingPicker = false
        section = .work
        Task { await reviewStore.refresh() }
    }

    private func openWorkMeeting(_ reference: WorkMeetingReference) {
        guard workConnectionsEnabled, let row = reference.libraryMeeting else { return }
        meetingReturnToWork = section == .work
        meetingReturnWorkID = workWorkspaceState.selectedID
        meetingReturnSpeakerSessionID = nil
        meetingWorkLoaded = false
        if isolatedWorkPreview {
            guard reference.recordId == "sample-meeting", reference.domain == "Website", reference.month == "2026-09",
                  reference.filename == "2026-09-27_Website_Review.md" else {
                model.error = "That meeting is not part of this isolated sample."
                return
            }
            model.openLibraryRow = row
            model.libraryDetailError = nil
            model.libraryDetailLoading = false
            model.libraryDetail = LibraryMeetingDetail(.object([
                "recordId": .string(row.recordId), "title": .string(row.title), "domain": .string(row.domain),
                "transcript": .string("# Website review · local sample\nPrepare a clearer homepage call to action and verify mobile layout. Bring the result back for review before publishing."),
                "summary": .string("A local sample meeting. No live library was opened.")
            ]))
        } else { model.openWorkMeeting(reference) }
        selectedLibraryRecordID = row.recordId
        section = .meetings
    }

    private func returnFromMeetingToWork() {
        let workID = meetingReturnWorkID
        meetingReturnWorkID = nil; meetingReturnToWork = false
        if let workID { openConnectedWork(workID) }
        else {
            // A source link on a board card can open before a card is selected.
            // Keep the domain and return to its board, rather than Meetings list.
            workWorkspaceState.selectedID = nil; handoffStore.selectedWorkID = nil
            workWorkspaceState.meetingPicker = false; reviewStore.selectedMeeting = nil
            section = .work
        }
    }

    /// A related review may name a historical row while session receipts name
    /// stable work identity. Preserve both meanings without title matching.
    private func openConnectedWork(_ id: String) {
        // A send being handed over keeps its overlay; it shows the result when you come back to Work.
        if !workWorkspaceState.startSending { workWorkspaceState.startItemID = nil }
        if let review = reviewStore.reviews.first(where: { "meeting-review:" + $0.id == id }) {
            handoffStore.selectedWorkID = review.source.id
            workWorkspaceState.selectedID = id
            workWorkspaceState.meetingPicker = false
            reviewStore.selectedMeeting = nil
            showingLinkedSession = false
            section = .work
        } else { openHandoffWork(id) }
    }

    /// The work card stays where it is. Claude, Codex, or Cursor comes forward with this session.
    private func openWorkInPlatform(_ session: WorkSession) {
        guard !isolatedWorkPreview else { return }
        let value: JSONValue = .object([
            "id": .string(session.nativeID), "provider": .string(session.provider),
            "name": .string(session.title), "workspace": .string(session.project),
            "state": .string(session.status), "discussionSummary": .string(session.summary)
        ])
        guard let row = ClaudeSession(value) else { return }
        if WorkHandoffStore.serverHold(onSession: session.id, in: handoffStore.receipts) != nil {
            model.petNotice = "Still running on the COS server. It opens in the app when the first reply is done."
            return
        }
        model.openSessionInPlatform(row)
    }

    /// The receipt already names the Claude, Codex, or Cursor session. Bring that tab forward.
    /// Control's Sessions page is not that tab.
    private func openHandoffSession(_ id: String) {
        handoffStore.selectedSessionID = id
        guard !isolatedWorkPreview else {
            showingLinkedSession = true
            section = .sessions
            return
        }
        let session = handoffStore.sessions.first { $0.id == id }
            ?? handoffStore.receipts.lazy.compactMap { receipt -> WorkSession? in
                guard receipt.sessionID == id else { return nil }
                return WorkHandoffStore.rememberedSession(for: receipt)
            }.first
        let explicit = handoffStore.confirmedSessionCards[id.lowercased()]
        let exactFallback: WorkSession? = explicit.flatMap { link in
            guard WorkSessionLinks.validSessionID(id, includeCursor: true) else { return nil }
            let parts = id.lowercased().split(separator: ":").map(String.init)
            return WorkSession(id: id.lowercased(), nativeID: parts[1], provider: parts[0], title: link.title,
                               summary: "", project: "", status: "unknown")
        }
        guard let session = session ?? exactFallback else {
            showingLinkedSession = true
            section = .sessions
            return
        }
        openWorkInPlatform(session)
    }

    private func openHandoffWork(_ id: String) {
        // A send being handed over keeps its overlay; it shows the result when you come back to Work.
        if !workWorkspaceState.startSending { workWorkspaceState.startItemID = nil }
        handoffStore.selectedWorkID = id
        if !isolatedWorkPreview { model.closeClaudeSession(); selectedSessionID = nil }
        showingLinkedSession = false
        workSubview = .tasks
        section = .work
        workWorkspaceState.selectedID = id
        workWorkspaceState.meetingPicker = false
        reviewStore.selectedMeeting = nil
    }

    private func openFullHandoffSession(_ session: WorkSession) {
        guard !isolatedWorkPreview else { return }
        openWorkInPlatform(session)
    }

    private func previewOnlySection(_ item: ActivitySection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(item.title).font(COSType.display(28, weight: .medium))
            Text("Your existing \(item.title.lowercased()) stay in COS Control. This isolated preview tests the new Work view without opening your live data.")
                .font(COSType.body(14)).foregroundStyle(.secondary)
            Button("Return to Work") { select(.work) }.buttonStyle(COSPrimaryButtonStyle())
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // The strip under a pane's title: what the pane holds right now, in the
    // value/label pair the home tiles use, read from the model it already has.
    private var meetingsStats: [(value: String, label: String)] {
        let scope = model.libraryDay.map { "ON \($0)" } ?? MeetingMonth.title(model.libraryMonth).uppercased()
        var stats: [(value: String, label: String)] = [(formatted(model.visibleLibraryMeetings.count), scope)]
        if model.status.meetingLibraryCount > 0 { stats.append((formatted(model.status.meetingLibraryCount), "STORED")) }
        let days = model.libraryDays.filter { $0.count > 0 }.count
        if days > 0 { stats.append((formatted(days), "DAYS WITH CALLS")) }
        return stats
    }

    private var sessionsStats: [(value: String, label: String)] {
        // 0.5.353: the strip holds its place while the first load builds (the build-up below it), so the list does not
        // drop 68 pt when the data lands. Dashes, never a count that has not been read.
        if visibleSessions.isEmpty, model.claudeSessionsLoading, !model.isSessionQueryActive {
            return [("–", "ON DISK"), ("–", "WAITING"), ("–", "PINNED")]
        }
        guard !visibleSessions.isEmpty else { return [] }
        let waiting = visibleSessions.filter(ClaudeSession.needsAPerson).count
        let pinned = visibleSessions.filter(\.pinned).count
        return [(formatted(visibleSessions.count), "ON DISK"), (formatted(waiting), "WAITING"), (formatted(pinned), "PINNED")]
    }

    private var tasksStats: [(value: String, label: String)] {
        // 0.5.353: as Sessions, the strip holds its place through the first load.
        if model.tasks.isEmpty, model.tasksLoading { return [("–", "OPEN"), ("–", "SCHEDULED"), ("–", "NEED ATTENTION")] }
        guard !model.tasks.isEmpty else { return [] }
        let scheduled = model.tasks.filter { !$0.runAt.isEmpty }.count
        let flagged = model.tasks.filter { $0.missed == true || $0.failed == true }.count
        return [(formatted(model.tasks.count), "OPEN"), (formatted(scheduled), "SCHEDULED"), (formatted(flagged), "NEED ATTENTION")]
    }

    /// 0.5.393 (Miles, 2026-11-12 23:43): the WHOLE pane scrolls under the top bar, as Control Web does. The header, the
    /// record row, the calendar and the filters scroll away with the list, so the list is always reachable: before, they
    /// were fixed and took the whole window at its minimum size, the list's own ScrollView got no height, and there was
    /// nothing to scroll. Only the top bar (Home, Back, the trail) and the rail stay put. Tests/MeetingsScrollCheck.swift.
    private var meetingsList: some View {
        ScrollView(.vertical) {
          VStack(spacing: 0) {
            sectionHeader(
                section: .meetings,
                title: "Meetings",
                detail: model.isLibraryQueryActive
                    ? (model.librarySearching ? "Looking up…" : "Lookup across stored calls")
                    : (model.libraryLoading
                        ? "Loading…"
                        : (model.libraryError ?? "Saved calls by day · transcript and summary")),
                refresh: { Task { await model.loadLibraryMeetings() } },
                refreshDisabled: model.libraryLoading,
                stats: meetingsStats
            )
            MeetingLibraryBody(model: model, scrollsInPage: true) { meeting in
                meetingReturnWorkID = nil
                meetingReturnToWork = false
                meetingReturnSpeakerSessionID = nil
                meetingWorkLoaded = false
                selectedLibraryRecordID = meeting.id
                model.openLibraryMeeting(meeting)
            }
          }
        }
    }

    private var sessionsList: some View {
        // 0.5.337 (performance audit B1): the list and its duplicate titles once per redraw, never once per row.
        let sessions = visibleSessions
        // Titles that appear more than once on screen right now.
        //
        // A Claude fork is `claude -p --resume <id> --fork-session`, which inherits the
        // parent's history — so `firstClaudeUserTitle` derives the SAME title and the fork
        // renders as a second row with an identical name, workspace and state. Measured
        // 2026-08-18: two live sessions both titled "COS-glasses Server work (meetings)"
        // with distinct ids (31732572… and a4b2b4dd…), and 8 duplicate-title groups across
        // 69 rows. Miles: "I forked that COS glass server work, and now I can't see any of
        // the forks. I do see the original running, though." They were never missing; there
        // was nothing on the row to tell them apart.
        //
        // Unions BOTH surfaces because `sessionRow` is shared by the list and by search.
        // Over-inclusion is harmless: showing when a session was opened is never wrong.
        let ambiguous = ClaudeSession.ambiguousTitles(in: sessions + model.visibleSessionSearchHits.map(\.session))
        return VStack(spacing: 0) {
            sectionHeader(
                section: .sessions,
                title: "Sessions",
                detail: sessionsPane == .cost ? "What COS itself used, on top of your sessions" : showingSessionUsage ? "Token usage and estimated API value" : sessionsStatus,
                refresh: { Task {
                    if sessionsPane == .cost { await CosCostStore.shared.refresh(importSessions: model.sessionUsage.enabled) }
                    else if showingSessionUsage {
                        // 0.5.394: Refresh also asks for the plan ruler; the server re-reads only a reading over 2 minutes old.
                        Task { await PlanRulerStore.shared.load(refresh: true) }
                        await model.sessionUsage.refresh(importNew: model.sessionUsage.enabled, cursorNow: true)
                    }
                    else { await model.loadClaudeSessions(force: true) }
                } },
                refreshDisabled: showingSessionUsage ? false : model.claudeSessionsLoading,
                stats: showingSessionUsage ? [] : sessionsStats,
                accessory: {
                    if !showingSessionUsage && !model.isSessionQueryActive {
                        COSViewSwitch("Clock", selection: $model.sessionClock,
                                      options: SessionClock.allCases.map { COSViewOption($0, $0.title) })
                        .frame(maxWidth: 278)
                    }
                }
            )
            HStack {
                COSViewSwitch("Sessions view", selection: $sessionsPane,
                              options: [COSViewOption(.sessions, "Sessions"), COSViewOption(.usage, "Usage"), COSViewOption(.cost, "COS cost")])
                Spacer()
                if sessionsPane == .sessions {
                    Button("Start a session") { showsSessionStart = true }
                        .buttonStyle(COSQuietButtonStyle())
                }
            }.padding(.horizontal, 22).padding(.vertical, 10)
            .sheet(isPresented: $showsSessionStart) {
                StartAgentSessionSheet(store: handoffStore) { id in
                    sessionStartReceiptID = id
                    Task { await model.loadClaudeSessions(force: true) }
                }
            }
            if sessionsPane == .sessions, let id = sessionStartReceiptID,
               let receipt = handoffStore.receipts.first(where: { $0.id == id }) {
                HStack {
                    if let native = receipt.sessionID,
                       let session = model.claudeSessions.first(where: { ClaudeSession.sameSession($0.id, native) }) {
                        Button("Open session") {
                            selectedSessionID = session.id
                            model.openClaudeSession(session)
                        }
                    } else {
                        Text(receipt.status == "queued" ? "Session requested." : receipt.detail)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Dismiss") { sessionStartReceiptID = nil }.buttonStyle(.plain)
                }.padding(.horizontal, 22)
            }
            if sessionsPane == .cost {
                CosCostView(usage: model.sessionUsage)
            } else if showingSessionUsage {
                SessionUsageView(store: model.sessionUsage)
            } else {
            sessionsSearchBar
            sessionHooksBanner
            // 0.5.343: the list builds in place on first load (COSBuildUp); the chain is today's.
            COSBuildUp(.rows(6), tune: .sessions, loading: model.claudeSessionsLoading && sessions.isEmpty, landed: !sessions.isEmpty,
                       interrupted: model.isSessionQueryActive, failed: model.claudeSessionsError != nil,
                       timeout: ControllerModel.claudeSessionsFreshTimeout + COSBuildUpPlan.helperMargin, label: "Loading sessions") {
            if model.isSessionQueryActive {
                sessionsSearchResults(ambiguous: ambiguous)
            } else if model.claudeSessionsLoading && sessions.isEmpty {
                centeredProgress("Loading sessions…")
            } else if let error = model.claudeSessionsError, sessions.isEmpty {
                emptyState(.sessions, text: error)
            } else if !model.claudeSessionsEnabled && sessions.isEmpty {
                // Off by default: the endpoint projects Claude Code's private 0700
                // state dir over a LAN-bound socket, so it is opt-in. Showing the
                // ordinary empty copy here made a switched-off feature look broken.
                emptyState(.sessions, text: "AI sessions are off. Turn on Show AI sessions in Settings, Work and agents.")
            } else if sessions.isEmpty {
                emptyState(.sessions, text: sessionsEmptyCopy)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(sessions) { session in
                            sessionRow(session, ambiguous: ambiguous)
                        }
                        // 0.5.229: today's finished scheduled job runs, under the live list.
                        if model.sessionClock != .pinned && !model.scheduledJobRuns.isEmpty {
                            scheduledJobRunsSection
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
            }
            }
        }
    }

    private var scheduledJobRunsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SCHEDULED JOBS TODAY")
                .font(COSType.mono(9.5, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(.secondary)
                .padding(.top, 14)
                .padding(.bottom, 2)
            ForEach(model.scheduledJobRuns) { run in
                Button {
                    if let session = ClaudeSession.fromJobRun(run) {
                        selectedSessionID = session.id
                        model.openClaudeSession(session)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(COSPalette.green)
                        Text(run.label)
                            .font(COSType.body(12.5, weight: .semibold))
                            .lineLimit(1)
                        if !run.script.isEmpty {
                            Text(run.script)
                                .font(COSType.mono(10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(run.finishedAt.formatted(date: .omitted, time: .shortened))
                            .font(COSType.body(10.5))
                            .foregroundStyle(.secondary)
                        if let duration = run.duration {
                            Text(ScheduledJobRun.durationLabel(duration))
                                .font(COSType.mono(10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .cosRowCard()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var tasksList: some View {
        VStack(spacing: 0) {
            sectionHeader(
                section: .tasks,
                title: "Tasks",
                detail: tasksStatus,
                refresh: { Task { await model.loadDomains(force: true); reconcileTaskDomain(); await model.loadTasks(force: true) } },
                refreshDisabled: model.tasksLoading,
                stats: tasksStats
            )
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("Capture a task", text: $taskCapture)
                        .textFieldStyle(.plain)
                        .cosField()
                    // Server-resolved, not hardcoded: these were one user's
                    // four business units, so a second COS install had nothing
                    // it could file a task against. Falls back to the four only
                    // while an older server has no /api/domains to answer with.
                    COSDropdown("Domain", selection: $taskDomain,
                                options: model.domainOptions.map { COSDropdownOption($0.name, $0.label) }, showsLabel: false)
                    .frame(width: 160)
                    Button("Capture") {
                        Task { await captureTask() }
                    }
                    .buttonStyle(COSPrimaryButtonStyle())
                    .disabled(taskCapture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || taskBusy)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            // 0.5.343: the list builds in place on first load (COSBuildUp); the chain is today's.
            COSBuildUp(.rows(6), tune: .tasks, loading: model.tasksLoading && model.tasks.isEmpty, landed: !model.tasks.isEmpty, failed: model.tasksError != nil,
                       timeout: ControllerModel.tasksHelperTimeout + COSBuildUpPlan.helperMargin, label: "Loading tasks") {
            if model.tasksLoading && model.tasks.isEmpty {
                centeredProgress("Loading tasks…")
            } else if let error = model.tasksError, model.tasks.isEmpty {
                emptyState(.tasks, text: error)
            } else if model.tasks.isEmpty {
                emptyState(.tasks, text: "No open tasks. Capture one above, or say \"save as task\" on the glasses.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.tasks) { task in
                            taskRow(task)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
            }
        }
    }

    private var tasksStatus: String {
        if model.tasksLoading { return "Loading…" }
        if let error = model.tasksError { return error }
        if let gate = model.status.tasksGate, gate != "ready" { return "Gate \(gate)" }
        return model.tasks.isEmpty ? "Nothing captured" : "\(model.tasks.count) open"
    }

    private func taskRow(_ task: TaskRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // The whole left side opens the detail. `text` is the full line;
            // `title` is capped at 44 for a lens row and was truncating every
            // task in a 1900px window.
            Button {
                openTaskDetail(task)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.text.isEmpty ? task.title : task.text)
                        .font(COSType.body(13.5))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    // Where the task sits, as three small marks rather than one
                    // dotted string: each is a fact the board can filter on.
                    HStack(spacing: 6) {
                        ForEach(Array([task.domain, task.column, task.section].filter { !$0.isEmpty }.enumerated()), id: \.offset) { _, part in
                            Text(part.uppercased())
                                .font(COSType.mono(8.5, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 8)
            if task.missed == true { Text("Missed").font(COSType.body(10.5, weight: .semibold)).foregroundStyle(COSPalette.amber) }
            if task.failed == true { Text("Failed").font(COSType.body(10.5, weight: .semibold)).foregroundStyle(.red) }
            Button("Schedule") {
                prepareSchedule(from: task)
                schedulePopoverID = task.id
            }
            .buttonStyle(COSQuietButtonStyle())
            .disabled(taskBusy)
            .popover(isPresented: Binding(
                get: { schedulePopoverID == task.id },
                set: { if !$0 { schedulePopoverID = nil } }
            )) {
                taskSchedulePopover(task)
            }
            Button("Run now") {
                Task { await runTask(task) }
            }
            .buttonStyle(COSQuietButtonStyle())
            .disabled(taskBusy)
            Button(task.checked ? "Reopen" : "Done") {
                Task { await checkTask(task) }
            }
            .buttonStyle(COSQuietButtonStyle())
            .disabled(taskBusy)
        }
        .cosRowCard()
    }

    /// Keeps `taskDomain` inside the resolved list.
    ///
    /// A SwiftUI Picker whose selection is not among its tags renders blank, and
    /// the default here is the literal "quilt" — a domain that exists on exactly
    /// one machine. Without this, a fresh install would show an empty picker and
    /// Capture would post a domain the server rejects as unknown.
    private func reconcileTaskDomain() {
        let names = model.domainOptions.map(\.name)
        guard !names.isEmpty else { return }
        if !names.contains(taskDomain) {
            taskDomain = names.first ?? taskDomain
        }
    }

    private func openTaskDetail(_ task: TaskRow) {
        guard !isolatedWorkPreview else { return }
        let current = model.workTasks.first { $0.domain == task.domain && ($0.id == task.id || (!$0.workIdentity.isEmpty && $0.workIdentity == task.workIdentity)) } ?? task
        taskDetail = WorkTaskEditorState(task: current)
    }

    private func requestCloseTaskDetail() {
        if taskDetail?.requestClose() == true { closeTaskDetail() }
    }

    private func closeTaskDetail() { taskDetail = nil }

    @ViewBuilder private var taskEditorOverlay: some View {
        if let state = taskDetail {
            WorkTaskEditor(model: model, state: state, close: closeTaskDetail)
        }
    }

    private func taskRunAtStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: taskRunAt)
    }

    /// Prefill Schedule from the row's existing stamp, otherwise now.
    private func prepareSchedule(from task: TaskRow) {
        taskRunAt = task.runAtDate ?? Date()
    }

    @ViewBuilder
    private func taskSchedulePopover(_ task: TaskRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Schedule for")
                .font(COSType.body(11))
                .foregroundStyle(.secondary)
            DatePicker("Schedule for", selection: $taskRunAt, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
                .datePickerStyle(.compact)
            Button("Set") {
                Task {
                    await scheduleTask(task)
                    schedulePopoverID = nil
                }
            }
            .buttonStyle(COSPrimaryButtonStyle())
            .disabled(taskBusy)
        }
        .padding(12)
        .frame(minWidth: 220)
    }

    private func captureTask() async {
        let text = taskCapture.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        taskBusy = true
        defer { taskBusy = false }
        do {
            try await model.captureTask(domain: taskDomain, text: text)
            taskCapture = ""
        } catch {
            model.tasksError = error.localizedDescription
        }
    }

    private func scheduleTask(_ task: TaskRow) async {
        taskBusy = true
        defer { taskBusy = false }
        do {
            try await model.scheduleTask(id: task.id, domain: task.domain, runAt: taskRunAtStamp())
        } catch {
            model.tasksError = error.localizedDescription
        }
    }

    private func runTask(_ task: TaskRow) async {
        taskBusy = true
        defer { taskBusy = false }
        do {
            try await model.runTask(id: task.id, domain: task.domain)
        } catch {
            model.tasksError = error.localizedDescription
        }
    }

    private func checkTask(_ task: TaskRow) async {
        taskBusy = true
        defer { taskBusy = false }
        do {
            try await model.setTaskChecked(id: task.id, domain: task.domain, checked: !task.checked)
        } catch {
            model.tasksError = error.localizedDescription
        }
    }

    private var sessionsSearchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search titles, transcripts…", text: $model.sessionQuery)
                        .textFieldStyle(.plain)
                    if !model.sessionQuery.isEmpty {
                        Button {
                            model.sessionQuery = ""
                            model.scheduleSessionSearch()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear search")
                    }
                }
                .cosField()
                .frame(maxWidth: 320)
                COSDropdown("Recency", selection: $model.searchRecency,
                            options: SearchRecency.allCases.map { COSDropdownOption($0, $0.title) })
                .fixedSize()
                Spacer()
            }
            if model.isSessionQueryActive, !model.sessionSemanticAvailable {
                Text(sessionSemanticHint)
                    .font(COSType.body(11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
        .onChange(of: model.sessionQuery) { _, _ in model.scheduleSessionSearch() }
    }

    private var sessionSemanticHint: String {
        let reason = model.sessionSemanticReason ?? ""
        // These used to arrive as one string. A slow server, an unreachable one, a
        // missing token and a genuinely old build all reported "server_too_old", which
        // sent you looking for an update that was not the problem.
        if reason.hasPrefix("server_error_") {
            return "Keyword only — the server returned \(reason.dropFirst("server_error_".count))"
        }
        switch reason {
        case "server_too_old":
            return "Keyword only — meaning search needs a server update"
        case "server_unreachable":
            return "Keyword only — the server did not answer in time"
        case "no_server_token":
            return "Keyword only — no server token available"
        case "no_session_embeddings", "embeddings_unreachable":
            return "Keyword only — meaning search needs an OpenAI key"
        default:
            return "Keyword only — meaning search is unavailable"
        }
    }

    @ViewBuilder
    private func sessionsSearchResults(ambiguous: Set<String>) -> some View {
        if model.sessionSearching && model.sessionSearchHits.isEmpty && model.sessionSearchError == nil {
            centeredProgress("Looking up…")
        } else if let error = model.sessionSearchError, model.sessionSearchHits.isEmpty {
            emptyState(.sessions, text: error)
        } else if model.sessionSearchHits.isEmpty {
            emptyState(.sessions, text: "No sessions match that lookup.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.visibleSessionSearchHits) { hit in
                        sessionRow(hit.session, snippet: hit.snippet, matchLabel: hit.matchLabel, ambiguous: ambiguous)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
            }
        }
    }

    private var visibleSessions: [ClaudeSession] {
        let window: TimeInterval = 7 * 24 * 3600
        let now = Date()
        let real = model.claudeSessions.filter { !$0.isKeepWarm }
        switch model.sessionClock {
        case .updated:
            return real.sorted { $0.updatedAt > $1.updatedAt }
        case .opened:
            return real.filter { session in
                if session.alive { return true }
                guard let stamp = session.createdDate ?? session.updatedDate else { return false }
                return now.timeIntervalSince(stamp) <= window
            }.sorted {
                ($0.createdAt) > ($1.createdAt)
            }
        case .pinned:
            return real.filter(\.pinned).sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    private var sessionsEmptyCopy: String {
        switch model.sessionClock {
        case .updated:
            if let summary = model.sessionListDropped.summary, model.sessionListDropped.age > 0 {
                return "No sessions updated on this Mac in the last 7 days. \(summary.replacingOccurrences(of: " not shown", with: " — search to find them."))"
            }
            return "No Claude, Codex, or Cursor sessions updated on this Mac in the last 7 days."
        case .opened:
            return "No sessions opened in the last 7 days. Pins are under Pinned."
        case .pinned:
            return "No pinned sessions. Star Claude Desktop chats, pin Cursor chats, or pin Codex/ChatGPT threads to see them here."
        }
    }

    private func sessionClockHint(_ session: ClaudeSession) -> String? {
        session.clockHint(clock: model.sessionClock)
    }

    private func sessionRow(_ session: ClaudeSession, snippet: String = "", matchLabel: String? = nil, ambiguous: Set<String>) -> some View {
        VStack(spacing: 0) {
            Button {
                // A search hit names the session by what the search found, which knows nothing of Work: open the list's own row when the list
                // has the session, else the hit marked as Work or running Work. A running Work session quiet for 30 s would otherwise reach
                // claude://resume and have a second writer (0.5.250's rule), as a ⌘K hit is guarded.
                let opened = ClaudeSession.listed(hit: session, loaded: model.claudeSessions, workSessionIDs: model.workSessionIDs, runningWorkSessionIDs: model.runningWorkSessionIDs)
                selectedSessionID = opened.id
                model.openClaudeSession(opened)
            } label: {
                HStack(spacing: 13) {
                    providerGlyph(session)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.title)
                            .font(COSType.body(13.5, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                        if !snippet.isEmpty {
                            Text(snippet)
                                .font(COSType.body(11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        HStack(spacing: 8) {
                            providerBadge(session)
                            if session.pinned {
                                Text("PINNED")
                                    .font(COSType.mono(8.5, weight: .bold))
                                    .tracking(0.6)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                            }
                            if session.showsStateChip {
                                Text(session.stateLabel)
                                    .font(COSType.body(10.5, weight: .semibold))
                                    .foregroundStyle(sessionStateTint(session.state))
                            }
                            if let hint = sessionClockHint(session) {
                                Text(hint)
                                    .font(COSType.body(10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            // Two rows with the same name are almost always a fork and
                            // its parent. The updated clock now always prints a real
                            // date, but two forks can share that date too. Show when
                            // each was opened — the one field that actually differs.
                            if ambiguous.contains(
                                session.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            ), let opened = session.createdDate {
                                Text("Opened \(ClaudeSession.shortSessionDate(opened))")
                                    .font(COSType.body(10.5, weight: .medium))
                                    .foregroundStyle(COSPalette.amber)
                                    .lineLimit(1)
                                    .help("Another session on screen has the same name. This one was opened \(ClaudeSession.shortSessionDate(opened)).")
                            }
                            if session.isScheduledJob, !session.jobScript.isEmpty {
                                // 0.5.229: a job's script says more than its folder.
                                Text(session.jobScript)
                                    .font(COSType.mono(10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else if !session.workspace.isEmpty, session.workspace != session.title {
                                Text(session.workspace)
                                    .font(COSType.body(10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if !session.waitingFor.isEmpty {
                                Text(session.waitingFor)
                                    .font(COSType.body(10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                    if let matchLabel {
                        Text(matchLabel)
                            .font(COSType.mono(9.5, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(ActivitySection.sessions.tint.opacity(0.16)))
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .cosRowCard()
            }
            .buttonStyle(.plain)
        }
    }

    /// 0.5.233: a desktop app must be recoverable from its own UI. When the server says
    /// the hooks are missing or drifted, this offers the install; a server before 6.48.0
    /// says update; an unreachable server shows nothing.
    @ViewBuilder private var sessionHooksBanner: some View {
        let state = model.sessionHooksState
        if model.claudeSessionsEnabled, state == "missing" || state == "drift" || state == "script_outdated" || state == "route_absent" {
            HStack(spacing: 10) {
                Circle().fill(COSPalette.amber).frame(width: 7, height: 7)
                Text(state == "route_absent"
                     ? "Live session state needs COS server 6.48.0 or later."
                     : (state == "missing" ? "Claude Code hooks are not installed: sessions read from their transcripts only."
                        : "Claude Code hooks need a refresh (\(state == "drift" ? "settings changed" : "script outdated"))."))
                    .font(COSType.body(11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if state == "route_absent" {
                    Button("Update Server") { model.updateServer(from: ServerUpdateCaller.sessionHooks) }
                        .buttonStyle(COSQuietButtonStyle())
                        .disabled(model.status.meetingWorkBlockingRestart)
                        .help(model.status.meetingWorkBlockingRestart ? model.status.meetingWorkBlockReason : "")
                } else {
                    Button(model.sessionHooksInstalling ? "Installing…" : (state == "missing" ? "Install hooks" : "Reinstall hooks")) { model.installSessionHooks() }
                        .buttonStyle(COSQuietButtonStyle(tone: .featured))
                        .disabled(model.sessionHooksInstalling)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .background(COSPalette.raised)
        }
        if let note = model.sessionHooksNote {
            Text(note)
                .font(COSType.body(11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
                .padding(.vertical, 6)
        }
        ServerUpdateResultLine(model: model, caller: ServerUpdateCaller.sessionHooks)
            .padding(.horizontal, 24)
    }

    private var sessionsStatus: String {
        if model.isSessionQueryActive {
            if model.sessionSearching { return "Looking up…" }
            return "Lookup across Claude, Codex, and Cursor"
        }
        // 0.5.353: the first load reads as the line that replaces it (same sources, same width), so the header wraps the
        // same at a narrow window and the list below does not move when the sessions land.
        if model.claudeSessionsLoading { return visibleSessions.isEmpty ? "Claude · Codex · Cursor · reading the last 7 days…" : "Refreshing…" }
        if let error = model.claudeSessionsError { return error }
        if visibleSessions.isEmpty { return "No sessions" }
        switch model.sessionClock {
        case .updated:
            if let summary = model.sessionListDropped.summary {
                return "Last 7 days · \(summary)"
            }
            return "Claude · Codex · Cursor · updated in last 7 days"
        case .opened:
            return "Claude · Codex · Cursor · opened in last 7 days"
        case .pinned:
            return "Claude · Codex · Cursor · pinned"
        }
    }

    private func sessionStateTint(_ state: String) -> Color {
        switch state {
        case "waiting": COSPalette.amber
        case "running": Color(red: 0.22, green: 0.57, blue: 0.39)
        case "recent": COSPalette.ink
        default: .secondary
        }
    }

    private func providerTint(_ provider: String) -> Color {
        switch provider {
        case "codex": Color(red: 0.10, green: 0.55, blue: 0.48)
        case "cursor": Color(red: 0.42, green: 0.38, blue: 0.86)
        default: Color(red: 0.78, green: 0.45, blue: 0.22)
        }
    }

    private func providerGlyph(_ session: ClaudeSession) -> some View {
        let mark = session.petProviderMark
        let tint = providerTint(session.provider)
        let label = session.provider == "codex" ? "ChatGPT" : session.providerLabel
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.16))
                .frame(width: 28, height: 28)
            Group {
                switch mark {
                case .asset(let name):
                    Image(nsImage: COSBrand.svg(name))
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 14, height: 14)
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .foregroundStyle(tint)
        }
        .accessibilityLabel(label)
    }

    private func providerBadge(_ session: ClaudeSession) -> some View {
        Text(session.providerLabel.uppercased())
            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            .tracking(0.6)
            .foregroundStyle(providerTint(session.provider))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(providerTint(session.provider).opacity(0.14)))
    }

    /// Open one of a merged record's originals from its detail.
    ///
    /// A merge is additive, so every source is still a real row; this is the way
    /// back to it. A source the server could not name a record for (a G2 capture
    /// whose scribe the pipeline retired) leaves the detail where it is rather
    /// than opening a row that does not exist.
    private func openLibrarySource(_ source: LibraryMeetingSource) {
        guard !source.recordId.isEmpty else { return }
        if let row = model.libraryMeetings.first(where: { $0.recordId == source.recordId }) {
            selectedLibraryRecordID = row.id
            model.openLibraryMeeting(row)
            return
        }
        // Not in the loaded month. A G2 source still has a session, and the
        // speaker review is the surface that owns it.
        if source.kind == "g2" {
            openVoiceReviewFromLibrary(source.sourceId)
        }
    }

    private func openVoiceReviewFromLibrary(_ sessionId: String, _ recordId: String? = nil) {
        openVoiceReviewFromLibrary(sessionId, recordId, nameVoice: nil)
    }

    private func openVoiceReviewFromLibrary(_ sessionId: String, _ recordId: String?, nameVoice: String?) {
        speakerSubview = .meetings
        selectedSpeakerSessionID = sessionId
        withOptionalAnimation { section = .speakers }
        model.openSpeakerReview(sessionId: sessionId, recordId: recordId, nameVoice: nameVoice)
    }

    /// 0.5.259 (Miles, 2026-10-06: "We need the ability to get to a meeting from the speaker view."): the review's meeting
    /// in Meetings, with Back returning to the review. A meeting the loaded month does not list is read by its day, which
    /// leaves the Meetings list on its own month (QA G-W1, U-N1, U-N2). A miss says why, and says the meeting is absent
    /// only when every day it could be on answered in full.
    private func openMeetingFromSpeakers() { openMeetingFromSpeakers(linkTask: false) }

    private func openMeetingFromSpeakers(linkTask: Bool) {
        guard let review = model.openReview else { return }
        let recordIds = [review.blendedRecordId ?? "", review.recordId]
        let sessionId = review.sessionId
        let reviewDates = [model.openContent?.sessionId == sessionId ? model.openContent?.date : nil,
                           model.reviewableMeetings.first { $0.sessionId == sessionId }?.date]
        model.openMeetingNote = nil
        Task { @MainActor in
            var row = SpeakersMeetingLink.row(in: model.libraryMeetings, recordIds: recordIds, sessionId: sessionId)
            var lookups: [SpeakersMeetingLink.Lookup] = []
            if row == nil {
                for day in SpeakersMeetingLink.days(recordIds: recordIds, reviewDates: reviewDates, sessionId: sessionId) {
                    switch await model.libraryRows(day: day) {
                    case .rows(let rows):
                        lookups.append(.answered(rows: rows.count))
                        row = SpeakersMeetingLink.row(in: rows, recordIds: recordIds, sessionId: sessionId)
                    case .failed(let reason):
                        lookups.append(.failed(reason))
                    }
                    if row != nil { break }
                }
            }
            // The user may have moved on while the day loaded.
            guard section == .speakers, selectedSpeakerSessionID == sessionId,
                  model.openReview?.recordId == review.recordId, model.openReview?.blendedRecordId == review.blendedRecordId else { return }
            guard let row else {
                model.openMeetingNote = SpeakersMeetingLink.missNote(lookups)
                return
            }
            if linkTask { meetingTaskCreate = false; meetingTaskLink = row; return }
            meetingReturnWorkID = nil
            meetingReturnToWork = false
            meetingWorkLoaded = false
            meetingReturnSpeakerSessionID = sessionId
            selectedLibraryRecordID = row.id
            model.openLibraryMeeting(row)
            withOptionalAnimation { section = .meetings }
        }
    }

    /// Back from a meeting opened in a speaker review: the review is still loaded, so this only switches back to it.
    private func returnFromMeetingToSpeakers(_ sessionId: String) {
        meetingReturnSpeakerSessionID = nil
        if selectedSpeakerSessionID != sessionId || model.openReview?.sessionId != sessionId {
            selectedSpeakerSessionID = sessionId
            model.openSpeakerReview(sessionId: sessionId)
        }
        withOptionalAnimation { section = .speakers }
    }

    private var nextUnnamedReview: ReviewableMeeting? {
        guard let current = selectedSpeakerSessionID else { return nil }
        return model.nextUnnamedMeeting(after: current)
    }

    private func openNextUnnamedReview() {
        guard let next = nextUnnamedReview else { return }
        voiceParentName = nil
        selectedSpeakerSessionID = nil
        model.closeSpeakerReview()
        selectedSpeakerSessionID = next.sessionId
        model.openSpeakerReview(next)
    }

    /// Archived days, or search results when a search is active. Results REPLACE
    /// the day list rather than sitting beside it: a hit is a day, so showing both
    /// would render the same rows twice under two headings.
    @ViewBuilder private var archiveBody: some View {
        if let notice = model.archiveNotice {
            VStack(spacing: 8) {
                Image(systemName: model.archiveRouteAbsent ? "arrow.up.circle" : "exclamationmark.triangle")
                    .font(.system(size: 22)).foregroundStyle(.secondary)
                Text(notice)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.archiveLoading {
            centeredProgress("Reading the archive…")
        } else if !model.archiveHits.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    semanticSection
                    if let meta = model.archiveSearchMeta {
                        Text(meta)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 14).padding(.bottom, 6)
                    }
                    ForEach(model.archiveHits) { hit in
                        // A hit IS a day, so it opens the same day route as the
                        // date list. Finding a conversation by search and then
                        // being unable to open it is the same dead end twice.
                        Button { openArchiveDay(hit.date) } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(hit.date).font(.system(size: 12, weight: .semibold))
                                        Text("\(hit.matches) match\(hit.matches == 1 ? "" : "es")")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    ForEach(Array(hit.snippets.enumerated()), id: \.offset) { _, snippet in
                                        Text(snippet)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().opacity(0.4)
                    }
                }
                .padding(.top, 4)
            }
        } else if model.archiveResultIsThin && model.archiveDays.isEmpty {
            ScrollView { semanticSection.padding(.top, 8) }
        } else if model.archiveDays.isEmpty {
            emptyState(.messages, text: model.archiveQuery.isEmpty
                       ? "Nothing is archived yet. Conversations move here at the end of each day."
                       : "No archived day matched that search.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let meta = model.archiveSearchMeta {
                        Text(meta)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 14).padding(.bottom, 6)
                    }
                    ForEach(model.archiveDays) { day in
                        Button { openArchiveDay(day.date) } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        Text(day.date).font(.system(size: 12, weight: .semibold))
                                        // Volume at a glance. A date list showing only the
                                        // latest line cannot tell a busy day from an idle one.
                                        Text(day.countsSummary)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    if let summary = day.summary, !summary.isEmpty {
                                        Text(summary)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            // The row is mostly empty space, and a plain button style
                            // hit-tests only rendered content, so without this the
                            // target is the date text rather than the whole row.
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().opacity(0.4)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private var messagesList: some View {
        VStack(spacing: 0) {
            sectionHeader(
                section: .messages,
                title: "Recent messages",
                detail: messagesStatus,
                refresh: { Task { await model.refreshRecentMessages() } },
                secondaryTitle: "Copy handoff",
                secondaryAction: { model.copyHandoff() },
                secondaryDisabled: model.recentMessages.isEmpty
            )
            // Recent vs Archive. Recent is what the glasses hold now; Archive is the
            // daily conversation store, which on a working install runs to months of
            // history that nothing in Control could reach before 0.5.72.
            HStack(spacing: 12) {
                COSViewSwitch("Message view", selection: $messagesSubview,
                              options: MessagesSubview.allCases.map { COSViewOption($0, $0.title) }, showsLabel: false)
                .fixedSize()
                .onChange(of: messagesSubview) { _, next in
                    selectedTurnID = nil
                    // Switching Recent/Archive must also unwind the archive drill-
                    // through, or an open day would survive the switch and render
                    // under the Recent tab.
                    selectedArchiveDate = nil
                    selectedArchiveChat = nil
                    model.closeArchiveDay()
                    model.closeArchiveChat()
                    if next == .archive {
                        if model.archiveDays.isEmpty { Task { await model.loadArchiveDays() } }
                        runPendingArchiveSearch()
                    }
                }

                // ONE box for both surfaces. Recent filters as you type because
                // it is a handful of turns in memory; the archive is a real scan
                // of months, so it still runs on Return.
                TextField("Search recent and archive", text: $model.archiveQuery)
                    .textFieldStyle(.plain)
                    .cosField()
                    .frame(maxWidth: 360)
                    .onSubmit { Task { await model.runArchiveSearch() } }
                if model.archiveSearching { ProgressView().controlSize(.small) }
                if !model.archiveQuery.isEmpty {
                    Button("Clear") { model.clearArchiveSearch() }
                        .buttonStyle(COSTextButtonStyle())
                }
                // The one control in Control that spends model tokens. It
                // lives beside the search it governs rather than in the
                // toolbar, and it carries its cost in its own tooltip.
                Toggle("Meaning", isOn: Binding(
                    get: { model.semanticSearchEnabled },
                    set: { model.setSemanticSearchEnabled($0) }
                ))
                .toggleStyle(COSCheckStyle())
                .font(COSType.body(11))
                // Each concatenated chunk is a whole clause on purpose: a
                // phrase split across the + never appears in the source, so a
                // pin on it would be asserting where the line happens to wrap.
                .help("Search by meaning uses your Claude usage. "
                      + "Off is keyword only, with no model calls. "
                      + "On, Control offers it when a search comes up thin, "
                      + "and only asks when you tap. Up to 25 a day.")
                Spacer(minLength: 0)
                if !model.status.dropIt.available {
                    Button("Prep drafts") { showDetachedPrepDrafts = true }
                        .buttonStyle(TodayLinkStyle(size: 12))
                }
            }
            .padding(.horizontal, 22)
            messageSearchCrossing
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 8)
            // 0.5.371: the pinned COS chat's row, above Recent and never in Archive, only while the server has Drop it on. The
            // list under it is unchanged (Tests/drop-it-pins.py holds its text).
            if messagesSubview == .recent, model.status.dropIt.available {
                DropItPinnedRow(store: model.dropIt, open: openDropItChat)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 4)
            }

            // 0.5.343: the turns build in place on first load (COSBuildUp); the chain is today's.
            COSBuildUp(.list(6), tune: .messages, loading: model.recentGlassesStatus == .loading, landed: !model.recentMessages.isEmpty,
                       interrupted: messagesSubview == .archive, failed: [.error, .unauthorized, .serverStopped].contains(model.recentGlassesStatus), label: "Loading messages") {
                VStack(spacing: 0) {
            if messagesSubview == .archive {
                archiveBody
            } else if model.recentGlassesStatus == .loading {
                centeredProgress("Loading messages…")
            } else if model.recentMessages.isEmpty {
                emptyState(.messages, text: messagesEmptyCopy)
            } else if visibleRecentMessages.isEmpty {
                emptyState(.messages, text: recentMissCopy)
            } else {
                // 0.5.374: no legend line. Routine and Task explain themselves on hover (originTitle).
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleRecentMessages) { turn in
                            Button {
                                selectedTurnID = turn.id
                            } label: {
                                messageRow(turn)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
                }
            }
        }
    }

    private var speakersList: some View {
        VStack(spacing: 0) {
            sectionHeader(
                section: .speakers,
                title: speakerSubview.headerTitle,
                detail: speakerDirectoryDetail,
                refresh: {
                    Task { await loadSpeakerSubview(speakerSubview, refresh: true) }
                },
                refreshDisabled: speakerRefreshDisabled,
                refreshTitle: speakerRefreshTitle,
                refreshProminent: speakerSubview == .meetings && model.meetingsRefreshNeeded
            )

            HStack(spacing: 12) {
                COSViewSwitch("Speaker view", selection: $speakerSubview,
                              options: SpeakerSubview.allCases.map { COSViewOption($0, $0.title) }, showsLabel: true)
                .fixedSize()
                .onChange(of: speakerSubview) { _, next in
                    selectedVoiceName = nil
                    selectedSpeakerSessionID = nil
                    model.closeSpeakerReview()
                    // A naming or discard result belongs to the view it happened in.
                    model.addVoiceResult = nil
                    Task { await loadSpeakerSubview(next, refresh: false) }
                }

                if speakerSubview == .voices {
                    TextField("Search voices", text: $voiceSearch)
                        .textFieldStyle(.plain)
                        .cosField()
                        .frame(maxWidth: 280)
                        .accessibilityLabel("Search enrolled voices")
                    COSDropdown("Sort voices", selection: $voiceSort,
                                options: VoiceDirectorySort.allCases.map { COSDropdownOption($0, $0.title) },
                                showsLabel: false, icon: "arrow.up.arrow.down")
                    .fixedSize()
                    .help("Needs attention puts voices with meetings to review first. Lowest confidence puts the weakest profiles with enough matched speech first.")
                } else if speakerSubview == .meetings {
                    Toggle("Hide reviewed", isOn: Binding(
                        get: { model.hideReviewedMeetings },
                        set: { model.setHideReviewed($0) }
                    ))
                    .toggleStyle(COSCheckStyle())
                    .font(COSType.body(11))
                    .help("Keep finished meetings off the list while you work through names.")
                    COSDropdown("Sort meetings", selection: Binding(
                        get: { model.meetingReviewSort },
                        set: { model.setMeetingReviewSort($0) }
                    ), options: MeetingReviewSort.allCases.map { COSDropdownOption($0, $0.title) },
                        showsLabel: false, icon: "arrow.up.arrow.down")
                    .fixedSize()
                    .help("Needs review first is the naming queue. Newest or oldest reads the list by capture time instead.")
                }
                Spacer()
            }
            .controlSize(.small)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(COSPalette.card.opacity(0.42))
            .overlay(alignment: .bottom) { Divider() }

            switch speakerSubview {
            case .meetings: meetingsToReviewList
            case .samples: voiceSamplesPane
            case .voices: voiceDirectoryList
            }
        }
    }

    private var speakerRefreshDisabled: Bool {
        switch speakerSubview {
        case .meetings: model.meetingsLoading
        case .samples: model.extAudioLoading
        case .voices: model.voiceDirectoryLoading
        }
    }

    /// One loader per view, shared by the picker, the pane's Refresh and opening the
    /// section, so the three cannot drift apart. Samples reload the held sessions and
    /// the grouped voices together (loadExtAudio awaits loadHeldGroups).
    private func loadSpeakerSubview(_ view: SpeakerSubview, refresh: Bool) async {
        switch view {
        case .meetings: await model.loadReviewableMeetings()
        case .samples:
            await model.loadExtAudio()
            // The directory's names back the "Adds to" hint while naming a voice.
            if model.voiceDirectory.isEmpty { await model.loadVoiceDirectory() }
        case .voices: await model.loadVoiceDirectory(refresh: refresh)
        }
    }

    private var speakerDirectoryDetail: String {
        if speakerSubview == .samples { return heldSamplesDetail }
        if speakerSubview == .meetings {
            if model.reviewableMeetings.isEmpty {
                return "Choose a saved meeting to name its voices."
            }
            var parts = ["\(model.reviewableMeetings.count) recent saved meetings"]
            let unnamed = model.reviewableMeetings.filter {
                if case .needsNames = model.voiceTag(for: $0) { return true }
                return false
            }.count
            let fresh = model.reviewableMeetings.filter { model.isNewReviewableMeeting($0.sessionId) }.count
            let done = model.reviewableMeetings.filter {
                if case .reviewed = model.voiceTag(for: $0) { return true }
                return false
            }.count
            if unnamed > 0 { parts.append("\(unnamed) still need names") }
            if done > 0 { parts.append("\(done) reviewed") }
            if fresh > 0 { parts.append("\(fresh) new") }
            return parts.joined(separator: " · ")
        }
        if model.voiceDirectory.isEmpty { return "Enrolled identities and cross-meeting evidence." }
        if model.voiceDirectoryRouteAvailable == false {
            return "\(model.voiceDirectory.count) enrolled profiles · history unavailable on this server"
        }
        let review = model.voiceDirectory.reduce(0) { $0 + $1.reviewMeetingCount }
        let samples = model.voiceDirectory.reduce(0) { $0 + $1.embeddings }
        return "\(formatted(model.voiceDirectory.count)) enrolled · \(formatted(samples)) sample\(samples == 1 ? "" : "s") · \(formatted(review)) review occurrence\(review == 1 ? "" : "s")"
    }

    /// The Samples to review hero line: the counts at a glance, like the other two views.
    private var heldSamplesDetail: String {
        if model.heldGroupsState == nil { return "Asking the server what it is holding." }
        if model.heldGroupsState == "error" { return "Held voices could not be grouped. The card says why." }
        if model.extAudioLoadFailed && !heldGroupsUsable { return "Held audio could not be read. Refresh to try again." }
        if heldGroupsUsable {
            let voices = model.heldGroups.count
            let loose = model.heldLoose.count
            if voices == 0 && loose == 0 { return "Unrecognized voices wait here for 72 hours." }
            return "\(formatted(voices)) held voice\(voices == 1 ? "" : "s") · \(formatted(loose)) loose sample\(loose == 1 ? "" : "s") · kept 72 hours"
        }
        let sessions = model.extAudioSessions.count
        if sessions == 0 { return "Unrecognized voices wait here for 72 hours." }
        return "\(formatted(sessions)) unrecognized session\(sessions == 1 ? "" : "s") · kept 72 hours"
    }

    /// ADD A VOICE — the explicit surface for creating a NET-NEW profile.
    ///
    /// Naming an unidentified voice inside a meeting review already worked, but
    /// it can only ever rename a voice the system has already separated out. A
    /// user whose whole transcript came back `[Ext]` has nothing to rename and no
    /// reason to know the glasses voice command exists. Chelsie hit exactly that
    /// on 2026-08-24: latest server, model installed, 170 lines, all Ext.
    ///
    /// The audio is real meeting audio the server is already holding for 72
    /// hours, so this teaches from the same material a review would.
    ///
    /// Three things are stated before the user commits, all server behaviour and
    /// none of them guesses:
    ///   - a held session can contain MORE THAN ONE unknown speaker
    ///   - a successful enrolment CONSUMES the audio; there is no undo
    ///   - the window closes, and the countdown is the server's own
    /// Rows shown at natural height before the list starts scrolling in place.
    private static let extAudioInlineRowLimit = 5
    /// Floor for the scrolling list once the limit is passed (0.5.222). The card has its
    /// own view now, so the list takes the height the window has instead of a fixed 250;
    /// Rows are 53 to 88 pt, so the floor keeps at least one visible in a short window,
    /// and the window's content clamp keeps even that from pushing the toolbar off.
    private static let extAudioListMinHeight: CGFloat = 88

    /// Says how many are held once the list is capped, because a scrolling box
    /// hides its own length and "some audio" is not an amount.
    private var extAudioLead: String {
        let count = model.extAudioSessions.count
        if count > Self.extAudioInlineRowLimit {
            return "\(count) unrecognized sessions the server is holding. Naming one creates a new voice from it."
        }
        return "Unrecognized audio the server is holding. Naming a session creates a new voice from it."
    }

    @ViewBuilder
    private var addVoiceSection: some View {
        // 0.5.221 — the card speaks the gotcos vocabulary the rest of the window
        // uses (Miles, 2026-09-13: "the blue links are kinda odd"): card fill and
        // hairline, Fraunces title, DM Sans prose, JetBrains Mono for counts, COS
        // chips and text actions instead of system link buttons. Every color is
        // an adaptive COSPalette token, so light and dark both hold.
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9).fill(COSPalette.gold.opacity(0.16))
                    Image(systemName: "person.badge.plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(COSPalette.accent)
                }
                .frame(width: 34, height: 34)
                Text("Add a voice").font(COSType.display(18, weight: .medium))
                Spacer()
                // The pane hero's Refresh reloads this view (0.5.222); a second one on the
                // card was two buttons doing one thing.
                if model.extAudioLoading && model.heldGroupsState != nil { ProgressView().controlSize(.small) }
            }

            if let result = model.addVoiceResult {
                addVoiceNotice(result)
            }
            if model.heldNamingAvailable {
                heldNamingStatusBar
            } else if model.heldGroupsState != nil {
                Text("Update the COS server to 6.46.0 or newer to preview, apply and undo meeting labels.")
                    .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
            }

            // 0.5.219 — a server that groups held voices (6.45.4) gets the grouped
            // panel; an older one keeps the per-session rows below, unchanged.
            // 0.5.222 — until the grouping route has answered at all, the per-session
            // rows are a guess, not a fallback: their Name uses enroll-ext, the path that
            // wrote one household voice into two profiles on 2026-09-12. Say it is loading.
            if model.heldGroupsState == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Grouping held voices…")
                        .font(COSType.body(12)).foregroundStyle(COSPalette.muted)
                }
                .padding(.vertical, 6)
            } else if heldGroupsUsable {
                heldGroupsBody
            } else if model.extAudioSessions.isEmpty {
                heldGroupsFallbackNote
                Text(model.extAudioError
                     ?? "No unrecognized audio is being held. Record a meeting, then come back within 72 hours.")
                    .font(COSType.body(12)).foregroundStyle(COSPalette.muted)
            } else {
                heldGroupsFallbackNote
                Text(extAudioLead)
                    .font(COSType.body(12)).foregroundStyle(COSPalette.muted)
                // Said BEFORE the list (0.5.222): a short window clips the bottom of the
                // card first, and this is the only line that says naming uses the audio up.
                Text("A session can hold more than one unknown speaker, and naming it uses up the audio.")
                    .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                // BOUNDED, ALWAYS. The server holds unrecognized audio for 72 hours, so a
                // busy week is dozens of sessions. Until 0.5.222 this card sat OUTSIDE the
                // voice directory's ScrollView, and an uncapped ForEach grew the layout past
                // the window and carried the section header, the view picker and the
                // breadcrumbs off screen (production, 2026-08-26, 30+ held sessions). Short
                // lists keep their natural height; long ones scroll in place in the card's
                // own view, above a floor of about one row.
                VStack(alignment: .leading, spacing: 0) {
                    if model.extAudioSessions.count > Self.extAudioInlineRowLimit {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(model.extAudioSessions) { session in
                                    heldRowDivider
                                    addVoiceRow(session)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: Self.extAudioListMinHeight, maxHeight: .infinity)
                    } else {
                        ForEach(model.extAudioSessions) { session in
                            heldRowDivider
                            addVoiceRow(session)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(COSPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.line, lineWidth: 1))
        .frame(maxWidth: 980)
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    /// SAMPLES TO REVIEW (0.5.222): Add a voice alone in its own view, so its list fills
    /// the pane instead of competing with the voice directory for the window's height.
    private var voiceSamplesPane: some View {
        addVoiceSection
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// A result or a reason, set on the card's raised strip rather than as loose
    /// grey text, so it reads as the answer to what was just done.
    private func addVoiceNotice(_ text: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(COSPalette.accent)
            Text(text)
                .font(COSType.body(11.5))
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(COSPalette.raised, in: RoundedRectangle(cornerRadius: 8))
    }

    /// The hairline between rows inside the Add-a-voice card.
    private var heldRowDivider: some View {
        Rectangle().fill(COSPalette.line).frame(height: 1)
    }

    /// Width of the Listen column, so play controls line up down the list.
    private static let heldListenColumnWidth: CGFloat = 136

    // ── 0.5.219 — held voices grouped by who they sound like ────────────────
    //
    // Miles, 2026-09-12: "group those samples together… clump users together so
    // that we're not constantly having to train… ability to throw out those
    // samples." A row is a VOICE across meetings, not a session; a suggested
    // name is one click; the loose samples that match nothing can be thrown out
    // or, hearing a real person in one, named on their own.

    /// Rows shown at natural height before the list starts scrolling in place.
    private static let heldGroupInlineRowLimit = 4
    /// Same floor as `extAudioListMinHeight`. The fixed 300 this replaced left the card
    /// taller than a 680-point window once it sat above the directory (Miles, 2026-09-13).
    private static let heldGroupListMinHeight: CGFloat = 88

    /// The grouped view stands in for the per-session rows only when the server
    /// answered the route AND could actually group what it holds. With the
    /// speaker model not loaded (or every sample still being read) the grouped
    /// answer is empty while wavs sit on disk; then the sessions stay visible
    /// and `heldGroupsFallbackNote` says why (QA 2026-09-12).
    private var heldGroupsUsable: Bool {
        model.heldGroupsState == "ready" && !(model.heldGroupsEmbedded == 0 && model.heldGroupsSamples > 0)
    }

    @ViewBuilder
    private var heldGroupsFallbackNote: some View {
        if model.heldGroupsState == "error", let error = model.heldGroupsError {
            addVoiceNotice("Voices could not be grouped: \(error)")
        } else if model.heldGroupsState == "ready", model.heldGroupsEmbedded == 0, model.heldGroupsSamples > 0 {
            addVoiceNotice(model.heldGroupsSpeakerModel
                 ? "\(model.heldGroupsSamples) held samples are still being read for grouping. Refresh in a moment."
                 : "\(model.heldGroupsSamples) held samples cannot be grouped yet: the speaker model is not loaded on this Mac (Run checks shows it). The sessions are listed below.")
        }
    }

    private var heldGroupsLead: String {
        let voices = model.heldGroups.count
        let loose = model.heldLoose.count
        let pending = model.heldGroupsPending
        if voices == 0 && loose == 0 {
            return pending > 0
                ? "Reading \(pending) held sample\(pending == 1 ? "" : "s"). Refresh in a moment."
                : "No unrecognized audio is being held. Record a meeting, then come back within 72 hours."
        }
        var parts: [String] = []
        if voices > 0 { parts.append("\(voices) voice\(voices == 1 ? "" : "s") the server is holding, grouped by who they sound like across meetings.") }
        if loose > 0 {
            let suggested = model.heldLoose.filter { $0.suggestion != nil }.count
            parts.append("\(loose) loose sample\(loose == 1 ? "" : "s") to review individually\(suggested > 0 ? ", \(suggested) with a suggestion" : "").")
        }
        if pending > 0 { parts.append("\(pending) still being read.") }
        if model.heldGroupsUnusable > 0 { parts.append("\(model.heldGroupsUnusable) could not be read and will expire with the window.") }
        // Naming needs the model on the server side; listening and discarding do not.
        if !model.heldGroupsSpeakerModel { parts.append("The speaker model is not loaded on this Mac (Run checks shows it): voices can be heard and discarded, not named yet.") }
        return parts.joined(separator: " ")
    }

    @ViewBuilder
    private var heldGroupsBody: some View {
        let rows = model.heldGroups.count + model.heldLoose.count
        VStack(alignment: .leading, spacing: 10) {
            Text(heldGroupsLead)
                .font(COSType.body(12)).foregroundStyle(COSPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            // The explanation stays above the scrolling rows, including an empty window after Apply.
            if rows > 0 {
                Text(model.heldNamingAvailable
                     ? "Preview first. Apply adds voice samples, labels matching segments in their own meetings, and uses up the audio. Discarding throws the audio out."
                     : "Listen to or discard held audio. Naming needs server 6.46.0 or newer.")
                    .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
            }
            if rows > Self.heldGroupInlineRowLimit {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { heldGroupRows }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: Self.heldGroupListMinHeight, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) { heldGroupRows }
            }
        }
        // After a naming or a discard the samples under every cursor are gone;
        // start each row over rather than land on a sample nobody heard.
        .onChange(of: model.heldGroupsGeneration) { _, _ in
            heldGroupCursor = [:]
            confirmingHeldDiscard = nil
        }
    }

    @ViewBuilder
    private var heldGroupRows: some View {
        ForEach(model.heldGroups) { group in
            heldRowDivider
            heldGroupRow(group)
        }
        ForEach(model.heldLoose) { current in
            heldRowDivider
            heldLooseRow(current)
        }
    }

    @ViewBuilder
    private func heldGroupRow(_ group: HeldVoiceGroup) -> some View {
        let meetings = group.sessions.count
        HStack(alignment: .center, spacing: 14) {
            heldMembersListenControl(key: group.id, members: group.playOrder, voice: "heldgroup:\(group.id)")
                .frame(width: Self.heldListenColumnWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(group.sampleCount) sample\(group.sampleCount == 1 ? "" : "s")")
                        .font(COSType.body(13, weight: .semibold))
                    Text("\(meetings) MEETING\(meetings == 1 ? "" : "S")")
                        .font(COSType.mono(9.5)).tracking(0.6)
                        .foregroundStyle(COSPalette.muted)
                }
                if let name = group.suggestionName {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(group.suggestionTier == "high" ? "Sounds like" : "May be")
                            .font(COSType.body(11.5)).foregroundStyle(COSPalette.muted)
                        Text(name)
                            .font(COSType.body(11.5, weight: .semibold)).foregroundStyle(COSPalette.accent)
                        Text(group.suggestionOf > 0
                             ? "\(Int((group.suggestionSimilarity * 100).rounded()))% · \(group.suggestionAgreeing) of \(group.suggestionOf) samples agree"
                             : "\(Int((group.suggestionSimilarity * 100).rounded()))%")
                            .font(COSType.mono(9.5)).monospacedDigit()
                            .foregroundStyle(COSPalette.muted)
                    }
                    .lineLimit(1)
                }
                if group.ownerCaution {
                    Text("Also close to the owner voice. Listen carefully.")
                        .font(COSType.body(10.5)).foregroundStyle(COSPalette.accent)
                }
                if let note = model.playbackNote, note.voice == "heldgroup:\(group.id)" {
                    Text(note.text).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            heldGroupActions(group)
        }
        .padding(.vertical, 12)
    }

    /// Both suggestion tiers open the same read-only preview before Apply.
    @ViewBuilder
    private func heldGroupActions(_ group: HeldVoiceGroup) -> some View {
        HStack(spacing: 8) {
            if let name = group.suggestionName, model.namingHeldGroup != group.id, confirmingHeldDiscard != group.id {
                Button("Add to \(name)") { Task { await model.nameHeld(group.members, as: name) } }
                    .buttonStyle(COSPrimaryButtonStyle())
                    .disabled(model.addVoiceBusy || !model.heldGroupsSpeakerModel || !model.heldNamingAvailable)
            }
            heldActionRow(key: group.id, members: group.members, count: group.sampleCount)
        }
    }

    @ViewBuilder
    private func heldLooseRow(_ current: HeldSampleRef) -> some View {
        HStack(alignment: .center, spacing: 14) {
            heldMembersListenControl(key: current.id, members: [current], voice: "heldloose:\(current.id)")
                .frame(width: Self.heldListenColumnWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text("Loose sample").font(COSType.body(13, weight: .semibold))
                if let suggestion = current.suggestion {
                    Text("Sounds like \(suggestion.name) · \(Int((suggestion.similarity * 100).rounded()))%")
                        .font(COSType.body(11.5, weight: .medium)).foregroundStyle(COSPalette.accent)
                    Text("\(suggestion.agreeing) voice samples agree")
                        .font(COSType.mono(9.5)).foregroundStyle(COSPalette.muted)
                    if suggestion.ownerCaution {
                        Text("Also close to the owner voice. Listen carefully.")
                            .font(COSType.body(10.5)).foregroundStyle(COSPalette.accent)
                    }
                } else {
                    Text("No existing voice suggestion").font(COSType.body(11.5)).foregroundStyle(COSPalette.muted)
                }
                Text(Self.heldSampleLabel(current))
                    .font(COSType.mono(10)).foregroundStyle(COSPalette.muted)
                if let note = model.playbackNote, note.voice == "heldloose:\(current.id)" {
                    Text(note.text).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 7) {
                if let suggestion = current.suggestion, model.namingHeldGroup != "loose:\(current.id)", confirmingHeldDiscard != "loose:\(current.id)" {
                    Button("Add to \(suggestion.name)") { Task { await model.nameHeld([current], as: suggestion.name) } }
                        .buttonStyle(COSPrimaryButtonStyle())
                        .disabled(model.addVoiceBusy || !model.heldGroupsSpeakerModel || !model.heldNamingAvailable)
                }
                heldActionRow(key: "loose:\(current.id)", members: [current], count: 1)
            }
        }
        .padding(.vertical, 12)
        .accessibilityIdentifier("held-sample-\(current.id)")
    }

    private var heldNamingOverlayOpen: Bool {
        model.heldNamingShowReview || heldNamingResultOpen || heldNamingHistoryOpen
    }

    private func closeHeldNamingOverlay() {
        if model.heldNamingShowReview { model.cancelHeldNamingPreview() }
        heldNamingResultOpen = false
        heldNamingHistoryOpen = false
    }

    @ViewBuilder
    private var heldNamingStatusBar: some View {
        HStack(spacing: 10) {
            let interrupted = model.heldNamingBatches.filter(\.needsReview).count
            if interrupted > 0 {
                Button("Review \(interrupted) interrupted naming\(interrupted == 1 ? "" : "s")") { heldNamingHistoryOpen = true }
                    .buttonStyle(COSQuietButtonStyle())
            } else if !model.heldNamingBatches.isEmpty {
                Button("Recent naming (\(model.heldNamingBatches.count))") { heldNamingHistoryOpen = true }
                    .buttonStyle(COSQuietButtonStyle())
            }
            if let receipt = model.heldNamingResult {
                Button(receipt.kind == "undone" ? "Undo result" : "Naming result") { heldNamingResultOpen = true }
                    .buttonStyle(COSTextButtonStyle())
                if let handle = receipt.undoHandle, receipt.kind != "undone" || receipt.partial {
                    Button("Undo labels") { heldNamingUndoHandle = handle }
                        .buttonStyle(COSQuietButtonStyle())
                        .disabled(model.addVoiceBusy || !model.heldNamingAvailable)
                }
            }
            if let error = model.heldNamingHistoryError {
                Text(error).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
            if model.heldLoose.count > 1 {
                if confirmingHeldDiscard == "loose-all" {
                    Button("Discard all \(model.heldLoose.count)?") {
                        confirmingHeldDiscard = nil
                        Task { await model.discardHeld(model.heldLoose) }
                    }
                    .buttonStyle(COSQuietButtonStyle(tone: .destructive))
                    .disabled(model.addVoiceBusy)
                    .keyboardShortcut(.defaultAction)
                    Button("Keep") { confirmingHeldDiscard = nil }.buttonStyle(COSTextButtonStyle()).keyboardShortcut(.cancelAction)
                } else {
                    Button("Discard all loose") { confirmingHeldDiscard = "loose-all" }
                        .buttonStyle(COSTextButtonStyle(tone: .destructive))
                        .disabled(model.addVoiceBusy)
                }
            }
        }
    }

    /// Name (a new person, or an existing one by typing their name) or discard.
    /// Discard is TWO clicks: the audio is gone for good, and a list of rows is
    /// a lot of buttons a cursor can land on by accident.
    @ViewBuilder
    private func heldActionRow(key: String, members: [HeldSampleRef], count: Int) -> some View {
        if model.namingHeldGroup == key {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("Who is this?", text: $heldGroupName)
                        .textFieldStyle(.plain)
                        .cosField()
                        .frame(width: 190)
                        .onSubmit { commitHeldName(members) }
                    Button("Preview") { commitHeldName(members) }
                        .buttonStyle(COSPrimaryButtonStyle())
                        .disabled(model.addVoiceBusy || !model.heldGroupsSpeakerModel || !model.heldNamingAvailable
                                  || heldGroupName.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                    Button("Cancel") {
                        model.namingHeldGroup = nil
                        heldGroupName = ""
                    }
                    .buttonStyle(COSTextButtonStyle())
                    if model.addVoiceBusy { ProgressView().controlSize(.small) }
                }
                nameHint(heldGroupName) { heldGroupName = $0 }
            }
        } else if confirmingHeldDiscard == key {
            HStack(spacing: 8) {
                Text("Discard \(count) sample\(count == 1 ? "" : "s")?")
                    .font(COSType.body(11.5)).foregroundStyle(COSPalette.muted)
                Button("Discard") {
                    confirmingHeldDiscard = nil
                    Task { await model.discardHeld(members) }
                }
                .buttonStyle(COSQuietButtonStyle(tone: .destructive))
                .disabled(model.addVoiceBusy)
                .keyboardShortcut(.defaultAction)
                Button("Keep") { confirmingHeldDiscard = nil }
                    .buttonStyle(COSTextButtonStyle()).keyboardShortcut(.cancelAction)
            }
        } else {
            HStack(spacing: 8) {
                Button(count == 1 ? "Name this sample" : "Name this voice") {
                    model.namingHeldGroup = key
                    heldGroupName = ""
                }
                .buttonStyle(COSQuietButtonStyle())
                .disabled(model.addVoiceBusy || !model.heldGroupsSpeakerModel || !model.heldNamingAvailable)
                Button("Discard") { confirmingHeldDiscard = key }
                    .buttonStyle(COSTextButtonStyle(tone: .destructive))
                    .disabled(model.addVoiceBusy)
            }
        }
    }

    /// Match the server's compatibility normalization and case-folded name lookup.
    /// Ambiguous duplicates cannot be treated as a unique existing profile.
    @ViewBuilder
    private func nameHint(_ typed: String, fill: @escaping @MainActor (String) -> Void) -> some View {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count >= 2 {
            let folded = name.precomposedStringWithCompatibilityMapping.lowercased()
            let matches = model.voiceDirectory.filter { $0.name.precomposedStringWithCompatibilityMapping.lowercased() == folded }
            let exact = matches.count == 1 ? matches.first : nil
            let near = matches.isEmpty
                ? Array(model.voiceDirectory.filter { $0.name.localizedCaseInsensitiveContains(name) }.prefix(3))
                : []
            // Two lines, not one: squeezed beside the chips, the sentence wrapped mid-phrase.
            VStack(alignment: .leading, spacing: 4) {
                if matches.count > 1 {
                    Text("Several stored voices share this spelling. Resolve the duplicate names before applying.")
                } else if let exact {
                    Text("Adds to \(exact.name), who has \(exact.embeddings) sample\(exact.embeddings == 1 ? "" : "s").")
                    if exact.embeddings >= 40 { Text("At the 40-sample limit, the server chooses which voice samples to keep.") }
                    if exact.isOwner { Text("This is your owner voice. Preview requires owner verification.") }
                } else {
                    Text("Creates a new voice.")
                    if !near.isEmpty {
                        HStack(spacing: 6) {
                            Text("Did you mean")
                            ForEach(near) { person in
                                Button(person.name) { fill(person.name) }
                                    .buttonStyle(COSQuietButtonStyle())
                            }
                        }
                    }
                }
            }
            .font(COSType.body(10.5))
            .foregroundStyle(COSPalette.muted)
        }
    }

    private func commitHeldName(_ members: [HeldSampleRef]) {
        let name = heldGroupName
        Task {
            await model.nameHeld(members, as: name)
            // Keep what was typed when the server refused (a sentence for a name,
            // a set that is not one voice): the field closes only on success.
            if model.namingHeldGroup == nil { heldGroupName = "" }
        }
    }

    /// "Sep 12, 3:41 PM · chunk 9" for a `meeting_<ms>_<rand>` session, else the raw id.
    static func heldSampleLabel(_ ref: HeldSampleRef) -> String {
        let parts = ref.sessionId.split(separator: "_")
        if parts.count >= 2, parts[0] == "meeting", let ms = Double(parts[1]), ms > 1_000_000_000_000 {
            let date = Date(timeIntervalSince1970: ms / 1000)
            let f = DateFormatter()
            f.dateFormat = "MMM d, h:mm a"
            return "\(f.string(from: date)) · chunk \(ref.chunkIndex)"
        }
        return "\(ref.sessionId) · chunk \(ref.chunkIndex)"
    }

    /// Play or stop one held sample and step through the rest: the one Listen
    /// control for held groups, loose samples and held sessions.
    private func heldListenStrip(
        playing: Bool,
        position: Int,
        total: Int,
        play: @escaping @MainActor () -> Void,
        previous: @escaping @MainActor () -> Void,
        next: @escaping @MainActor () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Button(action: play) {
                Image(systemName: playing ? "stop.fill" : "play.fill")
            }
            .buttonStyle(COSIconButtonStyle(size: 28, prominent: playing))
            .help(playing ? "Stop" : "Listen to this sample")
            .accessibilityLabel(playing ? "Stop" : "Listen to sample \(position) of \(total)")
            Button(action: previous) { Image(systemName: "chevron.left") }
                .buttonStyle(COSIconButtonStyle(size: 20))
                .help("Previous sample")
                .disabled(total < 2)
            Text("\(position) of \(total)")
                .font(COSType.mono(10)).monospacedDigit()
                .foregroundStyle(COSPalette.muted)
                .lineLimit(1)
            Button(action: next) { Image(systemName: "chevron.right") }
                .buttonStyle(COSIconButtonStyle(size: 20))
                .help("Next sample")
                .disabled(total < 2)
        }
    }

    /// The 0.5.218 Listen control over any list of held samples: a group's
    /// members (seed first) or the loose ones. Plays through the shared player.
    @ViewBuilder
    private func heldMembersListenControl(key: String, members: [HeldSampleRef], voice: String) -> some View {
        if members.isEmpty {
            EmptyView()
        } else {
            heldMembersListenControlBody(key: key, members: members, voice: voice)
        }
    }

    @ViewBuilder
    private func heldMembersListenControlBody(key: String, members: [HeldSampleRef], voice: String) -> some View {
        let cursor = min(max(heldGroupCursor[key] ?? 0, 0), members.count - 1)
        let ref = members[cursor]
        let playKey = model.heldGroupSampleKey(ref)
        heldListenStrip(
            playing: model.playingVoice == playKey,
            position: cursor + 1,
            total: members.count,
            play: { model.playHeldGroupSample(ref, voice: voice) },
            previous: {
                model.stopPlayback()
                heldGroupCursor[key] = (cursor - 1 + members.count) % members.count
            },
            next: {
                model.stopPlayback()
                heldGroupCursor[key] = (cursor + 1) % members.count
            }
        )
    }

    @ViewBuilder
    private func addVoiceRow(_ session: ExtAudioSession) -> some View {
        HStack(alignment: .center, spacing: 14) {
            if !session.chunkIndices.isEmpty {
                heldSampleListenControl(session)
                    .frame(width: Self.heldListenColumnWidth, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(session.chunks) sample\(session.chunks == 1 ? "" : "s")")
                    .font(COSType.body(13, weight: .semibold))
                Text("EXPIRES IN \(session.expiresIn.uppercased())")
                    .font(COSType.mono(9.5)).tracking(0.6)
                    .foregroundStyle(COSPalette.muted)
                if let note = model.playbackNote, note.voice == "held:\(session.sessionId)" {
                    Text(note.text).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.addingVoiceSession == session.sessionId {
                addVoiceNameField(session)
            } else {
                Button("Name this voice") { model.addingVoiceSession = session.sessionId }
                    .buttonStyle(COSQuietButtonStyle())
                    .disabled(true)
                    .help("Wait for sample grouping, or update the server to 6.46.0, to preview a name safely.")
            }
        }
        .padding(.vertical, 12)
    }

    /// 0.5.218 — Listen before naming: play one held chunk, step through the rest.
    /// Shown only when the server reported chunk indices, so the button never
    /// appears where the click would fail (an older server hides it).
    @ViewBuilder
    private func heldSampleListenControl(_ session: ExtAudioSession) -> some View {
        let indices = session.chunkIndices
        let cursor = min(max(heldSampleCursor[session.sessionId] ?? 0, 0), indices.count - 1)
        let chunkIndex = indices[cursor]
        let key = model.heldSampleKey(session.sessionId, chunkIndex: chunkIndex)
        heldListenStrip(
            playing: model.playingVoice == key,
            position: cursor + 1,
            total: indices.count,
            play: { model.playHeldSample(session, chunkIndex: chunkIndex) },
            previous: {
                model.stopPlayback()
                heldSampleCursor[session.sessionId] = (cursor - 1 + indices.count) % indices.count
            },
            next: {
                model.stopPlayback()
                heldSampleCursor[session.sessionId] = (cursor + 1) % indices.count
            }
        )
    }

    @ViewBuilder
    private func addVoiceNameField(_ session: ExtAudioSession) -> some View {
        HStack(spacing: 8) {
            TextField("Who is this?", text: $addVoiceName)
                .textFieldStyle(.plain)
                .cosField()
                .frame(width: 190)
                .onSubmit { commitAddVoice(session) }
            Button("Save") { commitAddVoice(session) }
                .buttonStyle(COSPrimaryButtonStyle())
                .disabled(model.addVoiceBusy
                          || addVoiceName.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
            Button("Cancel") {
                model.addingVoiceSession = nil
                addVoiceName = ""
            }
            .buttonStyle(COSTextButtonStyle())
            if model.addVoiceBusy { ProgressView().controlSize(.small) }
        }
    }

    private func commitAddVoice(_ session: ExtAudioSession) {
        let name = addVoiceName
        Task {
            await model.addVoice(named: name, from: session.sessionId)
            addVoiceName = ""
        }
    }

    @ViewBuilder
    private var voiceDirectoryList: some View {
        // 0.5.343: the directory builds in place on first load (COSBuildUp); the chain is today's.
        COSBuildUp(.list(6), tune: .voices, loading: model.voiceDirectoryLoading && model.voiceDirectory.isEmpty, landed: !model.voiceDirectory.isEmpty,
                   failed: model.voiceDirectoryError != nil, label: "Building the voice directory") {
        if model.voiceDirectoryLoading && model.voiceDirectory.isEmpty {
            centeredProgress("Building the voice directory…")
        } else if model.voiceDirectory.isEmpty {
            // A ZERO-PROFILE USER IS WHO NEEDS ADD A VOICE MOST. An empty state that only
            // explained the problem is what sent Chelsie to Discord instead of to the fix
            // (2026-08-24). The card has its own view now (0.5.222), so this state names it
            // and opens it in one click. A failed load is not "nobody enrolled": it retries.
            VStack(spacing: 14) {
                sectionGlyph(.speakers, large: true)
                if model.voiceDirectoryLoadFailed {
                    Text("The voice directory could not be loaded.")
                        .font(COSType.body(12.5, weight: .medium))
                    Text(model.voiceDirectoryError ?? "The helper did not answer.")
                        .font(COSType.body(12))
                        .foregroundStyle(COSPalette.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                    Button("Retry") { Task { await model.loadVoiceDirectory(refresh: true) } }
                        .buttonStyle(COSQuietButtonStyle())
                } else {
                    Text("No voice profiles are enrolled yet.")
                        .font(COSType.body(12.5, weight: .medium))
                    Text("Voices the glasses did not recognize are held for 72 hours under " + SpeakerSubview.samples.title + ". Listen to one and name it to start a profile, or say \"enroll my voice\" on the glasses.")
                        .font(COSType.body(12))
                        .foregroundStyle(COSPalette.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                    Button("Open " + SpeakerSubview.samples.title) { speakerSubview = .samples }
                        .buttonStyle(COSPrimaryButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(30)
        } else {
            VStack(spacing: 0) {
                if let error = model.voiceDirectoryError {
                    directoryNotice(error, stale: model.voiceDirectoryRouteAvailable != false)
                }
                if model.voiceDirectoryUnresolvedMeetings > 0 {
                    directoryNotice(
                        "\(formatted(model.voiceDirectoryUnresolvedSegments)) unidentified segments remain local to \(formatted(model.voiceDirectoryUnresolvedMeetings)) meeting\(model.voiceDirectoryUnresolvedMeetings == 1 ? "" : "s"). They are not treated as one person.",
                        stale: false
                    )
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        voiceDirectoryColumnHeader
                        ForEach(visibleVoices) { person in
                            Button { selectedVoiceName = person.name } label: {
                                voiceDirectoryRow(person)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(voiceAccessibilityLabel(person))
                            .accessibilityHint("Open voice history")
                            Rectangle().fill(COSPalette.line).frame(height: 1).padding(.leading, 52)
                        }
                        if visibleVoices.isEmpty {
                            VStack(spacing: 10) {
                                Text("No voices match \u{201C}\(voiceSearch)\u{201D}.")
                                    .font(COSType.body(12)).foregroundStyle(COSPalette.muted)
                                Button("Clear search") { voiceSearch = "" }
                                    .buttonStyle(COSQuietButtonStyle())
                            }
                            .padding(.vertical, 28)
                        }
                    }
                    // 0.5.353: the voice directory's column, the one its build-up draws in (COSBuildUpColumn.speakers).
                    .cosColumn(.speakers)
                    .padding(.bottom, 22)
                }
            }
        }
        }
    }

    /// Column widths shared by the header and every row, so the two cannot drift apart.
    private static let voiceSamplesColumn: CGFloat = 64
    private static let voiceConfidenceColumn: CGFloat = 86
    private static let voiceCountColumn: CGFloat = 70
    private static let voiceLastSeenColumn: CGFloat = 88
    private static let voiceChevronColumn: CGFloat = 12
    /// Below this many SCORED segments a confident share swings with one segment, so the row
    /// says "thin" and Lowest confidence sorts it after voices with a real basis. A display
    /// and sort choice made in Control, not a server threshold.
    static let confidenceMinimumBasis = 10

    private var voiceDirectoryColumnHeader: some View {
        HStack(spacing: 12) {
            Text("VOICE").frame(maxWidth: .infinity, alignment: .leading)
            Text("SAMPLES").frame(width: Self.voiceSamplesColumn, alignment: .trailing)
                .help("Voiceprints stored in this person's profile.")
            Text("CONFIDENCE").frame(width: Self.voiceConfidenceColumn, alignment: .trailing)
                .help("Share of this voice's scored speech the server matched confidently. Under it: the average match across that speech, marked thin below \(Self.confidenceMinimumBasis) scored segments.")
            Text("MEETINGS").frame(width: Self.voiceCountColumn, alignment: .trailing)
            Text("SEGMENTS").frame(width: Self.voiceCountColumn, alignment: .trailing)
            Text("LAST SEEN").frame(width: Self.voiceLastSeenColumn, alignment: .trailing)
            Color.clear.frame(width: Self.voiceChevronColumn)
        }
        .font(COSType.mono(9, weight: .semibold))
        .foregroundStyle(COSPalette.muted)
        .padding(.vertical, 10)
    }

    private func voiceDirectoryRow(_ person: VoiceDirectoryPerson) -> some View {
        let historyAvailable = model.voiceDirectoryRouteAvailable != false
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(ActivitySection.speakers.tint.opacity(0.12))
                Image(systemName: person.isOwner ? "person.crop.circle.badge.checkmark" : "waveform")
                    .foregroundStyle(ActivitySection.speakers.tint)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(person.name)
                        .font(COSType.body(12.5, weight: .semibold))
                        .lineLimit(1)
                        .layoutPriority(1)
                    if person.isOwner { statusPill("OWNER", tint: COSPalette.green).fixedSize() }
                    if person.needsAttention { statusPill("REVIEW", tint: COSPalette.amber).fixedSize() }
                }
                Text(voiceSourceLine(person))
                    .font(COSType.body(10.5))
                    .foregroundStyle(COSPalette.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Samples come from the profile itself, so they show on any server.
            metric(formatted(person.embeddings), sub: nil, width: Self.voiceSamplesColumn)
            metric(historyAvailable ? confidenceValue(person) : "—", sub: historyAvailable ? confidenceDetail(person) : "update server", width: Self.voiceConfidenceColumn)
            metric(historyAvailable ? formatted(person.meetingCount) : "—", sub: historyAvailable && person.reviewMeetingCount > 0 ? "\(formatted(person.reviewMeetingCount)) review" : nil, width: Self.voiceCountColumn)
            metric(historyAvailable ? formatted(person.assertedSegments) : "—", sub: historyAvailable && person.candidateSegments > 0 ? "+\(formatted(person.candidateSegments)) review" : nil, width: Self.voiceCountColumn)
            metric(historyAvailable ? (person.lastSeen ?? "Never") : "—", sub: nil, width: Self.voiceLastSeenColumn)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(COSPalette.muted)
                .frame(width: Self.voiceChevronColumn)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var meetingsToReviewList: some View {
        Group {
            // 0.5.343: the meetings build in place on first load (COSBuildUp); the chain is today's.
            COSBuildUp(.list(6), tune: .reviewMeetings, loading: model.meetingsLoading, landed: !model.reviewableMeetings.isEmpty, failed: model.reviewError != nil, label: "Loading meetings to review") {
            if model.meetingsLoading {
                centeredProgress("Loading meetings…")
            } else if model.reviewableMeetings.isEmpty {
                emptyState(.speakers, text: model.reviewError ?? "No reviewable meetings yet.")
            } else if model.visibleReviewableMeetings.isEmpty {
                emptyState(.speakers, text: "All recent meetings are reviewed. Turn off Hide reviewed to see them.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.visibleReviewableMeetings) { meeting in
                            Button {
                                voiceParentName = nil
                                selectedSpeakerSessionID = meeting.sessionId
                                model.openSpeakerReview(meeting)
                            } label: {
                                HStack(spacing: 13) {
                                    sectionGlyph(.speakers)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(meeting.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                        Text(meeting.dateLine(clock: model.clockStyle))
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        Text(meeting.countsSummary).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                    meetingStatusTags(meeting)
                                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 46)
                        }
                    }
                    // 0.5.353: Meetings to review's column, the one its build-up draws in (COSBuildUpColumn.speakers).
                    .cosColumn(.speakers)
                    .padding(.bottom, 22)
                }
            }
            }
        }
    }


    // MARK: - Memories (the reviewed prototype, on live data)

    /// The Memories tab is the design prototype Miles reviewed
    /// (wk36_2026/design/cos-control-learning/index.html), hosted in a web view
    /// and fed through the helper: every op the page posts is answered by the
    /// same commands the native panes use. The native panes remain the fallback
    /// when the bundle is absent, so a broken resource copy never blanks the tab.
    @ViewBuilder
    private func memoriesSurface() -> some View {
        if MemoriesWebView.bundleURL != nil {
            MemoriesWebView(model: model, initialView: memoriesOpenView, request: memoriesViewRequest, openSection: { section in select(section) })
        } else {
            memoriesPane()
        }
    }

    // MARK: - Memories (Recent learning · All memories · To review · Knowledge)

    private enum LearningFilter { case recent, toReview }

    @ViewBuilder
    private func memoriesPane() -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                COSViewSwitch("Memories view", selection: $memoriesSubview,
                              options: MemoriesSubview.allCases.map { COSViewOption($0, $0.title) }, showsLabel: true)
                .frame(maxWidth: 460, alignment: .leading)
                .onChange(of: memoriesSubview) { _, next in
                    // A switch unwinds every drill-through, or an open lesson would
                    // survive into Knowledge and render under the wrong segment.
                    selectedContextID = nil
                    selectedLearningID = nil
                    selectedGraphEntityID = nil
                    model.closeContextDetail()
                    model.closeLearningDetail()
                    model.closeGraphEntity()
                    Task { await loadMemoriesSubview(next) }
                }
                Spacer()
                // 0.5.327: the fallback's way to the cue review (the page has its own two entries).
                if model.meetingAsk.cueVerdicts.available != false {
                    Button("Cues to rate") { model.openCueReview(.toRate) }.buttonStyle(COSQuietButtonStyle())
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) { Divider() }
            switch memoriesSubview {
            case .allMemories: contextList(kind: "memory")
            case .recentLearning: learningList(filter: .recent)
            case .toReview: learningList(filter: .toReview)
            case .knowledge: knowledgePane()
            }
        }
    }

    private func loadMemoriesSubview(_ view: MemoriesSubview? = nil) async {
        switch view ?? memoriesSubview {
        case .allMemories:
            if model.status.memoryAvailable == true { await model.loadContextRecords(kind: "memory") }
        case .recentLearning:
            await model.loadLearningEvents()
        case .toReview:
            await model.loadToReviewEvents()
        case .knowledge:
            await model.loadGraphStatus()
        }
    }

    /// A lesson's source record, when it is a memory the All memories list can
    /// open. Other stores have no record route in 0.5.190 and offer no button.
    private func openLearningSource(_ event: LearningEvent) {
        guard event.store == "bot_memory", !event.lessonID.isEmpty else { return }
        let record = ContextRecord.memory(["id": .string(event.lessonID), "summary": .string(event.title)])
        selectedLearningID = nil
        model.closeLearningDetail()
        memoriesSubview = .allMemories
        selectedContextID = record.id
        model.openContextRecord(record, kind: "memory")
        // The picker is unmounted while a detail shows, so its onChange never
        // fires here; load the segment explicitly (QA 2026-09-06).
        Task { await loadMemoriesSubview(.allMemories) }
    }

    /// Carry a lesson's focus into Knowledge as a SEARCH: the term is a
    /// category or a few title words, rarely an exact entity, so opening an
    /// entity pane straight away answered not-found as the normal case.
    private func exploreInGraph(_ term: String) {
        selectedLearningID = nil
        model.closeLearningDetail()
        memoriesSubview = .knowledge
        model.graphQuery = term
        model.scheduleGraphSearch()
        Task { await loadMemoriesSubview(.knowledge) }
    }

    private func openMemoryFromGraph(_ record: ContextRecord) {
        selectedGraphEntityID = nil
        model.closeGraphEntity()
        memoriesSubview = .allMemories
        selectedContextID = record.id
        model.openContextRecord(record, kind: "memory")
        Task { await loadMemoriesSubview(.allMemories) }
    }

    private var learningCoverageLine: String? {
        let gaps = model.learningCoverage.filter { $0.state != "ok" }
        guard !gaps.isEmpty else { return nil }
        return "Not instrumented: " + gaps.map { "\($0.store) (\($0.state))" }.joined(separator: ", ")
    }

    @ViewBuilder
    private func learningList(filter: LearningFilter) -> some View {
        let toReview = filter == .toReview
        let events = toReview ? model.toReviewEvents : model.learningEvents
        let loading = toReview ? model.toReviewLoading : model.learningLoading
        let error = toReview ? model.toReviewError : model.learningError
        let headline = toReview ? model.toReviewHeadline : model.learningHeadline
        VStack(spacing: 0) {
            sectionHeader(
                section: .memories,
                title: toReview ? "To review" : "Recent learning",
                detail: !headline.isEmpty
                    ? headline
                    : (toReview
                        ? "Promotable patterns and task proposals waiting on you."
                        : "What COS captured, proposed, checked and used, newest first."),
                refresh: { Task { if toReview { await model.loadToReviewEvents() } else { await model.loadLearningEvents() } } }
            )
            // 0.5.343: the events build in place on first load (COSBuildUp); the chain is today's.
            COSBuildUp(.list(6), tune: .learning, loading: loading && events.isEmpty, landed: !events.isEmpty,
                       failed: error != nil,
                       timeout: ControllerModel.helperTimeout + COSBuildUpPlan.helperMargin, label: toReview ? "Loading the review queue" : "Loading recent learning") {
                VStack(spacing: 0) {
            if loading, events.isEmpty {
                centeredProgress(toReview ? "Loading review queue…" : "Loading recent learning…")
            } else if events.isEmpty {
                VStack(spacing: 8) {
                    emptyState(.memories, text: error ?? (toReview ? "Nothing to review." : "Nothing learned yet."))
                    if let line = learningCoverageLine {
                        Text(line).font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(.bottom, 16)
                    }
                }
            } else {
                if let error, !error.hasPrefix("Nothing") {
                    // A failed refresh must not hide behind rows that are already
                    // on screen (QA 2026-09-06).
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(COSPalette.amber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 6)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(events) { event in
                            Button {
                                selectedLearningID = event.id
                                model.openLearningEvent(event)
                            } label: {
                                learningRow(event)
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 46)
                        }
                        if !toReview, model.learningNextCursor != nil {
                            Button {
                                Task { await model.loadMoreLearningEvents() }
                            } label: {
                                if model.learningLoadingMore { ProgressView().controlSize(.small) } else { Text("Load more") }
                            }
                            .controlSize(.small)
                            .padding(.top, 12)
                        }
                        if let line = learningCoverageLine {
                            Text(line)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 12)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
                }
            }
        }
    }

    private func learningRow(_ event: LearningEvent) -> some View {
        HStack(spacing: 13) {
            Image(systemName: event.kindGlyph)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ActivitySection.memories.tint)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(event.rowSubtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(event.id)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer()
            Text(event.kindLabel)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(ActivitySection.memories.tint.opacity(0.16)))
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    // MARK: Knowledge

    private var knowledgeHeadline: String {
        if model.isGraphQueryActive {
            if model.graphSearching { return "Looking up…" }
            if let total = model.graphSearchTotal { return "\(total) matching entities" }
            return "Entities in the knowledge graph"
        }
        if let error = model.graphStatusError { return error }
        guard let g = model.graphStatus else { return "The knowledge graph, as this Mac sees it." }
        var parts: [String] = []
        if let e = g.entities { parts.append("\(e) entities") }
        if let r = g.relationships { parts.append("\(r) relationships") }
        parts.append("index \(g.indexState)")
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func knowledgePane() -> some View {
        VStack(spacing: 0) {
            sectionHeader(
                section: .memories,
                title: "Knowledge",
                detail: knowledgeHeadline,
                refresh: { Task { await model.loadGraphStatus() } }
            )
            graphSearchBar
            if model.isGraphQueryActive {
                graphResults
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        syncCard
                        Text("Search above to open an entity: its descriptions, relationships by weight, neighbors, and the memories that mention it. Merging, renaming and removing arrive in a later release.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                }
            }
        }
    }

    private var graphSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search people, projects, companies…", text: $model.graphQuery)
                    .textFieldStyle(.plain)
                if !model.graphQuery.isEmpty {
                    Button {
                        model.graphQuery = ""
                        model.scheduleGraphSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            .frame(maxWidth: 360)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
        .onChange(of: model.graphQuery) { _, _ in model.scheduleGraphSearch() }
    }

    @ViewBuilder
    private var graphResults: some View {
        if model.graphSearching, model.graphSearchHits.isEmpty {
            centeredProgress("Looking up…")
        } else if let error = model.graphSearchError, model.graphSearchHits.isEmpty {
            emptyState(.memories, text: error)
        } else if model.graphSearchHits.isEmpty {
            emptyState(.memories, text: model.graphSearchIndexState == "missing" || model.graphSearchIndexState == "source_missing"
                ? "No knowledge index on this Mac yet. Build it from the Sync card."
                : "No entities match that lookup.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.graphSearchHits) { hit in
                        Button {
                            selectedGraphEntityID = hit.id
                            model.openGraphEntity(hit)
                        } label: {
                            graphRow(hit)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 46)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
            }
        }
    }

    private func graphRow(_ entity: GraphEntity) -> some View {
        HStack(spacing: 13) {
            sectionGlyph(.memories)
            VStack(alignment: .leading, spacing: 4) {
                Text(entity.id)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if !entity.description.isEmpty {
                    Text(entity.description)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            if let degree = entity.degree {
                Text("\(degree)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !entity.type.isEmpty {
                Text(entity.type)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(ActivitySection.memories.tint.opacity(0.16)))
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    /// `Ukaoma-Mac-Studio.local` reads as `Ukaoma Mac Studio`.
    private func hostLabel(_ host: String) -> String {
        var name = host
        if name.hasSuffix(".local") { name.removeLast(6) }
        return name.replacingOccurrences(of: "-", with: " ")
    }

    private func topologyLine(_ g: GraphStatus) -> String {
        var line: String
        switch g.ownerState {
        case "owner": line = "This Mac is the ingestion owner" + (g.ownerHost.map { " (\(hostLabel($0)))" } ?? "")
        case "replica": line = "Replica of " + (g.ownerHost.map(hostLabel) ?? "the owner") + "; reads the iCloud copy of the graph"
        default: line = "No ingestion owner set. Run --set-owner on the Mac that processes the queue."
        }
        if g.indexHostMismatch, let built = g.indexBuiltOnHost { line += ". Index built on \(hostLabel(built))" }
        return line
    }

    private func indexedLine(_ g: GraphStatus) -> String {
        var parts: [String] = []
        if let e = g.entities { parts.append("\(e) entities") }
        if let r = g.relationships { parts.append("\(r) relationships") }
        if let updated = g.sourceUpdatedAt { parts.append("graph written \(LearningEvent.shortStamp(updated))") }
        return parts.isEmpty ? "No graph on this Mac" : parts.joined(separator: " · ")
    }

    private func indexLine(_ g: GraphStatus) -> String {
        var line = g.indexState
        if let built = g.indexBuiltAt { line += " · built \(LearningEvent.shortStamp(built))" }
        if g.indexDegraded { line += " · degraded (a store was unreadable)" }
        return line
    }

    private func queueLine(_ g: GraphStatus) -> String {
        guard let pending = g.queuePending else { return "unknown" }
        var line = "\(pending) pending"
        if let failed = g.queueFailed, failed > 0 { line += " · \(failed) failed" }
        if let deferred = g.queueDeferred, deferred > 0 { line += " · \(deferred) deferred" }
        if let total = g.queueLiveTotal { line += " · \(total) live rows" }
        return line
    }

    private func oldestPendingLine(_ g: GraphStatus) -> String? {
        guard let oldest = g.oldestPendingAt else { return nil }
        var line = LearningEvent.shortStamp(oldest)
        if let age = g.oldestPendingAgeSeconds {
            let days = age / 86_400
            line += days > 0 ? " (\(days) day\(days == 1 ? "" : "s") ago)" : " (today)"
        }
        return line
    }

    private func budgetLine(_ g: GraphStatus) -> String {
        switch (g.budgetUsed, g.budgetCap) {
        case let (used?, cap?): return "\(used) of \(cap) calls today"
        case let (used?, nil): return "\(used) calls today"
        default: return "unknown"
        }
    }

    private func lockLine(_ g: GraphStatus) -> String {
        switch g.lock.state {
        case "free": return "free"
        case "exclusive": return "held by an ingest" + (g.lock.ownerPID.map { " (pid \($0), advisory)" } ?? "")
        case "shared": return "held by a backup"
        default: return g.lock.error.map { "unknown (\($0))" } ?? "unknown"
        }
    }

    private func processorLine(_ g: GraphStatus) -> String {
        if g.isOwner == false, let owner = g.ownerHost {
            return "Processing happens on \(hostLabel(owner))"
        }
        return g.processorLine
    }

    private func syncRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 104, alignment: .trailing)
            Text(value)
                .font(.system(size: 11.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// The Sync card: read-only topology, queue, index, budget, lock and
    /// processor, plus the one kickoff a missing or stale index invites.
    private var syncCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sync")
                    .font(.caption2.weight(.bold))
                    .tracking(1.3)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.graphStatusLoading { ProgressView().controlSize(.mini) }
            }
            if let error = model.graphStatusError {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(COSPalette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let g = model.graphStatus {
                syncRow("Topology", topologyLine(g))
                syncRow("Queued", queueLine(g))
                if let oldest = oldestPendingLine(g) { syncRow("Oldest pending", oldest) }
                if let missing = g.missingSources, missing > 0 { syncRow("Missing sources", "\(missing) queued meetings whose file is gone") }
                if let copies = g.conflictCopies, copies > 0 { syncRow("Conflict copies", "\(copies) iCloud copies beside the queue") }
                syncRow("Indexed", indexedLine(g))
                syncRow("Index", indexLine(g))
                syncRow("Budget", budgetLine(g))
                syncRow("Lock", lockLine(g))
                syncRow("Processor", processorLine(g))
                if let state = model.graphBuildState {
                    HStack(spacing: 6) {
                        if state == "starting" || state == "running" || state == "already_running" {
                            ProgressView().controlSize(.mini)
                        }
                        Text(model.graphBuildNote ?? state)
                            .font(.system(size: 10.5))
                            .foregroundStyle(state == "failed" ? COSPalette.amber : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // The index is per-Mac derived data, so a replica builds its own; no
                // owner clause here. `unknown` (the poll gave up) keeps the button.
                if g.invitesIndexBuild,
                   model.graphBuildState == nil || model.graphBuildState == "done" || model.graphBuildState == "failed" || model.graphBuildState == "unknown" {
                    Button("Build index (usually a few seconds)", systemImage: "hammer") { model.buildGraphIndex() }
                        .controlSize(.small)
                }
            } else {
                Text("Loading…").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.line, lineWidth: 1))
    }

    private func contextList(kind: String) -> some View {
        let isThread = kind == "thread"
        let item: ActivitySection = isThread ? .threads : .memories
        let records = isThread ? model.threadRecords : model.memoryRecords
        let loading = isThread ? model.threadRecordsLoading : model.memoryRecordsLoading
        let error = isThread ? model.threadRecordsError : model.memoryRecordsError
        let available = isThread ? model.status.threadsAvailable == true : model.status.memoryAvailable == true
        let headline = isThread ? model.threadHeadline : model.memoryHeadline
        let queryActive = isThread ? model.isThreadQueryActive : model.isMemoryQueryActive
        let searching = isThread ? model.threadSearching : model.memorySearching
        return VStack(spacing: 0) {
            sectionHeader(
                section: item,
                title: isThread ? "Review threads" : "Review memories",
                detail: queryActive
                    ? (searching ? "Looking up…" : "Lookup across stored \(item.title.lowercased())")
                    : (!headline.isEmpty ? headline : item.summary),
                refresh: { Task { await model.loadContextRecords(kind: kind) } },
                stats: available
                    ? [(formatted(isThread ? model.status.threadCount : model.status.memoryCount), isThread ? "TRACKED" : "STORED"),
                       (formatted(records.count), "SHOWN")]
                    : []
            )
            if available {
                contextSearchBar(kind: kind)
            }
            // 0.5.343: the records build in place on first load (COSBuildUp); the chain is today's.
            COSBuildUp(.rows(6), tune: isThread ? .threads : .memories, loading: loading, landed: !records.isEmpty, interrupted: queryActive,
                       failed: error != nil, label: "Loading \(item.title.lowercased())") {
            if queryActive {
                contextSearchResults(kind: kind, item: item)
            } else if loading {
                centeredProgress("Loading \(item.title.lowercased())…")
            } else if !available {
                emptyState(item, text: "Choose a notes folder in Settings to connect this library.")
            } else if records.isEmpty {
                emptyState(item, text: error ?? "No \(item.title.lowercased()) yet.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(records) { record in
                            Button {
                                selectedContextID = record.id
                                model.openContextRecord(record, kind: kind)
                            } label: {
                                contextRow(record, item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
            }
        }
    }

    private func contextSearchBar(kind: String) -> some View {
        let isThread = kind == "thread"
        let query = isThread ? model.threadQuery : model.memoryQuery
        let semanticAvailable = isThread ? model.threadSemanticAvailable : model.memorySemanticAvailable
        let queryActive = isThread ? model.isThreadQueryActive : model.isMemoryQueryActive
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search topics, ideas…", text: isThread ? $model.threadQuery : $model.memoryQuery)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button {
                            if isThread { model.threadQuery = "" } else { model.memoryQuery = "" }
                            model.scheduleContextSearch(kind: kind)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear search")
                    }
                }
                .cosField()
                .frame(maxWidth: 320)
                COSDropdown("Recency", selection: $model.searchRecency,
                            options: SearchRecency.allCases.map { COSDropdownOption($0, $0.title) })
                .fixedSize()
                Spacer()
            }
            if queryActive, !semanticAvailable {
                Text(isThread
                     ? "Keyword only — threads have no meaning index"
                     : "Keyword only — meaning search needs the COS memory index")
                    .font(COSType.body(11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
        .onChange(of: isThread ? model.threadQuery : model.memoryQuery) { _, _ in
            model.scheduleContextSearch(kind: kind)
        }
    }

    @ViewBuilder
    private func contextSearchResults(kind: String, item: ActivitySection) -> some View {
        let isThread = kind == "thread"
        let searching = isThread ? model.threadSearching : model.memorySearching
        let hits = isThread ? model.visibleThreadSearchHits : model.visibleMemorySearchHits
        let error = isThread ? model.threadSearchError : model.memorySearchError
        if searching && hits.isEmpty && error == nil {
            centeredProgress("Looking up…")
        } else if let error, hits.isEmpty {
            emptyState(item, text: error)
        } else if hits.isEmpty {
            emptyState(item, text: "No \(item.title.lowercased()) match that lookup.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(hits) { hit in
                        Button {
                            selectedContextID = hit.record.id
                            model.openContextRecord(hit.record, kind: kind)
                        } label: {
                            HStack(spacing: 13) {
                                sectionGlyph(item)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(hit.record.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if !hit.snippet.isEmpty {
                                        Text(hit.snippet)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    Text(hit.record.id)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(hit.matchLabel)
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(item.tint.opacity(0.16)))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 46)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
            }
        }
    }

    private func contextRow(_ record: ContextRecord, item: ActivitySection) -> some View {
        HStack(spacing: 13) {
            sectionGlyph(item)
            VStack(alignment: .leading, spacing: 4) {
                Text(record.title)
                    .font(COSType.body(13.5, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !record.subtitle.isEmpty {
                    Text(record.subtitle)
                        .font(COSType.body(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(record.id)
                    .font(COSType.mono(9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .cosRowCard()
    }

    private func sectionHeader(
        section item: ActivitySection,
        title: String,
        detail: String,
        refresh: @escaping () -> Void,
        refreshDisabled: Bool = false,
        refreshTitle: String = "Refresh",
        refreshProminent: Bool = false,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        secondaryDisabled: Bool = false,
        stats: [(value: String, label: String)] = []
    ) -> some View {
        sectionHeader(
            section: item,
            title: title,
            detail: detail,
            refresh: refresh,
            refreshDisabled: refreshDisabled,
            refreshTitle: refreshTitle,
            refreshProminent: refreshProminent,
            secondaryTitle: secondaryTitle,
            secondaryAction: secondaryAction,
            secondaryDisabled: secondaryDisabled,
            stats: stats,
            accessory: { EmptyView() }
        )
    }

    private func sectionHeader<Accessory: View>(
        section item: ActivitySection,
        title: String,
        detail: String,
        refresh: @escaping () -> Void,
        refreshDisabled: Bool = false,
        refreshTitle: String = "Refresh",
        refreshProminent: Bool = false,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        secondaryDisabled: Bool = false,
        stats: [(value: String, label: String)] = [],
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        // The pane hero (0.5.193): the title in Fraunces like the Memories
        // page, one line of detail under it, and a strip of live numbers, the
        // same value/label pair the home tiles show. Buttons share the quiet
        // style; a prominent Refresh is the pane's single gold control.
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                sectionGlyph(item, large: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(COSType.display(24, weight: .medium)).lineLimit(1)
                    Text(detail).font(COSType.body(12)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                accessory()
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .buttonStyle(COSQuietButtonStyle())
                        .disabled(secondaryDisabled)
                }
                if refreshProminent {
                    Button(refreshTitle, systemImage: "arrow.clockwise", action: refresh)
                        .buttonStyle(COSPrimaryButtonStyle())
                        .disabled(refreshDisabled)
                } else {
                    Button(refreshTitle, systemImage: "arrow.clockwise", action: refresh)
                        .buttonStyle(COSQuietButtonStyle())
                        .disabled(refreshDisabled)
                }
            }
            if !stats.isEmpty {
                HStack(alignment: .top, spacing: 26) {
                    ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                        COSStat(value: stat.value, label: stat.label)
                    }
                    Spacer()
                }
                .padding(.top, 14)
                .padding(.leading, 56)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(item.tint.opacity(0.045))
        .overlay(alignment: .bottom) { Rectangle().fill(COSPalette.line).frame(height: 1) }
    }

    /// The section mark inside an open pane.
    ///
    /// Same stroked `SectionGlyph` the gateway and the rail use, so a pane does not
    /// present a different vocabulary for the same six things. The tinted chip it replaced
    /// was six pastel squares carrying no information — the section is already named in
    /// the breadcrumb and the rail beside it.
    ///
    /// Frame sizes are unchanged at 32/42pt: eight call sites lay out around this, and a
    /// visual change should not become a layout change.
    /// Tint per attachment category, drawn from the Activity section palette
    /// so the badge speaks a color the app already uses.
    private func attachmentTint(_ category: String) -> Color {
        switch category {
        case "video": return ActivitySection.memories.tint
        case "document": return ActivitySection.meetings.tint
        case "photo": return ActivitySection.threads.tint
        default: return ActivitySection.messages.tint
        }
    }

    private func sectionGlyph(_ item: ActivitySection, large: Bool = false) -> some View {
        SectionGlyph(section: item)
            .stroke(style: StrokeStyle(lineWidth: large ? 1.6 : 1.4, lineCap: .round, lineJoin: .round))
            .foregroundStyle(.secondary)
            .frame(width: large ? 21 : 16, height: large ? 21 : 16)
            .frame(width: large ? 42 : 32, height: large ? 42 : 32)
    }

    private func directoryNotice(_ text: String, stale: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: stale ? "clock.badge.exclamationmark" : "info.circle")
                .foregroundStyle(stale ? COSPalette.amber : COSPalette.accent)
            Text(text)
                .font(COSType.body(11))
                .foregroundStyle(COSPalette.muted)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 9)
        .background((stale ? COSPalette.amber : COSPalette.accent).opacity(0.07))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func statusPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(COSType.mono(8, weight: .bold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: Capsule())
    }

    private func metric(_ value: String, sub: String?, width: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value).font(COSType.mono(11.5, weight: .semibold)).lineLimit(1)
            if let sub { Text(sub).font(COSType.body(9)).foregroundStyle(COSPalette.muted).lineLimit(1) }
        }
        .frame(width: width, alignment: .trailing)
    }

    private func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int((value * 100).rounded()))%"
    }

    private func sourceSummary(_ sources: [String: Int]) -> String {
        let rows = sources.filter { $0.value > 0 }.sorted { a, b in
            a.value == b.value ? a.key < b.key : a.value > b.value
        }
        return rows.prefix(2).map { "\($0.key) \($0.value)" }.joined(separator: " · ")
    }

    /// The row's second line: where the samples came from. The count has its own column.
    private func voiceSourceLine(_ person: VoiceDirectoryPerson) -> String {
        let summary = sourceSummary(person.sources)
        return summary.isEmpty ? "No recorded source" : summary
    }

    /// CONFIDENCE: the share of this voice's SCORED segments (the ones with a similarity, the
    /// same basis as `observedMatch`) that came from appearances the server rated confident,
    /// meaning at or above CONFIDENT_SIMILARITY with no speaker thrash
    /// (meeting-speaker-review.ts). The server sets that tier per voice per meeting and
    /// counts it in segments. It also rates unscored segments weak, so dividing by every tier
    /// read a voice with one scored segment as "0% confident" (QA 2026-09-13, live data).
    /// The denominator is the scored basis. Nil when nothing was scored.
    private func confidenceShare(_ person: VoiceDirectoryPerson) -> Double? {
        guard person.observedMatchSegments > 0 else { return nil }
        let confident = person.reliabilityCounts["confident"] ?? 0
        return min(1, Double(confident) / Double(person.observedMatchSegments))
    }

    private func confidenceValue(_ person: VoiceDirectoryPerson) -> String {
        confidenceShare(person).map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
    }

    /// Under the share: the average match as the server reports it (a similarity, not a
    /// second percentage), marked thin when the basis is too small to lean on.
    private func confidenceDetail(_ person: VoiceDirectoryPerson) -> String {
        guard let match = person.observedMatch, person.observedMatchSegments > 0 else { return "not matched yet" }
        let average = "avg " + String(format: "%.2f", match)
        return person.observedMatchSegments < Self.confidenceMinimumBasis ? average + " · thin" : average
    }

    /// Lowest confidence order: 0 = enough scored speech, 1 = a thin basis, 2 = never matched.
    private func confidenceRank(_ person: VoiceDirectoryPerson) -> (tier: Int, share: Double?) {
        guard let share = confidenceShare(person) else { return (2, nil) }
        return (person.observedMatchSegments < Self.confidenceMinimumBasis ? 1 : 0, share)
    }

    private func voiceAccessibilityLabel(_ person: VoiceDirectoryPerson) -> String {
        guard model.voiceDirectoryRouteAvailable != false else {
            return "\(person.name), \(person.embeddings) training samples, cross-meeting history requires a server update"
        }
        let confidence: String
        if let share = confidenceShare(person), let match = person.observedMatch {
            confidence = "confidence \(Int((share * 100).rounded())) percent of \(person.observedMatchSegments) scored segments, average match \(String(format: "%.2f", match))"
        } else {
            confidence = "not matched in a meeting yet"
        }
        return "\(person.name), \(person.embeddings) training samples, \(confidence), \(person.assertedSegments) attributed segments in \(person.meetingCount) meetings"
    }

    /// 0.5.374: the ask is the row's title with its time beside it, the answer under it, then one quiet line of facts
    /// (number, Routine or Task, model, attachments). No glyph per row: every row wore the same bubble. The attachment
    /// TYPE still reads before you click, as its tinted icon and "1 video" in the facts line.
    private func messageRow(_ turn: GlassesTurn) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(turn.rowTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(turn.timeLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                // The answer is Markdown; a two-line preview shows its words, not its markers.
                let preview = GlassesTurn.previewSpacing(COSMarkdownInlineCache.plain(turn.text))
                if !preview.isEmpty {
                    Text(preview)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                messageFacts(turn)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 3)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func messageFacts(_ turn: GlassesTurn) -> some View {
        let hasFacts = turn.no != nil || turn.originName != nil || turn.modelName != nil || turn.attachmentSummary != nil
        if hasFacts {
            HStack(spacing: 12) {
                if let no = turn.no {
                    Text("#\(no)").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
                }
                // 0.5.185: the label is the one fact that changes what the row IS; each segment is omitted when unknown.
                if let origin = turn.originName {
                    Text(origin).font(.system(size: 11, weight: .medium)).foregroundStyle(COSPalette.gold)
                        .help(turn.originTitle ?? "")
                }
                if let name = turn.modelName {
                    Text(name).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                if let summary = turn.attachmentSummary, let glyph = turn.attachmentGlyph {
                    HStack(spacing: 4) {
                        Image(systemName: glyph)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(attachmentTint(turn.attachmentCategory ?? ""))
                        Text(summary).font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    .help(summary)
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Details

    private func voiceDirectoryDetail(_ person: VoiceDirectoryPerson) -> some View {
        let historyAvailable = model.voiceDirectoryRouteAvailable != false
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    sectionGlyph(.speakers, large: true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            Text(person.name).font(.system(size: 22, weight: .semibold))
                            if person.isOwner { statusPill("OWNER", tint: COSPalette.green) }
                            if person.needsAttention { statusPill("NEEDS REVIEW", tint: COSPalette.amber) }
                        }
                        Text("Enrolled identity · \(person.embeddings) training samples")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    voiceMetricCard(title: "CONFIDENCE", value: historyAvailable ? confidenceValue(person) : "—", detail: historyAvailable ? (person.observedMatch.map { "avg match \(String(format: "%.2f", $0)) · \(formatted(person.observedMatchSegments)) scored" } ?? "Not matched yet") : "Update server")
                    voiceMetricCard(title: "ATTRIBUTED", value: historyAvailable ? "\(person.assertedSegments)" : "—", detail: historyAvailable ? "segments" : "History unavailable")
                    voiceMetricCard(title: "MEETINGS", value: historyAvailable ? "\(person.meetingCount)" : "—", detail: historyAvailable ? (person.reviewMeetingCount > 0 ? "\(person.reviewMeetingCount) need review" : "asserted") : "History unavailable")
                    voiceMetricCard(title: "LAST HEARD", value: historyAvailable ? (person.lastSeen ?? "Never") : "—", detail: historyAvailable ? (person.firstSeen.map { "since \($0)" } ?? "No occurrence") : "History unavailable")
                }

                HStack(alignment: .top, spacing: 12) {
                    directoryInfoCard(
                        title: "Training provenance",
                        rows: person.sources.isEmpty
                            ? ["No provenance recorded"]
                            : person.sources.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value) sample\($0.value == 1 ? "" : "s")" },
                        warning: person.sourcesAligned ? nil : "Sample and provenance counts do not align."
                    )
                    directoryInfoCard(
                        title: "Observed evidence",
                        rows: historyAvailable ? [
                            "\(person.assertedSegments) attributed segments",
                            "\(formatDuration(person.assertedSpeakingMs)) credited speaking time",
                            "\(person.candidateSegments) candidate segments awaiting review",
                        ] : ["Cross-meeting evidence requires the Voice Directory server route."],
                        warning: historyAvailable && person.candidateSegments > 0 ? "Candidates are not counted as confirmed identity." : nil
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("MEETING HISTORY")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(.secondary)
                    if person.appearances.isEmpty {
                        Text(model.voiceDirectoryRouteAvailable == false
                            ? "Update the server to add meeting history."
                            : "No attributed meeting appearances are available yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(person.appearances) { appearance in
                                Button {
                                    voiceParentName = person.name
                                    selectedVoiceName = nil
                                    selectedSpeakerSessionID = appearance.sessionId
                                    model.openSpeakerReview(sessionId: appearance.sessionId)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: appearance.needsReview ? "exclamationmark.waveform" : "waveform.badge.checkmark")
                                            .foregroundStyle(appearance.needsReview ? COSPalette.amber : ActivitySection.speakers.tint)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(appearance.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                            Text("\(appearance.date) · \(appearance.segments) segments · \(formatDuration(appearance.speakingMs))")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        VStack(alignment: .trailing, spacing: 3) {
                                            Text(percent(appearance.observedMatch))
                                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            Text(appearance.confirmedByHuman ? "human confirmed" : appearance.needsReview ? "review" : "observed match")
                                                .font(.system(size: 8.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 11)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Open this meeting's speaker review")
                                Divider().padding(.leading, 36)
                            }
                        }
                        .padding(.horizontal, 16)
                        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(COSPalette.line, lineWidth: 1))
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func voiceMetricCard(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 8.5, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.75)
            Text(detail).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
        .padding(13)
        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.line, lineWidth: 1))
    }

    private func directoryInfoCard(title: String, rows: [String], warning: String?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12.5, weight: .semibold))
            ForEach(rows, id: \.self) { Text($0).font(.system(size: 10.5)).foregroundStyle(.secondary) }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.primary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 94, alignment: .topLeading)
        .padding(15)
        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(COSPalette.line, lineWidth: 1))
    }

    private func formatDuration(_ milliseconds: Int) -> String {
        if milliseconds <= 0 { return "0m" }
        let minutes = max(1, Int((Double(milliseconds) / 60_000).rounded()))
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// One archived DAY: the chats it holds, each opening its own transcript.
    @ViewBuilder private func archiveDayDetail(date: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                sectionGlyph(.messages, large: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(date).font(.system(size: 19, weight: .semibold))
                    Text(archiveDaySubtitle(date: date))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)

            Divider().opacity(0.5)

            // 0.5.343: the day's chats build in place on first open (COSBuildUp); the chain is today's.
            COSBuildUp(.list(6), loading: model.archiveChatsLoading, landed: !model.archiveChats.isEmpty,
                       failed: model.archiveChatsNotice != nil, label: "Reading \(date)", key: AnyHashable(date)) {
                VStack(spacing: 0) {
            if model.archiveChatsLoading {
                centeredProgress("Reading \(date)…")
            } else if let notice = model.archiveChatsNotice {
                emptyState(.messages, text: notice)
            } else if model.archiveChats.isEmpty {
                emptyState(.messages, text: "No conversations were archived on \(date).")
            } else {
                if !model.archiveChatsQuery.isEmpty {
                    archiveDaySearchBar(date: date)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visibleArchiveChats) { chat in
                            Button { openArchiveChat(date: date, index: chat.index) } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        // The TOPIC leads. "Chat 1 … Chat 11" is
                                        // an ordinal, not a memory aid, and every
                                        // opening line starts the same way.
                                        HStack(spacing: 8) {
                                            Text(chat.headline)
                                                .font(.system(size: 12, weight: .semibold))
                                                .lineLimit(1)
                                            if chat.matches > 0 {
                                                Text("\(chat.matches) match\(chat.matches == 1 ? "" : "es")")
                                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(COSPalette.cream)
                                                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                                                    .background(Capsule().fill(COSPalette.green))
                                            }
                                        }
                                        // 1-based for display only. The index is
                                        // the server's array position and stays
                                        // 0-based everywhere it is sent.
                                        Text("Chat \(chat.index + 1) · \(chat.timeLabel) · \(chat.countLabel)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        // A matched chat shows WHY it matched;
                                        // otherwise the opening line still reads.
                                        if !chat.snippet.isEmpty {
                                            Text(chat.snippet)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.primary)
                                                .lineLimit(3)
                                                .fixedSize(horizontal: false, vertical: true)
                                        } else if let summary = chat.summary, !summary.isEmpty {
                                            Text(summary)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().opacity(0.4)
                        }
                        if visibleArchiveChats.isEmpty {
                            Text("No chat on this day contains \"\(model.archiveChatsQuery)\".")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                        }
                    }
                    .padding(.top, 4)
                }
            }
                }
            }
        }
    }

    /// Chats shown for the open day: everything, or only those that matched the
    /// search that got you here.
    private var visibleArchiveChats: [ArchiveChat] {
        guard model.archiveOnlyMatches, !model.archiveChatsQuery.isEmpty else {
            return model.archiveChats
        }
        return model.archiveChats.filter { $0.matches > 0 }
    }

    /// The search that found this day, carried in and made actionable.
    @ViewBuilder private func archiveDaySearchBar(date: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("\"\(model.archiveChatsQuery)\" · \(model.archiveMatchingChats) of \(model.archiveChats.count) chat\(model.archiveChats.count == 1 ? "" : "s")")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if model.archiveMatchingChats > 0 {
                Toggle("Only matches", isOn: $model.archiveOnlyMatches)
                    .toggleStyle(COSSwitchStyle())
                    .font(COSType.body(10.5))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        Divider().opacity(0.4)
    }

    /// Counts come from the day list rather than being recomputed, so the header
    /// stays honest while the chats are still loading.
    private func archiveDaySubtitle(date: String) -> String {
        if let day = model.archiveDays.first(where: { $0.date == date }) {
            return day.countsSummary
        }
        let count = model.archiveChats.count
        return "\(count) chat\(count == 1 ? "" : "s")"
    }

    /// One archived CHAT, rendered as the full conversation. The chat is the unit
    /// a person remembers, so its turns read as a transcript here rather than
    /// making them tap once more per exchange.
    @ViewBuilder private func archiveChatDetail(date: String, index: Int) -> some View {
        // 0.5.343: the chat builds in place on first open (COSBuildUp); the chain is today's.
        COSBuildUp(.turns(6), loading: model.archiveMessagesLoading, landed: !model.archiveMessages.isEmpty,
                   failed: model.archiveMessagesNotice != nil, label: "Reading chat \(index + 1)", key: AnyHashable(date + "#" + String(index))) {
        if model.archiveMessagesLoading {
            centeredProgress("Reading chat \(index + 1)…")
        } else if let notice = model.archiveMessagesNotice {
            emptyState(.messages, text: notice)
        } else if model.archiveMessages.isEmpty {
            emptyState(.messages, text: "That chat holds no messages.")
        } else {
            // ScrollViewReader so a match can be JUMPED to. Finding the day,
            // then the chat, and then scrolling a 28-message transcript by eye
            // was the last rung of the same dead end (Miles, 2026-08-31).
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                // The bar stays put while the transcript scrolls: losing sight
                // of what you searched for halfway down is the whole problem.
                chatSearchBar(proxy: proxy)
                    .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 10)
                Divider().opacity(0.5)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .top) {
                            sectionGlyph(.messages, large: true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Chat \(index + 1)")
                                    .font(.system(size: 19, weight: .semibold))
                                Text("\(date) · \(model.archiveMessages.count) message\(model.archiveMessages.count == 1 ? "" : "s")")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        ForEach(model.archiveMessages) { message in
                            let hit = chatQuery.count >= 2 && messageMatches(message)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Text(message.title)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(message.timeLabel)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    if hit {
                                        Text("match")
                                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(COSPalette.cream)
                                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                                            .background(Capsule().fill(COSPalette.green))
                                    }
                                    Spacer()
                                    Button("Copy turn") { model.copyArchiveMessage(message) }
                                        .controlSize(.small)
                                }
                                // Pick A in archive chats too (Q1 FIX 3; W1: "message reader and archive chats").
                                messageBlock(label: "You", text: message.query,
                                             tint: ActivitySection.messages.tint, highlight: chatQuery,
                                             side: .you, caption: MessageSides.youCaption)
                                // 0.5.380: the lens's inline numbered lists on their own lines, as Control Web draws them.
                                // The card gets the stored answer; only its Markdown view draws it structured (Copy answer).
                                messageBlock(label: "COS", text: message.text, lensLists: true,
                                             tint: COSPalette.green, highlight: chatQuery, markdownID: "archive:\(date)/\(index)/\(message.id)",
                                             side: .cos)
                            }
                            .padding(hit ? 10 : 0)
                            .background(
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(hit ? COSPalette.green.opacity(0.07) : .clear)
                            )
                            .id(message.id)
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                }
                // The term that found the day is the term you are still looking
                // for; seed it rather than making it be typed a third time.
                .onAppear { if chatQuery.isEmpty { chatQuery = model.archiveChatsQuery } }
            }
        }
        }
    }

    /// The count for the side you are NOT on. Both numbers answer the same term,
    /// so the answer to "is it here or back there" is on screen before you cross.
    @ViewBuilder private var messageSearchCrossing: some View {
        let q = model.archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.count >= SearchMark.minimumQuery {
            HStack(spacing: 7) {
                crossingCount(.recent, value: "\(visibleRecentMessages.count)")
                Text("·").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                crossingCount(.archive, value: archiveCountLabel(for: q))
                if let meta = model.archiveSearchMeta, messagesSubview == .archive {
                    Text(meta)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
        }
    }

    /// Its own side is a label; the other side is the door.
    @ViewBuilder private func crossingCount(_ side: MessagesSubview, value: String) -> some View {
        let text = Text("\(side.title) \(value)")
            .font(.system(size: 10.5, design: .monospaced))
        if messagesSubview == side {
            text.foregroundStyle(.secondary)
        } else {
            Button {
                messagesSubview = side
                selectedTurnID = nil
                selectedArchiveDate = nil
                selectedArchiveChat = nil
                model.closeArchiveDay()
                model.closeArchiveChat()
                if side == .archive {
                    if model.archiveDays.isEmpty { Task { await model.loadArchiveDays() } }
                    runPendingArchiveSearch()
                }
            } label: {
                HStack(spacing: 3) {
                    text
                    Image(systemName: "arrow.right").font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(COSPalette.gold)
            }
            .buttonStyle(.plain)
        }
    }

    /// Never report a count the current term did not earn: until the scan runs,
    /// say what to press instead of showing the previous term's answer.
    private func archiveCountLabel(for query: String) -> String {
        if model.archiveSearching { return "…" }
        guard model.archiveHitsQuery == query else { return "press return" }
        let n = model.archiveHits.count
        return n == 1 ? "1 day" : "\(n) days"
    }

    private func runPendingArchiveSearch() {
        let q = model.archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= SearchMark.minimumQuery, model.archiveHitsQuery != q else { return }
        Task { await model.runArchiveSearch() }
    }

    /// A miss in Recent is only half an answer while the archive holds months.
    private var recentMissCopy: String {
        let q = model.archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.archiveHitsQuery == q, !model.archiveHits.isEmpty else {
            return "No recent message contains \"\(recentQuery)\". The archive goes back further."
        }
        let n = model.archiveHits.count
        return "No recent message contains \"\(recentQuery)\", but \(n) archived "
            + "day\(n == 1 ? "" : "s") do."
    }

    /// Recent turns matching the recent-view query, on either side of the turn.
    private var visibleRecentMessages: [GlassesTurn] {
        model.recentMessages.filter {
            SearchMark.matches(query: recentQuery, in: [$0.query, $0.text])
        }
    }

    /// Does this turn contain the in-chat query, on either side of it?
    private func messageMatches(_ message: ArchiveMessage) -> Bool {
        guard chatQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= SearchMark.minimumQuery
        else { return false }
        return SearchMark.matches(query: chatQuery, in: [message.query, message.text])
    }

    private var chatMatchIDs: [ArchiveMessage.ID] {
        model.archiveMessages.filter { messageMatches($0) }.map(\.id)
    }

    /// Search WITHIN one transcript, with jump-to-match. The chat is the last
    /// place the term can hide, and a 28-message chat is too long to scan.
    @ViewBuilder private func chatSearchBar(proxy: ScrollViewProxy) -> some View {
        let ids = chatMatchIDs
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField("Find in this chat", text: $chatQuery)
                .textFieldStyle(.plain)
                .cosField()
                .frame(maxWidth: 260)
                .onSubmit { jumpToMatch(step: 1, ids: ids, proxy: proxy) }
            if chatQuery.count >= 2 {
                Text(ids.isEmpty ? "no matches"
                     : "\(min(chatMatchCursor + 1, ids.count)) of \(ids.count)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                Button { jumpToMatch(step: -1, ids: ids, proxy: proxy) } label: {
                    Image(systemName: "chevron.up")
                }
                .controlSize(.small).disabled(ids.isEmpty)
                Button { jumpToMatch(step: 1, ids: ids, proxy: proxy) } label: {
                    Image(systemName: "chevron.down")
                }
                .controlSize(.small).disabled(ids.isEmpty)
                Button("Clear") { chatQuery = ""; chatMatchCursor = 0 }
                    .buttonStyle(COSTextButtonStyle())
            }
            Spacer()
        }
    }

    /// Move the cursor and scroll. Wraps at both ends so a match is never a
    /// dead end at the bottom of a transcript.
    private func jumpToMatch(step: Int, ids: [ArchiveMessage.ID], proxy: ScrollViewProxy) {
        guard !ids.isEmpty else { return }
        chatMatchCursor = ((chatMatchCursor + step) % ids.count + ids.count) % ids.count
        withAnimation(Motion.gated(.easeInOut(duration: Motion.fast), reduceMotion: reduceMotion)) {
            proxy.scrollTo(ids[chatMatchCursor], anchor: .center)
        }
    }

    private func messageDetail(_ turn: GlassesTurn) -> some View {
        // Anand parity (lead 2026-11-12, as Control Web's reader): the Reply card stays pinned under the scroll, so it is at the
        // bottom of the window however long the answer is; this Mac's replies read in the scroll under the answer.
        VStack(spacing: 0) {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    sectionGlyph(.messages, large: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(turn.no.map { "Message #\($0)" } ?? "Message")
                            .font(.system(size: 19, weight: .semibold))
                        Text(turn.detailMetaLine)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copy turn") { model.copyTurn(turn) }
                    if !turn.attachments.isEmpty {
                        Button("Copy + images") { model.copyTurnWithImages(turn) }
                            .disabled(model.mediaExportingTurnIDs.contains(turn.id))
                    }
                }
                .controlSize(.small)

                // Miles's pick A (2026-11-12, "sides"): his words right in the chat's bubble, COS left by its mark.
                messageBlock(label: "You", text: turn.query,
                             tint: ActivitySection.messages.tint, highlight: recentQuery,
                             side: .you, caption: MessageSides.youCaption)
                attachmentStrip(attachments: turn.attachments.filter(\.isUserPhoto), fallback: "Your attachments")
                // 0.5.380 (server 7.0.5 parity): a COS answer is written for the lens as plain text, so its inline numbered
                // lists go on their own lines before Markdown draws them (Sources/LensAnswerStructure.swift, the web's
                // structureLensAnswer). Only whitespace changes, and only in the card's Markdown view: Copy turn and
                // Copy answer read the stored text (final QA W1).
                messageBlock(label: "COS", text: turn.text, lensLists: true,
                             tint: COSPalette.green, highlight: recentQuery, markdownID: "turn:" + turn.id, side: .cos)
                attachmentStrip(attachments: turn.attachments.filter { !$0.isUserPhoto }, fallback: "From COS")
                // Reply (D4; asked for 2026-11-11 13:59, parity with Control Web's reader): this Mac's replies, under the answer.
                MessageReplyBlock(store: model.messageReply, handoff: handoffStore, turn: turn, part: .replies)
                    .id("replies:" + turn.id)
            }
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // The divider only with the card (Q1 lower: it drew with no card when no model can run a reply).
        if MessageReply.available(handoffStore.models.map { ($0.id, $0.available, $0.resolvedModel) }) { Divider() }
        // The Reply card, pinned: one per turn.
        MessageReplyBlock(store: model.messageReply, handoff: handoffStore, turn: turn, onAppear: wireMessageReply, part: .composer,
                          runsOn: TodayHome.workRunsOn(.standard))
            .id("reply:" + turn.id)
            // Its own full height, always: the scroll above gives way (renders 2026-11-12 showed the card cut at the window's foot).
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 28).padding(.vertical, 12)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // The models read sits on the reader, which always draws (Q1 lower: the card's own .task sat on an empty Group).
        .task(id: turn.id) { if handoffStore.models.isEmpty { await handoffStore.refresh() } }
    }

    /// Offered on its own when the keyword answer comes back thin, because
    /// that is the moment you would otherwise conclude the conversation never
    /// happened. The offer appears automatically; the CALL never does — it
    /// spends model tokens, so it waits for a tap (Miles, 2026-08-31).
    @ViewBuilder private var semanticSection: some View {
        if model.archiveResultIsThin || !model.archiveSemanticHits.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(COSPalette.gold)
                    if model.archiveSemanticRunning {
                        Text("Looking for related days…")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        ProgressView().controlSize(.small)
                    } else if !model.semanticSearchEnabled {
                        Text("Search by meaning is off.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Button("Turn it on") { model.setSemanticSearchEnabled(true) }
                            .controlSize(.small)
                            .help("Uses your Claude usage. Up to 25 a day.")
                    } else {
                        Text(model.archiveHits.isEmpty
                             ? "No exact match. Try searching by meaning?"
                             : "Only one day matched. Try searching by meaning?")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Button("Search by meaning") {
                            Task { await model.runArchiveSemantic() }
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                }
                if let notice = model.archiveSemanticNotice {
                    Text(notice).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                // Always its own labelled section: a guess and an exact match
                // must never read as the same kind of answer.
                ForEach(model.archiveSemanticHits) { hit in
                    Button { openArchiveDay(hit.date) } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(hit.date).font(.system(size: 12, weight: .semibold))
                                    Text("related")
                                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(COSPalette.cream)
                                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                                        .background(Capsule().fill(COSPalette.gold))
                                    Text("\(hit.chatCount) chats")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text(hit.why).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(COSPalette.card.opacity(0.5))
            Divider().opacity(0.5)
        }
    }

    /// One side of a turn. `markdownID` renders the text as Markdown (what COS answered);
    /// nil shows it as typed (what you said). `lensLists` draws a lens answer's inline lists on
    /// their own lines (LensAnswerStructure) in the Markdown view only. See ActivityMessageCard.
    private func messageBlock(
        label: String, text: String, lensLists: Bool = false, tint: Color, highlight: String = "", markdownID: String? = nil,
        side: ActivityMessageCard.Side = .card, caption: String? = nil
    ) -> some View {
        ActivityMessageCard(label: label, text: text, tint: tint, highlight: highlight, markdownID: markdownID, lensLists: lensLists,
                            side: side, caption: caption)
    }

    /// Titles itself from what it holds, because a turn can now carry a video
    /// or a file, not just an image -- a hardcoded "Your image" over a .mov
    /// would be the same lie the old parser told by dropping it.
    private func attachmentStrip(attachments: [GlassesAttachmentRef], fallback: String) -> some View {
        let title = Set(attachments.map(\.category)).count == 1
            ? (attachments.first?.displayLabel ?? fallback)
            : fallback
        return Group {
        if !attachments.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(title.uppercased())
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(attachments) { attachment in
                            Button { model.openMediaPreview(attachment) } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10).fill(COSPalette.card)
                                    switch model.mediaPreviewStates[attachment.id] {
                                    case .ready(let image):
                                        // A video's `thumb` variant is a real
                                        // JPEG poster frame, so this renders
                                        // for video exactly as for a photo.
                                        Image(nsImage: image)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                    case .unavailable:
                                        // A text file has no poster to fetch.
                                        // That is expected, not an error state.
                                        Image(systemName: attachment.isDocument
                                              ? "doc.text"
                                              : (attachment.isVideo ? "film" : "photo.badge.exclamationmark"))
                                            .font(.system(size: 21))
                                            .foregroundStyle(.secondary)
                                    case .loading, nil:
                                        ProgressView().controlSize(.small)
                                    }
                                    if attachment.isVideo {
                                        // Reads as a video at a glance, and
                                        // says how long before you commit to
                                        // launching a player.
                                        Image(systemName: "play.circle.fill")
                                            .font(.system(size: 27))
                                            .foregroundStyle(.white.opacity(0.93))
                                            .shadow(radius: 3)
                                    }
                                    if let badge = attachment.durationLabel ?? attachment.sizeLabel {
                                        VStack {
                                            Spacer()
                                            HStack {
                                                Spacer()
                                                Text(badge)
                                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(Color.black.opacity(0.62), in: Capsule())
                                                    .padding(6)
                                            }
                                        }
                                    }
                                    if model.previewingMediaID == attachment.id {
                                        Color.black.opacity(0.16)
                                        ProgressView().controlSize(.small)
                                    }
                                }
                                .frame(width: 148, height: 104)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(COSPalette.line, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(model.previewingMediaID != nil)
                            .onAppear { model.loadThumbnail(attachment) }
                            .onDisappear { model.cancelThumbnail(attachment) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        }
    }

    private func mediaDetail(_ preview: SelectedMediaPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(preview.attachment.displayLabel)
                        .font(.system(size: 19, weight: .semibold))
                    Text("\(preview.attachment.width) × \(preview.attachment.height)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Image(nsImage: preview.image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(24)
    }

    // MARK: - Loading and copy

    private func loadOverviewIfNeeded() async {
        guard Self.allowsLiveSectionLoads(isolatedWorkPreview: isolatedWorkPreview, backgroundWorkEnabled: model.activityLoadsEnabled) else { return }
        // Activity can be the first COS Control surface opened after launch.
        // Prove the server here instead of inheriting the model's initial
        // `running = false` placeholder from the unopened menu-bar panel.
        await model.refresh(quiet: true)
        // 0.5.259: a server that reports no review count leaves memories out of the quiet line rather than waited for.
        homeLoads[.memories] = model.status.learningToReview == nil ? .off : .answered
        async let sessions: Void = model.loadClaudeSessions()
        // 0.5.259 (QA U-W4): Work loads beside the sessions, not last, so the home's line is complete sooner.
        async let work: Void = loadHomeWork()
        if model.recentMessages.isEmpty { await model.refreshRecentMessages(quiet: true) }
        if model.reviewableMeetings.isEmpty { await model.loadReviewableMeetings() }
        homeLoads[.voices] = model.reviewableMeetings.isEmpty && model.reviewError != nil ? .failed : .answered
        if model.voiceDirectory.isEmpty { await model.loadVoiceDirectory() }
        if model.extAudioSessions.isEmpty { await model.loadExtAudio() }
        if model.status.memoryAvailable == true, model.memoryRecords.isEmpty {
            await model.loadContextRecords(kind: "memory")
        }
        if model.status.threadsAvailable == true, model.threadRecords.isEmpty {
            await model.loadContextRecords(kind: "thread")
        }
        await sessions
        homeLoads[.sessions] = model.claudeSessions.isEmpty && model.claudeSessionsError != nil ? .failed : .answered
        if model.tasks.isEmpty { await model.loadTasks(force: true) }
        await model.loadDomains()
        reconcileTaskDomain()
        await work
        // 0.5.259: the Memories card dates its oldest wait from the review list, the loader Memories already uses.
        if (model.status.learningToReview ?? 0) > 0, model.toReviewEvents.isEmpty { await model.loadToReviewEvents() }
        // Activity Today: its tick starts after these opening loads, so the two never read the same routes at once.
        today.overviewDone = true
    }

    /// 0.5.259: the home's Work card and Needs you line read Work's board, its meeting reviews and Intake: the loaders
    /// Work already uses.
    private func loadHomeWork() async {
        guard workConnectionsEnabled else { homeLoads[.work] = .off; return }
        if model.workTasks.isEmpty {
            await model.loadWorkTasks()
            await reviewStore.refresh()
            await model.loadWorkIntake()
        }
        homeLoads[.work] = model.workTasksError == nil ? .answered : .failed
    }

    private func load(_ item: ActivitySection) async {
        guard Self.allowsLiveSectionLoads(isolatedWorkPreview: isolatedWorkPreview, backgroundWorkEnabled: model.activityLoadsEnabled) else { return }
        switch item {
        case .messages: await model.refreshRecentMessages()
        case .speakers:
            await loadSpeakerSubview(speakerSubview, refresh: false)
        case .meetings:
            await model.loadLibraryMeetings()
            if model.reviewableMeetings.isEmpty {
                await model.loadReviewableMeetings()
            }
        case .memories:
            await loadMemoriesSubview()
        case .threads:
            if model.status.threadsAvailable == true { await model.loadContextRecords(kind: "thread") }
        case .sessions:
            await model.loadClaudeSessions()
        case .tasks:
            await model.loadDomains()
            reconcileTaskDomain()
            await model.loadTasks(force: true)
        case .work:
            await model.loadDomains()
            reconcileTaskDomain()
            await model.loadWorkTasks()
            await reviewStore.refresh()
        case .dictation:
            model.dictation.pruneSuggestions()
            await model.dictionary.load()
        }
    }

    private var speakerPeekKey: String {
        "\(section?.rawValue ?? "home")-\(speakerSubview.rawValue)-\(selectedSpeakerSessionID ?? "")"
    }

    private var speakerRefreshTitle: String {
        guard speakerSubview == .meetings, model.meetingsRefreshNeeded else { return "Refresh" }
        let count = model.pendingNewMeetingCount
        if count == 1 { return "Refresh · 1 new recording" }
        if count > 1 { return "Refresh · \(count) new recordings" }
        return "Refresh needed"
    }

    private func peekMeetingsIfNeeded() async {
        guard Self.allowsLiveSectionLoads(isolatedWorkPreview: isolatedWorkPreview, backgroundWorkEnabled: model.activityLoadsEnabled) else { return }
        guard section == .speakers, speakerSubview == .meetings, selectedSpeakerSessionID == nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled else { return }
            guard section == .speakers, speakerSubview == .meetings, selectedSpeakerSessionID == nil else { return }
            await model.peekReviewableMeetings()
        }
    }

    private func meetingStatusTags(_ meeting: ReviewableMeeting) -> some View {
        MeetingStatusPills(
            isNew: model.isNewReviewableMeeting(meeting.sessionId),
            tag: model.voiceTag(for: meeting)
        )
    }

    private var messagesStatus: String {
        switch model.recentGlassesStatus {
        case .loading: "Loading…"
        case .ready: "\(model.recentMessages.count) \(model.recentMessages.count == 1 ? "message" : "messages"), newest first"
        case .empty: "No messages today"
        case .serverStopped: "Server stopped"
        case .unauthorized: "Pairing token rejected"
        case .error: "Could not load messages"
        case .idle: "Refresh to load"
        }
    }

    private var messagesEmptyCopy: String {
        switch model.recentGlassesStatus {
        case .serverStopped: "Start the COS server, then refresh."
        case .unauthorized: "The saved pairing token was rejected. Copy a new token from the menu-bar panel."
        case .error: "Messages could not be loaded. Open logs from Settings, then try again."
        default: "No glasses messages have landed today."
        }
    }

    private func centeredProgress(_ label: String) -> some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(label).font(COSType.body(11.5)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyState(_ item: ActivitySection, text: String) -> some View {
        VStack(spacing: 12) {
            sectionGlyph(item, large: true)
            Text(text)
                .font(COSType.body(12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }
}

/// One side of a Messages turn: the YOU card and the COS card, in Recent and in an
/// archived chat. Before 2026-10-09 both were one plain Text, so a COS answer printed its
/// Markdown as typed (Message #356: `**Take Varesa.**`, `1. **Varesa:**`, `- [allthings.how:
/// …](https://…)`) while Meetings, Threads and Sessions rendered theirs. The COS side now
/// goes through the same COSMarkdownView, parsed once per message id and text; the YOU side
/// stays as typed, like a session's user turn. Copy turn and Copy + images read the stored
/// turn (`turnClipboardText`, the media handoff), never this view, so they copy the raw text.
struct ActivityMessageCard: View {
    static let sentShape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18, style: .continuous)
    let label: String
    let text: String
    let tint: Color
    var highlight: String = ""
    /// nil shows the text as typed; an id renders it as Markdown under that cache slot.
    var markdownID: String? = nil
    /// 0.5.380 (final QA W1): a COS answer's inline numbered lists go on their own lines in the Markdown view only.
    /// `text` stays the stored answer, so Copy answer copies it byte for byte.
    var lensLists = false
    /// Miles's pick A (2026-11-12, "sides"): .you is his words in the COS chat's own bubble on the right, captioned below;
    /// .cos is the answer on the left by COS's mark. .card is the labelled card, as before, for every other caller.
    enum Side { case card, you, cos }
    var side: Side = .card
    /// Under .you's bubble ("You, <time>").
    var caption: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch side {
        case .card: card
        case .you: youBubble
        case .cos: cosSide
        }
    }

    /// His words, right, in the chat's bubble (DropInk, the same fill, edge and ink as the COS chat).
    private var youBubble: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(highlighted(text.isEmpty ? "(empty)" : text, query: highlight))
                .font(COSType.body(14)).foregroundStyle(DropInk.youInk)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Self.sentShape.fill(DropInk.youBg))
                .overlay(Self.sentShape.stroke(DropInk.youEdgeReader, lineWidth: 1))
            if let caption {
                Text(caption).font(COSType.body(12)).foregroundStyle(DropInk.tertiary).padding(.trailing, 4)
                    .accessibilityHidden(caption == MessageSides.youCaption)
            }
        }
        .frame(maxWidth: 560, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(MessageSides.youSaid + ": " + text)
    }

    /// The answer, left, by COS's mark; no card around it.
    private var cosSide: some View {
        HStack(alignment: .top, spacing: 10) {
            DropItAvatar(size: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                if text.isEmpty {
                    Text("(empty)").font(.system(size: 13)).foregroundStyle(.secondary)
                } else if let markdownID {
                    COSMarkdownView(text: markdownText, cacheID: markdownID, bodySize: 13)
                        .environment(\.cosMarkdownHighlight, highlight)
                } else {
                    Text(highlighted(text, query: highlight)).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                COSHTMLPreviewCard(text: text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MessageSides.cosSaid)
        .modifier(ActivityCopyMenu(label: "Copy answer", text: markdownID == nil ? nil : text))
    }

    /// The Markdown view's text: lens lists on their own lines (0.5.380), for the card and the COS side alike.
    private var markdownText: String { lensLists ? LensAnswerStructure.structure(text) : text }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label.uppercased())
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(.primary)
            if text.isEmpty {
                Text("(empty)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else if let markdownID {
                COSMarkdownView(text: markdownText, cacheID: markdownID, bodySize: 13)
                    .environment(\.cosMarkdownHighlight, highlight)
            } else {
                // Marks every occurrence of the query inside the text. A tinted ROW says
                // "somewhere in here"; this says exactly where (Miles, 2026-08-31).
                Text(highlighted(text, query: highlight))
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(17)
        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(tint.opacity(0.22), lineWidth: 1))
        // The COS side copies its whole answer as stored; Copy turn above copies both sides.
        .modifier(ActivityCopyMenu(label: "Copy answer", text: markdownID == nil ? nil : text))
    }

    /// Yellow on dark, amber on light; both carry dark ink, so the mark reads at a glance in
    /// either scheme. The Markdown side marks the same term on its rendered words
    /// (COSMarkdownInline.highlighting), so a term inside `**bold**` still lights up.
    private func highlighted(_ text: String, query: String) -> AttributedString {
        var attributed = AttributedString(text)
        let fill = colorScheme == .dark
            ? Color(red: 1.0, green: 0.85, blue: 0.30)
            : Color(red: 1.0, green: 0.80, blue: 0.20)
        for r in SearchMark.ranges(in: text, query: query) {
            if let lo = AttributedString.Index(r.lowerBound, within: attributed),
               let hi = AttributedString.Index(r.upperBound, within: attributed) {
                attributed[lo..<hi].backgroundColor = fill
                attributed[lo..<hi].foregroundColor = Color.black
            }
        }
        return attributed
    }
}

/// Copies a COS answer as stored: the Markdown, byte for byte, never the rendered words
/// (the same rule as Copy turn). The context menus on the Messages COS card ("Copy answer")
/// and the session chat reply ("Copy reply") both come through here. A reply renders as one
/// Text per block, so selecting it cannot take the whole answer in one go; this can.
@MainActor
enum ActivityAnswerCopy {
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// A context menu with one copy action, on a view that has something to copy; `text` nil
/// adds no menu at all (the YOU card, an empty answer).
struct ActivityCopyMenu: ViewModifier {
    let label: String
    let text: String?

    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content.contextMenu { Button(label) { ActivityAnswerCopy.copy(text) } }
        } else {
            content
        }
    }
}

private struct StartAgentSessionSheet: View {
    @ObservedObject var store: WorkHandoffStore
    let onStart: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var words = ""
    @State private var picked = ""
    @State private var loading = true
    @State private var sending = false
    @State private var error: String?
    private var choices: [WorkModelChoice] {
        store.models.filter { $0.available && ["claude", "codex"].contains($0.provider) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Start a session").font(.title2.bold())
            COSDropdown("Assistant", selection: $picked,
                        options: choices.map { COSDropdownOption($0.id, $0.title) })
            TextField("First message", text: $words, axis: .vertical)
                .textFieldStyle(.plain)
                .cosField()
                .lineLimit(3...8)
            if let error { Text(error).foregroundStyle(.secondary) }
            else if loading { ProgressView().controlSize(.small) }
            else if choices.isEmpty { Text("No Claude or Codex model is available on this Mac.") }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start session") {
                    guard !sending, let choice = choices.first(where: { $0.id == picked }) else { return }
                    sending = true
                    let id = UUID().uuidString.lowercased()
                    let prompt = words.trimmingCharacters(in: .whitespacesAndNewlines)
                    let source = WorkSource(id: "session:" + id, title: String(prompt.prefix(70)),
                                            revision: "1", project: "", context: "", standaloneSession: true)
                    Task {
                        await store.submit(source: source, mode: .newSession, session: nil, model: choice, prompt: prompt, intentID: id)
                        sending = false
                        if let row = store.receipts.first(where: { $0.id == id }) {
                            if row.status == "refused" { error = row.detail; return }
                            onStart(id)
                            dismiss()
                        } else { error = store.error ?? "Could not start the session. Try again." }
                    }
                }
                .disabled(loading || store.busy || picked.isEmpty || words.utf16.count > WorkHandoffStore.draftLimit ||
                          words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22).frame(minWidth: 380, idealWidth: 440)
        .disabled(sending).interactiveDismissDisabled(sending)
        .task {
            await store.refresh()
            picked = choices.first(where: { $0.id == "opus" })?.id ?? choices.first?.id ?? ""
            loading = false
        }
    }
}

/// One assistant reply in the session chat: Markdown, as in the session's stored turns above,
/// in a bubble that hugs its words up to the row. COSMarkdownBlocks fills the width it is
/// offered (right for Meetings, Threads and Messages), so before this a "Done." reply drew a
/// full-width bubble where the plain Text it replaced had hugged its text.
struct SessionChatReplyBubble: View {
    let text: String
    let id: String

    var body: some View {
        SessionChatHugWidth {
            COSMarkdownView(text: text, cacheID: "chat:\(id)")
        }
        .padding(10)
        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 11))
        .contextMenu { Button("Copy reply") { ActivityAnswerCopy.copy(text) } }
    }
}

/// Sizes its one child to the child's own (ideal) width, capped at the width offered, then
/// lays it out at that width. A short reply hugs its text; a long one takes the row, exactly
/// as wide as before (the HStack's Spacer keeps its 60 pt).
struct SessionChatHugWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        let width = min(ideal.width, proposal.width ?? ideal.width)
        return CGSize(width: width, height: child.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// 0.5.388 (D4 item 7, X1 contract v1): a question a live Claude session waits on. Held and answerable: its options, an
/// Other box and Send answer (the caller keeps "Answer in ..." beside it). At the Mac: the words, read only. Answered: one
/// line. Nothing here approves a tool or hands a question back; those stay on the glasses, the phone and the Mac.
/// 0.5.389 (D4, X1 DESIGN_turn_end_ask): a Claude session whose turn ended with the app's next-step box. A choice goes
/// through this session's own Continue (the composer's send, with its gates and confirmations) as an attributed reply;
/// typing in the composer is the other reply. "Answer in ..." stays: pressing the app's own button is the person's voice.
struct TurnEndAskBlock: View {
    @ObservedObject var model: ControllerModel
    let session: ClaudeSession
    let ask: TodayHome.TurnEndAsk
    let answerLabel: String
    @State private var other = ""

    private func send(_ words: String) {
        model.sendTurnEndAnswer(words, askID: ask.id)
    }

    var body: some View {
        let gate = model.sessionChatGateMessage(for: session)
        let busy = model.chatSending || model.chatPolling || model.openClaudeRow.map { !ClaudeSession.sameSession($0.id, session.id) } ?? true
        VStack(alignment: .leading, spacing: 8) {
            Text(TodayHome.turnEndAskedLine)
                .font(COSType.body(12.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(ask.ask.map { "\u{201C}" + $0 + "\u{201D}" } ?? TodayHome.wordsUnavailableLine)
                .font(COSType.body(12.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(ask.choices, id: \.self) { choice in
                    Button(choice) { send(TodayHome.turnEndReply(choice: choice)) }
                        .buttonStyle(COSPrimaryButtonStyle())
                        .controlSize(.small)
                        .disabled(gate != nil || busy)
                }
                Button(answerLabel) { model.openSessionInPlatform(session) }
                    .buttonStyle(COSQuietButtonStyle())
                    .controlSize(.small)
                    .disabled(model.platformOpening)
                    .accessibilityIdentifier("session-answer-at-prompt")
            }
            HStack(spacing: 8) {
                TextField(TodayHome.turnEndOtherLabel, text: $other)
                    .textFieldStyle(.plain)
                    .cosField()
                    .disabled(gate != nil || busy)
                Button("Send") {
                    if let words = TodayHome.turnEndReply(other: other) { send(words) }
                }
                .controlSize(.small)
                .disabled(gate != nil || busy || TodayHome.turnEndReply(other: other) == nil)
            }
            Text(gate ?? TodayHome.turnEndHonestLine)
                .font(COSType.body(11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("session-turn-end-ask")
    }
}

struct SessionQuestionCard: View {
    @ObservedObject var model: ControllerModel
    let question: TodayHome.SessionQuestion
    /// Where the prompt is ("in Claude", "in iTerm2", "at its prompt"), for the outcome lines.
    let place: String
    @State private var picks: [TodayHome.QuestionPick] = []
    /// The question the picks belong to (Q1 M1): another key starts empty.
    @State private var picksKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if question.state == .answered || model.sessionQuestionNotes[question.key] == .answered {
                Text(TodayHome.answeredLine).font(COSType.body(12.5, weight: .medium))
            } else {
                if question.answerable {
                    Text(TodayHome.heldLine).font(COSType.body(12)).foregroundStyle(.secondary)
                }
                ForEach(Array(question.questions.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.question)
                            .font(COSType.body(13, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        ForEach(item.options, id: \.label) { option in optionRow(index, item, option) }
                        if question.answerable {
                            TextField("Other", text: otherBinding(index, single: !item.multiSelect))
                                .textFieldStyle(.plain)
                                .cosField()
                        }
                    }
                }
                if question.answerable {
                    let sending = model.sessionQuestionSending.contains(question.key)
                    Button(sending ? "Sending\u{2026}" : "Send answer") {
                        Task { await model.answerSessionQuestion(question, picks: picks, place: place) }
                    }
                    .buttonStyle(COSPrimaryButtonStyle())
                    .controlSize(.small)
                    .disabled(sending || TodayHome.answerBody(question, picks: picks, clientAnswerId: "control-check") == nil)
                    .accessibilityIdentifier("session-question-send")
                }
                switch model.sessionQuestionNotes[question.key] {
                case .settled(let line)?:
                    Text(line).font(COSType.body(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                case .failed(let line)?:
                    Text(line).font(COSType.body(12)).foregroundStyle(COSPalette.danger).fixedSize(horizontal: false, vertical: true)
                default:
                    EmptyView()
                }
            }
        }
        .onAppear { resetPicks() }
        .onChange(of: question.key) { _, _ in resetPicks() }
    }

    private func resetPicks() {
        picks = TodayHome.picks(picks, keptFor: picksKey, question: question)
        picksKey = question.key
    }

    @ViewBuilder
    private func optionRow(_ index: Int, _ item: TodayHome.SessionQuestion.Item, _ option: TodayHome.SessionQuestion.Option) -> some View {
        let chosen = picks.indices.contains(index) && picks[index].labels.contains(option.label)
        let line = HStack(alignment: .firstTextBaseline, spacing: 8) {
            if question.answerable {
                Image(systemName: item.multiSelect ? (chosen ? "checkmark.square.fill" : "square") : (chosen ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 12))
                    .foregroundStyle(chosen ? COSPalette.accent : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(option.label).font(COSType.body(12.5)).fixedSize(horizontal: false, vertical: true)
                if !option.detail.isEmpty {
                    Text(option.detail).font(COSType.body(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if question.answerable {
            Button { choose(index, item, option.label) } label: { line.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .disabled(model.sessionQuestionSending.contains(question.key))
                .accessibilityAddTraits(chosen ? .isSelected : [])
        } else {
            line
        }
    }

    private func choose(_ index: Int, _ item: TodayHome.SessionQuestion.Item, _ label: String) {
        guard picks.indices.contains(index) else { return }
        if item.multiSelect {
            if picks[index].labels.contains(label) { picks[index].labels.remove(label) } else { picks[index].labels.insert(label) }
        } else {
            picks[index].labels = [label]; picks[index].other = ""
        }
    }

    private func otherBinding(_ index: Int, single: Bool) -> Binding<String> {
        Binding(
            get: { picks.indices.contains(index) ? picks[index].other : "" },
            set: { text in
                guard picks.indices.contains(index) else { return }
                picks[index].other = text
                if single && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { picks[index].labels = [] }
            })
    }
}

struct ClaudeSessionDetailPane: View {
    @ObservedObject var model: ControllerModel
    /// 0.5.241: the Work handoff that started or sent to this session, if any.
    var workReceipt: WorkHandoffReceipt? = nil
    var onOpenWork: ((String) -> Void)? = nil
    /// 0.5.387 (D4): the app holding this session's prompt (Today's host read), so a pending question names it.
    var host: TodayHome.Host? = nil

    /// A server-run session has no title of its own ("Claude session"); the Work item names it.
    nonisolated static func headerTitle(detail: String?, row: String?, workTitle: String?) -> String {
        let generic: Set<String> = ["", "Claude session", "Session"]
        if let detail, !generic.contains(detail) { return detail }
        if let workTitle, !workTitle.isEmpty { return workTitle }
        if let row, !row.isEmpty { return row }
        return detail ?? "Session"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let row = model.openClaudeRow {
                        Text(row.providerLabel.uppercased())
                            .font(COSType.mono(9, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(Self.tint(row.provider))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Self.tint(row.provider).opacity(0.14)))
                    }
                    Text(Self.headerTitle(detail: model.claudeSessionDetail?.title, row: model.openClaudeRow?.title,
                                          workTitle: workReceipt?.sessionTitle))
                        .font(COSType.display(22, weight: .medium))
                        .textSelection(.enabled)
                }
                Text(model.openClaudeRow?.isScheduledJob == true
                     ? "Scheduled job · started by COS"
                     : (model.claudeSessionDetail?.subtitle ?? "Read-only · local transcript"))
                    .font(COSType.body(12))
                    .foregroundStyle(.secondary)
                if let cwd = model.claudeSessionDetail?.cwd, !cwd.isEmpty {
                    Text(cwd)
                        .font(COSType.mono(10.5))
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
                if let receipt = workReceipt {
                    HStack(spacing: 10) {
                        Text("From Work · \(receipt.workTitle) · \(receipt.status.capitalized)")
                            .font(COSType.body(12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let onOpenWork {
                            Button("Open in Work") { onOpenWork(receipt.workID) }
                                .buttonStyle(COSQuietButtonStyle())
                                .controlSize(.small)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 12)
            Divider()
            // 0.5.387 (D4): a question at the session's own prompt cannot be answered from here, so say where it is
            // and open that app. Its words show read only when the helper read them; a failed open says so below.
            if let row = model.openClaudeRow, case let live = model.petSession(id: row.id) ?? row,
               let answer = TodayHome.answerAtPrompt(live, host: host) {
                VStack(alignment: .leading, spacing: 8) {
                    // 0.5.389 (D4): a turn that ended with the app's next-step box is answered by a reply, so its choices send.
                    if let turnEnd = TodayHome.turnEndAsk(live) {
                        TurnEndAskBlock(model: model, session: live, ask: turnEnd, answerLabel: answer)
                    } else {
                    // 0.5.388 (D4 item 7): a question the server holds is answered here; its words otherwise.
                    let card = model.sessionQuestion(for: live)
                    if card?.answerable != true {
                        Text(TodayHome.promptPendingLine)
                            .font(COSType.body(12.5, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    switch TodayHome.pendingWords(live, card: card) {
                    case .card(let shown):
                        SessionQuestionCard(model: model, question: shown, place: TodayHome.promptPlace(live, host: host))
                            .id(shown.key)
                    case .words(let quote):
                        Text("\u{201C}" + quote + "\u{201D}")
                            .font(COSType.body(12.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    case .none:
                        Text(TodayHome.wordsUnavailableLine)
                            .font(COSType.body(12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if card?.answerable == true {
                        Button(answer) { model.openSessionInPlatform(live) }
                            .buttonStyle(COSQuietButtonStyle())
                            .controlSize(.small)
                            .disabled(model.platformOpening)
                            .accessibilityIdentifier("session-answer-at-prompt")
                    } else {
                        Button(answer) { model.openSessionInPlatform(live) }
                            .buttonStyle(COSPrimaryButtonStyle())
                            .controlSize(.small)
                            .disabled(model.platformOpening)
                            .accessibilityIdentifier("session-answer-at-prompt")
                    }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(COSPalette.accent.opacity(0.06))
                Divider()
            }

            // 0.5.343: the conversation builds in place on first open (COSBuildUp); the chain is today's.
            COSBuildUp(.turns(6), tune: .sessionTurns, loading: !(model.openClaudeRow?.isScheduledJob ?? false) && model.claudeSessionDetailLoading && model.claudeSessionDetail == nil,
                       landed: model.claudeSessionDetail != nil, failed: model.claudeSessionDetailError != nil, label: "Loading session", key: model.openClaudeRow.map { AnyHashable($0.id) }) {
                VStack(alignment: .leading, spacing: 0) {
            if let row = model.openClaudeRow, row.isScheduledJob {
                // 0.5.229: a scheduled job keeps no conversation; show what COS knows about the run.
                ScheduledJobFacts(row: row)
                Spacer()
            } else if model.claudeSessionDetailLoading && model.claudeSessionDetail == nil {
                ProgressView("Loading session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.claudeSessionDetailError, model.claudeSessionDetail == nil {
                Text(error)
                    .font(COSType.body(12))
                    .foregroundStyle(.secondary)
                    .padding(24)
                if let row = model.openClaudeRow {
                    Button("Retry") { model.openClaudeSession(row) }
                        .padding(.horizontal, 24)
                }
                Spacer()
            } else if let detail = model.claudeSessionDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 0.5.233: what the session is doing RIGHT NOW, from the server's
                        // stream; the turns below are the stored conversation.
                        SessionActivityFeed(feed: model.sessionFeed, queued: model.openClaudeRow?.queuedTurns ?? 0)
                        if detail.truncated {
                            Text("Showing the last \(detail.turns.count) of \(detail.totalTurns) turns. Copy session keeps the original request plus the newest context.")
                                .font(COSType.body(11.5))
                                .foregroundStyle(.secondary)
                        }
                        if detail.turns.isEmpty {
                            Text("This session has no user or assistant prose stored.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(detail.turns) { turn in
                            VStack(alignment: .leading, spacing: 8) {
                                SessionTurnHeading(turn: turn)
                                // 0.5.232: a reply is Markdown (headings, lists, tables,
                                // code); what you typed is shown as you typed it.
                                if turn.isUser {
                                    Text(turn.text)
                                        .font(COSType.body(12.5))
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                } else {
                                    // 0.5.380: a local link reads as its card's words and a local image token goes (its card
                                    // is below), as on Control Web. Copy session still copies the stored text.
                                    COSMarkdownView(text: SessionReplyLinks.readerText(turn.text))
                                }
                                // 0.5.380: the files and images this turn made, as cards that open with Quick Look.
                                SessionPreviewTurnCards(store: model.sessionPreviews, turnID: turn.id)
                            }
                            .modifier(SessionTurnBubble(isUser: turn.isUser))
                        }
                        // Cards whose reply is not among the turns shown (no time to place them by, or older).
                        SessionPreviewUnplacedCards(store: model.sessionPreviews)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
                }
            }
            if let row = model.openClaudeRow, !row.isScheduledJob {
                Divider()
                HStack(spacing: 10) {
                    // 0.5.250: not while the COS server is still running a Work New session's first turn (two writers).
                    // K1 P10 (QA C9): a session that ran on a key never opens in its app, where it would resume on the plan.
                    if KeyLanes.refusal(sessionID: row.sessionId) == nil {
                        Button("Open in platform") { model.openSessionInPlatform(row) }
                            .disabled(row.heldByServer || model.platformOpening)
                            .help(row.heldByServer ? "Still running on the COS server. It opens in the app when the first reply is done." : "")
                    }
                    if let detail = model.claudeSessionDetail {
                        Button("Copy session") { model.copyClaudeSession() }
                            .disabled(detail.copyText.isEmpty)
                        Spacer()
                        Text("Kickstart brief for another agent. Not a Claude Code resume.")
                            .font(COSType.body(11))
                            .foregroundStyle(.tertiary)
                    } else {
                        Spacer()
                    }
                }
                .buttonStyle(COSQuietButtonStyle())
                .controlSize(.small)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                if model.platformOpenSessionID == row.id, let notice = model.platformOpenNotice {
                    Text(verbatim: notice)
                        .font(COSType.body(12))
                        .foregroundStyle(COSPalette.accent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 10)
                        .accessibilityIdentifier("session-platform-open-notice")
                }
                if let note = model.copyNote {
                    Text(note)
                        .font(COSType.body(11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 10)
                }
            }
            // At the pane ROOT, outside the `if let detail` branch, so the
            // composer renders on the local-transcript-error path too — a
            // Desktop-store session has no local JSONL, and it is exactly the
            // session the server-side Continue can still reach. 0.5.229: a
            // scheduled job has nothing to continue.
            if model.openClaudeRow?.workRunning == true {
                // 0.5.250: the COS server is still writing this Work New session; a Continue now would be a second writer.
                Text("Still running its first turn on the COS server. You can continue it once that finishes.")
                    .font(COSType.body(11.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 24).padding(.vertical, 12)
            } else if model.openClaudeRow?.isScheduledJob != true {
                SessionChatComposer(model: model, files: model.sessionFiles)
            }
        }
        // 0.5.380: Quick Look on the private copy; closing it deletes the copy (SessionPreviewStore.quickLookURL).
        // 0.5.388 (D4 item 7): while a session here waits on a question, its card stays current (the model reads at most
        // every 10 seconds and only while a Claude session is waiting).
        .task(id: model.openClaudeRow?.id) {
            while !Task.isCancelled {
                await model.loadSessionQuestionsIfWaiting()
                try? await Task.sleep(for: .seconds(ControllerModel.sessionQuestionsMinSeconds))
            }
        }
        .background(SessionPreviewQuickLook(store: model.sessionPreviews))
        .cosConfirm(
            "Send into an open session?",
            isPresented: Binding(
                get: { model.chatCautionPending },
                set: { if !$0 { model.cancelChatCaution() } }
            ),
            message: "Another app on this Mac has this session open. It looks idle right now, but a reply will run with that session's own permissions.",
            actions: [
                .destructive("Send anyway") { model.confirmChatCaution() },
                .cancel(),
            ]
        )
    }

    private static func tint(_ provider: String) -> Color {
        switch provider {
        case "codex": Color(red: 0.10, green: 0.55, blue: 0.48)
        case "cursor": Color(red: 0.42, green: 0.38, blue: 0.86)
        default: Color(red: 0.78, green: 0.45, blue: 0.22)
        }
    }
}

private struct SessionTurnBubble: ViewModifier {
    let isUser: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isUser {
            content
                .foregroundStyle(DropInk.youInk)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(ActivityMessageCard.sentShape.fill(DropInk.youBg))
                .overlay(ActivityMessageCard.sentShape.stroke(DropInk.youEdgeReader, lineWidth: 1))
                .overlay(alignment: .trailing) {
                    Capsule().fill(DropInk.youEdgeReader).frame(width: 2).padding(.vertical, 7)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .frame(maxWidth: 560, alignment: .trailing)
                .padding(.leading, 28)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(COSPalette.line, lineWidth: 1))
        }
    }
}

struct SessionTurnHeading: View {
    let turn: ClaudeSessionTurn

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(turn.isUser ? "YOU" : "ASSISTANT")
                .font(COSType.mono(9.5, weight: .semibold))
                .tracking(1.2)
            if let date = ActivityHome.stamp(turn.timestamp) {
                Text(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))
                    .help(date.formatted(date: .complete, time: .standard))
            } else if !turn.isUser {
                Text("Time unavailable")
            }
        }
        .font(COSType.body(11))
        .foregroundStyle(.secondary)
    }
}

// MARK: - Session file and image cards (0.5.380, preview engine phase 1)

/// The cards placed on one turn of the Sessions pane.
struct SessionPreviewTurnCards: View {
    @ObservedObject var store: SessionPreviewStore
    let turnID: String

    var body: some View {
        if let groups = store.placement.byTurn[turnID], !groups.isEmpty {
            SessionPreviewGroups(store: store, groups: groups)
                .padding(.top, 2)
        }
    }
}

/// Cards the pane could not put beside a turn on screen, after the conversation.
struct SessionPreviewUnplacedCards: View {
    @ObservedObject var store: SessionPreviewStore

    var body: some View {
        if !store.placement.unplaced.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("From recent replies")
                    .font(COSType.body(12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                SessionPreviewGroups(store: store, groups: store.placement.unplaced)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(COSPalette.line, lineWidth: 1))
        }
    }
}

/// Hosts Quick Look for the pane. A zero-size view that lives as long as the pane does.
struct SessionPreviewQuickLook: View {
    @ObservedObject var store: SessionPreviewStore

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .quickLookPreview($store.quickLookURL)
            .onDisappear { store.quickLookURL = nil }
    }
}

struct SessionPreviewGroups: View {
    @ObservedObject var store: SessionPreviewStore
    let groups: [SessionPreviewTurn]

    var body: some View {
        let items = groups.flatMap(\.items)
        let pictures = items.filter(\.isPicture)
        let files = items.filter { !$0.isPicture }
        let more = groups.reduce(0) { $0 + $1.more }
        VStack(alignment: .leading, spacing: 10) {
            if groups.contains(where: \.previewsOff) {
                Text(SessionPreviewStore.offLine)
                    .font(COSType.body(11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !pictures.isEmpty || more > 0 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 132), spacing: 10, alignment: .topLeading)],
                          alignment: .leading, spacing: 10) {
                    ForEach(pictures) { item in SessionPreviewPictureCard(store: store, item: item) }
                    if more > 0 {
                        Text("+\(more) more")
                            .font(COSType.body(12))
                            .foregroundStyle(.secondary)
                            .frame(width: 88, height: 88)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(COSPalette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                            .help(more == 1 ? "One more image in this step is not shown here." : "\(more) more images in this step are not shown here.")
                    }
                }
            }
            ForEach(files) { item in SessionPreviewFileCard(store: store, item: item) }
        }
    }
}

/// A picture: its thumbnail, fetched when the card first appears, or its state in words.
struct SessionPreviewPictureCard: View {
    @ObservedObject var store: SessionPreviewStore
    let item: SessionPreviewItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { store.open(item) } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(COSPalette.raised)
                    if let image = store.thumbnails[item.id] {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 132, height: 88, alignment: .top)
                            .clipped()
                    } else if let line = item.unavailableLine {
                        Text(line)
                            .font(COSType.body(10.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(8)
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 18))
                            .foregroundStyle(.tertiary)
                    }
                    if store.opening == item.id { ProgressView().controlSize(.small) }
                }
                .frame(width: 132, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(COSPalette.line, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!item.opens)
            .help(item.opens ? "Quick Look" : (item.unavailableLine ?? ""))
            .accessibilityLabel(item.opens ? "Quick Look \(item.title)" : "\(item.title). \(item.unavailableLine ?? "")")
            .task(id: item.id) { await store.loadThumbnail(item) }
            Text(item.title)
                .font(COSType.body(11.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 132, alignment: .leading)
            if let note = store.notes[item.id] {
                Text(note)
                    .font(COSType.body(10.5))
                    .foregroundStyle(COSPalette.danger)
                    .frame(width: 132, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A file or a link: its type, name and size, opened with Quick Look on a private copy.
struct SessionPreviewFileCard: View {
    @ObservedObject var store: SessionPreviewStore
    let item: SessionPreviewItem

    var body: some View {
        Button { store.open(item) } label: {
            HStack(alignment: .center, spacing: 12) {
                Text(item.badge)
                    .font(COSType.mono(10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(COSPalette.raised, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(COSPalette.line, lineWidth: 1))
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(COSType.body(13, weight: .medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(item.meta)
                        .font(COSType.body(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let line = store.notes[item.id] ?? item.unavailableLine {
                        Text(line)
                            .font(COSType.body(11.5))
                            .foregroundStyle(store.notes[item.id] != nil ? COSPalette.danger : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if store.opening == item.id {
                    ProgressView().controlSize(.small)
                } else if item.opens {
                    Image(systemName: "eye")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: 560, alignment: .leading)
            .background(COSPalette.raised.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.line, lineWidth: 1))
            .opacity(item.opens ? 1 : 0.8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.opens)
        .help(item.opens ? "Quick Look" : (item.unavailableLine ?? ""))
        .accessibilityLabel(item.opens ? "Quick Look \(item.title)" : "\(item.title). \(item.unavailableLine ?? "")")
    }
}

/// 0.5.229. What Control knows about a scheduled job's run, shown in place of a transcript it never kept.
struct ScheduledJobFacts: View {
    let row: ClaudeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            fact("Job", row.title)
            if !row.jobScript.isEmpty { fact("Script", row.jobScript) }
            if let started = row.createdDate {
                fact("Started", started.formatted(date: .omitted, time: .standard))
            }
            if row.alive {
                fact("Status", "Running")
            } else if let finished = row.updatedDate {
                fact("Finished", finished.formatted(date: .omitted, time: .standard))
                if let started = row.createdDate {
                    fact("Duration", ScheduledJobRun.durationLabel(finished.timeIntervalSince(started)))
                }
            }
            Text("COS started this Claude run in the background. It keeps no conversation to open or continue.")
                .font(COSType.body(11.5))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label.uppercased())
                .font(COSType.mono(9.5, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .font(COSType.body(12.5))
                .textSelection(.enabled)
        }
    }
}

/// Text-only continue under the Session view (0.5.75). Renders only when the
/// server publishes the session's provider as bindable AND the Continue toggle
/// is on — the gate message otherwise. Refusals are verdicts: the server copy
/// renders verbatim (Text(verbatim:) — the LocalizedStringKey overload parses
/// markdown) with the composer disabled, never a spinner.
struct SessionChatComposer: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var files: DropItStore

    var body: some View {
        if let session = model.openClaudeRow {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                if let gate = model.sessionChatGateMessage(for: session) {
                    Text(gate)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                } else {
                    chatBody
                }
            }
        }
    }

    @ViewBuilder
    private var chatBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.chatMessages) { message in
                switch message.role {
                case .user:
                    HStack {
                        Spacer(minLength: 60)
                        Text(verbatim: message.text)
                            .font(.system(size: 12.5))
                            .textSelection(.enabled)
                            .padding(10)
                            .background(ActivitySection.sessions.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                    }
                case .assistant:
                    HStack {
                        SessionChatReplyBubble(text: message.text, id: message.id.uuidString)
                        Spacer(minLength: 60)
                    }
                case .status:
                    Text(verbatim: message.text)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if model.chatPolling {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Working — it keeps running if you close this window.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if model.chatForking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Forking — copying this thread and running your message there…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            // 0.5.238: a thread mid-turn reads as waiting, not refused. Send parks the
            // message and it lands when the turn ends, as it does from the pet and the lens.
            if model.chatRefusal == nil, let hint = model.chatParkHint {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "clock")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(verbatim: hint)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Fork stays available beside the park (QA, 0.5.238).
                    if model.chatForkAvailable {
                        Button("Fork with this message") { model.forkChatThread() }
                            .controlSize(.small)
                            .disabled(model.chatForkPrompt.isEmpty || model.chatForking)
                            .help("Runs your message in a copy of this thread. The original is untouched.")
                    }
                }
            }
            if let refusal = model.chatRefusal {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: refusal)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    if let supplement = model.chatSupplement {
                        Text(verbatim: supplement)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 8) {
                        if model.chatChangedRevision != nil {
                            Button("Refresh") { model.refreshChatTranscript() }
                            Button("Continue anyway") { model.continueChatAnyway() }
                        }
                        if model.chatRetryAvailable {
                            Button("Retry") { model.retryChatTurn() }
                        }
                        if model.chatForkAvailable {
                            Button("Fork with this message") { model.forkChatThread() }
                                .disabled(model.chatForkPrompt.isEmpty || model.chatForking)
                                .help("Runs your message in a copy of this thread. The original is untouched.")
                        }
                    }
                    .controlSize(.small)
                    if model.chatForkAvailable && model.chatForkPrompt.isEmpty && !model.chatForking {
                        Text("Type a message below to fork with it.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if model.chatEditingTurn == nil {
                if !files.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(files.attachments) { file in
                                DropItFileChip(file: file, remove: { files.removeAttachment(file.id) }, retry: { files.retryAttachment(file.id) })
                            }
                        }
                    }.disabled(model.chatSending || model.chatForking)
                }
                if let line = files.line { Text(line).font(.callout).foregroundStyle(.secondary) }
            }
            HStack(alignment: .bottom, spacing: 8) {
                if model.chatEditingTurn == nil, model.status.sessionAttachmentLimit > 0 {
                    Button { MacComposerFilePicker.choose(for: files) } label: {
                        Image(systemName: "paperclip")
                    }
                    .help("Attach files from this Mac")
                    .accessibilityLabel(DropIt.addLabel)
                    .disabled(model.chatSending || model.chatForking || files.attachments.count >= model.status.sessionAttachmentLimit)
                }
                TextField("Continue this session…", text: $model.chatDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .cosField()
                    .lineLimit(1...6)
                    .disabled(model.chatSending || model.chatForking)
                    .onSubmit { model.submitChatFromReturn() }
                Button(model.chatEditingTurn != nil ? "Replace" : (model.chatPolling || model.chatParkHint != nil ? "Queue message" : "Send")) { model.sendChatMessage() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.chatSending || model.chatForking
                        || (model.chatEditingTurn == nil && files.attachments.contains { $0.state != .ready })
                        || model.chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            // 0.5.362: words ⌘K placed here are ready, and Return does not send them. Say what to do.
            if model.chatPrefill.blocksReturn {
                Text("Your words are ready. Edit them, or press Send.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            if model.chatVerdict?.caution == true {
                // 0.5.233: the documented fork mode, named on the composer. The turn lands in
                // the session's transcript through a resume child; the open Desktop tab paints
                // it only when that session is resumed. Queue-and-deliver (server 6.48.1) makes
                // it land the moment the engine closes the turn.
                // 0.5.238: a Codex thread the Codex app holds is the exception (server 6.51.0):
                // the message goes into the app's own queue and shows there.
                Text(model.openClaudeRow?.provider == "codex"
                    ? "The Codex app has this thread open. COS will ask before the first send, then hands your message to the app's own queue, where it shows."
                    : "Another app on this Mac has this session open. COS will ask before the first send. The reply lands in the transcript; the open desk tab will not show it until you resume.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 0.5.235: the queue itself, not only its count. Each parked turn with
            // its place, its text (full when this Mac queued it, the server's
            // 80-character head otherwise) and Cancel while it is still waiting.
            // A delivering row cannot be recalled; a refused or expired row says so
            // for the half hour the server keeps it, so an outcome is never lost.
            let queue = model.chatQueuedTurns
            let waiting = queue.filter(\.isWaiting).count
            if !queue.isEmpty || (model.openClaudeRow?.queuedTurns ?? 0) > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(waiting == 1 ? "1 queued follow-up"
                         : waiting > 1 ? "\(waiting) queued follow-ups"
                         : "Queue")
                        .font(.system(size: 10.5))
                        .foregroundStyle(COSPalette.accent)
                        .help("Queued follow-ups send in order when this session is available.")
                    ForEach(queue) { turn in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(turn.stateLine)
                                .font(COSType.mono(9.5, weight: .bold))
                                .foregroundStyle(turn.isDelivering ? COSPalette.green
                                                 : turn.isWaiting ? COSPalette.accent : COSPalette.amber)
                                .frame(width: 118, alignment: .leading)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: model.queuedTurnText(turn))
                                    .font(COSType.body(11.5))
                                    .foregroundStyle(turn.isWaiting || turn.isDelivering ? Color.primary : Color.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let reason = turn.waitingDetail {
                                    Text(verbatim: reason).font(COSType.body(11)).foregroundStyle(COSPalette.amber)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 8)
                            if turn.cancellable {
                                if model.chatEditingTurn?.clientTurnId == turn.clientTurnId {
                                    Button("Keep it as it was") { model.cancelEditingChatTurn() }
                                        .controlSize(.small)
                                } else {
                                    Button("Edit") { model.beginEditingChatTurn(turn) }
                                        .controlSize(.small)
                                        .help("Put this message in the composer. Send replaces it in the queue.")
                                }
                                Button("Cancel") { model.cancelChatQueuedTurn(turn) }
                                    .controlSize(.small)
                                    .help("Cancel this queued message. It will not be sent.")
                            }
                        }
                        .padding(8)
                        .background(model.chatEditingTurn?.clientTurnId == turn.clientTurnId
                                    ? COSPalette.amber.opacity(0.10) : COSPalette.card,
                                    in: RoundedRectangle(cornerRadius: 9))
                    }
                    if let note = model.chatQueueNote {
                        Text(verbatim: note)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 9)
                .overlay(alignment: .leading) {
                    Capsule().fill(COSPalette.accent).frame(width: 3)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }
}

/// The live block at the top of a session pane (0.5.233): the state line with its
/// clock, the current prompt, the last eight tool lines. Elapsed ticks locally once a
/// second; the feed itself moves only on the server's events. When the stream is not
/// available the block says so in one line and the polled turns below stand.
struct SessionActivityFeed: View {
    let feed: SessionLiveFeed?
    var queued: Int = 0

    private var tint: Color {
        switch feed?.agentState ?? feed?.state {
        case "running", "working": COSPalette.green
        case "waiting": COSPalette.amber
        case "failed": COSPalette.danger
        default: COSPalette.muted
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ACTIVITY")
                .font(COSType.mono(9.5, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(.secondary)
            if let feed, feed.connected || feed.lastSeq > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(tint).frame(width: 8, height: 8)
                        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 }
                    Text(feed.stateWord)
                        .font(COSType.body(13, weight: .semibold))
                    if !feed.stateDetail.isEmpty {
                        Text(feed.stateDetail)
                            .font(COSType.body(12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    // 0.5.337 (performance audit note): the clock ticks only while the session works or waits; an idle
                    // or finished session's time does not need a redraw every second (a 1 s timer ran for every feed).
                    if ["Working", "Waiting"].contains(feed.stateWord) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in Self.elapsedText(feed, now: context.date) }
                    } else {
                        Self.elapsedText(feed, now: Date())
                    }
                }
                if !feed.prompt.isEmpty {
                    Text(feed.prompt)
                        .font(COSType.body(12.5))
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !feed.tools.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(feed.tools) { tool in
                            Text(tool.line)
                                .font(COSType.mono(10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                HStack(spacing: 10) {
                    if feed.missed > 0 {
                        Text("missed \(feed.missed)").font(COSType.mono(9.5)).foregroundStyle(COSPalette.amber)
                    }
                    if queued > 0 {
                        Text(queued == 1 ? "1 queued" : "\(queued) queued").font(COSType.mono(9.5)).foregroundStyle(COSPalette.accent)
                    }
                    if let reason = feed.fallbackReason, reason == "reconnecting" {
                        Text("reconnecting…").font(COSType.mono(9.5)).foregroundStyle(COSPalette.muted)
                    }
                }
            } else if let reason = feed?.fallbackReason {
                Text(fallbackLine(reason))
                    .font(COSType.body(11.5))
                    .foregroundStyle(.secondary)
            } else {
                Text("Connecting to the live feed…")
                    .font(COSType.body(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(COSPalette.raised, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(COSPalette.line, lineWidth: 1))
    }

    static func elapsedText(_ feed: SessionLiveFeed, now: Date) -> some View {
        Text(feed.elapsed(now: now)).font(COSType.mono(11)).foregroundStyle(COSPalette.muted).monospacedDigit()
    }

    private func fallbackLine(_ reason: String) -> String {
        switch reason {
        case "http_404": "No live feed for this session (no transcript to follow); showing the stored turns."
        case "http_503": "The server has no room for another live feed right now; showing the stored turns."
        case "reconnecting": "Reconnecting to the live feed…"
        case "stream_lost": "The live feed stopped answering; showing the stored turns. Reopen the session to try again."
        default: "Live feed unavailable (\(reason)); showing the stored turns."
        }
    }
}

struct MeetingStatusPills: View {
    let isNew: Bool
    let tag: MeetingVoiceTag?

    var body: some View {
        HStack(spacing: 6) {
            if isNew { pill("New", COSPalette.amber) }
            switch tag {
            case .reviewed:
                pill("Reviewed", COSPalette.green)
            case .needsNames(let count):
                pill(count == 1 ? "1 to name" : "\(count) to name", COSPalette.amber)
            case nil:
                EmptyView()
            }
        }
    }

    private func pill(_ text: String, _ tint: Color) -> some View {
        Text(text.uppercased())
            .font(COSType.mono(8.5, weight: .bold))
            .tracking(0.5)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}


// ── Memories web host ─────────────────────────────────────────────

/// Marks a Needs you item that may give up part of its width (a session item, whose title truncates).
private struct NeedsFlowShrinks: LayoutValueKey {
    static let defaultValue = false
}

/// 0.5.259: the Needs you line's rows, placed by ActivityHome.flow. A session item that nearly fits the rest of a row
/// truncates its title rather than start a new row; the backlog segment never shrinks.
private struct NeedsFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func places(_ subviews: Subviews, width: CGFloat) -> [ActivityHome.FlowPlace] {
        ActivityHome.flow(ideal: subviews.map { $0.sizeThatFits(.unspecified).width },
                          shrinks: subviews.map { $0[NeedsFlowShrinks.self] }, width: width, spacing: spacing)
    }

    private func rows(_ subviews: Subviews, _ places: [ActivityHome.FlowPlace]) -> [CGFloat] {
        var heights: [CGFloat] = []
        for (subview, place) in zip(subviews, places) {
            let height = subview.sizeThatFits(ProposedViewSize(width: place.width, height: nil)).height
            if place.row < heights.count { heights[place.row] = max(heights[place.row], height) } else { heights.append(height) }
        }
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width + spacing }
        let heights = rows(subviews, places(subviews, width: width))
        return CGSize(width: width, height: heights.reduce(0, +) + lineSpacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = places(subviews, width: bounds.width)
        let heights = rows(subviews, placed)
        for (subview, place) in zip(subviews, placed) {
            let y = bounds.minY + heights.prefix(place.row).reduce(0, +) + lineSpacing * CGFloat(place.row)
            subview.place(at: CGPoint(x: bounds.minX + place.x, y: y), proposal: ProposedViewSize(width: place.width, height: nil))
        }
    }
}

/// A session's provider mark (Resources/mark-claude.svg, mark-codex.svg, mark-cursor.svg), drawn the way Sessions draws
/// it: a template image tinted by its caller.
struct ActivityProviderMark: View {
    let session: ClaudeSession
    var size: CGFloat = 12

    var body: some View {
        switch session.petProviderMark {
        case .asset(let name):
            Image(nsImage: COSBrand.svg(name))
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: size - 1, weight: .semibold))
        }
    }
}

/// 0.5.259 board 3: one session's desk on the Sessions card. Its provider mark, colored by state: working (gold, with a
/// slow glow that is still under Reduce Motion), asked you something (amber, with a dot), quiet and may need you (dashed
/// amber), finished today (green, with a tick). Help text: "<title> · <state> · <age>". A click opens the session the way
/// Sessions does. It plays no sound.
private struct ActivityDeskMark: View {
    let desk: ActivityHome.Desk
    let now: Date
    let reduceMotion: Bool
    let open: () -> Void
    @State private var glow = false

    private var tint: Color {
        switch desk.state {
        case .working: COSPalette.gold
        case .asked, .maybe: COSPalette.amber
        case .finished: COSPalette.green
        }
    }

    var body: some View {
        Button(action: open) {
            ActivityProviderMark(session: desk.session, size: 12)
                .foregroundStyle(tint)
                .frame(width: ActivityHome.deskWidth, height: ActivityHome.deskHeight)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(desk.state == .asked ? COSPalette.amber.opacity(0.14) : COSPalette.raised))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(tint.opacity(desk.state == .finished ? 0.7 : 1),
                                      style: StrokeStyle(lineWidth: desk.state == .maybe ? 1.4 : 1, dash: desk.state == .maybe ? [3, 2] : []))
                }
                .background {
                    // The glow: a soft gold ring that breathes while the session works.
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(COSPalette.gold.opacity(glow ? 0.30 : 0), lineWidth: 4)
                        .padding(-2)
                }
                .overlay(alignment: .topTrailing) {
                    if desk.state == .asked {
                        Circle().fill(COSPalette.amber)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(COSPalette.card, lineWidth: 1.5))
                            .offset(x: 3, y: -3)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if desk.state == .finished {
                        Image(systemName: "checkmark")
                            .font(.system(size: 6.5, weight: .heavy))
                            .foregroundStyle(COSPalette.green)
                            .frame(width: 11, height: 11)
                            .background(Circle().fill(COSPalette.card))
                            .offset(x: 4, y: 4)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(desk.help(now: now))
        .accessibilityLabel(desk.help(now: now))
        .onAppear { breathe() }
        .onChange(of: reduceMotion) { _, _ in breathe() }
        .onChange(of: desk.state) { _, _ in breathe() }
    }

    /// The glow runs only where ActivityHome says it may: a working desk, and never under Reduce Motion.
    private func breathe() {
        guard desk.state.glows(reduceMotion: reduceMotion) else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { glow = false }
            return
        }
        withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { glow = true }
    }
}

/// Hosts Resources/memories/memories.html. The page never holds the API token:
/// it posts `{id, op, args}` and this coordinator runs the helper (or a native
/// action) and resolves the page's promise with `{ok, message, details}`.
struct MemoriesWebView: NSViewRepresentable {
    @ObservedObject var model: ControllerModel
    @Environment(\.colorScheme) private var colorScheme
    /// 0.5.259: the view the page opens on ("review" from the home's memories item), through the page's own
    /// cosBridge.show once it has loaded. nil opens it as before.
    var initialView: String? = nil
    /// 0.5.362: ⌘K's count of asks for a view. A change tells a page that is already open to show `initialView` (it reads it once, when made).
    var request = 0
    var openSection: (ActivitySection) -> Void

    /// The script that opens the page on `view`. Only the page's own view names pass.
    static func openScript(_ view: String?) -> String? {
        guard let view, ["recent", "applied", "memories", "review", "knowledge"].contains(view) else { return nil }
        return "window.cosBridge && window.cosBridge.show('\(view)')"
    }

    static var bundleURL: URL? {
        Bundle.main.url(forResource: "memories", withExtension: "html", subdirectory: "memories")
    }

    /// Every op the page may post, mapped to the helper command that answers it.
    /// A name outside this table is refused, so the page cannot reach any other
    /// helper verb (and never a lifecycle or install command).
    static let helperOps: [String: ([String: Any]) -> [String]] = [
        "status": { _ in ["status"] },
        "learning.list": { a in
            var cmd = ["context-learning", "--limit", MemoriesWebView.bounded(a["limit"], 50, 1, 50), "--days", MemoriesWebView.bounded(a["days"], 90, 1, 3650)]
            // 0.5.216: the page may ask for one projector event kind (Applied this week
            // is `used`). Only the closed vocabulary is forwarded; anything else is
            // dropped, and the page fails closed when the rows come back unfiltered.
            if let kind = MemoriesWebView.learningKind(a["kind"]) { cmd += ["--kind", kind] }
            if let ts = a["sinceTs"] as? String, !ts.isEmpty { cmd += ["--since-ts", ts] }
            if let id = a["sinceEventId"] as? String, !id.isEmpty { cmd += ["--since-event-id", id] }
            return cmd
        },
        "learning.review": { a in ["context-learning", "--to-review", "--limit", MemoriesWebView.bounded(a["limit"], 200, 1, 200)] },
        "learning.event": { a in ["context-learning", "--id", MemoriesWebView.text(a["id"], 64)] },
        "learning.status": { _ in ["context-learning-status"] },
        "learning.decide": { a in ["context-learning-decide", "--id", MemoriesWebView.text(a["id"], 64), "--decision", MemoriesWebView.text(a["decision"], 16)] },
        "memories.list": { a in ["context-memories", "--limit", MemoriesWebView.bounded(a["limit"], 50, 1, 50)] },
        "memories.search": { a in ["context-memories-search", "--query", MemoriesWebView.text(a["q"], 160), "--limit", MemoriesWebView.bounded(a["limit"], 20, 1, 50)] },
        "memory.detail": { a in ["context-memories", "--id", MemoriesWebView.text(a["id"], 200)] },
        "graph.status": { _ in ["context-graph-status"] },
        "profile.owner": { _ in ["context-profile-owner"] },
        "profile.owner.set": { a in ["context-profile-owner", "--name", MemoriesWebView.text(a["name"], 120), "--expected", MemoriesWebView.text(a["expected"], 120)] },
        "graph.search": { a in ["context-graph-search", "--query", MemoriesWebView.text(a["q"], 160), "--limit", MemoriesWebView.bounded(a["limit"], 30, 1, 30)] },
        "graph.entity": { a in ["context-graph-entity", "--id", MemoriesWebView.text(a["id"], 200), "--limit", MemoriesWebView.bounded(a["limit"], 30, 1, 30), "--offset", MemoriesWebView.bounded(a["offset"], 0, 0, 100000)] },
        "graph.passages": { a in
            var command = ["context-graph-passages", "--limit", MemoriesWebView.bounded(a["limit"], 5, 1, 5)]
            if let source = a["source"] as? String, let target = a["target"] as? String {
                command += ["--relation-a", MemoriesWebView.text(source, 200), "--relation-b", MemoriesWebView.text(target, 200)]
            } else { command += ["--entity", MemoriesWebView.text(a["entity"], 200)] }
            return command
        },
        "graph.build": { _ in ["context-graph-index-build"] },
        "graph.ingest": { a in ["context-graph-ingest", "--limit", MemoriesWebView.bounded(a["limit"], 10, 1, 50)] },
        // Knowledge setup (0.5.194): six more ops, each bounded like the server.
        "graph.setup": { _ in ["context-graph-setup"] },
        "graph.setup.sources": { a in ["context-graph-setup-sources", "--action", MemoriesWebView.text(a["action"], 8), "--path", MemoriesWebView.text(a["path"], 1000)] },
        "graph.setup.owner": { _ in ["context-graph-setup-owner"] },
        "graph.sample": { a in ["context-graph-ingest-sample", "--limit", MemoriesWebView.bounded(a["limit"], 3, 1, 3)] },
        "graph.ask": { a in ["context-graph-ask", "--q", MemoriesWebView.text(a["q"], 400)] },
        "graph.progress": { _ in ["context-graph-ingest-progress"] },
        "graph.setup.embedding": { a in
            // 0.5.200: `provider` is optional when `local_only` (the down-select's one
            // question) rides alone; the helper refuses a call with neither.
            var cmd = ["context-graph-setup-embedding"]
            if let provider = a["provider"] as? String, !provider.isEmpty { cmd += ["--provider", MemoriesWebView.text(provider, 24)] }
            if let localOnly = a["local_only"] as? Bool { cmd += ["--local-only", localOnly ? "true" : "false"] }
            if let model = a["model"] as? String, !model.isEmpty { cmd += ["--model", MemoriesWebView.text(model, 120)] }
            if (a["fetch"] as? Bool) == true { cmd.append("--fetch") }
            return cmd
        },
        "graph.setup.extraction": { a in ["context-graph-setup-extraction", "--tier", MemoriesWebView.text(a["tier"], 8)] },
        // Memory review and guardrails (0.5.201): accept or prune one memory; read, set, run the rules.
        "memory.review": { a in
            var cmd = ["context-memory-review", "--id", MemoriesWebView.text(a["id"], 200), "--decision", MemoriesWebView.text(a["decision"], 8)]
            if let note = a["note"] as? String, !note.isEmpty { cmd += ["--note", MemoriesWebView.text(note, 400)] }
            return cmd
        },
        "memory.guardrails": { _ in ["context-memory-guardrails"] },
        "memory.guardrails.set": { a in ["context-memory-guardrails", "--json", MemoriesWebView.text(a["patch"], 16_000)] },
        // Curation (0.5.205, server 6.44.14): the Manage sheet's merge with a preview, its receipt, and the duplicates scan.
        "graph.merge.preview": { a in ["context-graph-merge-preview", "--source", MemoriesWebView.text(a["source"], 200), "--target", MemoriesWebView.text(a["target"], 200)] },
        "graph.merge": { a in
            var cmd = ["context-graph-merge", "--source", MemoriesWebView.text(a["source"], 200), "--target", MemoriesWebView.text(a["target"], 200)]
            if (a["confirm"] as? Bool) == true { cmd.append("--confirm") }
            if let rule = a["rule"] as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: rule), let json = String(data: data, encoding: .utf8) { cmd += ["--rule", MemoriesWebView.text(json, 1000)] }
            return cmd
        },
        "graph.merge.status": { _ in ["context-graph-merge-status"] },
        "graph.duplicates": { a in ["context-graph-duplicates", "--limit", MemoriesWebView.bounded(a["limit"], 25, 1, 100)] },
        "memory.guardrails.run": { a in
            var cmd = ["context-memory-guardrails-run", "--days", MemoriesWebView.bounded(a["days"], 30, 1, 3650)]
            if (a["apply"] as? Bool) == true { cmd.append("--apply") }
            if let llm = a["llm"] as? Bool { cmd += ["--llm", llm ? "true" : "false"] }
            return cmd
        },
        "graph.schedule": { a in ["context-graph-schedule", "--enabled", (a["enabled"] as? Bool) == true ? "true" : "false", "--interval-s", MemoriesWebView.bounded(a["intervalS"], 3600, 900, 86_400)] },
    ]

    /// How long the page may wait on each op: the graph question runs two
    /// model calls (the server bounds it at 150 s), the sample ingest runs the
    /// indexer's dedup as a child per document, a build is a few seconds.
    static func timeout(for op: String) -> TimeInterval {
        switch op {
        case "graph.ask": 170
        case "graph.merge.preview": 30
        case "graph.merge": 30
        case "graph.duplicates": 50
        case "graph.setup.embedding": 110
        case "memory.guardrails.run": 430
        case "graph.sample": 110
        case "graph.build": 45
        case "graph.setup": 35
        default: 30
        }
    }

    static func bounded(_ value: Any?, _ fallback: Int, _ low: Int, _ high: Int) -> String {
        let n = (value as? Int) ?? (value as? Double).map { Int($0) } ?? fallback
        return String(min(max(n, low), high))
    }

    static func text(_ value: Any?, _ limit: Int) -> String {
        String((value as? String ?? "").prefix(limit)).replacingOccurrences(of: "\n", with: " ")
    }

    /// The projector's event vocabulary (learning_events.EVENT_TYPES). A page
    /// may ask for a comma-joined subset; any other token drops the whole
    /// filter so the helper lists the full window instead of erroring.
    static let learningKinds: Set<String> = [
        "captured", "proposed", "promotable", "saved", "retrieved", "used", "checked",
        "dismissed", "reverted", "consolidated", "previewed", "accepted", "pruned",
    ]

    static func learningKind(_ value: Any?) -> String? {
        guard let raw = value as? String, !raw.isEmpty, raw.count <= 160 else { return nil }
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty, parts.allSatisfy({ learningKinds.contains($0) }) else { return nil }
        return parts.joined(separator: ",")
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model, openSection: openSection) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "cos")
        if let script = Self.openScript(initialView) {
            configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        view.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = view
        if let url = Self.bundleURL {
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        context.coordinator.model = model
        context.coordinator.openSection = openSection
        if request != context.coordinator.request, let script = Self.openScript(initialView) { view.evaluateJavaScript(script) }
        context.coordinator.request = request
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "cos")
        coordinator.webView = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        var model: ControllerModel
        var openSection: (ActivitySection) -> Void
        weak var webView: WKWebView?
        var request = 0

        init(model: ControllerModel, openSection: @escaping (ActivitySection) -> Void) {
            self.model = model
            self.openSection = openSection
        }

        nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // WebKit delivers script messages on the main thread; the protocol
            // requirement is nonisolated, so state that fact and hop explicitly.
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any], let id = body["id"] as? Int, let op = body["op"] as? String else { return }
                let args = body["args"] as? [String: Any] ?? [:]
                Task { @MainActor [weak self] in await self?.handle(id: id, op: op, args: args) }
            }
        }

        private func handle(id: Int, op: String, args: [String: Any]) async {
            switch op {
            case "copy":
                let text = MemoriesWebView.text(args["text"], 200_000)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                model.copyNote = "Copied as grounded context"
                reply(id, ok: true, message: "Copied", details: [:])
            case "workspace.request":
                do {
                    let data = try JSONSerialization.data(withJSONObject: args)
                    guard data.count <= 512 * 1024 else { throw HelperClientError.outputLimitExceeded }
                    let response = try await model.runHelper(["context-memory-workspace"], timeout: 30, stdinData: data)
                    reply(id, ok: response.ok, message: response.message, details: response.details)
                } catch {
                    reply(id, ok: false, message: error.localizedDescription, details: [:])
                }
            case "memory.reveal":
                let recordID = MemoriesWebView.text(args["id"], 200)
                do {
                    let response = try await model.runHelper(["context-memories", "--id", recordID], timeout: 30)
                    if let path = response.details["filePath"]?.string, !path.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        reply(id, ok: true, message: "Revealed", details: [:])
                    } else {
                        reply(id, ok: false, message: "This memory lives in the vector store; there is no file to reveal.", details: [:])
                    }
                } catch {
                    reply(id, ok: false, message: error.localizedDescription, details: [:])
                }
            case "open.section":
                if let name = args["section"] as? String, let section = ActivitySection(rawValue: name) {
                    openSection(section)
                    reply(id, ok: true, message: "Opened", details: [:])
                } else {
                    reply(id, ok: false, message: "Unknown section.", details: [:])
                }
            // 0.5.327: the page's Cues to rate and Rated cues entries. The summary is the native store's own week read, so the
            // page and the pane never count differently; the page shows the entries only when `available` is true (a server
            // with the cue history). Opening one is the native route, never a page view.
            case "cues.summary":
                let store = model.meetingAsk.cueVerdicts
                await store.loadWeek(CueReviewPane.run(model))
                reply(id, ok: true, message: "Cues", details: CueVerdicts.summary(available: store.available, counts: store.counts))
            case "cues.open":
                if let view = (args["view"] as? String).flatMap(CueVerdicts.Review.init(rawValue:)) {
                    model.openCueReview(view)
                    reply(id, ok: true, message: "Opened", details: [:])
                } else {
                    reply(id, ok: false, message: "Unknown cue view.", details: [:])
                }
            case "pick.folder":
                // The one native affordance the setup path needs: a real folder
                // picker, so nobody types a path. Folders only, one at a time.
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = false
                panel.message = "Choose a folder of notes or documents for Knowledge to index"
                panel.prompt = "Use this folder"
                let outcome = await panel.begin()
                if outcome == .OK, let url = panel.url {
                    reply(id, ok: true, message: "Chosen", details: ["path": .string(url.path)])
                } else {
                    reply(id, ok: false, message: "No folder chosen.", details: [:])
                }
            default:
                guard let build = MemoriesWebView.helperOps[op] else {
                    reply(id, ok: false, message: "This page cannot ask for \(op).", details: [:])
                    return
                }
                do {
                    let response = try await model.runHelper(build(args), timeout: MemoriesWebView.timeout(for: op))
                    reply(id, ok: response.ok, message: response.message, details: response.details)
                } catch {
                    reply(id, ok: false, message: error.localizedDescription, details: [:])
                }
            }
        }

        private func reply(_ id: Int, ok: Bool, message: String, details: [String: JSONValue]) {
            let payload = HelperResponse(ok: ok, message: message, details: details)
            guard let data = try? JSONEncoder().encode(payload), let json = String(data: data, encoding: .utf8) else { return }
            webView?.evaluateJavaScript("window.cosBridge && window.cosBridge.resolve(\(id), \(json))") { _, _ in }
        }
    }
}

// MARK: - Held naming review (0.5.223)

struct HeldNamingReviewSheet: View {
    @ObservedObject var model: ControllerModel
    @State private var revisedName = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("PREVIEW · NO CHANGES YET").font(COSType.mono(10)).foregroundStyle(COSPalette.muted)
            if let preview = model.heldNamingPreview {
                Text("Name this voice \(preview.speaker)?").font(COSType.display(24))
                HStack(spacing: 10) {
                    TextField("Who is this?", text: $revisedName).textFieldStyle(.plain).cosField()
                        .accessibilityIdentifier("held-preview-name")
                    Button("Preview name") { Task { await model.nameHeld(preview.members, as: revisedName) } }
                        .buttonStyle(COSQuietButtonStyle())
                        .disabled(model.addVoiceBusy || revisedName.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                }
                Text("\(preview.eligibleSamples) held sample\(preview.eligibleSamples == 1 ? "" : "s") eligible · \(preview.labelled) transcript segment\(preview.labelled == 1 ? "" : "s") in \(preview.meetings.count) meeting\(preview.meetings.count == 1 ? "" : "s")")
                    .font(COSType.body(12, weight: .medium))
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("The server selects distinct voiceprints to keep. Apply reports how many were enrolled; naming several samples does not always add that many voiceprints.")
                            .font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                        if preview.noTranscriptCount > 0 {
                            Text("\(preview.noTranscriptCount) samples have no transcript position. They can help the voice profile without adding transcript labels.")
                                .font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                        }
                        ForEach(preview.meetings) { meeting in
                            HeldNamingMeetingDetail(model: model, meeting: meeting, showPlayback: true)
                        }
                        if let note = model.playbackNote, note.voice == "held-naming-preview" {
                            Text(note.text).font(COSType.body(11)).foregroundStyle(COSPalette.accent)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: .infinity)
                if preview.owner {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(preview.ownerWarning ?? "This is your owner voice. Confirm these samples are your own voice.")
                            .font(COSType.body(11, weight: .medium)).foregroundStyle(COSPalette.accent)
                        Toggle("I confirm these samples are my own voice.", isOn: $model.heldNamingOwnerAck)
                            .toggleStyle(COSCheckStyle()).font(COSType.body(12))
                            .accessibilityIdentifier("held-owner-ack")
                    }
                }
                if preview.requiresListening {
                    Toggle("I listened and these segments sound like the same person.", isOn: $model.heldNamingListened)
                        .toggleStyle(COSCheckStyle()).font(COSType.body(12))
                        .accessibilityIdentifier("held-listening-ack")
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(preview.expiresAt.map { $0 > Date() ? "Preview expires at \($0.formatted(date: .omitted, time: .shortened)). If a meeting changes, preview again." : "This preview expired. Choose Preview name to refresh it." } ?? "Preview expiration unavailable. Preview again.")
                        .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                    HStack {
                        Button("Cancel") { model.cancelHeldNamingPreview() }.buttonStyle(COSTextButtonStyle())
                        Spacer()
                        if model.addVoiceBusy { ProgressView().controlSize(.small) }
                        Button("Apply") { Task { await model.applyHeldNaming() } }
                            .buttonStyle(COSPrimaryButtonStyle())
                            .disabled(!model.heldNamingCanApply)
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("held-preview-apply")
                    }
                }
            } else {
                Text(model.addVoiceBusy ? "Preparing a fresh preview…" : (model.addVoiceResult ?? "Preview unavailable. Close and try again."))
                    .font(COSType.body(12))
                Button("Close") { model.cancelHeldNamingPreview() }.buttonStyle(COSTextButtonStyle())
            }
        }
        .padding(24)
        .frame(minWidth: 600, idealWidth: 700, maxWidth: 780, minHeight: 430, idealHeight: 590, maxHeight: 700)
        .background(COSPalette.panel)
        .onAppear { revisedName = model.heldNamingPreview?.speaker ?? "" }
        .onChange(of: model.heldNamingPreview?.previewHash) { _, _ in revisedName = model.heldNamingPreview?.speaker ?? revisedName }
        .onDisappear { model.stopPlayback() }
    }
}

struct HeldNamingMeetingDetail: View {
    @ObservedObject var model: ControllerModel
    let meeting: HeldNamingMeeting
    var showPlayback = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(ActivityWindow.heldSampleLabel(HeldSampleRef(sessionId: meeting.sessionId, chunkIndex: 0)).replacingOccurrences(of: " · chunk 0", with: ""))
                    .font(COSType.body(12, weight: .semibold))
                Spacer()
                Text(meeting.status.uppercased()).font(COSType.mono(9.5)).foregroundStyle(COSPalette.muted)
            }
            Text("\(meeting.named.count) named · \(meeting.wider.count) wider matches · \(meeting.labelled) transcript positions")
                .font(COSType.body(11)).foregroundStyle(COSPalette.muted)
            if meeting.wider.isEmpty && showPlayback && meeting.status == "ready" {
                Text("No wider match. The named segments still get a label.").font(COSType.body(11)).foregroundStyle(COSPalette.muted)
            }
            if let error = meeting.error {
                Text(error).font(COSType.body(11, weight: .medium)).foregroundStyle(COSPalette.accent)
            }
            if meeting.roomRisk {
                Text("Room caution: all agreeing samples for a wider match came from this meeting. Listen carefully.")
                    .font(COSType.body(11)).foregroundStyle(COSPalette.accent)
            }
            if meeting.labelsNewerThanGraph {
                Text("LABELS NEWER THAN GRAPH").font(COSType.mono(9)).foregroundStyle(COSPalette.accent)
            }
            ForEach(Array(meeting.copySummaries.enumerated()), id: \.offset) { _, copy in
                Text(copy).font(COSType.mono(9.5)).foregroundStyle(COSPalette.muted)
            }
            if showPlayback {
                if meeting.playback.isEmpty {
                    Text("No mapped audio to play. Audio expired, vectors only, or no transcript position.")
                        .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                } else {
                    ForEach(Array(meeting.playback.prefix(5))) { triple in playbackRow(triple) }
                    if meeting.playback.count > 5 {
                        DisclosureGroup("Listen to all \(meeting.playback.count) segments") {
                            LazyVStack(alignment: .leading, spacing: 7) {
                                ForEach(Array(meeting.playback.dropFirst(5))) { triple in playbackRow(triple) }
                            }
                        }
                        .font(COSType.body(11))
                    }
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(COSPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(COSPalette.line, lineWidth: 1))
    }
    private func playbackRow(_ triple: HeldNamingPlayback) -> some View {
        HStack(spacing: 10) {
            Button(model.playingVoice == "naming:\(triple.id)" ? "Stop" : "Listen · chunk \(triple.chunkIndex)") {
                model.playHeldNamingMatch(triple)
            }
            .buttonStyle(COSQuietButtonStyle())
            .accessibilityIdentifier("held-preview-play-\(triple.id)")
            if let score = (meeting.raw["widerScores"]?.array ?? []).first(where: { $0.object?["chunkIndex"]?.int == triple.chunkIndex })?.object?["similarity"]?.double {
                Text("Sounds like · \(Int((score * 100).rounded()))%")
                    .font(COSType.mono(10)).foregroundStyle(COSPalette.muted)
            } else {
                Text("Named sample").font(COSType.mono(10)).foregroundStyle(COSPalette.muted)
            }
        }
    }
}

struct HeldNamingResultContent: View {
    @ObservedObject var model: ControllerModel
    let receipt: HeldNamingReceipt
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(receipt.kind == "undone" ? (receipt.partial ? "Some labels still need review" : "Labels restored") : "Naming \(receipt.speaker)")
                .font(COSType.display(23))
            if let error = receipt.raw["error"]?.string {
                Text(error).font(COSType.body(12, weight: .medium)).foregroundStyle(COSPalette.accent)
            }
            if receipt.kind == "undone" {
                Text("\(receipt.restoredSegments) segment\(receipt.restoredSegments == 1 ? "" : "s") restored · \(receipt.labelled) remain\(receipt.labelled == 1 ? "s" : "") labelled by this naming")
                    .font(COSType.body(12, weight: .medium))
            } else if receipt.kind == "applied" {
                Text("\(receipt.enrolled) sample\(receipt.enrolled == 1 ? "" : "s") enrolled · \(receipt.labelled) segment\(receipt.labelled == 1 ? "" : "s") labelled · \(receipt.deleted) audio sample\(receipt.deleted == 1 ? "" : "s") deleted")
                    .font(COSType.body(12, weight: .medium))
            }
            if let total = receipt.profileEmbeddings {
                Text("\(total) voice samples retained in the profile").font(COSType.body(11)).foregroundStyle(COSPalette.muted)
            }
            if receipt.partial { Text("Some meetings or copies could not be completed. Review each outcome below.").font(COSType.body(11)).foregroundStyle(COSPalette.accent) }
            Text("Undo restores labels. Voice samples stay enrolled; deleted audio stays deleted. Search catches up at up to 10 meetings per sync; graph labels may lag.")
                .font(COSType.body(11)).foregroundStyle(COSPalette.muted)
            if receipt.raw["lockMode"]?.string == "standalone" {
                Text("Standalone meeting library: no COS sync lock was needed.").font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
            }
            ForEach(receipt.meetings) { meeting in HeldNamingMeetingDetail(model: model, meeting: meeting) }
            if !receipt.memberOutcomes.isEmpty {
                DisclosureGroup("Sample outcomes (\(receipt.memberOutcomes.count))") {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(receipt.memberOutcomes) { member in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(ActivityWindow.heldSampleLabel(member.sample)).font(COSType.mono(10))
                                Text(member.hasNoTranscriptPosition ? "\(member.enrollmentStatus) · no transcript position · audio \(member.audioStatus)" : "Voice \(member.enrollmentStatus) · labels \(member.labelStatus) · audio \(member.audioStatus)")
                                    .font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                                if let reason = member.reason { Text(reason).font(COSType.body(10.5)).foregroundStyle(COSPalette.accent) }
                            }
                        }
                    }
                }.font(COSType.body(12))
            }
        }
    }
}

struct HeldNamingResultSheet: View {
    @ObservedObject var model: ControllerModel
    var onClose: () -> Void = {}
    @State private var pendingUndo: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if let receipt = model.heldNamingResult {
                ScrollView { HeldNamingResultContent(model: model, receipt: receipt).frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    Button("Close") { onClose() }.buttonStyle(COSTextButtonStyle())
                    Spacer()
                    if let handle = receipt.undoHandle, receipt.kind != "undone" || receipt.partial {
                        Button("Undo labels") { pendingUndo = handle }
                            .buttonStyle(COSQuietButtonStyle())
                            .disabled(model.addVoiceBusy || !model.heldNamingAvailable)
                    }
                    if model.addVoiceBusy { ProgressView().controlSize(.small) }
                }
            } else { Text("No naming receipt is selected."); Button("Close") { onClose() } }
        }
        .padding(24).frame(minWidth: 600, idealWidth: 700, minHeight: 400, idealHeight: 560, maxHeight: 680)
        .background(COSPalette.panel)
        .cosConfirm(
            "Restore this naming’s previous labels?",
            isPresented: Binding(get: { pendingUndo != nil }, set: { if !$0 { pendingUndo = nil } }),
            message: "Later naming is protected. Voice samples stay enrolled; deleted audio stays deleted.",
            actions: [
                .destructive("Undo labels") { [handle = pendingUndo] in
                    if let handle { Task { await model.undoHeldNaming(handle) } }
                },
                .cancel("Keep labels"),
            ]
        )
    }
}

struct HeldNamingHistorySheet: View {
    @ObservedObject var model: ControllerModel
    var onClose: () -> Void = {}
    @State private var undoHandle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Recent naming").font(COSType.display(25))
            Text("Interrupted naming never resumes automatically. Resume opens a fresh preview; Revert restores this naming’s labels where later changes allow it.")
                .font(COSType.body(11.5)).foregroundStyle(COSPalette.muted)
            if !model.heldNamingAvailable {
                Text("Update the COS server to 6.46.0 or newer to review and undo naming.").font(COSType.body(12))
            }
            if let result = model.addVoiceResult { Text(result).font(COSType.body(11.5)).foregroundStyle(COSPalette.accent) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.heldNamingBatches) { batch in
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Text(batch.speaker).font(COSType.body(13, weight: .semibold))
                                Spacer()
                                Text(batch.needsReview ? "INTERRUPTED NAMING" : batch.status.uppercased())
                                    .font(COSType.mono(9)).foregroundStyle(COSPalette.accent)
                            }
                            ForEach(batch.meetings) { meeting in HeldNamingMeetingDetail(model: model, meeting: meeting) }
                            HStack(spacing: 10) {
                                if batch.needsReview {
                                    Button("Resume") {
                                        onClose()
                                        Task { await model.resumeHeldNaming(batch) }
                                    }
                                    .buttonStyle(COSPrimaryButtonStyle())
                                    .disabled(model.addVoiceBusy || !model.heldNamingAvailable)
                                }
                                if let handle = batch.undoHandle, batch.status != "reverted" {
                                    Button(batch.needsReview ? "Revert labels" : "Undo labels") { undoHandle = handle }
                                        .buttonStyle(COSQuietButtonStyle())
                                        .disabled(model.addVoiceBusy || !model.heldNamingAvailable)
                                }
                            }
                        }
                        .padding(13).background(COSPalette.card).clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Voice samples stay enrolled. Audio is never restored. Per-copy results show any labels that could not be reverted.")
                .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
            HStack { Button("Close") { onClose() }.buttonStyle(COSTextButtonStyle()); Spacer(); if model.addVoiceBusy { ProgressView().controlSize(.small) } }
        }
        .padding(24).frame(minWidth: 600, idealWidth: 700, minHeight: 400, idealHeight: 580, maxHeight: 680)
        .background(COSPalette.panel)
        .cosConfirm(
            "Restore this naming’s previous labels?",
            isPresented: Binding(get: { undoHandle != nil }, set: { if !$0 { undoHandle = nil } }),
            message: "Later naming is protected. Voice samples stay enrolled; deleted audio stays deleted.",
            actions: [
                .destructive("Undo labels") { [handle = undoHandle] in
                    if let handle { Task { await model.undoHeldNaming(handle) } }
                },
                .cancel("Keep labels"),
            ]
        )
    }
}


/// One local monitor for Activity-owned overlays and linked navigation. SwiftUI's
/// onExitCommand alone depends on the current responder accepting cancelOperation.
private struct ActivityEscapeHandler: NSViewRepresentable {
    var onEscape: () -> Bool
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.action = onEscape
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak coordinator = context.coordinator] event in
            guard event.keyCode == 53, !event.isARepeat,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let coordinator, let window = coordinator.view?.window,
                  window.isKeyWindow, window.attachedSheet == nil,
                  (event.window ?? NSApplication.shared.keyWindow) === window else { return event }
            return coordinator.action?() == true ? nil : event
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.action = onEscape }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
    }
    final class Coordinator {
        weak var view: NSView?
        var monitor: Any?
        var action: (() -> Bool)?
    }
}

// MARK: - Activity Today home (plan v2, 2026-10-21)

/// The Today home's own tokens (the Main and Dark artboards, contrast per plan section 7). Light and dark by appearance.
enum TodayInk {
    private static func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: alpha)
    }
    private static func pair(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color { pair(hex(light), hex(dark)) }
    /// 0.5.402: a colour by look (COSLook, Views.swift) and appearance. Amber's values are Control Web's amber.css (server
    /// 7.0.53) where a token exists; the rest are role mappings marked "role:". Espresso is exactly the pre-0.5.402 pair.
    private static func look(amber: (NSColor, NSColor), espresso: (NSColor, NSColor)) -> Color {
        Color(nsColor: COSLook.color(amber: (amber.0, amber.1), espresso: (espresso.0, espresso.1)))
    }
    static let page = look(amber: (hex(0xf5f0e6), hex(0x1a0f09)), espresso: (hex(0xf5f0e6), hex(0x17120e)))  // --page
    static let rail = look(amber: (hex(0xefe8db), hex(0x150b06)), espresso: (hex(0xefe8db), hex(0x1c1611)))  // --rail
    static let railBorder = look(amber: (hex(0xe0d5c0), hex(0x2a1a10)), espresso: (hex(0xe0d5c0), hex(0x2e251d)))  // --rail-border
    static let railHover = look(amber: (hex(0xe8e0d1), hex(0x1f110b)), espresso: (hex(0xe8e0d1), hex(0x261e17)))  // role: between rail and qopen; light kept
    static let railActive = look(amber: (hex(0xffffff), hex(0xf29a45, 0.14)), espresso: (hex(0xffffff), hex(0x2a2119)))  // --rail-active
    static let ink = look(amber: (hex(0x1f1712), hex(0xf6e7d6)), espresso: (hex(0x1f1712), hex(0xefe7dc)))  // --ink
    static let sub = look(amber: (hex(0x66635e), hex(0xc0a189)), espresso: (hex(0x66635e), hex(0xb3a796)))  // --sub
    static let grey = look(amber: (hex(0x5c5a55), hex(0xf6e7d6, 0.62)), espresso: (hex(0x5c5a55), hex(0xa39887)))  // --grey
    static let hot = look(amber: (hex(0x8a3a10), hex(0xf6b46e)), espresso: (hex(0x8a4b1c), hex(0xe8a46c)))  // --hot
    static let panel = look(amber: (hex(0xffffff), hex(0x22140c)), espresso: (hex(0xffffff), hex(0x221b15)))  // --panel
    static let panelBorder = look(amber: (hex(0xe3d9c6), hex(0x3a2416)), espresso: (hex(0xe3d9c6), hex(0x3a2f25)))  // --panel-border
    static let rowBorder = look(amber: (hex(0xefe7d8), hex(0x2c1a0f)), espresso: (hex(0xefe7d8), hex(0x2e251d)))  // --row-border
    static let qopen = look(amber: (hex(0xfbf7ef), hex(0x28170d)), espresso: (hex(0xfbf7ef), hex(0x2a2119)))  // --qopen
    static let accent = look(amber: (hex(0xa8481a), hex(0xf29a45)), espresso: (hex(0x89662d), hex(0xd9b06a)))  // --accent
    static let onAccent = look(amber: (hex(0xffffff), hex(0x2a1206)), espresso: (hex(0xffffff), hex(0x17120e)))  // --on-accent
    static let btnBorder = look(amber: (hex(0xa87c62), hex(0x8a6244)), espresso: (hex(0xa08a66), hex(0x7a6650)))  // --btn-border
    static let btnBg = look(amber: (hex(0xffffff), hex(0x22140c)), espresso: (hex(0xffffff), hex(0x221b15)))  // --btn-bg
    static let runBg = look(amber: (hex(0x22140c), hex(0x22140c)), espresso: (hex(0x2b211a), hex(0x2f241b)))  // --run-bg
    static let runBorder = look(amber: (hex(0x22140c), hex(0x5a3620)), espresso: (hex(0x2b211a), hex(0x7a6650)))  // --run-border
    static let runTitle = look(amber: (hex(0xf6e7d6), hex(0xf6e7d6)), espresso: (hex(0xf2ebe0), hex(0xf2ebe0)))  // --run-title
    static let runSub = look(amber: (hex(0xc0a189), hex(0xc0a189)), espresso: (hex(0xbbae9a), hex(0xc4b6a1)))  // --run-sub
    static let runOpen = look(amber: (hex(0xf6b46e), hex(0xf6b46e)), espresso: (hex(0xe2c58f), hex(0xe6c78f)))  // --run-open
    static let runCount = look(amber: (hex(0xf29a45), hex(0xf29a45)), espresso: (hex(0xc9a86e), hex(0xe6c78f)))  // --run-count
    static let runLine = look(amber: (hex(0xffbe8c, 0.13), hex(0xffbe8c, 0.1)), espresso: (hex(0xc9a86e, 0.20), hex(0xe6c78f, 0.18)))  // --run-line
    static let ok = look(amber: (hex(0x1f6b3d), hex(0x6ccf8f)), espresso: (hex(0x1f6b3d), hex(0x6ccf8f)))  // --ok, unchanged
    static let suggBg = look(amber: (hex(0xfbf7ef), hex(0x28170d)), espresso: (hex(0xfbf7ef), hex(0x1f1813)))  // role: --qopen
    static let suggBorder = look(amber: (hex(0xa87c62), hex(0x8a6244)), espresso: (hex(0x9c8460), hex(0x7a6650)))  // role: --btn-border
    static let suggSrc = look(amber: (hex(0x4e4a44), hex(0xc0a189)), espresso: (hex(0x4e4a44), hex(0xc4b6a1)))  // role: light kept, dark --sub
    static let suggLine = look(amber: (hex(0xefe7d8), hex(0x2c1a0f)), espresso: (hex(0xe6dccb), hex(0x3a2f25)))  // role: --row-border
    static let cardBg = look(amber: (hex(0xfffdf9), hex(0x22140c)), espresso: (hex(0xfffdf9), hex(0x1f1813)))  // role: light kept, dark --panel
    static let cardFade = look(amber: (hex(0xffffff), hex(0x22140c)), espresso: (hex(0xffffff), hex(0x221b15)))  // role: --panel
    static let cardFadeA = look(amber: (hex(0xffffff, 0.55), hex(0x22140c, 0.6)), espresso: (hex(0xffffff, 0.55), hex(0x221b15, 0.6)))  // role: --panel, same alphas
    static let cardFadeB = look(amber: (hex(0xffffff, 0), hex(0x22140c, 0)), espresso: (hex(0xffffff, 0), hex(0x221b15, 0)))  // role: --panel, clear
    static let dot = look(amber: (hex(0xa8481a, 0.26), hex(0xf29a45, 0.2)), espresso: (hex(0x89662d, 0.26), hex(0xd9b06a, 0.20)))  // role: --accent, same alphas
    static let cardFoot = look(amber: (hex(0x57534d), hex(0xc0a189)), espresso: (hex(0x57534d), hex(0xb3a796)))  // role: light kept, dark --sub
    static let hotBorder = look(amber: (hex(0xe7c9a5), hex(0x5a3620)), espresso: (hex(0xe7c9a5), hex(0x6b4a2e)))  // role: light kept, dark --run-border
    /// 0.5.402: the rail's COS mark. Amber: F1's final mark colours (COORD 2026-11-16 23:05: #c06230 light, #d3773d dark);
    /// Espresso: ink, as before.
    static let mark = look(amber: (hex(0xc06230), hex(0xd3773d)), espresso: (hex(0x1f1712), hex(0xefe7dc)))  // mark files
    static let kbdBorder = look(amber: (hex(0xd8ccb6), hex(0x4a2e1c)), espresso: (hex(0xd8ccb6), hex(0x4a3d30)))  // --kbd-border
    /// Settings hub: the Advanced disclosure and its rows (design/settings-hub, `.adv`).
    static let hubAdvancedBg = look(amber: (hex(0xfbf7ef), hex(0x28170d)), espresso: (hex(0xfbf7ef), hex(0x1c1611)))  // role: --qopen
    static let pulse = Color(nsColor: hex(0x7fd19b))

    /// Badge fill and words by platform (spelled words, never monograms).
    static func badge(_ platform: TodayHome.Platform) -> (Color, Color) {
        switch platform {
        case .claudeCode, .claude: (Color(nsColor: hex(0xf3dcc4)), Color(nsColor: hex(0x4a2a12)))
        case .codex, .codexCLI: (Color(nsColor: hex(0xd3e8da)), Color(nsColor: hex(0x163a24)))
        case .cursor: (Color(nsColor: hex(0xd9def0)), Color(nsColor: hex(0x1d2a52)))
        case .glasses, .question: (Color(nsColor: hex(0xf2d2cc)), Color(nsColor: hex(0x4a1a14)))
        case .work, .routine: (Color(nsColor: hex(0xe8dfcf)), Color(nsColor: hex(0x3d3428)))
        }
    }
}

/// The dotted paper of the story cards and the suggestions panel: 1 pt dots every 9 pt.
struct TodayDots: View {
    var body: some View {
        Canvas { context, size in
            var y: CGFloat = 4.5
            while y < size.height {
                var x: CGFloat = 4.5
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(TodayInk.dot))
                    x += 9
                }
                y += 9
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TodayButtonStyle: ButtonStyle {
    var primary = false
    var small = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(COSType.body(small ? 12.5 : 13.5, weight: .medium))
            .foregroundStyle(primary ? TodayInk.onAccent : TodayInk.ink)
            .padding(.horizontal, small ? 11 : 14)
            .frame(minHeight: small ? 32 : 36)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(primary ? TodayInk.accent : TodayInk.btnBg))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(primary ? TodayInk.accent : TodayInk.btnBorder, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}

struct TodayLinkStyle: ButtonStyle {
    var color: Color = TodayInk.accent
    var size: CGFloat = 13.5
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(COSType.body(size)).foregroundStyle(color).opacity(configuration.isPressed ? 0.7 : 1).contentShape(Rectangle())
    }
}

/// 0.5.337 (performance audit B2): the Today frame's 30 s clock, which stops while the window is off screen (one entry,
/// then none). Coming back on screen makes a new schedule, which starts from now.
struct TodayFrameSchedule: TimelineSchedule {
    let paused: Bool
    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        TodayHome.frameEntries(from: startDate, paused: paused)
    }
}

/// The working dot. Under Reduce Motion it stays solid and still, and it follows the setting while shown.
struct TodayPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false
    var body: some View {
        Circle().fill(TodayInk.pulse).frame(width: 7, height: 7)
            .overlay(Circle().stroke(TodayInk.pulse.opacity(on ? 0.05 : 0.30), lineWidth: 3).scaleEffect(on ? 1.6 : 1.1))
            .onAppear { animate(!reduceMotion) }
            .onChange(of: reduceMotion) { _, still in animate(!still) }
            .accessibilityHidden(true)
    }
    private func animate(_ moving: Bool) {
        if moving { withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { on = true } }
        else { var quiet = Transaction(); quiet.disablesAnimations = true; withTransaction(quiet) { on = false } }
    }
}

/// Whether the Activity window is really on screen: visible, not minimized, not covered, and not closed. The Today home
/// owns this (the live-transcript flag is that feature's own), so its tick stops when the window closes or hides.
struct TodayWindowWatcher: NSViewRepresentable {
    let onChange: (Bool) -> Void
    func makeNSView(context: Context) -> WatcherView { WatcherView(onChange: onChange) }
    func updateNSView(_ nsView: WatcherView, context: Context) { nsView.onChange = onChange }

    final class WatcherView: NSView {
        var onChange: (Bool) -> Void
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { onChange(false); return }
            let names: [NSNotification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                                 NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange(false) }
            })
            report()
        }
        private func report() {
            guard let window else { onChange(false); return }
            onChange(window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
        }
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// Today's own log (no titles, questions or names): each tick's reads, how long, what came back; each guard decision and
/// breaker change; each Create task outcome; each Open that fell back.
let todayLog = Logger(subsystem: "com.gotcos.control", category: "activity-today")

/// What the Today home reads beyond the model: the in-flight query jobs (only on a server that advertises them), routine
/// runs, the one next event, which app hosts each live Claude session, and the state of its one-at-a-time actions. Each tick
/// is one `activity-today` helper run (its reads serial), plus a host lookup and, every 5 minutes, Work's Intake; only while
/// the window is on screen (TodayTickLoop). 0.5.388: the question list is read by the model (loadSessionQuestionsIfWaiting),
/// only while a Claude session waits, and never as an answering client.
@MainActor final class TodayHomeStore: ObservableObject {
    enum VoiceState: Equatable { case working, listen, named(String, String?), failed(String) }

    @Published var nextEvent: TodayHome.NextEvent?
    /// 0.5.384: GET /api/calendar/today, connected; nil keeps Next up on `nextEvent` alone (TodayHome.nextUp).
    @Published var calendarToday: TodayHome.CalendarToday?
    /// The server said it read the calendar (welcome-context `calendarRead`); nil: it did not say.
    @Published var calendarRead: Bool?
    /// welcome-context answered at all (an older or standalone server does not): Next up shows only then.
    @Published var calendarAvailable = false
    @Published var jobsSupported: Bool?
    @Published var jobs: [TodayHome.ActiveJob]?
    @Published var routines: [TodayHome.RoutineRun] = []
    @Published var hosts: [String: TodayHome.Host] = [:]
    @Published var hostsRead = false
    /// False only when a tick got no answer from any read (a transport failure).
    @Published var reachable: Bool?
    @Published var checkedAt: Date?
    @Published var lastError: String?
    @Published var created: Set<String> = []
    @Published var createdItems: [WorkIntakeItem] = []
    /// 0.5.337 (loop audit W17): each created row's own undo id, for Undo beside "Created." where the server has undo.
    @Published var createdUndo: [String: String] = [:]
    @Published var createdUndoNote: [String: String] = [:]
    @Published var failures: [String: String] = [:]
    /// 0.5.337: Today's Dismiss (TodayDismissals): the rows dismissed here, the one in flight and the refusals kept.
    @Published var dismissals = TodayDismissals()
    /// The refusal the last Create task kept (ControllerModel puts it in workIntakeError, which is not a read failure).
    @Published var lastResolveError: String?
    @Published var voices: [String: VoiceState] = [:]
    /// 0.5.337 (loop audit W12): the last voice named from Today. Its group leaves Needs you at once (it is named), so the
    /// confirmation and its Undo show on their own line for TodayHome.namedLineSeconds.
    @Published var lastNaming: TodayHome.LastNaming?
    /// 0.5.337 (loop audit N5): a note under the Ask box clears itself after a while (a pause note stayed up for good).
    @Published var runNote: String? {
        didSet {
            guard let note = runNote, note != oldValue else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                if self?.runNote == note { self?.runNote = nil }
            }
        }
    }
    @Published var runBusy = false
    @Published var captureBusy = false
    /// The command center (⌘K): a recording start and Doctor's report on their way. They hold across a closed panel.
    @Published var recordInFlight = false
    @Published var gatheringReport = false
    /// The receipt of the last run started here, so its row can come first.
    @Published var lastStartedRunID: String?
    @Published var notice: String?
    /// 0.5.379: the Today summary as the server wrote it (TodaySummary), when Today asks on its own, and Refresh.
    @Published var summary = TodaySummary.Asking()
    @Published var refresh = TodaySummary.Refresh()
    /// 0.5.380 (server 7.0.5): a sessions or Today read that recovered after a failed one makes the next ask a reconnect, once.
    var reconnects = TodaySummary.Reconnect()
    /// The last tick's helper run failed outright (no answer at all).
    private(set) var tickFailed = false
    private var summaryEpoch = TodaySummarySettingsStore.epoch
    /// On screen (TodayWindowWatcher), and the window's opening loads finished (loadOverviewIfNeeded).
    @Published var windowVisible = true
    var overviewDone = false
    var openLoadsDone = false
    /// QA 0.5.379: the tick's own fresh session walk while the catalog is unanswered, with its backoff.
    var catalogRetry = TodaySummary.CatalogRetry()
    /// The rail as last drawn (a test probe for the breakpoint; never read by the app).
    nonisolated(unsafe) static var drawnRailWidth: CGFloat = 0
    /// Ticks run (logged with each tick; canary 6 counts them).
    private(set) var ticks = 0
    private var probedFor: String?
    private var lastCalendar: Date?
    private var lastIntake: Date?
    private let tickReads = TodayReadQueue()
    private let summaryReads = TodayReadQueue()
    static let slowSeconds: TimeInterval = 300

    /// 0.5.379: one ask for the Today summary (helper `today-brief`, server 7.0.1 POST /api/today/brief). Nil: no answer
    /// (the helper failed, the server was unreachable or failed); `available: false` is a server without the route.
    /// A helper failure's case name only (timedOut, commandFailed, ...): never its associated text, which can quote the
    /// helper's output.
    static func failureKind(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let helper = error as? HelperClientError { return String(String(describing: helper).prefix { $0 != "(" }) }
        return "other"
    }

    /// QA 0.5.379: every outcome that is not a fresh summary is logged under `todayLog` (codes, counts and statuses only:
    /// never a title, a line, the summary text or a helper message, which can carry them).
    func sendSummary(model: ControllerModel, body: JSONValue) async -> (reply: TodaySummary.Reply?, available: Bool)? {
        let forced = body.object?["force"]?.bool == true
        guard let bounded = TodaySummary.encodedBody(body) else {
            todayLog.error("summary ask not sent: body over \(TodaySummary.bodyMaxBytes) bytes after trimming forced=\(forced)")
            return nil
        }
        if bounded.dropped > 0 { todayLog.info("summary body trimmed: dropped=\(bounded.dropped) bytes=\(bounded.data.count)") }
        do {
            let response = try await model.todayHelper(["today-brief"], timeout: 50, stdinData: bounded.data)
            guard response.ok else { todayLog.error("summary ask refused by helper forced=\(forced)"); return nil }
            // Only a missing route is an older server; an unreachable or failed server is no answer (what was shown stays).
            if response.details["available"]?.bool == false {
                let reason = response.details["reason"]?.string ?? "none"
                let status = response.details["status"]?.int ?? 0
                todayLog.error("summary ask unavailable reason=\(reason, privacy: .public) status=\(status) forced=\(forced)")
                return reason == "older_server" ? (nil, false) : nil
            }
            let reply = TodaySummary.Reply(.object(response.details))
            if let reason = reply?.reason {
                todayLog.info("summary answered state=\(reply?.state ?? "", privacy: .public) reason=\(reason, privacy: .public) forced=\(forced)")
            } else if reply == nil {
                todayLog.error("summary answer unreadable forced=\(forced)")
            }
            return (reply, true)
        } catch {
            let kind = Self.failureKind(error)
            todayLog.error("summary ask failed kind=\(kind, privacy: .public) forced=\(forced)")
            return nil
        }
    }

    /// Today asks on its own (TodaySummary.Asking): changed rows at once but at most once a minute, the same rows every five
    /// minutes. Never waits: the count headline shows until a summary lands, and a failed ask keeps what was shown.
    func askSummary(model: ControllerModel, body: JSONValue, now: Date = Date()) async {
        guard !refresh.busy else { return }
        await summaryReads.run(force: false) { await self.performAutomaticSummary(model: model, body: body, now: now) }
    }

    private func performAutomaticSummary(model: ControllerModel, body: JSONValue, now: Date) async {
        // Settings turned the summary on or off: forget it, so this tick asks at once (Control Web's resetTodayBrief).
        if summaryEpoch != TodaySummarySettingsStore.epoch, !summary.inflight { summaryEpoch = TodaySummarySettingsStore.epoch; summary = TodaySummary.Asking() }
        let key = TodaySummary.key(body)
        // 0.5.380: right after a read recovered, ask at once with reason "reconnect" (the server still holds its gates).
        let reconnect = !summary.inflight && reconnects.take(switchedOff: summary.reply?.switchedOff == true)
        guard reconnect || summary.shouldAsk(key: key, now: now) else { return }
        summary.inflight = true
        summary.sent(key: key, now: now)
        let answer = await sendSummary(model: model, body: reconnect ? TodaySummary.reconnecting(body) : body)
        summary.inflight = false
        if let answer { summary.unavailable = !answer.available }
        summary.reply = TodaySummary.kept(previous: summary.reply, answer: answer)
    }

    /// Refresh (Control Web's todayRefresh): every Today source read again now, then a new summary asked for with `force`.
    /// The server still holds its switch, its 30 s refresh floor and its daily cap, and says which; so does this Mac's
    /// own floor. Switched off or an older server: the sources only.
    func refreshToday(model: ControllerModel, reload: () async -> Void, body: @escaping @MainActor () -> JSONValue) async {
        guard refresh.begin(now: Date()) else { return }
        await reload()
        // An automatic ask already in flight finishes first. No older answer can overwrite this forced one.
        await summaryReads.run(force: true) { await self.performRefreshedSummary(model: model, body: body) }
        if refresh.busy { refresh.finish(reply: nil, words: "Today refresh was cancelled", now: Date()) }
    }

    private func performRefreshedSummary(model: ControllerModel, body: () -> JSONValue) async {
        let readWarning = lastError == nil ? "" : "Some of Today could not update. Try Refresh again."
        if summary.reply?.switchedOff == true || summary.unavailable {
            refresh.finish(reply: nil, words: readWarning, now: Date())
            return
        }
        let rows = body()
        summary.inflight = true
        let answer = await sendSummary(model: model, body: TodaySummary.forced(rows))
        summary.inflight = false
        guard let answer else { refresh.finish(reply: nil, words: "The summary did not update", now: Date()); return }
        summary.unavailable = !answer.available
        summary.reply = TodaySummary.kept(previous: summary.reply, answer: answer)
        if answer.available, answer.reply != nil { summary.sent(key: TodaySummary.key(rows), now: Date()) }
        let words = answer.available ? TodaySummary.refreshWords(answer.reply) : "The summary did not update"
        refresh.finish(reply: answer.available ? answer.reply : nil, words: [words, readWarning].filter { !$0.isEmpty }.joined(separator: ". "), now: Date())
    }

    /// Ordinary ticks coalesce; Refresh waits for a pending tick and then performs its own uncached reads.
    func tick(model: ControllerModel, now: Date = Date(), force: Bool = false) async {
        await tickReads.run(force: force) { await self.performTick(model: model, now: now, force: force) }
    }

    private func performTick(model: ControllerModel, now: Date, force: Bool) async {
        ticks += 1
        let started = Date()
        let server = "\(model.status.running)|\(model.status.version ?? "")"
        var args = ["activity-today"]
        let probe = jobsSupported == nil || probedFor != server
        if probe { args.append("--probe") } else if jobsSupported == true { args.append("--jobs") }
        let calendar = TodaySummary.slowReadDue(last: lastCalendar, now: now, interval: Self.slowSeconds, force: force)
        if calendar { args.append("--calendar") }
        do {
            let response = try await model.todayHelper(args, timeout: 60)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            tickFailed = false
            let received = Date()
            reachable = response.details["unreachable"]?.bool != true
            if probe, let supported = response.details["activeQueryJobs"]?.bool { jobsSupported = supported; probedFor = server }
            if jobsSupported == true, let block = response.details["queryJobs"]?.object {
                jobs = block["available"]?.bool == true ? (block["items"]?.array ?? []).compactMap { TodayHome.ActiveJob($0, receivedAt: received) } : nil
            } else if jobsSupported != true { jobs = nil }
            if let block = response.details["routines"]?.object {
                routines = block["available"]?.bool == true ? (block["runs"]?.array ?? []).compactMap(TodayHome.RoutineRun.init) : []
            }
            if calendar, let block = response.details["calendar"]?.object {
                lastCalendar = now
                calendarAvailable = block["available"]?.bool == true
                calendarRead = calendarAvailable ? block["calendarRead"]?.bool : nil
                nextEvent = calendarAvailable ? TodayHome.nextEvent(block["nextEvent"], now: now) : nil
                // 0.5.336: the live meeting view's title takes this event when it started near the recording.
                model.liveMeetingCalendarEvent = nextEvent
                calendarToday = TodayHome.CalendarToday(response.details["calendarToday"])
            }
            let failedComponent = TodaySummary.componentReadFailed([
                response.details["queryJobs"], response.details["routines"], calendar ? response.details["calendar"] : nil,
            ])
            let failedNames = TodaySummary.failedComponentNames([
                ("jobs", response.details["queryJobs"]), ("routines", response.details["routines"]),
                ("calendar", calendar ? response.details["calendar"] : nil),
            ])
            lastError = failedComponent ? "Some of Today could not update." : nil
            if reachable == true { checkedAt = Date() }
            todayLog.info("tick \(self.ticks) args=\(args.joined(separator: " "), privacy: .public) ms=\(Int(Date().timeIntervalSince(started) * 1000)) reachable=\(self.reachable == true) jobs=\(self.jobs?.count ?? -1) routines=\(self.routines.count) calendar=\(self.calendarAvailable) failed=\(failedNames.isEmpty ? "none" : failedNames.joined(separator: ","), privacy: .public)")
        } catch {
            // The helper did not run or said no: these reads are missing this tick, and that is not the server being down.
            lastError = error.localizedDescription
            tickFailed = true
            if calendar {
                calendarAvailable = false; calendarRead = nil; nextEvent = nil; calendarToday = nil
                model.liveMeetingCalendarEvent = nil
            }
            routines = []
            if jobsSupported == true { jobs = nil }
            todayLog.error("tick \(self.ticks) args=\(args.joined(separator: " "), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
        hosts = await Self.readHosts(model: model)
        hostsRead = true
        if force || (lastIntake != nil && TodaySummary.slowReadDue(last: lastIntake, now: now, interval: Self.slowSeconds, force: false)) {
            lastIntake = now
            await model.loadWorkIntake()
        } else if lastIntake == nil {
            lastIntake = now   // the window's opening loads just read it
        }
    }

    /// Where each live Claude session runs: `~/.claude/sessions/<pid>.json` (pid, entrypoint), read off the main thread, and
    /// the pid's app. An exact session id, or a prefix of at least 8 characters that names one entry only.
    static func readHosts(model: ControllerModel) async -> [String: TodayHome.Host] {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions", isDirectory: true)
        let entries: [(id: String, pid: Int, entrypoint: String)] = await Task.detached(priority: .utility) {
            guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
            var out: [(id: String, pid: Int, entrypoint: String)] = []
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file), data.count < 64_000,
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let id = (obj["sessionId"] as? String)?.lowercased(), let pid = (obj["pid"] as? NSNumber)?.intValue, pid > 0 else { continue }
                out.append((id, pid, (obj["entrypoint"] as? String ?? "").lowercased()))
            }
            return out
        }.value
        var hosts: [String: TodayHome.Host] = [:]
        let sessions = (model.petEnabled ? model.petSessions : []) + model.claudeSessions
        for session in sessions where session.provider == "claude" && (session.state == "running" || session.state == "waiting") {
            let native = session.sessionId.lowercased()
            guard hosts[session.id] == nil else { continue }
            let exact = entries.filter { $0.id == native }
            let prefixed = native.count >= 8 ? entries.filter { $0.id.hasPrefix(native) || native.hasPrefix($0.id) } : []
            guard let entry = exact.first ?? (prefixed.count == 1 ? prefixed.first : nil) else { continue }
            let app = model.resolveHostApp(pid_t(entry.pid))
            if PetJumpRoute.route(entrypoint: entry.entrypoint, hostBundleId: app?.bundleIdentifier) == .terminal {
                let name = app?.bundleIdentifier == "com.googlecode.iterm2" ? "iTerm" : (app?.localizedName ?? "Terminal")
                hosts[session.id] = TodayHome.Host(app: name, terminal: true)
            } else if entry.entrypoint.contains("desktop") {
                hosts[session.id] = TodayHome.Host(app: "Claude", terminal: false)
            }
        }
        return hosts
    }

    /// Create task goes through Work's own accept (ControllerModel.resolveWorkIntake): one at a time (its busy ids), accept
    /// only, never seen or dismiss, and it leaves Work's Undo last decision armed.
    func createTask(_ item: WorkIntakeItem, model: ControllerModel) async {
        guard model.workIntakeBusyIDs.isEmpty, !created.contains(item.id) else { return }
        failures[item.id] = nil
        let result = await model.resolveWorkIntake(item, accept: true)
        if case .changed(let undo?) = result { createdUndo[item.id] = undo; await model.probeWorkLoopIfNeeded() }
        if let error = model.workIntakeError {
            failures[item.id] = error
            lastResolveError = error
            todayLog.error("create task refused: \(error, privacy: .public)")
        } else {
            created.insert(item.id)
            createdItems.append(item)
            todayLog.info("create task accepted")
        }
    }

    /// 0.5.337 (loop audit W17): Undo on a created row: that row's own undo id; only a confirmed undo puts the suggestion back.
    func undoCreate(_ item: WorkIntakeItem, model: ControllerModel) async {
        guard let undo = createdUndo[item.id] else { return }
        createdUndoNote[item.id] = nil
        if let error = await model.undoWorkIntake(batchId: undo) {
            createdUndoNote[item.id] = error
            todayLog.error("create undo refused")
        } else {
            created.remove(item.id); createdItems.removeAll { $0.id == item.id }; createdUndo[item.id] = nil
            todayLog.info("create undone")
        }
    }

    /// 0.5.337: Dismiss goes through Work's own resolve (ControllerModel.resolveWorkIntake, accept false), the path Work's
    /// Sort Dismiss uses: one at a time (its busy ids), never seen, never a batch, no new route. Only the server's
    /// confirmation collapses the row (TodayDismissals.finish); a refusal keeps the row with the server's reason, and only
    /// its code is logged.
    func dismiss(_ item: WorkIntakeItem, model: ControllerModel) async {
        guard model.workIntakeBusyIDs.isEmpty, !created.contains(item.id), dismissals.begin(item.id) else { return }
        let result = await model.resolveWorkIntake(item, accept: false)
        dismissals.finish(item, result: result, now: Date())
        switch result {
        case .changed(let undo):
            todayLog.info("dismiss accepted undo=\(undo != nil)")
            expireDismissals()
            // 0.5.337 (loop audit W1): Undo shows only on a server with the undo route (one read per server version).
            await model.probeWorkLoopIfNeeded()
        case .refused(_, let code):
            // ControllerModel keeps the refusal in workIntakeError, which is not a read failure: the panel stays.
            lastResolveError = model.workIntakeError
            todayLog.error("dismiss refused code=\(code, privacy: .public)")
        case .busy:
            break
        }
    }

    /// "Dismissed. Undo": that row's own undo id through `/api/work-intake/undo`, never whatever was decided last.
    func undoDismiss(_ item: WorkIntakeItem, model: ControllerModel) async {
        guard let undo = dismissals.beginUndo(item.id) else { return }
        let error = await model.undoWorkIntake(batchId: undo)
        dismissals.finishUndo(item.id, error: error, now: Date())
        if error == nil { todayLog.info("dismiss undone") } else { todayLog.error("dismiss undo refused"); expireDismissals() }
    }

    /// The collapsed lines leave once their window has passed.
    private func expireDismissals() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(TodayDismissals.undoSeconds + 0.25))
            self?.dismissals.expire(now: Date())
        }
    }

    /// Yes, <name>: a read-only preview, then apply with its hash. Listening or the owner's acknowledgement is never sent
    /// from here: the row switches to Listen, which opens Speakers on that group. Nothing stale from an earlier naming is
    /// read: the preview and result are cleared first, and the result must be for this name.
    func nameVoice(_ group: HeldVoiceGroup, as name: String, model: ControllerModel) async {
        guard voices[group.id] != .working, !model.addVoiceBusy else { return }
        guard model.heldGroupsSpeakerModel, model.heldNamingAvailable else { voices[group.id] = .listen; return }
        voices[group.id] = .working
        model.heldNamingResult = nil
        model.cancelHeldNamingPreview()
        await model.nameHeld(group.members, as: name)
        guard let preview = model.heldNamingPreview, preview.speaker == name else {
            voices[group.id] = .failed(model.addVoiceResult ?? "Could not preview this name.")
            return
        }
        guard preview.canApply, !preview.requiresListening, !preview.owner, preview.canApply(ownerAcknowledged: false, listened: false) else {
            model.cancelHeldNamingPreview()
            voices[group.id] = .listen
            return
        }
        model.heldNamingShowReview = false
        await model.applyHeldNaming()
        if let result = model.heldNamingResult, result.kind == "applied", result.speaker == name {
            voices[group.id] = .named(name, result.batchId ?? result.undoHandle)
            lastNaming = TodayHome.LastNaming(name: name, undo: result.batchId ?? result.undoHandle, at: Date())
            await model.loadHeldGroups()
        } else if model.heldNamingResult?.kind.contains("listen") == true {
            voices[group.id] = .listen
        } else {
            voices[group.id] = .failed(model.addVoiceResult ?? "Could not name this voice.")
        }
    }

    /// Today's own Work runs still going (they hold their target: one prep per meeting, one run per ask).
    static func inFlightTargets(_ receipts: [WorkHandoffReceipt]) -> Set<String> {
        Set(receipts.filter { $0.workID.hasPrefix("today:") && $0.blocksNewHandoff }.map(\.workID))
    }

    /// Prep me and Return in the Ask box: one Work run each, through TodayRunGuard. Refused before anything is recorded
    /// (Work busy, an earlier run holds the target, no model): not a start, not a breaker failure. The new receipt is
    /// matched by its own id. Returns whether the run was accepted. runNote says so for the page, but an earlier "Started" note
    /// outlives this call by 20 seconds, so a caller that must know cannot read the note.
    @discardableResult
    func startRun(target: String, title: String, prompt: String, context: String, handoff: WorkHandoffStore, attachmentIds: [String] = [],
                  threadSessionID: String? = nil, threadDigest: String? = nil, cosThread: Bool = false, modelID: String? = nil, effort: String? = nil) async -> Bool {
        guard !runBusy else { return false }
        let guardrail = TodayRunGuard(defaults: .standard)
        let admission = guardrail.admission(target: target, inFlight: Self.inFlightTargets(handoff.receipts),
                                            switchOn: TodayHome.workRunsOn(.standard), now: Date())
        guard admission == .allowed else {
            runNote = TodayRunGuard.line(admission) ?? "Work runs from Today is off in Settings."
            todayLog.info("run refused by the guard: \(String(describing: admission), privacy: .public)")
            return false
        }
        let holds = handoff.receipts(for: target).contains { WorkChatPreflight.holds($0, continuations: [:]) }
        if let refusal = TodayRunGuard.preflight(busy: handoff.busy || handoff.quietSend, holds: holds) {
            runNote = refusal
            todayLog.info("run not started: work busy=\(handoff.busy || handoff.quietSend) holds=\(holds)")
            return false
        }
        runBusy = true
        defer { runBusy = false }
        if handoff.models.isEmpty { await handoff.refresh() }
        // Reply in the message reader (D4): the model the person chose from the reply's menu (the web's), only while Work can
        // run it; never a substitute. A run COS starts by itself keeps the usual pick.
        let picked = modelID.flatMap { id in handoff.models.firstIndex { $0.id == id && $0.available } }
        guard let index = modelID == nil ? TodayHome.pickRunModel(handoff.models.map { ($0.id, $0.provider, $0.available) }) : picked else {
            runNote = modelID == nil ? "No model is available for a Work run. Open Work to start one." : MessageReply.modelGoneLine
            return false
        }
        let id = UUID().uuidString.lowercased()
        let source = WorkSource(id: target, title: title, revision: ActivityHome.dayKey(Date()), project: "today", context: context)
        // An effort goes only with the model it was offered for (the server's efforts for that model's agent).
        let sentEffort = effort.flatMap { e in MessageReply.effortOffered(e, provider: handoff.models[index].provider, efforts: handoff.efforts) ? e : nil }
        await handoff.submit(source: source, mode: .newSession, session: nil, model: handoff.models[index], prompt: prompt, attachmentIds: attachmentIds, intentID: id,
                             threadSessionID: threadSessionID, threadDigest: threadDigest, effort: sentEffort, cosThread: cosThread)
        let receipt = handoff.receipts.first { $0.id == id }
        let outcome = TodayRunGuard.outcome(receiptStatus: receipt?.status, error: handoff.error)
        let before = guardrail.pausedUntil(now: Date())
        guardrail.account(outcome, now: Date())
        if before == nil, guardrail.pausedUntil(now: Date()) != nil { todayLog.error("run breaker opened for 15 minutes") }
        var accepted = false
        switch outcome {
        case .admitted:
            runNote = Self.startedNote
            lastStartedRunID = id
            accepted = true
        case .refused(let reason), .notStarted(let reason): runNote = reason
        }
        todayLog.info("run outcome: \(String(describing: outcome).prefix(60), privacy: .public) used=\(guardrail.used(now: Date()))")
        return accepted
    }

    static let startedNote = "Started. It shows in Running."

    /// The checks startRun makes before it does anything, read only, for what has a cost before the run: Doctor spends a real
    /// question, so a run the cap or the breaker would refuse never gets that far. Nil: startRun would go ahead.
    func runRefusal(target: String, handoff: WorkHandoffStore) -> String? {
        if runBusy { return "A run is starting." }
        let admission = TodayRunGuard(defaults: .standard).admission(target: target, inFlight: Self.inFlightTargets(handoff.receipts),
                                                                     switchOn: TodayHome.workRunsOn(.standard), now: Date())
        if admission != .allowed { return TodayRunGuard.line(admission) ?? "Work runs from Today is off in Settings." }
        let holds = handoff.receipts(for: target).contains { WorkChatPreflight.holds($0, continuations: [:]) }
        return TodayRunGuard.preflight(busy: handoff.busy || handoff.quietSend, holds: holds)
    }

    /// 0.5.337 (loop audit W5): Stop on a Work run Today shows. The server answers; only its 2xx says it stopped.
    @Published var stopping: Set<String> = []
    func stopRun(job: String, handoff: WorkHandoffStore) async {
        guard !stopping.contains(job) else { return }
        stopping.insert(job); defer { stopping.remove(job) }
        do {
            let answer = try await handoff.taskChatCall(["work-job-cancel", "--job-id", job])
            let http = answer["httpStatus"]?.int ?? 0
            flash((200..<300).contains(http) ? "Asked the server to stop it." : "The server could not stop it (HTTP \(http)).")
            todayLog.info("run stop answered HTTP \(http)")
        } catch {
            flash("Stop did not reach the server.")
            todayLog.error("run stop failed")
        }
        await handoff.refreshReceipts()
    }

    /// A line that clears itself after a few seconds.
    func flash(_ text: String) {
        notice = text
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if self?.notice == text { self?.notice = nil }
        }
    }
}

extension ActivityWindow {
    // MARK: Today: inputs (one set of functions for rail, home and tabs)

    func todaySessions() -> [ClaudeSession] {
        TodayHome.liveSessions(list: model.claudeSessions, live: model.petEnabled ? model.petSessions : nil)
    }

    /// What is recording now. The Mac capture keys on its own store, so it shows from the moment it starts and goes when it has
    /// saved; a glasses meeting keys on the server's live sessions. recordingCount decides neither.
    func todayRecordings() -> [TodayHome.Recording] {
        if let forced = commandFixture?.recordings { return forced }
        let store = model.macRecording
        let captureID = store.manifest?.captureId
        let starting = store.phase == "starting"
        let stoppable = store.isRecording || starting
        // Saving… after Stop and until it has saved. A save that stopped on an error leaves here for Meetings, which has Retry.
        let saving = store.saveLine.headline == MacRecordingSaveStatus.saving
        var recordings: [TodayHome.Recording] = []
        if stoppable || saving {
            let manifest = store.manifest
            recordings.append(TodayHome.Recording(sessionId: captureID ?? "", start: manifest.map { Date(timeIntervalSince1970: $0.startTime / 1000) }, isMac: true, title: manifest?.title,
                                                  saving: stoppable ? nil : MacRecordingSaveStatus.saving, canStop: stoppable))
        }
        for row in model.liveTranscriptRows where row.phase == .live && row.sessionId != captureID && !row.sessionId.hasPrefix("mac_") {
            recordings.append(TodayHome.Recording(sessionId: row.sessionId, start: row.startTime, isMac: false))
        }
        // The server says something else is live and no row names it (the live transcript setting is off, or the first read is
        // still on its way). A Mac capture is not "something else", saved or not: its live row counts out with the one held here.
        let others = TodayHome.nonMacLive(serverLive: model.liveTranscriptServerLive, liveSessionIDs: model.liveTranscriptRows.filter { $0.phase == .live }.map(\.sessionId),
                                           macHeld: store.occupied, captureID: captureID)
        if others > 0, !recordings.contains(where: { !$0.isMac }) { recordings.append(TodayHome.Recording(sessionId: "", start: nil, isMac: false)) }
        return recordings
    }

    func todayRunInputs(now: Date) -> TodayHome.RunInputs {
        var input = TodayHome.RunInputs()
        input.now = now
        input.sessions = todaySessions()
        input.hosts = today.hosts
        input.hostsRead = today.hostsRead
        input.cursorTrusted = model.petJumpTrusted
        input.workRuns = handoffStore.receipts.compactMap { r in
            guard r.mode == .newSession, r.channel == "job", r.blocksNewHandoff, r.status != "delivered" else { return nil }
            return TodayHome.WorkRun(id: r.id, title: r.workTitle, sessionID: r.sessionID, jobIDs: Set([r.id] + [r.jobID].compactMap { $0 }),
                                     startedAt: Date(timeIntervalSince1970: r.createdAt), jobID: r.jobID)
        }
        input.recordings = todayRecordings()
        input.jobs = today.jobsSupported == true ? today.jobs : nil
        input.routines = today.routines
        var finished = model.petCompletions.filter { !$0.isScheduledJob }.map {
            TodayHome.Finished(id: $0.id, title: $0.name, provider: $0.provider, finishedAt: $0.finishedAt)
        }
        if !model.petEnabled {
            finished += model.claudeSessions.compactMap { s -> TodayHome.Finished? in
                guard s.state == "recent", !s.isKeepWarm, !s.isScheduledJob, let at = ActivityHome.stamp(s.updatedAt) else { return nil }
                return TodayHome.Finished(id: s.id, title: s.title, provider: s.provider, finishedAt: at)
            }
        }
        // 0.5.337 (loop audit W5): a run started from Today comes back to Today in the finished hour, opening its result.
        for r in handoffStore.receipts where r.workID.hasPrefix("today:") && r.mode == .newSession && ["delivered", "completed"].contains(r.status) {
            guard let sid = r.sessionID, let s = model.claudeSessions.first(where: { ClaudeSession.sameSession($0.id, sid) }),
                  let at = ActivityHome.stamp(s.updatedAt) else { continue }
            finished.removeAll { ClaudeSession.sameSession($0.id, s.id) }
            finished.append(TodayHome.Finished(id: s.id, title: r.workTitle, provider: s.provider, finishedAt: at, openLabel: "Open result"))
        }
        input.finished = finished
        input.event = today.nextEvent
        return input
    }

    func todayNeedInputs(now: Date, split: TodayHome.IntakeSplit?) -> TodayHome.NeedInputs {
        var input = TodayHome.NeedInputs()
        input.now = now
        input.waiting = todaySessions()
        input.hosts = today.hosts
        input.cursorTrusted = model.petJumpTrusted
        if model.heldGroupsState != nil, model.heldGroupsError == nil {
            input.voiceGroups = model.heldGroups.filter { today.voices[$0.id].map { if case .named = $0 { false } else { true } } ?? true }
        }
        var grouped = Set<String>()
        for group in model.heldGroups {
            grouped.formUnion(group.sessions)
            if let meeting = group.sessions.lazy.compactMap({ id in model.reviewableMeetings.first { $0.sessionId == id } }).first {
                input.groupMeeting[group.id] = meeting.title
                input.groupStart[group.id] = ActivityHome.meetingDate(meeting)
            }
        }
        var unnamed: [String: Int] = [:]
        input.meetingsToName = model.reviewableMeetings.filter { meeting in
            guard !grouped.contains(meeting.sessionId), case .needsNames(let n) = model.voiceTag(for: meeting) else { return false }
            unnamed[meeting.sessionId] = n
            return n > 0
        }
        input.meetingUnnamed = unnamed
        input.yourMove = model.workYourMoveAvailable ? model.workYourMove : nil
        input.memoriesToReview = model.status.learningToReview
        // Control Web's "of N" (learningToReviewTotal): every item that needs review by the shared predicate, never the
        // To review list's length, which also holds suggestions and below-bar items with no decision waiting.
        input.memoriesTotal = model.status.learningToReviewTotal
        input.olderToSort = split?.olderCount
        input.dictationFixes = model.dictation.suggestions.suggestions.count
        return input
    }

    func todaySourceInputs() -> TodayHome.SourceInputs {
        var input = TodayHome.SourceInputs()
        input.reachable = model.status.running && today.reachable != false
        input.sessions = TodaySummary.displayedSessionReadState(petEnabled: model.petEnabled,
                                                                 catalog: model.claudeSessionsReadState, live: model.petSessionsReadState)
        input.voices = model.heldGroupsError != nil ? .failed : (model.heldGroupsState == nil ? .pending : .answered)
        input.memories = model.status.learningToReview == nil ? .off : .answered
        input.work = ActivityHome.sourceState(enabled: workConnectionsEnabled && !isolatedWorkPreview, loaded: homeLoads[.work], hasData: !model.workTasks.isEmpty)
        input.intakeFailed = TodayHome.intakeReadFailed(model.workIntake, readError: model.workIntakeError, actionError: today.lastResolveError)
        input.yourMoveFailed = model.workYourMoveFailed
        input.yourMovePending = !model.workYourMoveAvailable && !model.workYourMoveFailed && !model.workYourMoveOff
        return input
    }

    func todayCardFacts(now: Date) -> TodayHome.CardFacts {
        var facts = TodayHome.CardFacts()
        facts.memoriesToReview = model.status.learningToReview
        facts.memoriesTotal = model.status.learningToReviewTotal
        facts.oldestReview = model.toReviewEvents.compactMap { ActivityHome.stamp($0.ts) }.min()
        facts.meetingsReady = reviewStore.available ? reviewStore.reviews.filter { $0.status == "ready" }.count : nil
        let todayKey = ActivityHome.dayKey(now)
        facts.latestMeetingToday = model.libraryMeetings.filter { TodayHome.meetingDay($0.filename) == todayKey }.last?.title
        facts.threadsActive = model.status.threadsAvailable == true ? model.status.activeThreadCount : nil
        facts.newestThread = model.threadRecords.filter { !$0.isResolved }.max { $0.createdAt < $1.createdAt }?.title
        facts.dictationLast = model.dictation.recent.first?.createdAt
        facts.dictationFixes = model.dictation.suggestions.suggestions.count
        facts.calendarRead = today.calendarRead
        facts.morningBrief = model.morningBrief?.runs.filter { $0.status == "completed" }.compactMap { ActivityHome.stamp($0.firedAt) }.max()
        facts.lastMessage = model.recentMessages.compactMap { $0.timestamp }.max().map { Date(timeIntervalSince1970: $0) }
        facts.voicesLoaded = model.heldGroupsState != nil
        facts.yourMoveLoaded = model.workYourMoveAvailable
        return facts
    }

    func todayIntakeSplit(now: Date) -> TodayHome.IntakeSplit? {
        guard model.workIntake.available else { return nil }
        return TodayHome.intakeSplit(items: model.workIntake.items, tasks: model.workTasks, now: now, dismissed: model.workIntakeDismissedIDs)
    }

    /// The one frame the rail, the home and every count read (TodayHome.compose).
    func todayFrame(now: Date) -> TodayHome.Frame {
        var input = TodayHome.HomeInputs()
        input.split = todayIntakeSplit(now: now)
        input.run = todayRunInputs(now: now)
        input.need = todayNeedInputs(now: now, split: input.split)
        input.sources = todaySourceInputs()
        input.facts = todayCardFacts(now: now)
        return TodayHome.compose(input)
    }

    // MARK: Today: opening things

    func todayOpen(_ action: TodayHome.OpenAction) {
        model.platformOpenNotice = nil
        switch action {
        case .platform(let id):
            if let session = model.petSession(id: id) {
                model.openSessionInPlatform(session)
                Task { try? await Task.sleep(nanoseconds: 10_000_000_000); if !model.platformOpening { model.platformOpenNotice = nil } }
            } else {
                todayLog.info("open fell back to Sessions: the session is not listed any more")
                today.flash("That session is not open any more. In Sessions")
                select(.sessions)
            }
        case .inSessions(let id):
            select(.sessions)
            if let id, let row = model.claudeSessions.first(where: { ClaudeSession.sameSession($0.id, id) }) ?? model.petSession(id: id) {
                selectedSessionID = row.id
                model.openClaudeSession(row)
            }
        case .workRun(let id):
            // 0.5.337 (loop audit W5): the run's own session once the server names it; before that, Sessions as before.
            select(.sessions)
            if let sid = TodayHome.workRunSession(id: id, receipts: handoffStore.receipts.map { ($0.id, $0.sessionID) }),
               let row = model.claudeSessions.first(where: { ClaudeSession.sameSession($0.id, sid) }) ?? model.petSession(id: sid) {
                selectedSessionID = row.id
                model.openClaudeSession(row)
            } else {
                showingLinkedSession = true
            }
        case .liveView(let id):
            select(.meetings)
            if !id.isEmpty { model.openLiveTranscript(id) }
        case .messages(let number):
            select(.messages)
            if let number, let turn = model.recentMessages.first(where: { $0.no == number }) { selectedTurnID = turn.id }
            else if number != nil { todayLog.info("open fell back to Messages: the conversation is not loaded yet") }
        }
    }

    func todayOpenNeed(_ row: TodayHome.NeedRow) {
        switch row.kind {
        case .session:
            guard let session = row.session else { return }
            if session.provider == "cursor", !model.petJumpTrusted {
                todayLog.info("open fell back to Sessions: Cursor needs Accessibility")
                todayOpen(.inSessions(session.id))
            } else { model.openSessionInPlatform(session) }
        case .voice:
            select(.speakers)
            speakerSubview = .samples
        case .heldVoices:
            select(.speakers)
            speakerSubview = .samples
        case .meetingVoices:
            select(.speakers)
            speakerSubview = .meetings
            guard let meeting = row.meeting else { return }
            voiceParentName = nil
            selectedSpeakerSessionID = meeting.sessionId
            model.openSpeakerReview(meeting)
        case .work:
            if let move = row.move { openHandoffWork(move.workID) } else { select(.work) }
        case .memories:
            select(.memories)
            memoriesSubview = .toReview
            memoriesOpenView = "review"
        case .olderToSort:
            select(.work)
            workWorkspaceState.intakeOpen = true
        case .dictation:
            select(.dictation)
        }
    }

    /// A suggestion that matches a card opens Work filtered to that card.
    func todayOpenCard(_ title: String) {
        select(.work)
        workWorkspaceState.query = title
    }

    // MARK: Today: the frame (rail on every tab, D1)

    @ViewBuilder
    var todayFrameView: some View {
        // 0.5.337 (performance audit B2): the frame is composed per tick and per data change, never per resize step. The
        // GeometryReader sits inside the TimelineView (it was around it, so every step of a resize composed the whole home
        // again), and the 30 s clock stops while the window is off screen.
        TimelineView(TodayFrameSchedule(paused: !today.windowVisible)) { timeline in
            let frame = todayFrame(now: timeline.date)
            GeometryReader { geometry in
                let width = geometry.size.width
                let mode = TodayHome.railMode(windowWidth: width)
                HStack(spacing: 0) {
                    // Settings as the hub: its sidebar takes the rail's place, and "‹ Today" leaves it.
                    // The rail never makes the row taller than the window (Reply renders 2026-11-12: at 1119x760 the full rail
                    // needed more height, the content column grew with it, and the pinned Reply card fell below the window).
                    if !settingsHubShowing {
                        todayRail(mode: mode, frame: frame, now: timeline.date)
                            .frame(maxHeight: geometry.size.height, alignment: .top)
                            .clipped()
                    }
                    VStack(spacing: 0) {
                        if (canGoBack || connectedWorkTest) && !settingsHubShowing { navigationBar; Divider() }
                        activityContent(today: frame, width: width, now: timeline.date)
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                            .clipped()
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                }
                // ⌘K floats over the frame, above the clipped content, with this tick's rows. The page under it never moves.
                .overlay(alignment: .topTrailing) {
                    if commandOpen { commandCenter(frame: frame, now: timeline.date, windowSize: geometry.size, mode: mode) }
                }
            }
            .onChange(of: ActivityHome.dayKey(timeline.date)) { _, _ in todayResetExpansions() }
        }
        .onChange(of: section) { _, _ in commandSectionChanged() }
        .background(TodayInk.page)
        .background(TodayWindowWatcher { visible in if today.windowVisible != visible { today.windowVisible = visible } }.frame(width: 0, height: 0))
        .task(id: todayEnabled) { await todayTickLoop() }
        .onAppear { todayResetExpansions() }
        .background {
            // ⌘K opens the command center over any tab, and stays on that tab.
            Button("") { toggleCommandCenter() }
                .keyboardShortcut("k", modifiers: .command).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            // The Settings hub takes the rail's and the toolbar's place, so their keys stay here while it shows (QA
            // 2026-10-28, as 0.5.351 had them): ⌘⇧H and ⌘0 home, ⌘1 to ⌘9 the tabs in rail order.
            if settingsHubShowing { settingsHubTodayKeys }
        }
    }

    @ViewBuilder private var settingsHubTodayKeys: some View {
        Button("") { pickSection(nil) }.keyboardShortcut(KeyEquivalent("h"), modifiers: [.command, .shift])
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        Button("") { pickSection(nil) }.keyboardShortcut("0", modifiers: .command)
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        ForEach(Array(ActivitySection.allCases.prefix(9).enumerated()), id: \.offset) { index, item in
            Button("") { pickSection(item) }.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }

    /// A new day or a reopened window starts folded again.
    func todayResetExpansions() {
        todayShowAll = false
        todayShowTomorrow = false
        todayNextIndex = 0
    }

    /// The home's tick (TodayTickLoop): only while this window is on screen, first after the window's opening loads, gone
    /// when the window goes. Voices and memories load on open and after an action, never on the tick; session questions are
    /// never polled.
    func todayTickLoop() async {
        guard todayEnabled, Self.allowsLiveSectionLoads(isolatedWorkPreview: isolatedWorkPreview, backgroundWorkEnabled: model.activityLoadsEnabled) else { return }
        await TodayTickLoop.run(now: { Date() }, visible: { today.windowVisible }, ready: { today.overviewDone }, tick: { await todayTick() },
                                wait: { seconds in
                                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                                    return !Task.isCancelled
                                })
    }

    func todayTick() async {
        // QA 0.5.379: done only once the loads finished. A window whose tick was cancelled mid-open runs them again.
        if !today.openLoadsDone {
            await todayOpenLoads()
            if !Task.isCancelled { today.openLoadsDone = true }
        }
        // A catalog that is not answered gets a fresh walk here, pet on or off, backing off after failures
        // (TodaySummary.CatalogRetry). Otherwise, with the pet off nothing else refreshes the session list (the classic
        // home's refreshHomeSessions, here on the tick).
        if today.catalogRetry.due(state: model.claudeSessionsReadState, loading: model.claudeSessionsLoading, now: Date()) {
            today.catalogRetry.attempted(at: Date())
            await model.loadClaudeSessions(force: true)
            today.catalogRetry.finished(model.claudeSessionsReadState)
        } else if !model.petEnabled { await model.loadClaudeSessions() }
        await today.tick(model: model)
        // 0.5.388 (D4 item 7): Needs you's question cards. A no-op unless a Claude session waits.
        await model.loadSessionQuestionsIfWaiting()
        // 0.5.380: a sessions or Today read that failed and now answers arms one reconnect ask (Control Web's BRIEF.reconnect).
        today.reconnects.observe(failed: model.claudeSessionsError != nil || today.reachable == false || today.tickFailed)
        // 0.5.379: the summary is asked about only while the Today home is on screen (Control Web asks only on its Today pane).
        // T1: not while the session read is in flight (the body would say the list could not be read), at most 5 minutes.
        if section == nil && !showingSettings && TodaySummaryHold.askNow(sessions: todaySourceInputs().sessions, lastSent: today.summary.sentAt, now: Date()) {
            await today.askSummary(model: model, body: todaySummaryBody(now: Date()))
        }
    }

    /// Once, after loadOverviewIfNeeded: what it does not already read (voices, Work's your move, Work's runs and models, the
    /// morning brief).
    func todayOpenLoads() async {
        await model.loadHeldGroups()
        await model.loadYourMove()
        if workConnectionsEnabled { await handoffStore.refresh() }
        if model.morningBrief == nil { await model.loadMorningBrief(quiet: true) }
    }

    // MARK: Rail

    func todayRail(mode: TodayHome.RailMode, frame: TodayHome.Frame, now: Date) -> some View {
        let items: [(key: String, section: ActivitySection?, name: String)] = [("today", nil, "Today")]
            + ActivitySection.allCases.map { ($0.rawValue, $0, $0.title) }
        // The rail reads the same folded counts as the headline and the Needs you header, so the three never disagree under quiet hours.
        let railCounts = todayBriefCounts(frame, now: now)
        // Latest displayed-read validity only: this does not assert a90-second freshness TTL.
        let moleculeSessions = todaySessions()
        let moleculeActivity = COSMoleculeActivity(
            hasTrustedCurrentSessionRead: todaySourceInputs().sessions == .answered,
            isWorking: moleculeSessions.contains(where: TodayHome.isWorking),
            isWaiting: moleculeSessions.contains(where: TodayHome.isWaiting))
        let moleculePlayback = COSMoleculePlayback(
            isVisible: today.windowVisible,
            isLocked: model.screenLocked, isDisplayAsleep: model.displayAsleep,
            isPlaybackOwner: !settingsHubShowing && !showingSettings)

        return VStack(alignment: mode == .full ? .leading : .center, spacing: mode == .full ? 4 : 6) {
            HStack(spacing: 10) {
                if mode == .full {
                    COSMoleculeRailMark(form: .full, activity: moleculeActivity, playback: moleculePlayback).foregroundStyle(TodayInk.ink)
                    Text("Control").font(COSType.display(20, weight: .medium)).foregroundStyle(TodayInk.ink)
                } else {
                    COSMoleculeRailMark(form: .compact, activity: moleculeActivity, playback: moleculePlayback)
                        .foregroundStyle(TodayInk.mark).accessibilityHidden(true)
                }
            }
            .padding(mode == .full ? EdgeInsets(top: 4, leading: 12, bottom: 18, trailing: 12) : EdgeInsets(top: 0, leading: 0, bottom: 14, trailing: 0))
            .accessibilityElement(children: .combine).accessibilityLabel("COS Control")
            ForEach(Array(items.enumerated()), id: \.element.key) { index, item in
                let story = TodayHome.story(item.key, railCounts, now: now)
                let active = !showingSettings && section == item.section
                todayRailItem(mode: mode, key: item.key, section: item.section, name: item.name, story: story, active: active, index: index)
                if index == 0 {
                    if mode == .full { Spacer().frame(height: 12) } else { Rectangle().fill(TodayInk.railBorder).frame(width: 24, height: 1).padding(.vertical, 6) }
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: mode == .full ? .leading : .center, spacing: 10) {
                if mode == .full {
                    Button("Settings", action: openActivitySettings).buttonStyle(TodayLinkStyle(color: TodayInk.sub, size: 13))
                        .disabled(isolatedWorkPreview)
                } else {
                    Button(action: openActivitySettings) {
                        Image(systemName: "gearshape").font(.system(size: 15, weight: .medium)).foregroundStyle(TodayInk.sub).frame(width: 40, height: 32)
                    }
                    .buttonStyle(.plain).disabled(isolatedWorkPreview).help("Settings").accessibilityLabel("Settings")
                }
                todayServerLine(mode: mode, reachable: frame.reachable)
            }
            .padding(mode == .full ? EdgeInsets(top: 18, leading: 12, bottom: 4, trailing: 12) : EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
        }
        .padding(.vertical, mode == .full ? 22 : 18)
        .padding(.horizontal, mode == .full ? 14 : 12)
        .frame(width: TodayHome.railWidth(mode), alignment: .leading)
        // The drawn rail width, for Tests/ActivitySizing.swift's breakpoint check (1,099 pt icons, 1,100 pt full).
        .background(GeometryReader { geometry in
            Color.clear.onAppear { TodayHomeStore.drawnRailWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in TodayHomeStore.drawnRailWidth = width }
        })
        .frame(maxHeight: .infinity, alignment: .top)
        .background(TodayInk.rail)
        .overlay(alignment: .trailing) { Rectangle().fill(TodayInk.railBorder).frame(width: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("COS sections")
        // 0.5.371: the Messages mark reads the chat's summary on the rail's own 30-second clock (no timer of its own), and not
        // at all while Drop it is off or the server lacks it.
        .task(id: model.status.dropIt.available ? Int(now.timeIntervalSince1970 / 30) : -1) {
            if model.status.dropIt.available { await model.dropIt.refreshSummary() }
        }
    }

    func todayServerLine(mode: TodayHome.RailMode, reachable: Bool) -> some View {
        let words = isolatedWorkPreview ? "Isolated Work preview" : (reachable ? "Server connected" : "Server not reachable")
        return HStack(spacing: 8) {
            Circle().fill(reachable ? TodayInk.ok : TodayInk.hot).frame(width: 8, height: 8)
            if mode == .full { Text(words).font(COSType.mono(11.5, weight: .medium)).foregroundStyle(reachable ? TodayInk.ok : TodayInk.hot) }
        }
        .help(words)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words)
    }

    func todayRailItem(mode: TodayHome.RailMode, key: String, section item: ActivitySection?, name: String, story: TodayHome.Story,
                       active: Bool, index: Int) -> some View {
        let label = story.text.isEmpty ? name : name + ", " + story.text
        let icon = Group {
            if let item {
                SectionGlyph(section: item).stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(active ? TodayInk.accent : TodayInk.sub)
            } else {
                Image(systemName: "house").font(.system(size: 14, weight: .medium)).foregroundStyle(active ? TodayInk.accent : TodayInk.sub)
            }
        }
        .frame(width: 18, height: 18)
        let button = Button {
            if let item { select(item) } else { goHome() }
        } label: {
            Group {
                if mode == .full {
                    HStack(alignment: .top, spacing: 12) {
                        icon.padding(.top, 1)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(alignment: .center, spacing: 7) {
                                Text(name).font(COSType.body(14, weight: .semibold)).foregroundStyle(TodayInk.ink)
                                // 0.5.371 (plan section 12): Messages carries the COS chat's waiting number, or its unread dot.
                                if key == "messages" { DropItRailMark(store: model.dropIt, available: model.status.dropIt.available) }
                            }
                            if !story.text.isEmpty {
                                Text(story.text).font(COSType.body(12.5)).foregroundStyle(story.hot ? TodayInk.hot : TodayInk.sub)
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    icon.frame(width: 40, height: 40)
                        .overlay(alignment: .topTrailing) {
                            if story.hot {
                                Circle().fill(TodayInk.hot).frame(width: 8, height: 8)
                                    .overlay(Circle().stroke(TodayInk.rail, lineWidth: 2)).padding(6)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if key == "messages" { DropItRailMark(store: model.dropIt, available: model.status.dropIt.available, compact: true).padding(3) }
                        }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(active ? TodayInk.railActive : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(active ? TodayInk.panelBorder : Color.clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        // ⌘0 Today, then ⌘1 to ⌘9; a tenth item gets none (a key equivalent takes one character).
        return Group {
            if index <= 9 { button.keyboardShortcut(KeyEquivalent(Character(String(index))), modifiers: .command) } else { button }
        }
    }

    // MARK: Home

    /// The headline's counts with the quiet-hours fold applied, so it says the same as ⌘K (SetupAssistant.Center.canWaitLine).
    func todayBriefCounts(_ frame: TodayHome.Frame, now: Date) -> TodayHome.Counts {
        var counts = frame.counts
        let tomorrow = TodayHome.fold(frame.needs, quiet: TodayHome.isQuiet(now: now, enabled: TodayHome.quietHoursOn(.standard))).tomorrow
        counts.folded = tomorrow.count
        counts.foldedWork = tomorrow.filter { $0.kind == .work }.count
        return counts
    }

    func todayHomeView(_ frame: TodayHome.Frame, width: CGFloat, now: Date) -> some View {
        let pad = TodayHome.padding(windowWidth: width)
        let wide = TodayHome.twoColumns(windowWidth: width)
        let columns = TodayHome.columns(windowWidth: width)
        let cap = TodayHome.runningCap(windowWidth: width)
        let run = TodayHome.runningView(inFlight: frame.running, finished: frame.finished, cap: cap)
        let compactOpen = wide ? columns.right < TodayHome.runOpenWordsWidth : false
        return ScrollView {
            VStack(alignment: .leading, spacing: wide ? 26 : 20) {
                todayHeader(now: now)
                // Miles, 2026-10-31: above everything but the header, and nothing at all when nothing records.
                if !frame.recordings.isEmpty {
                    TodayRecordingSection(rows: frame.recordings, now: now, store: model.macRecording, initialConfirm: commandFixture?.todayStopConfirm,
                                          recording: { commandRecording() }, open: { todayOpen($0) }, stop: { commandStopRecording() })
                }
                // 0.5.379: the server's summary exactly as written (it opens with its own count sentence), as Control Web's
                // renderStory shows it (TodaySummary.headline); off, failed or an older server: the local headline, word for word.
                VStack(alignment: .leading, spacing: 8) {
                    // T1: at a held height, so a rewrite never moves what is under it (TodayHeadlineHeight).
                    TodayHeadlineText(text: TodaySummary.headline(todayBriefCounts(frame, now: now), summary: todaySummaryShown(frame)),
                                      font: COSType.display(wide ? 25 : 22), lineSpacing: wide ? 8 : 6, color: TodayInk.ink,
                                      isBrief: todaySummaryShown(frame) != nil,
                                      localPoints: frame.reachable && frame.counts.sessionsKnown && todaySummaryShown(frame) == nil && today.summary.reply?.switchedOff != true
                                          ? TodayStory.sessionPoints(todaySessions()) : [],
                                      pointFont: COSType.body(wide ? 17 : 15), accent: TodayInk.accent,
                                      resetKey: ActivityHome.dayKey(now) + "|" + String(today.refresh.doneAt?.timeIntervalSince1970 ?? 0))
                    todayBriefAction(frame)
                    todaySummaryLine(frame, now: now)
                    todayAskAboutField(frame)
                }
                FinishSetupCard(model: model, provider: model.providerGuide, guide: model.setupGuide, permissions: model.permissionGuide) {
                    model.showSetupGuide?()
                }
                .frame(maxWidth: 560, alignment: .leading)
                if wide {
                    HStack(alignment: .top, spacing: 28) {
                        todayNeedsPanel(frame, now: now).frame(width: columns.left)
                        VStack(alignment: .leading, spacing: 16) {
                            todayRunningPanel(run, compactOpen: compactOpen, sessionsKnown: frame.counts.sessionsKnown)
                            todayNextUp(frame, now: now)
                            todayMeetingsPanel(frame.split)
                        }
                        .frame(width: columns.right)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        todayRunningPanel(run, compactOpen: false, sessionsKnown: frame.counts.sessionsKnown)
                        todayNeedsPanel(frame, now: now)
                        todayNextUp(frame, now: now)
                        todayMeetingsPanel(frame.split)
                    }
                }
                todayCards(frame.counts, now: now)
            }
            .padding(.top, 26).padding(.horizontal, pad).padding(.bottom, 48)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(TodayInk.page)
    }

    /// 0.5.379: the summary to show (TodaySummary.shown): only over a session list that was read, and never while the server
    /// is not answering (Control Web's offline Today shows no summary either; the local headline says what failed).
    func todaySummaryShown(_ frame: TodayHome.Frame) -> TodaySummary.Reply? {
        guard frame.reachable else { return nil }
        // T1: a session read in flight or failed no longer drops the summary, its Updated line and the Ask box (TodaySummaryHold).
        return TodaySummaryHold.shown(today.summary.reply, now: Date())
    }

    @ViewBuilder func todayBriefAction(_ frame: TodayHome.Frame) -> some View {
        if frame.counts.sessionsKnown, todaySummaryShown(frame) != nil {
            let working = todaySessions().filter(TodayHome.isWorking)
            if working.count == 1, let session = working.first {
                if let preview = COSMarkdownParser.htmlPreview(in: session.discussionSummary) {
                    Link("Open HTML preview", destination: preview.url).buttonStyle(TodayLinkStyle(size: 13))
                } else {
                    Button("Open \(session.title)") { todayOpen(.inSessions(session.id)) }
                        .buttonStyle(TodayLinkStyle(size: 13))
                }
            } else if working.count > 1 {
                Menu("View active sessions") {
                    ForEach(working) { session in
                        Button(session.title) { todayOpen(.inSessions(session.id)) }
                    }
                }
                .cosMenu().fixedSize()
                .font(COSType.body(13)).foregroundStyle(TodayInk.accent)
            }
        }
    }

    /// Under the headline: "Updated N min ago." when a summary shows, then Refresh and its note (Updating, the 30 s
    /// countdown, the server's reason). The note counts down once a second only while a countdown runs.
    func todaySummaryLine(_ frame: TodayHome.Frame, now: Date) -> some View {
        let shown = todaySummaryShown(frame)
        let refresh = today.refresh
        let counting = (refresh.retryAt ?? .distantPast) > now
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            if today.lastError != nil && refresh.message.isEmpty {
                Text("Some of Today could not update. Refresh to try again.").font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
            }
            if let shown {
                Text(TodaySummary.when(shown, now: now, failed: frame.counts.failedSources.map(\.name)))
                    .font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Refresh") { Task { await todayRefresh() } }
                .buttonStyle(COSTextButtonStyle()).controlSize(.small)
                .disabled(refresh.busy || counting)
                .help("Read everything on Today again and ask for a new summary. At most every 30 seconds.")
            if counting {
                TimelineView(.periodic(from: now, by: 1)) { context in
                    Text(today.refresh.note(now: context.date, summaryShown: shown != nil)).font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
                }
            } else {
                let note = refresh.note(now: now, summaryShown: shown != nil)
                if !note.isEmpty { Text(note).font(COSType.body(12.5)).foregroundStyle(TodayInk.sub) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 980, alignment: .leading)
    }

    /// 0.5.384: under the summary, one line to ask COS about it or hand a session an instruction. Only while the summary
    /// shows, the server answers and the COS chat's Ask is on (TodayAskAbout.available).
    @ViewBuilder
    func todayAskAboutField(_ frame: TodayHome.Frame) -> some View {
        if TodayAskAbout.available(summaryShown: todaySummaryShown(frame) != nil, reachable: frame.reachable,
                                   chatAvailable: model.status.dropIt.available, workRunsOn: TodayHome.workRunsOn(.standard),
                                   preview: isolatedWorkPreview) {
            HStack(alignment: .center, spacing: 8) {
                TextField(TodayAskAbout.placeholder, text: $todayAskAboutDraft)
                    .textFieldStyle(.plain)
                    .font(COSType.body(13.5))
                    .foregroundStyle(TodayInk.ink)
                    .onSubmit { todaySendAskAbout() }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(TodayInk.panel))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TodayInk.btnBorder, lineWidth: 1))
                    .accessibilityLabel("Ask about this summary")
                Button("Send") { todaySendAskAbout() }
                    .buttonStyle(TodayButtonStyle(primary: true, small: true))
                    .disabled(todayAskAboutDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Ask COS in the chat, with this summary and the sessions it read")
            }
            .frame(maxWidth: 620, alignment: .leading)
        }
    }

    /// Send: the COS chat opens and its Ask (DropItStore.ask, the composer's own Today Work run) takes the words with the
    /// summary and its sessions in a fenced block (TodayAskAbout.prompt). The field clears once the run started.
    func todaySendAskAbout() {
        let now = Date()
        let frame = todayFrame(now: now)
        guard let shown = todaySummaryShown(frame),
              let prompt = TodayAskAbout.prompt(typed: todayAskAboutDraft, summary: shown.text, summaryAt: shown.at,
                                                sessions: shown.sessions ?? (todaySummaryBody(now: now).object?["sessions"]?.array ?? []).compactMap(TodayAskAbout.Row.init),
                                                now: now) else { return }
        select(.messages)
        guard section == .messages else { return }
        openDropItChat()
        let store = model.dropIt
        Task { @MainActor in
            if await store.ask(prompt, files: []) { todayAskAboutDraft = "" }
        }
    }

    /// The body Today sends for its summary (TodaySummary.inputs), from the same frame the home draws.
    func todaySummaryBody(now: Date) -> JSONValue {
        let frame = todayFrame(now: now)
        let counts = todayBriefCounts(frame, now: now)
        return TodaySummary.inputs(sessions: todaySessions(), needs: frame.needs, folded: counts.folded, sessionsRead: frame.counts.sessionsKnown,
                                   settled: frame.counts.settled, failed: frame.counts.failedSources, recording: !frame.recordings.isEmpty, now: now)
    }

    /// Shared by Refresh and source retries. A retry bypasses the summary's 30-second floor and does no model ask.
    func todayReloadSources() async {
        guard Self.allowsLiveSectionLoads(isolatedWorkPreview: isolatedWorkPreview, backgroundWorkEnabled: model.activityLoadsEnabled) else { return }
        // Status supplies Memories' review count. Both displayed session inventories must finish their own fresh read.
        await model.refresh(quiet: true)
        await model.loadClaudeSessions(force: true)
        await model.loadPetSessions(force: true)
        homeLoads[.sessions] = model.claudeSessionsReadState
        if workConnectionsEnabled && !isolatedWorkPreview {
            await model.loadWorkTasks(force: true)
            homeLoads[.work] = model.workTasksError == nil ? .answered : .failed
        }
        await model.loadHeldGroups(force: true)
        await today.tick(model: model, force: true)
    }

    /// Refresh: all source reads again, then a forced summary within its existing rate limit.
    func todayRefresh() async {
        guard Self.allowsLiveSectionLoads(isolatedWorkPreview: isolatedWorkPreview, backgroundWorkEnabled: model.activityLoadsEnabled) else { return }
        await today.refreshToday(model: model, reload: {
            await todayReloadSources()
        }, body: { todaySummaryBody(now: Date()) })
    }

    func todayHeader(now: Date) -> some View {
        let title = HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("Today").font(COSType.display(40, weight: .medium)).kerning(-0.5).foregroundStyle(TodayInk.ink)
                .accessibilityAddTraits(.isHeader)
            Text(TodayHome.headerDate(now)).font(COSType.body(14)).foregroundStyle(TodayInk.sub)
        }
        let short = Text("Today").font(COSType.display(40, weight: .medium)).kerning(-0.5).foregroundStyle(TodayInk.ink)
            .accessibilityAddTraits(.isHeader).help(TodayHome.headerDate(now))
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 18) { title; Spacer(minLength: 12); todayAskBox.frame(minWidth: 340, maxWidth: 460) }
            HStack(alignment: .center, spacing: 18) { short; Spacer(minLength: 12); todayAskBox.frame(minWidth: 340, maxWidth: 520) }
            VStack(alignment: .leading, spacing: 14) { title; todayAskBox.frame(maxWidth: 520) }
        }
    }

    /// Opens the command center. Same place and look as the field it opens.
    var todayAskBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { openCommandCenter() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkle").font(.system(size: 14, weight: .medium)).foregroundStyle(TodayInk.grey).accessibilityHidden(true)
                    Text(CommandCenterPanel.placeholder).font(COSType.body(14)).foregroundStyle(TodayInk.grey).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    CommandCenterKeyHint()
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(TodayInk.panel))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(TodayInk.btnBorder, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the COS command center")
            .accessibilityHint("Ask COS, start a recording or open a session. Command K opens it from any tab.")
            if let note = today.runNote {
                Text(note).font(COSType.body(12)).foregroundStyle(TodayInk.grey).lineLimit(2)
            }
        }
    }

    /// Option Return, or the File to Work inbox row: the words become a task in the inbox. A Work run is never started from the
    /// raw words: Return goes through the Ask row (commandAsk), which carries the saved answer and the rules with them.
    func todaySubmitAsk(_ words: String) {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !today.runBusy, !today.captureBusy else { return }
        today.captureBusy = true
        Task {
            defer { today.captureBusy = false }
            do {
                try await model.captureTask(domain: taskDomain, text: text)
                commandKeys.clearDraft(afterSend: text, accepted: true)
                today.runNote = "Filed to the Work inbox."
            } catch { today.runNote = error.localizedDescription }
        }
    }

    // MARK: Needs you

    func todayNeedsPanel(_ frame: TodayHome.Frame, now: Date) -> some View {
        let states = frame.states
        let line = frame.line
        let quiet = TodayHome.isQuiet(now: now, enabled: TodayHome.quietHoursOn(.standard))
        let folded = TodayHome.fold(frame.needs, quiet: quiet && !todayShowTomorrow)
        let visible = todayShowAll ? folded.now : Array(folded.now.prefix(TodayHome.needsShown))
        let hidden = Array(folded.now.dropFirst(visible.count))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("Needs you").font(COSType.body(17, weight: .semibold)).foregroundStyle(TodayInk.ink)
                    // The rows it lists, not the ones the quiet-hours fold moved to tomorrow (the rail and the headline count the same way).
                    if line == .rows, !folded.now.isEmpty { Text("\(folded.now.count)").font(COSType.body(17, weight: .semibold)).foregroundStyle(TodayInk.hot) }
                }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                Spacer()
                if line == .rows, !folded.now.isEmpty {
                    Button {
                        // Next walks the rows Needs you shows, never the folded ones.
                        let rows = folded.now
                        let index = todayNextIndex % rows.count
                        todayNextIndex = index + 1
                        todayOpenNeed(rows[index])
                    } label: {
                        HStack(spacing: 8) {
                            Text(folded.now.count == 1 ? "Open" : "Next")
                            Text("⌘]").font(COSType.mono(11, weight: .medium)).foregroundStyle(TodayInk.grey)
                        }
                    }
                    .buttonStyle(TodayButtonStyle())
                    .keyboardShortcut("]", modifiers: .command)
                    .help("Open the next thing waiting on you (⌘])")
                } else if line == .loading {
                    // 0.5.353: the Next button's room, held (hidden, inert) while Needs you reads, so the header is its
                    // landed height and the rows land in place instead of 14 pt lower.
                    Button {} label: { HStack(spacing: 8) { Text("Next"); Text("⌘]").font(COSType.mono(11, weight: .medium)) } }
                        .buttonStyle(TodayButtonStyle())
                        .hidden()
                        .disabled(true)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            if let named = today.lastNaming, TodayHome.showsNamed(named, now: now) {
                HStack(spacing: 8) {
                    Text("Named \(named.name).").font(COSType.body(13)).foregroundStyle(TodayInk.ink)
                    if let undo = named.undo {
                        Button("Undo") { heldNamingUndoHandle = undo; today.lastNaming = nil }.buttonStyle(TodayLinkStyle(size: 13))
                            .disabled(model.addVoiceBusy)
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 10)
            }
            // 0.5.343: until the sources answer, the rows build in place (COSBuildUp); the switch is today's.
            COSBuildUp(.cardRows(2, badge: false), tune: .needsYou, loading: line == .loading && frame.reachable && TodayHome.failed(states).isEmpty,
                       landed: line == .rows, failed: !frame.reachable || !TodayHome.failed(states).isEmpty, label: "Reading sessions and Work", background: TodayInk.panel) {
                VStack(alignment: .leading, spacing: 0) {
            switch line {
            case .rows:
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, row in
                    todayNeedRow(row, open: index == 0, now: now)
                }
                if !hidden.isEmpty {
                    Button(TodayHome.showMoreLabel(hidden)) { todayShowAll = true }
                        .buttonStyle(TodayLinkStyle())
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .top) { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }
                }
                if !folded.tomorrow.isEmpty {
                    Button(TodayHome.tomorrowLine(folded.tomorrow)) { todayShowTomorrow = true }
                        .buttonStyle(TodayLinkStyle(color: TodayInk.sub))
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .top) { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }
                        .help("Quiet hours: after 6 PM, before 6 AM and on weekends. Session questions never fold.")
                }
            case .caughtUp:
                VStack(alignment: .leading, spacing: 6) {
                    Text(TodayHome.caughtUpLine).font(COSType.display(20)).foregroundStyle(TodayInk.ink)
                    if let checked = today.checkedAt {
                        Text(TodayHome.checkedLine(checked, states: states)).font(COSType.body(12)).foregroundStyle(TodayInk.grey)
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 18)
            case .loading:
                if TodayHome.failed(states).isEmpty {
                    Text(TodayHome.loadingLine).font(COSType.body(13.5)).foregroundStyle(TodayInk.sub)
                        .padding(.horizontal, 18).padding(.bottom, 18)
                }
            }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !frame.reachable {
                todayRetryLine(TodayHome.unreachableLine)
            } else {
                ForEach(TodayHome.failed(states), id: \.self) { source in todayRetryLine(TodayHome.failureLine(source)) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(TodayInk.panel))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TodayInk.panelBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Needs you")
    }

    func todayRetryLine(_ text: String) -> some View {
        Button(text) {
            guard !todayRetrying else { return }
            todayRetrying = true
            Task {
                defer { todayRetrying = false }
                await todayReloadSources()
            }
        }
        .buttonStyle(TodayLinkStyle(color: TodayInk.hot, size: 13))
        .disabled(todayRetrying)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }
    }

    func todayNeedRow(_ row: TodayHome.NeedRow, open: Bool, now: Date) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title).font(COSType.body(14.5, weight: .semibold)).foregroundStyle(TodayInk.ink)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let why = row.why {
                    Text(why).font(COSType.body(13)).foregroundStyle(TodayInk.sub).padding(.top, 3).fixedSize(horizontal: false, vertical: true)
                }
                // 0.5.388 (D4 item 7): the card while it is answerable, and its "Answered." line after an answer, so a
                // refresh never brings the old quote back over an answered question.
                let questionCard = row.session.flatMap { model.sessionQuestion(for: $0) }
                    .flatMap { $0.answerable || $0.state == .answered || model.sessionQuestionNotes[$0.key] != nil ? $0 : nil }
                if let questionCard, let session = row.session {
                    SessionQuestionCard(model: model, question: questionCard,
                                        place: TodayHome.promptPlace(session, host: self.today.hosts[session.id]))
                        .id(questionCard.key).padding(.top, 8)
                } else if let quote = row.quote {
                    Text("\u{201C}" + quote + "\u{201D}")
                        .font(COSType.display(15.5, italic: true)).lineSpacing(4).foregroundStyle(TodayInk.ink)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Rectangle().fill(TodayInk.btnBorder).frame(width: 2) }
                        .padding(.top, 8)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                // 0.5.389 (D4): a turn that ended with the app's next-step box shows its reply choices.
                if let session = row.session, let turnEnd = TodayHome.turnEndAsk(session) {
                    todayTurnEndChoices(session, ask: turnEnd).padding(.top, 10)
                }
                todayNeedActions(row).padding(.top, 10)
                if let source = row.source {
                    Text(source).font(COSType.body(12)).foregroundStyle(TodayInk.grey).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 0.5.379: a Work row is dated too, by when it started waiting (waitingSince), as on Control Web.
            if let since = row.since, row.kind == .session || row.kind == .voice || row.kind == .work {
                Text(ActivityHome.age(since, now: now)).font(COSType.mono(12, weight: .medium)).foregroundStyle(TodayInk.grey).fixedSize()
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(open ? TodayInk.qopen : Color.clear)
        .overlay(alignment: .top) { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel([row.title, row.quote, row.why].compactMap { $0 }.joined(separator: ", "))
    }

    @ViewBuilder
    func todayNeedActions(_ row: TodayHome.NeedRow) -> some View {
        HStack(spacing: 8) {
            switch row.kind {
            case .session:
                // 0.5.388 (D4 item 7): with an answerable card, Send answer is the primary and this one is quiet.
                Button(row.openLabel ?? "Open session") { todayOpenNeed(row) }
                    .buttonStyle(TodayButtonStyle(primary: row.session.flatMap { model.sessionQuestion(for: $0) }?.answerable != true
                                                  && row.session.flatMap(TodayHome.turnEndAsk) == nil))
                // 0.5.387 (D4): the primary opens the app that holds the prompt; Control's own view stays one click away.
                if row.answersAtPrompt, let session = row.session {
                    Button("Open session") { todayOpen(.inSessions(session.id)) }.buttonStyle(TodayButtonStyle())
                }
            case .voice:
                if let group = row.group {
                    switch today.voices[group.id] {
                    case .working?:
                        ProgressView().controlSize(.small); Text("Naming").font(COSType.body(13)).foregroundStyle(TodayInk.sub)
                    case .listen?:
                        Button("Listen") { todayOpenNeed(row) }.buttonStyle(TodayButtonStyle(primary: true))
                        Text("This one needs a listen first.").font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
                    case .named(let name, let batch)?:
                        Text("Named \(name).").font(COSType.body(13)).foregroundStyle(TodayInk.ink)
                        if let batch { Button("Undo") { heldNamingUndoHandle = batch }.buttonStyle(TodayLinkStyle()) }
                    case .failed(let reason)?:
                        Text(reason).font(COSType.body(12.5)).foregroundStyle(TodayInk.hot).lineLimit(2)
                        Button("Try again") { today.voices[group.id] = nil }.buttonStyle(TodayLinkStyle()).disabled(model.addVoiceBusy)
                    case nil:
                        if let name = group.suggestionName.flatMap(TodayHome.guarded) {
                            Button("Yes, " + name) { Task { await today.nameVoice(group, as: name, model: model) } }
                                .buttonStyle(TodayButtonStyle()).disabled(model.addVoiceBusy)
                            Button("Someone else") { todayOpenNeed(row) }.buttonStyle(TodayButtonStyle())
                        } else {
                            Button("Name this voice") { todayOpenNeed(row) }.buttonStyle(TodayButtonStyle())
                        }
                        Button("Listen") { todayOpenNeed(row) }.buttonStyle(TodayLinkStyle())
                    }
                }
            case .meetingVoices:
                Button("Review") { todayOpenNeed(row) }.buttonStyle(TodayButtonStyle())
            case .work:
                Button(row.openLabel ?? "Review") { todayOpenNeed(row) }.buttonStyle(TodayButtonStyle())
                Button("Open in Work") { select(.work) }.buttonStyle(TodayLinkStyle())
            case .memories, .olderToSort, .dictation, .heldVoices:
                Button(row.openLabel ?? "Open") { todayOpenNeed(row) }.buttonStyle(TodayButtonStyle())
            }
        }
    }

    // MARK: Running

    func todayRunningPanel(_ run: TodayHome.RunningView, compactOpen: Bool, sessionsKnown: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("Running").font(COSType.body(17, weight: .semibold)).foregroundStyle(TodayInk.runTitle)
                    if run.count > 0 { Text("\(run.count)").font(COSType.body(17, weight: .semibold)).foregroundStyle(TodayInk.runCount) }
                }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("All sessions") { select(.sessions) }.buttonStyle(TodayLinkStyle(color: TodayInk.runOpen, size: 12.5))
            }
            .padding(.bottom, 6)
            // 0.5.343: the first session read builds the rows in place (COSBuildUp); what is inside is today's.
            COSBuildUp(.cardRows(2, badge: true), tune: .running, loading: model.claudeSessionsEnabled && !sessionsKnown && run.shown.isEmpty && run.finished.isEmpty,
                       landed: !run.shown.isEmpty || !run.finished.isEmpty, failed: model.claudeSessionsError != nil,
                       timeout: ControllerModel.claudeSessionsFreshTimeout + COSBuildUpPlan.helperMargin, label: "Reading sessions", background: TodayInk.runBg) {
                VStack(alignment: .leading, spacing: 0) {
            if run.shown.isEmpty && run.finished.isEmpty {
                if model.claudeSessionsEnabled && !sessionsKnown {
                    Text("Reading sessions").font(COSType.body(13.5)).foregroundStyle(TodayInk.runSub).padding(.top, 4).padding(.bottom, 10)
                } else if !model.claudeSessionsEnabled {
                    HStack(spacing: 10) {
                        Text("Turn on session tracking to see agents here").font(COSType.body(13.5)).foregroundStyle(TodayInk.runSub)
                        Button("Turn on") { model.setClaudeSessionsEnabled(true) }.buttonStyle(TodayLinkStyle(color: TodayInk.runOpen, size: 13))
                    }
                    .padding(.vertical, 10)
                } else {
                    Text("Nothing is running.").font(COSType.body(13.5)).foregroundStyle(TodayInk.runSub).padding(.top, 4).padding(.bottom, 10)
                }
            }
            ForEach(run.shown) { row in todayRunRow(row, compactOpen: compactOpen) }
            if !run.finished.isEmpty {
                Text("Finished in the last hour").font(COSType.body(12)).foregroundStyle(TodayInk.runSub)
                    .padding(.top, 8).padding(.bottom, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(TodayInk.runLine).frame(height: 1) }
                ForEach(Array(run.finished.enumerated()), id: \.element.id) { index, row in todayRunRow(row, compactOpen: compactOpen, rule: index > 0) }
            }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let more = run.moreLabel {
                Button(more + ". All sessions") { select(.sessions) }.buttonStyle(TodayLinkStyle(color: TodayInk.runOpen, size: 13))
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(TodayInk.runLine).frame(height: 1) }
            }
            if let notice = today.notice ?? (model.platformOpening ? nil : model.platformOpenNotice), !notice.isEmpty {
                Text(notice).font(COSType.body(12)).foregroundStyle(TodayInk.runSub).padding(.vertical, 6).lineLimit(2)
            }
        }
        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(TodayInk.runBg))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TodayInk.runBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Running")
    }

    func todayRunRow(_ row: TodayHome.RunRow, compactOpen: Bool, rule: Bool = true) -> some View {
        let colors = TodayInk.badge(row.platform)
        return HStack(alignment: .top, spacing: 12) {
            Text(row.platform.badge)
                .font(COSType.body(11, weight: .semibold))
                .foregroundStyle(row.finished ? TodayInk.runSub : colors.1)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 84).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(row.finished ? Color.clear : colors.0))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(row.finished ? TodayInk.runSub : Color.clear, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if row.working { TodayPulse() }
                    Text(row.title).font(COSType.body(14, weight: row.finished ? .medium : .semibold))
                        .foregroundStyle(row.finished ? TodayInk.runSub : TodayInk.runTitle).lineLimit(1).truncationMode(.tail)
                }
                Text(row.detail).font(COSType.body(12.5)).foregroundStyle(TodayInk.runSub).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let note = row.note { Text(note).font(COSType.body(12)).foregroundStyle(TodayInk.runOpen).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            VStack(alignment: .trailing, spacing: 4) {
                Button(compactOpen ? "Open" : row.openLabel) { todayOpen(row.open) }
                    .buttonStyle(TodayLinkStyle(color: TodayInk.runOpen, size: 12.5))
                    .fixedSize()
                    .help(row.openLabel)
                    .disabled(model.platformOpening)
                // 0.5.337 (loop audit W5): a Work run on the server stops through its job (work-job-cancel).
                if let job = row.stopJobID {
                    Button(today.stopping.contains(job) ? "Stopping" : "Stop") { Task { await today.stopRun(job: job, handoff: handoffStore) } }
                        .buttonStyle(TodayLinkStyle(color: TodayInk.runSub, size: 12.5))
                        .fixedSize().disabled(today.stopping.contains(job))
                        .accessibilityLabel("Stop " + row.title)
                }
            }
            .padding(.top, 8)
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { if rule { Rectangle().fill(TodayInk.runLine).frame(height: 1) } }
        .help(row.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.voiceLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { todayOpen(row.open) }
        .accessibilityActions {
            if let job = row.stopJobID { Button("Stop") { Task { await today.stopRun(job: job, handoff: handoffStore) } } }
        }
    }

    // MARK: Next up, From today's meetings

    @ViewBuilder
    func todayNextUp(_ frame: TodayHome.Frame, now: Date) -> some View {
        // welcome-context missing (an older server) hides Next up; "Nothing else on your calendar today" only when the
        // server said it read the calendar. No error text for a missing feature. 0.5.384: a connected /api/calendar/today
        // gives up to five rows and "+N more today"; without it, the one event exactly as before.
        let next = TodayHome.nextUp(calendar: today.calendarToday, single: frame.counts.nextEvent, now: now)
        if (today.calendarAvailable && (!next.events.isEmpty || frame.counts.calendarRead)) || next.fromCalendar {
            VStack(alignment: .leading, spacing: 4) {
                Text("Next up").font(COSType.body(17, weight: .semibold)).foregroundStyle(TodayInk.ink).accessibilityAddTraits(.isHeader)
                if let event = next.events.first {
                    let target = "today:prep:" + ActivityHome.dayKey(now) + ":" + event.title
                    // Server not reachable: Prep me would only be refused, so it is not offered.
                    let admission: TodayRunGuard.Admission = frame.reachable
                        ? TodayRunGuard(defaults: .standard).admission(target: target, inFlight: TodayHomeStore.inFlightTargets(handoffStore.receipts),
                                                                      switchOn: TodayHome.workRunsOn(.standard), now: now)
                        : .switchOff
                    // 0.5.385: Prep on every row that is a meeting (not a hold), while the COS chat's Ask is on and the server answers.
                    let prepOn = TodayPrep.available(reachable: frame.reachable, chatAvailable: model.status.dropIt.available,
                                                     workRunsOn: TodayHome.workRunsOn(.standard), preview: isolatedWorkPreview)
                    VStack(alignment: .leading, spacing: 0) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 12) { todayEventWords(event, now: now); Spacer(minLength: 8); todayPrepButtons(event, target: target, admission: admission, prepOn: prepOn) }
                            VStack(alignment: .leading, spacing: 10) { todayEventWords(event, now: now); todayPrepButtons(event, target: target, admission: admission, prepOn: prepOn) }
                        }
                        .padding(.vertical, 12)
                        if TodayPrep.offered(event, available: prepOn), todayPrep.open == TodayPrep.key(event) { todayPrepPanel(event, bottom: 12) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }
                    ForEach(Array(next.events.dropFirst().enumerated()), id: \.offset) { _, later in todayLaterRow(later, prepOn: prepOn) }
                } else {
                    Text("Nothing else on your calendar today.").font(COSType.body(13.5)).foregroundStyle(TodayInk.sub).padding(.top, 6).padding(.bottom, 6)
                }
                if let more = next.moreLine {
                    Button(more) { select(.meetings) }
                        .buttonStyle(TodayLinkStyle(size: 13))
                        .padding(.top, 6)
                        .help("Open Meetings for the rest of today")
                }
                if let asOf = next.asOf {
                    Text(TodayHome.calendarAsOf(asOf)).font(COSType.body(12)).foregroundStyle(TodayInk.sub).padding(.top, 4)
                }
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(TodayInk.panel))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TodayInk.panelBorder, lineWidth: 1))
        }
    }

    /// 0.5.384: one compact line per later event (the panel is 390 pt wide): its time, then its title. 0.5.385: then Prep,
    /// which opens this row's panel under it (TodayPrep.offered: never on a hold, only while Prep is available).
    func todayLaterRow(_ event: TodayHome.NextEvent, prepOn: Bool) -> some View {
        let offered = TodayPrep.offered(event, available: prepOn)
        let key = TodayPrep.key(event)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(TodayHome.clock(event.start)).font(COSType.body(13).monospacedDigit()).foregroundStyle(TodayInk.sub)
                    .frame(minWidth: 62, alignment: .leading)
                Text(event.title).font(COSType.body(13.5)).foregroundStyle(TodayInk.ink).lineLimit(1).truncationMode(.tail)
                    .help(event.title)
                Spacer(minLength: 0)
                if offered {
                    Button("Prep") { todayPrep.toggle(key) }
                        .buttonStyle(TodayLinkStyle(size: 13)).fixedSize()
                        .help("Prep for " + event.title + ", with context and files")
                        .accessibilityLabel("Prep for " + event.title)
                }
            }
            .padding(.vertical, 7)
            .accessibilityElement(children: .contain)
            if offered, todayPrep.open == key { todayPrepPanel(event, bottom: 7) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }
    }

    func todayEventWords(_ event: TodayHome.NextEvent, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(TodayHome.clock(event.start) + " " + event.title).font(COSType.body(14, weight: .semibold)).foregroundStyle(TodayInk.ink).lineLimit(2)
            Text(TodayHome.eventWhen(event, now: now)).font(COSType.body(13)).foregroundStyle(TodayInk.sub)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    func todayPrepButtons(_ event: TodayHome.NextEvent, target: String, admission: TodayRunGuard.Admission, prepOn: Bool) -> some View {
        HStack(spacing: 8) {
            // 0.5.385: no Prep on a hold or status block (TodayPrep.isHold); Open meeting stays.
            if !TodayPrep.isHold(event) {
                Button("Prep me") {
                    // 0.5.385: the meeting's one draft, shared with Start prep (TodayPrep.draftKey).
                    openMeetingPrep(title: event.title, startsAt: TodayPrep.startsAt(event),
                                    draftID: MeetingPrepStore.clientDraftID(for: TodayPrep.draftKey(event)))
                }.buttonStyle(TodayButtonStyle(primary: true, small: true)).disabled(isolatedWorkPreview)
            }
            Button("Open meeting") { select(.meetings) }.buttonStyle(TodayLinkStyle(size: 13))
            if TodayPrep.offered(event, available: prepOn) {
                Button("Add context") { todayPrep.toggle(TodayPrep.key(event)) }
                    .buttonStyle(TodayLinkStyle(size: 13)).fixedSize()
                    .help("Add context and files, then start the prep")
                    .accessibilityLabel("Add context for the prep of " + event.title)
            }
        }
    }

    /// 0.5.385: the Prep panel under a Next up row: the context, its files, Start prep and Cancel. Escape closes it and keeps
    /// the words; Cancel drops them. The row and its panel are one block: no rule between them, and the space under the
    /// panel (`bottom`) is the row's own top padding, so the block sits evenly between the rules above and below it.
    func todayPrepPanel(_ event: TodayHome.NextEvent, bottom: CGFloat) -> some View {
        let key = TodayPrep.key(event)
        let draft = todayPrep.draft(key)
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(get: { todayPrep.draft(key).text }, set: { todayPrep.setText(key, $0) }))
                    .font(COSType.body(13.5))
                    .foregroundStyle(TodayInk.ink)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 58, maxHeight: 120)
                    .accessibilityLabel("Context for the prep of " + event.title)
                if draft.text.isEmpty {
                    Text(TodayPrep.placeholder).font(COSType.body(13.5)).foregroundStyle(TodayInk.sub)
                        .padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(TodayInk.qopen))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TodayInk.btnBorder, lineWidth: 1))
            ForEach(draft.files, id: \.self) { url in
                HStack(spacing: 8) {
                    Image(systemName: "paperclip").font(.system(size: 11)).foregroundStyle(TodayInk.sub).accessibilityHidden(true)
                    Text(url.lastPathComponent).font(COSType.body(12.5)).foregroundStyle(TodayInk.ink).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Button("Remove") { todayPrep.remove(key, file: url) }
                        .buttonStyle(TodayLinkStyle(color: TodayInk.sub, size: 12)).accessibilityLabel("Remove " + url.lastPathComponent)
                }
            }
            if let note = todayPrep.note {
                Text(note).font(COSType.body(12)).foregroundStyle(TodayInk.hot).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                // Add files, Cancel and Start prep share Start prep's 32 pt height (TodayButtonStyle small).
                Button { todayPrepAddFiles(key) } label: { Label("Add files", systemImage: "paperclip").frame(minHeight: 32) }
                    .buttonStyle(TodayLinkStyle(size: 12.5)).disabled(draft.files.count >= TodayPrep.filesMax)
                Spacer(minLength: 8)
                Button { todayPrep.cancel(key) } label: { Text("Cancel").frame(minHeight: 32) }
                    .buttonStyle(TodayLinkStyle(color: TodayInk.sub, size: 12.5))
                Button("Start prep") { todayStartPrep(event) }
                    .buttonStyle(TodayButtonStyle(primary: true, small: true))
                    .help("Start the prep in the COS chat with this context and these files")
            }
        }
        .padding(.bottom, bottom)
        .onKeyPress(.escape) { todayPrep.close(); return .handled }
    }

    /// Add files: the open panel, as the Prep composer's own. The files go up through the COS Ask's upload when Start prep
    /// hands them over (MeetingPrepStore carry, DropItStore.attach).
    func todayPrepAddFiles(_ key: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.prompt = "Add to prep"
        guard panel.runModal() == .OK else { return }
        let refused = todayPrep.add(key, files: panel.urls)
        todayPrep.note = refused.isEmpty ? nil : "Up to \(TodayPrep.filesMax) files a prep. Not added: " + refused.joined(separator: ", ") + "."
    }

    /// Start prep: Messages, then the COS chat, then the Prep composer for THIS meeting (its title and start), carrying the
    /// context and files (TodayPrep.seed), which it saves and sends (MeetingPrepStore carry). With a prep already open in
    /// the chat nothing is replaced: the panel says so and keeps its words.
    func todayStartPrep(_ event: TodayHome.NextEvent) {
        guard !isolatedWorkPreview else { return }
        let key = TodayPrep.key(event)
        // One draft per meeting, the one Prep me opens: its notes are kept and this context joins them.
        let draftID = MeetingPrepStore.clientDraftID(for: TodayPrep.draftKey(event))
        let seed = TodayPrep.seed(event, draft: todayPrep.draft(key))
        if model.meetingPrep.isOpen, model.meetingPrep.openKey == draftID {
            select(.messages)
            guard section == .messages else { return }
            openDropItChat()
            todayPrep.started(key, launch: draftID)
            let prep = model.meetingPrep
            Task { @MainActor in await prep.carryOpen(seed, launch: draftID) }
            return
        }
        guard !model.meetingPrep.isOpen else {
            todayPrep.note = "A prep is already open in the COS chat. Finish or close it there, then Start prep again."
            return
        }
        let launch = MeetingPrepStore.Launch(id: draftID, title: event.title, startsAt: TodayPrep.startsAt(event), seed: seed)
        select(.messages)
        guard section == .messages else { return }
        openDropItChat()
        model.meetingPrep.launch = launch
        todayPrep.started(key, launch: launch.id)
    }

    @ViewBuilder
    func todayMeetingsPanel(_ split: TodayHome.IntakeSplit?) -> some View {
        let now = Date()
        let created = today.createdItems.filter { item in TodayHome.isToday(filename: item.meeting.filename, now: now) }
        // 0.5.337: dismissed rows hold their place as "Dismissed. Undo" for a few seconds; the count already left them out.
        let slots = split.map { TodayHome.suggestionSlots(open: $0.today, dismissals: today.dismissals, now: now) } ?? []
        let collapsed = slots.filter(\.isDismissed).count
        if let split, split.todayCount + created.count + collapsed > 0 {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("From today's meetings").font(COSType.body(17, weight: .semibold)).foregroundStyle(TodayInk.ink)
                        if split.todayCount > 0 { Text("\(split.todayCount)").font(COSType.body(17, weight: .semibold)).foregroundStyle(TodayInk.hot) }
                    }
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text("Moves to Work at midnight").font(COSType.body(12)).foregroundStyle(TodayInk.suggSrc)
                }
                ForEach(created.filter { c in !split.today.contains { $0.id == c.id } }, id: \.id) { item in todaySuggestionRow(item) }
                ForEach(slots, id: \.id) { slot in
                    switch slot {
                    case .open(let item): todaySuggestionRow(item)
                    case .dismissed(let row): todayDismissedRow(row)
                    }
                }
                ForEach(split.todayCards, id: \.id) { card in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(card.text.isEmpty ? card.title : card.text).font(COSType.body(14, weight: .semibold)).foregroundStyle(TodayInk.ink).lineLimit(2)
                        Text("A Work card, from " + (card.meetingRefs.first?.title ?? "a meeting today")).font(COSType.body(12.5)).foregroundStyle(TodayInk.suggSrc)
                        Button("Open card") { openHandoffWork(card.workSourceID) }.buttonStyle(TodayButtonStyle(small: true))
                    }
                    .padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(TodayInk.suggLine).frame(height: 1) }
                }
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
            .background {
                ZStack {
                    TodayInk.suggBg
                    TodayDots()
                    LinearGradient(colors: [TodayInk.cardFadeB, TodayInk.page], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.7))
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TodayInk.suggBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("From today's meetings")
        }
    }

    func todaySuggestionRow(_ item: WorkIntakeItem) -> some View {
        let state = TodayHome.suggestionState(item.id, busy: model.workIntakeBusyIDs, created: today.created, failures: today.failures,
                                              dismissals: today.dismissals)
        let action = TodayHome.suggestionAction(item, cardCreation: model.workIntake.cardCreation)
        let owner = item.ownerIsMiles ? "Yours, from " : ((item.owner.flatMap(TodayHome.guarded)).map { "\($0)'s, from " } ?? "From ")
        let source = item.kind == .link
            ? "Matches the Work card " + (item.pullTitle ?? item.text) + ", from " + item.meeting.title
            : owner + item.meeting.title
        return VStack(alignment: .leading, spacing: 8) {
            Text(item.text).font(COSType.body(14, weight: .semibold)).foregroundStyle(TodayInk.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(source).font(COSType.body(12.5)).foregroundStyle(TodayInk.suggSrc).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                switch state {
                case .creating:
                    ProgressView().controlSize(.small); Text("Creating").font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
                case .dismissing:
                    ProgressView().controlSize(.small); Text("Dismissing").font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
                case .created:
                    Text("Created.").font(COSType.body(12.5)).foregroundStyle(TodayInk.ink)
                    Button("Open card") { todayOpenCard(item.text) }.buttonStyle(TodayLinkStyle(size: 12.5))
                    if today.createdUndo[item.id] != nil, model.workUndoAvailable {
                        Button("Undo") { Task { await today.undoCreate(item, model: model) } }.buttonStyle(TodayLinkStyle(color: TodayInk.sub, size: 12.5))
                            .accessibilityLabel("Undo create task: " + item.text)
                    }
                    if let note = today.createdUndoNote[item.id] {
                        Text(note).font(COSType.body(12.5)).foregroundStyle(TodayInk.hot).lineLimit(2)
                    }
                case .failed(let reason):
                    Text(reason).font(COSType.body(12.5)).foregroundStyle(TodayInk.hot).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { Task { await today.createTask(item, model: model) } }.buttonStyle(TodayLinkStyle(size: 12.5))
                        .disabled(!model.workIntakeBusyIDs.isEmpty)
                    todayDismissButton(item)
                case .ready, .dismissFailed:
                    switch action {
                    case .openCard(let title):
                        Button("Open card") { todayOpenCard(title) }.buttonStyle(TodayButtonStyle(small: true))
                    case .createTask:
                        Button("Create task") { Task { await today.createTask(item, model: model) } }
                            .buttonStyle(TodayButtonStyle(primary: true, small: true))
                            .disabled(!model.workIntakeBusyIDs.isEmpty)
                        Button("Open in Work") { select(.work) }.buttonStyle(TodayLinkStyle(size: 12.5)).padding(.leading, 6)
                    case .unavailable:
                        Button("Open in Work") { select(.work) }.buttonStyle(TodayLinkStyle(size: 12.5))
                    }
                    todayDismissButton(item)
                }
            }
            if case .dismissFailed(let reason) = state {
                Text(reason).font(COSType.body(12.5)).foregroundStyle(TodayInk.hot).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(TodayInk.suggLine).frame(height: 1) }
        // Delete on a row focused from the keyboard (Full Keyboard Access) dismisses it, as the link does.
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.delete, .deleteForward], phases: .down) { _ in
            guard model.workIntakeBusyIDs.isEmpty, !today.created.contains(item.id) else { return .ignored }
            Task { await today.dismiss(item, model: model) }
            return .handled
        }
    }

    /// 0.5.337: the quiet Dismiss beside Create task and Open in Work, a link and never a third filled button.
    func todayDismissButton(_ item: WorkIntakeItem) -> some View {
        Button("Dismiss") { Task { await today.dismiss(item, model: model) } }
            .buttonStyle(TodayLinkStyle(color: TodayInk.sub, size: 12.5))
            .padding(.leading, 6)
            .disabled(!model.workIntakeBusyIDs.isEmpty)
            .help("Not a task: it leaves Today and does not move to Work at midnight")
            .accessibilityLabel(TodayHome.dismissLabel(item))
    }

    /// 0.5.337: a dismissed suggestion's one line, "Dismissed. Undo", for TodayDismissals.undoSeconds, then it leaves.
    func todayDismissedRow(_ row: TodayDismissals.Row) -> some View {
        HStack(spacing: 6) {
            if row.undoing {
                ProgressView().controlSize(.small); Text("Undoing").font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
            } else {
                Text("Dismissed.").font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
                if row.undo != nil, model.workUndoAvailable {
                    Button("Undo") { Task { await today.undoDismiss(row.item, model: model) } }
                        .buttonStyle(TodayLinkStyle(size: 12.5))
                        .accessibilityLabel("Undo dismiss: " + row.item.text)
                }
                if let error = row.undoError {
                    Text(error).font(COSType.body(12.5)).foregroundStyle(TodayInk.hot).lineLimit(2).truncationMode(.tail)
                }
            }
        }
        .padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(TodayInk.suggLine).frame(height: 1) }
        .help(row.item.text)
    }

    // MARK: Story cards

    func todayCards(_ counts: TodayHome.Counts, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 14) { todayCardsTitle; todayCardsStandfirst }
                VStack(alignment: .leading, spacing: 4) { todayCardsTitle; todayCardsStandfirst }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                ForEach(ActivitySection.allCases) { item in todayCard(item, counts: counts, now: now) }
            }
        }
    }

    var todayCardsTitle: some View { Text("Activity").font(COSType.display(26, weight: .medium)).foregroundStyle(TodayInk.ink).accessibilityAddTraits(.isHeader) }
    var todayCardsStandfirst: some View {
        Text("Views into the work your COS already holds.").font(COSType.display(15, italic: true)).foregroundStyle(TodayInk.sub)
    }

    func todayCard(_ item: ActivitySection, counts: TodayHome.Counts, now: Date) -> some View {
        let card = TodayHome.card(item.rawValue, counts, now: now)
        return Button { select(item) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(item.title).font(COSType.body(14, weight: .semibold)).foregroundStyle(TodayInk.ink)
                    Spacer(minLength: 6)
                    if let tag = card.tag { Text(tag).font(COSType.body(12, weight: .semibold)).foregroundStyle(TodayInk.hot) }
                }
                Text(card.story).font(COSType.display(19)).lineSpacing(4).foregroundStyle(TodayInk.ink)
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                if let sub = card.sub {
                    Text(sub).font(COSType.body(13)).foregroundStyle(TodayInk.sub).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if let foot = card.foot { Text(foot).font(COSType.mono(12, weight: .medium)).foregroundStyle(TodayInk.cardFoot) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
            .background {
                ZStack {
                    TodayInk.cardBg
                    TodayDots()
                    LinearGradient(stops: [.init(color: TodayInk.cardFade, location: 0.38), .init(color: TodayInk.cardFadeA, location: 0.72),
                                           .init(color: TodayInk.cardFadeB, location: 1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(card.hot ? TodayInk.hotBorder : TodayInk.panelBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .help(item.summary)
        .accessibilityLabel([item.title, card.tag, card.story, card.sub].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - The command center (⌘K)

/// Miles, 2026-10-31: "this should become kind of a main operation center rather than just as it is today a task creation
/// system." The logic is SetupAssistant.Center (Foundation only, executed in Tests/SetupAssistantChecks.swift); this half reads
/// the app's state into plain values, draws the panel and runs a row. Plan: docs/setup-assistant/PLAN.md.

/// What the window and the panel share without observing each other. Esc reaches the panel's own state through here, as the
/// Settings hub's does (model.settingsHubEscape), and a closed panel keeps unsent words.
@MainActor final class CommandCenterKeys {
    var escape: (() -> Bool)?
    var clearWords: (() -> Void)?
    /// The words typed so far, kept when a click outside closes the panel. Esc clears them, and so does anything that took them.
    var draft = ""
    /// The sessions the word search found, by hit id, so a row opens the hit's own object and a session older than the list opens too.
    /// Written by the panel when the hits arrive; not observed, so it never redraws anything.
    var hitSessions: [String: ClaudeSession] = [:]
    /// The sessions meaning search found, by the row's hit id (0.5.362). Apart from `hitSessions`, so a word search that finishes again never
    /// prunes them, and read second. Written by the panel when rows arrive; not observed.
    var meaningSessions: [String: ClaudeSession] = [:]
    /// The hit ids whose Codex file is compressed. Only the Codex app can open one: the reader reads plain files.
    var meaningCompressed: Set<String> = []
    /// Counts the times the panel opened, so a close that waited on an open can tell the panel it waited on from one opened since.
    var generation = 0
    /// The words the last Search all put in Sessions' box, so opening Sessions later can take them out again.
    var searchAllWords: String?
    /// The next section change came from the panel, which stays open to say something.
    var keepOpen = false
    /// This panel ran a helper command, so model.notice is its result, and a failure was shown in place.
    var ranHelper = false
    var recordFailed = false

    /// A run, a filing or a recording took the words, so none are left to offer again. The draft is emptied directly: a panel that
    /// was closed by a click outside has no `clearWords`, and the next ⌘K would bring the same words back armed.
    func clearDraft() {
        draft = ""
        clearWords?()
    }

    /// A send that may finish long after it started (a run, a filing, a Doctor report that takes up to 90 seconds) empties the box
    /// only if it was accepted and the box still holds what was sent. Words typed since are the person's, and a refused send
    /// keeps its words so they can try again.
    func clearDraft(afterSend sent: String, accepted: Bool) {
        guard SetupAssistant.Center.sentWordsAreUsedUp(sent: sent, draft: draft, accepted: accepted) else { return }
        clearDraft()
    }
}

/// Offscreen fixtures (Tests/CommandCenterRender.swift): the state a person reaches with keys, since nothing is typed there.
struct CommandCenterFixture {
    var recordings: [TodayHome.Recording]? = nil
    var todayStopConfirm: String? = nil
    var words = ""
    var chosen: String? = nil
    var confirming: String? = nil
    var noticeShowing = false
    var recording: SetupAssistant.Center.Recording? = nil
    var result: SetupAssistant.Center.ResultInputs? = nil
    /// What the word search found. Under a fixture no search runs, so this is all there is.
    var found: SetupAssistant.Center.Found? = nil
    /// Meaning search as the settings and the person's choice leave it, and what it found. Under a fixture nothing is asked.
    var meaning: SetupAssistant.Center.Meaning? = nil
    var meaningFound: SetupAssistant.Center.MeaningFound? = nil
    /// The session list answered (nil: as the model has it).
    var sessionsLoaded: Bool? = nil
    var foldedCount: Int? = nil
    var unsentSessionDraft = false
    /// The panel's width, to draw the 320 pt floor in a window that is wider than the app lets it be narrow.
    var panelWidth: CGFloat? = nil
}

/// One word-search hit: the row's plain values, and the session itself so the row opens that object.
struct CommandHit {
    let item: SetupAssistant.Center.Item
    let session: ClaudeSession
}

/// One meaning row: the plain values the engine draws, and the session itself so the row opens that object.
struct CommandMeaningHit {
    let item: SetupAssistant.Center.Item
    let session: ClaudeSession
    let compressed: Bool
}

/// What one meaning search brought back, or why it brought nothing.
struct CommandMeaning {
    var hits: [CommandMeaningHit] = []
    var asked = 0
    var skipped = 0
    var reachedBack: Date?
    var reason: SetupAssistant.Center.MeaningReason?
    var resetsAt: Date?
}

/// What a row does to the panel once it has run.
enum CommandEffect {
    case close, stay
    /// Not acknowledged yet: the one-time recording notice, in place.
    case notice
}

extension ActivityWindow {
    // MARK: Command center: what it reads

    /// The newest this many sessions of each list become rows. The panel lists a handful; the rest are one search away.
    static let commandSessionLimit = 80

    /// The word on a session row, one rule for every row the panel draws (the list, the noun lists, word hits and meaning rows): the helper's
    /// state, except that a session it reads as running that has not moved for hours reads Idle. Not Recent: one long tool call can be running
    /// for real, so it stays in sight and the panel does not say more than it knows. The pet's own state is untouched.
    static func commandStateWord(_ session: ClaudeSession, now: Date) -> String? {
        SetupAssistant.Center.staleRunning(state: session.state, updated: session.updatedDate, now: now) ? "Idle" : commandStateWord(session.state)
    }

    /// The word for a helper state alone. Idle sessions read Recent; a stopped one reads nothing.
    static func commandStateWord(_ state: String) -> String? {
        switch state {
        case "running": return "Running"
        case "waiting": return "Waiting"
        case "error": return "Failed"
        case "stale": return "Stale"
        case "recent": return "Recent"
        default: return nil
        }
    }

    /// Plain values from state COS Control already holds, so it answers with the server down. Setup rows are left out on
    /// purpose: the panel's Fix rows are repairs only, and setup stays with Finish setup and the setup guide.
    func commandSnapshot() -> SetupAssistant.Snapshot {
        let status = model.status
        var s = SetupAssistant.Snapshot()
        s.classicSettings = classicSettings
        s.serverReachable = status.running
        s.runtimeState = status.runtimeState
        s.installed = status.installed
        s.needsFirstRun = status.needsFirstRun
        s.setupProviderInstalled = status.setupProviderInstalled
        s.managedContract = status.managedContract
        s.ownershipVerified = status.ownershipVerified
        s.ownerConflict = status.ownerConflict
        s.transactionPending = status.transactionPending
        s.desiredState = status.desiredState
        s.safeToRestart = status.safeToRestart
        s.activeJobs = status.activeJobs ?? 0
        s.activeTranscriptionSessions = status.activeTranscriptionSessions ?? 0
        s.meetingWorkBlockingRestart = status.meetingWorkBlockingRestart
        s.meetingSyncUnconfirmed = status.meetingSyncUnconfirmed
        s.macRecordingActive = model.macRecordingActive
        s.whisperReady = status.whisperReady
        s.whisperCircuitOpen = status.whisperCircuitOpen
        s.helperBusy = model.busy
        s.checks = model.doctorChecks.map { SetupAssistant.Check(name: $0.name, state: $0.state, detail: $0.detail) }
        var update = SetupAssistant.AppUpdate(currentVersion: ControllerModel.currentVersion, latestVersion: model.appUpdate.latestVersion, available: model.appUpdate.updateAvailable)
        switch model.appUpdateFlow.phase {
        case .failed: update.downloadFailed = true
        case .staging, .applying: update.installing = true
        default: break
        }
        s.appUpdate = update
        s.dictationEnabled = model.dictation.enabled
        s.dropIt = model.status.dropIt.available
        s.accessibilityTrusted = model.petJumpTrusted
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: s.microphoneAllowed = true
        case .denied, .restricted: s.microphoneAllowed = false
        default: s.microphoneAllowed = nil
        }
        s.workRunsOn = TodayHome.workRunsOn(.standard)
        s.unsentSessionDraft = commandFixture?.unsentSessionDraft ?? !model.chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return s
    }

    /// Stop keys on the Mac capture alone, never on recordingCount, which counts glasses meetings. Busy is the one rule the
    /// meeting card uses, so a glasses meeting is never captured twice.
    func commandRecording() -> SetupAssistant.Center.Recording {
        if let forced = commandFixture?.recording { return forced }
        let store = model.macRecording
        var r = SetupAssistant.Center.Recording()
        if #available(macOS 14.2, *) { r.osSupported = true } else { r.osSupported = false }
        r.starting = store.phase == "starting"
        r.stoppable = store.isRecording || r.starting
        r.occupied = store.occupied
        r.busy = MeetingDetectedCard.recordingBusy(macOccupied: store.occupied, macCanStart: store.canStart, liveRecordings: model.recordingCount)
        r.saveLine = !r.stoppable && store.saveLine.headline == MacRecordingSaveStatus.saving ? MacRecordingSaveStatus.saving : nil
        r.glassesLive = TodayHome.nonMacLive(serverLive: model.recordingCount, liveSessionIDs: model.liveTranscriptRows.filter { $0.phase == .live }.map(\.sessionId),
                                             macHeld: store.occupied, captureID: store.manifest?.captureId)
        // Glasses only when every other live recording is known to be on them. A phone, or a recording no row names, is "another recording".
        let others = todayRecordings().filter { !$0.isMac }
        r.knownGlasses = r.glassesLive > 0 && others.count >= r.glassesLive && others.allSatisfy { !$0.isPhone && !$0.isUnknown }
        r.inFlight = today.recordInFlight
        return r
    }

    func commandInputs(frame: TodayHome.Frame, now: Date) -> SetupAssistant.Center.Inputs {
        typealias Item = SetupAssistant.Center.Item
        var inputs = SetupAssistant.Center.Inputs()
        inputs.snapshot = commandSnapshot()
        inputs.live = frame.recordings.compactMap { row in
            guard let recording = row.recording else { return nil }
            return SetupAssistant.Center.LiveRecording(id: recording.sessionId, title: row.title, detail: TodayHome.recordingLine(recording, now: now), isMac: recording.isMac,
                                                       canStop: recording.canStop, stopNote: TodayHome.recordingStopNote(recording))
        }
        let folded = TodayHome.fold(frame.needs, quiet: TodayHome.isQuiet(now: now, enabled: TodayHome.quietHoursOn(.standard)))
        // A question's own words (NeedRow.quote) never reach this panel.
        inputs.waiting = folded.now.map { Item(id: $0.id, title: $0.title, detail: $0.source, openLabel: $0.openLabel ?? "Open", tier: $0.tier, sessionID: $0.session?.id, leavesSession: commandLeaves(need: $0)) }
        inputs.waitingKnown = frame.line != .loading
        inputs.foldedCount = commandFixture?.foldedCount ?? folded.tomorrow.count
        // Today's Running rows too: one whose session has gone quiet for hours is not listed as running in ⌘K.
        let quiet = { (id: String) -> Bool in
            todaySessions().first(where: { ClaudeSession.sameSession($0.id, id) }).map { SetupAssistant.Center.staleRunning(state: $0.state, updated: $0.updatedDate, now: now) } ?? false
        }
        inputs.running = frame.running.filter { row in !(row.id.hasPrefix("session:") && quiet(String(row.id.dropFirst("session:".count)))) }.map { row in
            Item(id: row.id, title: row.title, detail: row.detail, openLabel: row.openLabel, sessionID: row.id.hasPrefix("session:") ? String(row.id.dropFirst("session:".count)) : nil,
                 leavesSession: commandLeaves(action: row.open))
        }
        inputs.runningKnown = frame.counts.sessionsKnown
        // The loaded list and the live rows as one list (0.5.361). With the pet on, `todaySessions()` is the live rows alone, so "recent"
        // had nothing in it; with the pet off it already is the whole list. Bounded to the newest before any row is made.
        func item(_ session: ClaudeSession) -> Item {
            let host = today.hosts[session.id]
            let open = TodayHome.openFor(session, host: host, cursorTrusted: model.petJumpTrusted)
            return Item(id: session.id, title: session.title, detail: TodayHome.platform(session, host: host).badge + (session.workspace.isEmpty ? "" : ", " + session.workspace),
                        openLabel: open.label, sessionID: session.id, state: Self.commandStateWord(session, now: now), date: session.updatedDate, keepWarm: session.isKeepWarm,
                        leavesSession: commandLeaves(session))
        }
        let newest = { (list: [ClaudeSession]) in Array(list.sorted { ($0.updatedDate ?? .distantPast) > ($1.updatedDate ?? .distantPast) }.prefix(Self.commandSessionLimit)) }
        inputs.sessions = SetupAssistant.Center.merged(live: newest(todaySessions()).map(item), listed: model.petEnabled ? newest(model.claudeSessions).map(item) : [])
        inputs.sessionsLoaded = commandFixture?.sessionsLoaded ?? frame.counts.sessionsKnown
        inputs.sessionsLimit = Self.commandSessionLimit
        inputs.now = now
        inputs.found = commandFixture?.found ?? SetupAssistant.Center.Found()
        inputs.meaning = commandMeaning()
        inputs.hiddenSettingsGroups = Set(SettingsHubCatalog.groups.map(\.id).filter { !ControlPanel.hubGroupShown($0, model: model) })
        inputs.meaningFound = commandFixture?.meaningFound ?? SetupAssistant.Center.MeaningFound()
        inputs.sessionsSettingOff = !model.claudeSessionsEnabled
        inputs.recording = commandRecording()
        inputs.startedRunID = today.lastStartedRunID.map { "work:" + $0 }
        return inputs
    }

    func commandResultInputs() -> SetupAssistant.Center.ResultInputs {
        if let forced = commandFixture?.result { return forced }
        var r = SetupAssistant.Center.ResultInputs()
        r.error = model.error
        if commandKeys.recordFailed { r.recordingError = model.macRecording.error ?? "COS could not start recording. Meetings shows why." }
        r.gatheringReport = today.gatheringReport
        r.startingRecording = today.recordInFlight
        r.helperProgress = model.busy ? model.operationProgress : nil
        r.startingRun = today.runBusy
        r.filing = today.captureBusy
        r.runNote = today.runNote
        r.notice = today.notice
        r.platformNotice = model.platformOpening ? nil : model.platformOpenNotice
        r.helperNotice = commandKeys.ranHelper && !model.busy ? model.notice : nil
        return r
    }

    // MARK: Command center: open and close

    func openCommandCenter() {
        // Nothing opens under a task being edited or a naming review: those take the window until they close.
        guard taskDetail == nil, !heldNamingOverlayOpen, workWorkspaceState.startItemID == nil else { return }
        model.refreshPetJumpTrust()
        commandKeys.keepOpen = false
        commandKeys.recordFailed = false
        commandKeys.hitSessions = [:]
        commandKeys.meaningSessions = [:]
        commandKeys.meaningCompressed = []
        commandKeys.generation += 1
        commandOpen = true
        // The list refreshes when the panel opens (0.5.361), not forced: it walks only when the saved list is stale. The tick is unchanged.
        if commandFixture == nil { Task { await model.loadClaudeSessions() } }
        // One read of the decision settings when the panel opens (0.5.362): which model decides, whether a key is saved, and what the server can
        // do. Quiet, so Settings' own line is untouched. Nothing is sent to the server's search without a yes.
        if commandFixture == nil { Task { await model.loadDecisionSettings(quiet: true) } }
        todayLog.info("command center opened")
    }

    func closeCommandCenter() {
        guard commandOpen else { return }
        commandOpen = false
        commandKeys.keepOpen = false
        commandKeys.recordFailed = false
        if commandKeys.ranHelper { model.error = nil }
        commandKeys.ranHelper = false
    }

    /// ⌘K never navigates: it opens over whatever is showing, and a second press closes it.
    func toggleCommandCenter() {
        if commandOpen { closeCommandCenter() } else { openCommandCenter() }
    }

    /// A tab changed under the panel (⌘1 to ⌘9): it closes, unless it asked for the change and has something to say.
    func commandSectionChanged() {
        if commandKeys.keepOpen { commandKeys.keepOpen = false } else { closeCommandCenter() }
    }

    @ViewBuilder
    func commandCenter(frame: TodayHome.Frame, now: Date, windowSize: CGSize, mode: TodayHome.RailMode) -> some View {
        let home = !settingsHubShowing && !showingSettings && section == nil
        let rail = settingsHubShowing ? 0 : TodayHome.railWidth(mode)
        let gutter: CGFloat = home ? TodayHome.padding(windowWidth: windowSize.width) : 16
        let top: CGFloat = home ? 24 : 12
        ZStack(alignment: .topTrailing) {
            // A click outside closes it. Unsent words wait in the draft.
            Color.clear.contentShape(Rectangle()).onTapGesture { closeCommandCenter() }.accessibilityHidden(true)
            CommandCenterPanel(base: commandInputs(frame: frame, now: now), keys: commandKeys, store: model.macRecording, fixture: commandFixture,
                               recording: { commandRecording() }, snapshot: { commandSnapshot() }, resultInputs: { commandResultInputs() },
                               run: { row, listing in commandRun(row, listing) }, submit: { words in todayFileOrDrop(words) },
                               search: { words in try await commandSearchSessions(words) },
                               find: { ask, stage in try await commandFindSessions(ask, stage: stage) },
                               reread: {
                                   await model.loadDecisionSettings(quiet: true)
                                   return model.decisionSettings?.effective["search"]?.rawValue
                               },
                               recordAfterNotice: { commandAcknowledgeAndRecord() }, close: { closeCommandCenter() },
                               maxListHeight: max(160, windowSize.height - top - 44 - 40 - 28))
                .frame(width: commandFixture?.panelWidth ?? min(CommandCenterPanel.width, max(320, windowSize.width - rail - 2 * gutter)))
                .padding(.top, top)
                .padding(.trailing, gutter)
        }
    }

    // MARK: Command center: running a row

    /// Every kind of row. No default, so a new case does not compile until it is dispatched here. Nothing typed reaches any of
    /// these except as the words of a run or a filed task.
    func commandRun(_ row: SetupAssistant.Center.Row, _ listing: SetupAssistant.Center.Listing) -> CommandEffect {
        todayLog.info("command center: \(row.logName, privacy: .public)")
        switch row.kind {
        case .recording(let id):
            todayOpen(.liveView(id))
            return .close
        case .waiting(let id): return commandOpenWaiting(id)
        case .running(let id): return commandOpenRunning(id)
        case .session(let id): return commandOpenSession(id)
        case .hit(let id): return commandOpenHit(id)
        case .place(let place): return commandGo(place)
        case .searchAll: return commandSearchAll(listing.words)
        case .consent(let provider, let choice): return commandChooseMeaning(provider, choice)
        case .settingsGroup(let id): return commandGoSettings(id)
        case .continueIn(let id): return commandContinueIn(id, words: listing.words)
        case .command(let command): return commandRun(command)
        case .action(let action): return commandRun(action, words: listing.words)
        case .ask:
            commandAsk(listing)
            return .stay
        case .file:
            todayFileOrDrop(listing.words)
            return .stay
        case .savedAnswer, .info:
            return .stay
        }
    }

    /// Looked up again at open: a row can be 30 seconds old, and its session can be gone.
    func commandOpenWaiting(_ id: String) -> CommandEffect {
        guard let row = todayFrame(now: Date()).needs.first(where: { $0.id == id }) else {
            today.flash("That is not waiting on you any more.")
            return .stay
        }
        // todayOpenNeed keeps the Cursor fallback.
        todayOpenNeed(row)
        return commandOpenedEffect()
    }

    /// After an open was asked for. The key guard refuses at once, with no open under way, and the person has to read why: the panel stays and
    /// its result line says it (the line reads `platformOpenNotice`). Everything else closes the panel, as before.
    func commandOpenedEffect() -> CommandEffect {
        !model.platformOpening && model.platformOpenFailed && model.platformOpenNotice != nil ? .stay : .close
    }

    func commandOpenRunning(_ id: String) -> CommandEffect {
        guard let row = todayFrame(now: Date()).running.first(where: { $0.id == id }) else {
            today.flash("That is not running any more.")
            return .stay
        }
        todayOpen(row.open)
        return commandOpenedEffect()
    }

    func commandOpenSession(_ id: String) -> CommandEffect {
        guard let session = model.petSession(id: id) ?? model.claudeSessions.first(where: { ClaudeSession.sameSession($0.id, id) }) else {
            today.flash("That session is not open any more.")
            return .stay
        }
        todayOpen(TodayHome.openFor(session, host: today.hosts[session.id], cursorTrusted: model.petJumpTrusted).action)
        return commandOpenedEffect()
    }

    /// Whether opening this session takes the person out of the one open in Sessions, which discards a reply typed and not sent. A platform
    /// open (the app's own window) does not. A session only the server may write opens in Sessions, and so does Cursor without
    /// Accessibility. Mirrors `commandOpenSession`, `commandOpenHit` and `todayOpenNeed`.
    func commandLeaves(_ session: ClaudeSession) -> Bool {
        switch TodayHome.openFor(session, host: today.hosts[session.id], cursorTrusted: model.petJumpTrusted).action {
        case .platform: return session.heldByServer
        default: return true
        }
    }

    /// A running row's own open action: only a platform open that finds its session in the app's lists clears nothing.
    func commandLeaves(action: TodayHome.OpenAction) -> Bool {
        if case .platform(let id) = action, let session = model.petSession(id: id) { return session.heldByServer }
        return true
    }

    /// A waiting row: a session opens as `commandLeaves(_:)` says; a voice, meeting, memory or Work row opens a pane.
    func commandLeaves(need: TodayHome.NeedRow) -> Bool {
        if need.kind == .session, let session = need.session { return commandLeaves(session) }
        return true
    }

    /// A word-search hit opens by its own object: the helper found it by reading this Mac's session files, so it may be older than
    /// the list and the list has no row for it. Opened the way a list row is (the platform, or Sessions' reader), never from a lookup.
    func commandOpenHit(_ id: String) -> CommandEffect {
        // The session a word hit or a meaning row holds, the word hits first. A row's id is the id on screen, which the other list may have adopted.
        let held = commandKeys.hitSessions[id] ?? commandKeys.meaningSessions[id]
            ?? commandKeys.meaningSessions.first(where: { SetupAssistant.Center.sameListed($0.key, id) })?.value
        guard let session = held else {
            today.flash("That session is not open any more.")
            return .stay
        }
        model.platformOpenNotice = nil
        // A compressed Codex session has no file the reader can read, so the Codex app is the one way in. If that fails, the panel says so.
        let compressed = commandKeys.meaningCompressed.contains { SetupAssistant.Center.sameListed($0, id) }
        let way = TodayHome.openFor(session, host: today.hosts[session.id], cursorTrusted: model.petJumpTrusted).action
        if compressed {
            guard case .platform = way else {
                today.flash("That session is compressed, so only the Codex app can open it.")
                return .stay
            }
        }
        switch way {
        case .platform:
            model.openSessionInPlatform(session)
            Task { try? await Task.sleep(nanoseconds: 10_000_000_000); if !model.platformOpening { model.platformOpenNotice = nil } }
            // A refusal (the key guard) answers at once with no open under way. The panel stays and says it in its own result line.
            guard model.platformOpening else { return .stay }
            // The app is being asked. The panel stays until it answers: a failure's words land in the panel's result line, where the person
            // is looking (Today and a matching list row show them only behind the panel). A clean open closes it and takes the words with it
            // (a good Codex open sets a notice too, so the failure flag says, not the notice). A panel closed and opened again meanwhile is
            // the person's new one, and is left alone.
            let generation = commandKeys.generation
            Task {
                var waited = 0
                while model.platformOpening, waited < 300 { try? await Task.sleep(nanoseconds: 100_000_000); waited += 1 }
                if model.platformOpenFailed, compressed, commandKeys.generation == generation { today.flash("That session is compressed, so only the Codex app can open it.") }
                guard !model.platformOpenFailed, commandKeys.generation == generation else { return }
                commandKeys.draft = ""
                closeCommandCenter()
            }
            return .stay
        default:
            select(.sessions)
            sessionsPane = .sessions
            selectedSessionID = session.id
            model.openClaudeSession(session)
        }
        return .close
    }

    /// A failed word search, as the phase the panel draws and a fixed word for the log. A timeout is the search having run for its whole time.
    static func searchFailure(_ error: Error) -> (kind: String, phase: SetupAssistant.Center.SearchPhase) {
        guard let failure = error as? HelperClientError else { return ("failed other", .failed) }
        switch failure {
        case .timedOut: return ("timed out", .timedOut)
        case .commandFailed: return ("failed command", .failed)
        case .invalidResponse: return ("failed response", .failed)
        case .helperMissing: return ("failed helper missing", .failed)
        case .outputLimitExceeded, .progressLimitExceeded, .streamDidNotClose: return ("failed output", .failed)
        }
    }

    /// The person's answer to the question before meaning search sends anything: on for this model, or never. Stored per model. The panel stays
    /// open with its words, and the search starts on its own when the answer is yes.
    func commandChooseMeaning(_ provider: SetupAssistant.Center.MeaningProvider, _ choice: SetupAssistant.Center.MeaningChoice) -> CommandEffect {
        TodayHome.setMeaningChoice(choice.rawValue, provider: provider.rawValue, .standard)
        todayLog.info("command center: meaning choice \(choice.rawValue, privacy: .public)")
        return .stay
    }

    /// Meaning search as Settings > Decision models and the person's choice leave it. Plain values; the engine decides what they allow.
    func commandMeaning() -> SetupAssistant.Center.Meaning {
        if let forced = commandFixture?.meaning { return forced }
        var m = SetupAssistant.Center.Meaning()
        guard let settings = model.decisionSettings else { return m }
        m.capable = settings.canFindSessions
        if let decides = settings.effective["search"] {
            m.provider = SetupAssistant.Center.MeaningProvider(rawValue: decides.rawValue)
            m.keyed = settings.configured[decides.rawValue] == true
        }
        m.choices = TodayHome.meaningChoices(.standard).compactMapValues(SetupAssistant.Center.MeaningChoice.init(rawValue:))
        return m
    }

    /// Meaning search: the COS server reads this Mac's sessions and asks the model the person said yes to. The words go to the helper's stdin
    /// with the model they agreed to and a stage (the second named exception to hard rule 2). A session the helper brings back is passed through
    /// `ClaudeSession.listed`, as a word hit is, so a Work run or a scheduled job the COS server still holds is marked and never opened by a second
    /// writer. Failures are answers with a reason; only a cancelled search throws.
    func commandFindSessions(_ ask: SetupAssistant.Center.MeaningAsk, stage: SetupAssistant.Center.MeaningStage) async throws -> CommandMeaning {
        typealias C = SetupAssistant.Center
        let body: [String: JSONValue] = ["query": .string(ask.words), "consentedProvider": .string(ask.provider.rawValue), "stage": .string(stage.rawValue)]
        guard let data = try? JSONEncoder().encode(JSONValue.object(body)) else { return CommandMeaning(reason: .failed) }
        let response: HelperResponse
        do {
            response = try await model.runHelper(["agent-sessions-find"], timeout: 8, stdinData: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch HelperClientError.timedOut {
            return CommandMeaning(reason: .timedOut)
        } catch {
            return CommandMeaning(reason: .failed)
        }
        let details = response.details
        var out = CommandMeaning()
        out.resetsAt = details["resetsAt"]?.string.flatMap(ClaudeSession.parseStamp)
        guard details["available"]?.bool == true else {
            out.reason = C.MeaningReason(wire: details["reason"]?.string)
            return out
        }
        out.asked = Int(details["asked"]?.double ?? 0)
        out.skipped = Int(details["skipped"]?.double ?? 0)
        out.reachedBack = details["reachedBack"]?.string.flatMap(ClaudeSession.parseStamp)
        var seen: [String] = []
        let workIDs = model.workSessionIDs, runningIDs = model.runningWorkSessionIDs, loaded = model.claudeSessions
        for row in details["rows"]?.array ?? [] {
            guard let hit = ClaudeSession(row), let fields = row.object else { continue }
            let session = ClaudeSession.listed(hit: hit, loaded: loaded, workSessionIDs: workIDs, runningWorkSessionIDs: runningIDs)
            guard !seen.contains(where: { C.sameListed($0, session.id) }) else { continue }
            seen.append(session.id)
            let compressed = fields["compressed"]?.bool == true
            let host = today.hosts[session.id]
            let open = TodayHome.openFor(session, host: host, cursorTrusted: model.petJumpTrusted)
            let item = C.Item(id: session.id, title: session.title,
                              detail: TodayHome.platform(session, host: host).badge + (session.workspace.isEmpty ? "" : ", " + session.workspace),
                              openLabel: open.label, sessionID: session.id, state: Self.commandStateWord(session, now: Date()), date: session.updatedDate,
                              keepWarm: session.isKeepWarm, match: fields["judgedText"]?.string,
                              strength: C.Strength(wire: fields["strength"]?.string), probability: fields["probability"]?.double,
                              canContinue: !compressed && commandCanContinue(session), leavesSession: compressed ? false : commandLeaves(session))
            out.hits.append(CommandMeaningHit(item: item, session: session, compressed: compressed))
        }
        return out
    }

    /// Sessions with the words in its own search box, for anything older than the local search reaches. The Sessions tab runs its own
    /// search from there, as if the person had typed it.
    func commandSearchAll(_ words: String) -> CommandEffect {
        select(.sessions)
        sessionsPane = .sessions
        model.sessionQuery = String(words.prefix(200))
        commandKeys.searchAllWords = model.sessionQuery
        model.scheduleSessionSearch()
        return .close
    }

    /// The local word search: this Mac's own session files, no server and no OpenAI. The words go to the helper's stdin, never an
    /// argument, and killing the run (a new keystroke cancels this task) stops the helper process. Each hit keeps its own session, so
    /// the row opens that object. Share with the Sessions tab: the helper verb and the decoder, never its state.
    func commandSearchSessions(_ words: String) async throws -> [CommandHit] {
        let response = try await model.runHelper(["claude-sessions-search", "--local", "--limit", "8"], timeout: 8, stdinData: Data(String(words.prefix(200)).utf8))
        var seen: [String] = []
        let workIDs = model.workSessionIDs, runningIDs = model.runningWorkSessionIDs, loaded = model.claudeSessions
        return (response.details["hits"]?.array ?? []).compactMap(SessionSearchHit.init).compactMap { hit in
            // The loaded row when the list has the session, else marked as Work or running Work: a hit alone knows neither (0.5.250's rule).
            let session = ClaudeSession.listed(hit: hit.session, loaded: loaded, workSessionIDs: workIDs, runningWorkSessionIDs: runningIDs)
            guard !seen.contains(where: { SetupAssistant.Center.sameListed($0, session.id) }) else { return nil }
            seen.append(session.id)
            let host = today.hosts[session.id]
            let open = TodayHome.openFor(session, host: host, cursorTrusted: model.petJumpTrusted)
            let item = SetupAssistant.Center.Item(id: session.id, title: session.title,
                                                  detail: TodayHome.platform(session, host: host).badge + (session.workspace.isEmpty ? "" : ", " + session.workspace),
                                                  openLabel: open.label, sessionID: session.id, state: Self.commandStateWord(session, now: Date()), date: session.updatedDate,
                                                  keepWarm: session.isKeepWarm, match: hit.snippet, leavesSession: commandLeaves(session))
            return CommandHit(item: item, session: session)
        }
    }

    /// Work's own scope click, from ⌘K: a clean list at that scope. Choosing only the scope left an open card open, a domain board
    /// filtered and a search typed, so "completed" stayed on the card and "all work" stayed filtered. These are the fields Work's own
    /// sidebar and its count links reset (WorkWorkspaceView.sidebar, openScope, returnToList).
    func commandOpenWork(scope: WorkWorkspaceScope) {
        select(.work)
        workWorkspaceState.query = ""
        workWorkspaceState.domain = nil
        workWorkspaceState.selectedID = nil
        handoffStore.selectedWorkID = nil
        workWorkspaceState.meetingPicker = false
        workWorkspaceState.linkTarget = nil
        reviewStore.selectedMeeting = nil
        workWorkspaceState.focusOverride = false
        // Last: its observer closes Intake, Waiting on and a Start work overlay.
        workWorkspaceState.scope = scope
    }

    /// Every place. No default, so a new Place does not compile until it is dispatched here. `select` first, because it closes whatever
    /// detail was open and never resets a pane's own tab: Sessions would otherwise land on Usage, and Archive would stay empty (only a
    /// tab change loads its days). The one arrival that is not a tab is Today, which is the home.
    func commandGo(_ place: SetupAssistant.Center.Place) -> CommandEffect {
        switch place {
        case .today: goHome()
        case .messages: select(.messages)
        case .threads: select(.threads)
        case .messagesRecent:
            select(.messages)
            messagesSubview = .recent
        case .messagesArchive:
            select(.messages)
            messagesSubview = .archive
            if model.archiveDays.isEmpty { Task { await model.loadArchiveDays() } }
        case .speakersMeetings:
            select(.speakers)
            speakerSubview = .meetings
        case .speakersSamples:
            select(.speakers)
            speakerSubview = .samples
        case .speakersVoices:
            select(.speakers)
            speakerSubview = .voices
        case .sessionsUsage:
            select(.sessions)
            sessionsPane = .usage
        case .sessionsCost:
            select(.sessions)
            sessionsPane = .cost
        case .workAll: commandOpenWork(scope: .all)
        case .workNeeds: commandOpenWork(scope: .attention)
        case .workProgress: commandOpenWork(scope: .progress)
        case .workCompleted: commandOpenWork(scope: .completed)
        case .dictationHistory:
            select(.dictation)
            model.openDictationHistory()
        case .dictationDictionary:
            select(.dictation)
            model.openDictionary()
        case .dictationSettings:
            select(.dictation)
            model.openDictationSettings()
        case .memoriesRecent: commandOpenMemories("recent", native: .recentLearning)
        // The page has an Applied view the fallback pane does not: the pane opens on Recent learning, the nearest.
        case .memoriesApplied: commandOpenMemories("applied", native: .recentLearning)
        case .memoriesAll: commandOpenMemories("memories", native: .allMemories)
        case .memoriesReview: commandOpenMemories("review", native: .toReview)
        case .memoriesKnowledge: commandOpenMemories("knowledge", native: .knowledge)
        case .workLayoutReview: commandOpenWorkLayout(.review)
        case .workLayoutBoard: commandOpenWorkLayout(.board)
        case .workLayoutFocus: commandOpenWorkLayout(.focus)
        }
        return .close
    }

    /// The Memories page on one of its own views. `select` clears the view, so it is set after, and the request count tells a page that is
    /// already open to move. The fallback pane (no page bundle) follows with its own tab.
    fileprivate func commandOpenMemories(_ view: String, native: MemoriesSubview) {
        select(.memories)
        memoriesSubview = native
        memoriesOpenView = view
        memoriesViewRequest += 1
        Task { await loadMemoriesSubview(native) }
    }

    /// Work on one of its three layouts. The layout is Work's own saved choice (`cos.workLayout`), so the board follows it.
    func commandOpenWorkLayout(_ layout: WorkLayout) {
        select(.work)
        WorkLayout.choose(layout)
    }

    /// Whether the session's composer would be there and would take a message: not a Work run or a job the COS server holds, a provider the
    /// server publishes with Continue on, and no key lane that refuses it. Read where a row is made and again at the click.
    /// 0.5.389 (D4): a turn-end ask's reply choices on Today. A choice opens the session in Sessions' reader with the
    /// attributed reply in its composer, unsent (the Command-K "continue in" route); nothing is sent from Today.
    @ViewBuilder
    func todayTurnEndChoices(_ session: ClaudeSession, ask: TodayHome.TurnEndAsk) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ForEach(ask.choices, id: \.self) { choice in
                    Button(choice) { todayReplyInControl(session, words: TodayHome.turnEndReply(choice: choice), askID: ask.id) }
                        .buttonStyle(TodayButtonStyle(primary: true))
                }
                // The prefix in place, the person's own words after it.
                Button(TodayHome.turnEndOtherLabel) { todayReplyInControl(session, words: TodayHome.turnEndPrefix, askID: ask.id) }
                    .buttonStyle(TodayButtonStyle())
            }
            Text(TodayHome.turnEndTodayLine)
                .font(COSType.body(12)).foregroundStyle(TodayInk.sub).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Opens the session in Sessions' reader and places `words` in its composer, unsent. Never over another session's
    /// unsent reply (opening clears the composer), and only for a session whose composer can take a message.
    func todayReplyInControl(_ session: ClaudeSession, words: String, askID: String? = nil) {
        guard commandCanContinue(session) else {
            today.flash("That session cannot take a message from here now. Answer it in its app.")
            return
        }
        if let open = model.openClaudeRow, !ClaudeSession.sameSession(open.id, session.id),
           !model.chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            today.flash("Another session has an unsent reply. Send or clear it first.")
            return
        }
        select(.sessions)
        sessionsPane = .sessions
        selectedSessionID = session.id
        model.openClaudeSession(session)
        if words.hasPrefix(TodayHome.turnEndPrefix) { model.prefillTurnEndAnswer(words, askID: askID) } else { model.prefillChat(words) }
    }

    func commandCanContinue(_ session: ClaudeSession) -> Bool {
        model.canMessagePetSession(session) && KeyLanes.refusal(sessionID: session.sessionId) == nil
    }

    /// "Continue in this session": opens the match in Sessions' reader and places the typed words in its composer, unsent. Nothing is
    /// sent. The words go in after the open, because opening a session clears the composer. The person's own unsent reply asked first
    /// (the row's confirm). Not offered, and not run, for a session whose composer is absent or gated, nor for a compressed Codex file.
    func commandContinueIn(_ id: String, words: String) -> CommandEffect {
        let held = commandKeys.meaningSessions[id]
            ?? commandKeys.meaningSessions.first(where: { SetupAssistant.Center.sameListed($0.key, id) })?.value
        guard let session = held, !commandKeys.meaningCompressed.contains(where: { SetupAssistant.Center.sameListed($0, id) }) else {
            today.flash("That session is not open any more.")
            return .stay
        }
        guard commandCanContinue(session) else {
            today.flash("That session cannot take a message from here now. Open it instead.")
            return .stay
        }
        select(.sessions)
        sessionsPane = .sessions
        selectedSessionID = session.id
        model.openClaudeSession(session)
        model.prefillChat(words)
        return .close
    }

    /// A Settings hub group, by a catalog id the engine's closed table holds. Nothing under the classic Settings, which has no hub to land in.
    func commandGoSettings(_ id: String) -> CommandEffect {
        guard !classicSettings, SettingsHubCatalog.group(id) != nil else { return .stay }
        commandOpenSettings("hub." + id)
        return .close
    }

    func commandRun(_ command: SetupAssistant.Center.Command) -> CommandEffect {
        switch command {
        case .startRecording: return commandStartRecording()
        case .stopRecording:
            commandStopRecording()
            return .stay
        case .openSessions:
            // `select` never resets the tab, so Open Sessions would otherwise land on Usage when that was the last one showing.
            select(.sessions)
            sessionsPane = .sessions
            // Search all put its words in Sessions' box for that one search. Opening Sessions on its own does not keep them there.
            if let said = commandKeys.searchAllWords, model.sessionQuery == said { model.sessionQuery = ""; model.scheduleSessionSearch() }
            commandKeys.searchAllWords = nil
        case .openMeetings: select(.meetings)
        case .openWork: select(.work)
        case .openSpeakers: select(.speakers)
        case .openDictation: select(.dictation)
        case .openMemories: select(.memories)
        case .openSettings: openActivitySettings()
        case .runDoctor: return commandRun(.runDoctor, words: "")
        }
        return .close
    }

    func commandRun(_ action: SetupAssistant.Action, words: String) -> CommandEffect {
        switch action {
        case .runDoctor, .copyReport, .setUp, .startServer, .restartServer, .repairRuntime, .repairWhisper, .updateServer:
            guard let command = action.helperCommand else { return .stay }
            commandKeys.ranHelper = true
            model.perform(command)
            return .stay
        case .retryAppUpdate:
            model.installAppUpdate()
            return .stay
        case .resetAccessibility:
            model.resetAccessibilityAndAddAgain()
            return .stay
        case .troubleshoot:
            commandTroubleshoot(words)
            return .stay
        case .openUnstuck:
            NSWorkspace.shared.open(CommandCenterPanel.unstuckURL)
        case .openSetupGuide:
            model.showSetupGuide?()
        case .openPermissions:
            if classicSettings { model.permissionGuide.openInPanel() } else { commandOpenSettings("hub.privacy.permissions") }
        case .openSettings:
            openActivitySettings()
        case .openDictationSettings:
            // The hub's Dictation group has the switch, the shortcuts and the engine. The classic Settings has its own pane.
            if classicSettings { model.openDictationSettingsInActivity() } else { commandOpenSettings("hub.dictation.dictation") }
        case .openMicrophoneSettings:
            model.dictation.openMicrophoneSettings()
        case .openTailscale:
            if !GlassesWindowHolder.openTailscaleApp() { _ = model.providerGuide.openURL(GlassesRules.tailscaleDownload) }
        case .openTranscriptionSettings:
            commandOpenSettings("transcription")
        case .openMeetings:
            select(.meetings)
        case .openSpeakers:
            select(.speakers)
        }
        return .close
    }

    /// Settings over the tab that is showing, landing on a group. The classic Settings has no route for these and opens as it is.
    func commandOpenSettings(_ target: String) {
        if !classicSettings { model.settingsHubTarget = target }
        openActivitySettings()
    }

    // MARK: Command center: recording

    /// The Mac capture only. A glasses meeting stops on the glasses. Both Stops reach here after their confirm.
    func commandStopRecording() {
        Task { await model.macRecording.stop() }
    }

    /// The one-time notice first, in the panel. Then the store's one way to start.
    func commandStartRecording() -> CommandEffect {
        guard MacRecordingNotice.step(acknowledged: model.macRecording.noticeAcknowledged) == .start else { return .notice }
        commandRecordNow()
        return .stay
    }

    /// Only the notice card's Record comes here.
    func commandAcknowledgeAndRecord() {
        model.macRecording.acknowledgeNotice()
        commandRecordNow()
    }

    /// All Mac audio with the automatic title, never the words in the box. Busy is checked again here, because a glasses meeting
    /// can start between the row and the click. A refused System Audio prompt still records, as it does from Meetings.
    func commandRecordNow() {
        let store = model.macRecording
        guard !today.recordInFlight, SetupAssistant.Center.recordingHold(commandRecording(), commandSnapshot()) == nil else { return }
        today.recordInFlight = true
        commandKeys.recordFailed = false
        // The start is under way: "record" must not come back armed once it has saved.
        commandKeys.clearDraft()
        let title = MacRecordingNotice.title(typed: "", meetingApp: MeetingDetectorStore.shared.current?.app.title, at: Date())
        Task {
            let id = await store.record(title: title, sourceID: MacAudioSource.allMacAudioID, bridge: model.macRecordingBridge)
            today.recordInFlight = false
            if id == nil {
                // The person asked to record: a failure must be seen. As the meeting card does, Meetings opens on the panel
                // that says why, and the result line says it here too.
                todayLog.info("command center: the recording did not start")
                commandKeys.recordFailed = true
                commandKeys.keepOpen = true
                select(.meetings)
            } else {
                today.flash(MacRecordingNotice.reminder)
            }
        }
    }

    // MARK: Command center: asking

    /// One Work run with the saved answer, a short snapshot and the same rules as troubleshoot. No Doctor.
    func commandAsk(_ listing: SetupAssistant.Center.Listing) {
        let id = UUID().uuidString.lowercased()
        guard let run = SetupAssistant.Center.askRun(question: listing.words, entry: listing.entry, commandSnapshot(), id: id, asked: TodayHome.headerDate(Date())) else {
            today.runNote = SetupAssistant.Center.askHeld(commandSnapshot())
            return
        }
        commandStartRun(run, sent: listing.words)
    }

    /// The gate and the run guard first, then one at a time, then Doctor, then the run: Doctor spends a real question, so a run
    /// that could not start never gets that far.
    func commandTroubleshoot(_ words: String) {
        guard !today.gatheringReport, !today.runBusy, SetupAssistant.gate(.troubleshoot, commandSnapshot()) == .ready else { return }
        let id = UUID().uuidString.lowercased()
        if let refusal = today.runRefusal(target: SetupAssistant.targetPrefix + id, handoff: handoffStore) {
            today.runNote = refusal
            todayLog.info("command center: troubleshoot refused before Doctor")
            return
        }
        today.gatheringReport = true
        Task {
            // Not model.perform("report"): that copies the report to the clipboard.
            let report = try? await model.runHelper(["report", "--current-version", ControllerModel.currentVersion, "--current-build", String(ControllerModel.currentBuild)],
                                                    timeout: 90).details["report"]?.string
            today.gatheringReport = false
            guard let run = SetupAssistant.troubleshoot(question: words, commandSnapshot(), report: report, id: id, asked: TodayHome.headerDate(Date())) else {
                today.runNote = "The COS server stopped answering, so nothing started."
                return
            }
            commandStartRun(run, sent: words)
        }
    }

    /// Through the Today cap and breaker, as Prep me and Return are.
    func commandStartRun(_ run: SetupAssistant.Troubleshoot, sent: String) {
        Task {
            let accepted = await today.startRun(target: run.target, title: run.title, prompt: run.prompt, context: run.context, handoff: handoffStore)
            commandKeys.clearDraft(afterSend: sent, accepted: accepted)
        }
    }
}

// MARK: - Drop it (0.5.371)

extension ActivityWindow {
    /// The pinned row's opener: Messages' other details close, and the chat's own flag opens (ControllerModel.openDropItChat).
    func openDropItChat() {
        selectedTurnID = nil
        selectedArchiveDate = nil
        selectedArchiveChat = nil
        dropItCameBack = nil
        wireDropItComposer()
        model.openDropItChat()
    }

    /// From the strip a deep link left: Messages, on the chat.
    func dropItBackToChat() {
        dropItCameBack = nil
        select(.messages)
        messagesSubview = .recent
        openDropItChat()
    }

    /// A question routed to COS runs as the existing Ask job: a Today Work run with the words (its guard, its switch, its model
    /// pick). Its clientJobId comes back to link the drop, or nil when it did not start.
    var dropItAskRun: @MainActor (String, String, [String]) async -> String? {
        { [today, handoffStore] dropId, prompt, files in
            let accepted = await today.startRun(target: "drop:ask:" + dropId, title: String(prompt.prefix(60)), prompt: prompt,
                                                context: "Asked in the COS chat on \(TodayHome.headerDate(Date())).", handoff: handoffStore, attachmentIds: files)
            return accepted ? today.lastStartedRunID : nil
        }
    }

    /// 0.5.371 option A: the composer's Ask, the same Today Work run as a drop routed to a question, with the uploaded files.
    /// A refusal is the run guard's own line (Work busy, the switch, the breaker, no model).
    var dropItAskJob: @MainActor (String, String, [String], String?, String?) async -> DropItStore.AskStart {
        { [today, handoffStore, model] target, prompt, files, session, digest in
            if handoffStore.models.isEmpty { await handoffStore.refresh() }
            let menu = MessageReply.menu(handoffStore.models.map { ($0.id, $0.available, $0.resolvedModel) })
            let picked = UserDefaults.standard.string(forKey: DropIt.modelKey).flatMap { $0.isEmpty ? nil : $0 }
            let chosen = MessageReply.model(picked: picked, menu: menu)
            let effort = UserDefaults.standard.string(forKey: DropIt.effortKey).flatMap { $0.isEmpty ? nil : $0 }
            let accepted = await today.startRun(target: target, title: String(prompt.prefix(60)), prompt: prompt,
                                                context: "Asked in the COS chat on \(TodayHome.headerDate(Date())).", handoff: handoffStore, attachmentIds: files,
                                                threadSessionID: session, threadDigest: digest, cosThread: model.status.dropIt.threadOnlyAsk, modelID: chosen, effort: effort)
            guard accepted, let id = today.lastStartedRunID else { return .refused(today.runNote ?? DropIt.askHeldLine) }
            return .started(id)
        }
    }

    /// The receipts behind this Mac's Asks, read again from the server.
    var dropItAskState: @MainActor ([String]) async -> [String: DropIt.AskState] {
        { [handoffStore] ids in
            await handoffStore.refreshReceipts()
            var out: [String: DropIt.AskState] = [:]
            for receipt in handoffStore.receipts where ids.contains(receipt.id) {
                out[receipt.id] = DropIt.AskState(status: receipt.status, answer: receipt.result, number: receipt.messageNumber,
                                                  session: receipt.conversationID)
            }
            return out
        }
    }

    /// Reply in the message reader (D4): the same Today Work run as the COS chat's Ask, with the reply's model and effort as
    /// picked in the block (read when it is sent), and the turn's session. A refusal is the run guard's own line.
    var messageReplyAskJob: @MainActor (String, String, [String], String?, String?) async -> DropItStore.AskStart {
        { [today, handoffStore] target, prompt, files, session, _ in
            let defaults = UserDefaults.standard
            if handoffStore.models.isEmpty { await handoffStore.refresh() }
            // The model the block shows: the pick while it is on the web's menu, else Sonnet (MessageReply.model).
            let menu = MessageReply.menu(handoffStore.models.map { ($0.id, $0.available, $0.resolvedModel) })
            let model = MessageReply.model(picked: defaults.string(forKey: MessageReply.modelKey).flatMap { $0.isEmpty ? nil : $0 }, menu: menu)
            let effort = defaults.string(forKey: MessageReply.effortKey).flatMap { $0.isEmpty ? nil : $0 }
            let accepted = await today.startRun(target: target, title: String(prompt.prefix(60)), prompt: prompt,
                                                context: "Replied in Messages on \(TodayHome.headerDate(Date())).", handoff: handoffStore,
                                                attachmentIds: files, threadSessionID: session, modelID: model, effort: effort)
            guard accepted, let id = today.lastStartedRunID else { return .refused(today.runNote ?? DropIt.askHeldLine) }
            return .started(id)
        }
    }

    /// The reply store's run, read-back and file rules, wired when the reader shows a turn (the COS chat's are its own).
    func wireMessageReply() {
        model.messageReply.askJob = messageReplyAskJob
        model.messageReply.askState = dropItAskState
        model.messageReply.dropTakes = model.status.dropIt.attachments
        model.messageReply.isSecret = { WorkCardFiles.looksSecret(name: $0) }
    }

    /// Everything the composer needs from the window: the Ask run, its read-back, the server's drop file limit and the
    /// card files' secret rule. Set by each opener, as askRun is.
    func wireDropItComposer() {
        model.dropIt.askRun = dropItAskRun
        model.dropIt.askJob = dropItAskJob
        model.dropIt.askState = dropItAskState
        // 0.5.374: the COS thread, only on a server that has it (6.99.16); an older one starts every Ask fresh, as before.
        model.dropIt.threadOn = { [model] in model.status.dropIt.threaded }
        model.dropIt.historyOn = { [model] in model.status.dropIt.hasHistory }
        model.dropIt.timelineOn = { [model] in model.status.dropIt.hasTimeline }
        model.dropIt.threadOnlyOn = { [model] in model.status.dropIt.threadOnlyAsk }
        model.dropIt.retryOptions = { [today, handoffStore] in
            let menu = MessageReply.menu(handoffStore.models.map { ($0.id, $0.available, $0.resolvedModel) })
            let chosen = MessageReply.model(picked: UserDefaults.standard.string(forKey: DropIt.modelKey), menu: menu)
            let provider = chosen.flatMap { id in handoffStore.models.first { $0.id == id }?.provider }
            let effort = UserDefaults.standard.string(forKey: DropIt.effortKey).flatMap { picked in
                provider.flatMap { MessageReply.effortOffered(picked, provider: $0, efforts: handoffStore.efforts) ? picked : nil }
            }
            return (chosen, effort, today.runRefusal(target: "cos:ask:retry", handoff: handoffStore))
        }
        model.dropIt.retryBegin = { [today, handoffStore] in
            if today.runBusy { return "A run is starting." }
            if let refusal = TodayRunGuard.preflight(busy: handoffStore.busy || handoffStore.quietSend, holds: false) { return refusal }
            today.runBusy = true
            return nil
        }
        model.dropIt.retryFinished = { [today] details in
            TodayRunGuard(defaults: .standard).accountRetry(details, now: Date())
            today.runBusy = false
        }
        model.dropIt.dropTakes = model.status.dropIt.attachments
        model.dropIt.isSecret = { WorkCardFiles.looksSecret(name: $0) }
    }

    /// Mac dictation for the composer, and what Move offers.
    var dropItHooks: DropItComposerHooks {
        let model = self.model
        return DropItComposerHooks(
            dictationOn: model.dictation.enabled,
            dictate: { if model.dictation.phase == "Listening" { model.dictation.stop() } else { model.dictation.start() } },
            domains: { model.domainOptions.map { ($0.name, $0.label) } },
            threads: { model.threadRecords.filter { !$0.isResolved }.map { ($0.id, $0.title) } },
            loadMoveOptions: {
                await model.loadDomains()
                if model.threadRecords.isEmpty { await model.loadContextRecords(kind: "thread") }
            },
            planForWork: workConnectionsEnabled && !isolatedWorkPreview ? { words in
                askWorkPlanRequest = AskWorkPlan.Request(question: words)
            } : nil,
            askModels: { [handoffStore] in MessageReply.menu(handoffStore.models.map { ($0.id, $0.available, $0.resolvedModel) }) },
            askEfforts: { [handoffStore] id in
                guard let provider = handoffStore.models.first(where: { $0.id == id })?.provider else { return [] }
                return MessageReply.effortChoices(provider: provider, efforts: handoffStore.efforts)
            },
            loadAskModels: { [handoffStore] in if handoffStore.models.isEmpty { await handoffStore.refresh() } },
            cardTitle: { item in DropIt.cardTitle(item) { provider, id in dropItSessionName(provider: provider, id: id) } },
            openRoute: { route in await dropItOpenRoute(route) },
            selfAPI: { model.status.apiURL })
    }

    /// 0.5.403 (Miles 2026-11-17 08:29, "a link to the live call"): a route link tapped in a COS answer (DropItThread's openURL;
    /// it never reaches the system opener). Live view off in Settings: say so, open nothing. Otherwise ONE fresh read of the
    /// live list, because the chat does not keep it fresh (it polls only while a Meetings view is on screen), so the list on
    /// hand cannot decide "not live". Live: Meetings on that meeting (todayOpen switches section first, then opens) with the
    /// "Opened from your COS chat." way back, and no line. Not live or not found, or the read failed: the line says which.
    /// 0.5.402 (Codex 12:17): the read takes up to 10 s. After it, only the newest tap acts, and only while he is still in
    /// the COS chat with Settings closed; otherwise nil (nothing opens, the chat's line is left alone).
    func dropItOpenRoute(_ route: ControlRoute) async -> String? {
        switch route {
        case .liveMeeting(let id):
            guard model.liveTranscriptEnabled else { return DropIt.routeLiveOffLine }
            dropItRouteRequest += 1
            let request = dropItRouteRequest
            await model.pollLiveTranscriptOnce()
            guard request == dropItRouteRequest, section == .messages, model.dropItChatRouteActive, !showingSettings else { return nil }
            guard model.liveTranscriptEnabled else { return DropIt.routeLiveOffLine }
            guard model.liveTranscriptReason == nil else { return DropIt.routeUncheckedLine }
            guard model.liveTranscriptRows.contains(where: { $0.sessionId == id && $0.phase == .live }) else { return DropIt.routeNotLiveLine }
            model.dropIt.line = nil
            todayOpen(.liveView(id))
            dropItCameBack = DropIt.cameBack
            return nil
        }
    }

    /// An open action on a chat item: Work with the card selected, the session, Threads, Memories To review, or Messages. Each
    /// leaves "Back to the chat" on the pane it opened.
    func openMeetingPrep(title: String, startsAt: String?, draftID: String? = nil) {
        guard !isolatedWorkPreview else { return }
        select(.messages)
        guard section == .messages else { return }
        openDropItChat()
        if !model.meetingPrep.isOpen {
            model.meetingPrep.launch = draftID.map { .init(id: $0, title: title, startsAt: startsAt) } ?? .init(title: title, startsAt: startsAt)
        }
    }

    private func closeMeetingPrepRoute() {
        guard model.meetingPrep.isOpen || model.meetingPrep.launch != nil else { return }
        if let ordinary = model.meetingPrep.close() { model.dropIt.composerDraft = ordinary.text }
    }

    func dropItOpen(_ item: DropIt.Item, _ action: DropIt.Action) {
        if let prep = action.prep { openMeetingPrep(title: prep.title, startsAt: prep.startsAt); return }
        if action.id == "prep" { openMeetingPrep(title: item.title ?? "Meeting prep", startsAt: nil); return }
        if action.id == "open_result" { dropItOpenResult(item); return }
        dropItFollow(action.id, link: DropIt.link(for: action, in: item))
    }

    /// 0.5.401 (Miles 2026-11-16 14:49): Open result opens the session that replied, not the Sessions list. Before this build the
    /// button did nothing on the Mac (dropItFollow had no case for it). The session comes from DropIt.resultSession, never a guess;
    /// without one it is today's tap (the list, the card, or the chat). The "Opened from your COS chat." strip is the way back.
    func dropItOpenResult(_ item: DropIt.Item) {
        guard let at = DropIt.resultSession(item, item.links.first(where: { $0.kind == "session" })) else {
            switch DropIt.resultFallback(item) {
            case "sessions":
                select(.sessions)
                dropItCameBack = DropIt.cameBack
            case "open_card": dropItFollow("open_card", link: item.links.first(where: { $0.kind == "card" }))
            default: dropItFollow("open_messages", link: nil)
            }
            return
        }
        let id = DropIt.readerID(provider: at.provider, id: at.id)
        select(.sessions)
        dropItCameBack = DropIt.cameBack
        if dropItOpenListedSession(id) { return }
        // Not in the list this Mac has read yet: read it once, then open it. Still not listed: the Sessions list, as before.
        Task {
            await model.loadClaudeSessions()
            guard section == .sessions, !showingSettings else { return }
            if !dropItOpenListedSession(id) { todayLog.info("open result fell back to Sessions: the session is not listed") }
        }
    }

    /// The listed session with this `provider:native` id, opened in Sessions. False when this Mac does not list it.
    private func dropItOpenListedSession(_ id: String) -> Bool {
        guard let row = model.claudeSessions.first(where: { ClaudeSession.sameSession($0.id, id) })
                ?? model.petSessions.first(where: { ClaudeSession.sameSession($0.id, id) }) else { return false }
        selectedSessionID = row.id
        model.openClaudeSession(row)
        return true
    }

    /// The name a Reply ready card shows: the session's own name from this Mac's session lists, found by provider and id
    /// (lead's final ruling 2026-11-16 15:3x; the server's title and line stay as they are). The same name the Mac's Sessions
    /// list shows (display_label); a COS rename is not on the Mac's rows, as in Sessions.
    private func dropItSessionName(provider: String, id: String) -> String? {
        let wanted = DropIt.readerID(provider: provider, id: id)
        let row = model.claudeSessions.first(where: { $0.provider == provider && ClaudeSession.sameSession($0.id, wanted) })
            ?? model.petSessions.first(where: { $0.provider == provider && ClaudeSession.sameSession($0.id, wanted) })
        return row?.name
    }

    /// History's Open: where the drop lives, or the chat when it lives nowhere now.
    func dropItOpenDrop(_ drop: DropIt.Drop) {
        guard let action = DropIt.openAction(for: drop) else { model.closeDropItHistory(); return }
        dropItFollow(action, link: drop.links.first)
    }

    func dropItFollow(_ action: String, link: DropIt.Link?) {
        switch action {
        case "open_card":
            guard let link, let domain = link.domain, !domain.isEmpty else { return }
            openHandoffWork("task:\(domain):\(link.id)")
            dropItCameBack = DropIt.cameBackCard
        case "open_thread":
            guard let link else { return }
            select(.threads)
            dropItCameBack = DropIt.cameBackThread
            Task {
                if model.threadRecords.isEmpty { await model.loadContextRecords(kind: "thread") }
                guard section == .threads, let record = model.threadRecords.first(where: { $0.id == link.id }) else { return }
                selectedContextID = record.id
                model.openContextRecord(record, kind: "thread")
            }
        case "open_memory":
            commandOpenMemories("review", native: .toReview)
            dropItCameBack = DropIt.cameBackMemory
        case "open_session", "send_to_session":
            guard let link else { return }
            if action == "send_to_session" { model.dropIt.line = DropIt.sendSessionLine }
            openHandoffSession(link.id)
            if section == .sessions { dropItCameBack = DropIt.cameBack }
        case "open_messages":
            // The answer is a Messages conversation: the list it lives in, under the pinned row.
            model.closeDropItChat()
        default:
            break
        }
    }

    /// ⌘K's File to Work row and Option-Return: Drop it while the server has it on, else filing exactly as before.
    func todayFileOrDrop(_ words: String) {
        guard model.status.dropIt.available else { todaySubmitAsk(words); return }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !today.runBusy, !today.captureBusy else { return }
        today.captureBusy = true
        wireDropItComposer()
        Task {
            defer { today.captureBusy = false }
            if let answer = await model.dropIt.send(text) {
                commandKeys.clearDraft(afterSend: text, accepted: true)
                today.runNote = DropIt.commandNote(answer)
            } else {
                today.runNote = model.dropIt.line ?? DropIt.failedLine
            }
        }
    }
}

/// What is recording, under the Today header and above everything else (Miles, 2026-10-31: "those should be the top items above
/// 'running' ... a dedicated section near TODAY"). One row per recording, with where it records, how long, its live view, and how it
/// stops. It keeps its own confirm, and it watches the Mac recording's store, which the window does not observe.
struct TodayRecordingSection: View {
    let rows: [TodayHome.RunRow]
    let now: Date
    @ObservedObject var store: MacRecordingStore
    let recording: () -> SetupAssistant.Center.Recording
    let open: (TodayHome.OpenAction) -> Void
    let stop: () -> Void
    @State private var confirming: String?

    init(rows: [TodayHome.RunRow], now: Date, store: MacRecordingStore, initialConfirm: String?, recording: @escaping () -> SetupAssistant.Center.Recording,
         open: @escaping (TodayHome.OpenAction) -> Void, stop: @escaping () -> Void) {
        self.rows = rows
        self.now = now
        self.store = store
        self.recording = recording
        self.open = open
        self.stop = stop
        _confirming = State(initialValue: initialConfirm)
    }

    var body: some View {
        let live = recording()
        // The frame's rows wait for the next tick; the Mac's capture leaves as soon as its store says it has saved.
        let shown = rows.filter { row in
            guard row.recording?.isMac == true else { return true }
            return live.stoppable || live.saveLine != nil
        }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }
                    rowView(row, live: live)
                    if confirming == row.id { confirmBlock(row, live: live) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TodayInk.panel))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(COSPalette.live.opacity(0.7), lineWidth: 1.5))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(shown.count == 1 ? "1 meeting recording" : "\(shown.count) meetings recording")
        }
    }

    /// Stop and save only for this Mac's own capture while it records or starts, read live from the store.
    private func canStop(_ row: TodayHome.RunRow, _ live: SetupAssistant.Center.Recording) -> Bool {
        row.recording?.canStop == true && live.stoppable
    }

    private func isSaving(_ row: TodayHome.RunRow, _ live: SetupAssistant.Center.Recording) -> Bool {
        row.recording?.isMac == true && !live.stoppable
    }

    private func rowView(_ row: TodayHome.RunRow, live: SetupAssistant.Center.Recording) -> some View {
        let saving = isSaving(row, live)
        let line = row.recording.map { saving ? (live.saveLine ?? TodayHome.recordingLine($0, now: now)) : TodayHome.recordingLine($0, now: now) } ?? row.detail
        return HStack(alignment: .center, spacing: 12) {
            // The recording mark, and never a pulse: it stays still under Reduce Motion and everywhere else.
            LiveDot(live: !saving, size: 11)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.title).font(COSType.body(15, weight: .semibold)).foregroundStyle(TodayInk.ink).lineLimit(1).truncationMode(.tail)
                Text(verbatim: line).font(COSType.body(13)).foregroundStyle(TodayInk.sub).lineLimit(1).truncationMode(.tail)
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            if canStop(row, live) {
                Button(SetupAssistant.Center.stopConfirm.confirm) { confirming = row.id }.buttonStyle(TodayButtonStyle(small: true)).disabled(confirming == row.id)
            } else if !saving, let note = row.recording.flatMap({ TodayHome.recordingStopNote($0) }) {
                Text(verbatim: note).font(COSType.body(12.5)).foregroundStyle(TodayInk.sub).lineLimit(1)
            }
            Button(row.openLabel) { open(row.open) }.buttonStyle(TodayButtonStyle(small: true))
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }

    /// Inline, as every confirm in this window is. It checks the store again before it stops anything.
    private func confirmBlock(_ row: TodayHome.RunRow, live: SetupAssistant.Center.Recording) -> some View {
        let confirm = SetupAssistant.Center.stopConfirm
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: confirm.question).font(COSType.body(13.5, weight: .semibold)).foregroundStyle(TodayInk.ink)
            Text(verbatim: confirm.consequence).font(COSType.body(12.5)).foregroundStyle(TodayInk.sub).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(confirm.confirm) {
                    confirming = nil
                    if recording().stoppable { stop() }
                }
                .buttonStyle(TodayButtonStyle(primary: true, small: true))
                Button("Keep recording") { confirming = nil }.buttonStyle(TodayButtonStyle(small: true)).keyboardShortcut(.cancelAction)
            }
            .padding(.top, 6)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TodayInk.hotBorder, lineWidth: 1))
        .padding(.horizontal, 16).padding(.bottom, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(confirm.question)
    }
}

/// The ⌘K chip on the box and in the field.
struct CommandCenterKeyHint: View {
    var body: some View {
        Text("⌘K").font(COSType.mono(11, weight: .medium)).foregroundStyle(TodayInk.grey)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(TodayInk.kbdBorder, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// Up, Down and Option-Return while the panel is open, through the same kind of local monitor as Esc (ActivityEscapeHandler), so
/// the field keeps its focus. Option-Return has to come this way: a single-line field types a line break for it and never
/// submits. Mounted only with the panel. Text being composed keeps its keys.
private struct CommandCenterKeyMonitor: NSViewRepresentable {
    var onMove: (Int) -> Bool
    var onOptionReturn: () -> Bool
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.move = onMove
        context.coordinator.optionReturn = onOptionReturn
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak coordinator = context.coordinator] event in
            guard let coordinator, let window = coordinator.view?.window,
                  window.isKeyWindow, window.attachedSheet == nil,
                  (event.window ?? NSApplication.shared.keyWindow) === window,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option])
            if event.keyCode == 36 || event.keyCode == 76, flags == .option {
                return coordinator.optionReturn?() == true ? nil : event
            }
            guard event.keyCode == 125 || event.keyCode == 126, flags.isEmpty else { return event }
            return coordinator.move?(event.keyCode == 125 ? 1 : -1) == true ? nil : event
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.move = onMove
        context.coordinator.optionReturn = onOptionReturn
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
    }
    final class Coordinator {
        weak var view: NSView?
        var monitor: Any?
        var move: ((Int) -> Bool)?
        var optionReturn: (() -> Bool)?
    }
}

/// The panel. Its words, highlight and confirm are its own state, so typing redraws this and nothing else. It draws what
/// SetupAssistant.Center lists and asks it what each key does.
struct CommandCenterPanel: View {
    typealias C = SetupAssistant.Center
    static let placeholder = "Ask COS, start a recording, open a session"
    static let width: CGFloat = 520
    static let unstuckURL = URL(string: "https://www.gotcos.com/control/#unstuck")!

    let base: C.Inputs
    let keys: CommandCenterKeys
    /// Mac recording state is not on the model, so the panel watches it itself.
    @ObservedObject var store: MacRecordingStore
    let fixture: CommandCenterFixture?
    let recording: () -> C.Recording
    let snapshot: () -> SetupAssistant.Snapshot
    let resultInputs: () -> C.ResultInputs
    let run: (C.Row, C.Listing) -> CommandEffect
    let submit: (String) -> Void
    /// The local word search (ActivityWindow.commandSearchSessions).
    let search: (String) async throws -> [CommandHit]
    /// Meaning search (ActivityWindow.commandFindSessions), asked only when the engine says the person agreed.
    let find: (C.MeaningAsk, C.MeaningStage) async throws -> CommandMeaning
    /// One more quiet read of the decision settings, after the server says the model that decides is not the one the person agreed to.
    let reread: () async -> String?
    let recordAfterNotice: () -> Void
    let close: () -> Void
    let maxListHeight: CGFloat

    @State private var words = ""
    @State private var chosen: String?
    @State private var confirming: String?
    /// Why a confirmed row did not run, on that row.
    @State private var heldLine: (id: String, text: String)?
    @State private var noticeShowing = false
    @State private var hovered: String?
    @State private var loaded = false
    /// What the word search found for the words in the box. The panel's own state: the Sessions tab's search is never touched.
    @State private var found = C.Found()
    /// What meaning search found for the words in the box (0.5.362), apart from the word hits.
    @State private var meaning = C.MeaningFound()
    /// A refusal that stays true while the panel is open (an older server, a cap): nothing asks again, and the panel says it.
    @State private var settled: C.MeaningReason?
    /// When that refusal's cap or pause comes back, as the server said.
    @State private var settledResets: Date?
    /// The answers given to the question while this panel is open, applied at once over what the window hands it (a click must not wait for
    /// the next publish or the next tick).
    @State private var answers: [(provider: C.MeaningProvider, choice: C.MeaningChoice)] = []
    /// The server said the model that decides is not the one the person agreed to: what the panel believed about the model is forgotten until
    /// the settings are read again.
    @State private var forgetting = false
    @FocusState private var focused: Bool

    private var live: C.Inputs {
        var inputs = base
        inputs.recording = recording()
        if fixture == nil {
            inputs.found = found
            inputs.meaningFound = meaning
            inputs.meaning.settled = settled
            inputs.meaning.settledResetsAt = settledResets
            for answer in answers { inputs.meaning = C.choosing(inputs.meaning, provider: answer.provider, choice: answer.choice) }
            if forgetting { inputs.meaning = C.forgettingProvider(inputs.meaning) }
        }
        return inputs
    }

    var body: some View {
        let inputs = live
        let listing = C.listing(inputs, words: words)
        let highlight = C.effective(chosen, listing)
        let outcome = C.onReturn(option: false, chosen: chosen, confirming: confirming != nil, noticeShowing: noticeShowing, listing, inputs.snapshot)
        let footer = noticeShowing ? C.Footer(lead: C.noticeHint) : C.footer(outcome, listing, inputs.snapshot)
        let hint = footer.text
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle").font(.system(size: 14, weight: .medium)).foregroundStyle(TodayInk.accent).accessibilityHidden(true)
                TextField(Self.placeholder, text: $words)
                    .textFieldStyle(.plain)
                    .font(COSType.body(14))
                    .foregroundStyle(TodayInk.ink)
                    .focused($focused)
                    .onSubmit { pressReturn() }
                    .accessibilityLabel("COS command center")
                    .accessibilityHint(hint)
                CommandCenterKeyHint()
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            rule
            if let line = C.result(resultInputs()) {
                resultLine(line)
                rule
            }
            rows(listing, highlight: highlight, inputs: inputs)
            rule
            footerLine(footer)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(TodayInk.panel))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(TodayInk.btnBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Color.black.opacity(0.18), radius: 22, y: 10)
        .background(CommandCenterKeyMonitor(onMove: { move($0) }, onOptionReturn: {
            pressReturn(option: true)
            return true
        }).frame(width: 0, height: 0))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("COS command center")
        .onAppear { arrive() }
        .onDisappear {
            keys.escape = nil
            keys.clearWords = nil
        }
        // One search at a time: a new key cancels this task, and cancelling stops the helper process. Nothing runs under a fixture.
        .task(id: listing.searchWords) { await runSearch(listing.searchWords) }
        // Meaning search: asked only when the engine says the person agreed. The same rule of one at a time, and a new key cancels it.
        .task(id: listing.meaningAsk) { await runMeaning(listing.meaningAsk) }
        .onChange(of: words) { _, value in
            guard loaded else { return }
            keys.draft = value
            chosen = nil
            confirming = nil
            heldLine = nil
            noticeShowing = false
        }
        .onChange(of: highlight) { _, id in
            let current = live
            let list = C.listing(current, words: words)
            let row = list.rows.first { $0.id == id }
            AccessibilityNotification.Announcement(C.announcement(row, C.onReturn(option: false, chosen: chosen, confirming: confirming != nil, noticeShowing: noticeShowing, list, current.snapshot), list, current.snapshot)).post()
        }
    }

    private var rule: some View { Rectangle().fill(TodayInk.rowBorder).frame(height: 1) }

    /// The foot in three Texts: the words around the title are never cut, the title is, down to the 320 pt floor. VoiceOver already
    /// hears the whole line as the field's hint.
    private func footerLine(_ footer: C.Footer) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: footer.lead).lineLimit(1).fixedSize(horizontal: footer.title != nil, vertical: false)
            if let title = footer.title { Text(verbatim: title).lineLimit(1).truncationMode(.tail) }
            if !footer.tail.isEmpty { Text(verbatim: footer.tail).lineLimit(1).fixedSize(horizontal: true, vertical: false) }
            Spacer(minLength: 0)
        }
        .font(COSType.body(11.5)).foregroundStyle(TodayInk.grey)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .accessibilityHidden(true)
    }

    private func arrive() {
        if let fixture {
            words = fixture.words
            chosen = fixture.chosen
            confirming = fixture.confirming
            noticeShowing = fixture.noticeShowing
        } else {
            words = keys.draft
        }
        keys.escape = { pressEscape() }
        keys.clearWords = {
            keys.draft = ""
            words = ""
        }
        DispatchQueue.main.async {
            loaded = true
            focused = true
        }
    }

    // MARK: Word search

    /// 500 ms of quiet, then the helper reads this Mac's own session files. Skipped (the core says nil) under three characters, on an
    /// exact command or place, on a noun list and with Sessions off. Hits sit in their own group, so they never take Return.
    private func runSearch(_ words: String?) async {
        guard fixture == nil else { return }
        guard let words else {
            if found != C.Found() { found = C.Found() }
            return
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard !Task.isCancelled else { return }
        if found.words != words { found = C.Found(words: words, phase: .searching) }
        let started = Date()
        do {
            let hits = try await search(words)
            guard !Task.isCancelled else { return }
            // A session already on screen as a meaning row keeps that row's id, so a highlight chosen on it never goes stale.
            let items = C.adoptingShownIDs(hits.map(\.item), shown: meaning.hits)
            let refreshed = C.refreshed(found, words: words, hits: items, keeping: chosen)
            // A hit kept for the person who chose it (`refreshed`) keeps its session too, or its row would say it is not open any more.
            let incoming = Dictionary(zip(items, hits).map { ($0.id, $1.session) }, uniquingKeysWith: { first, _ in first })
            keys.hitSessions = incoming.merging(keys.hitSessions.filter { old in refreshed.hits.contains { $0.id == old.key } }, uniquingKeysWith: { new, _ in new })
            found = refreshed
            let shown = C.listing(live, words: self.words).rows.filter { if case .hit = $0.kind { return true } else { return false } }.count
            if shown > 0 { AccessibilityNotification.Announcement(C.foundAnnouncement(shown)).post() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            // What went wrong and how long it took, in fixed words: never the words typed, a path or the helper's own text (QA 0.5.361, G8).
            let outcome = ActivityWindow.searchFailure(error)
            todayLog.error("command search \(outcome.kind, privacy: .public) ms=\(Int(Date().timeIntervalSince(started) * 1000))")
            found = C.Found(words: words, phase: outcome.phase)
        }
    }

    // MARK: Meaning search

    /// 800 ms of quiet and the first stage asks the newest sessions. At 2 seconds of quiet in all, the full stage looks further, unless the
    /// first already found a strong match. One request at a time: a new key cancels this task, and cancelling stops the helper process. Nothing
    /// runs under a fixture, and nothing runs at all unless the engine handed over a request, which it does only after the person said yes.
    private func runMeaning(_ ask: C.MeaningAsk?) async {
        guard fixture == nil else { return }
        guard let ask else {
            let kept = C.meaningKept(meaning, ask: nil, settled: settled)
            if meaning != kept { meaning = kept }
            return
        }
        let began = Date()
        try? await Task.sleep(nanoseconds: 800_000_000)
        guard !Task.isCancelled else { return }
        if meaning.words != ask.words { meaning = C.MeaningFound(words: ask.words, phase: .searching) }
        guard await askMeaning(ask, stage: .first) else { return }
        if meaning.hits.first?.strength == .strong {
            meaning.phase = .done
            return
        }
        let rest = 2.0 - Date().timeIntervalSince(began)
        if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
        guard !Task.isCancelled else { return }
        _ = await askMeaning(ask, stage: .full)
    }

    /// One request and what it does to the panel. True when the search can go on to its next stage.
    private func askMeaning(_ ask: C.MeaningAsk, stage: C.MeaningStage) async -> Bool {
        let started = Date()
        let result: CommandMeaning
        do {
            result = try await find(ask, stage)
        } catch {
            return false
        }
        guard !Task.isCancelled else { return false }
        let outcome: C.MeaningOutcome
        let items = C.adoptingShownIDs(result.hits.map(\.item), shown: found.hits + meaning.hits)
        if let reason = result.reason {
            outcome = .refused(reason, resetsAt: result.resetsAt)
        } else {
            outcome = .rows(items, asked: result.asked, skipped: result.skipped, reachedBack: result.reachedBack)
        }
        // What went wrong, in fixed words and how long it took: never the words typed, a title or a path.
        todayLog.info("command meaning \(stage.rawValue, privacy: .public) \(result.reason?.rawValue ?? "answered", privacy: .public) ms=\(Int(Date().timeIntervalSince(started) * 1000))")
        if let reason = result.reason, reason.againstConsent {
            // The server and the panel disagree about who decides. Forget the model and ask nothing meanwhile, and read the settings again
            // in a task of its own: this one is cancelled the moment the request goes away (the words are no longer asked), which used to
            // cancel the read too and bring the same request back. If the settings still name the model that was asked, the disagreement
            // stays: nothing asks again while the panel is open.
            forgetting = true
            let asked = ask.provider
            Task { @MainActor in
                let read = await reread()
                settled = C.staysRefused(reason, asked: asked, reread: read)
                forgetting = false
            }
            return false
        }
        if let reason = result.reason, reason.settles {
            settled = reason
            settledResets = result.resetsAt
        }
        let next = C.meaningArrived(meaning, words: ask.words, stage: stage, outcome, keeping: chosen)
        // A row kept for the person who chose it keeps its session too, or it would say it is not open any more.
        var sessions: [String: ClaudeSession] = [:]
        var compressed: Set<String> = []
        for (item, hit) in zip(items, result.hits) {
            sessions[item.id] = hit.session
            if hit.compressed { compressed.insert(item.id) }
        }
        keys.meaningSessions = sessions.merging(keys.meaningSessions.filter { old in next.hits.contains { $0.id == old.key } }, uniquingKeysWith: { new, _ in new })
        keys.meaningCompressed = compressed.union(keys.meaningCompressed.filter { old in next.hits.contains { $0.id == old } })
        let before = meaning.hits.count
        meaning = next
        let shown = C.listing(live, words: words).rows.filter { $0.group == .meaning && $0.id.hasPrefix("hit:") }.count
        if shown > 0, shown != before { AccessibilityNotification.Announcement(C.foundAnnouncement(shown)).post() }
        if case .unavailable = next.phase { return false }
        return result.reason == nil
    }

    // MARK: Keys

    private func move(_ delta: Int) -> Bool {
        guard confirming == nil, !noticeShowing else { return true }
        let listing = C.listing(live, words: words)
        chosen = C.move(delta, from: C.effective(chosen, listing), listing)
        heldLine = nil
        return true
    }

    private func pressEscape() -> Bool {
        switch C.onEscape(confirming: confirming != nil, noticeShowing: noticeShowing, chosen: chosen, hasWords: !words.isEmpty) {
        case .cancelConfirm: confirming = nil
        case .dismissNotice: noticeShowing = false
        case .clearHighlight: chosen = nil
        case .clearWords:
            keys.draft = ""
            words = ""
        case .close: return false
        }
        return true
    }

    private func pressReturn(option: Bool = false) {
        let inputs = live
        let listing = C.listing(inputs, words: words)
        switch C.onReturn(option: option, chosen: chosen, confirming: confirming != nil, noticeShowing: noticeShowing, listing, inputs.snapshot) {
        case .nothing: break
        case .confirm: confirmOpen(listing)
        case .activate(let id): activate(id, listing)
        case .file: submit(listing.words)
        case .move(let id): chosen = id
        }
        focused = true
    }

    private func activate(_ id: String, _ listing: C.Listing) {
        guard let row = listing.rows.first(where: { $0.id == id }), row.selectable else { return }
        chosen = id
        heldLine = nil
        noticeShowing = false
        if C.confirmation(row, snapshot()) != nil { confirming = id; return }
        perform(row, listing)
    }

    /// Fresh state on confirm: if it waits now, the row says why and nothing runs. There is no force path.
    private func confirmOpen(_ listing: C.Listing) {
        guard let id = confirming, let row = listing.rows.first(where: { $0.id == id }) else { confirming = nil; return }
        confirming = nil
        if let held = C.recheck(row, snapshot(), recording()) {
            heldLine = (id, held)
            return
        }
        perform(row, listing)
    }

    private func perform(_ row: C.Row, _ listing: C.Listing) {
        let effect = run(row, listing)
        if case .consent(let provider, let choice) = row.kind { answers.append((provider, choice)) }
        // A row that ran has used its words up, and its highlight with them. Left behind, ⌘K would offer the same row again,
        // armed, and one Return would fire it twice. Ask, File and troubleshoot keep theirs until the send is accepted, and the
        // one-time notice has not run anything yet.
        if effect != .notice, !C.sendsWords(row) {
            chosen = nil
            if !(effect == .stay && C.keepsWordsWhileStaying(row)) {
                words = C.draftAfterRun(row, words)
                keys.draft = words
            }
        }
        switch effect {
        case .close: close()
        case .stay: break
        case .notice: noticeShowing = true
        }
    }

    // MARK: Drawing

    private func resultLine(_ line: C.ResultLine) -> some View {
        Text(verbatim: line.text)
            .font(COSType.body(12.5, weight: line.tone == .problem ? .medium : .regular))
            .foregroundStyle(line.tone == .problem ? TodayInk.hot : TodayInk.sub)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(TodayInk.qopen)
    }

    private func rows(_ listing: C.Listing, highlight: String?, inputs: C.Inputs) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(listing.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0, listing.rows[index - 1].group != row.group { rule }
                        rowView(row, listing, highlighted: row.id == highlight).id(row.id)
                        if confirming == row.id, let confirm = C.confirmation(row, inputs.snapshot) { confirmBlock(confirm, listing) }
                        if let held = heldLine, held.id == row.id {
                            Text(verbatim: held.text).font(COSType.body(12)).foregroundStyle(TodayInk.hot).padding(.leading, 41).padding(.trailing, 14).padding(.bottom, 8)
                        }
                        if noticeShowing, row.kind == .command(.startRecording) {
                            MacRecordingNoticeCard(onRecord: {
                                noticeShowing = false
                                // The row is used up. Left chosen, a Return after the card would offer Start recording armed.
                                chosen = nil
                                recordAfterNotice()
                            }, onNotNow: { noticeShowing = false })
                            .padding(.leading, 41).padding(.trailing, 14).padding(.bottom, 10)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: maxListHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: highlight) { _, id in if let id { proxy.scrollTo(id) } }
            // Rows arrive above a highlight that was chosen already (Return moved to Ask, then the rows came): the highlight is followed, so the
            // row the next Return runs is never out of sight.
            .onChange(of: listing.rows.map(\.id)) { _, _ in if let highlight { proxy.scrollTo(highlight) } }
        }
    }

    @ViewBuilder
    private func rowView(_ row: C.Row, _ listing: C.Listing, highlighted: Bool) -> some View {
        switch row.kind {
        case .savedAnswer:
            savedAnswer(row)
        case .info:
            infoRow(row)
        default:
            let label = rowLabel(row, highlighted: highlighted)
            if row.selectable {
                Button { activate(row.id, listing) } label: { label }
                    .buttonStyle(.plain)
                    .onHover { inside in hovered = inside ? row.id : (hovered == row.id ? nil : hovered) }
                    .accessibilityLabel(voiceLabel(row))
                    .accessibilityAddTraits(highlighted ? .isSelected : [])
            } else {
                label.accessibilityElement(children: .ignore).accessibilityLabel(voiceLabel(row))
            }
        }
    }

    private func isConsent(_ row: C.Row) -> Bool {
        if case .consent = row.kind { return true }
        return false
    }

    private func voiceLabel(_ row: C.Row) -> String {
        [row.title, row.state, row.detail, row.match, row.held, row.trailing].compactMap { $0 }.joined(separator: ", ")
    }

    private func rowLabel(_ row: C.Row, highlighted: Bool) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol(row)).font(.system(size: 13, weight: .medium)).foregroundStyle(tint(row)).frame(width: 16).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.title).font(COSType.body(13.5, weight: .semibold)).foregroundStyle(row.held == nil ? TodayInk.ink : TodayInk.sub).lineLimit(2)
                if let detail = row.detail {
                    // The question before anything is sent draws every line of what leaves; no other row's detail is more than two.
                    Text(verbatim: detail).font(COSType.body(12.5)).foregroundStyle(TodayInk.sub).lineLimit(isConsent(row) ? nil : (row.group == .meaning ? 3 : 2)).fixedSize(horizontal: false, vertical: true)
                }
                // What the search matched: one line, drawn verbatim like a title.
                if let match = row.match {
                    Text(verbatim: match).font(COSType.body(12)).foregroundStyle(TodayInk.grey).lineLimit(1).truncationMode(.tail)
                }
                if let held = row.held {
                    Text(verbatim: held).font(COSType.body(12)).foregroundStyle(TodayInk.hot).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            // The word on the row, or what running it does once it is the one Return will run.
            if let side = (highlighted ? row.trailing ?? row.state : row.state ?? (row.group == .asking || row.group == .fixing || row.group == .recording || isConsent(row) ? row.trailing : nil)) {
                Text(verbatim: side)
                    .font(COSType.body(12, weight: .medium))
                    .foregroundStyle(side == row.state ? stateTint(row) : TodayInk.accent)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
        }
        .padding(.leading, 14).padding(.trailing, 14).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? TodayInk.qopen : (hovered == row.id ? TodayInk.qopen.opacity(0.6) : Color.clear))
        .overlay(alignment: .leading) { if highlighted { Rectangle().fill(TodayInk.accent).frame(width: 3) } }
        .contentShape(Rectangle())
    }

    private func infoRow(_ row: C.Row) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.title).font(COSType.body(12.5)).foregroundStyle(TodayInk.sub)
                if let detail = row.detail { Text(verbatim: detail).font(COSType.body(12)).foregroundStyle(TodayInk.grey).fixedSize(horizontal: false, vertical: true) }
                if let held = row.held { Text(verbatim: held).font(COSType.body(12)).foregroundStyle(TodayInk.hot).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            if let state = row.state { Text(verbatim: state).font(COSType.body(12, weight: .medium)).foregroundStyle(TodayInk.grey) }
        }
        .padding(.leading, 41).padding(.trailing, 14).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Labelled as saved, with the entry's title: it comes from the guide, not from a model.
    private func savedAnswer(_ row: C.Row) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: row.title).font(COSType.body(13.5, weight: .semibold)).foregroundStyle(TodayInk.ink)
                Spacer(minLength: 8)
                if let state = row.state { Text(verbatim: state).font(COSType.body(12, weight: .medium)).foregroundStyle(TodayInk.grey) }
            }
            if let detail = row.detail {
                Text(verbatim: detail).font(COSType.body(12.8)).foregroundStyle(TodayInk.ink).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 41).padding(.trailing, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TodayInk.qopen)
        .overlay(alignment: .topLeading) {
            Image(systemName: "book.closed").font(.system(size: 13, weight: .medium)).foregroundStyle(TodayInk.accent).frame(width: 16).padding(.leading, 14).padding(.top, 13).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private func confirmBlock(_ confirm: SetupAssistant.Confirmation, _ listing: C.Listing) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: confirm.question).font(COSType.body(13.5, weight: .semibold)).foregroundStyle(TodayInk.ink)
            Text(verbatim: confirm.consequence).font(COSType.body(12.5)).foregroundStyle(TodayInk.sub).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(confirm.confirm) { confirmOpen(listing) }.buttonStyle(TodayButtonStyle(primary: true, small: true))
                Button("Cancel") { confirming = nil }.buttonStyle(TodayButtonStyle(small: true))
                Text("Return confirms, Esc cancels").font(COSType.mono(11)).foregroundStyle(TodayInk.grey).lineLimit(1)
            }
            .padding(.top, 6)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TodayInk.hotBorder, lineWidth: 1))
        .padding(.leading, 41).padding(.trailing, 14).padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(confirm.question)
    }

    private func symbol(_ row: C.Row) -> String {
        switch row.kind {
        case .waiting: return "hand.raised"
        case .running: return "play"
        case .session: return "text.bubble"
        case .hit: return "text.magnifyingglass"
        case .searchAll: return "magnifyingglass"
        case .consent: return "sparkle"
        case .settingsGroup: return "gearshape"
        case .continueIn: return "arrow.turn.down.right"
        case .place: return "arrow.up.forward.square"
        case .recording: return "record.circle.fill"
        case .ask: return "sparkle"
        case .file: return "tray.and.arrow.down"
        case .savedAnswer: return "book.closed"
        case .info: return "circle"
        case .action(let action):
            if action == .troubleshoot || action == .runDoctor { return "stethoscope" }
            return action.changesSomething ? "wrench.and.screwdriver" : "arrow.up.forward.square"
        case .command(let command):
            switch command {
            case .startRecording: return "record.circle"
            case .stopRecording: return "stop.circle"
            case .openSessions: return "rectangle.stack"
            case .openMeetings: return "calendar"
            case .openWork: return "briefcase"
            case .openSpeakers: return "person.wave.2"
            case .openDictation: return "mic"
            case .openMemories: return "brain"
            case .openSettings: return "gearshape"
            case .runDoctor: return "stethoscope"
            }
        }
    }

    private func tint(_ row: C.Row) -> Color {
        switch row.kind {
        case .recording: return COSPalette.live
        case .waiting: return row.state == nil ? TodayInk.sub : TodayInk.hot
        case .command(.stopRecording): return TodayInk.hot
        case .action(.troubleshoot): return TodayInk.sub
        case .action(let action) where action.changesSomething: return TodayInk.hot
        default: return TodayInk.sub
        }
    }

    private func stateTint(_ row: C.Row) -> Color {
        if case .waiting = row.kind { return TodayInk.hot }
        if row.kind == .command(.stopRecording) { return TodayInk.hot }
        return TodayInk.grey
    }
}

// MARK: - Settings, Activity home: the Today summary switch (0.5.379, TS-01)

/// "Write the Today summary with a model": the server's switch (GET and POST /api/today/brief/settings), the same one Control
/// Web Settings, General changes, with its copy. Set by COS_TODAY_BRIEF_LLM on the Mac: shown, not changeable. A server without
/// the summary: no row. A change resets the Today summary so the next Today tick asks at once (Control Web's resetTodayBrief).
@MainActor final class TodaySummarySettingsStore: ObservableObject {
    @Published private(set) var settings: TodaySummary.Settings?
    /// 0.5.380 (server 7.0.5): Summaries per day. Nil on an older server: no row.
    @Published private(set) var cap: TodaySummary.Cap?
    @Published private(set) var capBusy = false
    @Published private(set) var capError: String?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    /// Bumped on every change; the Today store forgets its summary when it moves.
    nonisolated(unsafe) static var epoch = 0

    func load(model: ControllerModel) async {
        do {
            let response = try await model.todayHelper(["today-brief-settings"], timeout: 12)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            settings = response.details["available"]?.bool == false ? nil : TodaySummary.Settings(.object(response.details))
            error = nil
        } catch {
            settings = nil
        }
        await loadCap(model: model)
    }

    /// Summaries per day (helper `today-brief-cap`). A server without the setting, or a read that fails: no row.
    func loadCap(model: ControllerModel) async {
        guard settings != nil else { cap = nil; return }
        do {
            let response = try await model.todayHelper(["today-brief-cap"], timeout: 12)
            guard response.ok, response.details["available"]?.bool == true else { cap = nil; return }
            cap = TodaySummary.Cap(.object(response.details))
        } catch {
            cap = nil
        }
    }

    /// Saves a new cap. The server clamps to 1 to 100 and answers what it saved, which the row then shows.
    func setCap(_ value: Int, model: ControllerModel) async {
        guard !capBusy, let current = cap, value != current.dailyCap,
              let wanted = current.typed(String(value)) else { return }
        capBusy = true
        defer { capBusy = false }
        do {
            let response = try await model.todayHelper(["today-brief-cap", "--set", String(wanted)], timeout: 12)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            cap = TodaySummary.Cap(.object(response.details)) ?? cap
            capError = nil
        } catch {
            capError = error.localizedDescription
        }
    }

    func set(_ on: Bool, model: ControllerModel) async {
        guard !busy, settings?.locked != true else { return }
        busy = true
        defer { busy = false }
        do {
            let response = try await model.todayHelper(["today-brief-settings", "--set", on ? "on" : "off"], timeout: 12)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            settings = TodaySummary.Settings(.object(response.details)) ?? settings
            error = nil
            Self.epoch &+= 1
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct TodaySummarySettingsBlock: View {
    @ObservedObject var model: ControllerModel
    @StateObject private var store = TodaySummarySettingsStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let settings = store.settings {
                let item = SettingsHubCatalog.item("TS-01")
                SettingsHubRow(label: item?.label ?? TodaySummary.Settings.label, detail: settings.detail, anchor: "item.TS-01") {
                    Toggle(isOn: Binding(get: { store.settings?.enabled ?? false }, set: { on in Task { await store.set(on, model: model) } })) { EmptyView() }
                        .toggleStyle(COSCheckStyle())
                        .disabled(settings.locked || store.busy)
                        .accessibilityLabel(TodaySummary.Settings.label)
                }
                let line = store.error ?? settings.statusLine()
                if !line.isEmpty {
                    Text(line).font(COSType.body(12)).foregroundStyle(TodayInk.sub)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.bottom, 12)
                }
                // 0.5.380 (server 7.0.5): Summaries per day, 1 to 100. An older server: no row.
                if let cap = store.cap {
                    let capItem = SettingsHubCatalog.item("TS-02")
                    SettingsHubRow(label: capItem?.label ?? TodaySummary.Cap.label, detail: TodaySummary.Cap.blurb, anchor: "item.TS-02") {
                        COSStepper(TodaySummary.Cap.label, value: Binding(get: { store.cap?.dailyCap ?? cap.dailyCap },
                                                                         set: { n in Task { await store.setCap(n, model: model) } }),
                                   in: cap.min...cap.max, valueText: "\(cap.dailyCap)", showsLabel: false,
                                   onTypedValue: { text in if let n = cap.typed(text) { Task { await store.setCap(n, model: model) } } })
                            .disabled(store.capBusy || settings.locked)
                            .accessibilityLabel(TodaySummary.Cap.label)
                    }
                    let capLine = store.capError ?? cap.usedLine
                    if !capLine.isEmpty {
                        Text(capLine).font(COSType.body(12)).foregroundStyle(TodayInk.sub)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.bottom, 12)
                    }
                }
            }
        }
        .task { await store.load(model: model) }
    }
}

// MARK: - Settings, Sessions: Extra folders for previews (0.5.380, PF-01)

/// 0.5.380 (server 7.0.5, preview engine, Miles decision 2b): "Extra folders for previews", the folders a session's linked or
/// sent files may also open from, besides its own project folder. The server's list (GET and POST /api/preview-folders/settings,
/// through the helper's `preview-folders`), the same one Control Web Settings' Extra folders changes, with its copy. Empty by
/// default; at most 20. The server refuses broad and private folders (home, Documents, Library, /) and says why for each one,
/// shown under the list. A server without the setting: no row.
enum PreviewFolders {
    static let label = "Extra folders for previews"
    static let limit = 20
    static let addHint = "Add a project folder, like ~/cos-worktrees. Not your whole home or Documents folder."
    static let refusedFallback = "That folder can\u{2019}t be used."

    /// Control Web's line under Extra folders: a damaged saved list, the folders, or none.
    static func blurb(count: Int, source: String) -> String {
        if source == "damaged" { return "Couldn\u{2019}t read the saved list, so no extra folder counts. Add a folder to save it again." }
        return count > 0 ? "Sessions can also open files from these folders." : "None. Sessions open files only from their own project folder."
    }

    /// One folder the server refused, by its place in the list that was sent.
    struct Refusal: Identifiable, Equatable, Sendable {
        let id: Int
        let folder: String
        let message: String
        var line: String { folder + ": " + message }
    }

    /// The server's per-folder errors (the helper's `errors`), matched to the list that was sent.
    static func refusals(_ details: [String: JSONValue], sent: [String]) -> [Refusal] {
        (details["errors"]?.array ?? []).compactMap { error in
            guard let row = error.object, let index = row["index"]?.int, sent.indices.contains(index) else { return nil }
            return Refusal(id: index, folder: sent[index], message: row["message"]?.string ?? refusedFallback)
        }
    }
}

@MainActor final class PreviewFoldersSettingsStore: ObservableObject {
    /// Nil on a server without the setting (the helper's 404) or when the read fails: no row.
    @Published private(set) var folders: [String]?
    @Published private(set) var source = "default"
    @Published private(set) var busy = false
    @Published private(set) var refusals: [PreviewFolders.Refusal] = []
    @Published private(set) var error: String?

    func load(model: ControllerModel) async {
        do {
            let response = try await model.todayHelper(["preview-folders"], timeout: 12)
            guard response.ok, response.details["available"]?.bool == true, let list = response.details["folders"]?.array else {
                folders = nil
                return
            }
            folders = list.compactMap { $0.string }
            source = response.details["source"]?.string ?? "default"
        } catch {
            folders = nil
        }
    }

    /// The folder picker. Folders only, one at a time.
    func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.title = PreviewFolders.label
        panel.message = PreviewFolders.addHint
        panel.prompt = "Add folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    func add(_ folder: String, model: ControllerModel) async {
        guard let current = folders, current.count < PreviewFolders.limit else { return }
        await save(current + [folder], model: model)
    }

    func remove(at index: Int, model: ControllerModel) async {
        guard let current = folders, current.indices.contains(index) else { return }
        var next = current
        next.remove(at: index)
        await save(next, model: model)
    }

    /// Replaces the list. The body goes on the helper's stdin, never argv. A refusal keeps the saved list and shows why.
    private func save(_ next: [String], model: ControllerModel) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["folders": next])
            let response = try await model.todayHelper(["preview-folders", "--set"], timeout: 12, stdinData: data)
            guard response.ok else { throw HelperClientError.commandFailed(response.message) }
            if response.details["refused"]?.bool == true {
                refusals = PreviewFolders.refusals(response.details, sent: next)
                error = refusals.isEmpty ? response.message : nil
                return
            }
            guard let list = response.details["folders"]?.array else { throw HelperClientError.commandFailed(response.message) }
            folders = list.compactMap { $0.string }
            source = response.details["source"]?.string ?? source
            refusals = []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct PreviewFoldersSettingsBlock: View {
    @ObservedObject var model: ControllerModel
    @StateObject private var store = PreviewFoldersSettingsStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let folders = store.folders {
                let item = SettingsHubCatalog.item("PF-01")
                SettingsHubRow(label: item?.label ?? PreviewFolders.label, detail: PreviewFolders.blurb(count: folders.count, source: store.source),
                               anchor: "item.PF-01") {
                    if folders.count < PreviewFolders.limit {
                        Button("Add folder\u{2026}") {
                            if let folder = store.chooseFolder() { Task { await store.add(folder, model: model) } }
                        }
                        .buttonStyle(TodayButtonStyle(small: true))
                        .disabled(store.busy)
                        .help(PreviewFolders.addHint)
                    }
                }
                ForEach(Array(folders.enumerated()), id: \.offset) { index, folder in
                    HStack(alignment: .center, spacing: 12) {
                        Text(folder).font(COSType.body(13)).foregroundStyle(TodayInk.ink)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Remove") { Task { await store.remove(at: index, model: model) } }
                            .buttonStyle(TodayButtonStyle(small: true))
                            .disabled(store.busy)
                            .accessibilityLabel("Remove " + folder)
                    }
                    .padding(.horizontal, 20).padding(.bottom, 10)
                }
                // The server's reason under each folder it refused, then anything else that went wrong.
                ForEach(store.refusals) { refusal in
                    Text(refusal.line).font(COSType.body(12)).foregroundStyle(TodayInk.hot)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.bottom, 8)
                }
                if let error = store.error {
                    Text(error).font(COSType.body(12)).foregroundStyle(TodayInk.hot)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.bottom, 8)
                }
                if folders.count < PreviewFolders.limit {
                    Text(PreviewFolders.addHint).font(COSType.body(12)).foregroundStyle(TodayInk.sub)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.bottom, 12)
                }
            }
        }
        .task { await store.load(model: model) }
    }
}
