#!/usr/bin/env python3
"""Activity Today home (plan v2): the wiring the compiled views hide, pinned on code with comments stripped.

    python3 Tests/activity-today-pins.py <worktree>

Behaviour lives in Tests/ActivityTodayChecks.swift; these pins hold what only the view and store code can show: the
polling rule (one 60 s tick while on screen, serial, never session questions, no second activity-signals reader), Today
never calls seen or a batch and dismisses only through Work's own resolve (0.5.337), one intake action at a time, session questions read only, the Work-run cost guards around the
one submit, capability gating, Reduce Motion, the rail on every tab, the shared intake split in Work's Sort, keyboard, and
copy rules. Each failure names its behaviour in brackets.
"""
import re, sys, pathlib

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
fails = []
def need(ok, label):
    if not ok:
        fails.append(label)

def strip(text):
    return "\n".join(l for l in text.split("\n") if not l.strip().startswith("//") and not l.strip().startswith("///"))

def in_order(text, *parts):
    """Every part present, in this order (a missing part is a failed pin, never a crash)."""
    at = -1
    for part in parts:
        i = text.find(part, at + 1)
        if i < 0 or i <= at:
            return False
        at = i
    return True

def body(text, start, end):
    i = text.index(start)
    j = text.index(end, i + len(start))
    return text[i:j]

win = strip((root / "Sources/ActivityWindow.swift").read_text())
controller = strip((root / "Sources/ControllerModel.swift").read_text())
models = strip((root / "Sources/Models.swift").read_text())
work = strip((root / "Sources/WorkWorkspaceView.swift").read_text())
views = strip((root / "Sources/Views.swift").read_text())
helper = strip((root / "HelperSources/main.swift").read_text())
today = win[win.index("enum TodayInk {"):]
store = body(win, "@MainActor final class TodayHomeStore", "\nextension ActivityWindow {")
logic = models[models.index("enum TodayHome {"):]

# Polling (plan section 8). The loop's rules execute in ActivityTodayChecks (TodayTickLoop on a fake clock); these pin
# that the window drives that loop with its own visibility and its opening loads.
loop = body(today, "func todayTickLoop() async {", "\n    func todayTick() async {")
need("TodayTickLoop.run(now: { Date() }, visible: { today.windowVisible }, ready: { today.overviewDone }, tick: { await todayTick() }," in loop,
     "[polling] the tick loop runs on the window's own visibility, after the opening loads")
need("TodayWindowWatcher { visible in if today.windowVisible != visible { today.windowVisible = visible } }" in today,
     "[polling] the window's visibility (close, minimize, cover) reaches the loop")
need(in_order(win, "today.overviewDone = true", "private func loadHomeWork()"),
     "[polling] the opening loads say when they are done")
need("static let interval: TimeInterval = 60" in models and "static let slowSeconds: TimeInterval = 300" in store and store.count("Self.slowSeconds") == 2,
     "[polling] one tick a minute; ordinary calendar and intake reads at most every 5 minutes")
need(len(re.findall(r"\btodayTickLoop\(\)", win)) == 2 and ".task(id: todayEnabled) { await todayTickLoop() }" in today,
     "[polling] one tick loop, owned by the Today frame (it ends when the window goes)")
tick = body(store, "    func tick(model: ControllerModel, now: Date = Date(), force: Bool = false) async {", "\n    static func readHosts(")
need(tick.count("model.todayHelper(") == 1 and "await tickReads.run(force: force)" in tick, "[polling] one helper run per tick, never two at once")
need("if reachable == true { checkedAt = Date() }" in tick and tick.count("checkedAt =") == 1, "[states] checked only after a tick that reached the server")
need('reachable = response.details["unreachable"]?.bool != true' in tick and len(re.findall(r"\breachable = ", store)) == 1,
     "[reachability] unreachable only when the helper says nothing answered")
need("async let" not in today and "TaskGroup" not in today, "[polling] the home's loads are serial")
# 0.5.388 (D4 item 7): the helper reads the question list for the question card, without `client`, only while a Claude
# session waits (Tests/session-question-pins.py); the window itself still never names the route.
need("session-questions" not in win, "[polling] the window never polls /api/session-questions itself")
need("activity-signals" not in today and "loadActivitySignals" not in today, "[polling] the home is not a second reader of activity-signals")
ticker = body(today, "    func todayTick() async {", "\n    func todayOpenLoads() async {")
need("if !model.petEnabled { await model.loadClaudeSessions() }" in ticker, "[pet off] the tick refreshes sessions when the pet is off")
opens = body(today, "    func todayOpenLoads() async {", "\n    func todayRail(")
need("reviewStore.refresh" not in opens and "loadToReviewEvents" not in opens and "loadWorkIntake" not in opens,
     "[open burst] Today's opening loads skip what loadOverviewIfNeeded already reads")
need("Task.detached(priority: .utility)" in body(store, "    static func readHosts(", "\n    func createTask("), "[hosts] session files are read off the main thread")
need("let frame = TodayHome.compose(" not in today and "TodayHome.compose(input)" in today, "[composition] the frame is TodayHome.compose, which the checks execute")

# Intake on Today (B4): Work's own resolve path, one at a time, never seen, never a batch. Create task accepts; 0.5.337
# (Miles 2026-10-22) Dismiss dismisses, through the same call Work's Sort Dismiss makes, with no new route.
create = body(store, "    func createTask(", "\n    func dismiss(")
dismiss = body(store, "    func dismiss(", "\n    func undoDismiss(")
undo = body(store, "    func undoDismiss(", "\n    private func expireDismissals()")
need("await model.resolveWorkIntake(item, accept: true)" in create and "accept: false" not in create,
     "[create accepts] Create task only ever accepts, through Work's own path (its Undo and busy ids)")
need("let result = await model.resolveWorkIntake(item, accept: false)" in dismiss and today.count("accept: false") == 1,
     "[dismiss through Work's path] Today dismisses only in dismiss(), through Work's own resolve")
need('"seen"' not in today and "markSeen" not in today and "dismissWorkIntake" not in today and "resolve-batch" not in today
     and "work-intake-resolve" not in today, "[never seen or batch] Today never marks seen, never batches and has no route of its own")
