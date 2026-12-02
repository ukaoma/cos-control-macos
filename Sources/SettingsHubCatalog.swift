import CoreGraphics
import Foundation

// Settings hub (Miles, 2026-10-27 23:40: "I like the A treatment with B siderail. Can you please build a hybrid.").
// The catalog every part of the hub reads: ten categories, their groups, every row of
// docs/settings-hub/SETTINGS_INVENTORY.md with its new label, its old label and the group it renders in, the deep-link
// anchors, search, the breakpoints, the scroll-spy and the category status lines. Pure: no SwiftUI, no model, so
// Tests/SettingsHubChecks.swift runs it on its own (Tests/run-settings-hub.sh).

enum SettingsHub {
    /// General, Advanced: "Use classic Settings". On, Activity's Settings renders the old one-page panel again. The
    /// rollback path without a reinstall. Off by default.
    static let classicKey = "cos.settings.classic"
    /// Each scroll target the hub draws: "hub.<group id>".
    static func anchor(_ group: String) -> String { "hub." + group }
    /// Every Settings opener (⌘,, the Dock, the pet, Welcome, the deep links) lands in the hub unless the classic switch
    /// is on; then SettingsOpener's panel-or-window route runs exactly as before (2026-10-28).
    static func opensHub(classic: Bool) -> Bool { !classic }
    /// The category the hub opened on last, where a plain "Settings" lands again. General the first time.
    static let lastCategoryKey = "cos.settings.hub.category"
    static func lastCategory(_ defaults: UserDefaults = .standard) -> SettingsHubCategory {
        defaults.string(forKey: lastCategoryKey).flatMap(SettingsHubCategory.init(rawValue:)) ?? .general
    }
    /// 0.5.387 (Miles, 2026-11-09): the Dictation menu's Settings… lands on the hub's Dictation page, the same place a search
    /// for dictation lands. Nil with classic Settings on: the menu keeps its old route, Activity's Dictation tab pane.
    static let dictationMenuAnchor = "hub.dictation.dictation"
    static func dictationMenuTarget(classic: Bool) -> String? { opensHub(classic: classic) ? dictationMenuAnchor : nil }
}

/// 0.5.387 (Miles, 2026-11-09, "Basic view plus refile"): Basic shows the rows most people change; All settings shows every
/// row as before. One switch on every page moves between them. A new install starts in Basic, an existing one in All, and a
/// choice the person made always wins. Search covers every row in both.
enum SettingsHubView: String, CaseIterable, Sendable {
    case basic, all
    static let key = "cos.settings.view"
    /// `stored`: the person's choice, or nil when they never made one. `newInstall`: InstallCohort.isNewInstall.
    static func resolved(stored: String?, newInstall: Bool) -> SettingsHubView {
        stored.flatMap(SettingsHubView.init(rawValue:)) ?? (newInstall ? .basic : .all)
    }
    /// The switch on each page. Plain words, one control.
    static let switchLabel = "Show all settings"
    static let basicLine = "Basic view: the settings most people change."
    static let allLine = "All settings, with rarely used ones under Advanced."
    /// Beside a search result for a row Basic leaves out. Opening it switches to All settings.
    static let hiddenByBasic = "In All settings"
}

enum SettingsHubCategory: String, CaseIterable, Identifiable, Sendable {
    case general, ai, glasses, meetings, dictation, voice, work, privacy, pet, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .ai: "AI and accounts"
        case .glasses: "Glasses, phone and web"
        case .meetings: "Meetings"
        case .dictation: "Dictation"
        case .voice: "Transcription and voice"
        case .work: "Work and agents"
        case .privacy: "Privacy and permissions"
        case .pet: "Pet"
        case .system: "System and updates"
        }
    }
    /// SF Symbols, all in macOS 14.
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .ai: "sparkles"
        case .glasses: "eyeglasses"
        case .meetings: "calendar"
        case .dictation: "mic"
        case .voice: "waveform"
        case .work: "briefcase"
        case .privacy: "lock"
        case .pet: "face.smiling"
        case .system: "arrow.triangle.2.circlepath"
        }
    }
    /// The line under the category title.
    var blurb: String {
        switch self {
        case .general: "How COS Control opens, its shortcut, Today and the setup guide."
        case .ai: "The AI apps COS works through, your keys and the models behind Work."
        case .glasses: "Pair your glasses, open COS on your phone, and how videos reach this Mac."
        case .meetings: "Recording, the meeting assistant, live cues and your meeting library."
        case .dictation: "Type by voice into any Mac app: shortcuts, sounds, text and AI polish."
        case .voice: "The engines and models that turn speech into text on this Mac."
        case .work: "Sessions, Work chat, background jobs, folders and the morning brief."
        case .privacy: "What COS can use on this Mac. Each permission turns on one feature."
        case .pet: "The session pet: its character, size and motion."
        case .system: "The COS server on this Mac, app updates, and checks when something is off."
        }
    }
}

struct SettingsHubGroup: Identifiable, Equatable, Sendable {
    let id: String
    let category: SettingsHubCategory
    let title: String
    /// One line on what the group holds: the rail's tooltip.
    var blurb: String = ""
    var anchor: String { SettingsHub.anchor(id) }
}

struct SettingsHubItem: Identifiable, Equatable, Sendable {
    /// Where a row renders. `group`: in its group's card. `topStrip`: above every category (the update banner, the
    /// recording card, notices, the Dock notice, Finish setup, Get started), listed under the group it belongs to.
    /// `outside`: a menu, the pet's menu or a live-work surface (inventory 3.11), never drawn in the hub.
    enum Mount: Sendable { case group, topStrip, outside }
    let id: String
    let label: String
    let detail: String
    /// The inventory's verbatim label, so a renamed setting is still found by its old name.
    let old: String
    let group: String?
    let advanced: Bool
    let mount: Mount
    let keywords: [String]
    /// The label this row had on the page before the hub, when it was renamed (SettingsHubCatalog.formerLabels).
    var formerLabel: String? { SettingsHubCatalog.formerLabels[id] }
    init(_ id: String, _ label: String, _ detail: String, old: String, group: String?, advanced: Bool, mount: Mount, keywords: [String] = []) {
        self.id = id; self.label = label; self.detail = detail; self.old = old
        self.group = group; self.advanced = advanced; self.mount = mount; self.keywords = keywords
    }
}

enum SettingsHubCatalog {
    static let groups: [SettingsHubGroup] = [
        .init(id: "general.app", category: .general, title: "App", blurb: "Login, Dock, shortcut, time format and look."),
        .init(id: "general.home", category: .general, title: "Activity home", blurb: "How Activity opens and what Today does."),
        .init(id: "general.guide", category: .general, title: "Setup guide", blurb: "Step-by-step setup and the Finish setup card."),
        .init(id: "ai.apps", category: .ai, title: "Your AI apps", blurb: "Claude Code, Codex and Cursor on this Mac."),
        .init(id: "ai.local", category: .ai, title: "Local model", blurb: "An Ollama model that runs on this Mac."),
        .init(id: "ai.decision", category: .ai, title: "Decision models", blurb: "Jev or SubQ, for Work suggestions, done checks, Work search and ⌘K."),
        .init(id: "ai.keys", category: .ai, title: "Your own key", blurb: "Answer on your own API key, under a daily cap."),
        .init(id: "ai.search", category: .ai, title: "Search", blurb: "Find messages by meaning."),
        // 0.5.387: Phone and web first, so the QR the iPhone Camera reads is still the first on the page (Miles 2026-11-04).
        .init(id: "glasses.phone", category: .glasses, title: "Phone and web", blurb: "COS in your phone's browser, and approvals from your phone."),
        .init(id: "glasses.devices", category: .glasses, title: "Devices", blurb: "Tailscale, pairing and the glasses app."),
        .init(id: "glasses.video", category: .glasses, title: "Video uploads", blurb: "Videos sent from the phone to this Mac."),
        .init(id: "meetings.recording", category: .meetings, title: "Recording", blurb: "Live transcript, record suggestions and the recording notice."),
        .init(id: "meetings.assistant", category: .meetings, title: "Meeting assistant", blurb: "The model that answers when you ask during a meeting."),
        .init(id: "meetings.cues", category: .meetings, title: "Live cues", blurb: "Short prompts on the glasses during a meeting, and their limits."),
        .init(id: "meetings.library", category: .meetings, title: "Library and sync", blurb: "Where meetings are kept, sync and unsaved recordings."),
        .init(id: "meetings.fireflies", category: .meetings, title: "Fireflies import", blurb: "Bring Fireflies meetings into your library."),
        .init(id: "dictation.dictation", category: .dictation, title: "Dictation", blurb: "Turn dictation on and choose its engine."),
        .init(id: "dictation.microphone", category: .dictation, title: "Microphone", blurb: "The microphone dictation uses."),
        .init(id: "dictation.shortcuts", category: .dictation, title: "Shortcuts", blurb: "The keys that start, stop and fix a dictation."),
        .init(id: "dictation.sounds", category: .dictation, title: "Sounds and audio", blurb: "Start and stop sounds, and other apps' audio."),
        .init(id: "dictation.text", category: .dictation, title: "Text", blurb: "How COS writes what you say."),
        .init(id: "dictation.polish", category: .dictation, title: "AI polish", blurb: "Claude cleans up a dictation before or after it lands."),
        .init(id: "dictation.history", category: .dictation, title: "History", blurb: "How long dictations stay on this Mac."),
        .init(id: "voice.setup", category: .voice, title: "Voice setup", blurb: "Local transcription and how much your Mac can run."),
        .init(id: "voice.models", category: .voice, title: "Models", blurb: "The models for live preview, saved meetings and checks."),
        .init(id: "voice.performance", category: .voice, title: "Performance", blurb: "GPU use and playback cleanup."),
        .init(id: "work.sessions", category: .work, title: "Sessions", blurb: "Your Claude, Codex and Cursor sessions in Activity."),
        .init(id: "work.chat", category: .work, title: "Work chat", blurb: "How Work plans and sends."),
        .init(id: "work.reach", category: .work, title: "COS reaching out", blurb: "What COS tells you about on its own, when it may interrupt, and your reminders."),
        .init(id: "work.background", category: .work, title: "Background", blurb: "Replies that keep running after the phone app closes."),
        .init(id: "work.folders", category: .work, title: "Folders and notes", blurb: "Where your AI apps work and where COS reads notes."),
        .init(id: "work.brief", category: .work, title: "Morning brief", blurb: "A daily brief in your inbox."),
        .init(id: "work.domains", category: .work, title: "Task folders", blurb: "The areas your tasks are grouped by."),
        .init(id: "work.fences", category: .work, title: "Paused threads", blurb: "Threads COS stopped writing to. Shows only when one exists."),
        .init(id: "privacy.permissions", category: .privacy, title: "Permissions", blurb: "What COS can use on this Mac. Each permission turns on one feature."),
        .init(id: "pet.pet", category: .pet, title: "Session pet", blurb: "Turn the pet on, and its size and motion."),
        .init(id: "pet.characters", category: .pet, title: "Characters", blurb: "Pick a character or install your own."),
        .init(id: "system.server", category: .system, title: "Server", blurb: "Status, restart and updates for the COS server."),
        .init(id: "system.updates", category: .system, title: "App updates", blurb: "COS Control's version and updates."),
        .init(id: "system.troubleshooting", category: .system, title: "Troubleshooting", blurb: "Checks, repair, logs and the support report."),
    ]

