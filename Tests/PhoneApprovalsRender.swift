import AppKit
import CryptoKit
import SwiftUI

// Offscreen renders of option A (lead 2026-11-11 21:31), Settings PK-02 "Turn on phone approvals", for Miles before
// signing, light and dark:
//   page-*  the whole Settings window on Glasses and iPhone at 1280 pt (and the 760 pt minimum): Basic (no PK-02), All with
//           the switch off, and All with it on and the amber certificate line in Phone approvals below it.
//   card-*  the Phone and web card at its width in a 1280 pt window (720 pt): the phone picker empty and with a phone, the
//           turn-on confirm, the turn-off confirm, no phone on this account, waiting for running work, on with HTTPS
//           Certificates off, and on with the certificate ready (no amber line).
// Every state comes from fixture helper answers (web-key status, keys, pending; tailscale-status; the phone sign-in link)
// and a software anchor; the helper never runs, no certificate is requested, nothing is clicked or opened, no window is
// ordered in, and the confirm buttons are drawn, never pressed (PhoneApprovalsSwitchRow.renderFixture). Fixture names only
// (example-mac.tail00000a.ts.net, 100.64.0.x); the anchor key and the ticket are made up for this file.

let base = Date(timeIntervalSince1970: 1_794_400_000)
let baseMs = Int64(base.timeIntervalSince1970 * 1000)
let host = "example-mac.tail00000a.ts.net"
let origin = "https://\(host):3144"

func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
func iso(_ date: Date) -> String {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.string(from: date)
}

// MARK: The anchor and its keychain stand-in (never the login keychain, never the Secure Enclave)

struct RenderAnchor: WebKeyAnchorSigner {
    let raw: Data
    init(raw: Data = Data(SHA256.hash(data: Data("phone approvals render anchor, not a real key".utf8)))) { self.raw = raw }
    var publicKeyDER: Data { (try! P256.Signing.PrivateKey(rawRepresentation: raw)).publicKey.derRepresentation }
    func sign(_ message: Data, reason: String) async throws -> Data { throw WebKeyAnchorError.signFailed }
}

final class RenderSecure: WebKeySecureStore, @unchecked Sendable {
    var items: [String: Data] = [:]
    func read(_ account: String) -> WebKeySecureRead { items[account].map { .found($0) } ?? .missing }
    func write(_ account: String, _ data: Data) -> Bool { items[account] = data; return true }
}

// MARK: The server's web-key answers

/// What the COS server says about phone approvals.
enum Served {
    /// A server without the SR-15 fix (or with the bind not on the tailnet): the off answer has no readiness.
    case off
    /// PA-C: a server with the fix, off, whose signer would bind this Mac's tailnet address only. `issued` false: the next On
    /// asks for the first certificate, so the disclosure step runs.
    case offReady(issued: Bool)
    case on(signerTls: [String: Any])
}
@MainActor let tlsPending: [String: Any] = ["trusted": false, "reason": "pending", "host": NSNull(), "notAfter": NSNull()]
@MainActor let tlsCertsOff: [String: Any] = ["trusted": false, "reason": "tailnet_https_certs_off", "host": NSNull(), "notAfter": NSNull()]
@MainActor let tlsReady: [String: Any] = ["trusted": true, "reason": "ok", "host": host, "notAfter": "2027-02-08T17:38:32.000Z"]

enum EnrollmentRenderFixture { case empty, request, failure }