need("guard model.workIntakeBusyIDs.isEmpty" in create, "[one at a time] one intake action in flight")
need("guard model.workIntakeBusyIDs.isEmpty, !created.contains(item.id), dismissals.begin(item.id) else { return }" in dismiss,
     "[one at a time] one dismiss in flight, and never on a row Today created")
need(today.count(".disabled(!model.workIntakeBusyIDs.isEmpty)") == 3, "[one at a time] Create task, Try again and Dismiss wait for the one in flight")
# Only the server's confirmation collapses a row (TodayDismissals.finish, executed in the checks): the store never writes
# the rows itself, and a refusal keeps the panel (workIntakeError is then a refusal, not a read failure).
need("dismissals.finish(item, result: result, now: Date())" in dismiss and "dismissals.rows" not in today,
     "[confirmed only] the row collapses only through TodayDismissals.finish")
need(in_order(dismiss, "case .refused(_, let code):", "lastResolveError = model.workIntakeError", 'todayLog.error("dismiss refused code=\\(code, privacy: .public)")'),
     "[refusal keeps the row] a refused dismiss keeps the panel and logs its code")
logs = [l for l in (dismiss + undo).split("\n") if "todayLog." in l]
need(len(logs) >= 3 and all("workIntakeError" not in l and "reason" not in l and "\\(error" not in l and "item.text" not in l for l in logs),
     "[log the code only] no reason, error text or title in a dismiss log line")
need("let error = await model.undoWorkIntake(batchId: undo)" in undo and "guard let undo = dismissals.beginUndo(item.id) else { return }" in undo
     and "model.undoWorkIntake()" not in today and "dismissals.finishUndo(item.id, error: error, now: Date())" in undo,
     "[undo its own row] Undo sends that row's own undo id, never Work's last decision")
need("self?.dismissals.expire(now: Date())" in store and "TodayDismissals.undoSeconds" in store, "[collapsed line] the Dismissed line leaves after its window")
panel = body(today, "    func todayMeetingsPanel(", "\n    func todaySuggestionRow(")
need("TodayHome.suggestionSlots(open: $0.today, dismissals: today.dismissals, now: now)" in panel and "ForEach(split.today," not in panel
     and "case .dismissed(let row): todayDismissedRow(row)" in panel and "split.todayCount + created.count + collapsed > 0" in panel,
     "[collapsed line] dismissed rows hold their place, and the panel stays while one shows")
button = body(today, "    func todayDismissButton(", "\n    func todayDismissedRow(")
need('Button("Dismiss")' in button and "TodayLinkStyle(color: TodayInk.sub, size: 12.5)" in button and "TodayButtonStyle" not in button,
     "[quiet] Dismiss is a link, never a third filled button")
need(".accessibilityLabel(TodayHome.dismissLabel(item))" in button, "[voiceover] Dismiss reads Dismiss suggestion and the title")
row = body(today, "    func todaySuggestionRow(", "\n    func todayDismissButton(")
need(row.count("todayDismissButton(item)") == 2 and ".onKeyPress(keys: [.delete, .deleteForward], phases: .down)" in row
     and row.count("Task { await today.dismiss(item, model: model) }") == 1 and ".focusable(interactions: .activate)" in row,
     "[keyboard] Delete on a focused row dismisses it, as the link does")
need("if case .dismissFailed(let reason) = state {" in row, "[refusal keeps the row] the server's reason shows in place")
# The same predicate everywhere (TodayHome.isShown): Today, the rail and Work's Sort leave a dismissed item out at once,
# so it never shows again on Today and never moves to Work at midnight.
need(win.count("dismissed: model.workIntakeDismissedIDs") == 1 and work.count("dismissed: model.workIntakeDismissedIDs") == 2,
     "[same predicate] Today, the rail and Work's Sort leave out what was dismissed here")
need("if !accept, case .changed = result { workIntakeDismissedIDs.insert(item.id) }" in controller
     and "result = WorkIntakeResolveResult(details: response.details, message: response.message, itemID: item.id, accept: accept)" in controller,
     "[same predicate] only a dismiss the server confirmed hides the item")
undo_model = body(controller, "    func undoWorkIntake(batchId: String) async -> String? {", "\n    func resolveWorkIntake(")
need(in_order(undo_model, 'guard await workLoop("undo", body: ["batchId": batchId]) != nil else {', "workIntakeDismissedIDs = TodayDismissals.afterUndo(workIntakeDismissedIDs, batchId: batchId)", "return nil"),
     "[undo its own row] only a confirmed undo gives the item back")

# Session questions are read only (B1): one Open button, never an answer.
actions = body(today, "    func todayNeedActions(", "\n    func todayRunningPanel(")
session_case = body(actions, "case .session:", "case .voice:")
# 0.5.387 (D4): plus Open session (Control's own view) when the primary is "Answer in ...", which opens the app holding the prompt.
need(session_case.count("Button(") == 2 and "todayOpenNeed(row)" in session_case
     and 'if row.answersAtPrompt, let session = row.session {\n                    Button("Open session") { todayOpen(.inSessions(session.id)) }' in session_case,
     "[read only questions] a session row opens its app, plus Open session when the question is at its prompt; no options")
need("session-chat-send" not in today and "permission" not in session_case, "[read only questions] Today never answers a session")

# Voices: no listen or owner acknowledgement sent from home; nothing stale read.
name = body(store, "    func nameVoice(", "\n    static func inFlightTargets(")
need("heldNamingListened" not in name and "heldNamingOwnerAck" not in name and "!preview.requiresListening, !preview.owner" in name
     and "voices[group.id] = .listen" in name, "[voices] Listen and owner checks route to Speakers, never sent from home")
need(in_order(name, "model.heldNamingResult = nil", "await model.nameHeld(") and 'result.speaker == name' in name and "preview.speaker == name" in name,
     "[voices] the result is cleared first and must be for this name")
need("guard model.heldGroupsSpeakerModel, model.heldNamingAvailable" in name, "[voices] no naming without the speaker model")

# Cost guards (section 3): admission, then preflight, then the one submit, then accounting by the new receipt's id.
start = body(store, "    func startRun(", "\n    func flash(")
need(start.count("handoff.submit(") == 1, "[cost guards] one Work run per tap")
need(in_order(start, "guardrail.admission(", "TodayRunGuard.preflight(", "handoff.submit(", "guardrail.account(outcome"),
     "[cost guards] admission, then the busy and open-run check, then the one submit, then the accounting")