    /// Rows the hub adds that the inventory does not list (it is the hub's own rollback).
    static let extras: [SettingsHubItem] = [
        // 0.5.431: the Mac recording's microphone track (MacRecordingMic), default on. A hub row, not an inventory row.
        .init("MIC-01", "Record my microphone", "Mac recordings keep your voice on its own track beside what the Mac plays. Off records the other participants only.", old: "", group: "meetings.recording",
              advanced: false, mount: .group, keywords: ["microphone", "my voice", "mic", "mac recording"]),
        // PH plan P1 (2026-11-07): macOS Calendar through EventKit, for prep, Today and Drop it pings. Off until Connect is
        // tapped; nothing is picked after the grant (Sources/CalendarSource.swift). A hub row, not an inventory row.
        .init("CAL-01", "Calendars", "Read the calendars on this Mac (Exchange, iCloud, Google, subscribed) for prep, Today and pings. Stays on this Mac. You pick which count.", old: "", group: "general.home",
              advanced: false, mount: .group, keywords: ["calendar", "calendars", "eventkit", "google calendar", "exchange", "icloud", "ics", "meetings", "prep"]),
        // 0.5.379: the Today summary switch, the server's (GET and POST /api/today/brief/settings), with Control Web's copy.
        // Shown on a server that has the summary (6.99.26 or later). A hub row, not an inventory row.
        .init("TS-01", "Write the Today summary with a model", "Sonnet writes two or three sentences on Today about what your sessions add up to. Off unless you turn it on.", old: "", group: "general.home",
              advanced: false, mount: .group, keywords: ["today", "summary", "brief", "sonnet", "model", "headline", "refresh"]),
        // 0.5.380 (server 7.0.5): Summaries per day, the server's daily cap for the Today summary (GET and PUT
        // /api/today/brief/settings/cap), 1 to 100, default 100. Shown on a server that has it. A hub row, not an inventory row.
        .init("TS-02", "Summaries per day", "At most this many new Today summaries a day, Refresh included. 1 to 100.", old: "", group: "general.home",
              advanced: false, mount: .group, keywords: ["today", "summary", "summaries", "cap", "limit", "per day", "daily"]),
        // 0.5.380 (server 7.0.5, Miles decision 2b): Extra folders for previews, the folders a session's linked or sent files may
        // also open from (GET and POST /api/preview-folders/settings). Empty by default. Shown on a server that has it. A hub
        // row, not an inventory row.
        .init("PF-01", "Extra folders for previews", "Folders a session's linked or sent files may also open from, besides its own project folder. Empty unless you add one.", old: "", group: "work.sessions",
              advanced: false, mount: .group, keywords: ["previews", "preview", "folders", "extra folders", "files", "images", "quick look", "worktrees", "session files"]),
        .init("JV-13", "Find sessions by meaning", "After you say yes, each ⌘K search sends your words, plus session titles and the start of first prompts, to the model that decides search. Emails, links, home-folder paths and key-shaped text are removed first. Shown with Today home on and a server that supports it.", old: "", group: "ai.decision", advanced: false, mount: .group,
              keywords: ["meaning", "command k", "sessions", "consent", "jev", "subq"]),
        // 0.5.367 (server 6.99.3): Open COS on your phone, the QR and code that sign the phone's browser in to Control Web. The
        // web page's sign-in error names it. A hub row, not an inventory row.
        .init("UT-29", "Open COS on your phone", "Point your phone's camera here. Its browser opens COS already signed in.", old: "", group: "glasses.phone",
              advanced: false, mount: .group, keywords: ["phone", "browser", "sign in", "web", "qr", "control web", "safari", "sign-in code", "login"]),
        // Server 6.99.31 (COS_WEB_KEY_AUTHORITY, default off): Phone approvals, the Touch ID key that enrolls a phone for web
        // approvals. Drawn only while the server says the flag is on (Sources/WebKeyViews.swift). A hub row, not an inventory row.
        // 0.5.387 (Miles 2026-11-09, lane D2): Sign out every browser, the server's POST /api/web-session/revoke-all through the
        // helper's web-revoke-all. Under Open COS on your phone, in Basic and All, hidden with the phone sign-in on a server without it.
        .init("WB-01", "Sign out every browser", "Ends every Control Web sign-in on phones and browsers. You can sign in again from here.", old: "", group: "glasses.phone",
              advanced: false, mount: .group, keywords: ["sign out", "browser", "phone", "revoke", "log out", "control web", "sessions", "everywhere"]),
        .init("PK-01", "Phone approvals", "Approve agent actions with your iPhone's passkey and user verification on one of your Apple devices. Touch ID on this Mac enrolls the phone.", old: "", group: "glasses.phone",
              advanced: false, mount: .group, keywords: ["phone key", "approvals", "approve", "touch id", "enroll", "revoke", "web key", "passkey"]),
        // Option A (lead 2026-11-11 21:31): the switch that turns phone approvals on for one phone, or off. Full Settings only:
        // deliberately NOT in basicIDs. Its words are PhoneApprovalsSwitch.label and detail (Sources/WebKeyCore.swift).
        .init("PK-02", "Turn on phone approvals", "Off unless you turn it on. Lets one of your iPhones approve agent actions. Restarts the server.", old: "", group: "glasses.phone",
              advanced: false, mount: .group, keywords: ["phone approvals", "approve from phone", "web key", "certificate", "tailscale https", "switch"]),
        // 0.5.371 (server Drop it P1): the one Drop it switch, off by default, shown only for a server that has Drop it. A hub row, not
        // an inventory row. Its words are DropIt.settingLabel and settingDetail (Sources/DropIt.swift).
        .init("DROP-01", "Drop it", "A pinned COS chat at the top of Messages. Type a thought, an ask or a reminder, and COS files it and texts back. ⌘K's File to Work becomes Drop it.", old: "", group: "work.chat",
              advanced: false, mount: .group, keywords: ["drop", "drop it", "cos chat", "pinned", "inbox", "file to work", "capture", "quick capture", "note", "reminder"]),
        // 0.5.372 (server Drop it P2, 6.99.11): COS reaching out, the same rows as COS Control Web. Shown only while Drop it is on
        // and the server answers GET /api/drops/settings/p2 (Sources/DropItP2Views.swift draws them). Hub rows, not inventory rows.
        .init("REACH-01", "Pings", "Turn off to keep COS from posting on its own. Reminders and follow-ups on your drops still come.", old: "", group: "work.reach", advanced: false, mount: .group,
              keywords: ["ping", "pings", "interrupt", "cos reaching out", "proactive"]),
        .init("REACH-02", "Interruptions a day", "On a weekday. Reminders do not count.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["ping", "interrupt", "limit", "cap", "per day"]),
        .init("REACH-03", "From one kind a day", "Interruptions from one kind a day.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["ping", "interrupt", "limit", "per kind"]),
        .init("REACH-04", "Minutes between", "The shortest gap between two interruptions.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["ping", "interrupt", "gap", "spacing"]),
        .init("REACH-05", "Quiet hours", "No interruption and no new work ping from the first time. What waited posts as one item after the second.", old: "", group: "work.reach", advanced: false, mount: .group,
              keywords: ["quiet hours", "do not disturb", "evening", "night"]),
        .init("REACH-06", "Weekends are quiet", "No interruptions on Saturday and Sunday.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["quiet hours", "weekend", "do not disturb"]),
        .init("REACH-07", "First interruption", "The earliest a weekday interruption comes.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["morning", "first ping", "earliest"]),
        .init("REACH-08", "What COS pings about", "Each lands in the COS chat.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["ping", "meeting prep", "agents", "follow-ups", "stale threads", "signals"]),
        .init("REACH-09", "Ping me about", "A ping that mentions one of these may interrupt you, even when its kind stays in the chat. Words, matched whole.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["steer", "keywords", "topics", "ping me about"]),
        .init("REACH-10", "Leave alone", "A ping that mentions one of these is not posted. Your reminders and follow-ups always are.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["steer", "mute", "leave alone", "ignore"]),
        .init("REACH-11", "Follow-ups on your drops", "One line under the drop when what it became resolves.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["follow-ups", "resolved", "card done", "handoff", "session replied"]),
        .init("REACH-12", "Weekly check-in", "COS asks what you do not want to forget this week. Your reply becomes a reminder.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["check-in", "weekly", "monday"]),
        .init("REACH-13", "Default reminder time", "What a day alone means, and the time for Tomorrow and Monday.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["reminder", "default time", "remind me"]),
        .init("REACH-14", "Snooze for", "How long Snooze waits.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["reminder", "snooze"]),
        .init("REACH-15", "Notify me about reminders", "A reminder notifies you at any hour. Off, it only lands in the COS chat.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["reminder", "notification", "notifications", "banner"]),
        .init("REACH-16", "Show reminders on the glasses", "For the glasses build that shows COS on the lens.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["reminder", "glasses", "lens", "g2"]),
        .init("REACH-17", "Which may interrupt", "The rest land in the COS chat without a notification.", old: "", group: "work.reach", advanced: true, mount: .group,
              keywords: ["notification", "notifications", "banner", "interrupt"]),
        .init("HUB-CL", "Use classic Settings", "Show the earlier one-page Settings in Activity.", old: "", group: "general.app", advanced: true, mount: .group,
              keywords: ["classic", "old settings", "rollback", "one page"]),
        // 0.5.402 (Miles 2026-11-16 23:39): Amber is the default look, Espresso the earlier one. Kept on this Mac only.
        .init("HUB-LK", "Look", "Amber is the default. Espresso is the earlier look. Kept on this Mac only.", old: "", group: "general.app", advanced: false, mount: .group, keywords: ["look", "theme", "amber", "espresso", "colour", "color"]),
        // 0.5.362 (server API v3, live cues modes): the cue mode, grounding and the general cue limits. They show only for a server
        // that answers API v3, and the six limits only while the mode searches the web. Added here, not to the inventory.
        .init("HUB-CM", "Cue mode", "Focused, General or All. General and All search the web for public context and need Public topics on.", old: "", group: "meetings.cues",
              advanced: false, mount: .group, keywords: ["focused", "general cues", "insight", "web", "public topics", "mode"]),
        .init("HUB-CG", "Grounded cues", "Check each cue against your past meetings, notes and files, and cite what it used.", old: "", group: "meetings.cues",
              advanced: false, mount: .group, keywords: ["grounding", "sources", "classic"]),
        .init("HUB-GB", "General bar", "Lower gives more general cues. Higher gives fewer.", old: "", group: "meetings.cues",
              advanced: true, mount: .group, keywords: ["general cues", "trigger"]),
        .init("HUB-GI", "General check gap", "The shortest time between two checks for something worth a general cue.", old: "", group: "meetings.cues",
              advanced: true, mount: .group, keywords: ["general cues", "interval"]),
        .init("HUB-GA", "Topic checks per meeting", "The most topic checks one meeting can get.", old: "", group: "meetings.cues",
              advanced: true, mount: .group, keywords: ["general cues", "attempts"]),
        .init("HUB-GM", "General cues per meeting", "The most general cues one meeting can get.", old: "", group: "meetings.cues",
              advanced: true, mount: .group, keywords: ["insight", "maximum"]),
        .init("HUB-GT", "Daily topic checks", "The most topic checks general cues can run in one day.", old: "", group: "meetings.cues",
              advanced: true, mount: .group, keywords: ["general cues", "daily cap"]),
        .init("HUB-GW", "Daily web searches", "The most web searches general cues can run in one day.", old: "", group: "meetings.cues",
              advanced: true, mount: .group, keywords: ["general cues", "daily cap", "search"]),
        .init("HUB-GU", "General cue usage", "Today's topic checks and web searches, and when general cues start again after a pause.", old: "", group: "meetings.cues",
              advanced: true, mount: .group, keywords: ["general cues", "breaker"]),
    ]

    /// Every inventory row, in the inventory's order (section 3). Labels and descriptions are the inventory's new copy.
    static let items: [SettingsHubItem] = [
        .init("G-01", "Open at login", "Start COS Control when you log in.", old: "Launch COS Control at login", group: "general.app", advanced: false, mount: .group, keywords: ["login", "startup", "launch"]),
        .init("G-02", "Menu bar only", "Hides the Dock icon. The menu bar icon stays; opening the app shows Activity.", old: "Show in menu bar only", group: "general.app", advanced: false, mount: .group, keywords: ["dock", "menu bar", "hide"]),
        .init("H-08", "Dock notice", "One-time note after an upgrade: keep the Dock icon or go menu bar only.", old: "\"COS Control is in the Dock now.\" Menu bar only / Keep", group: "general.app", advanced: false, mount: .topStrip),
        .init("G-03", "Activity shortcut", "Opens Activity from any app.", old: "Open Activity with {chord} · Record / Cancel · Off", group: "general.app", advanced: false, mount: .group, keywords: ["hotkey", "keyboard shortcut", "chord"]),
        .init("UT-25", "Time format", "How times show in Meetings and Speakers.", old: "Advanced · Clock (12-hour / 24-hour)", group: "general.app", advanced: false, mount: .group, keywords: ["clock", "12-hour", "24-hour"]),
        .init("H-09", "Get started", "Opens first-time setup. Shows until COS is set up.", old: "Get started with COS", group: "general.app", advanced: false, mount: .topStrip),
        .init("WK-06", "Today home", "Activity opens on Today: what needs you, what is running and what is next.", old: "New Today home", group: "general.home", advanced: false, mount: .group, keywords: ["today home"]),
        .init("WK-07", "Fold evenings and weekends", "From 6 PM to 6 AM and on weekends, Today folds what can wait under For tomorrow.", old: "Quiet hours on Today", group: "general.home", advanced: false, mount: .group, keywords: ["quiet hours", "evening", "weekend", "for tomorrow"]),
        .init("WK-08", "Work runs from Today", "Prep me and Ask start Work runs, up to 20 a day. Off: Ask files to the Work inbox.", old: "Start Work runs from Today", group: "general.home", advanced: false, mount: .group),
        .init("SG-01", "Setup guide", "Step-by-step setup for your AI, voice, glasses and permissions.", old: "Setup guide · {summary} row; card header \"Setup guide\" + Done", group: "general.guide", advanced: false, mount: .group, keywords: ["onboarding", "wizard", "welcome"]),
        .init("SG-15", "Finish setup card", "A progress card at the top until every step is done or skipped.", old: "Finish setup · N of M, progress bar, Next line, Continue setup, Hide", group: "general.guide", advanced: false, mount: .topStrip),
        .init("SG-14", "Show setup card", "Show or hide the Finish setup card.", old: "Hide setup guide / Show Finish setup at the top again", group: "general.guide", advanced: false, mount: .group),
        .init("SG-07", "Sessions step", "The guide step that turns on Show AI sessions.", old: "Show your AI sessions row (Turn on)", group: "general.guide", advanced: false, mount: .group),
        .init("SG-08", "Continue step", "The guide step that turns on Continue sessions.", old: "Continue agent threads row (Turn on)", group: "general.guide", advanced: false, mount: .group),
        .init("SG-09", "Work suggestions step", "The guide step that checks your Jev or SubQ key.", old: "Work suggestions row (opens Decision models, Check)", group: "general.guide", advanced: false, mount: .group),
        .init("SG-10", "Permissions step", "The guide step that opens Permissions.", old: "Permissions row (opens Permissions)", group: "general.guide", advanced: false, mount: .group),
        .init("SG-03", "Claude, Codex, Cursor", "Install and sign in to the AI apps COS works through.", old: "Your AI rows (Claude Code, Codex, Cursor Agent): Get X, Copy, Sign in, Open Terminal again, Stop waiting, Check again, Skip for now / Set up now, Pass to X", group: "ai.apps", advanced: false, mount: .group, keywords: ["claude code", "codex", "cursor", "sign in"]),
        .init("ST-24", "AI apps", "Shows whether Claude, Codex and Cursor are ready.", old: "Agent CLIs (Claude ✓ · Codex ✓ · Cursor ✓) + detail line", group: "ai.apps", advanced: false, mount: .group),
        .init("ST-25", "Cursor Agent", "Shows whether Cursor is installed and signed in.", old: "Cursor CLI", group: "ai.apps", advanced: false, mount: .group),
        .init("UT-20", "Open Cursor", "Opens Cursor on your work folder.", old: "Open Cursor", group: "ai.apps", advanced: false, mount: .group),
        .init("SG-04", "Ollama", "Get or open Ollama to run a model on this Mac.", old: "Ollama row: Get Ollama / open Ollama, Skip for now", group: "ai.local", advanced: false, mount: .group, keywords: ["ollama", "local llm"]),
        .init("ST-26", "Ollama", "Shows the local model in use.", old: "Ollama {model}", group: "ai.local", advanced: false, mount: .group),
        .init("UT-08", "Local model", "Newest changes when you pull a model. Pick one to keep it.", old: "Local model + Apply (Automatic (newest pull) / pulled tags / pin \"not pulled\")", group: "ai.local", advanced: false, mount: .group, keywords: ["ollama", "pin model"]),
        .init("JV-01", "Provider in use", "Session suggestions, completion checks and Work search. Errors never switch the provider.", old: "Decision models (provider summary)", group: "ai.decision", advanced: false, mount: .group),
        .init("JV-02", "Default provider", "The provider every Work decision uses unless you pick another.", old: "Default (Server default / Jev / SubQ)", group: "ai.decision", advanced: false, mount: .group),
        .init("JV-08", "SubQ key", "COS checks the key with SubQ, then saves it on the server. Saving does not turn SubQ on.", old: "SubQ key status, field (SubQ API key / Replace SubQ key), Save key, note", group: "ai.decision", advanced: true, mount: .group, keywords: ["subq", "api key"]),
        .init("JV-09", "Remove SubQ key", "Delete the saved SubQ key from the server.", old: "Remove saved SubQ key", group: "ai.decision", advanced: true, mount: .group),
        .init("JV-10", "Jev key status", "Shows whether the Jev key works, and any pause after errors.", old: "Jev key status, problem, \"Paused after repeated errors until …\"", group: "ai.decision", advanced: true, mount: .group),
        .init("JV-11", "Jev key", "Get a key at typesafe.ai. Meeting intake always uses Jev, whatever you pick above.", old: "Jev key field (TypeSafe API key / Replace key) + Save, typesafe.ai note", group: "ai.decision", advanced: true, mount: .group, keywords: ["typesafe", "api key", "jev"]),
        .init("JV-12", "Remove Jev key", "Delete the saved Jev key from the server.", old: "Remove saved key", group: "ai.decision", advanced: true, mount: .group),
        .init("JV-03", "Session suggestions", "The provider that suggests Continue, Fork or New.", old: "Session suggestions (Use default / Jev / SubQ) + effective line + needs-key line", group: "ai.decision", advanced: true, mount: .group),
        .init("JV-04", "Completion checks", "The provider that checks whether a reply finished the task.", old: "Completion checks", group: "ai.decision", advanced: true, mount: .group),
        .init("JV-05", "Work and ⌘K search", "The provider that searches Work by meaning, and finds sessions by meaning in ⌘K.", old: "Work search", group: "ai.decision", advanced: true, mount: .group),
        .init("JV-06", "Refresh providers", "Read the provider settings from the server again.", old: "Refresh decision settings", group: "ai.decision", advanced: true, mount: .group),
        .init("JV-07", "SubQ data retention", "SubQ is a public preview. Steps on SubQ send it their context, kept forever by default.", old: "SubQ preview and retention text + SubQ data retention link", group: "ai.decision", advanced: true, mount: .group),
        .init("KL-01", "Answer with your own key", "Answer with your own API key under a daily cap. Off uses your AI plan.", old: "Answer with your own key, plus on/off line", group: "ai.keys", advanced: false, mount: .group, keywords: ["byok", "api key", "openrouter", "anthropic", "openai", "spend cap"]),
        .init("KL-04", "Key details", "Each key's cap, spend and limits.", old: "Per key: key line, cap line, no-provider-limit line, local-first line, glasses hint", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-06", "Key model", "The model this key answers with.", old: "Model (per key)", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-07", "Use for answers", "Send your answers to this key.", old: "Use for answers", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-08", "Daily cap", "The most this key can spend in a day, from $0.01 to $1000.", old: "Daily cap (USD) + Set cap", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-05", "Resume key", "Clear the pause after repeated errors.", old: "Reset pause", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-09", "Remove key", "Delete this key and its profile from this Mac.", old: "Remove (per key); confirm \"Remove this key?\"", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-10", "Key provider", "Where the new key comes from: OpenRouter, Anthropic or OpenAI.", old: "Key from", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-11", "Paste key", "Paste a key from the clipboard. COS clears the clipboard.", old: "Paste key", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-12", "New key cap", "The daily cap for the key you are adding.", old: "Cap $ field", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-13", "Save key", "Check and save the pasted key.", old: "Save key", group: "ai.keys", advanced: false, mount: .group),
        .init("KL-14", "Remove all keys", "Delete every saved key from this Mac.", old: "Remove all keys (confirm)", group: "ai.keys", advanced: true, mount: .group),
        .init("KL-15", "Save spend ledger", "Save the spend ledger to Downloads before keys are removed.", old: "Save the spend ledger to Downloads first", group: "ai.keys", advanced: true, mount: .group),
        .init("KL-03", "Remove saved keys", "Delete keys left on this Mac while your own key is off.", old: "Saved keys line + Remove saved keys (confirm)", group: "ai.keys", advanced: true, mount: .group),
        .init("KL-02", "Remove keys to downgrade", "An older server cannot use saved keys. Remove them to install it.", old: "Downgrade line + Remove saved keys and continue (confirm)", group: "ai.keys", advanced: true, mount: .group),
        .init("OUT-07", "Search by meaning", "Find messages by meaning. Each search uses model tokens.", old: "Meaning (search messages by meaning; also \"Turn it on\")", group: "ai.search", advanced: false, mount: .group, keywords: ["semantic", "meaning"]),
        .init("SG-02", "Your devices", "Choose Just my Mac, or My Mac and glasses.", old: "Your devices: Just my Mac / My Mac and glasses", group: "glasses.devices", advanced: false, mount: .group),
        .init("SG-11", "Connect glasses", "Set up Tailscale on both devices, then pair with a code.", old: "Glasses: Tailscale on this Mac (Get Tailscale / Open Tailscale), Tailscale on your iPhone (QR), Connect your glasses (pairing QR, code, Show a new code, Try…", group: "glasses.devices", advanced: false, mount: .group, keywords: ["tailscale", "pair", "qr code", "iphone", "scan code", "scan", "pairing code"]),
        .init("SG-12", "Pair on home Wi-Fi", "Let a phone on this Wi-Fi pair for 10 minutes. Use it at home only.", old: "Allow pairing on this Wi-Fi (home only)", group: "glasses.devices", advanced: false, mount: .group),
        .init("SG-13", "Glasses app", "Get the COS app for your glasses.", old: "The COS app for your glasses", group: "glasses.devices", advanced: false, mount: .group),
        .init("UT-21", "Copy pairing token", "Copies the pairing token. Anyone with it can reach COS on this Mac.", old: "Copy Pairing Token", group: "glasses.devices", advanced: true, mount: .group, keywords: ["token", "pairing token", "clipboard"]),
        .init("H-04", "Reset message count", "Live messages start again at #1. History stays in Archive.", old: "\"Archive live messages and start numbering at #1\" (archivebox icon), confirm \"Reset live message count?\" / \"Reset count\"", group: "glasses.devices", advanced: true, mount: .group, keywords: ["archive", "message number", "era"]),
        .init("UT-09", "Reliable video uploads", "Beta. Sends videos in chunks that resume after a restart.", old: "Reliable video uploads (beta) + Apply", group: "glasses.video", advanced: true, mount: .group),
        .init("ST-10", "Video uploads", "Uploads in progress and finished uploads waiting for the phone.", old: "Video uploads; \"Sideload or a killed upload can sit here for 4 hours and block Repair.\"; completed receipts await acknowledgment", group: "glasses.video", advanced: false, mount: .group),
        .init("UT-10", "Clear stuck uploads", "Cancel uploads that stopped sending. Uploads still sending stay.", old: "Clear stranded; confirm \"Clear stranded video uploads?\"", group: "glasses.video", advanced: false, mount: .group),
        .init("MT-01", "Live transcript", "Shows a glasses meeting at the top of Meetings while it records. Off reads nothing.", old: "Show live meeting transcript", group: "meetings.recording", advanced: false, mount: .group, keywords: ["live transcript"]),
        .init("MT-03", "Suggest recording", "Offers to record when Zoom, Teams or Meet uses the microphone. COS never starts or stops it.", old: "Suggest recording when a meeting starts", group: "meetings.recording", advanced: false, mount: .group),
        .init("MT-04", "Apps to watch", "Choose which meeting apps get the suggestion.", old: "Zoom / Microsoft Teams / Google Meet", group: "meetings.recording", advanced: false, mount: .group),
        .init("MT-05", "Google Meet access", "Google Meet in a browser needs Accessibility. Until then COS watches Zoom and Teams only.", old: "Google Meet needs Accessibility note", group: "meetings.recording", advanced: false, mount: .group),
        .init("MT-06", "Never suggest for", "Apps you told COS to stop suggesting. Remove one to undo.", old: "Never for {app} + Remove", group: "meetings.recording", advanced: false, mount: .group),
        .init("MT-02", "Recording notice", "The next Mac recording shows what COS records and asks once more.", old: "Show the recording notice again", group: "meetings.recording", advanced: false, mount: .group),
        .init("ST-14", "Live meeting audio", "Shows whether each live meeting's audio is reaching COS.", old: "Per live meeting audio row and caption", group: "meetings.recording", advanced: false, mount: .group),
        .init("ST-15", "Meeting alerts", "Alerts are off for COS Control. Open Notification settings to fix.", old: "Meeting alerts \"Off for COS Control\" + Notification settings", group: "meetings.recording", advanced: false, mount: .group),
        .init("MA-01", "Assistant model", "Answers when you ask during a meeting. Sonnet by default; other chats keep their models.", old: "Meeting assistant · Model", group: "meetings.assistant", advanced: false, mount: .group),
        .init("MA-02", "Web lookup", "Shows whether the assistant can search the public web.", old: "\"Public web lookup uses …\" / \"Public web lookup unavailable: …\"", group: "meetings.assistant", advanced: false, mount: .group),
        .init("MA-05", "Home city", "Where fact checks start. City and state, no street.", old: "Home city field (Austin, TX) + Save; effective line; refusal", group: "meetings.assistant", advanced: false, mount: .group),
        .init("MA-03", "Unavailable models", "Models you cannot pick right now, and why.", old: "Unavailable models (N)", group: "meetings.assistant", advanced: false, mount: .group),
        .init("MA-04", "Refresh models", "Check again which models are connected.", old: "Refresh connected models", group: "meetings.assistant", advanced: false, mount: .group),
        .init("MA-06", "Live cues", "Short prompts during a meeting. Needs a Jev or SubQ key.", old: "Live cues switch, state line, note", group: "meetings.cues", advanced: false, mount: .group, keywords: ["cues", "jev", "subq"]),
        .init("MA-07", "Cue key", "Live cues need a Jev or SubQ key, under AI and accounts.", old: "Add a Jev or SubQ key / Check again", group: "meetings.cues", advanced: false, mount: .group),
        .init("MA-13", "Glasses switch", "Cues also need Live Cues on in the glasses app.", old: "\"Cues also need Live Cues on in the glasses app.\"", group: "meetings.cues", advanced: false, mount: .group),
        .init("MA-08", "Cue bar", "Lower gives more cues. Higher gives fewer.", old: "Bar slider (More cues / Fewer cues)", group: "meetings.cues", advanced: true, mount: .group),
        .init("MA-09", "Cues per meeting", "The most cues one meeting can get.", old: "Max cues per meeting", group: "meetings.cues", advanced: true, mount: .group),
        .init("MA-10", "Gap between cues", "The shortest time between two cues.", old: "Minimum gap between cues", group: "meetings.cues", advanced: true, mount: .group),
        .init("MA-11", "Daily writer calls", "The most cue writer calls in one day.", old: "Daily writer limit", group: "meetings.cues", advanced: true, mount: .group),
        .init("MA-12", "Cue usage", "Today's cue use and save progress.", old: "Saving… line, limits note, today's usage line", group: "meetings.cues", advanced: true, mount: .group),
        .init("UT-16", "Meetings folder", "Choose your meetings folder, or one that holds several.", old: "Meetings Library; guidance confirm \"Meetings Library\" Choose Again / View Examples / Skip for Now", group: "meetings.library", advanced: false, mount: .group, keywords: ["meetings library", "operations folder"]),
        .init("ST-29", "Library status", "Where your meetings are and how many COS found.", old: "Meetings library path, layout and count; library warning", group: "meetings.library", advanced: false, mount: .group),
        .init("ST-16", "Meeting sync", "Where each meeting is in sync right now.", old: "Meeting sync, up to 4 meeting rows, \"+N more\", meeting-work caption", group: "meetings.library", advanced: false, mount: .group),
        .init("ST-17", "Sync now", "Run meeting sync now.", old: "Run sync now", group: "meetings.library", advanced: false, mount: .group),
        .init("ST-20", "Save status", "Meetings waiting to save, or retrying.", old: "Finalization recovery / Library save (Repair required, N retrying, N pending)", group: "meetings.library", advanced: false, mount: .group),
        .init("ST-21", "Unsaved recordings", "Recordings that never became meetings. Save or recover them before they expire.", old: "Retained captures, caption, \"A retained server session does not mean...\"", group: "meetings.library", advanced: false, mount: .group),
        .init("ST-22", "Recover recordings", "Turn unsaved recordings into meetings. The files are kept.", old: "Recover all (confirm \"Recover all unsaved captures?\") and Recover per capture", group: "meetings.library", advanced: false, mount: .group),
        .init("ST-23", "Save recordings", "Save live recordings that have a transcript, like Stop on the phone.", old: "Save all (confirm \"Save still-live captures as meetings?\") and Save per capture", group: "meetings.library", advanced: false, mount: .group),
        .init("ST-18", "Early sync", "Set on the server.", old: "Early meeting sync (Off / Ready / Claiming / Final sync pending / verified / Workspace update required)", group: "meetings.library", advanced: true, mount: .group),
        .init("UT-05", "Fast preview", "Quick meeting text first, then the final transcript.", old: "Meeting Turbo preview + Apply", group: "meetings.library", advanced: true, mount: .group),
        .init("ST-08", "Fast preview status", "Shows whether fast preview is on.", old: "Meeting preview", group: "meetings.library", advanced: true, mount: .group),
        .init("OUT-01", "Fireflies key", "Save, check or remove your Fireflies API key.", old: "FIREFLIES: key summary, \"Paste your Fireflies API key\" + Save, Check, Remove key (confirm \"Remove the Fireflies key?\")", group: "meetings.fireflies", advanced: false, mount: .group, keywords: ["fireflies", "api key"]),
        .init("OUT-02", "Import past meetings", "Bring in past Fireflies meetings by date range.", old: "BRING THEM IN: How far back, Plan, Import now, plan line", group: "meetings.fireflies", advanced: false, mount: .group),
        .init("OUT-03", "Keep importing", "Bring in new Fireflies meetings as they arrive.", old: "Keep bringing in new meetings + budget line", group: "meetings.fireflies", advanced: false, mount: .group),
        .init("DI-01", "Dictate into Mac apps", "Type by voice into any Mac app. Transcribed on this Mac with your dictionary.", old: "Dictate into Mac apps, plus explainer", group: "dictation.dictation", advanced: false, mount: .group, keywords: ["dictation", "voice typing", "speech to text"]),
        .init("TR-01", "Dictation engine", "Parakeet Ultra, Whisper or Automatic. Saved on the server.", old: "Dictation engine, plus its line", group: "dictation.dictation", advanced: false, mount: .group, keywords: ["parakeet", "whisper", "engine"]),
        .init("SG-06", "Test engines", "Dictate a 30-second sample with each engine and compare.", old: "Dictation engine row: Dictation engine (Automatic / Parakeet Ultra / Whisper), Test on this Mac / Test again / Test, Parakeet progress and Cancel", group: "dictation.dictation", advanced: false, mount: .group),
        .init("DI-35", "Dictation tab", "Your dictionary and history are in the Dictation tab.", old: "Dictation settings pane: title + Close; openers \"Settings\" and \"Turn it on in Dictation settings\" in the Dictation tab", group: "dictation.history", advanced: false, mount: .group),
        .init("DI-02", "Microphone", "The microphone dictation uses.", old: "Microphone (System default / devices / \"Selected microphone disconnected\")", group: "dictation.microphone", advanced: false, mount: .group),
        .init("DI-03", "Check again", "Look for microphones the list missed. The list also updates on its own.", old: "Refresh microphones", group: "dictation.microphone", advanced: false, mount: .group, keywords: ["refresh microphones", "rescan"]),
        .init("DI-04", "Microphone fallback", "If the microphone fails, use one that worked before.", old: "If the microphone fails, try another one; note; \"Last time …\"", group: "dictation.microphone", advanced: false, mount: .group),
        .init("DI-05", "Push to talk", "Hold the shortcut to dictate.", old: "Push to talk · Change / Cancel · Off", group: "dictation.shortcuts", advanced: false, mount: .group),
        .init("DI-06", "Start and stop", "Press once to start and again to stop.", old: "Start / stop · Change / Cancel · Off", group: "dictation.shortcuts", advanced: false, mount: .group),
        .init("DI-07", "Fix last dictation", "Correct a word in your last dictation.", old: "Fix last dictation · Change / Cancel · Off", group: "dictation.shortcuts", advanced: false, mount: .group),
        .init("DI-08", "Allow typing in apps", "Let COS type into other apps.", old: "Allow insertion into other apps…", group: "dictation.shortcuts", advanced: false, mount: .group),
        .init("DI-34", "How shortcuts work", "Which keys work and how COS pastes your text.", old: "Shortcut and paste explainer; amber message line", group: "dictation.shortcuts", advanced: false, mount: .group),
        .init("DI-09", "Start sound", "The sound when dictation starts.", old: "Sound · Start (Pet's sound / library / Your file / Your own file…) + Preview", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-10", "Stop sound", "The sound when dictation stops.", old: "Sound · Stop + Preview", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-11", "Your own sound", "Import a sound file, preview it, then save it.", old: "Import panel: Preview, Save, Cancel; Use the end of this file", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-12", "Volume", "Sound volume. Zero turns sounds off.", old: "Volume (Off at 0)", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-13", "Pitch", "Raise or lower the sounds.", old: "Pitch (semitones)", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-14", "Resume sounds", "Turn sounds back on after an audio error.", old: "\"Sounds paused after an audio error.\" + Play sounds again", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-15", "Other audio", "Mute or lower other apps while you dictate.", old: "While dictating (Mute other apps / Lower other audio / Off)", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-16", "System audio access", "Muting other apps needs System Audio Recording.", old: "Allow System Audio Recording… / Check System Audio Recording… / Mute again; muting notes", group: "dictation.sounds", advanced: false, mount: .group),
        .init("DI-17", "Restore clipboard", "When COS pastes with ⌘V, it puts back whatever you had copied once the app has the text.", old: "Restore my clipboard after pasting", group: "dictation.text", advanced: false, mount: .group),
        .init("DI-18", "Learn from my edits", "Save or suggest the corrections you make.", old: "Learn from my edits (Save automatically / Suggest only / Off) + note", group: "dictation.text", advanced: false, mount: .group),
        .init("DI-19", "Match nearby spelling", "Spell names the way the text box already has them.", old: "Spell words the way the text box has them + note", group: "dictation.text", advanced: false, mount: .group),
        .init("DI-20", "Format spoken lists", "Turn spoken list items into numbered or bulleted lists.", old: "Format spoken lists", group: "dictation.text", advanced: false, mount: .group),
        .init("DI-21", "Remove um and uh", "Drop um and uh before COS types.", old: "Remove filler sounds (um, uh) before typing + note", group: "dictation.text", advanced: false, mount: .group),
        .init("DI-22", "Capitalize sentences", "Start each sentence with a capital letter.", old: "Capitalize the start of a sentence + note", group: "dictation.text", advanced: false, mount: .group),
        .init("DI-23", "AI polish", "Clean up dictation with Claude Haiku or Sonnet. Uses model calls.", old: "AI polish (Off / Claude Haiku / Claude Sonnet), model line, note, pause line", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-24", "Paste then polish", "Paste right away, then swap in the polished text.", old: "Paste right away, then polish in place + note", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-27", "Learn my style", "Learn how you write from the edits you make.", old: "Your style · Learn my style from edits, status lines", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-25", "Wait for held keys", "Wait until you release ⌘ or ⌃ before swapping.", old: "Wait for ⌘ or ⌃ to be released before swapping in polish + note", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-26", "Your polish instructions", "Your own rules for polish, added after the built-in rules.", old: "Your polish instructions: editor, counter, Clear, Save, \"See the built-in rules\", Try again", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-28", "Style rules", "Rules COS learned or you added. Keep or remove each one.", old: "Style rules: Active (Remove), Suggested (Add, Dismiss), Pending", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-29", "Add a rule", "Add a rule from a short list.", old: "Add a rule (Choose a rule) + Add", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-30", "Reset learned style", "Delete every style rule on this Mac and on the server.", old: "Reset learned style (confirm)", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-31", "Previous polish (v3)", "Use the earlier polish prompt, version 3.", old: "Previous polish (v3) + note / set on server", group: "dictation.polish", advanced: false, mount: .group),
        .init("DI-32", "Keep dictations for", "How long dictations stay on this Mac.", old: "Keep dictations for (7 days / 30 days / 90 days / Forever / Don't keep); confirm \"Stop keeping dictations?\"", group: "dictation.history", advanced: false, mount: .group, keywords: ["history", "retention"]),
        .init("DI-33", "Clear dictation history", "Delete every dictation kept on this Mac.", old: "Clear dictation history (confirm)", group: "dictation.history", advanced: false, mount: .group),
        .init("SG-05", "Voice setup", "Download local transcription and test this Mac.", old: "Voice (local transcription) row: tier action, Voice switch Automatic / Balanced / Max, Or run it in Terminal, Test this Mac again, Transcription settings,…", group: "voice.setup", advanced: false, mount: .group, keywords: ["whisper", "download", "tier"]),
        .init("UT-03", "Quality tier", "Balanced suits most Macs. Max uses much more memory.", old: "Transcription Balanced / Max + Apply; \"Update Server to 6.21.0 or newer…\"", group: "voice.setup", advanced: false, mount: .group, keywords: ["balanced", "max", "whisper"]),
        .init("TR-07", "Parakeet engine", "Install the Parakeet Ultra engine, a 654 MB download.", old: "Parakeet row: Install Parakeet (654 MB), Cancel, Check again, Use Whisper; Licenses", group: "voice.models", advanced: false, mount: .group, keywords: ["parakeet", "install"]),
        .init("ST-04", "Engine status", "Parakeet readiness and the engines in use.", old: "Local transcription; Selected live preview; Selected saved meetings; \"Your selected engines are kept. Check Transcription settings before recording.\"", group: "voice.setup", advanced: false, mount: .group),
        .init("ST-05", "Whisper status", "Whisper readiness and any error.", old: "Local Whisper, plus Whisper error line", group: "voice.setup", advanced: false, mount: .group),
        .init("UT-14", "Repair Whisper", "Restart Whisper when it stops working.", old: "Repair Whisper", group: "voice.setup", advanced: false, mount: .group, keywords: ["whisper", "restart"]),
        .init("UT-02", "Guided setup", "Run voice setup in Terminal, Balanced or Max.", old: "Guided Setup; confirm \"Choose transcription setup\" Balanced (Recommended) / Max", group: "voice.setup", advanced: true, mount: .group),
        .init("ST-13", "Model status", "The tier and the models for preview, live and save.", old: "Transcription tier; Preview, while dictating; Commit, live meeting; Polish, on save; degraded reason; \"Add names and specialist terms in the setup wizard to…", group: "voice.setup", advanced: true, mount: .group),
        .init("TR-02", "Preview model", "The model for the fast live preview.", old: "Preview model, plus its line", group: "voice.models", advanced: true, mount: .group),
        .init("TR-03", "Saved meetings", "The model for the saved meeting transcript.", old: "HQ model, plus its line", group: "voice.models", advanced: true, mount: .group, keywords: ["hq model", "final model", "high quality"]),
        .init("TR-04", "Second opinion", "A second model that checks the first.", old: "Second opinion, plus its line", group: "voice.models", advanced: true, mount: .group),
        .init("TR-06", "Refine with second opinion", "Let the second opinion correct the transcript.", old: "Refine with second opinion, plus inactive line", group: "voice.models", advanced: true, mount: .group),
        .init("TR-05", "When changes apply", "When a model change takes effect.", old: "When-it-applies line; server refusal", group: "voice.models", advanced: false, mount: .group),
        .init("TR-08", "Front end", "How audio is prepared before transcription.", old: "Advanced · Front end", group: "voice.models", advanced: true, mount: .group),
        .init("TR-09", "Quiet detection", "How COS skips silence.", old: "Advanced · Quiet detection", group: "voice.models", advanced: true, mount: .group),
        .init("UT-11", "GPU when idle", "Powerful Macs only. Final transcripts use the GPU when idle.", old: "Idle Metal HQ + Apply", group: "voice.performance", advanced: false, mount: .group),
        .init("ST-11", "GPU status", "Shows whether the GPU path is on.", old: "Idle Metal HQ (On · preemptible / Force CPU / Off · CPU)", group: "voice.performance", advanced: false, mount: .group),
        .init("UT-12", "Playback cleanup", "Cleans audio when you press Play. The original stays as is.", old: "Adaptive audio cleanup + Apply", group: "voice.performance", advanced: false, mount: .group),
        .init("ST-12", "Cleanup status", "Adaptive or raw playback.", old: "Audio cleanup (Adaptive replay / Raw replay)", group: "voice.performance", advanced: false, mount: .group),
        .init("ST-19", "HQ prefill status", "Early final-quality text. Set on the server.", old: "HQ prefill, CPU guardrail line, unavailable line", group: "voice.performance", advanced: true, mount: .group),
        .init("UT-06", "Show AI sessions", "Shares session names, folders and times on your local network. Off on untrusted Wi-Fi.", old: "Show Claude sessions + Apply", group: "work.sessions", advanced: false, mount: .group, keywords: ["claude sessions", "privacy"]),
        .init("UT-07", "Continue sessions", "Replies go into your real Claude or Codex session.", old: "Continue agent threads + Apply", group: "work.sessions", advanced: false, mount: .group, keywords: ["continue", "attach", "threads"]),
        .init("ST-09", "Continue status", "Shows which apps can be continued.", old: "Continue threads", group: "work.sessions", advanced: false, mount: .group),
        .init("WK-03", "Open new sessions", "Claude and Codex sessions open in their app after the first reply. Off: background only.", old: "Open new sessions in the app", group: "work.sessions", advanced: false, mount: .group),
        .init("WK-02", "Work notifications", "Alerts when a session gets Work, finishes it, or needs you.", old: "Work notifications", group: "work.sessions", advanced: false, mount: .group),
        .init("OUT-04", "Track session usage", "Count session tokens on this Mac.", old: "Track session usage on this Mac", group: "work.sessions", advanced: false, mount: .group, keywords: ["usage", "tokens"]),
        .init("WK-04", "Send plans without review", "Work chat plans and sends in one step, each with a Stop. Each card can override it.", old: "Send plans without review", group: "work.chat", advanced: false, mount: .group),
        .init("WK-05", "When work is open", "Queue it sends once earlier work resolves, while COS Control is open. Ask each time lets you pick.", old: "When earlier work is still open (Queue it / Ask each time)", group: "work.chat", advanced: false, mount: .group),
        .init("WK-01", "Expire old asks", "Expires other people's old asks; yours stay. Restore them from Sort for 30 days.", old: "Work intake · Expire old asks from other people + note", group: "work.chat", advanced: false, mount: .group),
        .init("OUT-05", "Default planner", "The model that plans Work on this Mac.", old: "Plan with (per-Mac default planner)", group: "work.chat", advanced: true, mount: .group),
        .init("OUT-06", "Planning effort", "How hard the planner thinks. Higher uses more tokens.", old: "Effort (per-Mac default)", group: "work.chat", advanced: true, mount: .group),
        .init("UT-04", "Background jobs", "Replies keep running when the phone app closes.", old: "Background jobs + Apply", group: "work.background", advanced: false, mount: .group, keywords: ["background jobs"]),
        .init("ST-07", "Background status", "Shows whether background jobs are allowed.", old: "Background jobs (Allowed / Off)", group: "work.background", advanced: false, mount: .group),
        .init("UT-15", "Work folder", "The folder Claude, Codex and Cursor work in.", old: "Work Folder", group: "work.folders", advanced: false, mount: .group, keywords: ["work folder", "workspace"]),
        .init("ST-28", "Work folder status", "The current work folder, and any restart it waits for.", old: "Work folder path; \"Saved to LaunchAgent · pending a safe server restart\"", group: "work.folders", advanced: false, mount: .group),
        .init("UT-17", "Notes folder", "Notes in memory/ or threads/, or a COS workspace.", old: "COS Data", group: "work.folders", advanced: false, mount: .group, keywords: ["cos data", "memory", "threads", "notes"]),
        .init("UT-18", "Create folders", "Make the memory and threads folders for you.", old: "Create Folders", group: "work.folders", advanced: false, mount: .group),
        .init("ST-06", "Memory and threads", "How many memories and threads COS can read.", old: "Memory & Threads; hint; Root / Looked in; dormant Python bridge note", group: "work.folders", advanced: false, mount: .group),
        .init("UT-19", "Notes source", "Where notes are read from: plain files or the bridge.", old: "Bridge: / Notes: path", group: "work.folders", advanced: true, mount: .group),
        .init("MB-02", "Morning brief", "A daily brief that lands in your inbox.", old: "Brief every", group: "work.brief", advanced: false, mount: .group, keywords: ["morning brief", "schedule"]),
        .init("MB-01", "Brief status", "When the next brief arrives, or why it will not.", old: "MORNING BRIEF status line (Next …, Off while Background jobs are off, Paused for maintenance, Daily at …, Off)", group: "work.brief", advanced: false, mount: .group),
        .init("MB-03", "Brief time", "The time the brief arrives.", old: "Time field (07:00) + time zone", group: "work.brief", advanced: false, mount: .group),
        .init("MB-04", "Brief days", "The days the brief runs.", old: "Weekday chips M T W T F S S", group: "work.brief", advanced: false, mount: .group),
        .init("MB-05", "Brief sources", "What the brief includes.", old: "Sources · N on; one checkbox per source with description and coverage", group: "work.brief", advanced: false, mount: .group),
        .init("MB-07", "Save brief", "Save the schedule and the sources.", old: "Apply", group: "work.brief", advanced: false, mount: .group),
        .init("MB-08", "Run now", "Runs the brief right away and drops it in the inbox. Five a day.", old: "Run Now", group: "work.brief", advanced: false, mount: .group),
        .init("MB-09", "Last brief", "How the last brief went.", old: "Last brief line; Retry; Loading the schedule…", group: "work.brief", advanced: false, mount: .group),
        .init("MB-06", "Source options", "Settings for each source.", old: "Per-source options (boolean checkbox, integer stepper, text field)", group: "work.brief", advanced: false, mount: .group),
        .init("DM-01", "Task folders", "The areas your tasks are grouped by.", old: "Domains: one \"domain\" field per name; empty-state line", group: "work.domains", advanced: false, mount: .group),
        .init("DM-02", "Order and remove", "Reorder or unlist a task folder. Its folder stays.", old: "Move up, Remove (per row)", group: "work.domains", advanced: false, mount: .group),
        .init("DM-03", "Save task folders", "Add, save or reset the list.", old: "Add, Save, Reset", group: "work.domains", advanced: false, mount: .group, keywords: ["save domains"]),
        .init("FN-01", "Paused threads", "Threads COS stopped writing to after a reply went missing.", old: "Fenced threads · N, explanation, degraded warning, Refresh", group: "work.fences", advanced: false, mount: .group),
        .init("FN-02", "Release thread", "Let COS write to this thread again. Check the thread first.", old: "Release (per fence); confirm \"Release this fence?\" / Release", group: "work.fences", advanced: false, mount: .group),
        .init("PM-01", "Permission status", "What COS can use on this Mac, with one click to allow each.", old: "Permissions · {summary}; card \"Each one switches on a feature. COS works without any of them.\" + Done", group: "privacy.permissions", advanced: false, mount: .group),
        .init("PM-02", "Accessibility", "Lets COS type for you, jump to sessions and see Meet tabs.", old: "Accessibility (action, \"Already on? Reset and add again\")", group: "privacy.permissions", advanced: false, mount: .group, keywords: ["accessibility", "tcc"]),
        .init("PM-03", "Notifications", "Lets COS send meeting and Work alerts.", old: "Notifications (Allow)", group: "privacy.permissions", advanced: false, mount: .group, keywords: ["notifications", "alerts"]),
        .init("PM-04", "Open at login", "Login item status. The switch lives in General.", old: "Open at login (Turn on / open Login Items)", group: "privacy.permissions", advanced: false, mount: .group),
        .init("PM-05", "Background items", "Lets the COS server keep running in the background.", old: "Background jobs (name) / Glasses server (name)", group: "privacy.permissions", advanced: false, mount: .group),
        .init("PM-06", "Automation", "Lets COS control Claude, Cursor and Terminal.", old: "Automation: Claude / Cursor / Terminal (Test)", group: "privacy.permissions", advanced: false, mount: .group),
        .init("PM-07", "Calendar", "Lets COS read your calendar.", old: "Calendar (CalendarFetch) (Fix)", group: "privacy.permissions", advanced: false, mount: .group),
        .init("PM-08", "Old test builds", "Remove permission entries left by old COS builds.", old: "Clean up old COS test builds; per build Reset", group: "privacy.permissions", advanced: true, mount: .group),
        .init("PT-01", "Session pet", "A small character that shows what your AI sessions are doing.", old: "Session pet disclosure (On · size · % size · % speed · motion / Off) + Session pet switch", group: "pet.pet", advanced: false, mount: .group, keywords: ["session pet", "sprite", "character", "appearance"]),
        .init("PT-02", "Jump access", "Clicking the pet to jump to a session needs Accessibility.", old: "Jump to session needs Accessibility; Grant; Reset and add again", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-03", "Pet size", "Small, medium, large or a custom size.", old: "Pet size (presets incl. Custom)", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-04", "Custom size", "The pet's size in pixels.", old: "Custom pixels field + stepper (px)", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-05", "Character size", "Scales the figure only. Buttons, text and the card keep their size.", old: "Character size slider", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-06", "Character speed", "Animation playback only. 25% is slow motion; 100% matches the pack.", old: "Character speed slider", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-07", "Motion", "Full plays every state, Calm stays idle, None holds still. Also on the pet's menu.", old: "Motion (Full / Calm / None)", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-09", "Characters", "Pick a character from COS or the community gallery.", old: "Characters (N, N ADVANCED): search, Try again, bundled tiles (confirm \"Use X?\", click only) and community tiles (confirm \"Use X as the session pet figure?\")", group: "pet.characters", advanced: false, mount: .group),
        .init("PT-10", "Use Cloud Puff", "Go back to the default character.", old: "Use Cloud Puff", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-14", "Pet intro", "One-time intro: keep, calm or hide the pet.", old: "Pet intro: Keep / Calm / Hide", group: "pet.pet", advanced: false, mount: .group),
        .init("PT-08", "State sprites", "Set the image and frame count for each state.", old: "State sprites (N states): per state frames stepper + Choose; More states", group: "pet.pet", advanced: true, mount: .group),
        .init("PT-11", "Install sprite pack", "Install a folder of character sprites.", old: "Install sprite pack", group: "pet.pet", advanced: true, mount: .group),
        .init("PT-12", "Choose sprite", "Use one image for every state.", old: "Choose sprite / Replace sprite", group: "pet.pet", advanced: true, mount: .group),
        .init("PT-13", "Use COS figure", "Remove your own sprites.", old: "Use COS figure", group: "pet.pet", advanced: true, mount: .group),
        .init("ST-01", "Server status", "Whether the COS server is running and healthy.", old: "Server", group: "system.server", advanced: false, mount: .group),
        .init("ST-02", "Ownership", "Whether COS Control manages this server.", old: "Ownership", group: "system.server", advanced: true, mount: .group),
        .init("ST-03", "Recovery", "Whether automatic recovery is set up.", old: "Recovery (Scheduled / Needs repair)", group: "system.server", advanced: true, mount: .group),
        .init("ST-27", "Server version", "The COS server version.", old: "Version (server)", group: "system.server", advanced: false, mount: .group),
        .init("ST-30", "Work in progress", "Active jobs and recordings. Restart waits for them.", old: "\"{n} job(s), {m} recording(s) active. Restart is locked.\"", group: "system.server", advanced: false, mount: .group),
        .init("ST-31", "Pending change", "A server change in progress, or one that needs Repair.", old: "\"Server change in progress · recovery is armed\" / \"An interrupted server change needs Repair.\"", group: "system.server", advanced: false, mount: .group),
        .init("C-09", "Server messages", "Warnings and progress for server changes.", old: "Foreground-server warning, ownership conflict, operation progress, green notice", group: "system.server", advanced: false, mount: .group),
        .init("C-01", "Restart and update", "Restart, stop or start the server, or install the newest one. Restart and Stop are off while work is running.", old: "Restart; confirm \"Restart this self-managed server?\" / Restart now", group: "system.server", advanced: false, mount: .group),
        .init("C-02", "Stop", "Stop the server.", old: "Stop", group: "system.server", advanced: false, mount: .group),
        .init("C-03", "Start", "Start the server.", old: "Start", group: "system.server", advanced: false, mount: .group),
        .init("C-04", "Update server", "Install the newest server and restart it.", old: "Update Server", group: "system.server", advanced: false, mount: .group, keywords: ["update server", "npm"]),
        .init("C-05", "Install server", "Install the COS server.", old: "Install Server", group: "system.server", advanced: false, mount: .group),
        .init("C-06", "Older server", "Adopt, manage in place, or replace a server COS Control did not install.", old: "Adopt Safely", group: "system.server", advanced: true, mount: .group),
        .init("C-07", "Manage in place", "Manage your running server without replacing it.", old: "Manage in place", group: "system.server", advanced: true, mount: .group),
        .init("C-08", "Replace server", "Stop the older server and install the latest COS server.", old: "Install managed server; confirm \"Install the latest managed server?\" / Stop legacy and install", group: "system.server", advanced: true, mount: .group),
        .init("H-01", "App version", "The COS Control version.", old: "v{version} stamp", group: "system.updates", advanced: false, mount: .group),
        .init("H-02", "Check for updates", "Refresh status and look for a new version.", old: "Refresh status and check for updates (arrow icon, help text)", group: "system.updates", advanced: false, mount: .group, keywords: ["check for updates", "refresh"]),
        .init("H-03", "Update status", "Whether the last check found an update.", old: "\"Your local glasses server\" / Checking for updates… / Up to date / Couldn't check for updates", group: "system.updates", advanced: false, mount: .group),
        .init("H-05", "Update banner", "Download and install a new version.", old: "Update banner: \"Update available\" / Update; \"Finish installing X\" / Install; \"Downloading update\"; \"Installing update\"; \"Update did not install\" / Try…", group: "system.updates", advanced: false, mount: .topStrip),
        .init("H-06", "What's new", "Notes for the new version, then install.", old: "What's New window: Download and install, Cancel, Done", group: "system.updates", advanced: false, mount: .group),
        .init("H-07", "Announcements", "News from the COS team. Dismiss to hide.", old: "Publisher notice (title, body, dismiss x)", group: "system.updates", advanced: false, mount: .topStrip),
        .init("G-05", "Versions", "App and server versions side by side.", old: "Controller X • Server Y (npm latest) / self-managed / not installed", group: "system.updates", advanced: false, mount: .group),
        .init("UT-01", "Run checks", "Check the setup and list any problems.", old: "Run Doctor", group: "system.troubleshooting", advanced: false, mount: .group, keywords: ["doctor", "diagnostics"]),
        .init("DR-01", "Check results", "Results of the last check.", old: "DOCTOR results (name, detail, state per check)", group: "system.troubleshooting", advanced: false, mount: .group),
        .init("UT-13", "Repair server", "Fix the COS server when it is missing or not loaded.", old: "Repair Managed Runtime", group: "system.troubleshooting", advanced: false, mount: .group),
        .init("UT-22", "Copy report", "Copy a report for the COS team.", old: "Copy Report", group: "system.troubleshooting", advanced: false, mount: .group, keywords: ["report", "support"]),
        .init("UT-23", "Open logs", "Open the log folder.", old: "Open Logs", group: "system.troubleshooting", advanced: false, mount: .group, keywords: ["logs", "console"]),
        .init("UT-28", "Online help", "Open COS Control help on gotcos.com.", old: "Advanced · Setup Guide", group: "system.troubleshooting", advanced: false, mount: .group, keywords: ["help", "gotcos", "setup guide"]),
        .init("G-04", "Quit", "Quit COS Control.", old: "Quit", group: "system.troubleshooting", advanced: false, mount: .group, keywords: ["quit", "exit"]),
        .init("UT-24", "Health page", "Open the server health page in your browser.", old: "Health", group: "system.server", advanced: true, mount: .group),
        .init("UT-26", "Roll back server", "Go back to the previous server version.", old: "Advanced · Rollback Server", group: "system.server", advanced: true, mount: .group, keywords: ["rollback", "downgrade"]),
        .init("UT-27", "Finish server change", "Finish or undo an interrupted server change.", old: "Advanced · Reconcile Change", group: "system.server", advanced: true, mount: .group),
        .init("H-10", "Recording card", "A live recording, with View live transcript and Stop and save, above every page while it records.", old: "Recording card: {n} recording, reminder, View live transcript, Stop and save (confirm \"Stop and save this glasses meeting?\"), \"Enable live transcripts in…", group: "meetings.recording", advanced: false, mount: .topStrip),
        .init("H-11", "Activity launcher", "Navigation for the menu-bar panel", old: "Activity · \"Browse without losing your place\" · Open, plus section chips", group: nil, advanced: false, mount: .outside),
        .init("H-12", "Your move", "Navigation to Work", old: "Your move · {n}", group: nil, advanced: false, mount: .outside),
        .init("TR-10", "Panel Parakeet line", "A just-in-time prompt in the menu-bar panel; TR-07 is the setting", old: "Panel line \"Dictation\" with the Parakeet row", group: nil, advanced: false, mount: .outside),
        .init("PT-15", "Pet right-click menu", "In-place shortcuts on the pet", old: "Pet right-click: Full motion / Calm motion / No motion, Hide pet, Settings…, Setup guide…", group: nil, advanced: false, mount: .outside),
        .init("MN-01", "App menu Setup guide…", "Entry point", old: "App menu · Setup guide…", group: nil, advanced: false, mount: .outside),
        .init("MN-02", "App menu Settings…", "Entry point; must open the new view", old: "App menu · Settings… (⌘,)", group: nil, advanced: false, mount: .outside),
        .init("MN-03", "Meetings menu", "Live recording commands", old: "Meetings · Record on Mac…, Stop Mac recording and save (⇧⌘R), View live transcript (⇧⌘L)", group: nil, advanced: false, mount: .outside),
        .init("MN-04", "Dictation menu", "Live dictation commands; Settings… must open 3.5", old: "Dictation · Stop dictation, Cancel dictation, Dictionary…, History…, Settings…", group: nil, advanced: false, mount: .outside),
        .init("MN-05", "Help menu", "Entry point", old: "Help · Setup guide…, COS Control help", group: nil, advanced: false, mount: .outside),
        .init("MN-06", "Dock menu", "Entry point", old: "Dock menu · View live transcript, Open Activity, Setup guide…, Settings…", group: nil, advanced: false, mount: .outside),
        .init("MN-07", "Menu-bar icon", "Status", old: "Menu-bar icon (eyeglasses / eyeglasses.slash, red dot, gold update)", group: nil, advanced: false, mount: .outside),
        .init("MN-08", "Menu-bar recording strip", "Live work", old: "Menu-bar Mac recording strip: View live transcript, Stop and save", group: nil, advanced: false, mount: .outside),
        .init("MN-09", "Activity and Welcome Settings buttons", "Entry points; must open the new view", old: "Activity: Settings (rail and toolbar), Setup guide, Settings…; Welcome window \"Open settings\"", group: nil, advanced: false, mount: .outside)
    ]

    /// What a renamed row was called on the page in 0.5.351, for search's "Was:" line. Only real former labels: the
    /// `old` field is the inventory's notation ("Local model + Apply (Automatic…"), which search still matches but
    /// never shows (QA copy 2026-10-28). A rename by case alone is not listed.
    static let formerLabels: [String: String] = [
        "G-01": "Launch COS Control at login",
        "G-02": "Show in menu bar only",
        "G-03": "Open Activity with",
        "UT-25": "Clock",
        "WK-06": "New Today home",
        "WK-07": "Quiet hours on Today",
        "JV-01": "Decision models",
        "PM-01": "Permissions",
        "C-01": "Restart",
        "WK-08": "Start Work runs from Today",
        "ST-24": "Agent CLIs",
        "ST-25": "Cursor CLI",
        "JV-06": "Refresh decision settings",
        "JV-09": "Remove saved SubQ key",
        "JV-12": "Remove saved key",
        "UT-10": "Clear stranded",
        "MT-01": "Show live meeting transcript",
        "MT-03": "Suggest recording when a meeting starts",
        "MT-02": "Show the recording notice again",
        "MA-04": "Refresh connected models",
        "MA-09": "Max cues per meeting",
        "MA-10": "Minimum gap between cues",
        "MA-11": "Daily writer limit",
        "UT-16": "Meetings Library",
        "ST-29": "Meetings library",
        "ST-17": "Run sync now",
        "ST-20": "Finalization recovery",
        "ST-21": "Retained captures",
        "ST-18": "Early meeting sync",
        "UT-05": "Meeting Turbo preview",
        "ST-08": "Meeting preview",
        "DI-17": "Restore my clipboard after pasting",
        "DI-22": "Capitalize the start of a sentence",
        "DI-03": "Refresh microphones",
        "DM-01": "Domains",
        "TR-03": "HQ model",
        "UT-03": "Transcription",
        "UT-11": "Idle Metal HQ",
        "ST-11": "Idle Metal HQ",
        "UT-12": "Adaptive audio cleanup",
        "ST-12": "Audio cleanup",
        "UT-06": "Show Claude sessions",
        "UT-07": "Continue agent threads",
        "ST-09": "Continue threads",
        "WK-03": "Open new sessions in the app",
        "WK-05": "When earlier work is still open",
        "UT-17": "COS Data",
        "ST-06": "Memory & Threads",
        "C-06": "Adopt Safely",
        "C-08": "Install managed server",
        "UT-01": "Run Doctor",
        "UT-13": "Repair Managed Runtime",
        "UT-24": "Health",
        "UT-26": "Rollback Server",
        "UT-27": "Reconcile Change",
        "UT-28": "Setup Guide",
    ]

    /// Rows the page draws only while a switch above them is on (Settings Release A, Miles 2026-11-03): the child, the row
    /// that holds its switch, and the sentence search shows beside it. The child stays in the catalog and in search: a result
    /// for a child that is not drawn opens its parent (SettingsHubCatalog.landing), so search never lands on nothing.
    struct Gate: Equatable, Sendable {
        let parent: String
        let line: String
    }
    static let gatedBy: [String: Gate] = [
        "WK-07": Gate(parent: "WK-06", line: "Turn on Today home to change this."),
        "WK-08": Gate(parent: "WK-06", line: "Turn on Today home to change this."),
        "DI-24": Gate(parent: "DI-23", line: "Choose an AI polish model to change this."),
        "DI-25": Gate(parent: "DI-24", line: "Turn on Paste then polish to change this."),
    ]
    /// Where a result opens: the row itself, or when it is not drawn, the nearest row above it that is. A chain (Wait for
    /// held keys under Paste then polish under AI polish) climbs until a drawn row; a cycle or a missing parent stops at the
    /// last known id, never loops.
    static func landing(_ id: String, hidden: (String) -> Bool) -> String {
        var current = id
        var steps = 0
        while hidden(current), let gate = gatedBy[current], steps < 8 {
            current = gate.parent
            steps += 1
        }
        return current
    }
    /// The sentence that explains a hidden row in search, or nil when it is drawn. It names the first step still missing: the
    /// highest hidden row on the way up, so Wait for held keys with AI polish off says to choose a polish model, not Paste then polish.
    static func gateLine(_ id: String, hidden: (String) -> Bool) -> String? {
        guard hidden(id) else { return nil }
        var current = id
        var first = gatedBy[id]
        var steps = 0
        while hidden(current), let gate = gatedBy[current], steps < 8 {
            first = gate
            current = gate.parent
            steps += 1
        }
        return first?.line
    }

    /// 0.5.387 Basic view (Miles's approved preview, 2026-11-09): about 45 rows on the ten pages. The audit's Option 2 list,
    /// with these changes, each for a reason:
    /// - PK-01 Phone approvals: beside Open COS on your phone in Phone and web; it draws only while the server's phone-key flag
    ///   is on, so it costs nothing when off (peer request from the phone-key acceptance session).
    /// - DI-08 Allow typing in apps: dictation cannot type into another app without it.
    /// - SG-13 Glasses app: search only since 0.5.393. Its row is gone; the glasses rows say how to get the app, before the code.
    /// - REACH-01 Pings and REACH-05 Quiet hours: the brief keeps these two of COS reaching out's 17 rows visible.
    /// - PM-05 to PM-07: the permission list is one block (PermissionGuideList), so Basic draws every row in it.
    /// - DR-01 Check results: the answer to Run checks, which is in Basic.
    /// - UT-10 Clear stuck uploads: a recovery row (Q1 review M1); its card draws in Basic only while an upload is stuck.
    /// - WB-01 Sign out every browser: Miles, 2026-11-09 ("Renew while in use, 30-day cap"), beside Open COS on your phone.
    /// - Recovery rows (lead, 2026-11-09): every control another COS surface tells a person to press is in Basic, on its page
    ///   (recoveryRows). So UT-14 Repair Whisper, UT-21 Copy pairing token (glasses path only, glassesPathBasic), and C-02 to C-05
    ///   (Stop, Start, Update server, Install server: buttons inside C-01's row, marked so search never says "In All settings").
    static let basicIDs: Set<String> = [
        // General
        "G-01", "G-02", "G-03", "WK-06", "CAL-01", "SG-01",
        // AI and accounts
        "SG-03", "KL-01", "OUT-07",
        // Glasses, phone and web
        "SG-02", "SG-11", "SG-12", "SG-13", "UT-29", "PK-01", "WB-01", "UT-10",
        // Meetings
        "MT-01", "MT-03", "MT-04", "MIC-01", "MA-01", "UT-16", "OUT-01",
        // Dictation
        "DI-01", "DI-02", "DI-05", "DI-06", "DI-08", "TR-01", "DI-23", "DI-32",
        // Transcription and voice
        "SG-05", "TR-07", "UT-14",
        // Work and agents
        "UT-06", "UT-07", "WK-02", "WK-03", "WK-04", "UT-15", "MB-02", "DROP-01", "REACH-01", "REACH-05",
        // Privacy and permissions
        "PM-01", "PM-02", "PM-03", "PM-04", "PM-05", "PM-06", "PM-07",
        // Pet
        "PT-01", "PT-07", "PT-09",
        // System and updates
        "ST-01", "C-01", "C-02", "C-03", "C-04", "C-05", "H-02", "UT-01", "DR-01", "UT-22",
    ]
    /// Controls the glasses app, Control Web and the phone tell a person to press in COS Control, by the name they use. Each
    /// must be in Basic and found by search under that name (G1's copy says "search Settings for <name>").
    /// Copy pairing token (UT-21) counts as a recovery row on the glasses path only (glassesPathBasic): the Mac-only path has no
    /// glasses app to send anyone there.
    static let recoveryRows: [(name: String, id: String)] = [
        ("Update server", "C-04"), ("Restart", "C-01"), ("Start", "C-03"), ("Install server", "C-05"),
        ("Repair Whisper", "UT-14"), ("Voice setup", "SG-05"), ("Scan code", "SG-11"), ("Copy pairing token", "UT-21"),
        ("Open COS on your phone", "UT-29"), ("Sign out every browser", "WB-01"), ("Setup guide", "SG-01"),
        // Q1 review M1 (lead 22:37): a recovery action the glasses app points to. It draws only while an upload is stuck.
        ("Clear stuck uploads", "UT-10"),
        // 0.5.388 (final review V1): the live glasses app tells a phone without Tailscale to "allow pairing on this Wi-Fi in COS
        // Control". The toggle draws inside the glasses pairing card (GlassesSetupRows), which Basic never hid; this keeps search
        // from calling it "In All settings".
        ("Pair on home Wi-Fi", "SG-12"),
    ]
    /// The basic rows per page stay inside these bounds (Tests/SettingsHubChecks.swift). A change outside them is a decision.
    static let basicRange: [SettingsHubCategory: ClosedRange<Int>] = [
        .general: 5...7, .ai: 2...4, .glasses: 3...9, .meetings: 5...7, .dictation: 6...9, .voice: 1...4,
        .work: 8...11, .privacy: 4...8, .pet: 2...4, .system: 4...11,
    ]
    static func isBasic(_ id: String) -> Bool { basicIDs.contains(id) }
    /// A group Basic draws: one with at least one basic row in its card. The rest are left out of Basic.
    static func hasBasicRows(_ group: String) -> Bool { items(inGroup: group).contains { isBasic($0.id) } }
    static func basicCount(_ category: SettingsHubCategory) -> Int {
        all.filter { $0.mount == .group && isBasic($0.id) && Self.category(of: $0) == category }.count
    }
    /// Whether a row draws in this view: every row in All, the basic ones in Basic. Rows the catalog does not know (a hosted
    /// view's own line) are never hidden by Basic.
    static func drawn(_ id: String, view: SettingsHubView, glassesPath: Bool = false) -> Bool {
        view == .all || item(id) == nil || isBasic(id) || (glassesPath && glassesPathBasic.contains(id))
    }
    /// Rows placed by the device path (lead, 2026-11-09). On the glasses path they sit on their card, in Basic and All. On the
    /// Mac-only path they stay where 0.5.385 had them: under Advanced, in All only (the catalog's own `advanced` flag).
    static let glassesPathBasic: Set<String> = ["UT-21"]
    /// Q1 review M2 (lead 22:37): only a person who chose "Just my Mac" is on the Mac-only path. The device choice is stored only
    /// since 2026-10-14 (cos.setupGuide.devicePath), so a Mac without it may well be a glasses user from before then: it keeps
    /// Reset message count in the panel header and Copy pairing token on the card. `stored` is that key's raw value.
    static func choseMacOnly(storedDevicePath stored: String?) -> Bool { stored == "mac" }
    /// Whether a row sits under its card's Advanced on this path.
    static func placedAdvanced(_ id: String, glassesPath: Bool) -> Bool {
        guard let row = item(id) else { return false }
        return row.advanced && !(glassesPath && glassesPathBasic.contains(id))
    }
    /// In a card whose Advanced rows sit among its others (`open` is that Advanced's state; nil for every other card): an
    /// Advanced row draws only while it is open. A row the catalog does not know always draws.
    static func inlineShown(_ id: String, open: Bool?) -> Bool {
        guard let open, let row = item(id) else { return true }
        return open || !row.advanced
    }
    /// The row id inside a hub anchor: "item.REACH-12.when" is REACH-12. Nil for anything else.
    static func rowID(anchor: String?) -> String? {
        guard let anchor, anchor.hasPrefix("item.") else { return nil }
        let rest = anchor.dropFirst(5)
        let id = rest.split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        return id.isEmpty ? nil : id
    }

    /// Built once: views look rows up by id on every render (QA 2026-10-28), so lookups are dictionary reads.
    static let all: [SettingsHubItem] = items + extras
    private static let itemsByID: [String: SettingsHubItem] = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    private static let groupsByID: [String: SettingsHubGroup] = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    private static let rowsByGroup: [String: [SettingsHubItem]] = Dictionary(grouping: all.filter { $0.mount == .group && $0.group != nil }, by: { $0.group ?? "" })
    static func group(_ id: String) -> SettingsHubGroup? { groupsByID[id] }
    static func groups(in category: SettingsHubCategory) -> [SettingsHubGroup] { groups.filter { $0.category == category } }
    static func item(_ id: String) -> SettingsHubItem? { itemsByID[id] }
    /// The rows of one group, as drawn: in the card, not the top strip.
    static func items(inGroup id: String) -> [SettingsHubItem] { rowsByGroup[id] ?? [] }
    /// The count beside a group's Advanced disclosure.
    static func advancedCount(_ group: String) -> Int { items(inGroup: group).filter(\.advanced).count }
    /// What search covers: every row the hub draws, in a card or in the top strip.
    /// 0.5.392 (lead ruling 2026-11-12 19:50): rows search never lists. PA-C (2026-11-15) keeps it: the switch (PK-02) and
    /// the Phone approvals block (PK-01) draw only when the server proves them (PhoneApprovalsReadiness, WebKeyServerMode),
    /// which a static search index cannot know, so a result could open onto nothing. Both stay on the Glasses, phone and
    /// web page whenever they draw (Tests/web-key-pins.py).
    static let unavailableRows: Set<String> = ["PK-01", "PK-02"]
    static let searchable: [SettingsHubItem] = all.filter { $0.mount != .outside && !unavailableRows.contains($0.id) }
    static func category(of item: SettingsHubItem) -> SettingsHubCategory? { item.group.flatMap { group($0)?.category } }
}

/// Where a deep link lands. `model.panelScrollTarget` carries the classic panel's anchors; the hub routes each one to
/// its category and group, and opens Advanced when the target sits inside it (as `jevExpanded` does for Decision models).
enum SettingsHubRoute {
    struct Destination: Equatable, Sendable {
        let category: SettingsHubCategory
        let group: String
        let opensAdvanced: Bool
        /// The scroll target inside the page: the group's own anchor.
        var anchor: String { SettingsHub.anchor(group) }
    }
    /// The classic panel's anchors (Views.swift mainPanel `.id(...)`, KeyLanesViews.swift `.id("key-lanes")`,
    /// LiveCues.decisionKeysAnchor) and the group each is in. "settings", the plain Settings… opener, is not one of
    /// them: it has no destination, so the hub stays on the category it opens on (the last one open, or General).
    /// 0.5.387: the Jev and SubQ key fields sit behind Decision models' Advanced, so the anchor that asks for a key opens it.
    /// 0.5.388 (final review E7): "Open Transcription settings" lands on the model pickers, which sit under Models' Advanced.
    static let panelAnchorsOpeningAdvanced: Set<String> = ["decision-models", "transcription"]
    static let panelAnchors: [String: String] = [
        "transcription": "voice.models",
        "decision-models": "ai.decision",
        "setup-guide": "general.guide",
        "key-lanes": "ai.keys",
    ]
    /// A panel anchor, a hub anchor ("hub.<group>"), a group id or an inventory row id.
    static func destination(_ target: String) -> Destination? {
        if let group = panelAnchors[target] { return destination(group: group, advanced: panelAnchorsOpeningAdvanced.contains(target)) }
        let bare = target.hasPrefix("hub.") ? String(target.dropFirst(4)) : target
        if SettingsHubCatalog.group(bare) != nil { return destination(group: bare, advanced: false) }
        // A row outside Settings has no group (SettingsHubChecks pins it), so it has no destination.
        if let item = SettingsHubCatalog.item(target), let group = item.group {
            return destination(group: group, advanced: item.advanced)
        }
        return nil
    }
    private static func destination(group: String, advanced: Bool) -> Destination? {
        guard let spec = SettingsHubCatalog.group(group) else { return nil }
        return Destination(category: spec.category, group: group, opensAdvanced: advanced)
    }
}

/// Search covers the whole catalogue, not only the open category: the new label, the description, the OLD label (so a
/// renamed setting is found by the name people remember) and keywords. Every word typed must match somewhere.
enum SettingsHubSearch {
    struct Section: Equatable, Sendable {
        let category: SettingsHubCategory
        let items: [SettingsHubItem]
    }
    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
    }
    static func words(_ text: String) -> [String] { normalized(text).split(separator: " ").map(String.init) }
    /// 0 is the best: the label starts with the query; then the label holds it; then the old label; then a keyword or
    /// the group; then only the description. Nil: no match.
    static func rank(_ item: SettingsHubItem, query: String) -> Int? {
        let terms = words(query)
        guard !terms.isEmpty else { return nil }
        let label = normalized(item.label), old = normalized(item.old), detail = normalized(item.detail)
        let group = item.group.flatMap { SettingsHubCatalog.group($0) }.map { normalized($0.title) } ?? ""
        let keys = normalized(item.keywords.joined(separator: " "))
        let haystack = [label, old, detail, keys, group].joined(separator: " ")
        guard terms.allSatisfy({ haystack.contains($0) }) else { return nil }
        if words(item.label).joined(separator: " ").hasPrefix(terms.joined(separator: " ")) { return 0 }
        if terms.allSatisfy({ label.contains($0) }) { return 1 }
        if terms.allSatisfy({ old.contains($0) }) { return 2 }
        if terms.allSatisfy({ (keys + " " + group).contains($0) }) { return 3 }
        return 4
    }
    /// Grouped by category in the sidebar's order; best match first inside each, catalogue order on a tie.
    /// 0.5.387 (audit F2): every row the hub can draw is a result, whatever the page is drawing now. A row hidden by a
    /// condition (the server is not answering, dictation is off) or by Basic is still found, and the page shows why beside it
    /// (SettingsHubSearch.note). Search never says a setting does not exist when it is only hidden.
    static func results(_ query: String) -> [Section] {
        let ranked = SettingsHubCatalog.searchable.enumerated().compactMap { index, item -> (SettingsHubItem, Int, Int)? in
            guard item.group != nil else { return nil }
            return rank(item, query: query).map { (item, $0, index) }
        }
        return SettingsHubCategory.allCases.compactMap { category in
            let rows = ranked.filter { SettingsHubCatalog.category(of: $0.0) == category }
                .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }.map(\.0)
            return rows.isEmpty ? nil : Section(category: category, items: rows)
        }
    }
}

/// 0.5.387 (audit F1, F2): what the page knows about why a group or a row is not drawn. Only facts the model already holds.
struct SettingsHubConditions: Equatable, Sendable {
    var serverRunning = true
    var dropItOn = true
    var todayHome = true
}

extension SettingsHubSearch {
    static let serverLine = "Shows when the server is running."
    static let newerServerLine = "Needs a newer COS server."
    /// Why a group the page is not drawing is hidden, in plain words. Never empty.
    static func hiddenLine(group: String, _ c: SettingsHubConditions) -> String {
        switch group {
        case "dictation.microphone", "dictation.shortcuts", "dictation.sounds", "dictation.text", "dictation.polish":
            return "Shows when dictation is on."
        case "pet.characters": return "Shows when the session pet is on."
        // These hide while COS reads them, not only on an older server (Q1 review, copy).
        case "voice.models": return c.serverRunning ? "Shows once the server reports its transcription settings." : serverLine
        case "work.fences": return "Shows when COS has paused a thread."
        case "work.reach":
            if !c.serverRunning { return serverLine }
            return c.dropItOn ? newerServerLine : "Shows when Drop it is on."
        default:
            return c.serverRunning ? newerServerLine : serverLine
        }
    }
    /// Why a single row inside a drawn group is hidden (Find sessions by meaning, Drop it). Nil: no row-level condition.
    static func hiddenRowLine(_ id: String, _ c: SettingsHubConditions) -> String? {
        switch id {
        case "JV-13":
            if !c.serverRunning { return serverLine }
            return c.todayHome ? newerServerLine : "Shows with Today home on."
        case "DROP-01": return c.serverRunning ? newerServerLine : serverLine
        default: return nil
        }
    }
    /// The line under a search result, or nil when the row is drawn where the result opens. A hidden group comes first (it
    /// says what to fix), then a hidden row, then a switch above it (gateLine), then Basic.
    static func note(_ item: SettingsHubItem, groupShown: Bool, rowShown: Bool, conditions: SettingsHubConditions,
                     gateLine: String?, view: SettingsHubView, glassesPath: Bool = false) -> String? {
        if let group = item.group, !groupShown { return hiddenLine(group: group, conditions) }
        if !rowShown { return hiddenRowLine(item.id, conditions) ?? (conditions.serverRunning ? newerServerLine : serverLine) }
        if let gateLine { return gateLine }
        if !SettingsHubCatalog.drawn(item.id, view: view, glassesPath: glassesPath) { return SettingsHubView.hiddenByBasic }
        return nil
    }
    /// Where a result for a hidden group opens instead: the row that turns its group on. Nil: the page's top, where the
    /// server notice is.
    static func conditionLanding(group: String) -> String? {
        switch group {
        case "dictation.microphone", "dictation.shortcuts", "dictation.sounds", "dictation.text", "dictation.polish": return "DI-01"
        case "pet.characters": return "PT-01"
        case "work.reach": return "DROP-01"
        default: return nil
        }
    }
}

/// 0.5.387 (audit F1): the one line at the top of every Settings page while the COS server is not answering, beside the action
/// that brings it back. Nil while it answers or before the first status read.
enum SettingsHubServerNotice {
    /// 0.5.388 (final review C2, E2): `none` draws the line alone; `openSystem` opens System and updates, where a legacy or
    /// foreign server's own steps (Adopt, Manage in place, Replace) are. Repair only where the helper can repair: a managed install.
    enum Action: Equatable, Sendable { case start, install, repair, openSystem, none }
    static let notSetUpLine = "COS is not set up on this Mac yet. Get started with COS to set it up."
    static let notAnsweringLine = "The COS server is not answering. Settings that need it are hidden until it runs."
    /// `needsFirstRun`: ServerStatus.needsFirstRun, a Mac that was never set up. It never hears "not answering" (C2).
    static func line(checked: Bool, running: Bool, needsFirstRun: Bool) -> String? {
        guard checked, !running else { return nil }
        return needsFirstRun ? notSetUpLine : notAnsweringLine
    }
    /// `runtimeState` as the helper reports it. Before first run nothing here installs: Get started with COS is the one way in,
    /// with its AI step (C2). The helper's repair needs a managed install (HelperSources/main.swift `repair()`, "No managed
    /// installation exists to repair."), so a legacy or foreign server is sent to System and updates instead (E2).
    static func action(runtimeState: String, installed: Bool, needsFirstRun: Bool) -> Action {
        if needsFirstRun { return .none }
        if !installed && runtimeState == "notInstalled" { return .install }
        if runtimeState == "stopped" { return .start }
        // Q1 02:40: the helper reports managedDegraded with no manifest too (main.swift runtimeState, an in-place or loaded
        // service), and `installed` is that manifest (statusDetails "installed": manifest != nil). Repair needs both.
        if installed && repairable.contains(runtimeState) { return .repair }
        return .openSystem
    }
    /// The runtime states the helper's repair accepts: a COS Control managed install with its manifest. Not managedInPlace (a
    /// server COS Control manages without having installed it), the legacy states or ownerConflict.
    static let repairable: Set<String> = ["managedDegraded", "managedHealthy"]
    static func title(_ action: Action) -> String? {
        switch action {
        case .start: "Start server"
        case .install: "Install server"
        case .repair: "Repair server"
        case .openSystem: "Open System and updates"
        case .none: nil
        }
    }
}

/// 0.5.387 (Miles 2026-11-09): Sign out every browser. The helper's `web-revoke-all` answer in words. Done only when the server
/// said so; every other answer says what happened and what to do, never "Done".
enum SettingsHubWebRevoke {
    static let button = "Sign out…"
    static let confirmLine = "Every phone and browser signed in to Control Web must sign in again. The glasses and the phone app stay connected."
    static let confirmButton = "Sign out every browser"
    /// The row draws where the phone sign-in does: hidden on a server without Control Web sign-in (PhoneSignInState's
    /// serverTooOld, the same test as PhoneSignInBlock).
    static func shown(phoneSignInTooOld: Bool) -> Bool { !phoneSignInTooOld }
    static func result(transport: String?, httpStatus: Int?) -> (line: String, ok: Bool) {
        switch transport {
        case "answered": return ("Done. Every browser is signed out. Sign in again with Open COS on your phone.", true)
        case "unsupported": return ("This COS server cannot sign browsers out yet. Update the server in System and updates.", false)
        case "not_ready": return ("The COS server is not running or not verified yet. Start it, then try again.", false)
        // Q1 review M3: a timeout can come after the server already acted, so this never says nothing changed.
        case "unavailable": return ("The COS server did not answer, so COS could not confirm the sign-out. Try again in a moment.", false)
        case "no_token": return ("COS Control could not read the server's pairing token. Nothing was signed out. Run checks in System and updates.", false)
        default:
            let status = httpStatus.map { " (\($0))" } ?? ""
            return ("The server did not sign browsers out\(status). Nothing changed. Try again.", false)
        }
    }
}

/// Up and Down in the sidebar (Settings Release A): the next category, held at the first and the last.
enum SettingsHubSidebarKeys {
    enum Direction: Sendable { case up, down }
    static func next(from current: SettingsHubCategory?, _ direction: Direction) -> SettingsHubCategory {
        let all = SettingsHubCategory.allCases
        guard let current, let index = all.firstIndex(of: current) else { return direction == .down ? all[0] : all[all.count - 1] }
        switch direction {
        case .up: return all[max(0, index - 1)]
        case .down: return all[min(all.count - 1, index + 1)]
        }
    }
}

/// The breakpoints, by the width the hub is given (the window's width in both Activity frames: the hub takes the rail's
/// place in Today and the content region under the toolbar in the classic frame). The window's minimum is 760 x 560.
enum SettingsHubLayout {
    enum Mode: Equatable, Sendable { case wide, medium, narrow }
    /// Three columns from here (the sidebar, the page and On this page).
    static let wideMinimum: CGFloat = 1100
    /// The full sidebar from here; below it the sidebar is icons only.
    static let mediumMinimum: CGFloat = 900
    static let sidebarWidth: CGFloat = 264
    static let compactSidebarWidth: CGFloat = 64
    static let railWidth: CGFloat = 200
    /// The cards' reading width (the boards' 820).
    static let pageMaxWidth: CGFloat = 820
    static func mode(width: CGFloat) -> Mode {
        width >= wideMinimum ? .wide : width >= mediumMinimum ? .medium : .narrow
    }
    static func sidebar(_ mode: Mode) -> CGFloat { mode == .narrow ? compactSidebarWidth : sidebarWidth }
    static func showsRail(_ mode: Mode) -> Bool { mode == .wide }
    static func pagePadding(_ mode: Mode) -> CGFloat { mode == .narrow ? 28 : 48 }
    /// The page column's width once the sidebar, the rail and the padding are taken.
    static func pageWidth(total: CGFloat) -> CGFloat {
        let m = mode(width: total)
        return max(0, total - sidebar(m) - (showsRail(m) ? railWidth : 0) - 2 * pagePadding(m))
    }
}

/// On this page: the group in view is the last one whose top has passed `line` (measured from the top of the scroll
/// view), or the last group when the page is scrolled to its end, or the first when none has.
enum SettingsHubSpy {
    static func active(tops: [(id: String, minY: CGFloat)], line: CGFloat, atEnd: Bool) -> String? {
        guard let first = tops.first else { return nil }
        if atEnd { return tops.last?.id }
        return tops.last(where: { $0.minY <= line })?.id ?? first.id
    }
}

/// The one-line status under each category in the sidebar. Only live values the model already holds, and only when
/// they are known; anything else is the category's short static description. Never invented.
struct SettingsHubFacts: Equatable, Sendable {
    var todayHome = false
    /// Claude, Codex and Cursor: how many are ready, of how many the server reported.
    var aiReady = 0
    var aiKnown = 0
    var glassesPath: Bool?
    var liveCuesOn: Bool?
    var recording = false
    var dictationOn = false
    /// "auto", "parakeet-ultra" or "whisper", from the server's transcription settings.
    var dictationEngine: String?
    var usesParakeet: Bool?
    var whisperReady = false
    var briefEnabled: Bool?
    var briefTime: String?
    var permissionsNeed: Int?
    var petOn = false
    var serverRunning = false
    var serverChecked = false
    var updateReady = false
}

enum SettingsHubStatus {
    enum Tone: Equatable, Sendable { case plain, good, hot }
    static func line(_ category: SettingsHubCategory, _ f: SettingsHubFacts) -> (text: String, tone: Tone) {
        switch category {
        case .general:
            return (f.todayHome ? "Opens on Today" : "Opens on the classic home", .plain)
        case .ai:
            guard f.aiKnown > 0 else { return ("Claude, Codex, Cursor", .plain) }
            if f.aiReady == f.aiKnown { return (f.aiKnown == 1 ? "1 AI app ready" : "\(f.aiKnown) AI apps ready", .plain) }
            return ("\(f.aiReady) of \(f.aiKnown) AI apps ready", .hot)
        case .glasses:
            guard let glasses = f.glassesPath else { return ("Pairing and video", .plain) }
            return (glasses ? "Mac and glasses" : "Just this Mac", .plain)
        case .meetings:
            if f.recording { return ("Recording now", .hot) }
            guard let cues = f.liveCuesOn else { return ("Recording and assistant", .plain) }
            return (cues ? "Live cues on" : "Live cues off", cues ? .hot : .plain)
        case .dictation:
            guard f.dictationOn else { return ("Off", .plain) }
            if let engine = f.dictationEngine, let name = engineName[engine] { return ("On · " + name, .plain) }
            return ("On", .plain)
        case .voice:
            guard let parakeet = f.usesParakeet else { return ("Models and voice setup", .plain) }
            if parakeet { return ("Parakeet", .plain) }
            return (f.whisperReady ? "Whisper" : "Whisper not ready", f.whisperReady ? .plain : .hot)
        case .work:
            guard let enabled = f.briefEnabled else { return ("Sessions and Work chat", .plain) }
            if enabled, let time = f.briefTime, !time.isEmpty { return ("Morning brief at " + time, .plain) }
            return (enabled ? "Morning brief on" : "Morning brief off", .plain)
        case .privacy:
            guard let need = f.permissionsNeed else { return ("Permissions", .plain) }
            return need == 0 ? ("All granted", .plain) : (need == 1 ? "1 needs you" : "\(need) need you", .hot)
        case .pet:
            return (f.petOn ? "Pet on" : "Pet off", .plain)
        case .system:
            if f.updateReady { return ("Update ready", .hot) }
            guard f.serverChecked else { return ("Server and updates", .plain) }
            return f.serverRunning ? ("Server connected", .good) : ("Server not answering", .hot)
        }
    }
    static let engineName = ["auto": "Automatic", "parakeet-ultra": "Parakeet", "whisper": "Whisper"]
}
