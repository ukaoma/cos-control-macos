import AppKit
import SwiftUI

@main @MainActor struct SessionUsageRender {
    /// Fixed control colours deliberately do not call PlanRulerStyle, its opacity helper, or COSPalette.danger.
    /// These literals pin lead-approved orange and the native 402 danger ink independently of production dispatch.
    private static func expectedPlanOrange(dark: Bool) -> Color {
        Color(nsColor: dark ? NSColor(srgbRed: 226.0 / 255, green: 146.0 / 255, blue: 92.0 / 255, alpha: 1)
                            : NSColor(srgbRed: 180.0 / 255, green: 95.0 / 255, blue: 38.0 / 255, alpha: 1))
    }
    private static func expectedPlanDanger(dark: Bool) -> Color {
        Color(nsColor: dark ? NSColor(red: 0.910, green: 0.643, blue: 0.580, alpha: 1)
                            : NSColor(red: 0.647, green: 0.278, blue: 0.196, alpha: 1))
    }
    /// Uniform control swatch: card, then the existing 12% rail, then the expected fill. Rectangles avoid sharing the
    /// production capsule/geometry implementation. Only interior pixels, away from rounded ends and the week marker, are read.
    private static func planPaintControl(fill: Color?) -> some View {
        ZStack {
            Rectangle().fill(COSPalette.card)
            Rectangle().fill(Color.primary.opacity(0.12))
            if let fill { Rectangle().fill(fill) }
        }
    }
    private static func planPaintBitmap<V: View>(_ view: V, width: CGFloat, dark: Bool) -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: width, height: 12).cosControlTheme())
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 12), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); host.appearance = window.appearance
        window.contentView = host; host.frame = NSRect(x: 0, y: 0, width: width, height: 12)
        let until = Date().addingTimeInterval(0.2)
        while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)); host.layoutSubtreeIfNeeded() }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("plan paint bitmap unavailable") }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil; window.close()
        return rep
    }
    /// Point coordinates mapped to backing pixels explicitly, so Retina and 1x snapshots sample the same known interior.
    private static func planPaintPixel(_ rep: NSBitmapImageRep, x: CGFloat, y: CGFloat, width: CGFloat) -> [Int] {
        let px = min(rep.pixelsWide - 1, max(0, Int(x * CGFloat(rep.pixelsWide) / width)))
        let py = min(rep.pixelsHigh - 1, max(0, Int(y * CGFloat(rep.pixelsHigh) / 12)))
        guard let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { fatalError("plan paint pixel unavailable") }
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }
    private static func planPaintDistance(_ a: [Int], _ b: [Int]) -> Int {
        zip(a, b).map { abs($0 - $1) }.max() ?? 0
    }
    /// Each provider/state/size is asserted separately. Chips and other bars cannot rescue a missing or wrongly painted bar.
    /// The actual component gets production colour dispatch; the expected swatch gets literal orange/.55/native danger.
    private static func planPaintChecks(out: URL, look: COSLook) throws {
        for dark in [false, true] {
            for long in [false, true] {
                let width: CGFloat = long ? 240 : 80
                let orange = expectedPlanOrange(dark: dark)
                let rail = planPaintBitmap(planPaintControl(fill: nil), width: width, dark: dark)
                let full = planPaintBitmap(planPaintControl(fill: orange), width: width, dark: dark)
                let railRGB = planPaintPixel(rail, x: width / 2, y: 6, width: width)
                let fullRGB = planPaintPixel(full, x: width / 2, y: 6, width: width)
                for state in ["fresh", "older", "limit"] {
                    let expectedFill = state == "older" ? orange.opacity(0.55) : state == "limit" ? expectedPlanDanger(dark: dark) : orange
                    let control = planPaintBitmap(planPaintControl(fill: expectedFill), width: width, dark: dark)
                    let expectedRGB = planPaintPixel(control, x: width / 2, y: 6, width: width)
                    guard planPaintDistance(expectedRGB, railRGB) >= 12,
                          state == "fresh" || planPaintDistance(expectedRGB, fullRGB) >= 12 else {
                        fatalError("plan paint controls do not distinguish \(look.rawValue) \(dark ? "dark" : "light") \(state) from absence/full orange")
                    }
                    for provider in ["claude", "claude_desktop"] {
                        let used: Double = state == "limit" ? 100 : provider == "claude" ? 62 : 48
                        let line = PlanLine(provider: provider, name: provider, state: state, usedPct: used, gonePct: 18,
                                            windowWords: "", short: "", shortLong: "", long: "", quiet: "", readAt: nil, estimate: nil)
                        let actual = planPaintBitmap(PlanRulerBar(line: line, color: PlanRulerStyle.color(provider), long: long)
                            .background(COSPalette.card), width: width, dark: dark)
                        let usedWidth = width * CGFloat(used) / 100
                        var matched = 0, sampled = 0
                        // In the 6pt fill's flat interior (y=3...9), at least 8pt from either used end. Skip the 2pt marker
                        // plus a conservative antialias margin. Each point is independent of chip/pane coordinates.
                        for pointY in 4..<8 {
                            for pointX in stride(from: 8, through: Int(usedWidth) - 8, by: 2) {
                                if abs(CGFloat(pointX) + 0.5 - width * 0.18) < 4 { continue }
                                let got = planPaintPixel(actual, x: CGFloat(pointX) + 0.5, y: CGFloat(pointY) + 0.5, width: width)
                                sampled += 1
                                if planPaintDistance(got, expectedRGB) <= 2 { matched += 1 }
                            }
                        }
                        let label = "\(look.rawValue)-\(dark ? "dark" : "light")-\(long ? "open" : "closed")-\(provider)-\(state)"
                        guard sampled >= 16, matched * 100 >= sampled * 95 else {
                            fatalError("plan paint \(label): \(matched)/\(sampled) interior samples match rendered control \(expectedRGB); absence or wrong fill/alpha")
                        }
                        if used < 100 {
                            let unusedRGB = planPaintPixel(actual, x: width - 8, y: 6, width: width)
                            guard planPaintDistance(unusedRGB, railRGB) <= 2 else { fatalError("plan paint \(label): unused rail changed") }
                        }
                        try actual.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("usage-plan-bar-\(label).png"))
                        print("plan paint \(label): \(matched)/\(sampled) interior samples match independent rendered control \(expectedRGB)")
                    }
                    try control.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("usage-plan-control-\(look.rawValue)-\(dark ? "dark" : "light")-\(long ? "open" : "closed")-\(state).png"))
                }
            }
        }
    }

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let store = SessionUsageStore()
        // 0.5.394: the page's plan ruler never starts the helper here; every page shows the 2026-11-14 reading, closed.
        let planPane = try JSONDecoder().decode(PlanPane.self, from: Data(planFixture.utf8))
        let contractPane = try JSONDecoder().decode(PlanPane.self, from: Data(planFixture
            .replacingOccurrences(of: #""closest":"codex""#, with: #""closest":"claude""#)
            .replacingOccurrences(of: #""state":"failed","usedPct":null"#, with: #""state":"failed","usedPct":40"#).utf8))
        guard contractPane.lines[0].usedPct == 40, contractPane.closest == "claude", !contractPane.lines[0].hasRuler else { fatalError("plan: the contract payload did not build") }
        // Server 7.0.45 (lead 20:58): a Cursor line exactly as the server sends it, switched on. The Mac draws it with no
        // Mac change: it decodes, it is the closest, and it has a ruler.
        let cursorPane = try JSONDecoder().decode(PlanPane.self, from: Data(cursorFixture.utf8))
        // 0.5.402: server 7.0.54's four rows (Claude CLI paused with an until, Claude Desktop, Codex, Cursor), from its code.
        let fourPane = try JSONDecoder().decode(PlanPane.self, from: Data(fourFixture.utf8))
        guard fourPane.lines.map(\.provider) == ["claude", "claude_desktop", "codex", "cursor"], fourPane.lines[0].until == "2026-11-17T13:50:00.000Z" else { fatalError("plan: the 7.0.54 fixture did not decode its rows and until") }
        // Codex review 08:5x: a pane whose rows and estimates wrap (three long estimates, two-line window words), so keeping
        // only the row names could not hold its height through a read.
        func wrapped(_ l: PlanLine, _ i: Int) -> PlanLine {
            PlanLine(provider: l.provider, name: l.name, state: l.state, usedPct: l.usedPct, gonePct: l.gonePct,
                     windowWords: l.windowWords.isEmpty ? l.windowWords : l.windowWords + ", read from the plan's own reply headers this morning",
                     short: l.short, shortLong: l.shortLong, long: l.long, quiet: l.quiet, readAt: l.readAt,
                     estimate: i == 3 ? nil : PlanEstimate(text: "At this week's average pace, \(l.name) reaches its limit about Thursday 4:30 PM, well before its week resets on Saturday night.",
                                                           arithmetic: "(\(i + 40)% used over 4.2 days of 7, about 10% a day, so the last 60% takes about 6 days.)"),
                     until: l.until)
        }
        let wrapPane = PlanPane(protocolVersion: fourPane.protocolVersion, now: fourPane.now, readAt: fourPane.readAt, closest: fourPane.closest,
                                others: fourPane.others, lines: fourPane.lines.enumerated().map { wrapped($0.element, $0.offset) })
        // 0.5.402 Claude orange (Miles 11:25, the lead 12:0x, Codex 38570814): both Claude rows fresh, both older, both at their
        // limit, on 7.0.54's four rows. Both looks are rendered and measured; per-bar paint is asserted independently below.
        func restate(_ l: PlanLine, _ state: String) -> PlanLine {
            guard PlanRulerStyle.isClaude(l.provider) else { return l }
            return PlanLine(provider: l.provider, name: l.name, state: state, usedPct: state == "limit" ? 100 : l.provider == "claude" ? 62 : 48, gonePct: 18,
                            windowWords: "Nov 14, 2:00 AM to Nov 21, 2:00 AM", short: state == "limit" ? "Limit reached" : "48% used", shortLong: state == "limit" ? "Limit reached" : "48% used, resets Fri",
                            long: state == "older" ? "48% used. Read 40 min ago; it may have moved." : state == "limit" ? "Limit reached." : "48% used. 18% of the week gone.",
                            quiet: l.name + " 48% used", readAt: l.readAt, estimate: nil, until: nil)
        }
        let orangePanes = Dictionary(uniqueKeysWithValues: ["fresh", "older", "limit"].map { s in
            ("orange-" + s, PlanPane(protocolVersion: fourPane.protocolVersion, now: fourPane.now, readAt: fourPane.readAt, closest: "claude_desktop",
                                     others: fourPane.others, lines: fourPane.lines.map { restate($0, s) }))
        })
        let fourNow = PlanRulerPresentation.parse("2026-11-17T13:15:00.000Z")!, fourAfter = PlanRulerPresentation.parse("2026-11-17T14:00:00.000Z")!
        guard cursorPane.closest == "cursor", let cursorTop = PlanRulerPresentation.closest(cursorPane), cursorTop.provider == "cursor", cursorTop.hasRuler,
              cursorTop.usedPct == 97, cursorPane.lines.filter(\.hasRuler).map(\.provider) == ["codex", "cursor"] else { fatalError("plan: the Cursor line did not draw") }
        PlanRulerStore.shared.offscreen = true
        PlanRulerStore.shared.pane = planPane
        PlanRulerStore.shared.open = false
        let monthFormat = DateFormatter(); monthFormat.dateFormat = "yyyy-MM"
        let month = monthFormat.string(from: Date())
        var rows: [SessionUsageBucket] = []
        for day in 1...25 {
            for (index, model) in ["claude-opus-5-5", "gpt-6-astra", "unpriced-model"].enumerated() {
                rows.append(SessionUsageBucket(day: month + String(format: "-%02d", day), provider: index == 0 ? "Anthropic" : "OpenAI", model: model,
                    counts: SessionUsageCounts(input: Int64(day*2300), output: Int64(day*900), cacheRead: Int64(day*70000), cacheWrite: Int64(day*3100)),
                    events: 10, pricedEvents: index == 2 ? 0 : 10, estimatedUSD: index == 2 ? 0 : Double(day)*0.21))
            }
            // Partially priced: Codex cache writes leave some records unpriced, so the cost split must leave this out.
            rows.append(SessionUsageBucket(day: month + String(format: "-%02d", day), provider: "OpenAI", model: "gpt-6.1-sol",
                counts: SessionUsageCounts(input: Int64(day*800), output: Int64(day*300), cacheRead: Int64(day*9000), cacheWrite: Int64(day*1200)),
                events: 6, pricedEvents: 4, estimatedUSD: Double(day)*0.05))
        }
        let historyRows = rows.map { row -> SessionUsageBucket in
            var copy = row
            copy.day = "2026-08-" + row.day.suffix(2)
            return copy
        }
        rows += historyRows
        store.report = SessionUsageReport(buckets: rows, updatedAt: "2026-10-25T21:00:00Z", timeZone: "America/Chicago", filesIndexed: 120, pendingFiles: 0, unreadableFiles: 0, malformedRows: 0, missingBaselineEvents: 0,
            coverage: ["Claude Code and Codex local session logs, including archived and compressed sessions and subagents.", "Cursor, browser-only chats and other Macs are not included."], pricingVersion: SessionUsagePricing.version)
        let plainReport = store.report!
        // Hand-run only: a local aggregate file renders the page on real numbers. It is never read in the suite.
        if let path = ProcessInfo.processInfo.environment["COS_USAGE_RENDER_BUCKETS"] {
            rows = try JSONDecoder().decode([SessionUsageBucket].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            store.report?.buckets = rows
            store.report?.filesIndexed = 3140
            store.report?.unreadableFiles = 157
        }
        let fixtureReport = store.report!
        struct PageCase {
            var name: String
            var period = "Last 30 days"
            var inspection: String? = nil
            var cost = false
            var cacheExcluded = false
            var expanded = false
            var reversed = false
            var empty = false
            var failed = false
            var pending = false
            var minimumOnly = false
            var scale: SessionUsageTimeScale? = nil
            var measure: SessionUsageMeasure? = nil
            var series: SessionUsageSeries = .providers
            var lineChart = false
            var cursorFeed: SessionUsageCursorFeedStatus? = nil
            var cursorOn = false
            var notes = false
            var provider = SessionUsagePresentation.allProviders
            var model = "All models"
            var modelSort: SessionUsageModelSort = .tokens
            var daySort: SessionUsageDaySort = .date
            var loading = false
            var columns: [SessionUsageView.TableColumn]? = nil
            var paused = false
            var historyWeeks = 0
            /// A real file in the test home, so the page's own check finds it.
            var cursorCLI = false
        }
        let cases: [PageCase] = [
            PageCase(name: "range"),
            PageCase(name: "weekly-categories", scale: .weekly, series: .categories),
            PageCase(name: "filtered", minimumOnly: true, provider: "Anthropic"),
            PageCase(name: "lines", lineChart: true),
            PageCase(name: "selected", period: "Last 90 days", inspection: "2026-10-19"),
            PageCase(name: "new-tokens", period: "Last 90 days", cacheExcluded: true),
            PageCase(name: "models-week", period: "Last 90 days", inspection: nil, series: .models),
            PageCase(name: "notes", cursorFeed: SessionUsageCursorFeedStatus(state: .off), notes: true),
            PageCase(name: "cursor-sign-in", cursorFeed: SessionUsageCursorFeedStatus(state: .signIn, message: "This Mac has no Cursor command line sign-in. Run cursor-agent login in Terminal, then refresh."), cursorOn: true, cursorCLI: true),
            PageCase(name: "cursor-no-cli", cursorFeed: SessionUsageCursorFeedStatus(state: .signIn, message: "This Mac has no Cursor command line sign-in. Run cursor-agent login in Terminal, then refresh."), cursorOn: true),
            PageCase(name: "paused", paused: true),
            PageCase(name: "paused-backfill", pending: true, paused: true),
            PageCase(name: "paused-empty", empty: true, paused: true),
            PageCase(name: "paused-cursor-off", cursorFeed: SessionUsageCursorFeedStatus(state: .off), paused: true),
            PageCase(name: "paused-cursor-waits", cursorFeed: SessionUsageCursorFeedStatus(state: .backfilling, message: "Cursor is waiting until tracking resumes."), cursorOn: true, paused: true, cursorCLI: true),
            PageCase(name: "two-years", period: "All history", scale: .monthly, historyWeeks: 105),
            PageCase(name: "long-history", period: "All history", cost: true, scale: .monthly, historyWeeks: 200),
            PageCase(name: "one-year", period: "All history", scale: .monthly, historyWeeks: 53),
            PageCase(name: "cursor-failed", cursorFeed: SessionUsageCursorFeedStatus(state: .failed, message: "Cursor did not answer, so its numbers may be behind. COS will try again."), cursorOn: true),
            PageCase(name: "history", period: "All history", inspection: "2026-08"),
            PageCase(name: "custom", period: "Custom dates", inspection: month + "-24"),
            PageCase(name: "90days", period: "Last 90 days"),
            PageCase(name: "30days-value", cost: true),
            PageCase(name: "columns-none", minimumOnly: true, columns: []),
            PageCase(name: "columns-all", minimumOnly: true, columns: SessionUsageView.TableColumn.allCases),
            PageCase(name: "unpriced-model", period: "Last 90 days", cost: true, minimumOnly: true, provider: "OpenAI", model: ProcessInfo.processInfo.environment["COS_USAGE_RENDER_BUCKETS"] == nil ? "unpriced-model" : "gpt-5.5"),
            PageCase(name: "history-value", period: "All history", cost: true),
            PageCase(name: "empty", empty: true, minimumOnly: true),
            PageCase(name: "empty-cost", cost: true, empty: true, minimumOnly: true),
            PageCase(name: "error", failed: true, minimumOnly: true),
            PageCase(name: "backfill", pending: true, minimumOnly: true),
            PageCase(name: "reversed-custom", period: "Custom dates", cost: true, reversed: true, minimumOnly: true),
            PageCase(name: "api-cost", inspection: month + "-24", cost: true, minimumOnly: true),
            PageCase(name: "cache-excluded", inspection: month + "-24", cacheExcluded: true, minimumOnly: true),
            PageCase(name: "expanded-days", expanded: true, minimumOnly: true),
            // The state a Peak day or Daily breakdown click lands in from All history (Monthly): Daily, day inspected.
            PageCase(name: "history-day-inspect", period: "All history", inspection: "2026-08-12", scale: .daily),
            PageCase(name: "narrow-slice", inspection: month + "-24", cacheExcluded: true, minimumOnly: true, provider: "OpenAI", model: "gpt-6-astra"),
            PageCase(name: "sorted", expanded: true, minimumOnly: true, modelSort: .cost, daySort: .cost),
            PageCase(name: "cost-categories", cost: true, minimumOnly: true, series: .categories),
            PageCase(name: "first-load", empty: true, minimumOnly: true, loading: true),
        ]
        // Hand-run only: name the cases to render instead of all of them.
        let only = ProcessInfo.processInfo.environment["COS_USAGE_RENDER_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        if let only, !only.isSubset(of: Set(cases.map(\.name))) { fatalError("COS_USAGE_RENDER_ONLY names a case that does not exist: \(only)") }
        if let only, only.isEmpty { fatalError("COS_USAGE_RENDER_ONLY is set but names no case, so nothing would render.") }
        let cliFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/cursor-agent")
        for width in [1200.0, 800.0, 760.0] {
            for dark in [false, true] {
              for fixture in cases where (!fixture.minimumOnly || width == 760) && (only?.contains(fixture.name) ?? true) {
                let pageStore = SessionUsageStore()
                // The Cursor states are about a Mac with no Cursor rows yet, so they stay on the invented fixture.
                var report = fixture.name.hasPrefix("cursor-") || fixture.name.hasPrefix("paused-cursor") || fixture.name == "notes" ? plainReport : fixtureReport
                if fixture.historyWeeks > 0 {
                    let monday = SessionUsageDay(SessionUsagePresentation.dayFormatter(timeZone: .current).string(from: Date()))!.monday
                    var long: [SessionUsageBucket] = []
                    for week in 0..<fixture.historyWeeks {
                        for day in 0..<5 {
                            let counts = SessionUsageCounts(input: Int64(1000 + week * 20), output: 900, cacheRead: Int64(80_000 + (week % 13) * 9000), cacheWrite: 3100)
                            long.append(SessionUsageBucket(day: monday.adding(day - 7 * week).key, provider: "Anthropic", model: "claude-opus-5-5", counts: counts, events: 10, pricedEvents: 10, estimatedUSD: Double(1 + week % 9)))
                        }
                    }
                    report.buckets = long
                }
                if ProcessInfo.processInfo.environment["COS_CONTROL_TEST_HOME"] != nil {
                    try? FileManager.default.removeItem(at: cliFile)
                    if fixture.cursorCLI {
                        try FileManager.default.createDirectory(at: cliFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                        FileManager.default.createFile(atPath: cliFile.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
                    }
                }
                report.cursorFeed = fixture.cursorFeed
                pageStore.cursorEnabled = fixture.cursorOn
                pageStore.enabled = !fixture.paused
                if fixture.empty { report.buckets = []; report.filesIndexed = 0 }
                if fixture.pending { report.pendingFiles = 37 }
                pageStore.report = fixture.loading ? nil : report
                // refresh() returns at once while loading is set, so the first-load case never calls the helper.
                pageStore.loading = fixture.loading
                if fixture.failed { pageStore.error = "Usage could not refresh: fixture helper unavailable. Showing the last recorded history." }
                let dates = fixture.reversed ? (Date(), Calendar.current.date(byAdding: .day, value: -1, to: Date())!) : nil
                let height = fixture.expanded ? 3400.0 : 2200.0
                let page = SessionUsageView(store: pageStore, initialPeriod: fixture.period, initialInspection: fixture.inspection,
                    initialDates: dates, initialCostChart: fixture.cost, initialExcludeCacheReads: fixture.cacheExcluded,
                    initialDayBreakdownExpanded: fixture.expanded, initialTimeScale: fixture.scale,
                    initialMeasure: fixture.measure, initialSeries: fixture.series,
                    initialLineChart: fixture.lineChart, initialProvider: fixture.provider, initialModel: fixture.model,
                    initialModelSort: fixture.modelSort, initialDaySort: fixture.daySort, initialShowNotes: fixture.notes, initialColumns: fixture.columns)
                let host = NSHostingView(rootView: page.cosControlTheme().frame(width: width, height: height).background(COSPalette.panel))
                let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.appearance = window.appearance
                window.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: width, height: height)
                if only != nil {
                    let started = Date(); host.layoutSubtreeIfNeeded()
                    print("first layout \(Int(width)) \(fixture.name): \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                }
                let until = Date().addingTimeInterval(1)
                while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); host.layoutSubtreeIfNeeded() }
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds), let data = {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    return rep.representation(using: .png, properties: [:])
                }() else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: out.appendingPathComponent("usage-\(Int(width))-\(dark ? "dark" : "light")-\(fixture.name).png"))
                window.close()
              }
            }
        }
        // 0.5.394 plan ruler (Miles: "Collapsed, tap to open"), drawn to round 2 tap-mac: closed, open, a failed read and
        // reading, light and dark, wide and narrow. Same reading as the web harness.
        let previousLook = COSLook.current
        var closedByLook: [String: Int] = [:]
        for look in COSLook.allCases {
            COSLook.set(look); COSLook.applyChosen()
            var planHeights: [String: Int] = [:]
            for dark in [false, true] {
                for width in [1200.0, 760.0] {
                    for state in ["closed", "open", "failed", "reading", "contract-closed", "contract", "cursor-closed", "cursor", "four-closed", "four", "four-reading", "four-failed", "four-expired", "wrap", "wrap-reading", "wrap-failed", "orange-fresh", "orange-older", "orange-limit"] {
                        let plan = PlanRulerStore()
                        plan.offscreen = true
                        plan.open = !state.hasSuffix("closed")
                        // contract: a payload the server should never send (Claude failed, yet with 40% and named closest).
                        plan.pane = state.hasSuffix("failed") ? nil : state.hasPrefix("contract") ? contractPane : state.hasPrefix("cursor") ? cursorPane : state.hasPrefix("four") ? fourPane : state.hasPrefix("wrap") ? wrapPane : orangePanes[state] ?? planPane
                        // A read in flight or a failed read keeps the last pane's rows and geometry (0.5.402), values hidden.
                        plan.lastPane = state.hasPrefix("four") ? fourPane : state.hasPrefix("wrap") ? wrapPane : orangePanes[state] ?? planPane
                        plan.clock = { state == "four-expired" ? fourAfter : fourNow }
                        plan.failed = state.hasSuffix("failed")
                        plan.loading = state.hasSuffix("reading")
                        let view = PlanRulerView(plan: plan, narrow: width < 944).padding(24).frame(width: width, alignment: .top).background(COSPalette.panel).cosControlTheme()
                        let host = NSHostingView(rootView: view)
                        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false
                        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); host.appearance = window.appearance
                        window.contentView = host
                        host.frame = NSRect(x: 0, y: 0, width: width, height: max(60, host.fittingSize.height))
                        let until = Date().addingTimeInterval(0.4)
                        while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); host.layoutSubtreeIfNeeded() }
                        host.frame.size.height = max(60, host.fittingSize.height)
                        planHeights["\(Int(width)) \(dark ? "dark" : "light") \(state)"] = Int(host.frame.height)
                        print("plan \(Int(width)) \(dark ? "dark" : "light") \(state): \(Int(host.frame.height)) pt tall")
                        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("plan bitmap unavailable") }
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("usage-plan-\(Int(width))-\(dark ? "dark" : "light")-\(state)\(look == .amber ? "" : "-espresso").png"))
                        window.close()
                    }
                }
            }
            // A refresh never changes the height: reading and a failed read take the open height, closed is one row everywhere.
            let closed = Set(planHeights.filter { $0.key.hasSuffix("closed") }.values)
            guard planHeights.count == 76, closed.count == 1, let closedHeight = closed.first else { fatalError("plan: closed heights differ \(planHeights)") }
            for width in [1200, 760] { for theme in ["light", "dark"] {
                let open = planHeights["\(width) \(theme) open"]!
                guard ["failed", "reading", "contract"].allSatisfy({ planHeights["\(width) \(theme) \($0)"] == open }), open > closedHeight,
                      planHeights["\(width) \(theme) cursor"]! > closedHeight else {
                    fatalError("plan: \(width) \(theme) open, failed and reading differ \(planHeights)")
                }
                // 7.0.54's four rows: open, reading and a failed read are one exact height (the last pane's geometry, values
                // hidden), taller than three rows; and the same for a pane whose rows and estimates wrap, taller again.
                let four = planHeights["\(width) \(theme) four"]!, wrap = planHeights["\(width) \(theme) wrap"]!
                guard planHeights["\(width) \(theme) four-reading"] == four, planHeights["\(width) \(theme) four-failed"] == four,
                      four > open, planHeights["\(width) \(theme) four-expired"]! > closedHeight,
                      planHeights["\(width) \(theme) wrap-reading"] == wrap, planHeights["\(width) \(theme) wrap-failed"] == wrap, wrap > four else {
                    fatalError("plan: \(width) \(theme) open, reading and failed heights differ for four or wrapped rows \(planHeights)")
                }
                // The colour states keep one open height, taller than three rows: the orange fixture rewrites the Claude rows' words
                // (restate), so it is compared with itself, not with "four", whose longer words wrap at 760 (merge-3, 407 vs 379).
                // The component's actual interior paint is checked separately.
                guard Set(["orange-fresh", "orange-older", "orange-limit"].map({ planHeights["\(width) \(theme) \($0)"]! })).count == 1,
                      planHeights["\(width) \(theme) orange-fresh"]! > open else {
                    fatalError("plan: \(width) \(theme) the Claude orange states changed the open height \(planHeights)")
                }
            } }
            closedByLook[look.rawValue] = closedHeight
            try planPaintChecks(out: out, look: look)
        }
        COSLook.set(previousLook); COSLook.applyChosen()
        let closedAcrossLooks = Set(closedByLook.values)
        guard closedAcrossLooks.count == 1, let closedHeight = closedAcrossLooks.first else {
            fatalError("plan: closed height differs across looks \(closedByLook)")
        }
        // Lead 13:44: the store itself, run here because this harness compiles the view. Two triggers while a read is in
        // flight send one request; a failed read keeps nothing from before; an offscreen store never reads.
        @MainActor final class PlanProbe { var calls: [Bool] = []; var fail = false; var release = false; var done = false; var returned = 0; var active = 0; var most = 0 }
        let probe = PlanProbe()
        let live = PlanRulerStore(read: { refresh in
            probe.calls.append(refresh); probe.active += 1; probe.most = max(probe.most, probe.active)
            defer { probe.active -= 1 }
            while !probe.release { try await Task.sleep(nanoseconds: 10_000_000) }
            if probe.fail { throw CocoaError(.fileReadUnknown) }
            return planPane
        })
        let quiet = PlanRulerStore(read: { _ in probe.calls.append(true); return planPane })
        quiet.offscreen = true
        Task { @MainActor in
            let first = Task { @MainActor in await live.load(refresh: false) }
            while probe.calls.isEmpty { await Task.yield() }
            // Not awaited: without the in-flight guard each would block inside the held read, and the check below would
            // never run (run 5 at 15:20 caught that mutant only as "did not finish"). Wait until both triggers returned
            // or a second request went out, whichever comes first.
            let second = Task { @MainActor in await live.load(refresh: true); probe.returned += 1 }   // the page's Refresh while the open's read is in flight
            let third = Task { @MainActor in await live.load(refresh: false); probe.returned += 1 }   // and Usage appearing again
            var spins = 0
            while probe.returned < 2 && probe.calls.count < 2 && spins < 200_000 { await Task.yield(); spins += 1 }
            guard probe.calls == [false], probe.returned == 2, live.loading else { fatalError("plan: two triggers in flight sent \(probe.calls)") }
            probe.release = true; await first.value; await second.value; await third.value
            // The ordinary trigger was answered by the read in flight; Refresh follows it once, after it, never beside it.
            spins = 0
            while (live.loading || probe.calls.count < 2) && spins < 200_000 { await Task.yield(); spins += 1 }
            guard probe.calls == [false, true], probe.most == 1, live.pane == planPane, !live.failed, !live.loading else { fatalError("plan: a read did not land, or Refresh overlapped (\(probe.calls), \(probe.most) at once)") }
            probe.fail = true
            await live.load(refresh: true)
            guard probe.calls == [false, true, true], live.pane == nil, live.failed else { fatalError("plan: a failed read kept numbers from before") }
            await quiet.load(refresh: true)
            guard probe.calls == [false, true, true] else { fatalError("plan: an offscreen store read") }
            probe.done = true
        }
        // 30 s, not 10: a wall-clock bound only, so the run cannot hang (merge-3b 2026-11-17, load 13, swap 20.6 of 21.5 GB).
        let deadline = Date().addingTimeInterval(30)
        while !probe.done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard probe.done else { fatalError("plan: the store run did not finish") }
        // 0.5.402 (Miles 2026-11-17, Usage kept open overnight showed a 10:50 PM pause at 6:55 AM): the window gate and the
        // one wake, run on a live store. One read per hidden-to-visible change and none on a repeated "visible"; one read
        // just after a pause ends while visible, none again without a new end, and none at all once hidden.
        @MainActor final class VisProbe { var calls = 0; var withUntil = false; var done = false }
        let vp = VisProbe()
        // The uncover cap is off here (this run is about the gate and the end wake); it has its own run below.
        let vis = PlanRulerStore(read: { _ in
            vp.calls += 1
            guard vp.withUntil else { return planPane }
            var first = planPane.lines[0]
            // Fractional seconds: a whole-second stamp could land the end up to a second early, already past.
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            first.until = f.string(from: Date().addingTimeInterval(0.3))
            return PlanPane(protocolVersion: planPane.protocolVersion, now: planPane.now, readAt: planPane.readAt, closest: planPane.closest,
                            others: planPane.others, lines: [first] + Array(planPane.lines.dropFirst()))
        })
        vis.uncoverGap = 0
        Task { @MainActor in
            func settle(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            vis.setVisible(true); await settle(0.2)
            guard vp.calls == 1 else { fatalError("plan: the first visible change did not read once (\(vp.calls))") }
            vis.setVisible(true); vis.setVisible(true); await settle(0.2)
            guard vp.calls == 1 else { fatalError("plan: a repeated visible read again (\(vp.calls))") }
            vis.setVisible(false); vis.setVisible(true); await settle(0.2)
            guard vp.calls == 2 else { fatalError("plan: hidden then visible did not read (\(vp.calls))") }
            vp.withUntil = true
            vis.setVisible(false); vis.setVisible(true); await settle(0.2) // read 3 answers with a pause ending in 0.3 s
            guard vp.calls == 3 else { fatalError("plan: hidden then visible did not read (\(vp.calls))") }
            vp.withUntil = false
            await settle(1.8)
            guard vp.calls == 4 else { fatalError("plan: no single read just after the pause ended (\(vp.calls))") }
            await settle(1.5)
            guard vp.calls == 4 else { fatalError("plan: read again without a new pause end (\(vp.calls))") }
            vp.withUntil = true
            vis.setVisible(false); vis.setVisible(true); await settle(0.2) // read 5 answers with a pause ending in 0.3 s
            vis.setVisible(false); vp.withUntil = false
            await settle(1.8)
            guard vp.calls == 5 else { fatalError("plan: a hidden page read at the pause end (\(vp.calls))") }
            vp.done = true
        }
        let visDeadline = Date().addingTimeInterval(15)
        while !vp.done && Date() < visDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard vp.done else { fatalError("plan: the window gate run did not finish") }
        // Codex review 08:5x, run on live stores with a reader that IGNORES cancellation and answers only when told to:
        // hiding cancels the read in flight and its late answer (success or failure) never lands; reappearing while it
        // drains starts exactly one read after it, never two at once; a caller's cancel frees the page; and at midnight a
        // visible page redraws with no read.
        @MainActor final class Gate {
            var calls = 0; var active = 0; var most = 0; var open: Set<Int> = []; var fails: Set<Int> = []; var done = false
        }
        let answer: @Sendable (Int) -> PlanPane = { n in
            PlanPane(protocolVersion: planPane.protocolVersion, now: planPane.now, readAt: "2026-11-17T0\(n):00:00.000Z", closest: planPane.closest, others: planPane.others, lines: planPane.lines)
        }
        let gate = Gate()
        let held = PlanRulerStore(read: { _ in
            gate.calls += 1; let n = gate.calls; gate.active += 1; gate.most = max(gate.most, gate.active)
            defer { gate.active -= 1 }
            // Ignores cancellation on purpose (a cancelled Task.sleep would return at once and spin the main actor).
            while !gate.open.contains(n) { await withCheckedContinuation { c in DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { c.resume() } } }
            if gate.fails.contains(n) { throw CocoaError(.fileReadUnknown) }
            return answer(n)
        })
        held.uncoverGap = 0 // the cap has its own run below; this one is about ownership
        Task { @MainActor in
            // Waits are inline loops, not a helper taking a closure: Swift 6 refused to send the main-actor condition
            // closure to an async local function (block 1, 10:13, eight "sending main actor-isolated value" errors).
            func still(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            // 1. Visible reads (read 1); hidden cancels it: not loading at once, and its late success never lands.
            held.setVisible(true); for _ in 0..<400 where !(gate.calls == 1 && held.loading) { await still(0.005) }; guard gate.calls == 1 && held.loading else { fatalError("plan: the first visible change did not read") }
            held.setVisible(false)
            guard !held.loading else { fatalError("plan: hiding left the page reading") }
            gate.open.insert(1); for _ in 0..<400 where !(gate.active == 0) { await still(0.005) }; guard gate.active == 0 else { fatalError("plan: read 1 did not drain") }; await still(0.05)
            guard held.pane == nil, !held.failed, !held.loading, gate.calls == 1 else { fatalError("plan: a read cancelled by hiding published (\(String(describing: held.pane?.readAt)))") }
            // 2. Visible (read 2), hidden, visible again at once: one successor waits for read 2 to drain, never beside it.
            held.setVisible(true); for _ in 0..<400 where !(gate.calls == 2) { await still(0.005) }; guard gate.calls == 2 else { fatalError("plan: hidden then visible did not read") }
            held.setVisible(false); held.setVisible(true)
            guard held.loading, gate.calls == 2 else { fatalError("plan: reappearing while a read drains dropped its read or overlapped (\(gate.calls))") }
            gate.fails.insert(2); gate.open.insert(2)
            for _ in 0..<400 where !(gate.calls == 3) { await still(0.005) }; guard gate.calls == 3 else { fatalError("plan: no single read after the cancelled one drained") }
            guard held.pane == nil, !held.failed, gate.most == 1 else { fatalError("plan: the cancelled read's failure landed, or two reads ran at once (\(gate.most))") }
            gate.open.insert(3); for _ in 0..<400 where !(held.pane?.readAt == answer(3).readAt && !held.loading) { await still(0.005) }; guard held.pane?.readAt == answer(3).readAt && !held.loading else { fatalError("plan: the successor did not land") }
            guard gate.calls == 3, gate.most == 1 else { fatalError("plan: more than one successor (\(gate.calls))") }
            // 3. A caller's cancel (Refresh's task cancelled): the page stops reading at once and the late answer never lands.
            let refresh = Task { @MainActor in await held.load(refresh: true) }
            for _ in 0..<400 where !(gate.calls == 4) { await still(0.005) }; guard gate.calls == 4 else { fatalError("plan: Refresh did not read") }
            refresh.cancel(); for _ in 0..<400 where !(!held.loading) { await still(0.005) }; guard !held.loading else { fatalError("plan: a cancelled Refresh left the page reading") }
            gate.open.insert(4); for _ in 0..<400 where !(gate.active == 0) { await still(0.005) }; guard gate.active == 0 else { fatalError("plan: read 4 did not drain") }; await still(0.05)
            guard held.pane?.readAt == answer(3).readAt, !held.failed else { fatalError("plan: a cancelled Refresh published") }
            // 4. Hidden with nothing in flight: no read, no wake.
            held.setVisible(false); await still(0.1)
            guard gate.calls == 4 else { fatalError("plan: hiding read") }
            gate.done = true
        }
        let gateDeadline = Date().addingTimeInterval(15)
        while !gate.done && Date() < gateDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard gate.done else { fatalError("plan: the cancellation run did not finish") }
        // Midnight while visible: the clock starts 0.4 s before the next local midnight. One read on appearing, then one
        // redraw just after midnight (the page's time moves past it, so "Read 11:59 PM." becomes "Read yesterday …"), no read.
        @MainActor final class Night { var calls = 0; var done = false }
        let night = Night()
        let midnight = PlanRulerPresentation.nextMidnight(after: Date().addingTimeInterval(86_400))
        let start = Date()
        let late = PlanRulerStore(read: { _ in night.calls += 1; return planPane })
        late.clock = { midnight.addingTimeInterval(-0.4 + Date().timeIntervalSince(start)) }
        Task { @MainActor in
            late.setVisible(true)
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard night.calls == 1, late.now < midnight else { fatalError("plan: the midnight store did not read once before midnight") }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard late.now >= midnight else { fatalError("plan: a visible page did not redraw at midnight (\(late.now) < \(midnight))") }
            guard night.calls == 1 else { fatalError("plan: the midnight redraw read (\(night.calls))") }
            late.setVisible(false)
            night.done = true
        }
        let nightDeadline = Date().addingTimeInterval(6)
        while !night.done && Date() < nightDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard night.done else { fatalError("plan: the midnight run did not finish") }
        // Lead 09:0x (Q1's advisory, now a rule): at most one helper read a minute from uncovering (0.6 s here). A window
        // flickering in and out of view right after a read that answered starts nothing more; one whose read was cancelled
        // by hiding reads once after the minute, never sooner and never twice, however often it flickers meanwhile.
        @MainActor final class Flick { var calls = 0; var open: Set<Int> = []; var active = 0; var most = 0; var done = false }
        let fl = Flick()
        let quick = PlanRulerStore(read: { _ in fl.calls += 1; return planPane })
        quick.uncoverGap = 0.6
        let slow = PlanRulerStore(read: { _ in
            fl.calls += 1; let n = fl.calls; fl.active += 1; fl.most = max(fl.most, fl.active)
            defer { fl.active -= 1 }
            while !fl.open.contains(n) { await withCheckedContinuation { c in DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { c.resume() } } }
            return answer(n)
        })
        slow.uncoverGap = 0.6
        Task { @MainActor in
            func settle(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            quick.setVisible(true); await settle(0.1)
            guard fl.calls == 1 else { fatalError("plan: the first uncover did not read (\(fl.calls))") }
            for _ in 0..<5 { quick.setVisible(false); quick.setVisible(true); await settle(0.02) }
            await settle(0.9)
            guard fl.calls == 1 else { fatalError("plan: a flickering window spawned a read inside the minute after one that answered (\(fl.calls))") }
            quick.setVisible(false); await settle(0.1); quick.setVisible(true); await settle(0.1)
            guard fl.calls == 2 else { fatalError("plan: an uncover after the minute did not read (\(fl.calls))") }
            quick.setVisible(false)
            // The held store: read 3 starts, hiding cancels it, uncovering inside the minute puts one read off until after it.
            fl.calls = 2
            slow.setVisible(true); await settle(0.05)
            guard fl.calls == 3 else { fatalError("plan: the held store did not read on uncover (\(fl.calls))") }
            slow.setVisible(false); slow.setVisible(true); await settle(0.1)
            fl.open.insert(3); await settle(0.1) // the cancelled read finishes (and reschedules the wake) meanwhile
            slow.setVisible(false); slow.setVisible(true); await settle(0.2)
            guard fl.calls == 3, slow.pane == nil else { fatalError("plan: a flickering window spawned a read inside the minute, or a cancelled read landed (\(fl.calls))") }
            fl.open.insert(4)
            for _ in 0..<300 where slow.pane == nil { await settle(0.01) }
            guard fl.calls == 4, fl.most == 1, slow.pane?.readAt == answer(4).readAt else { fatalError("plan: no single read after the minute for an uncover whose read was cancelled (\(fl.calls))") }
            await settle(0.8)
            guard fl.calls == 4 else { fatalError("plan: the put-off read ran twice (\(fl.calls))") }
            slow.setVisible(false)
            fl.done = true
        }
        let flDeadline = Date().addingTimeInterval(12)
        while !fl.done && Date() < flDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard fl.done else { fatalError("plan: the uncover cap run did not finish") }
        print("PASS: plan uncover cap: a flickering window starts no read inside the minute after one that answered; a cancelled one reads once after the minute, never twice")
        print("PASS: plan cancellation: hiding cancels the read in flight and its late success or failure never lands; reappearing while it drains reads once after it, never two at once; a cancelled Refresh frees the page and never publishes")
        print("PASS: plan midnight: a visible page redraws just after midnight with no read")
        print("PASS: plan window gate: one read per hidden-to-visible change, none on a repeat; one read at a pause end while visible, none when hidden")
        print("PASS: plan store executed: an ordinary trigger in flight is answered by that read; Refresh follows it once, never beside it; a failed read keeps nothing; offscreen never reads")
        print("PASS: plan ruler heights: closed \(closedHeight) pt everywhere; open, failed and reading equal at each width and theme")
        print("PASS: plan Cursor line (server 7.0.45 output, switched on) decodes, is the closest, draws its ruler, and keeps the closed row's height")
        print("PASS: plan Claude orange: bar paint: each provider's open and closed bar matches an independent same-path rendered fresh/.55-older/native-danger control in Amber/Espresso and light/dark; unused rails remain unchanged; pane heights stable")
        print("PASS: plan four rows (server 7.0.54): open, reading and a failed read are one exact height, as is a pane whose rows and estimates wrap; an ended pause renders")
        for dark in [false, true] {
            let detail = SessionUsageInspector(title: "Saturday, Oct 24, 2026", rows: rows.filter { $0.day == month + "-24" }, excludingCacheReads: false, measure: .tokens,
                isPeriod: true, canGoEarlier: true, canGoLater: false, comparison: nil, onStep: { _ in }, onClear: {}, onInspectDay: { _ in })
            let host = NSHostingView(rootView: detail.frame(width: 320).background(COSPalette.panel).cosControlTheme())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: 320, height: 620)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("inspector bitmap unavailable") }
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("usage-inspector-\(dark ? "dark" : "light").png"))
        }
        // Render the actual chart overlay with a selected hover period, without sending any event.
        let zone = TimeZone(identifier: "America/Chicago")!
        let calendar = SessionUsagePresentation.reportingCalendar(zone)
        let chartRows = rows.filter { $0.day.hasPrefix(month) }
        let chartPoints = chartRows.map { row in
            SessionUsageView.Point(date: SessionUsagePresentation.noon(of: row.day, calendar: calendar)!, series: row.model, tokens: row.counts.total, usd: row.estimatedUSD, key: row.day)
        }
        for dark in [false, true] {
          // Pointer x in the 756 pt chart: the right-edge case must flip the padded card left of the pointer.
          for (lines, hover, x) in [(false, "-24", 560.0), (true, "-24", 560.0), (true, "-03", 60.0), (false, "-25", 720.0)] {
            let chart = SessionUsageChart(points: chartPoints, rows: chartRows, monthly: false, costChart: false,
                excludeCacheReads: false, timeZone: zone, inspectedPeriod: .constant(nil), initialHover: month + hover, lineChart: lines, initialHoverX: CGFloat(x))
            let host = NSHostingView(rootView: chart.padding(22).frame(width: 800, height: 480, alignment: .top).background(COSPalette.panel).cosControlTheme())
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 800, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); host.appearance = window.appearance
            window.contentView = host; host.frame = NSRect(x: 0, y: 0, width: 800, height: 480)
            let until = Date().addingTimeInterval(1)
            while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); host.layoutSubtreeIfNeeded() }
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("chart overlay bitmap unavailable") }
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("usage-chart-hover-\(dark ? "dark" : "light")-\(lines ? "lines" : "bars")\(hover).png"))
            window.close()
          }
        }
        print(only.map { "PASS: offscreen renders of \($0.sorted().joined(separator: ", ")) only" } ?? "PASS: offscreen light/dark Usage renders at 760, 800 and 1200 points, including first load/empty/error/backfill/reversed dates/API/cache/day/slice/sort/history-inspect/paused/long calendar states")
    }
}