@MainActor func webKey(_ served: Served, enrollment: EnrollmentRenderFixture = .empty) async -> WebKeyState {
    let state = WebKeyState()
    let goldenURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/web-key/golden.json")
    let golden = try! JSONSerialization.jsonObject(with: Data(contentsOf: goldenURL)) as! [String: Any]
    let goldenAnchor = golden["anchor"] as! [String: Any]
    let request = try! JSONSerialization.jsonObject(with: Data((golden["pendingJson"] as! String).utf8)) as! [String: Any]
    let approval = try! JSONSerialization.jsonObject(with: WebKeyB64.decode(request["approvalJcs"] as! String)!) as! [String: Any]
    let hasRequest = enrollment == .request
    let anchor = hasRequest ? RenderAnchor(raw: WebKeyB64.decode(goldenAnchor["d"] as! String)!) : RenderAnchor()
    let epoch = hasRequest ? (approval["epoch"] as! NSNumber).int64Value : 4
    let fixtureNow = hasRequest ? Date(timeIntervalSince1970: ((request["startedAt"] as! NSNumber).doubleValue + 1000) / 1000) : base
    let secure = RenderSecure()
    secure.items[SecureEnclaveWebKeyAnchor.blobAccount] = Data("render-anchor-blob".utf8)
    let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("web-key-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    state.secure = secure
    state.stateDirectory = dir
    state.loadAnchor = { _ in anchor }
    state.makeAnchor = { anchor }
    state.now = { fixtureNow }
    // Control's protected record for this anchor, as a Mac that registered it a day ago holds it.
    precondition(state.store.save(WebKeyControlState(epoch: epoch, revoked: [], anchorSpkiSha256: WebKeyHash.sha256Hex(anchor.publicKeyDER), updatedAt: baseMs)))
    let aud = WebKeyProtocol.aud(anchorDER: anchor.publicKeyDER, rpId: host)
    let status: [String: Any]
    switch served {
    case .off: status = ["enabled": false, "origin": origin]
    case .offReady(let issued):
        status = ["ok": true, "enabled": false, "mode": "off", "activationAccepted": false, "activationProtocol":"cos-web-authority-on/1","activationEpoch":1,"signerBindFixVersion": 1,
                  "signerBind": ["scope": "tailnet", "addresses": ["100.64.0.10"], "reason": NSNull(), "listening": false],
                  "certDisclosure": ["issued": issued, "publicName": host]]
    case .on(let tls):
        status = ["enabled": true, "mode": "authority", "origin": origin, "aud": aud, "anchorRegistered": true, "anchorMature": true,
                  "anchorSetAt": baseMs - 86_400_000, "epoch": epoch, "signerTls": tls]
    }
    let listeners: [String: Any] = ["servicePID": 4242,
        "ports": ["3141": [["pid": 4243, "underService": true]], "3143": [["pid": 4243, "underService": true]], "3144": [["pid": 4243, "underService": true]]],
        "assets": ["verified": true, "webControlManifestSha256": String(repeating: "a", count: 64), "webSignerManifestSha256": String(repeating: "b", count: 64)]]
    let bodies: [String: [String: Any]] = ["status": status, "keys": ["epoch": epoch, "keys": [Any]()],
                                         "pending": ["ok": true, "pending": hasRequest ? request : NSNull()]]
    state.runHelper = { args, _ in
        if args.count == 3, args[2] == "listeners" { return WebKeyHelperAnswer(ok: true, message: "", details: json(listeners)) }
        guard args.count == 3, args[0] == "web-key", args[1] == "--op", let body = bodies[args[2]] else {
            return WebKeyHelperAnswer(ok: true, message: "", details: json(["transport": "not_ready", "httpStatus": 0]))
        }
        let status = enrollment == .failure && args[2] == "pending" ? 503 : 200
        return WebKeyHelperAnswer(ok: true, message: "", details: json(["transport": "answered", "httpStatus": status, "body": body]))
    }
    await state.refresh()
    if hasRequest {
        precondition(state.card != nil && state.cardRefusal == nil, "real golden pending request must verify before render")
        state.typedCode = state.card!.sas
        precondition(state.approveAllowed, "pending render includes typed code and enabled Touch ID button")
    }
    if enrollment == .failure { precondition(state.enrollmentProblem != nil && !state.approveAllowed, "failed check must remain explicit") }
    return state
}

// MARK: Tailscale and the glasses rows (the picker reads this account's iPhones from tailscale-status)

let peersAll = #"[{"os":"iOS","dns":"example-iphone.tail00000a.ts.net","ipv4":"100.64.0.11","online":true,"sameUser":true},{"os":"iOS","dns":"example-ipad.tail00000a.ts.net","ipv4":"100.64.0.13","online":false,"sameUser":true},{"os":"iOS","dns":"friend-iphone.tail00000a.ts.net","ipv4":"100.64.0.14","online":true,"sameUser":false},{"os":"macOS","dns":"example-laptop.tail00000a.ts.net","ipv4":"100.64.0.12","online":false,"sameUser":true}]"#
/// No iPhone on this account: another account's phone and this account's Mac only.
let peersNoPhone = #"[{"os":"iOS","dns":"friend-iphone.tail00000a.ts.net","ipv4":"100.64.0.14","online":true,"sameUser":false},{"os":"macOS","dns":"example-laptop.tail00000a.ts.net","ipv4":"100.64.0.12","online":false,"sameUser":true}]"#
func tailscale(_ peers: String) -> String {
    #"{"installed":true,"running":true,"backendState":"Running","selfIPv4":"100.64.0.10","selfDNS":"\#(host)","peers":\#(peers),"bundle":"standalone","error":null}"#
}
let glassesQR = "COS1/MAC/K7Q2M9XD/100.64.0.10:3141/T3LQ5K"
let pairingCode = #"{"code":"K7Q2M9XD","display":"K7Q2-M9XD","qr":"\#(glassesQR)","expiresAt":"\#(iso(base.addingTimeInterval(300)))","bootId":"boot-1","hosts":[{"host":"100.64.0.10","port":3141,"kind":"tailscale"}],"lanArmedUntil":null,"reason":null,"httpStatus":200}"#
let pairingStatus = #"{"code":{"display":"K7Q2-M9XD","expiresAt":"\#(iso(base.addingTimeInterval(300)))","state":"active"},"pending":null,"lastClaim":null,"firstAuthAfterClaimAt":null,"lanArmedUntil":null,"bootId":"boot-1","reason":null,"httpStatus":200}"#

@MainActor func pairing(_ peers: String) async -> GlassesPairingState {
    let answers = ["tailscale-status": tailscale(peers), "pairing-status": pairingStatus, "pairing-code": pairingCode]
    let state = GlassesPairingState()
    state.now = { base }
    state.runHelper = { args in PairingHelperAnswer(ok: true, message: "", details: Data((answers[args[0]] ?? "{}").utf8)) }
    await state.refreshTailscale()
    return state
}

// MARK: The phone sign-in row above it (UT-29), its QR ready, as in Tests/PhoneSignInRender.swift

let fixtureTicket = "fixtureTicketNotReal_0000000000000000000000"
let handoffReady = #"{"transport":"answered","httpStatus":200,"phone":"ready","phoneUrl":"http://\#(host):3141/control?handoff=\#(fixtureTicket)","expiresAt":"\#(iso(base.addingTimeInterval(120)))"}"#

@MainActor func phoneSignIn() async -> PhoneSignInState {
    let state = PhoneSignInState()
    state.now = { base }
    state.runHelper = { _ in PairingHelperAnswer(ok: true, message: "", details: Data(handoffReady.utf8)) }
    await state.mint()
    return state
}

// MARK: The model (Settings hub fixture values, the server floor's version, nothing loads from a server)

@MainActor func seeded(_ served: Served, peers: String = peersAll, enrollment: EnrollmentRenderFixture = .empty) async -> ControllerModel {
    let model = ControllerModel(startBackgroundWork: false)
    var s = model.status
    s.installed = true; s.running = true; s.managedContract = true; s.ownershipVerified = true
    s.runtimeState = "managedHealthy"; s.recoveryInstalled = true; s.recoveryLoaded = true; s.safeToRestart = true
    s.version = PhoneApprovalsSwitch.minimumServer; s.installedVersion = PhoneApprovalsSwitch.minimumServer
    s.activeJobs = 0; s.activeTranscriptionSessions = 0
    s.pairingSupported = true; s.whisperReady = true
    model.status = s
    model.setupGuide.chooseDevicePath(.mac)
    model.webKey = await webKey(served, enrollment: enrollment)
    model.glassesPairing = await pairing(peers)
    model.phoneSignIn = await phoneSignIn()
    return model
}

let iphone = PhoneApprovalsSwitch.Phone(name: "example-iphone", ipv4: "100.64.0.11")

/// The hub page's background and environment around one card.
struct HubPage<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content
            .environment(\.settingsHubHosted, true)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(TodayInk.page)
    }
}

