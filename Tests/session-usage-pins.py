#!/usr/bin/env python3
"""Usage and Update Server wiring that the Usage checks and the helper fixture cannot see. Each pin carries the edit that
breaks it, and this script proves each one fails on that edit (on the text in memory; nothing is written).
Run by Tests/run-session-usage.sh. Prints "usage wiring pins: N passed, N proved". Usage: session-usage-pins.py <root>"""
import pathlib, sys

root = pathlib.Path(sys.argv[1])
VIEW, CORE, ACTIVITY, HELPER = "Sources/SessionUsageView.swift", "Sources/SessionUsageCore.swift", "Sources/ActivityWindow.swift", "HelperSources/main.swift"
CONNECT, CONTROLLER, HUB = "Sources/ProviderConnectModel.swift", "Sources/ControllerModel.swift", "Sources/SettingsHubViews.swift"


def code(text):
    """The source without its // comments, so a pin cannot be satisfied (or broken) by a sentence about the code. A // inside
    a string, such as a URL, stays. Whole-line comments go; a trailing comment is cut and the line trimmed."""
    out = []
    for line in text.split("\n"):
        quoted, escaped, cut = False, False, None
        for i, ch in enumerate(line):
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                quoted = not quoted
            elif not quoted and line.startswith("//", i):
                cut = i
                break
        if cut is None:
            out.append(line)
        elif line[:cut].strip():
            out.append(line[:cut].rstrip())
    return "\n".join(out)


texts = {name: code((root / name).read_text(encoding="utf-8")) for name in (VIEW, CORE, ACTIVITY, HELPER, CONNECT, CONTROLLER, HUB)}
CLIENT, COLLECTOR = "Sources/HelperClient.swift", "HelperSources/SessionUsageCollector.swift"
for extra in (CLIENT, COLLECTOR):
    texts[extra] = code((root / extra).read_text(encoding="utf-8"))


def once(text, needle):
    return text.count(needle) == 1


def before(text, first, second):
    return once(text, first) and second in text and text.index(first) < text.index(second)


def between(text, start, end):
    return text[text.index(start):text.index(end, text.index(start))]


INSTALL_GUARD = "try requireLatestMovesForward(requested: requestedVersion, resolved: release.version)"
ADOPT_GUARD = "try requireLatestMovesForward(requested: requestedVersion, resolved: resolveVersion(requestedVersion).version)"
HEADER = "await model.sessionUsage.refresh(importNew: model.sessionUsage.enabled, cursorNow: true)"
INSTALL_COMMAND = 'static let cursorInstallCommand = "curl https://cursor.com/install -fsS | bash"'
PLAN_REFRESH_BLOCK = ("refresh: { Task {\n                    if sessionsPane == .cost { await CosCostStore.shared.refresh(importSessions: model.sessionUsage.enabled) }\n"
                      "                    else if showingSessionUsage {\n                        Task { await PlanRulerStore.shared.load(refresh: true) }\n")
PLAN_REFRESH_BLOCK_MOVED = ("refresh: { Task {\n                    Task { await PlanRulerStore.shared.load(refresh: true) }\n"
                            "                    if sessionsPane == .cost { await CosCostStore.shared.refresh(importSessions: model.sessionUsage.enabled) }\n"
                            "                    else if showingSessionUsage {\n")