need("guard admission == .allowed else {" in start, "[cost guards] nothing starts unless the guard allows it")
need(("intentID: id)" in start or "intentID: id,\n" in start) and "handoff.receipts.first { $0.id == id }" in start, "[cost guards] the new receipt is matched by its own id")
need("guard !runBusy else { return false }" in start and 'switchOn: TodayHome.workRunsOn(.standard)' in start, "[cost guards] the switch and one at a time")
need("-> Bool {" in start and start.count("return false") == 4 and "return accepted" in start and "accepted = true" in start,
     "[cost guards] startRun says whether the run was accepted, so no caller reads a note that may be 20 seconds old")
need("TodayHome.pickRunModel(" in start, "[cost guards] runs from Today use the picked non-Opus model")
# 0.5.376: Prep me now opens a draft; its explicit Send uses the dedicated durable Prep route.
# Only command Ask/troubleshoot, a drop question, the chat composer and (D4, 2026-11-11) a Reply in the message reader enter
# Today Work runs. Reply is the one where a person chooses the model, from the web's menu (Miles 2026-11-11 20:31, "Yes, match
# the web"), so it passes modelID; every run COS starts by itself passes none and keeps TodayHome.pickRunModel (never Opus).
need(today.count("today.startRun(") == 4 and today.count('today.startRun(target: "drop:ask:" + dropId,') == 1
     and today.count('let accepted = await today.startRun(target: target, title: String(prompt.prefix(60)), prompt: prompt,') == 2
     and today.count('context: "Replied in Messages on \\(TodayHome.headerDate(Date())).", handoff: handoffStore,') == 1,
     "[cost guards] only command Ask/troubleshoot, a drop question, the COS chat Ask and a message Reply (where a person chooses) start Today Work runs")
prep_button = body(today, "    func todayPrepButtons(", "\n    @ViewBuilder\n    func todayMeetingsPanel(")
need('openMeetingPrep(title: event.title, startsAt:' in prep_button and "startRun(" not in prep_button,
     "[cost guards] Prep me opens a draft without spending a question")
prep_store = strip((root / "Sources/MeetingPrepStore.swift").read_text())
prep_send = prep_store[prep_store.index("    func send() async {"):]
need(in_order(prep_send, "guard canSend, supported, pending == nil", "flow.beginSend()", "guard persist()", 'request("run"'),
     "[cost guards] explicit Prep Send gates capability and pending work, freezes one send and journals before admission")
need("if let refusal = today.runRefusal(" in body(today, "    func commandTroubleshoot(", "\n    func commandStartRun("), "[cost guards] troubleshoot asks the guard before Doctor spends a question")
refusal = body(store, "    func runRefusal(", "\n    @Published var stopping")
need("guardrail.account(" not in refusal and "handoff.submit(" not in refusal and "TodayRunGuard(defaults: .standard).admission(" in refusal and "TodayRunGuard.preflight(" in refusal,
     "[cost guards] the check before Doctor is read only: it records nothing and starts nothing")
need("static let dailyCap = 20" in models and "static let breakerFailures = 3" in models and "static let breakerPause: TimeInterval = 15 * 60" in models,
     "[cost guards] 20 a day, 3 failures, 15 minutes")
ask = body(today, "    func todaySubmitAsk(", "\n    func todayNeedsPanel(")
need("model.captureTask(" in ask and "!today.captureBusy" in ask and "startRun(" not in ask and "file:" not in ask,
     "[cost guards] Option Return and the File row file to the Work inbox, once, and the raw words never start a run")

# Capability gating (D4, 1b): glasses questions only on a server that advertises the route.
need("input.jobs = today.jobsSupported == true ? today.jobs : nil" in today, "[capability] no capability, no question rows")
need('details["activeQueryJobs"] = Self.activityTodayJobsSupported(' in helper and 'features?["activeQueryJobs"] as? Bool == true' in helper,
     "[capability] detected by the advertised feature, never by a status code")
need('if let health, health.status == 200 {' in helper, "[capability] only a 200 health answers the probe")

# Reduce Motion: the pulse is still, and follows the setting live.
pulse = body(today, "struct TodayPulse: View {", "\n}\n")
need("@Environment(\\.accessibilityReduceMotion)" in pulse and ".onChange(of: reduceMotion)" in pulse and "animate(!reduceMotion)" in pulse,
     "[reduce motion] no pulse under Reduce Motion, followed live")
# 0.5.402 (the lead's 7 px condition): the rows keep the working pulse; only the rail carries the molecule.
need("if row.working { TodayPulse() }" in today and "COSMoleculeStatusMark()" not in today, "[reduce motion] only working rows pulse; the molecule is the rail's alone")
# 0.5.402, the lead's ruling 09:10 (parity with the web): the rail mark plays whenever its window is visible, so no app-active
# or scene-phase fact reaches it, from the window or inside the mark.
core_src = strip((root / "Sources/COSMoleculeCore.swift").read_text()); mark_src = strip((root / "Sources/COSMoleculeMark.swift").read_text())
need("scenePhase" not in win and "isApplicationActive" not in win and "isApplicationActive" not in core_src and "scenePhase" not in mark_src
     and "isVisible: today.windowVisible," in win, "[molecule parity] no app-active gate on the rail mark; the window's visibility decides")

# Rail on every tab (D1), with ⌘0 Today, ⌘1 to ⌘9 tabs, ⌘K the Ask box, Settings in both rails.
frame = body(today, "    var todayFrameView: some View {", "\n    func todayResetExpansions()")
need("todayRail(mode: mode, frame: frame, now: timeline.date)" in frame and "activityContent(today: frame" in frame, "[rail] the rail sits beside every tab's content")
cmdk = frame[frame.index('Button("") { toggleCommandCenter() }'):frame.index('.keyboardShortcut("k", modifiers: .command)')]
need('.keyboardShortcut("k", modifiers: .command)' in frame and cmdk.strip() == 'Button("") { toggleCommandCenter() }', "[keyboard] ⌘K opens the command center from any tab")
toggle = body(today, "    func toggleCommandCenter() {", "\n    func commandSectionChanged() {") + body(today, "    func openCommandCenter() {", "\n    func closeCommandCenter() {")
need("goHome" not in cmdk and "goHome" not in toggle and "select(" not in toggle and "section =" not in toggle, "[keyboard] ⌘K never navigates: it stays on the tab it was pressed on")
need(".onAppear { todayResetExpansions() }" in frame and "todayResetExpansions()" in frame, "[reset] a reopened window or a new day starts folded")
rail_item = body(today, "    func todayRailItem(", "\n    func todayHomeView(")
need("if index <= 9 { button.keyboardShortcut(KeyEquivalent(Character(String(index))), modifiers: .command) } else { button }" in rail_item,
     "[keyboard] ⌘0 Today, then ⌘1 to ⌘9; never a two-character key")
