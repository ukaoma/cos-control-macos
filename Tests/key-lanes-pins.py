#!/usr/bin/env python3
"""K1 P10 key lanes: the wiring pins and the copy parity, over source. What each pin protects is in its name.

- Copy parity (QA G8): every key-lane string Control shows that the lens or server also shows comes from the server's
  one catalog, server/lib/key-notices.ts. Checked against the INTEGRATION TIP (claude/key-lanes-k1-int, read with git
  from ~/cos-worktrees/kl-k1-int, or explicit COS_KEY_LANES_SERVER + COS_KEY_LANES_SERVER_REF) whenever it is on this Mac, so later server drift fails here;
  and always against the vendored copy (Tests/fixtures/key-lanes/key-notices-99c5ce7.ts, SHA-256 pinned).
- Hooks: exactly one Settings row in the panel, exactly one optional step (in the Ready stage) and one install latch in
  the setup window, and the keyed-session guard at the top of each Continue and Fork entry point.
- The key: never drawn, never in argv (the helper reads it from stdin only), no sheet or dialog.
Prints "key lanes pins: N passed". Usage: key-lanes-pins.py <repo root>"""
import hashlib, pathlib, re, subprocess, sys

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else '.').resolve()
read = lambda rel: (root / rel).read_text(encoding='utf-8')
passed = 0
def check(value, name):
    global passed
    if not value:
        print(f'key lanes pin FAILED: {name}'); sys.exit(1)
    passed += 1

core, views, panel, setup = read('Sources/KeyLanes.swift'), read('Sources/KeyLanesViews.swift'), read('Sources/Views.swift'), read('Sources/ControlSetup.swift')
model, work, helper, status = read('Sources/ControllerModel.swift'), read('Sources/WorkHandoffStore.swift'), read('HelperSources/main.swift'), read('HelperSources/ProviderStatusCore.swift')
guide = read('Sources/ProviderConnectModel.swift')

# ── Copy parity with P8.
import os
FIXTURE = 'Tests/fixtures/key-lanes/key-notices-99c5ce7.ts'
vendored = read(FIXTURE)
check(hashlib.sha256(vendored.encode()).hexdigest() == 'ea5ec0fad0d97764ac99833f2d5d2bbe331c1af19c1574d1e4b598ef5c0c1443', 'the vendored catalog is the 99c5ce7 blob')
server_override = os.environ.get('COS_KEY_LANES_SERVER')
ref_override = os.environ.get('COS_KEY_LANES_SERVER_REF')
server = pathlib.Path(server_override or str(pathlib.Path.home() / 'cos-worktrees/kl-k1-int'))
server_ref = ref_override or ('HEAD' if server_override else 'claude/key-lanes-k1-int')
configured_server = server_override is not None or ref_override is not None
sources = [('vendored 99c5ce7', vendored)]
if configured_server:
    check(server.is_dir(), 'the configured key-lanes server checkout exists')
if server.exists():
    tip = subprocess.run(['git', '-C', str(server), 'show', f'{server_ref}:server/lib/key-notices.ts'], capture_output=True, text=True)
    if configured_server:
        check(tip.returncode == 0, 'the configured key-lanes server revision/catalog is readable')
    if tip.returncode == 0:
        sources.append((f'server {server_ref}', tip.stdout))
print('key lanes copy parity against: ' + ', '.join(name for name, _ in sources))

def swift_string(name):
    m = re.search(r'static let ' + re.escape(name) + r' = "((?:[^"\\]|\\.)*)"', core)
    check(m is not None, f'KeyLanes.{name} is a literal')
    return m.group(1)