/// The Phone and web card in ControlPanel.hubGlasses order (UT-29, PK-02, PK-01, WB-01), with the switch row on one step.
struct PhoneCard: View {
    @ObservedObject var model: ControllerModel
    let row: PhoneApprovalsSwitchRow
    /// The page's confirm, drawn over the whole card as ControlPanel.panelWithPhoneConfirm draws it over the page.
    @ObservedObject var confirm: PhoneApprovalsConfirm
    var body: some View {
        HubPage {
            SettingsHubCard(group: SettingsHubCatalog.group("glasses.phone")!, advancedCount: 0, advancedOpen: .constant(false)) {
                PhoneSignInBlock(model: model, state: model.phoneSignIn, polls: false)
                SettingsHubBlock { row }
                WebKeySettingsBlock(state: model.webKey, refreshes: false)
                SettingsHubWebRevokeRow(model: model, phone: model.phoneSignIn)
            } advanced: { EmptyView() }
        }
        .cosConfirm(
            confirm.shown?.title ?? "Are you sure?",
            isPresented: Binding(get: { confirm.shown != nil }, set: { if !$0 { confirm.shown = nil } }),
            message: confirm.shown?.message ?? "",
            actions: confirm.shown?.actions ?? [.cancel()]
        )
    }
}

@main @MainActor struct PhoneApprovalsRender {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard NSHomeDirectory().contains("cos-home-render") else { fputs("run through Tests/run-phone-approvals-render.sh (a scratch home)\n", stderr); exit(2) }
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var count = 0