need(".accessibilityLabel(label)" in rail_item and ".help(label)" in rail_item, "[voiceover] rail items carry their story")
need('Image(systemName: "gearshape")' in body(today, "    func todayRail(", "\n    func todayServerLine("), "[settings] Settings in the icon rail too")
need(".accessibilityLabel(row.voiceLabel)" in today, "[voiceover] Running rows read their platform, title, state and Open")
needs_panel = body(today, "    func todayNeedsPanel(", "\n    func todayRetryLine(")
need("let rows = folded.now" in needs_panel, "[keyboard] ⌘] walks the rows shown, never the folded ones")
retry = body(today, "    func todayRetryLine(", "\n    func todayNeedRow(")
need("guard !todayRetrying else { return }" in retry and ".disabled(todayRetrying)" in retry, "[retry] one retry at a time")

# Work's Sort reads the same split (D2), only with Today on, and keeps Undo.
need("let split = todayHome ? TodayHome.intakeSplit(items: model.workIntake.items, tasks: model.workTasks, now: Date(), dismissed: model.workIntakeDismissedIDs) : TodayHome.IntakeSplit()" in work
     and "todayHome ? Self.only(model.workIntake, split.older" in work, "[split] Work's Sort holds only older suggestions with Today on, and reads nothing new with it off")
need("if todayHome, model.workUndoBatch != nil {" in work, "[undo] Undo last decision stays with Today on")

# Helper on disk (item 18): the switch-off path writes nothing new.
need('"sessions": sessions.map { $0.filter { $0.key != "waitingQuestion" && $0.key != "waitingQuestionCount" } },' in helper,
     "[disk] the session cache never holds a question's words")

# Settings (both open questions as settings).
# 0.5.387 (lane D2): the evening fold's switch is "Fold evenings and weekends", so only COS reaching out's setting is called Quiet hours.
for key, label in (("TodayHome.enabledKey", "Today home"), ("TodayHome.quietHoursKey", "Fold evenings and weekends"), ("TodayHome.workRunsKey", "Work runs from Today")):
    need(key in views and f'Toggle("{label}"' in views, f"[settings] {label}")

# 0.5.361 wording (Miles, 2026-10-31: ⌘K said "Nothing is waiting on you" where Today said "Six things need you"): the headline and ⌘K read the
# same quiet-hours fold, in the same words. The fold itself is TodayHome.fold, executed in ActivityTodayChecks; this pins who reads it.
core_text = strip((root / "Sources/SetupAssistant.swift").read_text())
brief_counts = body(today, "    func todayBriefCounts(", "\n    func todayHomeView(")
need("let tomorrow = TodayHome.fold(frame.needs, quiet: TodayHome.isQuiet(now: now, enabled: TodayHome.quietHoursOn(.standard))).tomorrow" in brief_counts
     and "counts.folded = tomorrow.count" in brief_counts and "counts.foldedWork = tomorrow.filter { $0.kind == .work }.count" in brief_counts
     and "TodayHeadlineText(text: TodaySummary.headline(todayBriefCounts(frame, now: now), summary: todaySummaryShown(frame))" in today and "TodaySummary.headline(frame.counts" not in today,
     "[wording] Today's headline reads the quiet-hours fold, so it agrees with the ⌘K panel")
need("quiet: TodayHome.isQuiet(now: now, enabled: TodayHome.quietHoursOn(.standard)))" in body(today, "    func commandInputs(", "\n    func commandResultInputs()")
     and "inputs.foldedCount = commandFixture?.foldedCount ?? folded.tomorrow.count" in today, "[wording] ⌘K counts what the same fold moved to tomorrow")
need("c.needs - c.folded" in logic and "things can wait until tomorrow" in logic and "things can wait until tomorrow" in core_text and "Nothing urgent right now." in core_text,
     "[wording] the headline and ⌘K say the folded count in the same words")
need("var folded = 0" in body(logic, "    struct Counts: Equatable {", "    static let agentPlatforms"), "[wording] the fold count is part of the counts the brief reads")
# The rail and the Needs you header read the same fold (QA 0.5.361, U4: the rail said "6 need you" over a headline that said they can wait).
rail_fn = body(today, "    func todayRail(", "\n    func todayRailItem(")
panel_fn = body(today, "    func todayNeedsPanel(", "\n    func todayRetryLine(")
need("let railCounts = todayBriefCounts(frame, now: now)" in rail_fn and "TodayHome.story(item.key, railCounts, now: now)" in rail_fn
     and "TodayHome.story(item.key, frame.counts" not in today, "[rail] the rail reads the quiet-hours fold the headline reads")
need('if line == .rows, !folded.now.isEmpty { Text("\\(folded.now.count)")' in panel_fn and 'Text("\\(frame.needs.count)")' not in panel_fn,
     "[header] the Needs you header counts the rows it lists, not the ones the fold moved to tomorrow")
# The list refreshes when ⌘K opens (not forced), and the tick is unchanged: one refresh in each place.
need(body(today, "    func openCommandCenter() {", "\n    func closeCommandCenter() {").count("loadClaudeSessions()") == 1
     and "force: true" not in body(today, "    func openCommandCenter() {", "\n    func closeCommandCenter() {"), "[command center] the session list refreshes when ⌘K opens, not forced")
need(win.count("if !model.petEnabled { await model.loadClaudeSessions() }") == 1, "[pet off] the tick is unchanged: the one refresh the pet-off home had")
# One list from the loaded sessions and the live rows (the pet-on home had only the live ones): bounded, merged by the engine's sameSession.
need("SetupAssistant.Center.merged(live: newest(todaySessions()).map(item), listed: model.petEnabled ? newest(model.claudeSessions).map(item) : [])" in today
     and "static let commandSessionLimit = 80\n" in today, "[command center] the panel's sessions are the live rows and the loaded list, merged and bounded")