for source, ts in sources:
    for name, ts_text in (('keyedSessionRefusal', "keyed_session: () => 'This session ran on your key. Continue it from COS.'"),
                          ('downgradeLine', "downgrade: () => 'Remove your keys first. Older COS cannot see them.'"),
                          ('noCreditLimitLine', "no_credit_limit: () => 'Set a credit limit on this key at openrouter.ai first.'")):
        check(ts_text in ts, f'{source} still says {name}')
        check(f"'{swift_string(name)}'" in ts_text, f'{name} matches {source} byte for byte')
    # The breaker line is a template in P8 over BREAKER_LIMITS (3 failures, 1 hour in the frozen P1 contract).
    check("breaker_open: () => `Key paused ${hours} hour${hours === 1 ? '' : 's'} after ${BREAKER_LIMITS.failures} failures.`" in ts, f'{source}: breaker template')
    check(swift_string('breakerLine') == 'Key paused 1 hour after 3 failures.', 'the breaker line is P8 at 3 failures, 1 hour')
    check("key_rejected: p => put('Your {f} was rejected. Fix it in COS Control.', providerCopy(p.keyKind).key)" in ts, f'{source}: key rejected template')
    check('"Your \\(keyName(kind)) was rejected. Fix it in COS Control."' in core, 'the key rejected line is P8 with the provider key name')
    for kind, key in (('openrouter', 'OpenRouter key'), ('anthropic', 'Anthropic key'), ('openai', 'OpenAI key'), ("'openai-compatible'", 'endpoint key')):
        check(re.search(re.escape(kind) + r": \{ key: '" + re.escape(key) + "'", ts) is not None, f'{source} names the {kind} key "{key}"')
        check(f'"{kind.strip(chr(39))}": "{key}"' in core, f'Control names the {kind} key "{key}"')
    check('export const KEY_LANE_SAME_MAC_COPY = "' + swift_string('sameMacLine') + '"' in ts, f'the same-Mac line matches {source} (KEY_LANE_SAME_MAC_COPY)')

# ── Setup guide keys the install decision reads.
for key in ('cos.setupGuide.journeyFinished', 'cos.setupGuide.glassesHandled', 'cos.setupGuide.hidden'):
    check(f'"{key}"' in guide and f'"{key}"' in core, f'the install decision reads SetupGuideState key {key}')

# ── Hooks.
check(panel.count('KeyLanesSettingsRow(model: model)') == 1, 'one Settings row in the panel')
check(panel.index('TranscriptionSettingsCard(store: model.transcriptionSettings, model: model)') < panel.index('KeyLanesSettingsRow(model: model)')
      < panel.index('                utilities\n'), 'the Settings row sits after Transcription, before Utilities')
check(setup.count('KeyLanesSetupStep(model: model)') == 1, 'one optional step in setup')
ready = setup[setup.index('        case .ready:'):setup.index('        case .guide:')]
check('KeyLanesSetupStep(model: model)' in ready, 'the optional step is in the Ready stage only (after local setup)')
check(setup.count('.background(KeyLanesInstallLatch(model: model))') == 1, 'one install latch, in a background (no layout place)')
for name, src in (('Views.swift', panel), ('ControlSetup.swift', setup)):
    code_lines = [l for l in src.splitlines() if 'KeyLanes' in l and not l.strip().startswith('//')]
    # 0.5.387 (lane D1): ControlSetup also copies the latch's answer into the install cohort (one .onReceive line).
    check(len(code_lines) == (1 if name == 'Views.swift' else 3), f'{name} carries only the hook')
check(setup.count('.onReceive(KeyLanesStore.shared.$install) { InstallCohort.adoptKeyLanes($0?.rawValue) }') == 1, 'the third ControlSetup line only hands the latch answer to InstallCohort')

def body(src, signature):
    check(src.count(signature) == 1, f'the entry point is unique: {signature.strip()}')
    start = src.index(signature)
    return src[start:start + 1600]
for signature, src, guard in (
        ('    func sendChatMessage() {', model, 'if let line = KeyLanes.refusal(sessionID: session.sessionId) { chatRefusal = line; return }'),
        ('    func forkChatThread() {', model, 'if let line = KeyLanes.refusal(sessionID: session.sessionId) { chatRefusal = line; return }'),
        ('    func submit(source: WorkSource, mode: WorkHandoffMode,', work, 'if mode != .newSession, let line = KeyLanes.refusal(sessionID: session?.nativeID) { error = line; return }'),
        ('    func forkToPlatform(source: WorkSource,', work, 'if let line = KeyLanes.refusal(sessionID: session.nativeID) { error = line; return }')):
    b = body(src, signature)
    check(guard in b, f'the keyed-session refusal is displayed by {signature.strip()}')
    opener = re.match(r'[^{}]*\{\n', b)
    check(opener is not None, f'the function opener is recognized in {signature.strip()}')
    head = b[opener.end():]
    check(guard in '\n'.join(head.splitlines()[:3]), f'the refusal comes before anything runs in {signature.strip()}')
