#!/usr/bin/env python3
"""UI wiring for the executable state regressions in WebKeyEnrollmentRefreshChecks.swift."""
import pathlib
import sys
root = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent
views = (root / 'Sources/WebKeyViews.swift').read_text()
core = (root / 'Sources/WebKeyCore.swift').read_text()
enrollment = views[views.index('private struct WebKeyEnrollmentSection: View'):views.index('private struct WebKeyEnrollmentCardView: View')]
checks = {
    'visibility-scoped cancellable polling': '.task(id: refreshes) { if refreshes { await state.watchForEnrollment() } }' in views,
    'disappearance invalidates late reads': '.onDisappear { state.cancelActions() }' in views,
    'refresh before every enrollment branch': enrollment.index('Button(WebKeyCopy.checkAgain)') < enrollment.index('if state.card == nil'),
    'refresh skips busy and active reads': 'guard !Task.isCancelled, !busy, actionTask == nil, !refreshing else { return }' in core,
    'refresh failure precedes empty state': enrollment.index('if let problem = state.enrollmentProblem') < enrollment.index('Text(WebKeyCopy.nothingPending)'),
    'setup uses validated origin only': 'if state.card == nil, state.cardRefusal == nil, !state.pendingWithoutAudit, state.enrollmentProblem == nil,' in enrollment and 'let url = state.enrollmentURL' in enrollment and 'WebKeyProtocol.signerHost(origin) != nil' in core,
    'setup uses native scannable QR': 'QRCodeView(text: url.absoluteString, side: 192' in enrollment,
    'setup matches real signer button labels': 'Set up phone approval' in views and 'Confirm with passkey' in views,
    'manual refresh busy state': '.disabled(state.busy || state.refreshing)' in enrollment,
    'card code entry remains manual': 'TextField("000 000", text: $state.typedCode)' in views,
    'bounded observer': 'min(checks, 120)' in core and 'Task.sleep(for: .seconds(5))' in core,
}
for name, ok in checks.items():
    print(('PASS ' if ok else 'FAIL ') + name)
if not all(checks.values()): sys.exit(1)
print(f'enrollment refresh UI pins: {len(checks)} passed')