# 0.5.384: Next up reads /api/calendar/today (five rows, "+N more today" opens Meetings, "Calendar as of"), falling back to
# welcome-context's one event; and "Ask about this" under the summary goes into the COS chat's Ask with its context block.
next_fn = body(today, "    func todayNextUp(", "\n    func todayLaterRow(")
need("TodayHome.nextUp(calendar: today.calendarToday, single: frame.counts.nextEvent, now: now)" in next_fn
     and "ForEach(Array(next.events.dropFirst().enumerated())" in next_fn and "todayPrepButtons(event," in next_fn,
     "[next up] Next up draws TodayHome.nextUp: the first row keeps Prep me, the rest are later rows")
need(in_order(next_fn, "if let more = next.moreLine", "Button(more) { select(.meetings) }"), "[next up] +N more today opens Meetings")
need("TodayHome.calendarAsOf(asOf)" in next_fn, "[next up] a stale calendar says Calendar as of")
need('let today = get("/api/calendar/today", timeout: 12)' in helper
     and 'details["calendarToday"] = today?.status == 200 ? Self.activityTodayCalendarToday(today?.body) : missing(today)' in helper,
     "[next up] the helper reads /api/calendar/today with the calendar tick, a non-200 is missing")
need("calendarToday = TodayHome.CalendarToday(response.details[\"calendarToday\"])" in today
     and "nextEvent = nil; calendarToday = nil" in today, "[next up] the store keeps the list, and a failed tick clears it")
need(in_order(body(today, "    func todayHomeView(", "\n    func todaySummaryShown("), "todaySummaryLine(frame, now: now)", "todayAskAboutField(frame)"),
     "[ask about] the field sits under the summary line")
action = body(today, "    @ViewBuilder func todayBriefAction(", "\n    func todaySummaryLine(")
need(in_order(action, "frame.counts.sessionsKnown", "todaySummaryShown(frame) != nil", "filter(TodayHome.isWorking)",
              "working.count == 1", "session.discussionSummary", 'Link("Open HTML preview"', "todayOpen(.inSessions(session.id))",
              "working.count > 1", 'Menu("View active sessions")', "ForEach(working)"),
     "[brief action] the live session count chooses the HTML preview, session detail or active-session picker")
ask_fn = body(today, "    func todayAskAboutField(", "\n    func todaySendAskAbout(")
need("TodayAskAbout.available(summaryShown: todaySummaryShown(frame) != nil, reachable: frame.reachable," in ask_fn
     and "chatAvailable: model.status.dropIt.available, workRunsOn: TodayHome.workRunsOn(.standard)" in ask_fn
     and "preview: isolatedWorkPreview" in ask_fn and "TextField(TodayAskAbout.placeholder" in ask_fn,
     "[ask about] the field shows only when TodayAskAbout.available says so")
send_fn = body(today, "    func todaySendAskAbout(", "\n    func todaySummaryBody(")
need(in_order(send_fn, "TodayAskAbout.prompt(typed: todayAskAboutDraft, summary: shown.text, summaryAt: shown.at,",
              "shown.sessions ?? (todaySummaryBody(now: now)", "select(.messages)", "openDropItChat()", "await store.ask(prompt, files: [])", 'todayAskAboutDraft = ""'),
     "[ask about] Send opens the COS chat and runs its Ask with the context, then clears")

# 0.5.385: Prep on every Next up row. The rules (holds, availability, one panel, the draft across a refresh, the seed)
# execute in ActivityTodayChecks and MeetingPrepStoreChecks; these pin the view and store wiring.
prep_store = strip((root / "Sources/MeetingPrepStore.swift").read_text())
need("let prepOn = TodayPrep.available(reachable: frame.reachable, chatAvailable: model.status.dropIt.available," in next_fn
     and "workRunsOn: TodayHome.workRunsOn(.standard), preview: isolatedWorkPreview)" in next_fn,
     "[prep wiring] Next up gates Prep on TodayPrep.available (server, COS chat, Ask, never a preview)")
need("todayLaterRow(later, prepOn: prepOn)" in next_fn and "todayPrepButtons(event, target: target, admission: admission, prepOn: prepOn)" in next_fn
     and "if TodayPrep.offered(event, available: prepOn), todayPrep.open == TodayPrep.key(event) { todayPrepPanel(event, bottom: 12) }" in next_fn,
     "[prep wiring] every row gets Prep, and the first row's panel opens under it")
later_fn = body(today, "    func todayLaterRow(", "\n    func todayEventWords(")
need(in_order(later_fn, "let offered = TodayPrep.offered(event, available: prepOn)", "if offered {", 'Button("Prep") { todayPrep.toggle(key) }',
              "if offered, todayPrep.open == key { todayPrepPanel(event, bottom: 7) }"),
     "[prep wiring] a later row shows Prep only when offered, and its panel under it")
buttons_fn = body(today, "    func todayPrepButtons(", "\n    func todayPrepPanel(")
need(in_order(buttons_fn, "if !TodayPrep.isHold(event) {", 'Button("Prep me")', 'Button("Open meeting")',
              "if TodayPrep.offered(event, available: prepOn) {", 'Button("Add context") { todayPrep.toggle(TodayPrep.key(event)) }'),
     "[prep wiring] the first row: Prep me (never on a hold), Open meeting, then Add context")
panel_fn = body(today, "    func todayPrepPanel(", "\n    func todayPrepAddFiles(")
need(all(p in panel_fn for p in ("TextEditor(text: Binding(get: { todayPrep.draft(key).text }, set: { todayPrep.setText(key, $0) }))",
                                  "Text(TodayPrep.placeholder)", '{ Label("Add files", systemImage: "paperclip").frame(minHeight: 32) }', 'Button { todayPrep.cancel(key) } label: { Text("Cancel").frame(minHeight: 32) }',
                                  'Button("Start prep") { todayStartPrep(event) }', ".onKeyPress(.escape) { todayPrep.close(); return .handled }")),
     "[prep wiring] the panel: context, Add files, Cancel, Start prep; Escape closes it")
