#!/usr/bin/env python3
"""Live-call link on the Mac (0.5.403, Miles 2026-11-17 08:29, "a link to the live call"): the view and window wiring the
contract cannot execute, pinned on code with comments stripped.

    python3 Tests/live-link-pins.py <worktree>

The grammar, the fixed label and the self-URL rule execute in Tests/MarkdownContract.swift. These pins hold the rest:
only COS's two answer views route links; the cache keeps routed and plain runs apart; a `cos-route:` link never reaches the
system opener; the window checks the setting, reads the live list once, then opens Meetings with the way back. Each failure
names its behaviour in brackets.
"""
import sys, pathlib

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
fails = []
def need(ok, label):
    if not ok:
        fails.append(label)

def strip(text):
    return "\n".join(l for l in text.split("\n") if not l.strip().startswith("//") and not l.strip().startswith("///"))

def in_order(text, *parts):
    at = -1
    for part in parts:
        i = text.find(part, at + 1)
        if i < 0 or i <= at:
            return False
        at = i
    return True

def block(text, start, end):
    i = text.find(start)
    if i < 0:
        return ""
    j = text.find(end, i + len(start))
    return text[i:j if j > 0 else len(text)]

src = root / "Sources"
md = strip((src / "COSMarkdown.swift").read_text())
views = strip((src / "DropItViews.swift").read_text())
win = strip((src / "ActivityWindow.swift").read_text())
others = {p.name: strip(p.read_text()) for p in src.glob("*.swift")}

# Opt-in: COS's own answers only.
routing_sets = sum(t.count(".environment(\\.cosMarkdownRouting") for t in others.values())
need(views.count(".environment(\\.cosMarkdownRouting, answerRouting)") == 2 and routing_sets == 2,
     "[opt-in] cosMarkdownRouting is set exactly twice in Sources, both in DropItViews on COS's answer views (%d set)" % routing_sets)
need(views.count("COSMarkdownView(text: LensAnswerStructure.structure(answer))") == 2,
     "[opt-in] the COS chat still has exactly two answer views (a thread entry and a local Ask card)")
for line in views.split("\n"):
    if ".environment(\\.cosMarkdownRouting, answerRouting)" in line:
        pass
answer_sites = [i for i, l in enumerate(views.split("\n")) if "COSMarkdownView(text: LensAnswerStructure.structure(answer))" in l]
lines = views.split("\n")
need(all(i + 1 < len(lines) and ".environment(\\.cosMarkdownRouting, answerRouting)" in lines[i + 1] for i in answer_sites),
     "[opt-in] each answer view carries the routing on its own next line, not a container that also holds session text")
need("private var answerRouting: COSMarkdownRouting { COSMarkdownRouting(selfAPI: actions.hooks.selfAPI()) }" in views,
     "[opt-in] the answer routing takes this Mac's server address from the window's hooks")

# The text and its cache.
text_view = block(md, "struct COSMarkdownText: View {", "\n}\n")
need("@Environment(\\.cosMarkdownRouting) private var routing" in text_view
     and "COSMarkdownInlineCache.attributed(text, italicSize: bodySize, routing: routing)" in text_view,
     "[text] COSMarkdownText reads the routing and hands it to the inline cache")
need("COSMarkdownParser.inline(text, routes: routing != nil, selfAPI: routing?.selfAPI)" in md,
     "[text] the inline renderer passes the routing to the parser (routes only when set)")
cache = block(md, "enum COSMarkdownInlineCache {", "\n}\n")
need("let key = Self.key(text, italicSize: italicSize, routing: routing)" in cache
     and "COSMarkdownInline.attributed(text, italicSize: italicSize, routing: routing)" in cache,
     "[cache] the cache keys and builds with the routing")
need('guard let routing else { return "\\(italicSize ?? 0)|" + text }' in cache
     and 'return "\\(italicSize ?? 0)r\\(api.utf8.count):\\(api)|" + text' in cache,
     "[cache] an unrouted key keeps its old form and a routed key carries r, the address's length and the address")

