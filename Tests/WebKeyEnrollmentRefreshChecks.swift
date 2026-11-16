import CryptoKit
import Foundation

// Focused Settings refresh regressions. Every transport, anchor and secure-store effect is a stand-in.
private func refreshJSON(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
private func refreshObject(_ data: Data) -> [String: Any] { (try! JSONSerialization.jsonObject(with: data)) as! [String: Any] }
private final class RefreshSecureStore: WebKeySecureStore, @unchecked Sendable {
    var items: [String: Data] = [:]
    var writes = 0
    func read(_ account: String) -> WebKeySecureRead { items[account].map(WebKeySecureRead.found) ?? .missing }
    func write(_ account: String, _ data: Data) -> Bool { writes += 1; items[account] = data; return true }
}
private final class RefreshSigning: @unchecked Sendable {
    var onSign: (@MainActor @Sendable () async -> Void)?
}
private struct RefreshAnchor: WebKeyAnchorSigner {
    let raw: Data
    let signing: RefreshSigning
    var publicKeyDER: Data { (try! P256.Signing.PrivateKey(rawRepresentation: raw)).publicKey.derRepresentation }
    func sign(_ message: Data, reason: String) async throws -> Data {
        await signing.onSign?()
        throw WebKeyAnchorError.cancelled // These tests never enroll a phone, even through the stand-in transport.
    }
}
@MainActor private final class RefreshServer {
    var answers: [String: (Int, [String: Any])] = [:]
    var calls: [String] = []
    var pauseOp: String?
    var paused = false
    var continuation: CheckedContinuation<Void, Never>?
    func release() { pauseOp = nil; paused = false; let saved = continuation; continuation = nil; saved?.resume() }
    func count(_ op: String) -> Int { calls.filter { $0 == op }.count }
    func run(_ args: [String]) async -> WebKeyHelperAnswer {
        let op = args[2]
        calls.append(op)
        if pauseOp == op { await withCheckedContinuation { paused = true; continuation = $0 } }
        if op == "listeners" {
            let listeners: [String: Any] = ["servicePID": 4242,
                "ports": ["3141": [["pid": 4243, "underService": true]], "3143": [["pid": 4243, "underService": true]], "3144": [["pid": 4243, "underService": true]]],
                "assets": ["verified": true, "webControlManifestSha256": String(repeating: "a", count: 64), "webSignerManifestSha256": String(repeating: "b", count: 64)]]
            return WebKeyHelperAnswer(ok: true, message: "", details: refreshJSON(listeners))
        }
        guard let (status, body) = answers[op] else { return WebKeyHelperAnswer(ok: false, message: "transport unavailable", details: Data()) }
        return WebKeyHelperAnswer(ok: true, message: "", details: refreshJSON(["transport": "answered", "httpStatus": status, "body": body]))
    }
}
@MainActor private final class RefreshAssertions {
    var passed = 0
    var failed = 0
    func check(_ condition: Bool, _ label: String) {
        if condition { passed += 1 } else { failed += 1; print("FAIL enrollment refresh: \(label)") }
    }
}
@main struct WebKeyEnrollmentRefreshChecks {
    @MainActor static func main() async {
        let assertions = RefreshAssertions()
        func check(_ condition: Bool, _ label: String) { assertions.check(condition, label) }
        let golden = refreshObject(try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let anchor = golden["anchor"] as! [String: Any]
        let pending = refreshObject(Data((golden["pendingJson"] as! String).utf8))
        let raw = WebKeyB64.decode(anchor["d"] as! String)!
        let signing = RefreshSigning()
        let soft = RefreshAnchor(raw: raw, signing: signing)
        let secure = RefreshSecureStore()
        let server = RefreshServer()
        let state = WebKeyState()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cos-enrollment-refresh-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: ((pending["startedAt"] as! NSNumber).doubleValue + 1000) / 1000)
        state.secure = secure; state.stateDirectory = directory; state.now = { clock }
        state.loadAnchor = { blob in RefreshAnchor(raw: blob, signing: signing) }
        state.runHelper = { args, _ in await server.run(args) }
        secure.items[SecureEnclaveWebKeyAnchor.blobAccount] = raw
        let protected = WebKeyControlState(epoch: 0, revoked: [], anchorSpkiSha256: WebKeyHash.sha256Hex(soft.publicKeyDER), updatedAt: 1)
        check(state.store.save(protected), "seed protected state")
        let origin = "https://\(golden["selfDns"] as! String):3144"
        let status: [String: Any] = ["ok": true, "enabled": true, "anchorRegistered": true, "anchorMature": true,
                                     "aud": anchor["aud"]!, "origin": origin, "epoch": 0]
        server.answers["status"] = (200, status)
        server.answers["keys"] = (200, ["ok": true, "epoch": 0, "keys": [Any]()])
        server.answers["pending"] = (200, ["ok": true, "pending": NSNull()])
        await state.checkForEnrollment()
        check(state.card == nil && state.enrollmentProblem == nil && state.protectionReady && state.onReadiness != nil, "initial empty and readiness are confirmed")
        check(state.enrollmentURL?.absoluteString == origin, "validated signer root is the enrollment link")
        let writes = secure.writes
        await state.watchForEnrollment(checks: 2, pause: {
            check(state.card == nil, "first visible poll remains empty")
            server.answers["pending"] = (200, ["ok": true, "pending": pending])
        })
        check(state.card != nil && !state.watchingForEnrollment, "pending request arrives without navigation")
        guard let card = state.card else { print("FAIL missing golden card"); exit(1) }
        state.typedCode = card.sas
        let audits = server.count("listeners")
        clock.addTimeInterval(1)
        await state.checkForEnrollment()
        check(state.typedCode == card.sas && state.card == card && state.approveAllowed, "unchanged request preserves typed code")
        check(secure.writes == writes && state.controlState?.updatedAt == 1, "advancing-clock polls do not write unchanged secure state")
        check(server.count("listeners") == audits, "fresh signer audit is reused")

        server.pauseOp = "status"
        let reading = Task { await state.checkForEnrollment() }
        for _ in 0..<10000 { if server.paused { break }; await Task.yield() }
        let concurrentCalls = server.calls.count
        await state.checkForEnrollment()
        await state.refresh()
        check(server.paused && state.refreshing && !state.approveAllowed && server.calls.count == concurrentCalls, "concurrent refreshes coalesce")
        server.release(); await reading.value
        check(state.typedCode == card.sas && state.card == card, "overlap cannot clear a valid card or code")

        server.pauseOp = "pending"
        let pendingRead = Task { await state.checkForEnrollment() }
        for _ in 0..<10000 { if server.paused { break }; await Task.yield() }
        check(server.paused && state.refreshing && state.protectionReady && !state.approveAllowed,
              "retained card is disabled while pending response is in flight")
        server.release(); await pendingRead.value
        check(state.card == card && state.typedCode == card.sas && state.approveAllowed,
              "same pending response restores actionable card after refresh ends")

        signing.onSign = {
            let count = server.calls.count
            await state.checkForEnrollment()
            await state.watchForEnrollment(checks: 1)
            assertions.check(state.busy && state.card == card && state.typedCode == card.sas && server.calls.count == count,
                  "passive refresh cannot interrupt Touch ID")
        }
        await state.approve()
        signing.onSign = nil
        check(state.card == card && state.typedCode == card.sas, "cancelled Touch ID keeps request and code")

        server.answers["pending"] = nil
        await state.checkForEnrollment()
        check(state.enrollmentProblem != nil && state.card == card && state.typedCode == card.sas && !state.approveAllowed,
              "pending transport failure is explicit and disables retained card")
        server.answers["pending"] = (403, ["ok": false])
        await state.checkForEnrollment()
        check(state.enrollmentProblem?.contains("403") == true && state.card == card && !state.approveAllowed, "pending refusal is not empty")
        server.answers["pending"] = (200, ["ok": true])
        await state.checkForEnrollment()
        check(state.enrollmentProblem?.contains("unreadable") == true && !state.approveAllowed, "malformed response is not empty")
        server.answers["pending"] = (200, ["ok": true, "pending": pending])
        await state.checkForEnrollment()
        check(state.enrollmentProblem == nil && state.typedCode == card.sas && state.approveAllowed, "successful retry recovers preserved code")
        server.answers["status"] = nil
        await state.checkForEnrollment()
        check(state.visible && state.enrollmentProblem != nil && state.card == card && !state.approveAllowed && state.onReadiness == nil,
              "status transport failure remains visible and clears stale readiness")
        server.answers["status"] = (503, [:])
        await state.checkForEnrollment()
        check(state.enrollmentProblem?.contains("503") == true && !state.approveAllowed && state.onReadiness == nil,
              "status refusal remains visible and clears stale readiness")
        server.answers["status"] = (200, status)
        clock = Date(timeIntervalSince1970: Double(card.expiresAtMs + 1) / 1000)
        await state.checkForEnrollment()
        check(state.card == nil && state.cardRefusal == .expired && state.typedCode.isEmpty && !state.approveAllowed, "expired request is refused and clears code")

        server.answers["pending"] = (200, ["ok": true, "pending": NSNull()])
        let beforeBound = server.count("status")
        await state.watchForEnrollment(checks: 130, pause: {})
        check(server.count("status") - beforeBound == 120 && !state.watchingForEnrollment, "automatic refresh has a hard bound")
        check(secure.writes == writes, "bounded polling never rewrites unchanged secure state")
        server.pauseOp = "pending"
        let watching = Task { await state.watchForEnrollment(checks: 3, pause: {}) }
        for _ in 0..<10000 { if server.paused { break }; await Task.yield() }
        check(server.paused, "cancellation fixture reached in-flight read")
        watching.cancel(); state.cancelActions()
        let beforeCancel = server.calls.count
        server.release(); await watching.value
        check(!state.watchingForEnrollment && !state.refreshing && state.card == nil && !state.protectionReady
              && server.calls.count == beforeCancel, "disappearance cancels polling and discards late read")
        await state.watchForEnrollment(checks: 1)
        check(state.protectionReady && !state.watchingForEnrollment, "returning to settings can start a new watcher")
        var malformedStatus = status
        malformedStatus["origin"] = "http://example-mac.tail00000a.ts.net:3144"
        server.answers["status"] = (200, malformedStatus)
        await state.checkForEnrollment()
        check(!state.visible && state.enrollmentURL == nil, "unvalidated origin never becomes a QR link")
        print("enrollment refresh checks: \(assertions.passed) passed, \(assertions.failed) failed")
        if assertions.failed > 0 { exit(1) }
    }
}