need(".padding(.bottom, bottom)\n" in panel_fn and ".padding(.top" not in panel_fn and "Rectangle()" not in panel_fn,
     "[prep layout] the row and its panel are one block: no rule inside it, and the space under it is the row's own")
need("if section == nil, todayPrep.open != nil { todayPrep.close(); return true }" in win,
     "[prep wiring] the window's Escape closes an open Prep panel first")
files_fn = body(today, "    func todayPrepAddFiles(", "\n    func todayStartPrep(")
need("NSOpenPanel()" in files_fn and "todayPrep.add(key, files: panel.urls)" in files_fn, "[prep wiring] Add files is an open panel into this meeting's draft")
start_fn = body(today, "    func todayStartPrep(", "\n    @ViewBuilder\n    func todayMeetingsPanel(")
need(in_order(start_fn, "let draftID = MeetingPrepStore.clientDraftID(for: TodayPrep.draftKey(event))", "let seed = TodayPrep.seed(event, draft: todayPrep.draft(key))",
              "if model.meetingPrep.isOpen, model.meetingPrep.openKey == draftID {", "await prep.carryOpen(seed, launch: draftID)",
              "guard !model.meetingPrep.isOpen else {", "MeetingPrepStore.Launch(id: draftID, title: event.title, startsAt: TodayPrep.startsAt(event), seed: seed)", "select(.messages)",
              "guard section == .messages else { return }", "openDropItChat()", "model.meetingPrep.launch = launch", "todayPrep.started(key, launch: launch.id)"),
     "[prep wiring] Start prep opens Messages, then the COS chat, then this meeting's Prep with the seed")
need("openMeetingPrep(title: event.title, startsAt: TodayPrep.startsAt(event),\n                                    draftID: MeetingPrepStore.clientDraftID(for: TodayPrep.draftKey(event)))" in buttons_fn,
     "[draft reuse] Prep me and Start prep open the meeting's one draft")
need(".onReceive(model.meetingPrep.$carriedLaunch) { launch in if let launch { todayPrep.carried(launch: launch) } }" in win,
     "[prep wiring] the draft leaves only once the composer took it")
need("if let seed = requested.seed, activeKey == key { await carry(seed, key: key, launch: requested.id) }" in prep_store,
     "[prep wiring] only the call that opened the launch carries its seed")
carry_fn = body(prep_store, "    private func carry(", "\n    static let carryHeld")
need(in_order(carry_fn, "let words = supported ? TodayPrep.mergeSteer(text, seed.context, limit: 4000) : seed.askWords", "uploads.attach(seed.files.map", "carriedLaunch = launchID",
              "guard uploads.line == nil, uploads.attachments.count == before + seed.files.count, pending == nil else", "await saveUploadedFiles()", "await send(); return",
              "if await sendPlainAsk() { _ = close() }"),
     "[prep wiring] the composer takes the context and files, saves the files, then sends once")
need('if let hold = row["hold"] as? Bool { kept["hold"] = hold }' in helper and 'if let hold = event["hold"] as? Bool { next["hold"] = hold }' in helper,
     "[prep wiring] the helper keeps the server's hold mark")

# Copy rules: no em dash, arrows or attribution in Today's words; no eyebrow, no vanity totals.
literals = re.findall(r'"((?:[^"\\]|\\.)*)"', today + "\n" + logic)
for bad, label in (("—", "em dash"), ("→", "arrow"), ("You said", "attribution"), ("known", "vanity total"), ("this week", "vanity total")):
    need(not any(bad in l for l in literals), f"[copy] no {label} in Today's words")
need("Your COS" not in "".join(literals), "[copy] no 'Your COS' section label")