check('if let line = KeyLanes.refusal(sessionID: session.sessionId) { platformOpenNotice = line; platformOpenFailed = true; return }' in body(model, '    func openSessionInPlatform(_ session: ClaudeSession) {'),
      'a keyed session never opens in its app (QA C9)')
window = read('Sources/ActivityWindow.swift')
check('if KeyLanes.refusal(sessionID: row.sessionId) == nil {\n                        Button("Open in platform")' in window, 'Open in platform is hidden for a keyed session (QA C9)')
check('if let line = KeyLanes.refusal(sessionID: native) { error = line; return }\n        appOpening.insert(row.id)' in work, 'Work never opens a keyed session in its app (QA C9)')
check(model.count('KeyLanes.refusal(') == 3 and work.count('KeyLanes.refusal(') == 3 and window.count('KeyLanes') == 2, 'eight guards, no more: three in the model, three in Work, two in the window')
check('model.canMessagePetSession(session) && KeyLanes.refusal(sessionID: session.sessionId) == nil' in window, 'the eighth guard: ⌘K offers and runs Continue in only for a session the key lanes allow (0.5.362)')

# ── The helper verb.
check(helper.count('case "key-lanes": try emitKeyLanes(args: args)') == 1, 'one key-lanes verb in the helper')
fn = helper[helper.index('    private func emitKeyLanes(args: [String]) throws {'):]
fn = fn[:fn.index('\n    }\n') + 6]
check('readBoundedStdin(KeyLanesHelperCore.stdinLimit)' in fn, 'the helper reads a key from bounded stdin')
check('option(' not in fn and 'environment' not in fn.lower(), 'the helper never takes a key from argv or the environment')
check('log(' not in fn.lower().replace('catalog', '') and 'print(' not in fn and fn.count('secret') == 5,
      'the helper never logs or prints the key (it is only held for the answer check)')
check('enum KeyLanesHelperCore' in status, 'the grammar and whitelist live in ProviderStatusCore.swift')

# ── The app: the key is pasted, held only until Save, never drawn and never put in arguments.
check('static func keyInput(' in core and '["save-key"], input, run: run' in core, 'the app sends the key as stdin input, not arguments')
check(re.search(r'\["key-lanes"[^\]]*secret', core) is None and re.search(r'\[[^\]]*"save-key"[^\]]*secret', core) is None, 'the key is never put in argv')
check('let board = NSPasteboard.general' in views and 'board.string(forType: .string)' in views and 'SecureField' not in views, 'the key comes by paste only')
check(re.search(r'Text\(\s*(pending|secret)\s*[)?!]', views) is None and '\\(pending' not in views and '\\(secret' not in views
      and '$pending' not in views and 'Text(pending.map { KeyLanes.pendingLine(kind: kind, secret: $0) }' in views,
      'the pasted key is drawn only as its kind and last four')
check('pending = nil' in views.split('Button(KeyLanes.saveLabel)')[1].split('Task {')[0], 'Save key drops the view\'s copy before it sends')
for name, src in (('KeyLanes.swift', core), ('KeyLanesViews.swift', views)):
    check('.sheet(' not in src and '.confirmationDialog(' not in src and '.alert(' not in src, f'{name}: inline confirmations only (COSConfirm)')
    check(not any(ch in src for ch in '—–→'), f'{name}: no em dash, en dash or arrow')
check(views.count('.cosConfirm(') == 3, 'Remove, Remove all keys and Remove saved keys each confirm first')
check("if board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) == text { board.clearContents() }" in views,
      'the pasteboard is cleared after a paste when it still holds that key (QA N9)')
