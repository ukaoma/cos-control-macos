#!/usr/bin/env python3
"""0.5.372 Drop it P2 wiring pins: the source text that ties the Mac half together. Usage: drop-it-p2-pins.py <repo>.
Prints "drop it p2 pins: N passed"."""
import plistlib, re, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(p): return (root / p).read_text(encoding="utf-8")
views, model, catalog, p2, release = read("Sources/Views.swift"), read("Sources/ControllerModel.swift"), read("Sources/SettingsHubCatalog.swift"), read("Sources/DropItP2.swift"), read("scripts/build-release.sh")
drop, chat, helper = read("Sources/DropIt.swift"), read("Sources/DropItViews.swift"), read("HelperSources/main.swift")
passed = 0
def need(ok, what):
    global passed
    if not ok: print("drop it p2 pin FAILED: " + what); sys.exit(1)
    passed += 1
need(views.count('if hubGroupShown("work.reach") {') == 1 and views.count("DropItReachRows(store: model.dropItP2)") == 1, "[settings card] the card mounts once, behind its gate")
need('case "work.reach": return model.status.dropIt.available && model.dropItP2.settings != nil' in views, "[settings gate] only while Drop it is on and the settings answered")
need(catalog.count('group: "work.reach"') == 17 and catalog.count('.init(id: "work.reach"') == 1, "[settings rows] seventeen rows in one group")
need(len(set(re.findall(r'\.init\("(REACH-\d\d)"', catalog))) == 17, "[settings rows] REACH-01 to REACH-17 once each")
need(model.count("dropItP2.start()") == 1, "[pump] the banner pump starts once")
need(model.count("meetingAudioNotifier.onOpenDropIt = ") == 1 and "func openDropItFromNotice()" in model, "[click] a COS chat notification opens the chat")
i, j = model.index('if response.notification.request.content.userInfo["cosChat"] != nil {'), model.index('guard let workID = response.notification.request.content.userInfo["workID"]')
need(i < j, "[click] a COS chat notification is routed before the Work one")
need("guard available() else { tick = 0; return }" in p2, "[off] nothing runs while Drop it is off")
need('"$ROOT/Sources/DropItP2.swift" "$ROOT/Sources/DropItP2Views.swift"' in release, "[source lists] the release build has both new files")
need('else if action.isServerAction { Task { await store.serverAction(item, action) } }' in chat, "[chat actions] reminder buttons reach the server")
need(chat.count("if dropTargeted { DropItDropSlot().id(DropItDropSlot.anchor) }") == 1 and chat.count("DropIt.dropZoneTarget") == 2
     and "Label(DropIt.dropZoneTarget" not in chat.split("struct DropItDropSlot")[0], "[drag over] the drop slot ends the chip row and no overlay label covers a chip")
need('"banners", "reminders", "p2", "p2-set"' in helper and 'case "p2-set":' in helper, "[helper] the four P2 ops")
# Keep the jump control outside the measured scroll viewport: it must never obscure an answer.
thread = chat[chat.index('    private var thread: some View {'):chat.index('\n    @ViewBuilder\n    private func rowView')]
# 0.5.401 (typing lag): the getter reads the chat's items and the quote index once, then returns the same outer stack.
need(thread.startswith('    private var thread: some View {\n'
                       '        // 0.5.401 (typing lag): the chat\'s items once per pass (chatItems merges, filters and sorts the whole thread on every\n'
                       '        // read), and each thread\'s first drop once per pass for the cards\' quotes (a lookup, not a scan per card).\n'
                       '        let items = store.chatItems\n        let drops = DropIt.quoteIndex(store.items)\n'
                       '        return VStack(spacing: 0) {\n            GeometryReader { viewport in\n'), "[jump layout] an outer stack owns the measured scroll viewport")
need('\n            }\n            HStack {\n                Spacer()\n                Button { jumpRequest += 1 }' in thread
     and '.overlay(' not in thread and '.safeAreaInset(' not in thread,
     "[jump layout] an unconditional sibling row reserves space outside the scroll viewport")
need(thread.count('.onChange(of: jumpRequest)') == 1
     and '.onChange(of: jumpRequest) { _, _ in\n                        followsLatest = true; proxy.scrollTo("drop-it-bottom", anchor: .bottom)\n                    }' in thread,
     "[jump action] one state change follows and scrolls to the bottom marker")
need('if positioned { followsLatest = bottom <= viewport.size.height + 50 }' in thread
     and 'if let anchor { proxy.scrollTo(anchor, anchor: .top) }' in thread,
     "[jump follow] keep the measured tolerance and older-history top anchor")
need(thread.endswith('        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)\n    }\n')
     and thread.count('maxHeight: .infinity') == 1,
     "[jump sizing] only the outer stack fills height; the button row stays natural height")
for text in re.findall(r'\.init\("REACH-\d\d", "([^"]*)", "([^"]*)"', catalog):
    need(not re.search("[—–→]|->", text[0] + text[1]), "[copy] no em dash, en dash or arrow: " + text[0])
# 0.5.401 (server 7.0.52): Open result opens the session that replied. Before this build the Mac had no case for it at all.
window = read("Sources/ActivityWindow.swift")
opener = window.split("    func dropItOpen(_ item: DropIt.Item, _ action: DropIt.Action) {", 1)[1].split("\n    }\n", 1)[0]
need(opener.count('if action.id == "open_result" { dropItOpenResult(item); return }') == 1
     and opener.index('"open_result"') < opener.index("dropItFollow(action.id"), "[open result] the chat's Open result is routed before the plain opens")