# ── 0.5.402 the look (Miles 2026-11-16 23:39; lead R3 and R4). Amber is the default with a switch back to Espresso. Espresso
# is exactly 0.5.401's palette; Amber's web-token values are Control Web's amber.css (server 7.0.53, both blocks); the choice
# stays on this Mac (no network, no log, no count).
ESPRESSO_TODAY = {  # 0.5.401's TodayInk pairs, light then dark (read from 2b9f95f)
    "page": ("hex(0xf5f0e6)", "hex(0x17120e)"),
    "rail": ("hex(0xefe8db)", "hex(0x1c1611)"),
    "railBorder": ("hex(0xe0d5c0)", "hex(0x2e251d)"),
    "railHover": ("hex(0xe8e0d1)", "hex(0x261e17)"),
    "railActive": ("hex(0xffffff)", "hex(0x2a2119)"),
    "ink": ("hex(0x1f1712)", "hex(0xefe7dc)"),
    "sub": ("hex(0x66635e)", "hex(0xb3a796)"),
    "grey": ("hex(0x5c5a55)", "hex(0xa39887)"),
    "hot": ("hex(0x8a4b1c)", "hex(0xe8a46c)"),
    "panel": ("hex(0xffffff)", "hex(0x221b15)"),
    "panelBorder": ("hex(0xe3d9c6)", "hex(0x3a2f25)"),
    "rowBorder": ("hex(0xefe7d8)", "hex(0x2e251d)"),
    "qopen": ("hex(0xfbf7ef)", "hex(0x2a2119)"),
    "accent": ("hex(0x89662d)", "hex(0xd9b06a)"),
    "onAccent": ("hex(0xffffff)", "hex(0x17120e)"),
    "btnBorder": ("hex(0xa08a66)", "hex(0x7a6650)"),
    "btnBg": ("hex(0xffffff)", "hex(0x221b15)"),
    "runBg": ("hex(0x2b211a)", "hex(0x2f241b)"),
    "runBorder": ("hex(0x2b211a)", "hex(0x7a6650)"),
    "runTitle": ("hex(0xf2ebe0)", "hex(0xf2ebe0)"),
    "runSub": ("hex(0xbbae9a)", "hex(0xc4b6a1)"),
    "runOpen": ("hex(0xe2c58f)", "hex(0xe6c78f)"),
    "runCount": ("hex(0xc9a86e)", "hex(0xe6c78f)"),
    "runLine": ("hex(0xc9a86e, 0.20)", "hex(0xe6c78f, 0.18)"),
    "ok": ("hex(0x1f6b3d)", "hex(0x6ccf8f)"),
    "suggBg": ("hex(0xfbf7ef)", "hex(0x1f1813)"),
    "suggBorder": ("hex(0x9c8460)", "hex(0x7a6650)"),
    "suggSrc": ("hex(0x4e4a44)", "hex(0xc4b6a1)"),
    "suggLine": ("hex(0xe6dccb)", "hex(0x3a2f25)"),
    "cardBg": ("hex(0xfffdf9)", "hex(0x1f1813)"),
    "cardFade": ("hex(0xffffff)", "hex(0x221b15)"),
    "cardFadeA": ("hex(0xffffff, 0.55)", "hex(0x221b15, 0.6)"),
    "cardFadeB": ("hex(0xffffff, 0)", "hex(0x221b15, 0)"),
    "dot": ("hex(0x89662d, 0.26)", "hex(0xd9b06a, 0.20)"),
    "cardFoot": ("hex(0x57534d)", "hex(0xb3a796)"),
    "hotBorder": ("hex(0xe7c9a5)", "hex(0x6b4a2e)"),
    "kbdBorder": ("hex(0xd8ccb6)", "hex(0x4a3d30)"),
    "hubAdvancedBg": ("hex(0xfbf7ef)", "hex(0x1c1611)"),
}
AMBER_WEB = {  # amber.css: html[data-look='amber'][data-theme='light'] / [data-theme='dark']
    "page": ("hex(0xf5f0e6)", "hex(0x1a0f09)"), "rail": ("hex(0xefe8db)", "hex(0x150b06)"), "railBorder": ("hex(0xe0d5c0)", "hex(0x2a1a10)"),
    "railActive": ("hex(0xffffff)", "hex(0xf29a45, 0.14)"), "ink": ("hex(0x1f1712)", "hex(0xf6e7d6)"), "sub": ("hex(0x66635e)", "hex(0xc0a189)"),
    "grey": ("hex(0x5c5a55)", "hex(0xf6e7d6, 0.62)"), "hot": ("hex(0x8a3a10)", "hex(0xf6b46e)"), "panel": ("hex(0xffffff)", "hex(0x22140c)"),
    "panelBorder": ("hex(0xe3d9c6)", "hex(0x3a2416)"), "rowBorder": ("hex(0xefe7d8)", "hex(0x2c1a0f)"), "qopen": ("hex(0xfbf7ef)", "hex(0x28170d)"),
    "accent": ("hex(0xa8481a)", "hex(0xf29a45)"), "onAccent": ("hex(0xffffff)", "hex(0x2a1206)"), "btnBorder": ("hex(0xa87c62)", "hex(0x8a6244)"),
    "btnBg": ("hex(0xffffff)", "hex(0x22140c)"), "runBg": ("hex(0x22140c)", "hex(0x22140c)"), "runBorder": ("hex(0x22140c)", "hex(0x5a3620)"),
    "runTitle": ("hex(0xf6e7d6)", "hex(0xf6e7d6)"), "runSub": ("hex(0xc0a189)", "hex(0xc0a189)"), "runOpen": ("hex(0xf6b46e)", "hex(0xf6b46e)"),
    "runCount": ("hex(0xf29a45)", "hex(0xf29a45)"), "runLine": ("hex(0xffbe8c, 0.13)", "hex(0xffbe8c, 0.1)"), "ok": ("hex(0x1f6b3d)", "hex(0x6ccf8f)"),
    "kbdBorder": ("hex(0xd8ccb6)", "hex(0x4a2e1c)"),
}
look_lines = {m.group(1): (m.group(2), m.group(3), m.group(4), m.group(5)) for m in re.finditer(
    r"    static let (\w+) = look\(amber: \((hex\([^)]*\)), (hex\([^)]*\))\), espresso: \((hex\([^)]*\)), (hex\([^)]*\))\)\)", today)}
need("pair(" not in today[:today.index("    static let pulse")].split("private static func look(")[1], "[look] every TodayInk palette colour chooses by look")
need(set(ESPRESSO_TODAY) <= set(look_lines), f"[espresso] every 0.5.401 TodayInk colour is still there ({sorted(set(ESPRESSO_TODAY) - set(look_lines))})")
for name, (light, dark) in ESPRESSO_TODAY.items():
    got = look_lines.get(name, ("", "", "", ""))
    norm = lambda v: v.replace("0.20)", "0.2)").replace("0.10)", "0.1)")
    need((norm(got[2]), norm(got[3])) == (norm(light), norm(dark)), f"[espresso] {name} is exactly 0.5.401's pair")
for name, (light, dark) in AMBER_WEB.items():
    got = look_lines.get(name, ("", "", "", ""))
    need((got[0], got[1]) == (light, dark), f"[amber] {name} is amber.css's value")
need(look_lines.get("mark", ("",) * 4)[:2] == ("hex(0xc06230)", "hex(0xd3773d)"), "[amber] the rail mark takes F1's final mark colours")
views = (root / "Sources/Views.swift").read_text()
look_enum = views[views.index("enum COSLook: String, CaseIterable, Sendable {"):views.index("/// A palette colour: Amber's light and dark values")]
need('static let defaultsKey = "cos.look"' in look_enum and "raw == COSLook.espresso.rawValue ? .espresso : .amber" in look_enum,
     "[default] the look is kept under cos.look, and anything but espresso is Amber")
need("UserDefaults.standard.set(look.rawValue, forKey: defaultsKey)" in look_enum, "[stored] a choice is stored explicitly, so a later default never overrides it")
need(not re.search(r"URLSession|URLRequest|Logger|os_log|print\(|NSLog|telemetry|count", look_enum),
     "[privacy] the look never leaves the Mac: no network, no log line, no counter")
brand = (root / "Sources/COSBrand.swift").read_text()
need(brand.count("COSPalette.onGold") == 6 and "COSPalette.gold.opacity(configuration.isPressed ? 0.8 : 1)" in brand,
     "[contrast] the six gold-filled controls write in onGold, never the fixed ink")
need("static let onGold" in views and "espresso: (NSColor(red: 0.12, green: 0.09, blue: 0.07, alpha: 1)" in views,
     "[espresso] onGold is the old fixed ink in Espresso")