        // The renders check their own fixtures first, so a picture can never show a state it does not claim.
        precondition(!SettingsHubCatalog.drawn("PK-02", view: .basic) && SettingsHubCatalog.drawn("PK-02", view: .all), "PK-02 is All only")
        let off = await seeded(.off)
        let pending = await seeded(.on(signerTls: tlsPending))
        let certsOff = await seeded(.on(signerTls: tlsCertsOff))
        let ready = await seeded(.on(signerTls: tlsReady))
        let noPhone = await seeded(.off, peers: peersNoPhone)
        let request = await seeded(.on(signerTls: tlsReady), enrollment: .request)
        let failedCheck = await seeded(.on(signerTls: tlsReady), enrollment: .failure)
        precondition(ready.webKey.card == nil && ready.webKey.enrollmentProblem == nil && ready.webKey.enrollmentURL != nil, "empty enrollment setup fixture")
        precondition(!off.webKey.visible && !PhoneApprovalsSwitch.isOn(off.webKey.mode), "off fixture")
        precondition(pending.webKey.authority && pending.webKey.anchorRegisteredHere && pending.webKey.signerTLSLine == WebKeySignerTLS.line("pending"), "pending fixture")
        precondition(certsOff.webKey.signerTLSLine == WebKeySignerTLS.certsOff, "certs-off fixture")
        precondition(ready.webKey.authority && ready.webKey.signerTLSLine == nil, "ready fixture")
        let listed = PhoneApprovalsSwitch.phones((off.glassesPairing.tailscale?.peers ?? []).map {
            PhoneApprovalsSwitch.Peer(os: $0.os, dns: $0.dns, ipv4: $0.ipv4, sameUser: $0.sameUser)
        })
        precondition(listed.map(\.name) == ["example-ipad", "example-iphone"], "the picker lists this account's iOS devices only")