# The open action: a route never reaches the system.
action = block(views, "private func routeAction(_ url: URL) -> OpenURLAction.Result {", "\n    }\n")
need("thread.environment(\\.openURL, OpenURLAction { url in routeAction(url) })" in views,
     "[open] the thread sets its own open action")
need(in_order(action,
              "guard url.scheme?.lowercased() == ControlRoute.scheme else { return .systemAction }",
              "guard let route = ControlRoute.parse(url) else { store.line = DropIt.routeUnknownLine; return .discarded }",
              "let open = actions.hooks.openRoute",
              "Task { @MainActor in if let line = await open(route) { store.line = line } }",
              "return .handled"),
     "[open] any-case cos-route: unparsable is discarded with a line; parsed goes to the window and is handled")
need(action.count(".systemAction") == 1,
     "[open] the only .systemAction is the non-route guard (%d found)" % action.count(".systemAction"))
need("NSWorkspace" not in action and "openURL(" not in action.replace("OpenURLAction", ""),
     "[open] the route action never calls a system opener")

# The window.
route = block(win, "func dropItOpenRoute(_ route: ControlRoute) async -> String? {", "\n    }\n")
need(in_order(route,
              "case .liveMeeting(let id):",
              "guard model.liveTranscriptEnabled else { return DropIt.routeLiveOffLine }",
              "dropItRouteRequest += 1",
              "let request = dropItRouteRequest",
              "await model.pollLiveTranscriptOnce()",
              "guard request == dropItRouteRequest, section == .messages, model.dropItChatRouteActive, !showingSettings else { return nil }",
              "guard model.liveTranscriptEnabled else { return DropIt.routeLiveOffLine }",
              "guard model.liveTranscriptReason == nil else { return DropIt.routeUncheckedLine }",
              "guard model.liveTranscriptRows.contains(where: { $0.sessionId == id && $0.phase == .live }) else { return DropIt.routeNotLiveLine }",
              "model.dropIt.line = nil",
              "todayOpen(.liveView(id))",
              "dropItCameBack = DropIt.cameBack",
              "return nil"),
     "[window] setting first, one fresh read, unchecked or not live says so, else Meetings on that meeting with the way back")
need(route.count("pollLiveTranscriptOnce") == 1, "[window] exactly one read of the live list per tap")
# Codex 12:17: a read that finishes late (he moved, or tapped again) opens nothing and says nothing.
sel = block(win, "    private func select(_ requested: ActivitySection) {", "\n    }\n")
need("dropItRouteRequest += 1" in sel and "@State private var dropItRouteRequest = 0" in win,
     "[stale] any section change moves the route request on")
need(route.find("guard request == dropItRouteRequest") > route.find("await model.pollLiveTranscriptOnce()") > 0
     and route.find("guard request == dropItRouteRequest") < route.find("todayOpen(") ,
     "[stale] the newest-tap and still-in-the-chat check sits after the read and before anything opens")
need(action.count("store.line =") == 2 and "store.line = await" not in action,
     "[stale] the open action writes a line only when the window answers one, never a nil over a newer line")
need("openRoute: { route in await dropItOpenRoute(route) }," in win and "selfAPI: { model.status.apiURL })" in win,
     "[window] the chat's hooks carry the route opener and this Mac's server address")
live_view = block(win, "case .liveView(let id):", "case .messages")
need(in_order(live_view, "select(.meetings)", "model.openLiveTranscript(id)"),
     "[window] todayOpen still switches to Meetings before it opens the live view (0.5.313)")

# Words: plain, final, no dashes or arrows.
drop = (src / "DropIt.swift").read_text()
for name, words in [("routeLiveOffLine", "Live meetings are off in Settings."),
                    ("routeNotLiveLine", "That meeting is not live now."),
                    ("routeUncheckedLine", "COS could not check the live meeting. Try again."),
                    ("routeUnknownLine", "That link does not open anything in COS Control.")]:
    need('static let %s = "%s"' % (name, words) in drop, "[words] %s reads %r" % (name, words))
    need(not any(c in words for c in "—–→"), "[words] %s has no dash or arrow" % name)

if fails:
    for f in fails:
        print("live-link pin FAILED: " + f)
    sys.exit(1)
print("PASS live-call link wiring (opt-in, cache, open action, window, words)")
