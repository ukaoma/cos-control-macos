import AppKit
import Foundation

// Activity Today home (PLAN_control_activity_home_v2_2026-10-21), executed against fictional fixture rows: the B3 predicates
// shared by rail, headers, brief, cards and tabs, and the plan's five pin tests; the B1 tool-name guard; section 6's platform
// table and fallbacks; Running's finished hour and cap; the today and older intake split and its midnight move; quiet hours;
// the Work-run cost guards; capability gating; the layout breakpoints. Nothing is drawn, clicked, shown or played. Compiled
// with Sources/Models.swift alone (Tests/run-activity-today.sh), in Austin's time zone.

@main @MainActor struct ActivityTodayChecks {
    nonisolated(unsafe) static var ran = 0

    static func check(_ condition: Bool, _ behavior: String, _ detail: @autoclosure () -> String = "", line: UInt = #line) {
        ran += 1
        if !condition { fatalError("check failed [\(behavior)] at line \(line): \(detail())") }
    }

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }()
    static func at(_ local: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: local)!
    }
    /// The canvas day: Wednesday 2026-10-21, 2:47 PM in Austin.
    static let now = at("2026-10-21 14:47")
    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    static func ago(_ minutes: Double) -> String { iso(now.addingTimeInterval(-minutes * 60)) }

    static func session(_ id: String, _ state: String, provider: String = "claude", name: String, minutes: Double = 5, kind: String = "",
                        detail: String = "", question: String = "", workspace: String = "MU-Chief-Staff", job: String? = nil, summary: String = "") -> ClaudeSession {
        var o: [String: JSONValue] = ["id": .string(String(id.split(separator: ":").last!)), "provider": .string(provider), "name": .string(name), "state": .string(state),
                                      "updatedAt": .string(ago(1)), "stateSince": .string(ago(minutes)), "createdAt": .string(ago(minutes)),
                                      "alive": .bool(true), "waitingKind": .string(kind), "waitingDetail": .string(detail),
                                      "waitingQuestion": .string(question), "workspace": .string(workspace), "stateSource": .string("hook")]
        if let job { o["origin"] = .string("job"); o["jobLabel"] = .string(job) }
        if !summary.isEmpty { o["discussionSummary"] = .string(summary) }
        return ClaudeSession(.object(o))!
    }

    static var nextID = 0
    static func intake(_ filename: String, status: String = "ask", text: String = "Send the revised pricing") -> WorkIntakeItem {
        nextID += 1
        let id = "wi_" + String(format: "%032x", nextID)
        return WorkIntakeItem(.object(["id": .string(id), "kind": .string("ask"), "status": .string(status), "confidence": .number(0.9),
                                       "text": .string(text),
                                       "meeting": .object(["recordId": .string("ops:quilt:2026-10:" + filename), "domain": .string("quilt"),
                                                           "month": .string("2026-10"), "filename": .string(filename), "title": .string("Pricing page review")])]))!
    }
    static func mentioned(_ id: String, filename: String?) -> TaskRow {
        var o: [String: JSONValue] = ["id": .string(id), "domain": .string("quilt"), "text": .string("Card " + id), "workStage": .string("mentioned"), "stage": .string("planned")]
        if let filename {
            o["meetingRefs"] = .array([.object(["recordId": .string("ops:quilt:2026-10:" + filename), "domain": .string("quilt"), "month": .string("2026-10"),
                                                "filename": .string(filename), "title": .string("Design review")])])
        }
        return TaskRow(.object(o))!
    }
    static func group(_ id: String, name: String?, similarity: Double) -> HeldVoiceGroup {
        var o: [String: JSONValue] = ["id": .string(id), "members": .array([.object(["sessionId": .string("s-" + id), "chunkIndex": .number(3)])]), "sampleCount": .number(4)]
        if let name { o["suggestion"] = .object(["name": .string(name), "similarity": .number(similarity), "agreeing": .number(3), "of": .number(3)]) }
        return HeldVoiceGroup(.object(o))!
    }
    static func move(_ id: String, title: String, session: String? = nil) -> WorkYourMove {
        var o: [String: JSONValue] = ["id": .string(id), "workId": .string("task:quilt:" + id), "title": .string(title), "kind": .string("qa"), "action": .string("review")]
        if let session { o["activity"] = .object(["sessionId": .string(session)]) }
        return WorkYourMove(.object(o))!
    }

    static func main() async {
        guardChecks()
        intakeChecks()
        platformChecks()
        runningChecks()
        needsChecks()
        recordingSectionChecks()
        pinChecks()
        briefChecks()
        hitChecks()
        quietChecks()
        runGuardChecks()
        layoutChecks()
        stateChecks()
        composeChecks()
        actionChecks()
        await tickLoopChecks()
        dismissChecks()
        yourMoveShapeChecks()
        summaryChecks()
        await refreshReadQueueChecks()
        nextUpChecks()
        askAboutChecks()
        prepRowsChecks()
        print("PASS: Activity Today home: \(ran) checks (predicates, five pin tests, tool-name guard, platform table, finished hour and cap, intake split and midnight, quiet hours, cost guards, capability gating, layout, dismiss and undo)")
    }


    static func refreshReadQueueChecks() async {
        let queue = TodayReadQueue()
        var start: CheckedContinuation<Void, Never>?
        var release: CheckedContinuation<Void, Never>?
        var events: [String] = []
        let entered = Task { @MainActor in
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in start = c }
        }
        // Wait until the entry waiter is installed, without elapsed-time assumptions.
        while start == nil { await Task.yield() }
        let first = Task { @MainActor in
            await queue.run(force: false) {
                events.append("tick")
                start?.resume(); start = nil
                await withCheckedContinuation { release = $0 }
                events.append("tick done")
            }
        }
        await entered.value
        await queue.run(force: false) { events.append("duplicate tick") }
        check(events == ["tick"], "periodic ticks coalesce while a read is active")
        let forced = Task { @MainActor in await queue.run(force: true) { events.append("forced") } }
        let secondForced = Task { @MainActor in await queue.run(force: true) { events.append("second forced") } }
        await Task.yield()
        check(events == ["tick"], "Refresh waits for the pending read")
        release?.resume(); release = nil
        await first.value; await forced.value; await secondForced.value
        check(events.prefix(2) == ["tick", "tick done"] && events.count == 4, "both forced reads run after the old read without duplication")
        check(Set(events.suffix(2)) == ["forced", "second forced"], "each explicit Refresh performs its own read")
        await queue.run(force: false) { events.append("later tick") }
        check(events.last == "later tick", "the queue releases after reads finish")
        await cancelledStarterChecks()
    }

    /// QA 0.5.379: cancelling the caller that started a shared Today read (a window's `.task` ending) never cancels the
    /// read under a Refresh waiting on it; the read finishes and the Refresh then performs its own.
    static func cancelledStarterChecks() async {
        let queue = TodayReadQueue()
        var release: CheckedContinuation<Void, Never>?
        var events: [String] = []
        var sawCancellation = false
        let starter = Task { @MainActor in
            await queue.run(force: false) {
                events.append("tick")
                await withCheckedContinuation { release = $0 }
                sawCancellation = Task.isCancelled
                events.append("tick done")
            }
        }
        while release == nil { await Task.yield() }
        let refresh = Task { @MainActor in await queue.run(force: true) { events.append("refresh") } }
        await Task.yield()
        starter.cancel()
        release?.resume(); release = nil
        await starter.value; await refresh.value
        check(!sawCancellation, "the starter's cancellation never reaches the shared read")
        check(events == ["tick", "tick done", "refresh"], "the shared read finishes, then the waiting Refresh reads", events.joined(separator: ","))
    }

    // MARK: B1 tool-name guard

    static func guardChecks() {
        for name in ["AskUserQuestion", "ExitPlanMode", "Bash", " WebFetch "] {
            check(TodayHome.isBareToolName(name), "a bare tool name is caught", name)
        }
        // QA round 1 (item 9): one CamelCase word is often a brand or a title, never a tool, and it stays.
        for brand in ["ThriftCart", "MarktPOS", "DiveShop360", "HubSpot", "CigarsPOS", "LikeSew", "DeAndre"] {
            check(!TodayHome.isBareToolName(brand) && TodayHome.guarded(brand) == brand, "a brand title is never taken for a tool", brand)
        }
        let branded = session("claude:b1", "running", name: "ThriftCart")
        check(TodayHome.inFlight({ var i = TodayHome.RunInputs(); i.now = now; i.sessions = [branded]; return i }()).first?.title == "ThriftCart",
              "a brand title is never taken for a tool")
        for words in ["Bash git push", "Build the age-gate module?", "Priya", "Holiday promo landing page", "HubSpot theme settings"] {
            check(!TodayHome.isBareToolName(words), "words are not a tool name", words)
        }
        let asked = session("claude:a1", "waiting", name: "Cigars POS Gen 2 Modules", kind: "question", detail: "AskUserQuestion",
                            question: "Build the age-gate module on the sandbox homepage, or on a new draft page?")
        check(TodayHome.questionText(asked) == "Build the age-gate module on the sandbox homepage, or on a new draft page?", "the question text shows")
        let bare = session("claude:a2", "waiting", name: "Docs sweep", kind: "question", detail: "AskUserQuestion")
        check(TodayHome.questionText(bare) == nil && TodayHome.askedTitle(bare) == "Docs sweep asked you a question", "a tool name detail falls back to the words")
        let named = session("claude:a3", "waiting", name: "AskUserQuestion", kind: "question", detail: "AskUserQuestion")
        check(TodayHome.askedTitle(named) == "A session asked you a question", "a session named after a tool is not shown by that name")
        let plan = session("claude:a4", "waiting", name: "Release plan", kind: "plan", detail: "ExitPlanMode", question: "ignored")
        check(TodayHome.questionText(plan) == nil && TodayHome.askedWhy(plan) == "Has a plan for you to approve", "a plan has no question text")
        let cursor = session("cursor:c1", "waiting", provider: "cursor", name: "Bottle POS footer tweak", detail: "AskUserQuestion")
        check(TodayHome.askedTitle(cursor) == "Bottle POS footer tweak is waiting for your reply" && TodayHome.questionText(cursor) == nil, "Cursor waits read as a reply")
        let permission = session("claude:a5", "waiting", name: "Deploy", kind: "permission", detail: "Bash")
        check(TodayHome.askedWhy(permission) == nil, "a permission whose detail is a bare tool name says nothing more")
        let permission2 = session("claude:a6", "waiting", name: "Deploy", kind: "permission", detail: "Bash git push")
        check(TodayHome.askedWhy(permission2) == "Wants to run Bash git push", "a permission names its command")
    }

    // MARK: B4 intake split and the midnight move (pin 3)

    static func intakeChecks() {
        check(TodayHome.meetingDay("2026-10-21_Pricing_page_review.md") == "2026-10-21", "the meeting day is the filename's date")
        check(TodayHome.meetingDay("Pricing review.md") == nil && TodayHome.meetingDay("2026-13-01_x.md") == nil, "no parsable date: none")
        let today = intake("2026-10-21_Pricing_page_review.md")
        let older = intake("2026-10-19_Rain_POS_pricing_sync.md")
        let undated = intake("Pricing review.md")
        let accepted = intake("2026-10-21_x.md", status: "accepted")
        let cards = [mentioned("m1", filename: "2026-10-21_Design_review.md"), mentioned("m2", filename: "2026-10-12_Old.md"), mentioned("m3", filename: nil)]
        let split = TodayHome.intakeSplit(items: [today, older, undated, accepted], tasks: cards, now: now, calendar: calendar)
        check(split.today.map(\.id) == [today.id] && split.todayCards.map(\.id) == ["m1"], "today's meetings own today's suggestions")
        check(Set(split.older.map(\.id)) == [older.id, undated.id] && split.olderCards.map(\.id) == ["m2", "m3"], "older and undated go to Work")
        check(split.todayCount + split.olderCount == 3 + 3, "older + today == every open item", "\(split.todayCount) + \(split.olderCount)")
        // Pin 3: a fixture item from 23:50 is in Today at 23:59 and in Work's to sort at 00:01, with no server call.
        let late = intake("2026-10-21_Late_call.md")
        let before = TodayHome.intakeSplit(items: [late], tasks: [], now: at("2026-10-21 23:59"), calendar: calendar)
        let after = TodayHome.intakeSplit(items: [late], tasks: [], now: at("2026-10-22 00:01"), calendar: calendar)
        check(before.today.map(\.id) == [late.id] && before.older.isEmpty, "at 23:59 it is Today's")
        check(after.older.map(\.id) == [late.id] && after.today.isEmpty, "at 00:01 it is in Work's to sort")
        check(before.todayCount + before.olderCount == after.todayCount + after.olderCount, "midnight loses nothing")
    }

    // MARK: Section 6 platform table

    static func platformChecks() {
        let terminal = TodayHome.Host(app: "Terminal", terminal: true)
        let iterm = TodayHome.Host(app: "iTerm", terminal: true)
        let desktop = TodayHome.Host(app: "Claude", terminal: false)
        let cc = session("claude:t1", "running", name: "Holiday promo landing page")
        check(TodayHome.platform(cc, host: terminal) == .claudeCode && TodayHome.openFor(cc, host: terminal, cursorTrusted: true).label == "Open in Terminal", "Terminal Claude Code")
        check(TodayHome.openFor(cc, host: iterm, cursorTrusted: true).label == "Open in iTerm", "iTerm Claude Code")
        check(TodayHome.platform(cc, host: desktop) == .claude && TodayHome.openFor(cc, host: desktop, cursorTrusted: true).label == "Open in Claude", "Claude Desktop")
        check(TodayHome.openFor(cc, host: nil, cursorTrusted: true).label == "Open session", "no host known: Open session, which routes")
        let codex = session("codex:x1", "running", provider: "codex", name: "Rain POS schema audit")
        check(TodayHome.platform(codex, host: nil) == .codex && TodayHome.openFor(codex, host: nil, cursorTrusted: true).label == "Open in Codex", "Codex")
        let cursor = session("cursor:u1", "running", provider: "cursor", name: "Footer")
        let trusted = TodayHome.openFor(cursor, host: nil, cursorTrusted: true)
        let untrusted = TodayHome.openFor(cursor, host: nil, cursorTrusted: false)
        check(trusted.label == "Open in Cursor" && trusted.note == nil, "Cursor with Accessibility")
        check(untrusted.label == "In Sessions" && untrusted.note == "Open in Cursor needs Accessibility. Turn on in Settings"
              && untrusted.action == .inSessions(cursor.id), "Cursor without Accessibility falls back to Sessions and says why")
        var work = session("claude:w1", "waiting", name: "Pricing page QA pass"); work.workRunning = true
        check(TodayHome.platform(work, host: terminal) == .work && TodayHome.openFor(work, host: terminal, cursorTrusted: true).label == "In Sessions",
              "a Work run the server holds cannot open in an app")
        let job = session("claude:j1", "running", name: "x", job: "Meeting watcher")
        check(TodayHome.platform(job, host: nil) == .routine, "a scheduled job is a routine row")
        for platform in TodayHome.Platform.allCases {
            check(platform.badge.count >= 4 && platform.badge.first!.isUppercase, "badges are spelled words, never monograms", platform.badge)
        }
    }

    // MARK: Running

    static func runningInputs() -> TodayHome.RunInputs {
        var input = TodayHome.RunInputs()
        input.now = now; input.calendar = calendar
        input.sessions = [
            session("claude:t1", "running", name: "Holiday promo landing page", minutes: 12),
            session("codex:x1", "running", provider: "codex", name: "Rain POS schema audit", minutes: 8),
            session("claude:a1", "waiting", name: "Cigars POS Gen 2 Modules", kind: "question", detail: "AskUserQuestion",
                    question: "Build the age-gate module on the sandbox homepage, or on a new draft page?"),
            session("cursor:c1", "waiting", provider: "cursor", name: "Bottle POS footer tweak", minutes: 3),
        ]
        input.hosts = ["claude:t1": TodayHome.Host(app: "Terminal", terminal: true)]
        input.workRuns = [TodayHome.WorkRun(id: "r1", title: "Pricing page QA pass", sessionID: nil, jobIDs: ["job-w1"], startedAt: now.addingTimeInterval(-360))]
        input.recordings = [TodayHome.Recording(sessionId: "g2-1", start: at("2026-10-21 14:29"), isMac: false)]
        input.jobs = [
            TodayHome.ActiveJob(.object(["jobId": .string("job-q1"), "origin": .string("person"), "title": .string("What did Dana say about renewal timing?"), "elapsedMs": .number(40_000), "messageNo": .number(3120)]), receivedAt: now)!,
            TodayHome.ActiveJob(.object(["jobId": .string("job-w1"), "origin": .string("task"), "title": .string("Pricing page QA pass"), "elapsedMs": .number(360_000)]), receivedAt: now)!,
        ]
        input.finished = [
            TodayHome.Finished(id: "claude:f1", title: "Testimonial HubDB refresh", provider: "claude", finishedAt: now.addingTimeInterval(-4 * 60)),
            TodayHome.Finished(id: "claude:f2", title: "Old one", provider: "claude", finishedAt: now.addingTimeInterval(-61 * 60)),
        ]
        input.event = TodayHome.NextEvent(title: "Northwind renewal", start: at("2026-10-21 15:30"))
        return input
    }

    static func runningChecks() {
        let input = runningInputs()
        let rows = TodayHome.inFlight(input)
        check(rows.map(\.platform) == [.claudeCode, .codex, .work, .glasses, .question], "grouped by platform in section 6's order", "\(rows.map(\.platform))")
        check(rows[0].detail == "in Terminal, working 12 min" && rows[0].openLabel == "Open in Terminal", "the Terminal row", rows[0].detail)
        check(rows[0].voiceLabel == "Claude Code in Terminal, Holiday promo landing page, working 12 minutes, Open in Terminal", "VoiceOver reads the row and its Open", rows[0].voiceLabel)
        check(rows[2].detail == "from Work, on the server, 6 min" && rows[2].openLabel == "In Sessions", "a Work run")
        check(rows[3].title == "Recording from 2:29 PM" && rows[3].openLabel == "Live view", "a G2 recording has no title of its own", rows[3].title)
        check(rows[4].detail == "COS is answering, 40 s" && rows[4].open == .messages(3120), "a glasses question opens its conversation")
        check(rows.filter { $0.title == "Pricing page QA pass" }.count == 1, "a Work run's server job is the Work row, never a second row")
        var stray = input
        stray.jobs = [TodayHome.ActiveJob(.object(["jobId": .string("job-o9"), "origin": .string("other"), "title": .string("Meeting review"), "elapsedMs": .number(9000)]), receivedAt: now)!,
                      TodayHome.ActiveJob(.object(["jobId": .string("job-t9"), "origin": .string("task"), "title": .string("Fix the H1"), "elapsedMs": .number(9000)]), receivedAt: now)!]
        let strayRows = TodayHome.inFlight(stray)
        check(!strayRows.contains { $0.id == "job:job-o9" } && strayRows.contains { $0.id == "job:job-t9" && $0.platform == .work },
              "an unmatched `other` job is skipped; a task dispatch shows once as Work")
        check(TodayHome.Platform.question.badge == "Question", "a person's question is not claimed for the glasses")
        check(!rows.contains { $0.id.contains("claude:a1") || $0.id.contains("cursor:c1") }, "a waiting session is never in Running")
        check(rows.allSatisfy(\.working) && rows.allSatisfy { !$0.finished }, "every in-flight row pulses")
        var older = input; older.jobs = nil
        check(!TodayHome.inFlight(older).contains { $0.platform == .question }, "an older server (no capability): no glasses questions, and no error")
        var overlap = input; overlap.recordings = [TodayHome.Recording(sessionId: "g2-2", start: at("2026-10-21 15:28"), isMac: false)]
        check(TodayHome.inFlight(overlap).contains { $0.title == "Northwind renewal" }, "a recording that starts with the calendar event takes its title")

        let finished = TodayHome.finishedRows(input)
        check(finished.map(\.title) == ["Testimonial HubDB refresh"] && finished[0].detail == "finished 4 min ago" && !finished[0].working,
              "finished within the hour, muted, no pulse; a row at 61 min is gone")
        var sixty = input; sixty.finished = [TodayHome.Finished(id: "claude:f3", title: "Edge", provider: "claude", finishedAt: now.addingTimeInterval(-3600))]
        check(TodayHome.finishedRows(sixty).count == 1, "a row at exactly 60 min still shows")
        let view = TodayHome.runningView(inFlight: rows, finished: finished, cap: 6)
        check(view.count == 5 && view.shown.count == 5 && view.finished.count == 1 && view.moreLabel == nil, "five running and one finished fit the cap of six")

        var many = input
        many.sessions += (0..<6).map { session("claude:m\($0)", "running", name: "Agent \($0)", minutes: Double($0 + 1)) }
        let crowded = TodayHome.runningView(inFlight: TodayHome.inFlight(many), finished: TodayHome.finishedRows(many), cap: 6)
        check(crowded.count == 11 && crowded.shown.count == 6 && crowded.finished.isEmpty && crowded.moreLabel == "5 more running, and 1 finished",
              "8 or more running: six shown, finished drop first, N more in Sessions", crowded.moreLabel ?? "nil")
        let stacked = TodayHome.runningView(inFlight: rows, finished: finished, cap: 3)
        check(stacked.shown.count == 3 && stacked.moreLabel == "2 more running, and 1 finished", "stacked: three rows above the fold", stacked.moreLabel ?? "nil")

        var dupes = input
        dupes.sessions = [session("claude:d1", "running", name: "Footer tweak", workspace: "Bottle POS"), session("claude:d2", "running", name: "Footer tweak", workspace: "IT Retail")]
        dupes.workRuns = []; dupes.recordings = []; dupes.jobs = []; dupes.finished = []
        check(Set(TodayHome.inFlight(dupes).map(\.title)) == ["Footer tweak, Bottle POS", "Footer tweak, IT Retail"], "duplicate titles get their repo")
    }

    // MARK: Needs you

    static func needInputs(_ run: TodayHome.RunInputs) -> TodayHome.NeedInputs {
        var input = TodayHome.NeedInputs()
        input.now = now; input.calendar = calendar
        input.waiting = run.sessions
        input.hosts = run.hosts
        input.voiceGroups = [group("vg1", name: "Priya Shah", similarity: 0.82)]
        input.groupMeeting = ["vg1": "Design review"]
        input.yourMove = [move("mv1", title: "the Rain POS pricing table copy"), move("mv2", title: "Footer", session: "cursor:c1")]
        input.memoriesToReview = 7
        input.memoriesTotal = 7
        input.olderToSort = 23
        return input
    }

    static func needsChecks() {
        let rows = TodayHome.things(needInputs(runningInputs()))
        check(rows.map(\.kind) == [.session, .session, .voice, .work, .memories, .olderToSort], "ranked: sessions, voices, Work, memories, older", "\(rows.map(\.kind))")
        // 0.5.387 (D4): a question at the session's own prompt names where to answer it; no host read yet, so no app named.
        check(rows[0].title == "Cigars POS Gen 2 Modules asked you a question" && rows[0].quote?.hasPrefix("Build the age-gate") == true
              && rows[0].openLabel == "Answer at its prompt" && rows[0].answersAtPrompt,
              "the oldest question first, its text read only, and the prompt it is answered at")
        check(!rows[1].answersAtPrompt, "a Cursor wait keeps its one Open")
        check(rows[1].openLabel == "Open in Cursor", "a Cursor wait opens in Cursor")
        check(rows[2].why == "Sounds like Priya Shah, similarity 0.82." && rows[2].title == "Name a voice from Design review", "a voice shows its similarity, never agreeing counts")
        check(!rows.contains { $0.move?.id == "mv2" }, "a Work item for a waiting session is that session's row")
        check(rows[4].title == "Review 7 memories" && rows[4].items == 7 && rows[4].why == "7 to review", "a thing carries its item count")
        var bigger = needInputs(runningInputs()); bigger.memoriesTotal = 23
        check(TodayHome.things(bigger)[4].why == "Next 7 of 23", "Next 7 of 23 when To review holds more")
        var unnamed = needInputs(runningInputs()); unnamed.groupMeeting = [:]; unnamed.groupStart = ["vg1": at("2026-10-21 13:00")]
        check(TodayHome.things(unnamed)[2].title == "Name a voice from a 1:00 PM recording", "without a meeting join: the start time")
        check(Set(rows.map(\.id)).count == rows.count, "no id twice")
        check(TodayHome.shortLabel(rows[5]) == "sort 23 older suggestions in Work", "the Show more line's words")

        // Miles's Mac, 10/22: 130 held groups, 3 with a name to confirm, read as "128 need you".
        var crowd = needInputs(runningInputs())
        crowd.voiceGroups = (0..<5).map { group("vs\($0)", name: "Person \($0)", similarity: 0.8) } + (0..<125).map { group("vu\($0)", name: nil, similarity: 0) }
        crowd.groupMeeting = [:]
        let crowdRows = TodayHome.things(crowd)
        let held = crowdRows.filter { $0.kind == .heldVoices }
        check(crowdRows.filter { $0.kind == .voice }.count == TodayHome.voiceRowLimit, "at most voiceRowLimit voices one by one", "\(crowdRows.filter { $0.kind == .voice }.count)")
        check(held.count == 1 && held[0].items == 127 && held[0].why == "127 held voices without a name yet." && held[0].openLabel == "Open Speakers",
              "the rest fold into one row that opens Speakers", held.first?.why ?? "none")
        check(crowdRows.count == rows.count - 1 + TodayHome.voiceRowLimit + 1, "130 groups are 4 rows, not 130", "\(crowdRows.count)")
        var today = needInputs(runningInputs()); today.groupMeeting = [:]
        today.voiceGroups = [group("vt", name: nil, similarity: 0), group("vo", name: nil, similarity: 0)]
        today.groupStart = ["vt": at("2026-10-21 13:00"), "vo": at("2026-10-12 13:00")]
        let todayRows = TodayHome.things(today)
        check(todayRows.contains { $0.id == "voice:vt" } && !todayRows.contains { $0.id == "voice:vo" } && todayRows.contains { $0.kind == .heldVoices && $0.items == 1 },
              "an unnamed voice heard today stays its own row; an older one folds")
        // 0.5.340: a saved Mac recording carries no server count; Speakers' visit says Voice 1 and Voice 2 need names, and
        // the Ext remainder beside them is not a third (MacVoiceLabel.unnamedCount). Today reads that count.
        var mac = needInputs(runningInputs()); mac.voiceGroups = []
        let macMeeting = ReviewableMeeting(.object(["sessionId": .string("mac_0a1b2c3d-0000-4000-8000-000000000001"), "title": .string("Vendor call"),
                                                    "date": .string("2026-10-21"), "time": .string("13:00")]))!
        var memory = SpeakerListMemory()
        memory.recordVisit(macMeeting.sessionId, voices: 3, unattributedVoices: MacVoiceLabel.unnamedCount(["Voice 1", "Voice 2", "Ext"]))
        guard case .needsNames(let macCount) = memory.voiceTag(for: macMeeting) else { fatalError("the Mac meeting needs names") }
        mac.meetingsToName = [macMeeting]; mac.meetingUnnamed = [macMeeting.sessionId: macCount]
        let macRow = TodayHome.things(mac).first { $0.kind == .meetingVoices }
        check(macRow?.why == "2 speakers have no name yet." && macRow?.items == 2, "0.5.340: a Mac recording's Voice 1 and Voice 2 are 2 voices to name, never 3 with Ext", macRow?.why ?? "none")
        var macUnknown = mac; macUnknown.meetingUnnamed = [:]
        check(TodayHome.things(macUnknown).first { $0.kind == .meetingVoices }?.why == "0 speakers have no name yet.", "without Speakers' count the row falls back to the server's, as before")
        let crowdFrame = TodayHome.compose(dayInputs(runningInputs(), crowd))
        check(crowdFrame.counts.voicesToName == 130 && crowdFrame.counts.needs == crowdRows.count, "Speakers still counts every voice; Today counts things", "\(String(describing: crowdFrame.counts.voicesToName))")
    }

    // MARK: The plan's pin tests

    /// Every source answered, the calendar read: the day as the production composition draws it (TodayHome.compose).
    static func answeredSources() -> TodayHome.SourceInputs {
        TodayHome.SourceInputs(reachable: true, sessions: .answered, voices: .answered, memories: .answered, work: .answered)
    }
    static func dayInputs(_ run: TodayHome.RunInputs, _ need: TodayHome.NeedInputs, sources: TodayHome.SourceInputs? = nil) -> TodayHome.HomeInputs {
        var input = TodayHome.HomeInputs()
        input.run = run
        input.need = need
        input.sources = sources ?? answeredSources()
        input.facts.memoriesToReview = need.memoriesToReview
        input.facts.memoriesTotal = need.memoriesTotal
        input.facts.calendarRead = true
        input.facts.voicesLoaded = need.voiceGroups != nil
        input.facts.yourMoveLoaded = need.yourMove != nil
        input.split = need.olderToSort.map { n in
            var split = TodayHome.IntakeSplit()
            split.olderCards = (0..<n).map { mentioned("o\($0)", filename: "2026-10-12_Old.md") }
            return split
        }
        return input
    }
    static func dayCounts(_ run: TodayHome.RunInputs, _ need: TodayHome.NeedInputs) -> (TodayHome.Counts, [TodayHome.NeedRow], [TodayHome.RunRow]) {
        let frame = TodayHome.compose(dayInputs(run, need))
        return (frame.counts, frame.needs, frame.running)
    }

    /// Miles, 2026-10-31: "those should be the top items above 'running' ... a dedicated section near TODAY."
    static func recordingSectionChecks() {
        var run = runningInputs()
        run.recordings = [TodayHome.Recording(sessionId: "mac_1", start: now.addingTimeInterval(-720), isMac: true, title: "Zoom meeting 2:05 PM", canStop: true),
                          TodayHome.Recording(sessionId: "g2-1", start: now.addingTimeInterval(-240), isMac: false)]
        let frame = TodayHome.compose(dayInputs(run, TodayHome.NeedInputs()))
        // In the section, once each, newest first as Running was.
        check(frame.recordings.map(\.id) == ["recording:g2-1", "recording:mac_1"], "[recording section lists every recording]", "\(frame.recordings.map(\.id))")
        check(frame.recordings.allSatisfy { $0.recording != nil }, "[recording section lists every recording]", "each row knows it records")
        let macRow = frame.recordings[1], glassesRow = frame.recordings[0]
        // Never also in Running, and Running's count is what Running lists.
        check(!frame.running.contains { $0.id.hasPrefix("recording:") || $0.recording != nil }, "[a recording is never also in Running]", "\(frame.running.map(\.id))")
        check(frame.counts.running == frame.running.count && frame.counts.running == 4, "[Running's count leaves recordings out]", "\(frame.counts.running)")
        check(frame.counts.recordings == 2, "[the count of recordings]", "\(frame.counts.recordings)")
        // The brief does not repeat what sits right above it.
        check(!TodayHome.brief(frame.counts, calendar: calendar).lowercased().contains("record"), "[the brief does not repeat a recording]", TodayHome.brief(frame.counts, calendar: calendar))
        // Absent when nothing records, and then nothing about Today changes.
        var quiet = runningInputs(); quiet.recordings = []
        let none = TodayHome.compose(dayInputs(quiet, TodayHome.NeedInputs()))
        check(none.recordings.isEmpty && none.counts.recordings == 0, "[no recording, no section]", "\(none.recordings.map(\.id))")
        // Every row keeps its open action: the live view.
        check(macRow.open == .liveView("mac_1") && glassesRow.open == .liveView("g2-1") && macRow.openLabel == "Live view", "[a recording opens its live view]", "")
        // Title: the Mac's own, or the time for glasses, which have none.
        check(macRow.title == "Zoom meeting 2:05 PM", "[a Mac recording shows its title]", macRow.title)
        check(glassesRow.title.hasPrefix("Recording from "), "[a glasses recording shows its start]", glassesRow.title)
        // Where and how long, or saving.
        let mac = macRow.recording!, glasses = glassesRow.recording!
        check(TodayHome.recordingLine(mac, now: now) == "Recording on this Mac, 12 min", "[where it records and how long]", TodayHome.recordingLine(mac, now: now))
        check(TodayHome.recordingLine(glasses, now: now) == "Recording on your glasses, 4 min", "[where it records and how long]", TodayHome.recordingLine(glasses, now: now))
        var saving = mac; saving.saving = "Saving…"
        check(TodayHome.recordingLine(saving, now: now) == "Saving…", "[a stopped recording says it is saving]", "")
        // Only this Mac's capture has Stop and save. Glasses stop on the glasses.
        check(mac.canStop && !glasses.canStop, "[Stop and save is for this Mac only]", "")
        check(TodayHome.recordingStopNote(mac) == nil && TodayHome.recordingStopNote(glasses) == "Stop it on the glasses", "[glasses say they stop on the glasses]", "")
        check(TodayHome.recordingStopNote(TodayHome.Recording(sessionId: "phone_1", start: nil, isMac: false)) == PhoneMeetingCapture.stopNote, "[iPhone says where it stops]", "")
        // A recording the server counts and no row names: the device is not known, so no words claim the glasses.
        let unknown = TodayHome.Recording(sessionId: "", start: nil, isMac: false)
        check(unknown.isUnknown && !mac.isUnknown && !glasses.isUnknown && !TodayHome.Recording(sessionId: "phone_1", start: nil, isMac: false).isUnknown, "[an unnamed recording is unknown]", "")
        check(TodayHome.recordingLine(unknown, now: now) == "Recording, device not shown", "[an unnamed recording does not claim the glasses]", TodayHome.recordingLine(unknown, now: now))
        check(TodayHome.recordingStopNote(unknown) == "Stop it where it started", "[an unnamed recording does not claim the glasses]", "\(String(describing: TodayHome.recordingStopNote(unknown)))")
        var unnamedRun = runningInputs(); unnamedRun.recordings = [unknown]
        let unnamedRow = TodayHome.compose(dayInputs(unnamedRun, TodayHome.NeedInputs())).recordings.first
        check(unnamedRow?.title == "Recording now" && unnamedRow?.detail.lowercased().contains("glasses") == false, "[an unnamed recording does not claim the glasses]", "\(String(describing: unnamedRow?.detail))")
        // A Mac capture the server still counts after this Mac let go of it is a Mac row, not a recording of an unnamed device.
        check(TodayHome.nonMacLive(serverLive: 1, liveSessionIDs: ["mac_a"], macHeld: false, captureID: nil) == 0, "[a saved Mac capture is no unnamed recording]", "left occupied, still counted")
        check(TodayHome.nonMacLive(serverLive: 2, liveSessionIDs: ["mac_a"], macHeld: true, captureID: "mac_a") == 1, "[a Mac capture is counted once]", "its row and the one held are one session, so a second live one still shows")
        check(TodayHome.nonMacLive(serverLive: 2, liveSessionIDs: ["mac_a", "g2-1"], macHeld: true, captureID: "mac_a") == 1, "[a glasses meeting beside it still counts]", "")
        check(TodayHome.nonMacLive(serverLive: 2, liveSessionIDs: ["mac_a", "mac_b"], macHeld: true, captureID: "mac_a") == 0, "[another Mac's capture is a Mac row too]", "")
        check(TodayHome.nonMacLive(serverLive: 1, liveSessionIDs: [], macHeld: true, captureID: nil) == 0, "[a capture before the server knows]", "")
        check(TodayHome.nonMacLive(serverLive: 1, liveSessionIDs: [], macHeld: false, captureID: nil) == 1 && TodayHome.nonMacLive(serverLive: nil, liveSessionIDs: [], macHeld: false, captureID: nil) == 0,
              "[something the server counts and no row names]", "")
        check(TodayHome.nonMacLive(serverLive: 0, liveSessionIDs: ["mac_a"], macHeld: true, captureID: "mac_a") == 0, "[never below zero]", "")
        // A recording that has stopped and is saving is the section's Saving. The rail does not call it a recording.
        var savingRun = runningInputs()
        savingRun.recordings = [TodayHome.Recording(sessionId: "mac_2", start: now.addingTimeInterval(-60), isMac: true, title: "Zoom", saving: "Saving…", canStop: false)]
        let savingFrame = TodayHome.compose(dayInputs(savingRun, TodayHome.NeedInputs()))
        check(savingFrame.recordings.count == 1 && savingFrame.counts.recordings == 0, "[a saving recording is no recording on the rail]", "\(savingFrame.recordings.count) rows, \(savingFrame.counts.recordings) counted")
        savingRun.recordings.append(TodayHome.Recording(sessionId: "g2-1", start: now.addingTimeInterval(-240), isMac: false))
        let mixedFrame = TodayHome.compose(dayInputs(savingRun, TodayHome.NeedInputs()))
        check(mixedFrame.recordings.count == 2 && mixedFrame.counts.recordings == 1, "[a saving recording is no recording on the rail]", "one saving, one live")
        // The rail: a recording comes first, and the line stays short enough not to wrap.
        func rail(_ c: TodayHome.Counts) -> TodayHome.Story { TodayHome.story("today", c, now: now, calendar: calendar) }
        var one = TodayHome.Counts(); one.recordings = 1; one.needs = 4; one.running = 3; one.settled = true
        check(rail(one) == TodayHome.Story(text: "1 recording, 4 need you", hot: true), "[the rail says recording first]", rail(one).text)
        one.needs = 0
        check(rail(one) == TodayHome.Story(text: "1 recording", hot: true), "[the rail says recording first]", rail(one).text)
        one.recordings = 0; one.needs = 4
        check(rail(one) == TodayHome.Story(text: "4 need you, 3 running", hot: true), "[the rail without a recording]", rail(one).text)
    }

    static func pinChecks() {
        let run = runningInputs()
        let need = needInputs(run)
        let (c, needs, running) = dayCounts(run, need)
        // Pin 1: identical numbers on rail, header, brief and tab.
        check(TodayHome.story("today", c, now: now, calendar: calendar).text == "1 recording, 6 need you", "Today's rail story", TodayHome.story("today", c, now: now, calendar: calendar).text)
        check(c.needs == needs.count && c.running == running.count, "header == rows for Needs you and Running")
        let waiting = TodayHome.waitingSessions(run.sessions)
        check(c.sessionsWaiting == waiting.count && c.sessionsWaiting == needs.filter { $0.kind == .session }.count, "Sessions rail == Needs you session rows == Sessions' Waiting list")
        check(TodayHome.story("sessions", c, now: now, calendar: calendar).text == "2 waiting on you, 3 working", "Sessions' rail story",
              TodayHome.story("sessions", c, now: now, calendar: calendar).text)
        check(TodayHome.story("work", c, now: now, calendar: calendar).text == "1 needs you, 23 older to sort", "Work's rail story")
        check(TodayHome.card("sessions", c, now: now, calendar: calendar).tag == "2 waiting", "the Sessions card uses the same count")
        check(TodayHome.story("memories", c, now: now, calendar: calendar).text == "7 to review" && TodayHome.card("memories", c, now: now, calendar: calendar).tag == "7 to review",
              "Memories rail and card agree")
        check(TodayHome.story("speakers", c, now: now, calendar: calendar).text == "1 voice to name", "Speakers' rail")
        check(TodayHome.story("meetings", c, now: now, calendar: calendar).text == "Next at 3:30 PM", "Meetings' rail")
        // Pin 2: working to waiting moves the session from Running to Needs you in the same refresh.
        var moved = run
        moved.sessions[0] = session("claude:t1", "waiting", name: "Holiday promo landing page", kind: "question")
        let (mc, mneeds, mrunning) = dayCounts(moved, needInputs(moved))
        check(!mrunning.contains { $0.id == "session:claude:t1" } && mneeds.contains { $0.id == "session:claude:t1" }, "the session left Running and entered Needs you")
        check(mc.running == c.running - 1 && mc.needs == c.needs + 1, "both counts moved together")
        // Pin 5: a Needs you row never has a Running row's id.
        let runIDs = Set(running.compactMap { $0.id.hasPrefix("session:") ? $0.id : nil })
        check(runIDs.isDisjoint(with: Set(needs.map(\.id))), "no Needs you id is a Running id")
        // The tool-name guard on every surface: a session waiting on AskUserQuestion never shows the tool name.
        var tool = run
        tool.sessions = [session("claude:z1", "waiting", name: "Docs", kind: "question", detail: "AskUserQuestion", question: "AskUserQuestion")]
        let (tc, tneeds, trunning) = dayCounts(tool, needInputs(tool))
        var text = [TodayHome.brief(tc, calendar: calendar)] + ["today", "sessions", "work", "messages", "speakers", "meetings", "memories", "threads", "dictation"].map { TodayHome.story($0, tc, now: now, calendar: calendar).text }
        text += tneeds.flatMap { [$0.title, $0.quote, $0.why, $0.source, $0.openLabel].compactMap { $0 } }
        text += trunning.flatMap { [$0.title, $0.detail, $0.openLabel, $0.voiceLabel] }
        check(!text.contains { $0.contains("AskUserQuestion") }, "AskUserQuestion never renders on home or rail")
        // Rail counts use the same functions as the lists (memories: To review's first page).
        check(TodayHome.memoriesStory(7, total: 7) == "7 to review" && TodayHome.memoriesStory(7, total: nil) == "7 to review", "To review opens on the same 7")
    }

    // MARK: ⌘K word-search hits (0.5.361, QA item 2): the guards the session list already has

    static func hitChecks() {
        let hit = session("claude:aaaa1111", "recent", name: "Ask COS run about pricing")
        func openAction(_ s: ClaudeSession) -> TodayHome.OpenAction { TodayHome.openFor(s, host: nil, cursorTrusted: false).action }
        // Not in the list and no Work receipt: nothing to hold, so Return opens it on its platform.
        let plain = ClaudeSession.listed(hit: hit, loaded: [], workSessionIDs: [], runningWorkSessionIDs: [])
        check(!plain.heldByServer && !plain.fromWork && openAction(plain) == .platform(plain.id), "a plain hit opens on its platform")
        // A Work New session the COS server is still running, named by its full id in the receipt: the hit's 8 characters still match.
        let full = "claude:aaaa1111-2222-3333-4444-555555555555"
        let running = ClaudeSession.listed(hit: hit, loaded: [], workSessionIDs: [full], runningWorkSessionIDs: [full])
        check(running.workRunning && running.heldByServer && running.fromWork, "a hit of a running Work session is held by the server")
        check(openAction(running) == .inSessions(running.id) && TodayHome.openFor(running, host: nil, cursorTrusted: false).label == "In Sessions",
              "a hit of a running Work session opens in Sessions and never imports into Claude")
        // A finished Work session is marked as work and may open.
        let finished = ClaudeSession.listed(hit: hit, loaded: [], workSessionIDs: [full], runningWorkSessionIDs: [])
        check(finished.fromWork && !finished.workRunning && !finished.heldByServer, "a hit of a finished Work session is work, and not held")
        // The loaded row is the truth when the list has the session: it carries the live state and the marks.
        var row = session("claude:aaaa1111", "running", name: "Ask COS run about pricing")
        row.workRunning = true
        let fromList = ClaudeSession.listed(hit: hit, loaded: [session("claude:bbbb2222", "recent", name: "other"), row], workSessionIDs: [], runningWorkSessionIDs: [])
        check(fromList.workRunning && fromList.state == "running" && fromList.id == row.id, "a hit the list holds is the list's row")
        check(!ClaudeSession.listed(hit: hit, loaded: [session("claude:bbbb2222", "recent", name: "other")], workSessionIDs: [], runningWorkSessionIDs: []).heldByServer,
              "another loaded row does not mark a hit")
        // The list names the session by its full id and the hit by 8 characters: still the list's row, with its live state.
        var fullRow = session(full, "running", name: "Ask COS run about pricing")
        fullRow.workRunning = true
        let byPrefix = ClaudeSession.listed(hit: hit, loaded: [fullRow], workSessionIDs: [], runningWorkSessionIDs: [])
        check(byPrefix.id == full && byPrefix.workRunning && byPrefix.heldByServer, "a hit the list names by its full id is the list's row")
        // The Sessions tab's search merges its instant hits and the helper's: one row per session, whichever id names it (round 2).
        let instantHit = SessionSearchHit(session: session("claude:aaaa1111", "recent", name: "Ask COS run about pricing"), snippet: "", score: 0.4)
        let remoteHit = SessionSearchHit(session: session(full, "recent", name: "Ask COS run about pricing"), snippet: "pricing", score: 0.9)
        let other = SessionSearchHit(session: session("claude:bbbb2222", "recent", name: "Another"), snippet: "", score: 0.5)
        let mergedRows = SessionSearchHit.merged([instantHit, other], [remoteHit])
        check(mergedRows.map(\.id) == [full, "claude:bbbb2222"] && mergedRows.first?.score == 0.9, "the search merge keeps one row for a session named two ways", "\(mergedRows.map(\.id))")
        check(SessionSearchHit.merged([remoteHit], [instantHit]).map(\.id) == [full], "the search merge does not care which side came first", "")
        check(SessionSearchHit.merged([instantHit], [SessionSearchHit(session: session("aaaa1111", "recent", provider: "codex", name: "Codex"), snippet: "", score: 0.3)]).count == 2, "the search merge keeps two providers apart", "")
        // A scheduled job (origin job) is a routine, held and opened in Sessions.
        let job = session("claude:cccc3333", "recent", name: "Nightly sync", job: "Nightly sync")
        let jobHit = ClaudeSession.listed(hit: job, loaded: [], workSessionIDs: [], runningWorkSessionIDs: [])
        check(jobHit.heldByServer && openAction(jobHit) == .inSessions(jobHit.id), "a hit that says it is a job is held")
    }

    // MARK: Pin 4: the brief is built only from the counts

    static func briefChecks() {
        let run = runningInputs()
        let (c, _, _) = dayCounts(run, needInputs(run))
        check(TodayHome.brief(c, calendar: calendar) == "Two sessions are waiting on you, and Northwind renewal starts at 3:30 PM. Three agents are working and COS is answering a question.",
              "the canvas brief", TodayHome.brief(c, calendar: calendar))
        var quiet = TodayHome.Counts(); quiet.calendarRead = true; quiet.settled = true
        check(TodayHome.brief(quiet, calendar: calendar) == "Nothing is waiting on you, and your calendar is clear for the rest of the day.", "the caught-up brief")
        var unread = TodayHome.Counts(); unread.needs = 1; unread.settled = true
        check(TodayHome.brief(unread) == "One thing needs you.", "no calendar read: nothing said about it")
        var routine = TodayHome.Counts(); routine.routinesRunning = 2; routine.agentsWorking = 1; routine.settled = true
        check(TodayHome.brief(routine) == "Nothing is waiting on you. One agent is working and two routines are running.", "routines", TodayHome.brief(routine))
        // QA round 1 (item 1): nothing says "nothing" until every source answered.
        let loading = TodayHome.Counts()
        check(TodayHome.brief(loading) == "Still reading what needs you." && TodayHome.story("today", loading, now: now, calendar: calendar).text == "Reading",
              "no false caught up while loading", TodayHome.brief(loading))
        check(TodayHome.story("sessions", loading, now: now, calendar: calendar).text != "No agents running"
              && TodayHome.card("sessions", loading, now: now, calendar: calendar).story != "No agents are running.", "sessions still loading: no false no agents")
        var failedWork = TodayHome.Counts(); failedWork.failedSources = [.work]
        check(TodayHome.brief(failedWork) == "Couldn't read Work, so this may not be everything." && !TodayHome.brief(failedWork).contains("Nothing"),
              "no false caught up after a source failed", TodayHome.brief(failedWork))
        var failedSessions = TodayHome.Counts(); failedSessions.needs = 2; failedSessions.failedSources = [.sessions]
        check(TodayHome.brief(failedSessions) == "Two things need you so far. Couldn't read your sessions.",
              "a failed session read is named beside the counts, never as nothing running", TodayHome.brief(failedSessions))
        var partial = TodayHome.Counts(); partial.needs = 2
        check(TodayHome.brief(partial) == "Two things need you so far.", "a count before every source answered says so far", TodayHome.brief(partial))
        var clearUnknown = TodayHome.Counts(); clearUnknown.settled = true
        check(TodayHome.brief(clearUnknown) == "Nothing is waiting on you.", "the calendar is never called clear unless the server said it read it")
        // 0.5.361: the headline reads the quiet-hours fold, in the words ⌘K uses (SetupAssistant.Center.canWaitLine). Six folded and
        // nothing else is "can wait", never "need you"; some folded and some not counts only what is left; a session question never folds.
        var allFolded = TodayHome.Counts(); allFolded.needs = 6; allFolded.folded = 6; allFolded.settled = true
        check(TodayHome.brief(allFolded) == "Six things can wait until tomorrow.", "everything folded reads as can wait", TodayHome.brief(allFolded))
        var oneFolded = TodayHome.Counts(); oneFolded.needs = 1; oneFolded.folded = 1; oneFolded.settled = true
        check(TodayHome.brief(oneFolded) == "One thing can wait until tomorrow.", "everything folded reads as can wait", TodayHome.brief(oneFolded))
        var someFolded = TodayHome.Counts(); someFolded.needs = 5; someFolded.folded = 3; someFolded.settled = true
        check(TodayHome.brief(someFolded) == "Two things need you.", "the headline counts only what the fold leaves", TodayHome.brief(someFolded))
        var questionOverFold = TodayHome.Counts(); questionOverFold.needs = 4; questionOverFold.folded = 3; questionOverFold.sessionsWaiting = 1; questionOverFold.settled = true
        check(TodayHome.brief(questionOverFold) == "One session is waiting on you.", "a session question is said first, folded things after it", TodayHome.brief(questionOverFold))
        var foldedOpen = TodayHome.Counts(); foldedOpen.needs = 2; foldedOpen.folded = 2
        check(TodayHome.brief(foldedOpen) == "Two things can wait until tomorrow so far.",
              "an unsettled count says so far", TodayHome.brief(foldedOpen))
        // Work's own rail line reads the fold too (round 2): a Work row the fold moved to tomorrow can wait, and is not hot.
        var workFolded = TodayHome.Counts(); workFolded.workNeedsYou = 1; workFolded.foldedWork = 1; workFolded.olderToSort = 23; workFolded.settled = true
        check(TodayHome.story("work", workFolded, now: now, calendar: calendar) == TodayHome.Story(text: "1 can wait, 23 older to sort", hot: false),
              "Work's rail line agrees with the fold: it can wait", TodayHome.story("work", workFolded, now: now, calendar: calendar).text)
        var workSome = workFolded; workSome.workNeedsYou = 3; workSome.foldedWork = 2
        check(TodayHome.story("work", workSome, now: now, calendar: calendar) == TodayHome.Story(text: "1 needs you, 2 can wait, 23 older to sort", hot: true),
              "Work's rail line names what the fold left", TodayHome.story("work", workSome, now: now, calendar: calendar).text)
        var workPlain = workFolded; workPlain.workNeedsYou = 3; workPlain.foldedWork = 0
        check(TodayHome.story("work", workPlain, now: now, calendar: calendar) == TodayHome.Story(text: "3 need you, 23 older to sort", hot: true), "no fold, no change on Work's rail line", "")
        var noFold = TodayHome.Counts(); noFold.needs = 6; noFold.settled = true
        check(TodayHome.brief(noFold) == "Six things need you.", "no fold, no change", TodayHome.brief(noFold))
        // The rail reads the fold too (0.5.361): it counts what is left, says "can wait until tomorrow" when that is all there is,
        // and only what is left turns it hot. A recording keeps its place and names only what is left.
        func railLine(_ c: TodayHome.Counts) -> TodayHome.Story { TodayHome.story("today", c, now: now, calendar: calendar) }
        check(railLine(allFolded) == TodayHome.Story(text: "6 can wait until tomorrow", hot: false), "the rail agrees with the fold: all folded", railLine(allFolded).text)
        check(railLine(oneFolded) == TodayHome.Story(text: "1 can wait until tomorrow", hot: false), "the rail agrees with the fold: one folded", railLine(oneFolded).text)
        check(railLine(someFolded) == TodayHome.Story(text: "2 need you", hot: true), "the rail counts only what the fold leaves", railLine(someFolded).text)
        var oneLeft = TodayHome.Counts(); oneLeft.needs = 4; oneLeft.folded = 3; oneLeft.settled = true
        check(railLine(oneLeft) == TodayHome.Story(text: "1 needs you", hot: true), "the rail says 1 needs you for one left", railLine(oneLeft).text)
        var foldedRunning = allFolded; foldedRunning.running = 2
        check(railLine(foldedRunning).text == "6 can wait until tomorrow, 2 running", "the rail keeps running after the fold line", railLine(foldedRunning).text)
        var foldedRecording = allFolded; foldedRecording.recordings = 1
        check(railLine(foldedRecording) == TodayHome.Story(text: "1 recording", hot: true), "a recording names no folded things", railLine(foldedRecording).text)
        var recordingLeft = someFolded; recordingLeft.recordings = 1
        check(railLine(recordingLeft).text == "1 recording, 2 need you", "a recording names only what the fold leaves", railLine(recordingLeft).text)
        check(railLine(foldedOpen).text == "2 can wait until tomorrow" && railLine(foldedOpen).hot == false, "an unsettled count of folded things is still can wait", railLine(foldedOpen).text)
        check(railLine(noFold) == TodayHome.Story(text: "6 need you", hot: true), "no fold, no change on the rail", railLine(noFold).text)
        let a = TodayHome.brief(c, calendar: calendar), b = TodayHome.brief(c, calendar: calendar)
        check(a == b, "the brief is deterministic")
        for word in ["\u{2014}", "\u{2192}", "you said", "You said"] { check(!a.contains(word), "no em dash, arrow or attribution in the brief", word) }
    }

    // MARK: Quiet hours

    static func quietChecks() {
        check(!TodayHome.isQuiet(now: now, enabled: true, calendar: calendar), "2:47 PM on a Wednesday is not quiet")
        check(TodayHome.isQuiet(now: at("2026-10-21 18:00"), enabled: true, calendar: calendar), "6 PM is quiet")
        check(TodayHome.isQuiet(now: at("2026-10-24 10:00"), enabled: true, calendar: calendar), "Saturday is quiet")
        check(TodayHome.isQuiet(now: at("2026-10-21 03:00"), enabled: true, calendar: calendar) && !TodayHome.isQuiet(now: at("2026-10-21 06:00"), enabled: true, calendar: calendar),
              "before 6 AM on a weekday is quiet; 6 AM is not")
        check(!TodayHome.isQuiet(now: at("2026-10-24 10:00"), enabled: false, calendar: calendar), "the switch off: never quiet")
        let rows = TodayHome.things(needInputs(runningInputs()))
        let folded = TodayHome.fold(rows, quiet: true)
        check(folded.now.allSatisfy { $0.tier == 1 } && folded.now.count == 2 && folded.tomorrow.count == 4, "tiers 2 to 5 fold; session questions never fold")
        check(TodayHome.tomorrowLine(folded.tomorrow) == "For tomorrow: 4 more things", "the fold line")
        check(TodayHome.fold(rows, quiet: false).tomorrow.isEmpty, "outside quiet hours nothing folds")
        // 0.5.361, real tier 2 to 5 needs: the rail, the headline and the Needs you header all count the rows the fold leaves.
        var quietCounts = TodayHome.counts(needs: rows, running: [], finished: [])
        quietCounts.folded = folded.tomorrow.count
        quietCounts.settled = true
        let quietRail = TodayHome.story("today", quietCounts, now: now, calendar: calendar)
        check(quietCounts.needs == rows.count && quietCounts.needs - quietCounts.folded == folded.now.count,
              "the header counts the rows it lists: needs minus folded", "\(quietCounts.needs) - \(quietCounts.folded) vs \(folded.now.count)")
        check(quietRail == TodayHome.Story(text: "\(folded.now.count) need you", hot: true),
              "the rail counts the same rows as the header under quiet hours", quietRail.text)
        check(TodayHome.brief(quietCounts, calendar: calendar).hasPrefix("Two sessions are waiting on you.") && !TodayHome.brief(quietCounts, calendar: calendar).contains("Six"),
              "the headline agrees with the rail under quiet hours: the two session questions, not six things", TodayHome.brief(quietCounts, calendar: calendar))
        var onlyTomorrow = TodayHome.counts(needs: rows.filter { $0.tier != 1 }, running: [], finished: [])
        onlyTomorrow.folded = onlyTomorrow.needs
        onlyTomorrow.settled = true
        check(TodayHome.story("today", onlyTomorrow, now: now, calendar: calendar) == TodayHome.Story(text: "4 can wait until tomorrow", hot: false),
              "only tier 2 to 5 needs: the rail says they can wait, and is not hot", TodayHome.story("today", onlyTomorrow, now: now, calendar: calendar).text)
        check(TodayHome.brief(onlyTomorrow, calendar: calendar).hasPrefix("Four things can wait until tomorrow."),
              "only tier 2 to 5 needs: the headline says the same", TodayHome.brief(onlyTomorrow, calendar: calendar))
    }

    // MARK: Cost guards

    static func runGuardChecks() {
        let suite = "cos.activity-today-checks.\(getpid())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let guardrail = TodayRunGuard(defaults: defaults, calendar: calendar)
        check(guardrail.admission(target: "prep:a", inFlight: [], switchOn: false, now: now) == .switchOff, "the switch off starts nothing")
        check(guardrail.admission(target: "prep:a", inFlight: ["prep:a"], switchOn: true, now: now) == .inFlight, "one run in flight per meeting")
        check(TodayRunGuard.line(.inFlight) == "Prep in Sessions", "an in-flight prep reads Prep in Sessions")
        for _ in 0..<19 { guardrail.recordStart(now: now) }
        check(guardrail.admission(target: "prep:a", inFlight: [], switchOn: true, now: now) == .allowed && guardrail.used(now: now) == 19, "the 20th is allowed")
        guardrail.recordStart(now: now)
        check(guardrail.admission(target: "prep:b", inFlight: [], switchOn: true, now: now) == .capReached, "the 21st of the day is refused")
        check(TodayRunGuard.line(.capReached) == "Today's limit of 20 runs on this Mac is reached. It resets at midnight; open Work to start more now.", "the cap's words, with when it resets")
        check(guardrail.admission(target: "prep:b", inFlight: [], switchOn: true, now: at("2026-10-22 08:00")) == .allowed, "a new day starts a new count")
        let fresh = TodayRunGuard(defaults: UserDefaults(suiteName: suite + ".b")!, calendar: calendar)
        defer { UserDefaults(suiteName: suite + ".b")!.removePersistentDomain(forName: suite + ".b") }
        fresh.recordOutcome(admitted: false, now: now); fresh.recordOutcome(admitted: false, now: now)
        check(fresh.admission(target: "ask:1", inFlight: [], switchOn: true, now: now) == .allowed, "two failures do not open the breaker")
        fresh.recordOutcome(admitted: true, now: now)
        fresh.recordOutcome(admitted: false, now: now); fresh.recordOutcome(admitted: false, now: now)
        check(fresh.admission(target: "ask:1", inFlight: [], switchOn: true, now: now) == .allowed, "a success in between resets the count")
        fresh.recordOutcome(admitted: false, now: now)
        check(fresh.admission(target: "ask:1", inFlight: [], switchOn: true, now: now) == .paused(until: now.addingTimeInterval(900)), "3 failures in a row pause for 15 minutes")
        check(TodayRunGuard.line(.paused(until: now.addingTimeInterval(900)), calendar: calendar) == "Paused after 3 failed starts. Try again at 3:02 PM.", "the breaker says when")
        check(fresh.admission(target: "ask:1", inFlight: [], switchOn: true, now: now.addingTimeInterval(901)) == .allowed, "after 15 minutes starts are allowed again")
    }

    // MARK: Layout breakpoints (B2)

    static func layoutChecks() {
        check(TodayHome.railMode(windowWidth: 1099) == .icons && TodayHome.railMode(windowWidth: 1100) == .full, "the rail is icons at 1,099 pt and full at 1,100 pt")
        check(!TodayHome.twoColumns(windowWidth: 1100) && !TodayHome.twoColumns(windowWidth: 920) && TodayHome.twoColumns(windowWidth: 1280), "two columns only once the main column is 900 pt")
        check(TodayHome.mainContentWidth(windowWidth: 760) == 760 - 64 - 56 && TodayHome.runningCap(windowWidth: 920) == 2 && TodayHome.runningCap(windowWidth: 1440) == 6
              && TodayHome.runningCap(windowWidth: 760) == 2, "760 and 920 stack with two Running rows; six beside Needs you")
        check(!TodayHome.twoColumns(windowWidth: 1227) && TodayHome.twoColumns(windowWidth: 1228) && !TodayHome.twoColumns(windowWidth: 1099),
              "two columns from a 1,228 pt window, never with the icon rail")
        check(TodayHome.columns(windowWidth: 1228).right == 380 && TodayHome.columns(windowWidth: 1228).left == 900 - 28 - 380
              && TodayHome.columns(windowWidth: 1800).right > 380, "the right column never narrower than 380 pt")
    }

    // MARK: States and capability parsing

    static func stateChecks() {
        var states: [TodayHome.Source: ActivityHome.SourceState] = [.sessions: .answered, .voices: .answered, .memories: .answered, .work: .answered, .dictation: .answered]
        check(TodayHome.needsLine(rows: 0, states: states) == .caughtUp, "caught up once every source answered")
        states[.work] = .failed
        check(TodayHome.needsLine(rows: 0, states: states) == .loading && TodayHome.failed(states) == [.work], "never nothing waiting while a source is down")
        check(TodayHome.failureLine(.work) == "Couldn't read Work. Try again", "the failed source's line")
        states[.work] = .pending
        check(TodayHome.needsLine(rows: 0, states: states) == .loading, "still loading: no claim")
        states[.work] = .off
        check(TodayHome.needsLine(rows: 0, states: states) == .caughtUp, "a source that does not apply is left out")
        check(TodayHome.checkedLine(now, states: [.sessions: .answered, .voices: .answered, .memories: .answered, .work: .answered, .dictation: .answered], calendar: calendar)
              == "Checked sessions, voices, memories, Work and dictation at 2:47 PM.", "the checked line")
        let event = TodayHome.nextEvent(.object(["title": .string("Northwind renewal"), "time": .string(iso(at("2026-10-21 15:30"))), "inMinutes": .number(43)]), now: now, calendar: calendar)
        check(event?.title == "Northwind renewal" && event.map { TodayHome.eventWhen($0, now: now) } == "In 43 min", "one next event, its minutes from now")
        check(TodayHome.nextEvent(.object(["title": .string("Tomorrow"), "time": .string(iso(at("2026-10-22 09:00")))]), now: now, calendar: calendar) == nil, "an event not today is not Next up")
        // QA round 1 (item 26): a calendar time with no zone is local.
        let naive = TodayHome.nextEvent(.object(["title": .string("Standup"), "time": .string("2026-10-21T15:30:00")]), now: now, calendar: calendar)
        check(naive.map { TodayHome.clock($0.start, calendar: calendar) } == "3:30 PM", "a naive calendar time is read as local", naive.map { "\($0.start)" } ?? "nil")
        check(TodayHome.ActiveJob(.object(["origin": .string("person")])) == nil, "a job without an id is dropped")
        let routine = TodayHome.RoutineRun(.object(["id": .string("rr1"), "label": .string("Morning brief"), "firedAt": .string(iso(at("2026-10-21 14:40")))]))
        check(routine?.label == "Morning brief", "a routine run keeps its label")
        var input = TodayHome.RunInputs(); input.now = now; input.calendar = calendar; input.routines = [routine!]; input.jobs = []
        check(TodayHome.inFlight(input).first?.detail == "running since 2:40 PM", "a running routine says since when; a schedule is never a row")
        let header = TodayHome.headerDate(now, calendar: calendar)
        check(header == "Wednesday, October 21, 2:47 PM", "the header date", header)
        let defaults = UserDefaults(suiteName: "cos.activity-today-defaults.\(getpid())")!
        defer { defaults.removePersistentDomain(forName: "cos.activity-today-defaults.\(getpid())") }
        check(!TodayHome.enabled(defaults) && TodayHome.quietHoursOn(defaults) && TodayHome.workRunsOn(defaults), "opt-in home; quiet hours and Work runs on by default")
    }

    // MARK: QA round 1: composition, reachability, sources (items 1, 2, 10)

    static func composeChecks() {
        let run = runningInputs()
        let need = needInputs(run)
        // Unreachable: this Mac's sessions only, the server's sources failed, nothing says "nothing".
        var down = answeredSources(); down.reachable = false
        let off = TodayHome.compose(dayInputs(run, need, sources: down))
        check(off.needs.allSatisfy { $0.kind == .session } && off.needs.count == 2, "unreachable: Needs you keeps this Mac's sessions only")
        check(off.states[.voices] == .failed && off.states[.memories] == .failed && off.states[.work] == .failed && off.states[.sessions] == .answered,
              "unreachable: the server's sources are failed, sessions are not")
        check(!off.counts.settled && off.counts.voicesToName == nil && off.counts.memoriesToReview == nil && off.counts.olderToSort == nil,
              "unreachable: no count that reads the server")
        check(off.split == nil, "unreachable: today's suggestions are not offered (Create task would fail)")
        check(TodayHome.story("speakers", off.counts, now: now, calendar: calendar).text != "Every voice has a name"
              && TodayHome.story("work", off.counts, now: now, calendar: calendar).text != "Nothing to sort", "unreachable: no false nothing on the rail")
        // Empty and unreachable: never caught up.
        var quietRun = TodayHome.RunInputs(); quietRun.now = now
        let emptyDown = TodayHome.compose(dayInputs(quietRun, TodayHome.NeedInputs(), sources: down))
        check(emptyDown.line == .loading && !TodayHome.brief(emptyDown.counts).contains("Nothing is waiting"), "unreachable and empty: no false caught up",
              TodayHome.brief(emptyDown.counts))
        // Intake failed fails Work; a pending source keeps the line from claiming anything.
        var intake = answeredSources(); intake.intakeFailed = true
        let noIntake = TodayHome.compose(dayInputs(run, need, sources: intake))
        check(noIntake.states[.work] == .failed && noIntake.counts.olderToSort == nil && !noIntake.needs.contains { $0.kind == .olderToSort },
              "a failed Intake read fails Work and its counts")
        let unavailableIntake = WorkIntakeSnapshot(details: ["available": .bool(false), "storeUnavailable": .bool(true), "items": .array([])])
        var storeDown = answeredSources()
        storeDown.intakeFailed = TodayHome.intakeReadFailed(unavailableIntake, readError: nil, actionError: nil)
        let storeDownFrame = TodayHome.compose(dayInputs(run, need, sources: storeDown))
        check(storeDownFrame.states[.work] == .failed && !storeDownFrame.counts.settled && storeDownFrame.counts.olderToSort == nil, "helper Intake503 reaches Work incompleteness even with no thrown error")
        let olderIntake = WorkIntakeSnapshot(details: ["available": .bool(false), "storeUnavailable": .bool(false), "items": .array([])])
        check(!TodayHome.intakeReadFailed(olderIntake, readError: nil, actionError: nil), "Intake404 remains a compatible unavailable capability")
        check(!TodayHome.intakeReadFailed(olderIntake, readError: "Task refused", actionError: "Task refused"), "an action refusal does not fail a healthy source read")
        check(TodayHome.intakeReadFailed(olderIntake, readError: "Read timed out", actionError: "Task refused"), "a distinct read failure fails Intake")
        var pending = answeredSources(); pending.voices = .pending
        let voicing = TodayHome.compose(dayInputs(quietRun, TodayHome.NeedInputs(), sources: pending))
        check(voicing.line == .loading && voicing.counts.voicesToName == nil, "voices still loading: no Every voice has a name, no caught up")
        let caught = TodayHome.compose(dayInputs(quietRun, { var n = TodayHome.NeedInputs(); n.voiceGroups = []; n.yourMove = []; n.memoriesToReview = 0; return n }()))
        check(caught.line == .caughtUp && caught.counts.settled && TodayHome.story("speakers", caught.counts, now: now, calendar: calendar).text == "Every voice has a name",
              "every source answered: caught up, and the rail may say so")
        // The calendar is clear only when the server says it read it.
        var unsaid = dayInputs(quietRun, TodayHome.NeedInputs()); unsaid.facts.calendarRead = nil
        check(!TodayHome.brief(TodayHome.compose(unsaid).counts).contains("calendar"), "no calendarRead from the server: no clear-day claim")
        // Pin 1 again, on the composed frame: rail, header and rows agree.
        let frame = TodayHome.compose(dayInputs(run, need))
        check(frame.counts.needs == frame.needs.count && frame.counts.running == frame.running.count
              && TodayHome.story("today", frame.counts, now: now, calendar: calendar).text == "1 recording, \(frame.needs.count) need you",
              "the composed frame: rail == header == rows")
    }

    // MARK: QA round 1: hosts, questions, jobs, routines, guard, actions (items 11, 12, 13, 22, 23, 26)

    static func actionChecks() {
        let cc = session("claude:h1", "running", name: "Holiday promo landing page")
        // T1 (lead 2026-11-09): a WORKING session with no host found is running somewhere (tmux, the Claude app's Code tab):
        // Open session through the platform route, and no word about a terminal. Was: "Terminal is not running this session any more."
        let read = TodayHome.openFor(cc, host: nil, cursorTrusted: true, hostsRead: true)
        check(read.label == "Open session" && read.note == nil && read.action == .platform(cc.id),
              "a working session with no host after the lookup: Open session routes, no terminal claim")
        let quiet = session("claude:h2", "idle", name: "Holiday promo landing page")
        let gone = TodayHome.openFor(quiet, host: nil, cursorTrusted: true, hostsRead: true)
        check(!TodayHome.isWorking(quiet) && gone.label == "In Sessions" && gone.note == "Terminal is not running this session any more." && gone.action == .inSessions(quiet.id),
              "a session that is not working, no host after the lookup: section 6's fallback, In Sessions")
        check(TodayHome.openFor(cc, host: nil, cursorTrusted: true, hostsRead: false).label == "Open session", "before the lookup: Open session routes")
        var asking = session("claude:q3", "waiting", name: "Docs", kind: "question", question: "Sandbox or new draft?")
        asking.waitingQuestionCount = 3
        check(TodayHome.askedWhy(asking) == "Question 1 of 3", "several questions: 1 of N")
        let received = now
        let job = TodayHome.ActiveJob(.object(["jobId": .string("j1"), "elapsedMs": .number(40_000), "title": .string("Q")]), receivedAt: received)!
        check(job.origin == "other" && job.started == now.addingTimeInterval(-40), "a missing origin is other; the start is the answer's time less elapsed")
        var input = TodayHome.RunInputs(); input.now = now.addingTimeInterval(80)
        input.jobs = [TodayHome.ActiveJob(.object(["jobId": .string("j2"), "origin": .string("person"), "elapsedMs": .number(40_000), "title": .string("Q")]), receivedAt: received)!]
        check(TodayHome.inFlight(input).first?.detail == "COS is answering, 2 min", "elapsed counts up between ticks", TodayHome.inFlight(input).first?.detail ?? "nil")
        input.jobs = [TodayHome.ActiveJob(.object(["jobId": .string("j3"), "elapsedMs": .number(1000)]), receivedAt: received)!]
        check(TodayHome.inFlight(input).isEmpty, "a job with no origin is never a second row")
        let stuck = TodayHome.RoutineRun(.object(["id": .string("r1"), "status": .string("submitting"), "firedAt": .string(iso(now.addingTimeInterval(-1200)))]))!
        let fresh = TodayHome.RoutineRun(.object(["id": .string("r2"), "status": .string("submitting"), "firedAt": .string(iso(now.addingTimeInterval(-120)))]))!
        var routines = TodayHome.RunInputs(); routines.now = now; routines.routines = [stuck, fresh]
        check(TodayHome.inFlight(routines).map(\.id) == ["routine:r2"], "a jobless run still submitting after 10 minutes is not running")
        // Guard accounting: only starts that reached the server count; refusals before that are neither starts nor failures.
        check(TodayRunGuard.outcome(receiptStatus: nil, error: "busy") == .notStarted("busy") && TodayRunGuard.outcome(receiptStatus: "queued", error: nil) == .admitted
              && TodayRunGuard.outcome(receiptStatus: "refused", error: nil) == .refused("The server did not start it."), "the run outcome from the new receipt")
        let suite = "cos.activity-today-account.\(getpid())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let guardrail = TodayRunGuard(defaults: defaults, calendar: calendar)
        for _ in 0..<5 { guardrail.account(.notStarted("busy"), now: now) }
        check(guardrail.used(now: now) == 0 && guardrail.pausedUntil(now: now) == nil, "refused before submit: not a start and not a breaker failure")
        for _ in 0..<3 { guardrail.account(.refused("no"), now: now) }
        check(guardrail.used(now: now) == 3 && guardrail.pausedUntil(now: now) != nil, "three admission refusals open the breaker")
        check(TodayRunGuard.preflight(busy: true, holds: false) != nil && TodayRunGuard.preflight(busy: false, holds: true) != nil
              && TodayRunGuard.preflight(busy: false, holds: false) == nil, "busy Work or an open run refuses before anything is recorded")
        check(TodayRunGuard.line(.capReached)?.contains("on this Mac") == true, "the cap says it is this Mac's")
        let retryDefaults = UserDefaults(suiteName: suite + ".retry")!
        defer { retryDefaults.removePersistentDomain(forName: suite + ".retry") }
        let retryGuard = TodayRunGuard(defaults: retryDefaults, calendar: calendar)
        retryGuard.accountRetry([:], now: now)
        retryGuard.accountRetry(["retryPosted": .bool(false), "accepted": .bool(true)], now: now)
        check(retryGuard.used(now: now) == 0, "retry preflight and exact-generation GET recovery do not consume a start")
        retryGuard.accountRetry(["retryPosted": .bool(true)], now: now) // POST reached transport, its 202 was lost.
        retryGuard.accountRetry(["retryPosted": .bool(false), "accepted": .bool(true)], now: now)
        check(retryGuard.used(now: now) == 1, "lost retry 202 counts its POST once and recovery does not count again")
        for _ in 0..<2 { retryGuard.accountRetry(["retryPosted": .bool(true), "accepted": .bool(false)], now: now) }
        check(retryGuard.used(now: now) == 3 && retryGuard.pausedUntil(now: now) != nil,
              "three refused or uncertain retry POSTs open the ordinary Today breaker")
        let later = now.addingTimeInterval(TodayRunGuard.breakerPause + 1)
        for _ in 0..<17 { retryGuard.accountRetry(["retryPosted": .bool(true), "accepted": .bool(true)], now: later) }
        check(retryGuard.used(now: later) == 20 && retryGuard.admission(target: "cos:ask:retry", inFlight: [], switchOn: true, now: later) == .capReached,
              "retry POSTs use the same 20 per day cap as ordinary Ask")
        check(retryDefaults.integer(forKey: TodayRunGuard.failuresKey) == 0, "admitted retry POST resets failed-start streak")
        // The model: Sonnet, never Opus by default, never Cursor.
        let models: [(id: String, provider: String, available: Bool)] = [("claude-opus-4-8", "claude", true), ("cursor-auto", "cursor", true),
                                                                       ("claude-sonnet-4-6", "claude", true), ("gpt-5", "codex", true)]
        check(TodayHome.pickRunModel(models) == 2, "a run from Today uses Sonnet")
        check(TodayHome.pickRunModel([("claude-opus-4-8", "claude", true), ("gpt-5", "codex", true)]) == 1
              && TodayHome.pickRunModel([("claude-opus-4-8", "claude", true)]) == nil, "never Opus by default")
        // Suggestions: Create task for an ask, Open card for a link; state from Work's one accept path.
        let ask = intake("2026-10-21_x.md")
        let link = WorkIntakeItem(.object(["id": .string("wi_" + String(repeating: "a", count: 32)), "kind": .string("link"), "status": .string("suggested"),
                                           "confidence": .number(0.8), "task": .object(["text": .string("Age-gate module")]),
                                           "meeting": .object(["recordId": .string("r"), "domain": .string("quilt"), "month": .string("2026-10"),
                                                               "filename": .string("2026-10-21_d.md"), "title": .string("Design review")])]))!
        check(TodayHome.suggestionAction(ask, cardCreation: true) == .createTask && TodayHome.suggestionAction(ask, cardCreation: false) == .unavailable
              && TodayHome.suggestionAction(link, cardCreation: true) == .openCard("Age-gate module"), "an ask creates, a link opens its card")
        check(TodayHome.suggestionState(ask.id, busy: [ask.id], created: [], failures: [:]) == .creating
              && TodayHome.suggestionState(ask.id, busy: [], created: [ask.id], failures: [:]) == .created
              && TodayHome.suggestionState(ask.id, busy: [], created: [], failures: [ask.id: "No"]) == .failed("No"), "the row follows Work's busy ids")
        let rows = TodayHome.things(needInputs(runningInputs()))
        check(TodayHome.showMoreLabel(Array(rows.suffix(4))) == "Show 4 more: " + TodayHome.shortLabel(rows[2]) + ", " + TodayHome.shortLabel(rows[3]) + " and 2 more",
              "Show more names two at most", TodayHome.showMoreLabel(Array(rows.suffix(4))))
    }

    // MARK: 0.5.337 Dismiss on "From today's meetings"

    /// The item as the server returns it after a decision (same id and meeting, a new status).
    static func with(_ item: WorkIntakeItem, status: String) -> WorkIntakeItem {
        WorkIntakeItem(.object(["id": .string(item.id), "kind": .string("ask"), "status": .string(status), "confidence": .number(0.9),
                                "text": .string(item.text),
                                "meeting": .object(["recordId": .string(item.meeting.recordId), "domain": .string("quilt"), "month": .string("2026-10"),
                                                    "filename": .string(item.meeting.filename), "title": .string(item.meeting.title)])]))!
    }
    static func resolved(_ action: String, at: String = "2026-10-21T19:47:03.120Z") -> [String: JSONValue] {
        ["item": .object(["status": .string(action == "dismiss" ? "dismissed" : "accepted"),
                          "resolution": .object(["action": .string(action), "by": .string("user"), "at": .string(at)])])]
    }

    static func dismissChecks() {
        let a = intake("2026-10-21_Churn_review.md", text: "Megan to follow up with the onboarding vendor")
        let b = intake("2026-10-21_Churn_review.md", text: "Install the latest pricing page build")
        let c = intake("2026-10-21_Roadmap_sync.md", text: "Draft the 2027 roadmap one-pager")
        let open = [a, b, c]
        let split = TodayHome.intakeSplit(items: open, tasks: [], now: now, calendar: calendar)
        check(split.todayCount == 3, "three suggestions from today's meetings", "\(split.todayCount)")

        // The server's answer: only its own confirmation of a dismiss is changed, with that decision's undo id.
        let changed = WorkIntakeResolveResult(details: resolved("dismiss"), message: "Dismissed", itemID: a.id, accept: false)
        check(changed == .changed(undo: a.id + ":2026-10-21T19:47:03.120Z"), "a confirmed dismiss carries its own undo id", "\(changed)")
        let other = WorkIntakeResolveResult(details: resolved("accept"), message: "Dismissed", itemID: a.id, accept: false)
        check(other == .changed(undo: nil), "a dismiss answered with another decision offers no undo (Undo never reverses an accept)", "\(other)")
        let older = WorkIntakeResolveResult(details: ["unsupported": .bool(true)], message: "Update the server to use this Work action", itemID: a.id, accept: false)
        check(older == .refused("Update the server to use this Work action", code: "unsupported"), "an older server's 404 changed nothing", "\(older)")

        // Dismiss: the row collapses to one line, the count drops at once, and the line leaves after the window.
        var d = TodayDismissals()
        check(d.begin(a.id) && !d.begin(a.id), "one dismiss per row in flight")
        check(TodayHome.suggestionState(a.id, busy: [a.id], created: [], failures: [:], dismissals: d) == .dismissing
              && TodayHome.suggestionState(b.id, busy: [b.id], created: [], failures: [:], dismissals: d) == .creating, "a dismissing row says Dismissing, a creating one Creating")
        d.finish(a, result: changed, now: now)
        check(d.dismissing.isEmpty && d.rows[a.id]?.undo == a.id + ":2026-10-21T19:47:03.120Z", "a confirmed dismiss collapses the row")
        // The next read (the server says dismissed) and a stale read (still open, hidden by the id ControllerModel keeps).
        let fresh = TodayHome.intakeSplit(items: [with(a, status: "dismissed"), b, c], tasks: [], now: now, calendar: calendar)
        let stale = TodayHome.intakeSplit(items: open, tasks: [], now: now, calendar: calendar, dismissed: [a.id])
        check(fresh.todayCount == 2 && stale.todayCount == 2 && stale.today.map(\.id) == [b.id, c.id], "the count drops as soon as the dismiss is confirmed",
              "\(fresh.todayCount) \(stale.todayCount)")
        let slots = TodayHome.suggestionSlots(open: stale.today, dismissals: d, now: now.addingTimeInterval(3))
        check(slots.map(\.id) == [a.id, b.id, c.id] && slots.first == .dismissed(d.rows[a.id]!), "the Dismissed line holds the row's place",
              "\(slots.map(\.id))")
        check(TodayHome.suggestionSlots(open: open, dismissals: d, now: now.addingTimeInterval(3)).count == 3,
              "the Dismissed line wins over an open copy from a stale read")
        check(TodayHome.suggestionSlots(open: stale.today, dismissals: d, now: now.addingTimeInterval(7.9)).count == 3,
              "the Dismissed line stays for the undo window")
        check(TodayHome.suggestionSlots(open: stale.today, dismissals: d, now: now.addingTimeInterval(8.1)).map(\.id) == [b.id, c.id],
              "after about 8 seconds the Dismissed line leaves")
        var expired = d
        expired.expire(now: now.addingTimeInterval(8.1))
        check(expired.rows.isEmpty, "after about 8 seconds the Dismissed line leaves")
        expired = d
        expired.expire(now: now.addingTimeInterval(5))
        check(expired.rows[a.id] != nil, "the Dismissed line stays for the undo window")

        // Midnight: a dismissed item never moves to Work's Sort, on the server's word or on a stale read.
        for items in [[with(a, status: "dismissed"), b, c], open] {
            let later = TodayHome.intakeSplit(items: items, tasks: [], now: at("2026-10-22 00:01"), calendar: calendar, dismissed: [a.id])
            check(later.today.isEmpty && later.older.map(\.id) == [b.id, c.id], "a dismissed item is not in midnight's move", "\(later.older.map(\.id))")
        }

        // Undo: the row's own undo id, once; only a confirmed undo removes the line, and the item is back with the count.
        var u = d
        check(u.beginUndo(a.id) == a.id + ":2026-10-21T19:47:03.120Z" && u.beginUndo(a.id) == nil, "Undo sends that row's own undo id, once")
        check(TodayHome.suggestionSlots(open: [b, c], dismissals: u, now: now.addingTimeInterval(30)).count == 3, "an undo in flight keeps its line")
        var failedUndo = u
        failedUndo.finishUndo(a.id, error: "That item changed. Refresh.", now: now.addingTimeInterval(4))
        check(failedUndo.rows[a.id]?.undoError == "That item changed. Refresh." && failedUndo.rows[a.id]?.undoing == false
              && failedUndo.live(now: now.addingTimeInterval(11)).count == 1, "a refused undo keeps the line with the reason")
        u.finishUndo(a.id, error: nil, now: now.addingTimeInterval(4))
        let hidden = TodayDismissals.afterUndo([a.id, b.id], batchId: a.id + ":2026-10-21T19:47:03.120Z")
        check(hidden == [b.id] && TodayDismissals.afterUndo([a.id], batchId: "7a0c6a3e-2b1d-4c55-9e0f-3d2a1b0c9f88") == [a.id],
              "an undo gives back only its own item", "\(hidden)")
        let restored = TodayHome.intakeSplit(items: open, tasks: [], now: now, calendar: calendar,
                                             dismissed: TodayDismissals.afterUndo([a.id], batchId: a.id + ":2026-10-21T19:47:03.120Z"))
        let back = TodayHome.suggestionSlots(open: restored.today, dismissals: u, now: now.addingTimeInterval(4))
        check(u.rows.isEmpty && restored.todayCount == 3 && back == [.open(a), .open(b), .open(c)], "Undo restores the row and the count",
              "\(restored.todayCount) \(back.map(\.id))")
        var noUndo = TodayDismissals()
        _ = noUndo.begin(c.id)
        noUndo.finish(c, result: .changed(undo: nil), now: now)
        check(noUndo.rows[c.id] != nil && noUndo.beginUndo(c.id) == nil, "no undo id: Dismissed, with nothing to undo")

        // A refusal keeps the row, with the server's reason, and the count does not move.
        var f = TodayDismissals()
        _ = f.begin(b.id)
        f.finish(b, result: .refused("That item is already being saved.", code: "refused"), now: now)
        check(f.rows.isEmpty && f.dismissing.isEmpty && f.failures[b.id] == "That item is already being saved.", "a failed dismiss keeps the row")
        check(TodayHome.suggestionState(b.id, busy: [], created: [], failures: [:], dismissals: f) == .dismissFailed("That item is already being saved."),
              "a failed dismiss keeps the row", "\(TodayHome.suggestionState(b.id, busy: [], created: [], failures: [:], dismissals: f))")
        check(TodayHome.suggestionSlots(open: split.today, dismissals: f, now: now) == [.open(a), .open(b), .open(c)]
              && TodayHome.intakeSplit(items: open, tasks: [], now: now, calendar: calendar).todayCount == 3, "a failed dismiss keeps the row")
        check(f.begin(b.id) && f.failures[b.id] == nil, "Dismiss again clears the old reason")
        var busy = TodayDismissals()
        _ = busy.begin(c.id)
        busy.finish(c, result: .busy, now: now)
        check(busy.rows.isEmpty && busy.failures.isEmpty && busy.dismissing.isEmpty, "a resolve already in flight changes nothing")

        check(TodayHome.dismissLabel(a) == "Dismiss suggestion: Megan to follow up with the onboarding vendor", "VoiceOver names what Dismiss removes")
    }

    // MARK: QA round 1: the tick loop on a fake clock (item 20)

    static func tickLoopChecks() async {
        var clock = now
        var visible = true
        var ticks = 0
        var steps = 0
        await TodayTickLoop.run(now: { clock }, visible: { visible }, ready: { true }, tick: { ticks += 1 }, wait: { seconds in
            clock = clock.addingTimeInterval(seconds); steps += 1
            if steps == 180 { visible = false }      // three minutes on screen
            if steps == 360 { visible = true }       // three minutes hidden, then back
            return steps < 400
        })
        check(ticks == 4, "one tick a minute while on screen, none while hidden, one at once on return", "\(ticks) ticks")
        var waited = 0
        var ready = false
        var early = 0
        var firstTickAt: Date?
        clock = now
        await TodayTickLoop.run(now: { clock }, visible: { true }, ready: { ready }, tick: { early += 1; if firstTickAt == nil { firstTickAt = clock } }, wait: { seconds in
            clock = clock.addingTimeInterval(seconds); waited += 1
            if waited == 6 { ready = true }
            return waited < 8
        })
        check(early == 1 && firstTickAt == now.addingTimeInterval(3), "the first tick waits for the window's opening loads")
    }

    // MARK: 0.5.379 Work's your move, as server 7.0.1 sends it (GET /api/work-board/your-move, projectOpenWork)

    /// One open-work row in the shape the live server sends (2026-11-08 read: no `kind`, no `action`, the session id at the
    /// top level, `group`, `waitingSince`, and `supersededAt` on 7.0.1).
    static func openRow(_ id: String, group: String, status: String = "delivered", reported: String? = nil, waitingInApp: Bool = false,
                        waitingSince: Double? = nil, updated: Double = 30, superseded: Bool = false, session: String? = "sess-" ) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string("rcpt_" + id), "workId": .string("task:quilt:" + id), "domain": .string("quilt"), "status": .string(status),
                                      "provider": .string("claude"), "sessionTitle": .string("Pricing session"), "mode": .string("continue"),
                                      "createdAt": .string(ago(90)), "updatedAt": .string(ago(updated)), "acknowledged": .bool(false),
                                      "waitingInApp": .bool(waitingInApp), "workIdentity": .string("0123456789ab"), "title": .string("Card " + id),
                                      "taskRevision": .string("r1"), "group": .string(group)]
        if let session { o["sessionId"] = .string(session + id) }
        if let reported { o["progress"] = .object(["reported": .string(reported), "paused": .bool(false), "reportedBy": .string("hook")]) }
        if let waitingSince { o["waitingSince"] = .string(ago(waitingSince)) }
        if superseded { o["supersededAt"] = .string(ago(2)) }
        return .object(o)
    }

    static func yourMoveShapeChecks() {
        // The live 7.0.1 row has neither kind nor action: every one was dropped before 0.5.379.
        let question = WorkYourMove(openRow("q1", group: "needsInput", reported: "needsInput", waitingSince: 42, updated: 3))
        check(question != nil, "a 7.0.1 row with no kind or action is kept")
        check(question?.kind == "question" && question?.action == "answer", "a needs-input report is a question to answer", "\(String(describing: question?.kind)) \(String(describing: question?.action))")
        check(question?.sessionID == "claude:sess-q1", "the session id is read from the top level, as Control's provider:native", question?.sessionID ?? "nil")
        // A Work row for a session that is itself waiting is the session's row (TodayHome.things): the native id has to match.
        var dedup = TodayHome.NeedInputs(); dedup.now = now
        dedup.waiting = [session("claude:sess-q1", "waiting", name: "Pricing session", kind: "question")]; dedup.yourMove = [question!]
        check(!TodayHome.things(dedup).contains { $0.kind == .work }, "a Work row for a waiting session folds into the session's row")
        check(question?.since.map { abs($0.timeIntervalSince(now.addingTimeInterval(-42 * 60))) < 1 } == true,
              "a waiting row is dated by waitingSince, not its newest event")
        let inApp = WorkYourMove(openRow("q2", group: "needsInput", waitingInApp: true))
        check(inApp?.kind == "question" && inApp?.action == "answer", "a note waiting in its app is a question too")
        let done = WorkYourMove(openRow("d1", group: "done", reported: "done"))
        check(done?.kind == "qa" && done?.action == "review" && done?.actionTitle == "Review", "a done report is a review")
        let failed = WorkYourMove(openRow("f1", group: "attention", status: "failed"))
        check(failed?.kind == "unknown" && failed?.action == "startFresh", "a failed handoff starts fresh")
        let blocked = WorkYourMove(openRow("b1", group: "needsInput", reported: "blocked"))
        check(blocked?.kind == "unknown" && blocked?.action == "checkSession" && blocked?.why == "The Work card is blocked.", "a blocked report checks its session", blocked?.why ?? "nil")
        check(done?.since.map { abs($0.timeIntervalSince(now.addingTimeInterval(-30 * 60))) < 1 } == true, "no waitingSince: dated by its newest event")
        // An older server's explicit kind and action still win.
        let explicit = move("x1", title: "Explicit")
        check(explicit.kind == "qa" && explicit.action == "review", "an explicit kind and action are kept")
        check(WorkYourMove(.object(["id": .string("r"), "workId": .string("task:quilt:r"), "kind": .string("bogus"), "action": .string("answer")])) == nil,
              "an explicit kind outside the set is still refused")
        // 7.0.1 supersededAt: the live row (2026-11-08) is a superseded needs-input report regrouped to running. It leaves, as on the web.
        let live = WorkYourMove(openRow("s1", group: "running", reported: "needsInput", waitingInApp: true, waitingSince: 300, superseded: true))
        check(live == nil, "a superseded row that regrouped to running is dropped")
        // A superseded completed handoff regroups to attention and stays (Control Web review N6), but its old report is history.
        let regrouped = WorkYourMove(openRow("s2", group: "attention", status: "completed", reported: "needsInput", waitingInApp: true, superseded: true))
        check(regrouped != nil && regrouped?.kind == "unknown" && regrouped?.action == "checkSession", "a superseded report is never a question",
              "\(String(describing: regrouped?.kind)) \(String(describing: regrouped?.action))")
        // Today: the rows read through, the why follows the row, the age is waitingSince.
        var input = TodayHome.NeedInputs(); input.now = now; input.calendar = calendar
        input.yourMove = [question!, done!, blocked!, regrouped!]
        let rows = TodayHome.things(input).filter { $0.kind == .work }
        check(rows.count == 4, "every kept Work row reaches Needs you", "\(rows.count)")
        check(rows.first(where: { $0.id == "work:rcpt_q1" })?.why == "The Work card is waiting on your answer before it moves on.", "the question's why")
        check(rows.first(where: { $0.id == "work:rcpt_b1" })?.why == "The Work card is blocked.", "the blocked why")
        check(rows.first(where: { $0.id == "work:rcpt_q1" })?.since == question?.since, "Needs you dates the row by waitingSince")
    }

    // MARK: 0.5.379 the Today summary (server 7.0.1 POST /api/today/brief), as Control Web shows it

    static func reply(_ o: [String: JSONValue]) -> TodaySummary.Reply? { TodaySummary.Reply(.object(o)) }

    static func summaryChecks() {
        runningNowContract()
        check(!TodaySummary.slowReadDue(last: now.addingTimeInterval(-1), now: now, interval: 300, force: false), "ordinary ticks keep slow reads cached")
        check(TodaySummary.slowReadDue(last: now.addingTimeInterval(-1), now: now, interval: 300, force: true), "Refresh bypasses the slow-read cache")
        check(TodaySummary.slowReadDue(last: nil, now: now, interval: 300, force: false), "first calendar read is not cached")
        check(TodaySummary.slowReadDue(last: now.addingTimeInterval(-300), now: now, interval: 300, force: false), "the five-minute boundary rereads")
        check(TodaySummary.sessionReadState(partial: false, cached: false, fresh: true) == .answered, "a fresh complete session read is answered, including empty")
        check(TodaySummary.sessionReadState(partial: false, cached: true, fresh: false) == .pending, "a quick read of cached rows is pending while the walk runs")
        check(TodaySummary.sessionReadState(partial: true, cached: false, fresh: false) == .pending, "a quick partial local inventory stays pending")
        // QA 0.5.379: a fresh walk falls back to the cache or the local index only when the server did not answer.
        check(TodaySummary.sessionReadState(partial: true, cached: true, fresh: true) == .failed, "a fresh walk that fell back to the cache failed")
        check(TodaySummary.sessionReadState(partial: true, cached: false, fresh: true) == .failed, "a fresh walk that fell back to the local index failed")
        catalogRetryChecks()
        bodyBoundChecks()
        check(TodaySummary.failedComponentNames([("jobs", .object(["available": .bool(true)])), ("routines", .object(["reason": .string("malformed")])),
                                                 ("calendar", .object(["available": .bool(false), "status": .number(503)])), ("none", nil)]) == ["routines", "calendar"],
              "the tick's log names each failed component by the same rule")
        check(TodaySummary.componentReadFailed([.object(["available": .bool(false), "status": .number(503)])]), "a component 503 warns despite a successful helper tick")
        check(!TodaySummary.componentReadFailed([nil, .object(["available": .bool(false), "status": .number(404)])]), "unsupported components do not warn")
        check(!TodaySummary.componentReadFailed([.object(["available": .bool(true)])]), "healthy components do not warn")
        for status in [0, 401, 403, 408, 429, 500, 503] {
            check(TodaySummary.componentReadFailed([.object(["available": .bool(true)]),
                   .object(["available": .bool(false), "reason": .string(status == 0 ? "unreachable" : "status"), "status": .number(Double(status))])]),
                  "a partial component failure cannot be hidden by a successful sibling", "HTTP \(status)")
        }
        check(TodaySummary.componentReadFailed([.object(["available": .bool(false), "reason": .string("malformed"), "status": .number(200)])]), "a malformed 200 is an incomplete read")
        check(!TodaySummary.componentReadFailed([.object(["available": .bool(true), "status": .number(200)])]), "a usable 200 is complete")
        check(!TodaySummary.componentReadFailed([.object(["available": .bool(false)])]), "an unavailable legacy capability without failure evidence stays quiet")
        check(TodaySummary.liveSessionReadState(complete: true) == .answered, "live freshness uses its own successful receipt even with cached titles")
        check(TodaySummary.liveSessionReadState(complete: false) == .failed, "an unsuccessful live read fails even when it retains rows")
        check(TodaySummary.liveSessionReadState(complete: nil) == .pending, "an older helper without a receipt cannot certify live freshness")
        for catalog in [ActivityHome.SourceState.pending, .answered, .failed] {
            for live in [ActivityHome.SourceState.pending, .answered, .failed] {
                let state = TodaySummary.displayedSessionReadState(petEnabled: true, catalog: catalog, live: live)
                check((state == .answered) == (catalog == .answered && live == .answered), "both displayed inventories must have answered")
                check(TodaySummary.displayedSessionReadState(petEnabled: false, catalog: catalog, live: live) == catalog, "pet-off Today depends only on its displayed catalog")
            }
        }
        let catalogFive = (1...5).map { session("s\($0)", "running", name: "Work \($0)") }
        let retainedTwo = Array(catalogFive.prefix(2))
        let staleRows = TodayHome.liveSessions(list: catalogFive, live: retainedTwo)
        var incomplete = answeredSources()
        incomplete.sessions = TodaySummary.displayedSessionReadState(petEnabled: true, catalog: .answered, live: .failed)
        var staleRun = TodayHome.RunInputs(); staleRun.now = now; staleRun.sessions = staleRows
        let staleFrame = TodayHome.compose(dayInputs(staleRun, TodayHome.NeedInputs(), sources: incomplete))
        check(staleRows.count == 2 && !staleFrame.counts.sessionsKnown && !staleFrame.counts.settled, "fresh catalog of five cannot certify a retained live list of two")
        check(TodaySummary.shown(reply(["text": .string("Two agents are working"), "state": .string("fresh")]), sessionsRead: staleFrame.counts.sessionsKnown) == nil, "stale live count never appears under a freshly certified summary")
        let fresh = reply(["text": .string("You are finishing the pricing work and QA is idle."), "at": .string(ago(3)), "basis": .string("3 sessions"),
                           "model": .string("sonnet"), "state": .string("fresh"), "enabled": .bool(true), "source": .string("settings")])
        check(fresh != nil && fresh?.text.hasPrefix("You are") == true, "a brief reply parses")
        check(TodaySummary.shown(fresh, sessionsRead: true) != nil, "a fresh summary over a read session list shows")
        check(TodaySummary.shown(fresh, sessionsRead: false) == nil, "never over a session list that was not read")
        let off = reply(["text": .string(""), "at": .null, "state": .string("off"), "reason": .string("switch_off"), "enabled": .bool(false), "source": .string("default")])
        check(off != nil && TodaySummary.shown(off, sessionsRead: true) == nil, "the switch off shows no summary")
        let failed = reply(["text": .string(""), "at": .null, "state": .string("failed"), "reason": .string("not_asked"), "enabled": .bool(true), "source": .string("settings")])
        check(TodaySummary.shown(failed, sessionsRead: true) == nil, "a failed summary falls back")
        let staleOld = reply(["text": .string("Old picture."), "at": .string(ago(7)), "state": .string("stale"), "enabled": .bool(true), "source": .string("settings")])
        check(TodaySummary.shown(staleOld, sessionsRead: true) != nil, "a stale summary still shows")
        // Updated N min ago, with the stale and the could-not-read notes, as the web's briefWhen.
        check(TodaySummary.when(fresh!, now: now, failed: []) == "Updated 3 min ago.", "updated line", TodaySummary.when(fresh!, now: now, failed: []))
        let justNow = reply(["text": .string("x"), "at": .string(iso(now.addingTimeInterval(-20))), "state": .string("fresh"), "enabled": .bool(true), "source": .string("settings")])!
        check(TodaySummary.when(justNow, now: now, failed: []) == "Updated just now.", "just now", TodaySummary.when(justNow, now: now, failed: []))
        check(TodaySummary.when(staleOld!, now: now, failed: ["Work"]) == "Updated 7 min ago. Things have moved since. Couldn\u{2019}t read Work, so this may not be everything.",
              "stale after five minutes, and the unread source", TodaySummary.when(staleOld!, now: now, failed: ["Work"]))
        let staleNew = reply(["text": .string("x"), "at": .string(ago(2)), "state": .string("stale"), "enabled": .bool(true), "source": .string("settings")])!
        check(TodaySummary.when(staleNew, now: now, failed: []) == "Updated 2 min ago.", "stale under five minutes says nothing more")
        let hours = reply(["text": .string("x"), "at": .string(ago(150)), "state": .string("fresh"), "enabled": .bool(true), "source": .string("settings")])!
        check(TodaySummary.when(hours, now: now, failed: []) == "Updated 2 h ago.", "hours", TodaySummary.when(hours, now: now, failed: []))
        // The headline is the server's text. The live payload already opens with the count; a second local count would double it.
        var c = TodayHome.Counts(); c.needs = 6; c.folded = 6; c.settled = true; c.agentsWorking = 1
        c.nextEvent = TodayHome.NextEvent(title: "New Event", start: at("2026-10-21 21:15"))
        check(TodaySummary.headline(c, summary: TodaySummary.shown(fresh, sessionsRead: true), calendar: calendar)
              == "You are finishing the pricing work and QA is idle.",
              "the server text is the headline", TodaySummary.headline(c, summary: TodaySummary.shown(fresh, sessionsRead: true), calendar: calendar))
        check(!TodaySummary.headline(c, summary: fresh, calendar: calendar).contains("New Event"), "the calendar line stays off the summary")
        let opened = reply(["text": .string("Six things can wait until tomorrow. Two builders are on the Today summary and QA is idle."), "at": .string(ago(3)),
                            "basis": .string("4 sessions, 6 things that need you"), "model": .string("sonnet"), "state": .string("fresh"),
                            "enabled": .bool(true), "source": .string("settings")])
        let headline = TodaySummary.headline(c, summary: TodaySummary.shown(opened, sessionsRead: true), calendar: calendar)
        check(headline == opened?.text, "the summary exactly as the server wrote it", headline)
        check(headline.components(separatedBy: "can wait until tomorrow").count - 1 == 1, "the count sentence appears exactly once", headline)
        // A view with text but not fresh or stale is never shown (the web's briefShown).
        let failedWithText = reply(["text": .string("Old words."), "at": .string(ago(3)), "state": .string("failed"), "reason": .string("failed"), "enabled": .bool(true), "source": .string("settings")])
        check(TodaySummary.shown(failedWithText, sessionsRead: true) == nil && TodaySummary.headline(c, summary: failedWithText, calendar: calendar) == TodayHome.brief(c, calendar: calendar),
              "a failed view with old text falls back")
        check(TodaySummary.headline(c, summary: nil, calendar: calendar) == TodayHome.brief(c, calendar: calendar), "no summary: the local headline, word for word")
        check(TodaySummary.headline(c, summary: TodaySummary.shown(off, sessionsRead: true), calendar: calendar) == TodayHome.brief(c, calendar: calendar), "switch off: the local headline")
        let loading = TodayHome.Counts()
        check(TodaySummary.headline(loading, summary: fresh, calendar: calendar) == "You are finishing the pricing work and QA is idle.", "no count line yet: the summary alone")
        // Settings: the switch with Control Web's copy, locked by the Mac's environment, and its status line.
        let set = TodaySummary.Settings(.object(["enabled": .bool(true), "source": .string("settings"), "saved": .bool(true)]))
        check(set?.enabled == true && set?.locked == false && set?.detail == TodaySummary.Settings.blurb && set?.statusLine() == "", "the switch, on, changeable")
        let env = TodaySummary.Settings(.object(["enabled": .bool(false), "source": .string("env"), "saved": .null]))
        check(env?.locked == true && env?.detail == "Set on the Mac by the server environment.", "COS_TODAY_BRIEF_LLM locks it")
        let capped = TodaySummary.Settings(.object(["enabled": .bool(true), "source": .string("settings"), "status": .object(["kind": .string("daily_cap"), "count": .number(60)])]))
        check(capped?.statusLine() == "Today\u{2019}s 60 summaries are used. It writes again tomorrow.", "the daily cap line (0.5.380 copy; an older server sends only the count)", capped?.statusLine() ?? "nil")
        let paused = TodaySummary.Settings(.object(["enabled": .bool(true), "source": .string("settings"), "status": .object(["kind": .string("paused"), "until": .string(iso(at("2026-10-21 15:47")))])]))
        check(paused?.statusLine(calendar: calendar) == "Paused after three failed tries. It tries again at 3:47 PM.", "the paused line", paused?.statusLine(calendar: calendar) ?? "nil")
        let timedOut = TodaySummary.Settings(.object(["enabled": .bool(true), "source": .string("settings"), "status": .object(["kind": .string("failed"), "at": .string(iso(at("2026-10-21 14:40"))), "code": .string("timeout")])]))
        check(timedOut?.statusLine(calendar: calendar) == "The last try failed at 2:40 PM (it took too long).", "the failed line", timedOut?.statusLine(calendar: calendar) ?? "nil")
        let offCapped = TodaySummary.Settings(.object(["enabled": .bool(false), "source": .string("settings"), "status": .object(["kind": .string("daily_cap"), "count": .number(60)])]))
        check(offCapped?.statusLine() == "", "no status line while it is off")
        check(TodaySummary.Settings(.object(["source": .string("settings")])) == nil, "no enabled: not the switch")
        // Refresh: the server's reasons in plain words (the web's TR_REASONS), the throttle as a countdown.
        func r(_ reason: String?, state: String = "stale", message: String? = nil, retryAfterMs: Double? = nil) -> TodaySummary.Reply {
            var o: [String: JSONValue] = ["text": .string("x"), "at": .string(ago(4)), "state": .string(state), "enabled": .bool(true), "source": .string("settings")]
            if let reason { o["reason"] = .string(reason) }
            if let message { o["message"] = .string(message) }
            if let retryAfterMs { o["retryAfterMs"] = .number(retryAfterMs) }
            return reply(o)!
        }
        check(TodaySummary.refreshWords(r("daily_cap")) == "Daily summary limit reached", "daily cap words")
        check(TodaySummary.refreshWords(r("recording")) == "No new summary while a meeting records", "recording words")
        check(TodaySummary.refreshWords(r("maintenance")) == "No new summary while COS updates", "maintenance words")
        check(TodaySummary.refreshWords(r("paused")) == "The summary is paused for now. Try again later", "paused words")
        check(TodaySummary.refreshWords(r("failed")) == "The summary did not update", "failed words")
        check(TodaySummary.refreshWords(r("interval")) == "The summary updated recently. Try again in a few minutes", "interval words")
        check(TodaySummary.refreshWords(r(nil, state: "fresh")) == "", "a fresh summary needs no words")
        check(TodaySummary.refreshWords(r("refresh_throttled")) == "", "the throttle is the countdown, not words")
        check(TodaySummary.refreshWords(off) == "", "switched off: the state only")
        check(TodaySummary.refreshWords(r("daily_cap", message: "  Server says so  ")) == "Server says so", "the server's own message wins")
        let t = r("refresh_throttled", retryAfterMs: 12_400)
        check(t.retryAfterMs == 12_400, "retryAfterMs parses")
        var refresh = TodaySummary.Refresh()
        refresh.finish(reply: t, words: TodaySummary.refreshWords(t), now: now)
        check(refresh.note(now: now, summaryShown: true) == "Try again in 13 s", "the throttle counts down", refresh.note(now: now, summaryShown: true))
        check(refresh.note(now: now.addingTimeInterval(14), summaryShown: true) == "", "the countdown ends", refresh.note(now: now.addingTimeInterval(14), summaryShown: true))
        // At most every 30 s from this Mac: a second press inside the floor asks nothing and counts down.
        var floor = TodaySummary.Refresh()
        check(floor.begin(now: now) == true && floor.busy, "the first press starts")
        check(floor.note(now: now, summaryShown: true) == "Updating", "busy says Updating")
        floor.finish(reply: r(nil, state: "fresh"), words: "", now: now)
        check(floor.begin(now: now.addingTimeInterval(10)) == false && !floor.busy, "a press inside 30 s does not ask")
        check(floor.note(now: now.addingTimeInterval(10), summaryShown: true) == "Try again in 20 s", "the floor counts down", floor.note(now: now.addingTimeInterval(10), summaryShown: true))
        check(floor.begin(now: now.addingTimeInterval(31)) == true, "after 30 s it asks again")
        floor.finish(reply: r("daily_cap"), words: TodaySummary.refreshWords(r("daily_cap")), now: now.addingTimeInterval(31))
        check(floor.note(now: now.addingTimeInterval(40), summaryShown: true) == "Daily summary limit reached", "the cap reason shows plainly")
        check(floor.note(now: now.addingTimeInterval(31 + 601), summaryShown: true) == "", "a reason clears after ten minutes")
        var plain = TodaySummary.Refresh(); _ = plain.begin(now: now); plain.finish(reply: off, words: "", now: now)
        check(plain.note(now: now.addingTimeInterval(120), summaryShown: false) == "Updated 2 min ago", "no summary: the note says when Today was refreshed")
        check(plain.note(now: now.addingTimeInterval(120), summaryShown: true) == "", "with a summary its own line says when")
        // When to ask (the web's requestBrief): changed rows at once, the same rows every five minutes, a live Mac at most once a minute, off every five.
        var ask = TodaySummary.Asking()
        check(ask.shouldAsk(key: "a", now: now), "the first ask goes")
        ask.sent(key: "a", now: now)
        check(!ask.shouldAsk(key: "a", now: now.addingTimeInterval(299)), "the same rows wait five minutes")
        check(ask.shouldAsk(key: "a", now: now.addingTimeInterval(300)), "the same rows ask again after five")
        check(!ask.shouldAsk(key: "b", now: now.addingTimeInterval(30)), "changed rows wait out the one-minute gap")
        check(ask.shouldAsk(key: "b", now: now.addingTimeInterval(60)), "changed rows ask after a minute")
        ask.inflight = true
        check(!ask.shouldAsk(key: "c", now: now.addingTimeInterval(600)), "one ask at a time")
        ask.inflight = false; ask.reply = off; ask.sent(key: "c", now: now)
        check(!ask.shouldAsk(key: "d", now: now.addingTimeInterval(200)) && ask.shouldAsk(key: "d", now: now.addingTimeInterval(300)), "switched off: asked every five minutes")
        var older = TodaySummary.Asking(); older.unavailable = true; older.sent(key: "e", now: now)
        check(!older.shouldAsk(key: "f", now: now.addingTimeInterval(120)) && older.shouldAsk(key: "f", now: now.addingTimeInterval(300)), "an older server: asked every five minutes")
        // The body: only what Today counts, the server's keys only, no ids in the text.
        let waiting = session("claude:01234567-aaaa-bbbb-cccc-0123456789ab", "waiting", name: "Pricing table", minutes: 12, kind: "question", detail: "Which tier?")
        let working = session("codex:sess-working-1", "running", provider: "codex", name: "Docs sweep", minutes: 4)
        let idle = session("claude:sess-idle-1", "idle", name: "Old idea", minutes: 200)
        var needRow = TodayHome.NeedInputs(); needRow.now = now; needRow.waiting = [waiting]; needRow.yourMove = [WorkYourMove(openRow("q1", group: "needsInput", reported: "needsInput"))!]; needRow.memoriesToReview = 2
        let needs = TodayHome.things(needRow)
        let body = TodaySummary.inputs(sessions: [waiting, working, idle], needs: needs, folded: 1, sessionsRead: true, settled: true, failed: [.dictation], recording: false, now: now)
        let o = body.object ?? [:]
        check(Set(o.keys) == ["sessions", "needs", "later", "sessionsRead", "needsComplete", "unread", "recording"], "only the server's keys (it refuses others)", o.keys.sorted().joined(separator: ","))
        let rows = o["sessions"]?.array ?? []
        check(rows.count == 3, "waiting, working and open sessions are sent", "\(rows.count)")
        check(rows.compactMap { $0.object?["state"]?.string } == ["waiting", "working", "open"], "the states", rows.compactMap { $0.object?["state"]?.string }.joined(separator: ","))
        check(rows.first?.object?["waiting"]?.string == "Which tier?" && rows.first?.object?["minutes"]?.int == 12, "the waiting row says why and how long")
        check(rows[1].object?["provider"]?.string == "codex" && rows[1].object?["key"]?.string == "codex|sess-working-1", "provider and lookup key")
        let needList = o["needs"]?.array ?? []
        check(needList.count == needs.filter { $0.kind != .session }.count && !needList.contains { $0.object?["title"]?.string?.contains("Pricing table asked") == true },
              "needs leave out session rows (the sessions say those)")
        check(o["later"]?.int == 1 && o["sessionsRead"]?.bool == true && o["needsComplete"]?.bool == true, "later, sessionsRead and needsComplete")
        check(o["unread"]?.array?.isEmpty == true, "dictation is not a source the server knows")
        // Root QA: the board read but Work's your move failed or answered unavailable. Work is failed (Control Web's workState),
        // nothing settles, and the summary is never told Needs you is complete.
        var home = TodayHome.HomeInputs()
        home.run.now = now
        home.sources.sessions = .answered; home.sources.voices = .answered; home.sources.memories = .answered; home.sources.work = .answered
        home.sources.yourMoveFailed = true
        home.need.now = now; home.need.yourMove = nil
        home.facts.voicesLoaded = true
        let frame = TodayHome.compose(home)
        check(frame.states[.work] == .failed && !frame.counts.settled && frame.counts.failedSources.contains(.work), "a failed your move fails Work", "\(String(describing: frame.states[.work]))")
        check(frame.line != .caughtUp && !TodayHome.brief(frame.counts).contains("Nothing is waiting"), "never caught up while your move is unread", TodayHome.brief(frame.counts))
        let missing = TodaySummary.inputs(sessions: [], needs: frame.needs, folded: 0, sessionsRead: true, settled: frame.counts.settled, failed: frame.counts.failedSources, recording: false, now: now).object ?? [:]
        check(missing["needsComplete"]?.bool == false && missing["unread"]?.array?.compactMap(\.string) == ["Work"], "the summary hears Work was not read", "\(missing)")
        home.sources.yourMoveFailed = false
        home.sources.yourMovePending = true
        let pendingWork = TodayHome.compose(home)
        check(pendingWork.states[.work] == .pending && !pendingWork.counts.settled && pendingWork.line != .caughtUp, "pending handoffs cannot claim Work is empty")
        let pendingBody = TodaySummary.inputs(sessions: [], needs: [], folded: 0, sessionsRead: true, settled: pendingWork.counts.settled, failed: pendingWork.counts.failedSources, recording: false, now: now).object ?? [:]
        check(pendingBody["needsComplete"]?.bool == false, "pending handoffs keep summary completeness false")
        home.sources.work = .failed
        check(TodayHome.compose(home).states[.work] == .failed, "pending handoffs cannot hide a board failure")
        home.sources.work = .answered; home.sources.reachable = false
        check(TodayHome.compose(home).states[.work] == .failed, "pending handoffs cannot hide a transport failure")
        home.sources.reachable = true
        home.sources.work = .off
        check(TodayHome.compose(home).states[.work] == .off, "disabled Work stays off while its handoffs are pending")
        home.sources.work = .answered
        home.sources.yourMovePending = false
        check(TodayHome.compose(home).states[.work] == .answered && TodayHome.compose(home).counts.settled, "your move read: Work answered and Today settles")
        home.sources.sessions = .failed
        let staleSessions = TodayHome.compose(home)
        check(!staleSessions.counts.sessionsKnown && !staleSessions.counts.settled, "failed fresh session reads cannot certify retained rows")
        check(TodaySummary.inputs(sessions: [working], needs: [], folded: 0, sessionsRead: false, settled: true, failed: [.sessions], recording: false, now: now).object?["needsComplete"]?.bool == false, "even settled input cannot override an unread source")
        let dead = ClaudeSession(.object(["id": .string("closed-session"), "name": .string("Old"), "state": .string("idle"), "alive": .bool(false)]))!
        check(TodaySummary.inputs(sessions: [dead], needs: [], folded: 0, sessionsRead: true, settled: true, failed: [], recording: false, now: now).object?["sessions"]?.array?.isEmpty == true, "closed idle sessions never become open summary rows")
        let unreadBody = TodaySummary.inputs(sessions: [], needs: [], folded: 0, sessionsRead: false, settled: false, failed: [.work, .sessions], recording: true, now: now).object ?? [:]
        check(unreadBody["unread"]?.array?.compactMap(\.string) == ["Work", "sessions"] && unreadBody["needsComplete"]?.bool == false && unreadBody["recording"]?.bool == true,
              "unread sources by the server's names, never complete with one unread")
        check(TodaySummary.key(body) == TodaySummary.key(TodaySummary.inputs(sessions: [waiting, working, idle], needs: needs, folded: 1, sessionsRead: true, settled: true, failed: [], recording: false, now: now.addingTimeInterval(240))),
              "minutes moving on is not a change (the web's key)")
        check(TodaySummary.key(body) != TodaySummary.key(TodaySummary.inputs(sessions: [waiting, working], needs: needs, folded: 1, sessionsRead: true, settled: true, failed: [], recording: false, now: now)),
              "a session leaving is a change")
        let forced = TodaySummary.forced(body)
        check(forced.object?["force"]?.bool == true, "Refresh adds force")
        // An older server's 400 to force is asked again without it by the helper itself (todayBriefExchange), executed in
        // the helper's --self-test against a stub transport.
    }

    /// One fixture of the server's TodayBriefView, read by this model. Tests/today-brief-parity-pins.py checks its `fields`
    /// list against the server's own `interface TodayBriefView` (server/lib/today-brief.ts), so a field the server adds or
    /// renames fails there; here every view in the fixture uses only those fields and parses. A headline that prepends the
    /// local counts line fails the equality below.
    /// QA 0.5.379: the tick walks the catalog itself while it is not answered, pet on or off, and backs off after failures.
    static func catalogRetryChecks() {
        var retry = TodaySummary.CatalogRetry()
        check(retry.due(state: .pending, loading: false, now: now), "an unread catalog after a relaunch is walked on the first tick")
        check(!retry.due(state: .pending, loading: true, now: now), "a walk already running is never doubled")
        retry.attempted(at: now); retry.finished(.failed)
        check(retry.due(state: .failed, loading: false, now: now.addingTimeInterval(59.5)), "after one failure the next minute tick walks again")
        retry.attempted(at: now); retry.finished(.failed)
        check(!retry.due(state: .failed, loading: false, now: now.addingTimeInterval(60)), "after two failures it waits")
        check(retry.due(state: .failed, loading: false, now: now.addingTimeInterval(120)), "two minutes after the second failure")
        for _ in 0..<10 { retry.attempted(at: now); retry.finished(.failed) }
        check(!retry.due(state: .failed, loading: false, now: now.addingTimeInterval(598)) && retry.due(state: .failed, loading: false, now: now.addingTimeInterval(600)),
              "the backoff stops growing at ten minutes")
        retry.finished(.pending)
        check(retry.failures == 12, "a read a newer one took over counts nothing")
        check(!retry.due(state: .answered, loading: false, now: now) && retry.failures == 0 && retry.lastAttempt == nil, "an answered catalog resets the backoff and is not walked")
        check(retry.due(state: .failed, loading: false, now: now), "a later failure starts the backoff over")
        check(TodaySummary.CatalogRetry.wait(failures: 0) == 0 && TodaySummary.CatalogRetry.wait(failures: 3) == 240, "the waits")
    }

    /// QA 0.5.379: titles and lines are cut to the server's own limits, and a body past 48 KiB drops rows until it fits.
    static func bodyBoundChecks() {
        let long = String(repeating: "\u{201C}word\u{201D} ", count: 200)
        func row(_ id: String, _ state: String) -> ClaudeSession {
            session(id, state, name: long, kind: state == "waiting" ? "question" : "", question: state == "waiting" ? long : "", summary: long)
        }
        var sessions: [ClaudeSession] = []
        for i in 0..<50 { sessions.append(row("claude:bound\(i)", i % 3 == 0 ? "waiting" : (i % 3 == 1 ? "running" : "idle"))) }
        let body = TodaySummary.inputs(sessions: sessions, needs: [], folded: 0, sessionsRead: true, settled: true, failed: [], recording: false, now: now)
        let rows = body.object?["sessions"]?.array ?? []
        check(rows.count <= TodaySummary.sessionRowsMax, "at most the server's 40 session rows", "\(rows.count)")
        check(rows.allSatisfy { ($0.object?["title"]?.string?.count ?? 0) <= 90 && ($0.object?["line"]?.string?.count ?? 0) <= 180
                                && ($0.object?["waiting"]?.string?.count ?? 0) <= 140 }, "titles, lines and questions are cut to the server's limits")
        check(rows.contains { ($0.object?["title"]?.string?.count ?? 0) == 90 } && rows.contains { ($0.object?["line"]?.string?.count ?? 0) == 180 }
              && rows.contains { ($0.object?["waiting"]?.string?.count ?? 0) == 140 }, "a long title, line and question are cut, not dropped")
        guard let full = TodaySummary.encodedBody(body) else { check(false, "the clipped body encodes"); return }
        check(full.data.count <= TodaySummary.bodyMaxBytes, "the body is within 48 KiB", "\(full.data.count)")
        // A tight cap: rows leave, open before working before waiting, and the needs flag is cleared only when needs leave.
        var o = body.object ?? [:]
        o["needs"] = .array([.object(["title": .string("Name two voices"), "why": .string("")])]); o["later"] = .number(1)
        let mixed = JSONValue.object(o)
        let encoded = (try? JSONEncoder().encode(mixed))?.count ?? 0
        guard let tight = TodaySummary.encodedBody(mixed, maxBytes: encoded - 1),
              let back = try? JSONDecoder().decode(JSONValue.self, from: tight.data) else { check(false, "a body over the cap is trimmed, not refused"); return }
        check(tight.dropped == 1 && tight.data.count < encoded, "one row too many drops one row", "\(tight.dropped)")
        let before = (o["sessions"]?.array ?? []).compactMap { $0.object?["state"]?.string }
        let after = (back.object?["sessions"]?.array ?? []).compactMap { $0.object?["state"]?.string }
        func n(_ states: [String], _ state: String) -> Int { states.filter { $0 == state }.count }
        check(n(before, "open") > 0 && n(after, "open") == n(before, "open") - 1 && n(after, "working") == n(before, "working")
              && n(after, "waiting") == n(before, "waiting"), "an open session leaves first", "\(before) to \(after)")
        check(back.object?["needsComplete"]?.bool == true && back.object?["needs"]?.array?.count == 1, "needs stay while session rows can leave")
        guard let bare = TodaySummary.encodedBody(mixed, maxBytes: 130), let small = try? JSONDecoder().decode(JSONValue.self, from: bare.data) else {
            check(false, "a body trimmed to nothing still encodes"); return
        }
        check(small.object?["sessions"]?.array?.isEmpty == true && small.object?["needsComplete"]?.bool == false && small.object?["later"]?.double == 0,
              "needs leave last, and then the body says it no longer holds every need")
        check(TodaySummary.encodedBody(mixed, maxBytes: 10) == nil, "an impossible cap sends nothing")
    }

    static func runningNowContract() {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/today-running-now.json")
        guard let data = try? Data(contentsOf: url), let fixture = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object else {
            check(false, "the shared running-now fixture loads", url.path)
            return
        }
        let fields = Set(fixture["fields"]?.array?.compactMap(\.string) ?? [])
        for name in ["runningNow", "off", "failedEmpty", "throttled"] {
            let keys = Set(fixture[name]?.object?.keys.map { $0 } ?? [])
            check(!keys.isEmpty && keys.isSubset(of: fields), "the \(name) view uses only the server's fields", keys.subtracting(fields).joined(separator: ","))
        }
        let throttled = fixture["throttled"].flatMap { TodaySummary.Reply($0) }
        check(throttled?.reason == "refresh_throttled" && throttled?.retryAfterMs == 12_000, "retryAfterMs is read for Refresh's countdown")
        guard let running = fixture["runningNow"], let reply = TodaySummary.Reply(running) else {
            check(false, "the running-now view parses")
            return
        }
        let text = "Three things can wait until tomorrow. Two builders are on the Today summary and the Work pane, and QA is idle."
        check(reply.text == text, "text", reply.text)
        check(reply.at != nil, "at")
        check(reply.basis == "4 sessions, 3 things that need you", "basis", reply.basis)
        check(reply.model == "sonnet", "model", reply.model)
        check(reply.state == "fresh", "state", reply.state)
        check(reply.reason == nil, "reason is absent on a fresh view")
        check(reply.enabled, "enabled")
        check(reply.source == "settings", "source", reply.source)
        check(reply.sessions?.count == 1 && reply.sessions?.first?.lastAsk == "Check the Today summary.",
              "the current server's optional sessions are preserved for Ask about this")
        check(fixture["off"].flatMap { TodaySummary.Reply($0) }?.sessions == nil,
              "older summaries without sessions remain supported")
        var counts = TodayHome.Counts()
        counts.needs = 6
        counts.folded = 6
        counts.settled = true
        counts.agentsWorking = 3
        counts.nextEvent = TodayHome.NextEvent(title: "New Event", start: at("2026-10-21 21:15"))
        let shown = TodaySummary.headline(counts, summary: TodaySummary.shown(reply, sessionsRead: true), calendar: calendar)
        check(shown == reply.text, "desktop headline is the shared text", shown)
        check(!shown.contains("New Event") && !shown.contains("agents are working"), "desktop does not rebuild the local counts sentence", shown)
        let off = fixture["off"].flatMap { TodaySummary.Reply($0) }
        check(off?.state == "off" && off?.enabled == false && off?.reason == "switch_off" && off?.source == "default", "off view follows the same switch")
        check(TodaySummary.shown(off, sessionsRead: true) == nil, "the switch hides the summary")
        check(TodaySummary.headline(counts, summary: TodaySummary.shown(off, sessionsRead: true), calendar: calendar) == TodayHome.brief(counts, calendar: calendar),
              "switch off: the counts line")
        let failed = fixture["failedEmpty"].flatMap { TodaySummary.Reply($0) }
        check(failed?.state == "failed" && failed?.reason == "failed" && TodaySummary.shown(failed, sessionsRead: true) == nil, "an empty failure shows no summary")
        check(TodaySummary.headline(counts, summary: nil, calendar: calendar) == TodayHome.brief(counts, calendar: calendar), "no reply: the counts line, not a blank")
        check(TodaySummary.kept(previous: reply, answer: nil)?.text == reply.text, "a failed ask keeps the last summary")
        check(TodaySummary.kept(previous: reply, answer: (reply: nil, available: false))?.text == reply.text, "an unreachable server keeps the last summary")
        check(TodaySummary.kept(previous: reply, answer: (reply: failed, available: true))?.text.isEmpty == true, "an empty server view lets the counts line return")
        check(TodaySummary.shown(reply, sessionsRead: false) == nil, "never over a session list that was not read")
    }

    // MARK: 0.5.384 Next up from /api/calendar/today, and Ask about this

    static func calendarToday(_ rows: [(String, String, String?, Bool)], remaining: Int, stale: Bool = false, asOf: String? = nil,
                              connected: Bool = true, available: Bool = true) -> JSONValue {
        var o: [String: JSONValue] = ["available": .bool(available), "connected": .bool(connected), "stale": .bool(stale),
                                      "remainingCount": .number(Double(remaining))]
        if let asOf { o["asOf"] = .string(asOf) }
        o["next"] = .array(rows.map { title, start, end, allDay in
            var r: [String: JSONValue] = ["title": .string(title), "start": .string(start), "allDay": .bool(allDay)]
            if let end { r["end"] = .string(end) }
            return .object(r)
        })
        return .object(o)
    }

    static func nextUpChecks() {
        let n = at("2026-10-21 09:10")
        func t(_ local: String) -> String { iso(at(local)) }
        let single = TodayHome.NextEvent(title: "Weatherford call", start: at("2026-10-21 09:00"))
        // Fallback: a 404, no answer, not connected or malformed keeps the one event exactly as before.
        let fallbacks: [(String, JSONValue)] = [
            ("404", .object(["available": .bool(false), "reason": .string("status"), "status": .number(404)])),
            ("unreachable", .object(["available": .bool(false), "reason": .string("unreachable"), "status": .number(0)])),
            ("not connected", calendarToday([("X", t("2026-10-21 10:00"), nil, false)], remaining: 1, connected: false)),
            ("missing", .null),
        ]
        for (label, value) in fallbacks {
            let parsed = TodayHome.CalendarToday(value)
            check(parsed == nil, "[fallback to one event] \(label) gives no calendar list")
            let up = TodayHome.nextUp(calendar: parsed, single: single, now: n, day: calendar)
            check(up.events == [single] && up.more == 0 && up.asOf == nil && !up.fromCalendar && up.moreLine == nil,
                  "[fallback to one event] \(label) shows only welcome-context's event", "\(up)")
        }
        check(TodayHome.nextUp(calendar: nil, single: nil, now: n, day: calendar).events.isEmpty, "[fallback to one event] nothing next is nothing")

        // Seven timed meetings left (one in progress), one all-day row: five rows, "+2 more today".
        let rows: [(String, String, String?, Bool)] = [
            ("Holiday", t("2026-10-21 00:00"), t("2026-10-22 00:00"), true),
            ("Weatherford call", t("2026-10-21 09:00"), t("2026-10-21 09:45"), false),
            ("Pricing review", t("2026-10-21 10:00"), t("2026-10-21 10:30"), false),
            ("Gina 1:1", t("2026-10-21 11:00"), t("2026-10-21 11:30"), false),
            ("Lunch with Graham", t("2026-10-21 12:00"), nil, false),
            ("Silas sync", t("2026-10-21 13:00"), t("2026-10-21 13:30"), false),
            ("Ryan creative", t("2026-10-21 14:00"), t("2026-10-21 14:30"), false),
            ("Niala check-in", t("2026-10-21 15:00"), t("2026-10-21 15:30"), false),
        ]
        guard let cal = TodayHome.CalendarToday(calendarToday(rows, remaining: 7)) else { check(false, "[5-row cap] a connected answer parses"); return }
        let up = TodayHome.nextUp(calendar: cal, single: single, now: n, day: calendar)
        check(!up.events.contains { $0.title == "Holiday" }, "[all-day filter] no all-day row")
        check(up.fromCalendar && up.events.count == 5, "[5-row cap] five rows at most", "\(up.events.count)")
        check(up.events.map(\.title) == ["Weatherford call", "Pricing review", "Gina 1:1", "Lunch with Graham", "Silas sync"],
              "[5-row cap] in calendar order, the current one first", "\(up.events.map(\.title))")
        check(TodayHome.eventWhen(up.events[0], now: n) == "Started at 9:00 AM", "[5-row cap] the first row keeps Started at", TodayHome.eventWhen(up.events[0], now: n))
        check(up.more == 2 && up.moreLine == "+2 more today", "[+N more] counted meetings past the rows", "\(up.more)")
        check(up.asOf == nil, "[stale as of] a fresh calendar says no as-of")
        // Exactly five left: no "+N more".
        let five = TodayHome.CalendarToday(calendarToday(Array(rows.prefix(6)), remaining: 5))!
        check(TodayHome.nextUp(calendar: five, single: single, now: n, day: calendar).moreLine == nil, "[+N more] none when every meeting shows")
        // An all-day row never takes one of the five slots.
        let allDayFirst = TodayHome.CalendarToday(calendarToday(Array(rows.prefix(6)), remaining: 5))!
        let up2 = TodayHome.nextUp(calendar: allDayFirst, single: nil, now: n, day: calendar)
        check(up2.events.count == 5 && up2.events.first?.title == "Weatherford call" && up2.events.last?.title == "Silas sync",
              "[all-day filter] an all-day row takes no slot", "\(up2.events.map(\.title))")
        // A meeting that ended since the read leaves the rows and the count.
        let later = TodayHome.nextUp(calendar: cal, single: nil, now: at("2026-10-21 09:50"), day: calendar)
        check(later.events.first?.title == "Pricing review" && later.events.count == 5 && later.more == 1, "[+N more] a meeting that ended since the read comes off",
              "\(later.events.map(\.title)) \(later.more)")
        // Stale: "Calendar as of".
        let stale = TodayHome.CalendarToday(calendarToday(rows, remaining: 7, stale: true, asOf: t("2026-10-21 08:55")))!
        let up3 = TodayHome.nextUp(calendar: stale, single: nil, now: n, day: calendar)
        check(up3.asOf == at("2026-10-21 08:55") && TodayHome.calendarAsOf(up3.asOf!) == "Calendar as of 8:55 AM", "[stale as of] a stale snapshot says when it was read",
              "\(String(describing: up3.asOf))")
        // One meeting on two calendars is one row, a "Canceled:" event is none, and both come off "+N more".
        let noisy = TodayHome.CalendarToday(calendarToday([rows[1], ("Weatherford call", t("2026-10-21 09:00"), t("2026-10-21 09:45"), false),
                                                           ("Canceled: Pricing review", t("2026-10-21 09:30"), t("2026-10-21 10:00"), false)] + Array(rows[2...7]),
                                                          remaining: 9))!
        let up4 = TodayHome.nextUp(calendar: noisy, single: nil, now: n, day: calendar)
        check(up4.events.map(\.title) == ["Weatherford call", "Pricing review", "Gina 1:1", "Lunch with Graham", "Silas sync"] && up4.more == 2,
              "[duplicates and cancellations] one row per meeting, none for a cancellation, and the count agrees", "\(up4.events.map(\.title)) \(up4.more)")
        // A fresh snapshot carries asOf too: it says nothing (only a stale one shows the line).
        let freshAsOf = TodayHome.CalendarToday(calendarToday(rows, remaining: 7, stale: false, asOf: t("2026-10-21 09:05")))!
        check(freshAsOf.asOf != nil && TodayHome.nextUp(calendar: freshAsOf, single: nil, now: n, day: calendar).asOf == nil,
              "[stale as of] a fresh snapshot with asOf shows no as-of line")
        // Connected and empty: no rows, no more (the panel says nothing else is on the calendar).
        let empty = TodayHome.nextUp(calendar: TodayHome.CalendarToday(calendarToday([], remaining: 0)), single: single, now: n, day: calendar)
        check(empty.fromCalendar && empty.events.isEmpty && empty.moreLine == nil, "[fallback to one event] a connected empty day is not a fallback")
    }

    static func askAboutChecks() {
        let sessions: [TodayAskAbout.Row] = (0..<14).compactMap { index in
            let title = index == 0 ? "Weatherford ```prep```" : "Session \(index)"
            let fields: [String: JSONValue] = [
                "title": .string(title),
                "provider": .string(index == 1 ? "codex" : "claude"),
                "state": .string(index == 0 ? "waiting" : "working"),
                "minutes": .number(Double(index * 5))
            ]
            return TodayAskAbout.Row(.object(fields))
        }
        let at9 = at("2026-10-21 09:12")
        guard let prompt = TodayAskAbout.prompt(typed: "  review the transcript, then move to the next step \n", summary: "Weatherford prep still needs a go.",
                                                summaryAt: at9, sessions: sessions, now: at9, calendar: calendar) else {
            check(false, "[ask context] words and a summary make a prompt"); return
        }
        let lines = prompt.components(separatedBy: "\n")
        check(lines.first == "review the transcript, then move to the next step" && lines[1].isEmpty && lines[2] == "```today-context",
              "[ask context] his words first, then the fenced block", prompt)
        check(lines.contains("Today summary, written 9:12 AM:") && lines.contains("Weatherford prep still needs a go."), "[ask context] the summary and its time", prompt)
        check(lines.contains("Sessions Today read (14):"), "[ask context] how many sessions it read", prompt)
        check(lines.contains("- Weatherford '''prep''' | claude | waiting | last activity just now"), "[ask context] title, provider, state, last activity; the fence holds", prompt)
        check(lines.contains("- Session 1 | codex | working | last activity 5 min ago"), "[ask context] a session row", prompt)
        check(lines.filter { $0.hasPrefix("- Session") }.count == 11 && lines.contains("- and 2 more") && lines.last == "```",
              "[ask context] at most twelve rows, then the rest counted, then the fence closes", prompt)
        check(prompt.components(separatedBy: "```").count == 3, "[ask context] exactly one fence", prompt)
        // The server's stored rows (round 2): minutes from movedAt, and the last ask.
        // Read off the brief reply itself, as the app does (shown.sessions).
        let brief = TodaySummary.Reply(.object(["state": .string("fresh"), "text": .string("All quiet."), "sessions": .array([
            .object(["title": .string("Codex QA"), "provider": .string("codex"), "state": .string("open"),
                     "movedAt": .string(iso(at("2026-10-21 08:42"))), "lastAsk": .string("run the full suite")])])]))
        let stored = brief?.sessions ?? []
        check(stored.count == 1, "[ask context] the brief reply carries the sessions it read")
        let p2 = TodayAskAbout.prompt(typed: "status?", summary: "All quiet.", summaryAt: nil, sessions: stored, now: at9, calendar: calendar) ?? ""
        check(p2.contains("\n- Codex QA | codex | open | last activity 30 min ago | last ask: \"run the full suite\"\n") && p2.contains("\nToday summary:\n"),
              "[ask context] the server's stored rows carry their last ask", p2)
        check(TodayAskAbout.prompt(typed: "  ", summary: "x", summaryAt: nil, sessions: [], calendar: calendar) == nil, "[ask context] no words, no ask")
        check(TodayAskAbout.prompt(typed: "why", summary: " ", summaryAt: nil, sessions: [], calendar: calendar) == nil, "[ask context] no summary, no ask")
        check(TodayAskAbout.placeholder == "Ask about this or tell a session what to do", "[ask context] the placeholder")
        // Hidden when Ask is off, the server is offline, no summary shows, or in a preview.
        check(TodayAskAbout.available(summaryShown: true, reachable: true, chatAvailable: true, workRunsOn: true, preview: false), "[field hidden] shown when everything is on")
        check(!TodayAskAbout.available(summaryShown: true, reachable: true, chatAvailable: false, workRunsOn: true, preview: false), "[field hidden] the COS chat is off")
        check(!TodayAskAbout.available(summaryShown: true, reachable: true, chatAvailable: true, workRunsOn: false, preview: false), "[field hidden] Work runs from Today is off")
        check(!TodayAskAbout.available(summaryShown: true, reachable: false, chatAvailable: true, workRunsOn: true, preview: false), "[field hidden] the server is offline")
        check(!TodayAskAbout.available(summaryShown: false, reachable: true, chatAvailable: true, workRunsOn: true, preview: false), "[field hidden] no summary on screen")
        check(!TodayAskAbout.available(summaryShown: true, reachable: true, chatAvailable: true, workRunsOn: true, preview: true), "[field hidden] an isolated preview")
    }

    // MARK: 0.5.385 Prep on every Next up row

    static func prepRowsChecks() {
        let n = at("2026-10-21 09:10")
        func t(_ local: String) -> String { iso(at(local)) }
        // Rows 2 to 5 are offered Prep; a "Blocked" hold is not; the first row too.
        let rows: [(String, String, String?, Bool)] = [
            ("Weatherford call", t("2026-10-21 09:00"), t("2026-10-21 09:45"), false),
            ("Pricing review", t("2026-10-21 10:00"), t("2026-10-21 10:30"), false),
            ("Blocked", t("2026-10-21 11:00"), t("2026-10-21 11:30"), false),
            ("Lunch with Graham", t("2026-10-21 12:00"), nil, false),
            ("Silas sync", t("2026-10-21 13:00"), t("2026-10-21 13:30"), false),
        ]
        let up = TodayHome.nextUp(calendar: TodayHome.CalendarToday(calendarToday(rows, remaining: 5)), single: nil, now: n, day: calendar)
        check(up.events.count == 5, "[prep rows] five rows to prep from", "\(up.events.map(\.title))")
        let offered = up.events.map { TodayPrep.offered($0, available: true) }
        check(offered == [true, true, false, true, true], "[prep rows] Prep on rows 2 to 5, none on a Blocked hold", "\(offered)")
        check(!TodayPrep.offered(up.events[2], available: true) && TodayPrep.isHold(up.events[2]), "[no prep on holds] Blocked")
        for hold in ["Blocked", "BLOCK", "Busy", "Hold for Q4 offsite", "holds", "Focus time", "Travel", "Personal", "Private", "OOO",
                     "Out of office", "out   of office: Friday", "Lunch", "PTO", "Vacation", "Commute", "DND", "Do not book", "Do not schedule",
                     "  [Busy]", "*Focus*", "Busy: hold", "Hold up: Weatherford"] {
            check(TodayPrep.isHold(hold), "[no prep on holds] \"\(hold)\" is a hold")
        }
        for meeting in ["Lunch with Graham", "Focus group with Jewel360 customers", "Pricing review", "Holiday promo kickoff", "Busybody standup",
                        "Blockchain briefing", "Personalization review", "Weatherford hold review", "1:1 Gina", "Travel sync with Ryan"] {
            check(!TodayPrep.isHold(meeting), "[no prep on holds] \"\(meeting)\" is a meeting")
        }
        // The server's mark wins over the words, both ways, and travels from calendar/today and welcome-context.
        let marked = TodayHome.CalendarToday(.object(["available": .bool(true), "connected": .bool(true), "remainingCount": .number(2), "next": .array([
            .object(["title": .string("Pricing review"), "start": .string(t("2026-10-21 10:00")), "hold": .bool(true)]),
            .object(["title": .string("Busy"), "start": .string(t("2026-10-21 11:00")), "hold": .bool(false)])])]))
        let up2 = TodayHome.nextUp(calendar: marked, single: nil, now: n, day: calendar)
        check(up2.events.map(\.hold) == [true, false] && !TodayPrep.offered(up2.events[0], available: true) && TodayPrep.offered(up2.events[1], available: true),
              "[no prep on holds] the server's hold mark decides when it is sent", "\(up2.events)")
        let welcome = TodayHome.nextEvent(.object(["title": .string("Focus"), "time": .string(t("2026-10-21 10:00")), "hold": .bool(false)]), now: n, calendar: calendar)
        check(welcome?.hold == false && welcome.map { !TodayPrep.isHold($0) } == true, "[no prep on holds] welcome-context's mark is kept")
        // Hidden when unavailable.
        check(TodayPrep.available(reachable: true, chatAvailable: true, workRunsOn: true, preview: false), "[prep hidden] shown when everything is on")
        check(!TodayPrep.available(reachable: false, chatAvailable: true, workRunsOn: true, preview: false), "[prep hidden] the server is offline")
        check(!TodayPrep.available(reachable: true, chatAvailable: false, workRunsOn: true, preview: false), "[prep hidden] the COS chat is off")
        check(!TodayPrep.available(reachable: true, chatAvailable: true, workRunsOn: false, preview: false), "[prep hidden] Ask (Work runs from Today) is off")
        check(!TodayPrep.available(reachable: true, chatAvailable: true, workRunsOn: true, preview: true), "[prep hidden] an isolated preview")
        check(!up.events.contains { TodayPrep.offered($0, available: false) }, "[prep hidden] no row offers Prep while it is unavailable")

        // One panel at a time; Escape (close) keeps the words; Cancel drops them.
        var panels = TodayPrep.Panels()
        let k1 = TodayPrep.key(up.events[1]), k4 = TodayPrep.key(up.events[4])
        panels.toggle(k1); panels.setText(k1, "Close the Q4 price list")
        panels.toggle(k4)
        check(panels.open == k4, "[one panel] opening another row's panel closes the first", "\(String(describing: panels.open))")
        check(panels.draft(k1).text == "Close the Q4 price list", "[one panel] the closed panel keeps its words")
        panels.toggle(k4)
        check(panels.open == nil, "[one panel] Prep again closes its own panel")
        panels.toggle(k1); panels.close()
        check(panels.open == nil && panels.draft(k1).text == "Close the Q4 price list", "[one panel] Escape closes and keeps the words")
        panels.toggle(k4); panels.setText(k4, "x"); panels.cancel(k4)
        check(panels.open == nil && panels.draft(k4).isEmpty && panels.drafts[k4] == nil, "[one panel] Cancel closes and drops the words")

        // The draft survives Today's refresh: the rows are rebuilt from a new read (one meeting ended, one added), and the
        // same meeting's key finds its words; a same-title meeting at another time does not.
        let refreshed = TodayHome.nextUp(calendar: TodayHome.CalendarToday(calendarToday(Array(rows.dropFirst()) + [("Ryan creative", t("2026-10-21 14:00"), nil, false)], remaining: 5)),
                                         single: nil, now: at("2026-10-21 09:50"), day: calendar)
        let again = refreshed.events.first { $0.title == "Pricing review" }
        check(again.map { TodayPrep.key($0) == k1 && panels.draft(TodayPrep.key($0)).text == "Close the Q4 price list" } == true,
              "[draft survives refresh] the rebuilt row finds its words by title and start")
        check(TodayPrep.key(TodayHome.NextEvent(title: "Pricing review", start: at("2026-10-21 16:00"))) != k1, "[draft survives refresh] another time is another draft")
        check(TodayPrep.key(TodayHome.NextEvent(title: "Pricing review", start: at("2026-10-21 10:00").addingTimeInterval(20))) == k1,
              "[draft survives refresh] seconds inside the minute are the same meeting")

        // Files: once each, at most five; Remove.
        let files = (1...6).map { URL(fileURLWithPath: "/tmp/prep-fixture/agenda \($0).pdf") }
        var filed = TodayPrep.Panels()
        let refused = filed.add(k1, files: files + [files[0]])
        check(filed.draft(k1).files == Array(files.prefix(5)) && refused == ["agenda 6.pdf"], "[files] up to five, once each", "\(refused)")
        filed.remove(k1, file: files[1])
        check(filed.draft(k1).files.count == 4 && !filed.draft(k1).files.contains(files[1]), "[files] Remove takes one off")

        // Start prep: the seed for THAT meeting, with its time, context and files.
        filed.setText(k1, "  Goals: lock the Q4 list.\nPeople: Dana, Sam.\n ```oops``` ")
        let seed = TodayPrep.seed(up.events[1], draft: filed.draft(k1), calendar: calendar)
        check(seed.context == "Goals: lock the Q4 list.\nPeople: Dana, Sam.\n ```oops```", "[start prep] the context becomes the prep's notes, trimmed", seed.context)
        check(seed.files == filed.draft(k1).files, "[start prep] the files go with it")
        let lines = seed.askWords.components(separatedBy: "\n")
        check(lines.first == "Prep me for Pricing review at 10:00 AM.", "[start prep] the Ask names the meeting and its time", seed.askWords)
        check(lines.count > 3 && lines[1].isEmpty && lines[2] == "```prep-context" && lines[3] == "Context:" && lines.contains("Goals: lock the Q4 list.")
              && lines.contains(" '''oops'''") && lines.contains("Files attached (4):") && lines.contains("- agenda 1.pdf") && lines.last == "```",
              "[start prep] the context and file names go in one fenced block", seed.askWords)
        check(seed.askWords.components(separatedBy: "```").count == 3, "[start prep] exactly one fence", seed.askWords)
        let bare = TodayPrep.seed(up.events[4], draft: TodayPrep.Draft(), calendar: calendar)
        check(bare.askWords == "Prep me for Silas sync at 1:00 PM." && bare.context.isEmpty && bare.files.isEmpty, "[start prep] no context: just the meeting", bare.askWords)
        // The composer took it: the draft goes, and only that one.
        var started = panels
        started.toggle(k1)
        started.started(k1, launch: "launch-1")
        check(started.open == nil && started.draft(k1).text == "Close the Q4 price list", "[start prep] the panel closes and keeps the words until the composer takes them")
        started.carried(launch: "other")
        check(started.draft(k1).text == "Close the Q4 price list", "[start prep] another launch leaves this draft")
        started.carried(launch: "launch-1")
        check(started.draft(k1).isEmpty, "[start prep] once the composer took them, the draft goes")
        // One draft per meeting (Control Web's today-next item key), and the context joins its notes.
        check(TodayPrep.draftKey(up.events[1]) == "today-next:" + t("2026-10-21 10:00") + ":Pricing review", "[draft reuse] the meeting's item key is today-next, start, title",
              TodayPrep.draftKey(up.events[1]))
        check(TodayPrep.draftKey(TodayHome.NextEvent(title: " Pricing review ", start: at("2026-10-21 10:00"))) == TodayPrep.draftKey(up.events[1])
              && TodayPrep.draftKey(up.events[1]) != TodayPrep.draftKey(up.events[4]), "[draft reuse] same meeting, same key; another meeting, another")
        check(TodayPrep.mergeSteer("", "  New context ") == "New context", "[merge notes] empty notes take the context")
        check(TodayPrep.mergeSteer("Existing notes  \n", "New context") == "Existing notes\n\nNew context", "[merge notes] the context follows the notes after a blank line")
        check(TodayPrep.mergeSteer("Existing notes\n\nNew context", "New context") == "Existing notes\n\nNew context", "[merge notes] notes that hold it stay as they are")
        check(TodayPrep.mergeSteer("Existing notes", "   ") == "Existing notes", "[merge notes] nothing typed keeps the notes")
        check(TodayPrep.mergeSteer(String(repeating: "a", count: 3_998), "bcd").count == 4_000, "[merge notes] clipped to the notes' limit")
        check(TodayPrep.placeholder == "Add context for this prep (goals, people, what you want out of it)", "[copy] the placeholder")
    }
}