        // PA-C (2026-11-15): On only for a server that proves the SR-15 fix. Executes the app's one sender of
        // set-phone-approvals, ControllerModel.setPhoneApprovals, with a recorder in place of the helper (`run`), so nothing
        // here can reach a helper even if a gate breaks. A server without the fix: on sends nothing for any phone. A server
        // with it: on is sent only with the disclosure for its exact name. Off is sent as before.
        let ready0 = await seeded(.offReady(issued: false))
        precondition(!ready0.webKey.visible && ready0.webKey.onReadiness?.canTurnOn == true && ready0.webKey.onReadiness?.publicName == host, "fixed-off fixture")
        var sent: [[String]] = []
        let record: (String, [String]) -> Void = { command, arguments in sent.append([command] + arguments) }
        for phone in [iphone, PhoneApprovalsSwitch.Phone(name: "example-ipad", ipv4: "100.64.0.21")] {
            off.setPhoneApprovals(on: true, phone: phone, disclosedName: host, run: record)
            pending.setPhoneApprovals(on: true, phone: phone, run: record)
            ready0.setPhoneApprovals(on: true, phone: phone, run: record)
        }
        off.setPhoneApprovals(on: true, phone: nil, run: record)
        precondition(sent.isEmpty && !off.busy && !pending.busy && !ready0.busy, "phone approvals on: nothing without the fix or the disclosure")
        ready0.setPhoneApprovals(on: true, phone: iphone, disclosedName: host, run: record)
        precondition(sent == [["set-phone-approvals", "on", iphone.ipv4]], "phone approvals on: sent with the agreed name")
        sent = []
        pending.setPhoneApprovals(on: false, phone: nil, run: record)
        precondition(sent == [["set-phone-approvals", "off"]] && !pending.busy, "phone approvals off stays reachable: setPhoneApprovals sends off")
        print("PASS phone approvals on: sent only with the server's proof and the disclosed name; off sent as before")
        // The mount: an off server without the fix shows no row in either view; with the fix, the turn-on row in All only;
        // a server that is on shows the Off row in both.
        precondition(!PhoneApprovalsSwitch.mounted(serverVersion: off.status.version, rowDrawn: true, on: PhoneApprovalsSwitch.isOn(off.webKey.mode), pendingOff: false,
                                                   readiness: off.webKey.onReadiness)
                     && PhoneApprovalsSwitch.mounted(serverVersion: ready0.status.version, rowDrawn: true, on: false, pendingOff: false, readiness: ready0.webKey.onReadiness)
                     && !PhoneApprovalsSwitch.mounted(serverVersion: ready0.status.version, rowDrawn: false, on: false, pendingOff: false, readiness: ready0.webKey.onReadiness)
                     && PhoneApprovalsSwitch.mounted(serverVersion: pending.status.version, rowDrawn: false, on: PhoneApprovalsSwitch.isOn(pending.webKey.mode), pendingOff: false,
                                                     readiness: pending.webKey.onReadiness),
                     "phone approvals mount: none without the fix, the turn-on row in All with it, the Off row in Basic and All while on")
        // The Off row's anchor is one Basic never hides (an id the catalog does not know); PK-02 itself is All only.
        let offAnchor = PhoneApprovalsSwitch.anchorID(on: true, pendingOff: false)
        precondition(SettingsHubCatalog.drawn(offAnchor, view: .basic) && SettingsHubCatalog.drawn(offAnchor, view: .all)
                     && SettingsHubCatalog.item(offAnchor) == nil && PhoneApprovalsSwitch.anchorID(on: false, pendingOff: false) == "PK-02",
                     "phone approvals Off row: its anchor draws in Basic and All")
        precondition(PhoneApprovalsSwitch.phones((noPhone.glassesPairing.tailscale?.peers ?? []).map {
            PhoneApprovalsSwitch.Peer(os: $0.os, dns: $0.dns, ipv4: $0.ipv4, sameUser: $0.sameUser)
        }).isEmpty, "no-phone fixture")

        // The whole window, Glasses and iPhone. 0.5.392: no switch for a Mac that is off, in Basic or All; a Mac that is on
        // gets the Off row in both.
        UserDefaults.standard.set(SettingsHubView.basic.rawValue, forKey: SettingsHubView.key)
        count += try page(ControlPanel.hubFixture(model: off, category: .glasses), width: 1280, height: 1100, name: "page-1-basic-no-switch-1280", out: out)
        count += try page(ControlPanel.hubFixture(model: pending, category: .glasses), width: 1280, height: 1400, name: "page-5-basic-on-off-row-1280", out: out)
        UserDefaults.standard.set(SettingsHubView.all.rawValue, forKey: SettingsHubView.key)
        count += try page(ControlPanel.hubFixture(model: off, category: .glasses), width: 1280, height: 1100, name: "page-2-all-no-switch-1280", out: out)
        count += try page(ControlPanel.hubFixture(model: ready0, category: .glasses), width: 1280, height: 1100, name: "page-6-all-fixed-server-switch-1280", out: out)
        count += try page(ControlPanel.hubFixture(model: pending, category: .glasses), width: 1280, height: 1400, name: "page-3-all-on-certificate-pending-1280", out: out)
        count += try page(ControlPanel.hubFixture(model: pending, category: .glasses), width: 760, height: 1500, name: "page-4-all-on-certificate-pending-760", out: out)