add = views[views.index('    private var addKey: some View {'):]
check('Text(KeyLanes.sameMacLine)' in add and 'KeyLanes.noProviderLimitLine' in add, 'the same-Mac line and the provider-limit line sit by the cap')
check('KeyLanes.glassesHint(label)' in views and 'Use this key for the glasses' not in views, 'after a save Control says where to pick the key on the lens, and sets nothing (QA U8)')
check('KeyLanes.offeredKinds(store.catalog' in views and 'openai-compatible' not in core.split('static let kindOrder')[1].split('\n')[0], 'setup offers only kinds a model can run on (QA U5)')
for action, button in (('store.removeAll(', 'Button(KeyLanes.removeAllLabel) { removingAll = true }'), ('store.removeKey(', 'Button(KeyLanes.removeLabel) { removing = key.ref }')):
    runs = [l for l in views.splitlines() if action in l]
    check(len(runs) == 1 and '.destructive(' in runs[0], f'{action} runs only from its confirmation')
    check(button in views, f'the button only opens the confirmation ({button.split("{")[0].strip()})')
confirm_saved = views[views.index('.destructive(KeyLanes.removeSavedLabel) {'):]
confirm_saved = confirm_saved[:confirm_saved.index('.cancel()')]
check(views.count('store.removeSavedKeys(') == 1 and 'await store.removeSavedKeys(run: keyLanesRun(model))' in confirm_saved,
      'store.removeSavedKeys( runs only from its confirmation')
check('Button(KeyLanes.removeSavedLabel) { removingSaved = true }' in views and 'Button(KeyLanes.removeAndContinueLabel) { removingSaved = true }' in views,
      'Remove saved keys (and continue) only opens the confirmation')

# ── Server downgrade journey: no install below 6.80.0 while keys are saved.
check(helper.count('try requireKeyLanesDowngradeSafe(targetVersion: release.version)') == 1
      and helper.index('try requireKeyLanesDowngradeSafe(targetVersion: release.version)') < helper.index('let generation = try stageGeneration(version: release.version'),
      'install and update refuse a server below 6.80.0 while keys are saved, before anything is staged')
check(helper.count('try requireKeyLanesDowngradeSafe(targetVersion: prior.version)') == 1
      and helper.index('try requireKeyLanesDowngradeSafe(targetVersion: prior.version)') < helper.index('let verified = try verifyGeneration(\n            at: prior.path'),
      'rollback refuses a server below 6.80.0 while keys are saved, before anything changes')
check('static let downgradeBlocked = "Remove your saved keys first."' in status and 'static let downgradeBlockedLine = "Remove your saved keys first."' in core,
      'Control matches the helper refusal by the same words')
perform_declarations = re.findall(r'^    func perform\(_ command: String,[^\n]*\) \{$', model, re.M)
check(len(perform_declarations) == 1, 'the generic helper operation has one declaration')
check('KeyLanesStore.shared.noteInstallRefusal(error.localizedDescription, command: command, arguments: arguments)' in model[model.index(perform_declarations[0]):model.index('    func installCurrentRelease() {')]
      .split('} catch {')[1], 'a refused install is handed to the key row')
check('if let install = store.takeBlockedInstall() { model.perform(install[0], arguments: Array(install.dropFirst())) }' in confirm_saved,
      'after removal the refused install runs again')

# ── Build lists.
run_sh, release = read('Tests/run.sh'), read('scripts/build-release.sh')
check(run_sh.count('"$ROOT/Sources/KeyLanes.swift" "$ROOT/Sources/KeyLanesViews.swift"') == 3, 'the suite compiles the key-lane files with the app (3 lists)')
check(release.count('"$ROOT/Sources/KeyLanes.swift" "$ROOT/Sources/KeyLanesViews.swift"') == 1, 'the release build compiles them')
check('Tests/key-lanes-helper-checks.py' in run_sh and 'Tests/run-key-lanes.sh' in run_sh, 'the full suite runs the key-lane lanes')
print(f'key lanes pins: {passed} passed')