/// Server 7.0.45 with COS_CURSOR_PLAN_USAGE=1: planPane() output (claude-server cursor-plan.ts + plan-pane.ts, U1 2026-11-14),
/// Cursor Auto 97% of a Nov 1 to Dec 1 billing period. Generated by the server code, pasted byte for byte.
let cursorFixture = #"""
{"protocolVersion":1,"now":"2026-11-14T16:03:55.000Z","readAt":"2026-11-14T16:03:55.000Z","closest":"cursor","others":"Claude read failed. Codex 96% used.","lines":[{"provider":"claude","name":"Claude","readAt":null,"lastGoodAt":null,"reason":"no_limits","estimate":null,"usedPct":null,"gonePct":null,"windowStart":null,"resetsAt":null,"state":"failed","windowWords":"Week not known","short":"Read failed, refused by Claude","shortLong":"Read failed, refused by Claude","long":"Read failed: refused by Claude. No number is shown until a read succeeds.","quiet":"Claude read failed"},{"provider":"codex","name":"Codex","readAt":"2026-11-14T16:03:55.000Z","lastGoodAt":"2026-11-14T16:03:55.000Z","reason":null,"estimate":{"text":"At this week's average pace, Codex reaches its limit about 4:30 PM, before it resets tonight 10:31 PM.","arithmetic":"Worked out from 96% used in 6 days 11.5 hours of 7 days, about 0.6% an hour."},"usedPct":96,"gonePct":92.6,"windowStart":"2026-11-08T04:31:03.000Z","resetsAt":"2026-11-15T04:31:03.000Z","state":"fresh","windowWords":"Nov 7, 10:31 PM to Nov 14, 10:31 PM","short":"96% used, resets tonight","shortLong":"96% used, resets tonight 10:31 PM","long":"96% used. 93% of the week gone.","quiet":"Codex 96% used"},{"provider":"cursor","name":"Cursor","readAt":"2026-11-14T16:03:55.000Z","lastGoodAt":"2026-11-14T16:03:55.000Z","reason":null,"estimate":{"text":"At this billing period's average pace, Cursor reaches its limit about 8:00 PM, before it resets Dec 1, 2:00 AM.","arithmetic":"Worked out from 97% used in 13 days 8 hours of 30 days, about 0.3% an hour."},"usedPct":97,"gonePct":44.5,"windowStart":"2026-11-01T08:00:00.000Z","resetsAt":"2026-12-01T08:00:00.000Z","state":"fresh","windowWords":"Nov 1, 2:00 AM to Dec 1, 2:00 AM","short":"97% used, resets Dec 1","shortLong":"97% used, resets Dec 1, 2:00 AM","long":"97% used. The bar is the Auto bucket, the higher of the two (API 10%). Total used: 41%. 45% of the billing period gone.","quiet":"Cursor 97% used"}]}
"""#

/// Server 7.0.54 (claude/server-claude-usage-feed 02ca80a1): planPane() at 2026-11-17 07:15 CST with the Claude Desktop
/// reading of that morning, Claude CLI paused until 7:50 AM (with its until), Codex 30%, Cursor off. Pasted byte for byte.
let fourFixture = #"""
{"protocolVersion":1,"now":"2026-11-17T13:15:00.000Z","readAt":"2026-11-17T13:15:00.000Z","closest":"claude_desktop","others":"Claude CLI paused. Codex 30% used. Cursor no plan reading.","lines":[{"provider":"claude","name":"Claude CLI","readAt":"2026-11-16T22:26:32.000Z","lastGoodAt":"2026-11-16T22:26:32.000Z","reason":"unknown_shape","estimate":null,"until":"2026-11-17T13:50:00.000Z","usedPct":null,"gonePct":null,"windowStart":null,"resetsAt":null,"state":"paused","windowWords":"Week not known","short":"Paused until today 7:50 AM","shortLong":"Paused until today 7:50 AM","long":"Paused until today 7:50 AM. COS waits before asking Claude CLI again, so a failing read is not repeated. The last read: an answer COS cannot read. No number is shown until a read succeeds.","quiet":"Claude CLI paused"},{"provider":"claude_desktop","name":"Claude Desktop","readAt":"2026-11-17T13:15:00.000Z","lastGoodAt":"2026-11-17T13:15:00.000Z","reason":null,"estimate":{"text":"At this week's average pace, Claude Desktop reaches its limit about tomorrow 3:00 PM, before it resets Mon 2:00 AM.","arithmetic":"Worked out from 48% used in 1 day 5 hours of 7 days, about 2% an hour."},"until":null,"usedPct":48,"gonePct":17.4,"windowStart":"2026-11-16T08:00:00.197Z","resetsAt":"2026-11-23T08:00:00.197Z","state":"fresh","windowWords":"Nov 16, 2:00 AM to Nov 23, 2:00 AM","short":"48% used, resets Mon","shortLong":"48% used, resets Mon 2:00 AM","long":"48% used. 17% of the week gone. Ultra plan. Also Weekly · Fable 27%.","quiet":"Claude Desktop 48% used"},{"provider":"codex","name":"Codex","readAt":"2026-11-17T13:15:00.000Z","lastGoodAt":"2026-11-17T13:15:00.000Z","reason":null,"estimate":{"text":"At this week's average pace, Codex stays under its limit until it resets Thu 10:31 PM.","arithmetic":"Worked out from 30% used in 4 days 8.5 hours of 7 days, about 0.3% an hour."},"until":null,"usedPct":30,"gonePct":62.3,"windowStart":"2026-11-13T04:31:03.000Z","resetsAt":"2026-11-20T04:31:03.000Z","state":"fresh","windowWords":"Nov 12, 10:31 PM to Nov 19, 10:31 PM","short":"30% used, resets Thu","shortLong":"30% used, resets Thu 10:31 PM","long":"30% used. 62% of the week gone.","quiet":"Codex 30% used"},{"provider":"cursor","name":"Cursor","readAt":null,"lastGoodAt":null,"reason":null,"estimate":null,"until":null,"usedPct":null,"gonePct":null,"windowStart":null,"resetsAt":null,"state":"no_plan","windowWords":"","short":"No plan reading","shortLong":"No plan reading","long":"No plan reading. Cursor does not report its plan to COS.","quiet":"Cursor no plan reading"}]}
"""#

/// The server's plan answer on 2026-11-14 (the same reading as the web harness and Tests/SessionUsageChecks.swift).
let planFixture = """
{"protocolVersion":1,"now":"2026-11-14T16:03:55.000Z","readAt":"2026-11-14T16:03:55.000Z","closest":"codex","others":"Claude read failed. Cursor no plan reading.","lines":[
{"provider":"claude","name":"Claude","state":"failed","usedPct":null,"gonePct":null,"windowWords":"Week not known","short":"Read failed, refused by Claude","shortLong":"Read failed, refused by Claude","long":"Read failed: refused by Claude. No number is shown until a read succeeds.","quiet":"Claude read failed","readAt":null,"estimate":null},
{"provider":"codex","name":"Codex","state":"fresh","usedPct":96,"gonePct":92.6,"windowWords":"Nov 7, 10:31 PM to Nov 14, 10:31 PM","short":"96% used, resets tonight","shortLong":"96% used, resets tonight 10:31 PM","long":"96% used. 93% of the week gone.","quiet":"Codex 96% used","readAt":"2026-11-14T16:03:55.000Z","estimate":{"text":"At this week's average pace, Codex reaches its limit about 4:30 PM, before it resets tonight 10:31 PM.","arithmetic":"Worked out from 96% used in 6 days 11.5 hours of 7 days, about 0.6% an hour."}},
{"provider":"cursor","name":"Cursor","state":"no_plan","usedPct":null,"gonePct":null,"windowWords":"","short":"No plan reading","shortLong":"No plan reading","long":"No plan reading. Cursor does not report its plan to COS.","quiet":"Cursor no plan reading","readAt":null,"estimate":null}]}
"""