pet = (root / "Sources/SessionPet.swift").read_text()
need("COSPalette.gold" not in pet.replace("COSPalette.espressoGold", ""), "[pets] the session pet keeps the fixed espresso gold")
usage = (root / "Sources/SessionUsageView.swift").read_text()
need("@AppStorage(COSLook.appliedKey) private var cosLookRaw" in usage and "let amberLight = COSLook.parse(cosLookRaw) == .amber && colorScheme == .light" in usage
     and re.search(r"COSPalette\.gold\.opacity\(amberLight \? min\(0\.\d+, 0\.12 \+ 0\.82 \* level\) : 0\.12 \+ 0\.82 \* level\)", usage)
     and ".foregroundStyle(amberLight ? COSPalette.ink : (colorScheme == .light || level > 0.65 ? COSPalette.onGold : Color.primary))" in usage,
     "[contrast] the usage calendar in Amber light keeps ink and caps the fill (the cap is held to 4.5:1 below); Espresso and Amber dark as before")
# The calendar's strongest Amber light cell, computed (lead 2026-11-17 06:54): gold at the cap over the page, ink on top, 4.5:1 or
# better. Every value is read from the source, so a changed cap, gold, ink or page re-runs the sum.
def _hex(h): return [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
def _lum(c):
    c = [v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in c]
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
cap_m = re.search(r"amberLight \? min\((0\.\d+), 0\.12 \+ 0\.82 \* level\)", usage)
gold_m = re.search(r"static let gold = Color\(nsColor: COSLook\.color\(amber: \(COSLook\.hex\(0x([0-9a-f]{6})\)", views)
page_m = re.search(r"static let panelNS = lookNSColor\([^\n]*\n\s*amber: COSLook\.hex\(0x([0-9a-f]{6})\)", views)
ink_m = re.search(r"static let ink = Color\(red: ([\d.]+), green: ([\d.]+), blue: ([\d.]+)\)", views)
need(all((cap_m, gold_m, page_m, ink_m)), "[contrast] the calendar cap, Amber gold, Amber page and ink are readable")
if all((cap_m, gold_m, page_m, ink_m)):
    a, gold, page, ink = float(cap_m.group(1)), _hex(gold_m.group(1)), _hex(page_m.group(1)), [float(x) for x in ink_m.groups()]
    cell = [a * g + (1 - a) * b for g, b in zip(gold, page)]
    hi, lo = sorted((_lum(cell), _lum(ink)), reverse=True)
    ratio = (hi + 0.05) / (lo + 0.05)
    need(ratio >= 4.5, f"[contrast] ink on the strongest Amber light calendar cell (#{gold_m.group(1)} at {a} over #{page_m.group(1)}) is {ratio:.2f}:1, under 4.5:1")
need(".tint(COSPalette.gold)\n            .modifier(COSLookRebuild())" in brand and "@AppStorage(COSLook.appliedKey) private var appliedRaw" in brand
     and "content.id(COSLook.parse(appliedRaw))" in brand, "[repaint] every themed window takes the look as its identity, so a switch redraws it")
need("window.appearance" not in views[views.index("@MainActor static func refreshOpenWindows() {"):views.index("/// A palette colour: Amber's light")],
     "[repaint] the refresh never touches a window's appearance")
need(not re.search(r"COSLook\.current", usage), "[repaint] the usage calendar reads the observed look, never COSLook.current in its body")
need(views.count('hubRow("HUB-LK")') == 1 and 'COSDropdown(hubLabel("HUB-LK"), selection: Binding(get: { COSLook.parse(cosLookRaw) }, set: { COSLook.set($0) }),' in views
     and "COSLookHelperLine(chosenRaw: cosLookRaw, trailing: true).frame(width: 200, alignment: .trailing)" in views,
     "[settings] one hub Look row: the tap saves the choice and the line under it says it applies when he leaves Settings")
classic_look = views[views.index('Toggle("Work runs from Today", isOn: $todayWorkRuns)'):views.index("MeetingSuggestSettings(store: MeetingDetectorStore.shared")]
need("if hub != nil {" in classic_look and "COSLookHelperLine(chosenRaw: cosLookRaw)" in classic_look
     and 'COSDropdown("Look", selection: Binding(get: { COSLook.parse(cosLookRaw) }, set: { COSLook.set($0) }),' in classic_look,
     "[settings] classic Settings in Activity has the same Look row: saved at the tap, the same line, drawn when he leaves Settings")
look_line = views[views.index("struct COSLookHelperLine: View {"):views.index("enum COSLook: String, CaseIterable, Sendable {")]
need("ForEach(COSLook.helperLines, id: \\.self) { Text($0).hidden() }" in look_line and ".fixedSize(horizontal: false, vertical: true)" in look_line
     and ".lineLimit(nil)" in look_line,
     "[row height] the Look line is always drawn at its tallest wording's height, so the tap moves nothing below it")
app_init = (root / "Sources/COSControlApp.swift").read_text()
app_init = app_init[app_init.index("    init() {"):app_init.index("let model = ControllerModel()")]
need("_ = COSLook.current" in app_init, "[option B] the app applies a waiting look at launch, before any view exists (never inside a view update)")
look_set = look_enum[look_enum.index("    static func set(_ look: COSLook) {"):look_enum.index("    @MainActor static func applyChosen() {")]
need("appliedKey" not in look_set and "refreshOpenWindows" not in look_set,
     "[option B] the tap never writes the drawn look or redraws a window, so nothing in Settings is rebuilt by it")
need('static let appliedKey = "cos.look.applied"' in look_enum and "private static let applyAtLaunch: Void" in look_enum
     and "static var current: COSLook { _ = applyAtLaunch; return parse(UserDefaults.standard.string(forKey: appliedKey)) }" in look_enum,
     "[option B] the windows draw the applied look, set from the choice once per launch")
aw = (root / "Sources/ActivityWindow.swift").read_text()
settings_panel = aw[aw.index("                if showingSettings {"):aw.index("                } else if section == .sessions && (isolatedWorkPreview || showingLinkedSession) {")]
need(settings_panel.count(".onDisappear { COSLook.applyChosen() }") == 1 and "hub: settingsHubHost" in settings_panel,
     "[option B] the Settings panel applies the chosen look when it is unmounted (every way out of Settings)")

if fails:
    for f in fails:
        print("Activity Today pin: " + f)
    sys.exit(1)
print("COS Control: Activity Today wiring pinned: polling rule, Work's own resolve one at a time, Dismiss and its Undo, read-only questions, cost guards, capability gating, Reduce Motion, rail and keyboard, VoiceOver, the shared Sort split, settings and copy")