# (name, check over the texts, the file its mutation edits, old, new)
PINS = [
    ("plan chips and both rulers share the plan-only provider colour",
     lambda t: once(t[VIEW], "private static func color(_ provider: String) -> Color { PlanRulerStyle.color(provider) }")
               and once(t[VIEW], 'case "claude", "claude_desktop": return claudeOrange'),
     VIEW, 'case "claude", "claude_desktop": return claudeOrange', 'case "claude": return claudeOrange'),
    ("both Claude rows share one orange, #b45f26 light and #e2925c dark, in Amber and Espresso (the lead 12:1x)",
     lambda t: once(t[VIEW], "amber: (COSLook.hex(0xb45f26), COSLook.hex(0xe2925c)),") and once(t[VIEW], "espresso: (COSLook.hex(0xb45f26), COSLook.hex(0xe2925c))))"),
     VIEW, "espresso: (COSLook.hex(0xb45f26), COSLook.hex(0xe2925c))))", "espresso: (COSLook.hex(0xb86228), COSLook.hex(0xe2925c))))"),
    ("the ruler uses its state fill, not a chart series colour",
     lambda t: once(t[VIEW], "Capsule().fill(PlanRulerStyle.fill(line, color: color)).frame(width: w * used, height: 6)"),
     VIEW, "Capsule().fill(PlanRulerStyle.fill(line, color: color))", "Capsule().fill(color)"),
    ("plan limits retain the native danger fill before the older-reading treatment",
     lambda t: once(t[VIEW], 'if line.state == "limit" { return COSPalette.danger }')
               and t[VIEW].index('if line.state == "limit" { return COSPalette.danger }') < t[VIEW].index('if line.state == "older" && !isClaude(line.provider)'),
     VIEW, 'if line.state == "limit" { return COSPalette.danger }', 'if line.state == "limit" { return color }'),
    ("only older Claude readings fade their provider colour",
     lambda t: once(t[VIEW], 'isClaude(line.provider) && line.state == "older" ? 0.55 : 1')
               and once(t[VIEW], 'return color.opacity(fillOpacity(line))'),
     VIEW, 'isClaude(line.provider) && line.state == "older" ? 0.55 : 1', 'line.state == "older" ? 0.55 : 1'),
    ("the header Refresh imports only while tracking",
     lambda t: once(t[ACTIVITY], HEADER), ACTIVITY, "refresh(importNew: model.sessionUsage.enabled, cursorNow: true)", "refresh(importNew: true, cursorNow: true)"),
    ("every helper call goes through helperArguments",
     lambda t: once(t[VIEW], "SessionUsagePresentation.helperArguments(importNew: importNew, tracking: enabled,") and '"session-usage"' not in t[VIEW],
     VIEW, "let arguments = SessionUsagePresentation.helperArguments(importNew: importNew, tracking: enabled, cursorEnabled: cursorEnabled, cursorNow: cursorNow)",
     'let arguments = importNew ? ["session-usage"] : ["session-usage", "--read-only"]'),
    ("Update Server cannot go backward (install asks before anything is staged)",
     lambda t: before(t[HELPER], INSTALL_GUARD, "let generation = try stageGeneration(version: release.version"), HELPER, INSTALL_GUARD + "\n", "\n"),
    ("Adopt asks before the legacy server stops",
     lambda t: before(between(t[HELPER], "private func adoptLegacy(requestedVersion: String) throws {", "private func adoptLegacyInPlace"), ADOPT_GUARD, "try unloadService()"),
     HELPER, ADOPT_GUARD + "\n", "\n"),
    ("the panel's install and adopt still ask for latest, which the guard covers",
     lambda t: once(t[CONTROLLER], 'static let managedServerInstallVersion = "latest"'), CONTROLLER, 'managedServerInstallVersion = "latest"', 'managedServerInstallVersion = "6.94.2"'),
    ("a paused pass tells the collector it is paused",
     lambda t: "cursorSyncFailed: cursorSyncFailed, readOnly: readOnly)" in t[HELPER], HELPER, "cursorSyncFailed: cursorSyncFailed, readOnly: readOnly)", "cursorSyncFailed: cursorSyncFailed)"),
    ("the Cursor install command matches the provider screen",
     lambda t: once(t[CORE], INSTALL_COMMAND) and 'case .cursor: "curl https://cursor.com/install -fsS | bash"' in t[CONNECT],
     CORE, "curl https://cursor.com/install -fsS | bash", "curl https://example.invalid | bash"),
    ("turning Cursor on while paused only saves the choice",
     lambda t: "cursorEnabled = true\n        guard enabled else { return }\n        readWhileWaiting()" in t[VIEW], VIEW, "cursorEnabled = true\n        guard enabled else { return }\n", "cursorEnabled = true\n"),
    ("pausing part way stops the first read",
     lambda t: once(t[VIEW], "guard enabled else { break }"), VIEW, "                guard enabled else { break }\n", ""),
    ("Resume and the settings menu read at once",
     lambda t: "enabled = true\n        readWhileWaiting()" in t[VIEW] and once(t[VIEW], "if on { store.resume() } else { store.enabled = false }") and once(t[HUB], "if on { store.resume() } else { store.enabled = false }") and once(t[VIEW], 'Button("Resume tracking") { store.resume() }'),
     VIEW, 'Button("Resume tracking") { store.resume() }', 'Button("Resume tracking") { store.enabled = true }'),
    ("the paused bar shows whenever tracking is off",
     lambda t: once(t[VIEW], "if !store.enabled { pausedBar.padding(.top, 12) }"), VIEW, "if !store.enabled { pausedBar.padding(.top, 12) }", ""),
    ("the page's freshness comes from the paused rule",
     lambda t: once(t[VIEW], "P.freshnessLabel(tracking: store.enabled, updatedTime: updatedTime)") and 'Text("Updated' not in t[VIEW],
     VIEW, "P.freshnessLabel(tracking: store.enabled, updatedTime: updatedTime)", "P.freshnessLabel(tracking: true, updatedTime: updatedTime)"),
    ("both pending lines and the empty page follow the paused rule",
     lambda t: t[VIEW].count("P.pendingNotes(tracking: store.enabled,") == 2 and once(t[VIEW], "P.emptyWords(tracking: store.enabled,") and "Totals will grow" not in t[VIEW],
     VIEW, "P.emptyWords(tracking: store.enabled,", "P.emptyWords(tracking: true,"),
    ("the month estimate follows the paused rule",
     lambda t: once(t[VIEW], "P.monthPace(matching, now: Date(), timeZone: reportingZone, tracking: store.enabled)"), VIEW, ", tracking: store.enabled)\n        var list", ")\n        var list"),
    ("the Cursor row and footer use the same words",
     lambda t: once(t[VIEW], "P.cursorWords(on: on, tracking: store.enabled, feed: feed, commandLine: store.cursorCommandLine)")
               and once(t[VIEW], "P.cursorProblem(feed, commandLine: store.cursorCommandLine, tracking: store.enabled)"),
     VIEW, "P.cursorProblem(feed, commandLine: store.cursorCommandLine, tracking: store.enabled)", "feed.message"),
    ("the copy button copies what the file check found",
     lambda t: once(t[VIEW], "path.map(P.cursorSignInCommand) ?? P.cursorInstallCommand") and '"cursor-agent login"' not in t[VIEW],
     VIEW, "path.map(P.cursorSignInCommand) ?? P.cursorInstallCommand", '"cursor-agent login"'),
    ("the chart and its legend share one average",
     lambda t: t[VIEW].count("chartAverage(") == 2 and once(t[VIEW], "P.partialBarsNote(scaleWord: scaleWord, averageDrawn: drawsAverage)") and "periodAverage(" not in t[VIEW],
     VIEW, "P.partialBarsNote(scaleWord: scaleWord, averageDrawn: drawsAverage)", "P.partialBarsNote(scaleWord: scaleWord, averageDrawn: periodKeys.count - partialPeriods.count >= 4)"),
    ("never $0 is decided in Core, not the view",
     lambda t: "pricedEvents > 0" not in t[VIEW].replace("point.pricedEvents > 0 ?", "").replace("row.pricedEvents > 0 &&", "") and once(t[VIEW], "P.dayCounted(summary, measure: measure)") and once(t[VIEW], "P.hasFigure(measure, pricedEvents: $0.pricedEvents)"),
     VIEW, "P.hasFigure(measure, pricedEvents: $0.pricedEvents)", "measure != .cost || $0.pricedEvents > 0"),
    ("Usage's helper runs at utility priority, so a first read from launch yields to the person",
     lambda t: once(t[VIEW], "let result = try await helper.run(arguments, timeout: 45, quality: .utility)") and once(t[CLIENT], "if let quality { process.qualityOfService = quality }"),
     VIEW, 'let result = try await helper.run(arguments, timeout: 45, quality: .utility)', 'let result = try await helper.run(arguments, timeout: 45)'),
    ("the helper passes the priority to the process it starts",
     lambda t: once(t[CLIENT], "if let quality { process.qualityOfService = quality }"), CLIENT, "if let quality { process.qualityOfService = quality }", ""),
    ("Usage's decoder runs at utility priority",
     lambda t: once(t[COLLECTOR], "        process.qualityOfService = .utility\n"), COLLECTOR, "        process.qualityOfService = .utility\n", ""),
    ("COS cost's decoder runs at utility priority",
     lambda t: once(t[COLLECTOR], "        decoder.qualityOfService = .utility\n"), COLLECTOR, "        decoder.qualityOfService = .utility\n", ""),
    ("COS cost's helper runs at utility priority too",
     lambda t: once(t[VIEW], 'importSessions ? ["cos-usage"] : ["cos-usage", "--read-only"], timeout: 45, quality: .utility)'),
     VIEW, ', timeout: 45, quality: .utility)\n            guard result.ok else { throw HelperClientError.commandFailed(result.message) }\n            report = try JSONDecoder().decode(CosUsageReport.self', ', timeout: 45)\n            guard result.ok else { throw HelperClientError.commandFailed(result.message) }\n            report = try JSONDecoder().decode(CosUsageReport.self'),
    ("the helper tries the app's Node first for compressed logs, and never a zstd binary",
     lambda t: once(t[HELPER], 'collector.compressedLogNodes = ([bundledNode] + executableCandidates("node")).filter { fm.isExecutableFile(atPath: $0) }'),
     HELPER, '([bundledNode] + executableCandidates("node"))', '(executableCandidates("node"))'),
    ("COS cost's Refresh imports only while tracking",
     lambda t: once(t[ACTIVITY], "if sessionsPane == .cost { await CosCostStore.shared.refresh(importSessions: model.sessionUsage.enabled) }"),
     ACTIVITY, "CosCostStore.shared.refresh(importSessions: model.sessionUsage.enabled)", "CosCostStore.shared.refresh(importSessions: true)"),
    ("Usage's Refresh keeps its own branch beside COS cost's",
     # 0.5.394: the branch became a block so it can also ask for the plan ruler; Usage's own refresh is still its body.
     lambda t: before(t[ACTIVITY], "                    else if showingSessionUsage {\n", HEADER) and HEADER in between(t[ACTIVITY], "                    else if showingSessionUsage {\n", "\n                    }"),
     ACTIVITY, "                    else if showingSessionUsage {\n", "                    else if false {\n"),
    ("COS cost's helper call reads only while tracking",
     lambda t: once(t[VIEW], 'importSessions ? ["cos-usage"] : ["cos-usage", "--read-only"]') and t[VIEW].count("refresh(importSessions: usage.enabled)") >= 3,
     VIEW, 'importSessions ? ["cos-usage"] : ["cos-usage", "--read-only"]', '["cos-usage"]'),
    ("COS cost's way back is Usage's own Resume",
     lambda t: once(t[VIEW], 'Button("Resume tracking") { usage.resume() }') and "usage.enabled = true" not in t[VIEW] and once(t[VIEW], ".task(id: usage.enabled) { await store.keepFresh(usage: usage) }"),
     VIEW, 'Button("Resume tracking") { usage.resume() }', 'Button("Resume tracking") { usage.enabled = true }'),
    ("COS cost reads Usage's state from the one rule",
     lambda t: once(t[VIEW], "P.usageState(tracking: usage.enabled, report: usage.report)"), VIEW, "P.usageState(tracking: usage.enabled, report: usage.report)", "P.UsageState.ready"),
    ("the denominator asks whether Usage holds Cursor, not just the switch",
     lambda t: once(t[VIEW], "cursorFeedOn: P.usageHoldsCursor(feedOn: usage.cursorEnabled, usage: usage.report, report: report)"),
     VIEW, "cursorFeedOn: P.usageHoldsCursor(feedOn: usage.cursorEnabled, usage: usage.report, report: report)", "cursorFeedOn: usage.cursorEnabled"),
    ("a paused page does not say it is still reading",
     lambda t: once(t[VIEW], "if usage.enabled && report.sessions.reading {"), VIEW, "if usage.enabled && report.sessions.reading {", "if report.sessions.reading {"),
    ("a busy pass reads again at the reading pace, not in five minutes",
     lambda t: once(t[VIEW], "CosCostPresentation.wait(tracking: usage.enabled, report: report, failedToRefresh: error != nil, quickTries: quickTries)")
               and once(t[CORE], "let reading = tracking && (report?.sessions.reading ?? true)")
               and once(t[CORE], "return (reading && quick ? readingSeconds : slowSeconds, tries)"),
     CORE, "let reading = tracking && (report?.sessions.reading ?? true)", "let reading = tracking && ((report?.sessions.stillReading ?? 0) > 0)"),
    ("Usage's loop paces itself through Core, so a busy history is not a five minute sleep",
     lambda t: once(t[VIEW], "SessionUsagePresentation.wait(pending: pending, busy: self?.report?.historyBusy == true, busyPasses: self?.busyPasses ?? 0)")
               and once(t[VIEW], "self?.busyPasses = next.busyPasses") and once(t[CORE], "return (pending && passes < busyRetryLimit ? pendingSeconds : slowSeconds, passes)"),
     VIEW, "busy: self?.report?.historyBusy == true,", "busy: false,"),
    ("a read cancelled by closing the page is not an error in red",
     lambda t: between(t[VIEW], "func refresh(importNew: Bool", "Usage could not refresh").count("catch is CancellationError {") == 1
               and between(t[VIEW], "func refresh(importSessions: Bool", "COS cost could not refresh").count("catch is CancellationError {") == 1,
     VIEW, "        } catch is CancellationError {\n            return\n        } catch { self.error = \"Usage could not refresh", "        } catch { self.error = \"Usage could not refresh"),
    ("the share is said as a ceiling when some of the person's own usage has no price",
     lambda t: once(t[VIEW], "P.compareLine(share: share, price: price, lean: P.shareLean(report, ranPartial: ranPartial(report)))") and once(t[VIEW], "usage: usageState, ranPartial: ranPartial(report),\n                                    ranEstimated: P.ranEstimated(")
               and once(t[VIEW], "P.sessionNotes(report, ranPartial: ranPartial(report))"),
     VIEW, "lean: P.shareLean(report, ranPartial: ranPartial(report))", "lean: .plain"),
    ("the footer's share note reads the same rule as the figure",
     lambda t: once(t[CORE], "notes.append(shareLean(report, ranPartial: true) == .either") and once(t[CORE], "shareLean(ranPartial: ranPartial, measuredPartial: measuredShort(report))"),
     CORE, "notes.append(shareLean(report, ranPartial: true) == .either", "notes.append(measuredPartial(report)"),
    ("the price-field hint is told how many calls were measured",
     lambda t: once(t[VIEW], "P.compareHint(share: share, price: price, measured: P.measuredUSD(report) > 0, measuredCalls: P.measuredCalls(report))"),
     VIEW, ", measuredCalls: P.measuredCalls(report))", ")"),
    ("Usage says why it waits longer once a held history slows it",
     lambda t: once(t[VIEW], "self?.busyHeld = SessionUsagePresentation.isHeld(busyPasses: next.busyPasses)") and once(t[VIEW], "if store.busyHeld {"),
     VIEW, "if store.busyHeld {", "if false {"),
    ("a held history is not reported as Cursor failing to answer",
     lambda t: once(t[HELPER], "catch let failure as SessionUsageCollector.Failure where failure.busy {}") and before(t[HELPER], "catch let failure as SessionUsageCollector.Failure where failure.busy {}", "catch { cursorSyncFailed = true }"),
     HELPER, "catch let failure as SessionUsageCollector.Failure where failure.busy {}", "catch let failure as SessionUsageCollector.Failure where failure.busy { cursorSyncFailed = true }"),
    ("a note taken to the app that is still queued is not an opened-in-app run",
     lambda t: once(t[COLLECTOR], 'openedInApp: receipt.channel == "app" && receipt.status != "queued"))'),
     COLLECTOR, 'receipt.channel == "app" && receipt.status != "queued"', 'receipt.channel == "app"'),
    ("a share is not shown when the record of calls would not open",
     lambda t: once(t[VIEW], "P.share(measured: P.measuredUSD($0), ran: ran, usage: usageState, auditUnreadable: $0.auditUnreadable)"),
     VIEW, ", auditUnreadable: $0.auditUnreadable)", ")"),
    ("the COS cost command finds Node the same way",
     lambda t: t[HELPER].count("findCompressedLogNode(for: collector)") == 2, HELPER, "            findCompressedLogNode(for: collector)\n            let environment = serverEnvironment()", "            let environment = serverEnvironment()"),
    ("the calendar draws what fits",
     lambda t: once(t[VIEW], "P.calendarFit(weeks, width: Double(gridWidth))") and t[VIEW].count("ForEach(fit.weeks)") == 2 and "ForEach(weeks)" not in t[VIEW],
     VIEW, "ForEach(fit.weeks) { week in\n                        Color.clear", "ForEach(weeks) { week in\n                        Color.clear"),
    # 0.5.394 plan ruler (U1; Miles 2026-11-14 "Collapsed, tap to open", 12:38 "When I open Usage").
    ("the plan ruler sits at the top of Usage, under the filters",
     lambda t: once(t[VIEW], "filterRow\n                PlanRulerView(plan: plan, narrow: narrow)"),
     VIEW, "                PlanRulerView(plan: plan, narrow: narrow).padding(.top, 10)\n", ""),
    # 0.5.402 (Miles 2026-11-17: Usage kept open overnight showed a 10:50 PM pause at 6:55 AM): Usage reads when it appears
    # and when its window comes back into view, through the window watcher, never on a timer.
    ("opening Usage, or its window coming back into view, goes through the window watcher",
     lambda t: once(t[VIEW], ".background(TodayWindowWatcher { visible in plan.setVisible(visible) })"),
     VIEW, ".background(TodayWindowWatcher { visible in plan.setVisible(visible) })", ".background(TodayWindowWatcher { _ in })"),
    ("a hidden-to-visible change asks for the plan plainly, once (the server re-reads only a reading over 10 minutes old)",
     lambda t: once(t[VIEW], "guard !offscreen, visible != value else { return }") and once(t[VIEW], "if let at, at <= now { _ = requestRead(refresh: false) }"),
     VIEW, "if let at, at <= now { _ = requestRead(refresh: false) }", "if let at, at <= now { _ = requestRead(refresh: true) }"),
    # Lead 09:0x: at most one helper read a minute from uncovering; the app uses the minute, only the harness shortens it.
    ("uncovering goes through the one-a-minute cap",
     lambda t: once(t[VIEW], "PlanRulerPresentation.uncoverRead(now: now, lastSpawn: lastSpawn, lastAnswered: lastAnswered, gap: uncoverGap)")
               and once(t[VIEW], "var uncoverGap = PlanRulerPresentation.uncoverGap") and "uncoverGap =" not in t[VIEW].replace("var uncoverGap = PlanRulerPresentation.uncoverGap", ""),
     VIEW, "var uncoverGap = PlanRulerPresentation.uncoverGap", "var uncoverGap: TimeInterval = 0"),
    ("a visible page wakes only at an end, a put-off uncover read or midnight: no timed read (lead 09:1x)",
     lambda t: once(t[VIEW], "let end = [PlanRulerPresentation.nextEnd(pane, now: at), deferredRead]"),
     VIEW, "let end = [PlanRulerPresentation.nextEnd(pane, now: at), deferredRead]", "let end = [PlanRulerPresentation.nextEnd(pane, now: at)]"),
    # Codex review 08:5x: hiding cancels the read in flight, and only the read that still owns the page may publish.
    ("hiding cancels the plan read in flight and the wake",
     lambda t: once(t[VIEW], "guard value else { pendingRefresh = nil; deferredRead = nil; invalidateRead(); wake?.cancel(); wake = nil; return }"),
     VIEW, "deferredRead = nil; invalidateRead(); wake?.cancel()", "deferredRead = nil; wake?.cancel()"),
    ("a cancelled or superseded plan read never publishes",
     lambda t: once(t[VIEW], "if !cancellation.isCancelled, generation == id {"), VIEW, "if !cancellation.isCancelled, generation == id {", "if true {"),
    ("the page draws with the store's published time, so midnight redraws it",
     lambda t: once(t[VIEW], "readWords(plan.pane, loading: plan.loading, now: plan.now)") and "plan.clock()" not in t[VIEW],
     VIEW, "loading: plan.loading, now: plan.now)", "loading: plan.loading, now: Date())"),
    ("reading and a failed read keep the last pane's geometry, hidden from sight, VoiceOver and the pointer",
     lambda t: once(t[VIEW], "planRow(shape).hidden().accessibilityHidden(true).allowsHitTesting(false)")
               and once(t[VIEW], "estimateBlock(PlanRulerPresentation.estimates(layout, loading: false)).hidden().accessibilityHidden(true).allowsHitTesting(false)"),
     VIEW, "planRow(shape).hidden().accessibilityHidden(true)", "planRow(shape).hidden()"),
    ("the page Refresh asks for a fresh plan read",
     lambda t: once(t[ACTIVITY], "Task { await PlanRulerStore.shared.load(refresh: true) }"), ACTIVITY, "Task { await PlanRulerStore.shared.load(refresh: true) }\n", ""),
    ("only Usage's Refresh asks for the plan (not COS cost's, not the sessions list's)",
     lambda t: "Task { await PlanRulerStore.shared.load(refresh: true) }" in between(t[ACTIVITY], "                    else if showingSessionUsage {\n", "\n                    }"),
     ACTIVITY, PLAN_REFRESH_BLOCK, PLAN_REFRESH_BLOCK_MOVED),
    ("the plan store calls the helper only through helperArguments",
     lambda t: once(t[VIEW], "HelperClient().run(PlanRulerPresentation.helperArguments(refresh: refresh)") and '"usage-plan"' not in t[VIEW]
               and once(t[VIEW], "self.read = read ?? { try await PlanRulerStore.helperRead(refresh: $0) }"),
     VIEW, "HelperClient().run(PlanRulerPresentation.helperArguments(refresh: refresh)", 'HelperClient().run(["usage-plan"]'),
    ("the app's plan store reads through the helper (only the render harness passes its own reader)",
     lambda t: once(t[VIEW], "static let shared = PlanRulerStore()") and once(t[VIEW], "@ObservedObject var plan: PlanRulerStore = .shared"),
     VIEW, "static let shared = PlanRulerStore()", "static let shared = PlanRulerStore(read: { _ in throw CancellationError() })"),
    ("the helper's usage-plan verb passes Refresh to the server",
     lambda t: once(t[HELPER], 'case "usage-plan": try emitUsagePlan(args: args)') and once(t[HELPER], 'args.contains("--refresh") ? "?refresh=1" : ""'),
     HELPER, '"?refresh=1" : ""', '"" : ""'),
    ("the open choice is remembered on this Mac",
     lambda t: once(t[VIEW], "UserDefaults.standard.bool(forKey: PlanRulerPresentation.openKey)") and once(t[VIEW], "UserDefaults.standard.set(open, forKey: PlanRulerPresentation.openKey)"),
     VIEW, "UserDefaults.standard.set(open, forKey: PlanRulerPresentation.openKey)", "_ = open"),
    ("a failed plan read keeps no numbers from before",
     lambda t: once(t[VIEW], "                pane = nil; failed = true"), VIEW, "                pane = nil; failed = true", "                failed = true"),
    ("an open row draws a ruler only for a stated reading",
     lambda t: once(t[VIEW], "if line.hasRuler {"), VIEW, "if line.hasRuler {", "if true {"),
    ("the plan control is a real disclosure that announces its state",
     lambda t: once(t[VIEW], "DisclosureGroup(isExpanded: $plan.open)") and once(t[VIEW], '.accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")'),
     VIEW, '.accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")\n', ""),
    ("the plan control is a 44 point target",
     lambda t: once(t[VIEW], ".padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())"),
     VIEW, ".padding(.horizontal, 8).frame(minHeight: 44)", ".padding(.horizontal, 8).frame(minHeight: 24)"),
    ("an offscreen render never starts the plan helper",
     lambda t: once(t[VIEW], "guard !offscreen else { return nil }") and once(t[VIEW], "guard !offscreen, !Task.isCancelled, let started"),
     VIEW, "guard !offscreen else { return nil }", "guard true else { return nil }"),
    ("one plan read at a time",
     lambda t: once(t[VIEW], "        if readTask != nil {")
               and once(t[VIEW], "guard PlanRulerPresentation.shouldLoad(offscreen: offscreen, loading: loading) else { return nil }"),
     VIEW, "        if readTask != nil {", "        if false {"),
    ("the closed row draws a ruler only for a stated reading, as the web does",
     lambda t: once(t[VIEW], "if top.hasRuler { PlanRulerBar(line: top, color: Self.color(top.provider), long: false) }"),
     VIEW, "if top.hasRuler { PlanRulerBar(line: top, color: Self.color(top.provider), long: false) }", "PlanRulerBar(line: top, color: Self.color(top.provider), long: false)"),
    ("the closed row keeps the closest tool's words whole; the rest give way",
     lambda t: once(t[VIEW], ".monospacedDigit().lineLimit(1).fixedSize()\n                    }\n                    .layoutPriority(1)"),
     VIEW, "                    .layoutPriority(1)\n", ""),
    ("opening respects Reduce Motion",
     lambda t: once(t[VIEW], "if reduceMotion { configuration.isExpanded.toggle() }"), VIEW, "if reduceMotion { configuration.isExpanded.toggle() } else {", "if false {} else {"),
]

failed = [name for name, check, *_ in PINS if not check(texts)]
if failed:
    sys.exit("usage wiring pin FAILED: " + "; ".join(failed))
proved = 0
for name, check, target, old, new in PINS:
    if texts[target].count(old) != 1:
        sys.exit(f"usage wiring pin '{name}': its mutation targets {texts[target].count(old)} sites")
    if check({**texts, target: texts[target].replace(old, new)}):
        sys.exit(f"usage wiring pin '{name}' still passes after its own mutation")
    proved += 1
print(f"usage wiring pins: {len(PINS)} passed, {proved} proved")
