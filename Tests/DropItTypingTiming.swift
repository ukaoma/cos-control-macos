import Combine
import Foundation

/// 0.5.401 (Miles 2026-11-16, "typing is really slow when typing on messages via desktop"): what one keystroke costs in the
/// COS chat, before and after, on a fixture chat of his size (300 note cards plus 100 chats; nothing of his). Compiled by
/// Tests/run-drop-it-typing-timing.sh against DropIt.swift and Models.swift alone: once against 0.5.400's DropIt.swift (as installed)
/// (the view's old per-pass work), once against this branch with -D T1_AFTER (the new per-pass work).
///
/// It measures the chat pane's data work per body pass, done the way DropItChatPane.thread does it in each version, and
/// counts body passes per keystroke as 1 (the pane's own @State draft) plus every change the store announces when the
/// keystroke's words are copied into composerDraft. SwiftUI layout and drawing are NOT in this number; they scale with
/// the same passes and the same eager row count, and are measured in the full native suite or on his Mac.
@main struct DropItTypingTiming {
    @MainActor static func main() async {
        let notes = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 300
        let chats = notes / 3
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Chicago")!
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let start = Date(timeIntervalSince1970: 1_794_000_000)
        func row(_ id: String, _ kind: String, _ thread: Int, _ at: Date, _ source: String, _ line: String) -> String {
            let stamp = iso.string(from: at)
            return #"{"id":"\#(id)","kind":"\#(kind)","threadId":"t\#(thread)","createdAt":"\#(stamp)","readAt":"\#(stamp)","source":"\#(source)","line":"\#(line)","links":[],"actions":[],"state":"live"}"#
        }
        var rows: [String] = []
        for i in 0..<notes { rows.append(row("n\(i)", i % 2 == 0 ? "followup" : "ping", i % 150, start.addingTimeInterval(Double(i) * 900), "cos", "Claude has a reply ready.")) }
        for i in 0..<chats { rows.append(row("c\(i)", "drop", i % 150, start.addingTimeInterval(Double(i) * 2700 - 60), "mac", "chat words \(i)")) }
        let body = #"{"ok":true,"message":"x","details":{"transport":"answered","httpStatus":200,"items":["# + rows.joined(separator: ",") + #"],"version":1,"more":false}}"#
        let feed = try! JSONDecoder().decode(HelperResponse.self, from: Data(body.utf8))
        let store = DropItStore(run: { args, _ in
            if args.count > 2, args[2] == "feed" { return feed }
            throw CancellationError()
        })
        await store.loadFeed()
        let now = start.addingTimeInterval(Double(notes) * 900)
        guard store.items.count == notes + chats else { print("timing FAILED: fixture loaded \(store.items.count) items"); exit(1) }

        // One body pass of the chat's thread, as each version's view code does it.
        func pass() -> Int {
            #if T1_AFTER
            let items = store.chatItems
            let drops = DropIt.quoteIndex(store.items)
            var cards = 0
            if store.loaded && items.isEmpty { cards -= 1 }
            for r in DropIt.rows(items, firstNew: nil, newCount: 0, now: now) {
                if case .item(let item) = r, item.kind != "ask", !item.fromYou { if DropIt.quote(for: item, drops: drops) != nil { cards += 1 } }
            }
            _ = items.map { $0.id + $0.line }
            return cards
            #else
            var cards = 0
            if store.loaded && store.chatItems.isEmpty { cards -= 1 }
            for r in DropIt.rows(store.chatItems, firstNew: nil, newCount: 0, now: now) {
                if case .item(let item) = r, item.kind != "ask", !item.fromYou { if DropIt.quote(for: item, in: store.items) != nil { cards += 1 } }
            }
            _ = store.chatItems.map { $0.id + $0.line }
            return cards
            #endif
        }

        // Body passes per keystroke: the pane's @State change, plus each change the store announces for composerDraft.
        var announced = 0
        let watch = store.objectWillChange.sink { _ in announced += 1 }
        store.composerDraft = "A"
        let passes = 1 + announced
        watch.cancel()

        _ = pass()   // warm up
        var times: [Double] = []
        var quoted = 0
        for _ in 0..<40 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<passes { quoted = pass() }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
        }
        times.sort()
        let median = times[times.count / 2], p95 = times[Int(Double(times.count) * 0.95)]
        #if T1_AFTER
        let label = "AFTER"
        #else
        let label = "BEFORE"
        #endif
        print("typing timing \(label): chat \(store.items.count) items (\(notes) note cards, \(chats) chats), quoted cards \(quoted), body passes per keystroke \(passes), data work per keystroke median \(String(format: "%.2f", median)) ms, p95 \(String(format: "%.2f", p95)) ms (40 keystrokes)")
    }
}