        count += try page(ControlPanel.hubFixture(model: request, category: .glasses), width: 760, height: 1700, name: "page-7-pending-enrollment-760", out: out)
        count += try page(ControlPanel.hubFixture(model: ready, category: .glasses), width: 760, height: 1900, name: "page-8-empty-enrollment-760", out: out)
        count += try page(ControlPanel.hubFixture(model: failedCheck, category: .glasses), width: 760, height: 1700, name: "page-9-enrollment-check-failed-760", out: out)

        // The card, one step each.
        let cardWidth: CGFloat = 720 + 32
        // PA-C: the turn-on steps, on a server that proves the fix and has not asked for a certificate yet.
        let steps: [(String, ControllerModel, PhoneApprovalsSwitchRow.FixtureStep, RestartApply.Work)] = [
            ("card-1-disclosure-not-agreed", ready0, .disclosure(agreed: false), .init()),
            ("card-2-disclosure-agreed", ready0, .disclosure(agreed: true), .init()),
            ("card-3-confirm-turn-on", ready0, .confirmOn(iphone), .init()),
            ("card-6-confirm-turn-off", pending, .confirmOff, .init()),
        ]
        for (name, model, step, work) in steps {
            let confirm = PhoneApprovalsConfirm()
            let row = PhoneApprovalsSwitchRow.renderFixture(model: model, state: model.webKey, pairing: model.glassesPairing, work: work,
                                                            confirm: confirm, step: step)
            count += try card(PhoneCard(model: model, row: row, confirm: confirm), width: cardWidth, name: name, out: out)
        }
        for (name, model) in [("card-7-on-https-certificates-off", certsOff), ("card-8-on-certificate-ready", ready),
                              ("card-9-pending-enrollment", request), ("card-10-enrollment-check-failed", failedCheck)] {
            let confirm = PhoneApprovalsConfirm()
            let row = PhoneApprovalsSwitchRow(model: model, state: model.webKey, pairing: model.glassesPairing, work: .init(), locked: false, confirm: confirm)
            count += try card(PhoneCard(model: model, row: row, confirm: confirm), width: cardWidth, name: name, out: out)
        }

        // The picker's menu is a system menu, which an offscreen render cannot open; this is what it lists.
        print("picker lists: \(listed.map(\.name).joined(separator: ", ")) (not friend-iphone, another account; not example-laptop, a Mac)")
        print("disclosure: \(PhoneApprovalsSwitch.disclosureTitle(host)) | \(PhoneApprovalsSwitch.disclosureMessage(host)) | \(PhoneApprovalsSwitch.disclosureAgree(host))")
        print("confirm on: \(PhoneApprovalsSwitch.confirmOnTitle(iphone)) | \(PhoneApprovalsSwitch.confirmOnMessage(iphone, publicName: host))")
        print("confirm off: \(PhoneApprovalsSwitch.confirmOffTitle) | \(PhoneApprovalsSwitch.confirmOffMessage)")
        print("amber lines: pending \"\(WebKeySignerTLS.line("pending"))\"; certs off \"\(WebKeySignerTLS.certsOff)\"")
        print("PhoneApprovalsRender wrote \(count) PNGs")
    }

    /// A Settings window at a fixed size, dark then light.
    static func page<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String, out: URL) throws -> Int {
        try draw(view.frame(width: width, height: height), width: width, height: height, name: name, out: out)
    }

    /// One card at `width`, as tall as it wants (its fitting height), dark then light.
    static func card<V: View>(_ view: V, width: CGFloat, name: String, out: URL) throws -> Int {
        let sizer = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true).cosControlTheme())
        sizer.layoutSubtreeIfNeeded()
        let height = max(160, ceil(sizer.fittingSize.height))
        return try draw(view.frame(width: width, height: height, alignment: .top), width: width, height: height, name: name, out: out)
    }

    static func draw<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String, out: URL) throws -> Int {
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let host = NSHostingView(rootView: view.cosControlTheme())
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance); host.appearance = NSAppearance(named: appearance)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
            for _ in 0..<10 { RunLoop.main.run(until: Date().addingTimeInterval(0.12)); host.layoutSubtreeIfNeeded() }
            host.displayIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
            host.cacheDisplay(in: host.bounds, to: rep)
            let word = appearance == .darkAqua ? "dark" : "light"
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("\(name)-\(word).png"))
            window.close()
        }
        return 2
    }
}