result = window.split("    func dropItOpenResult(_ item: DropIt.Item) {", 1)[1].split("\n    }\n", 1)[0]
need(result.count("DropIt.resultSession(item, item.links.first(where: { $0.kind == \"session\" }))") == 1
     and result.count("DropIt.readerID(provider: at.provider, id: at.id)") == 1, "[open result] the session comes from the shared rule, never a guess")
need(result.count("select(.sessions)\n        dropItCameBack = DropIt.cameBack") == 1
     and result.count("select(.sessions)\n                dropItCameBack = DropIt.cameBack") == 1,
     "[open result back] both Sessions opens set the way back after select, which clears it")
need("await model.loadClaudeSessions()" in result and "guard section == .sessions, !showingSettings else { return }" in result,
     "[open result unlisted] one read of the list, and only while Sessions is still showing")
need(window.count("cardTitle: { item in DropIt.cardTitle(item) { provider, id in dropItSessionName(provider: provider, id: id) } }") == 1
     # 0.5.401 (typing lag, T1): the cards live in DropItThread, which the window does not rebuild, so the pane works the
     # headings out through hooks.cardTitle on each of its passes and hands them over as a value the card reads.
     and chat.count("for item in store.chatItems { let title = hooks.cardTitle(item); if title != item.title { titles[item.id] = title } }") == 1
     and chat.count("hooks.cardTitle(") == 1 and chat.count("titles: cardTitles,") == 1
     and chat.count("if let title = titles[item.id] ?? item.title {") == 1 and chat.count("if let title = item.title {") == 0,
     "[card title] the chat's card heading goes through cardTitle, handed from the pane to the thread as a value")
need("rowParts" not in chat and "rowParts" not in drop and chat.count("Text(DropIt.rowLine(store.summary))") == 1,
     "[pinned row] unchanged from 0.5.400: the server's line stays, so nothing is split off")
need(window.count("private func dropItSessionName(provider: String, id: String) -> String? {") == 1
     and window.count("$0.provider == provider && ClaudeSession.sameSession($0.id, wanted)") == 2, "[card title] the name is found by provider and id")
need('if kind == "session", let provider = raw["provider"] as? String, ["claude", "codex", "cursor"].contains(provider) { out["provider"] = provider }' in helper
     and 'out["key"]' not in helper and helper.count('key.hasPrefix("agent:" + session + ":") { out["keyNamesSession"] = true }') == 1,
     "[open result helper] the provider crosses, the key never does, only keyNamesSession")
need('static let resultReplyLine = #"\\A(Claude|Codex|Cursor) has a reply ready\\.\\z"#' in drop
     and 'static let resultTaskLine = #"\\A(Claude|Codex|Cursor) (?:finished |stopped on )"#' in drop
     and 'item.title == replyReadyTitle ? resultReplyLine : resultTaskLine' in drop
     and 'static let resultProviders: Set<String> = ["claude", "codex", "cursor"]' in drop, "[open result rule] the old lines by item kind, and the providers")
import json
whats = json.loads(read("Resources/WhatsNew.json")); plist = read("Resources/Info.plist"); log = read("CHANGELOG.md")
# The bundled What's New is sanitized through AppUpdateWhatsNew.sectionLimit (8) before Views renders it.
# P2's older notes were already outside that visible window; the old <=17 bound was a historical-file position,
# not a display limit. Pin actual release identity and chronological retention, not an arbitrary growing cutoff.
meta = plistlib.loads(plist.encode())
sections = whats["whatsNew"]["sections"]
titles = [s["title"] for s in sections]
p2 = [s for s in sections if s["title"] == "0.5.372"]
need(meta.get("CFBundleShortVersionString") == "0.5.430" and meta.get("CFBundleVersion") == "484"
     and whats.get("version") == "0.5.430" and titles[:31] == ["0.5.430", "0.5.429", "0.5.428", "0.5.427", "0.5.426", "0.5.425", "0.5.424", "0.5.423", "0.5.422", "0.5.421", "0.5.420", "0.5.419", "0.5.418", "0.5.417", "0.5.416", "0.5.415", "0.5.414", "0.5.413", "0.5.412", "0.5.411", "0.5.410", "0.5.409", "0.5.408", "0.5.407", "0.5.406", "0.5.405", "0.5.404", "0.5.403", "0.5.402", "0.5.401", "0.5.400"],
     "[version] Info.plist and What's New identify 0.5.430 build 484, carrying the 0.5.396, 0.5.395 and 0.5.393 notes")
need(len(p2) == 1 and any("COS reaching out" in i for i in p2[0]["items"]),
     "[version] What's New retains one 0.5.372 section naming COS reaching out")
releases = [tuple(map(int, title.split("."))) for title in titles if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", title)]
need(releases == sorted(releases, reverse=True) and titles.count("0.5.373") == 1 and titles.count("0.5.371") == 1
     and titles.index("0.5.373") + 1 == titles.index("0.5.372")
     and titles.index("0.5.372") + 1 == titles.index("0.5.371"),
     "[version] the retained release notes descend, with 0.5.373 then P2 0.5.372 then Drop it 0.5.371")
need("\n## 0.5.372 (build 426)" in "\n" + log and log.index("## 0.5.372 (build 426)") < log.index("\n## 0.5.371 (build 425)"), "[version] the changelog's 0.5.372 entry sits above 0.5.371's")
print(f"drop it p2 pins: {passed} passed")
