import AppKit
import Combine
import SwiftUI

/// 0.5.401 (Miles 2026-11-16, "typing is really slow when typing on messages via desktop"): keystroke to painted frame in the
/// COS chat, on a fixture chat of his shape (200 "Reply ready" cards from the feed plus thread entries; nothing of his), and
/// the box's behaviour checks. Compiled by Tests/run-drop-it-typing-paint.sh with the whole app, once per version, with one
/// line added to that version's copy of the thread getter: `typingThreadPasses += 1` (the count is the harness's, the app
/// carries no counter).
///
/// The pane sits under a parent that rebuilds it with fresh closures, as the window's 30-second frame clock does. The window
/// is borderless at -20000, never ordered in (the DropItRender pattern), so nothing reaches the screen.
nonisolated(unsafe) var typingThreadPasses = 0

/// The stand-in helper's answers and the held Ask, in one main-actor place the stubs read.
@MainActor final class TypingFixture {
    var feedBody = ""
    var history = ""
    var quietHistory = ""
    var holdAsks = false
    var held: CheckedContinuation<Void, Never>?
}

@MainActor final class TypingHost: ObservableObject {
    @Published var tick = 0
    @Published var shown = true
    /// A session name that arrives later (the window's session lists), for the card-title hook where the tree has one.
    var name: String?
}

struct TypingHostView: View {
    @ObservedObject var host: TypingHost
    let store: DropItStore
    let prep: MeetingPrepStore
    let day: Date
    var hooks: DropItComposerHooks {
        var hooks = DropItComposerHooks()
        #if T1_CARD_TITLES
        let name = host.name
        hooks.cardTitle = { item in name.map { $0 + " " + item.id.suffix(3) } ?? item.title }
        #endif
        return hooks
    }
    var body: some View {
        let tick = host.tick
        Group {
            if host.shown {
                DropItChatPane(store: store, prep: prep, hooks: hooks, onAllMessages: { _ = tick }, onHistory: { _ = tick },
                               onOpen: { _, _ in _ = tick }, now: day, polls: false)
            } else {
                Color.clear
            }
        }
        .frame(width: 1000, height: 760)
        .cosControlTheme()
    }
}

@MainActor func pumpTyping(_ seconds: Double) { let end = Date().addingTimeInterval(seconds); while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }

@MainActor func textViews(in view: NSView) -> [MeetingAskComposerTextView] {
    (view as? MeetingAskComposerTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
}

@main struct DropItTypingPaint {
    @MainActor static func main() async {
        _ = NSApplication.shared
        let size = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 240
        let label = CommandLine.arguments.dropFirst(2).first ?? "?"
        let pings = min(200, size), entries = size - pings
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what); print("check FAILED: \(what)") } }

        // His shape, invented words: 200 feed pings, the rest thread entries.
        var cal = Calendar.current; cal.timeZone = TimeZone(identifier: "America/Chicago")!
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let start = Date(timeIntervalSince1970: 1_794_000_000)
        func ping(_ i: Int) -> String {
            let at = iso.string(from: start.addingTimeInterval(Double(i) * 600))
            return #"{"id":"fi_\#(String(format: "%032d", i))","kind":"ping","threadId":"t\#(i % 40)","createdAt":"\#(at)","readAt":"\#(at)","source":"cos","title":"Session \#(i % 9)","line":"Reply ready","links":[],"actions":[],"state":"live"}"#
        }
        func entry(_ i: Int) -> String {
            let at = iso.string(from: start.addingTimeInterval(Double(i) * 600 + 120))
            let job = String(format: "%08d-0000-4000-8000-%012d", i, i)
            return #"{"id":"t:\#(job)","at":"\#(at)","kind":"chat","question":"Fixture question \#(i)","answer":"Fixture answer \#(i), two short sentences of words. Then one more.","full":true,"status":"completed","clientJobId":"\#(job)","generation":1}"#
        }
        func answered(_ body: String) -> HelperResponse {
            try! JSONDecoder().decode(HelperResponse.self, from: Data((#"{"ok":true,"message":"x","details":{"transport":"answered","httpStatus":200,"# + body + "}}").utf8))
        }
        let fx = TypingFixture()
        fx.feedBody = #""items":["# + (0..<pings).map(ping).joined(separator: ",") + #"],"version":1,"more":false"#
        fx.history = #""protocol":1,"entries":["# + (0..<entries).map(entry).joined(separator: ",") + #"],"updated":[],"older":null,"newest":"c1","more":false"#
        fx.quietHistory = #""protocol":1,"entries":[],"updated":[],"newest":"c1","more":false"#
        let store = DropItStore(run: { args, _ in
            let op = args.count > 2 ? args[2] : ""
            switch op {
            case "feed": return answered(fx.feedBody)
            case "thread-history": let page = fx.history; fx.history = fx.quietHistory; return answered(page)
            default: throw CancellationError()
            }
        })
        store.historyOn = { true }
        store.askJob = { _, _, _, _, _ in
            if fx.holdAsks { await withCheckedContinuation { fx.held = $0 } }
            return .started(UUID().uuidString.lowercased())
        }
        let prep = MeetingPrepStore()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("typing-paint-\(UUID().uuidString)")
        prep.journalRoot = scratch.appendingPathComponent("journal")
        prep.run = { _, _ in throw CancellationError() }

        let host = TypingHost()
        let hosting = NSHostingView(rootView: TypingHostView(host: host, store: store, prep: prep, day: cal.startOfDay(for: start.addingTimeInterval(Double(size) * 600))))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1000, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 1000, height: 760)
        pumpTyping(1.5)
        check(store.items.count == pings && store.threadEntries.count == entries, "[fixture] the chat loaded \(pings) cards and \(entries) thread entries (got \(store.items.count), \(store.threadEntries.count))")
        guard let field = textViews(in: hosting).first else { print("typing paint FAILED: no message box"); exit(1) }
        check(window.makeFirstResponder(field), "[focus] the message box takes focus")
        var made: Set<ObjectIdentifier> = [ObjectIdentifier(field)]
        func current() -> MeetingAskComposerTextView? { textViews(in: hosting).first }
        func settle() { CATransaction.flush(); hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded(); RunLoop.main.run(until: Date()) }
        let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!

        // Keystroke to painted frame, 50 keys.
        settle()
        var times: [Double] = []
        typingThreadPasses = 0
        for i in 0..<50 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            field.insertText(i % 6 == 5 ? " " : "a", replacementRange: field.selectedRange())
            settle()
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
        }
        let perKey = Double(typingThreadPasses) / 50
        pumpTyping(0.3)
        check(field.string.count == 50 && store.composerDraft == field.string, "[keys] all 50 keys reached the box and the store (box \(field.string.count), store \(store.composerDraft.count))")
        if let now = current() { made.insert(ObjectIdentifier(now)) }

        // At rest: three polls that read the same chat, then three rebuilds by the parent (the frame clock's way).
        typingThreadPasses = 0
        for _ in 0..<3 { await store.loadFeed(); pumpTyping(0.2) }
        let pollPasses = typingThreadPasses
        typingThreadPasses = 0
        for _ in 0..<3 { host.tick += 1; pumpTyping(0.2) }
        let clockPasses = typingThreadPasses
        #if T1_CARD_TITLES
        // A name that arrives later (the window redraws with new session lists) reaches the cards, which the window no longer
        // rebuilds: the pane hands the headings over as a value.
        typingThreadPasses = 0
        host.name = "Fixture session"; host.tick += 1; pumpTyping(0.3)
        check(typingThreadPasses >= 1, "[card title] a session name that arrives later redraws the cards (thread passes \(typingThreadPasses))")
        typingThreadPasses = 0
        host.tick += 1; pumpTyping(0.3)
        check(typingThreadPasses == clockPasses, "[card title] the same names on the next rebuild leave the cards as a plain rebuild does")
        #endif

        // Focus and the words hold through a real change, a parent rebuild, an attachment and a dictated insert.
        fx.feedBody = #""items":["# + (0...pings).map(ping).joined(separator: ",") + #"],"version":2,"more":false"#
        await store.loadFeed(); pumpTyping(0.3)
        check(store.items.count == pings + 1, "[poll change] a new card arrives")
        host.tick += 1; pumpTyping(0.3)
        let file = scratch.appendingPathComponent("notes.txt")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try? Data("fixture".utf8).write(to: file)
        store.attach([(file, "notes.txt")]); pumpTyping(0.5)
        check(store.attachments.count == 1, "[attachments] a file joins the box")
        let typed = field.string
        field.setSelectedRange(NSRange(location: (typed as NSString).length, length: 0))
        field.setAccessibilitySelectedText(" by voice")
        pumpTyping(0.3)
        check(field.string == typed + " by voice" && store.composerDraft == field.string, "[dictation] text set the way Mac dictation sets it (AX selected text) reaches the box and the store")
        if let now = current() { made.insert(ObjectIdentifier(now)) }
        check(made.count == 1 && current() === field, "[focus] one message box across keys, polls, a rebuild, a file and dictation (made \(made.count))")
        check(window.firstResponder === field, "[focus] the box keeps focus through all of it")
        store.removeAttachment(store.attachments[0].id); pumpTyping(0.3)

        // Send clears only the words it sent: an Ask held while more is typed keeps the new words; an Ask with no change clears.
        field.selectAll(nil); field.insertText("first", replacementRange: field.selectedRange()); pumpTyping(0.2)
        fx.holdAsks = true
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        for _ in 0..<200 where fx.held == nil { pumpTyping(0.01) }
        check(fx.held != nil, "[send] Return asks")
        field.insertText(" more", replacementRange: NSRange(location: (field.string as NSString).length, length: 0)); pumpTyping(0.2)
        fx.holdAsks = false; fx.held?.resume(); fx.held = nil
        pumpTyping(0.6)
        check(field.string == "first more" && store.asks.count == 1, "[send] words typed while the Ask was starting stay in the box (box \"\(field.string)\")")
        field.selectAll(nil); field.insertText("second", replacementRange: field.selectedRange()); pumpTyping(0.2)
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        pumpTyping(0.8)
        check(field.string.isEmpty && store.composerDraft.isEmpty && store.asks.count == 2, "[send] an Ask with no change clears the box and the store's copy")

        // The words come back after the box leaves and returns (the chat closing, or prep), from the store.
        field.insertText("kept words", replacementRange: field.selectedRange()); pumpTyping(0.2)
        host.shown = false; pumpTyping(0.4)
        check(store.composerDraft == "kept words", "[draft] leaving keeps the words in the store")
        store.composerDraft = "from prep"
        host.shown = true; pumpTyping(1.0)
        check(current()?.string == "from prep", "[draft] the box comes back with the store's words (prep closing writes them there)")

        times.sort()
        let median = times[times.count / 2], p95 = times[Int(Double(times.count) * 0.95)], worst = times.last!
        print(String(format: "typing paint %@ N=%d (%d cards, %d thread entries): thread passes per key %.2f, keystroke to paint median %.2f ms, p95 %.2f ms, max %.2f ms (50 keys); at rest: thread passes %d over 3 unchanged polls, %d over 3 parent rebuilds; message box made %d time(s)",
                     label, size, pings, entries, perKey, median, p95, worst, pollPasses, clockPasses, made.count))
        window.contentView = nil; window.close()
        try? FileManager.default.removeItem(at: scratch)
        if failures.isEmpty { print("typing paint checks \(label): all passed") } else { print("typing paint checks \(label): \(failures.count) FAILED"); exit(1) }
    }
}
