import Foundation
import CryptoKit
import Security

// Glasses pairing (contract 2026-10-09, server 6.67.0). Pure: no process is spawned, no file is read and nothing is
// fetched here. `cos-control-helper tailscale-status | tailscale-whois | pairing-code | pairing-status |
// pairing-decision` wire the real calls in (HelperSources/main.swift), and Tests/PairingCoreChecks.swift drives this
// file alone with fixtures from a real `tailscale status --json`. Never a pairing code, nonce or token in a log line.

enum TailscaleCore {
    /// The standalone build (io.tailscale.ipn.macsys) and the App Store build (io.tailscale.ipn.macos) both install
    /// here, and both bundle binaries act as the CLI. `/usr/local/bin/tailscale` is an optional shim: never relied on.
    static let appPath = "/Applications/Tailscale.app"
    static let binaryRelative = "Contents/MacOS/Tailscale"
    static let bundles = ["io.tailscale.ipn.macsys": "standalone", "io.tailscale.ipn.macos": "appStore"]
    static let timeout: TimeInterval = 6

    /// The app folder to use. Only an isolated /tmp test home may point at a stand-in app.
    static func app(environment: [String: String]) -> String {
        if let home = environment["COS_CONTROL_TEST_HOME"], home.hasPrefix("/tmp/"),
           let fake = environment["COS_CONTROL_TEST_TAILSCALE_APP"], fake.hasPrefix("/tmp/") { return fake }
        return appPath
    }

    static func binary(app: String) -> String { (app as NSString).appendingPathComponent(binaryRelative) }

    /// The child's environment. PROVEN 2026-10-08 (bisected over all 68 variables) and re-checked 2026-10-09: without
    /// SHLVL the bundle binary tries to start the GUI, prints "The Tailscale GUI failed to start ... CLIError error 3"
    /// and still exits 0. With SHLVL=1 it acts as the CLI. The helper is started by the app with no SHLVL, so it is
    /// always set here. The rest is a small fixed set: nothing of the helper's own environment leaks through.
    static func childEnvironment(from environment: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG"] {
            if let value = environment[key], !value.isEmpty { out[key] = value }
        }
        out["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        out["SHLVL"] = "1"
        return out
    }

    struct Peer: Equatable, Sendable {
        var os: String
        var dns: String
        var ipv4: String?
        var online: Bool
        var sameUser: Bool
        var json: [String: Any] {
            ["os": os, "dns": dns, "ipv4": ipv4 ?? NSNull(), "online": online, "sameUser": sameUser]
        }
    }

    struct Status: Equatable, Sendable {
        var installed = false
        var running = false
        var backendState: String?
        var selfIPv4: String?
        var selfDNS: String?
        var peers: [Peer] = []
        var bundle: String?
        var error: String?
        var json: [String: Any] {
            ["installed": installed, "running": running, "backendState": backendState ?? NSNull(),
             "selfIPv4": selfIPv4 ?? NSNull(), "selfDNS": selfDNS ?? NSNull(), "peers": peers.map(\.json),
             "bundle": bundle ?? NSNull(), "error": error ?? NSNull()]
        }
    }

    static func isIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3 && part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber) && (Int(part) ?? 256) <= 255
                && !(part.count > 1 && part.first == "0")
        }
    }

    /// 100.64.0.0/10, the Tailscale range.
    static func isTailnet(_ value: String) -> Bool {
        guard isIPv4(value) else { return false }
        let octets = value.split(separator: ".").compactMap { Int($0) }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }

    static func firstIPv4(_ value: Any?) -> String? { (value as? [Any])?.compactMap { $0 as? String }.first(where: isIPv4) }

    /// MagicDNS names end in a dot in the JSON.
    static func cleanDNS(_ value: Any?) -> String? {
        guard var name = value as? String, !name.isEmpty else { return nil }
        while name.hasSuffix(".") { name.removeLast() }
        return name.isEmpty ? nil : name
    }

    /// The node's own label ("example-iphone" of "example-iphone.tail00000a.ts.net").
    static func shortName(_ dns: String) -> String { String(dns.split(separator: ".").first ?? Substring(dns)) }

    /// The JSON object in the output, which can carry a warning line around it.
    static func jsonObject(_ output: String) -> [String: Any]? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(output[start...end].utf8)) as? [String: Any]
    }

    /// Self.UserID from `status --json`, for whois's sameUser.
    static func selfUserID(statusOutput: String?) -> String? {
        guard let output = statusOutput, let object = jsonObject(output) else { return nil }
        return userID((object["Self"] as? [String: Any])?["UserID"])
    }

    private static func userID(_ value: Any?) -> String? {
        if let number = value as? NSNumber { return number.stringValue }
        if let text = value as? String, !text.isEmpty { return text }
        return nil
    }

    /// `status --json`. Read: Self.TailscaleIPs (first IPv4), Self.DNSName, BackendState, and per peer OS, DNSName,
    /// TailscaleIPs, Online and UserID == Self.UserID. Never HostName: iOS reports "localhost".
    static func parseStatus(installed: Bool, bundle: String?, output: String?) -> Status {
        var status = Status(installed: installed, bundle: bundle)
        guard installed else { return status }
        guard let output else { status.error = "Tailscale did not answer in time."; return status }
        guard let object = jsonObject(output) else {
            let line = output.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            status.error = line.contains("GUI failed to start") || line.contains("CLIError")
                ? "Tailscale could not be read. Open the Tailscale app once, then check again."
                : line.isEmpty ? "Tailscale gave no status." : String(line.prefix(200))
            return status
        }
        status.backendState = object["BackendState"] as? String
        status.running = status.backendState == "Running"
        let me = object["Self"] as? [String: Any] ?? [:]
        status.selfIPv4 = firstIPv4(me["TailscaleIPs"]) ?? firstIPv4(object["TailscaleIPs"])
        status.selfDNS = cleanDNS(me["DNSName"])
        let myUser = userID(me["UserID"])
        var peers: [Peer] = []
        for case let peer as [String: Any] in (object["Peer"] as? [String: Any] ?? [:]).values {
            guard let dns = cleanDNS(peer["DNSName"]) else { continue }
            let theirs = userID(peer["UserID"])
            peers.append(Peer(os: peer["OS"] as? String ?? "", dns: dns, ipv4: firstIPv4(peer["TailscaleIPs"]),
                              online: peer["Online"] as? Bool == true, sameUser: myUser != nil && theirs == myUser))
        }
        status.peers = peers.sorted { $0.dns < $1.dns }
        return status
    }

    /// `whois --json <ip>` as {found, node, os, user, sameUser}. sameUser: the device's account (UserProfile.ID) is
    /// this Mac's own (status Self.UserID); false when either is unknown. "peer not found" (exit 1) is an answer.
    static func parseWhois(code: Int32?, output: String?, selfUser: String? = nil) -> [String: Any] {
        guard let output else { return ["found": false, "sameUser": false, "error": "Tailscale did not answer in time."] }
        if let object = jsonObject(output), let node = object["Node"] as? [String: Any] {
            let name = cleanDNS(node["Name"]).map(shortName) ?? (node["ComputedName"] as? String) ?? ""
            let os = (node["Hostinfo"] as? [String: Any])?["OS"] as? String
            let profile = object["UserProfile"] as? [String: Any]
            let user = profile?["DisplayName"] as? String
            let theirs = userID(profile?["ID"]) ?? userID(node["User"])
            let same = selfUser != nil && theirs != nil && theirs == selfUser
            return ["found": !name.isEmpty, "node": name, "os": os ?? NSNull(), "user": user ?? NSNull(), "sameUser": same]
        }
        if output.contains("peer not found") { return ["found": false, "sameUser": false] }
        let line = output.split(separator: "\n").first.map(String.init) ?? ""
        return ["found": false, "sameUser": false, "error": String(line.prefix(200))]
    }
}

enum PairingCore {
    /// The server's failure reasons: `PairingReason` in cos-glasses-server server/lib/glasses-pairing.ts (6.67.0), the
    /// one list both sides follow. The helper adds its own three: server_too_old, token_rejected, unreachable.
    static let serverReasons: Set<String> = ["expired", "used", "locked", "rate_limited", "not_loopback", "not_allowed_network",
                                             "unknown_code", "denied", "draining", "bad_request"]

    /// `capabilities.pairing = { version: 1 }` in /api/health. Missing means a server older than 6.67.0.
    static func supported(health: [String: Any]?) -> Bool {
        guard let pairing = (health?["capabilities"] as? [String: Any])?["pairing"] as? [String: Any],
              let version = pairing["version"] as? NSNumber else { return false }
        return version.intValue >= 1
    }

    /// Made by the phone: 16 to 64 characters from [A-Za-z0-9_-].
    static func validNonce(_ value: String) -> Bool {
        (16...64).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 45 || byte == 95
        }
    }

    static func decision(_ word: String) -> Bool? { word == "allow" ? true : word == "deny" ? false : nil }

    static func codeBody(allowLan: Bool) -> String { allowLan ? #"{"allowLan":true}"# : #"{"allowLan":false}"# }

    static func decisionBody(nonce: String, allow: Bool) -> String? {
        guard validNonce(nonce) else { return nil }
        return #"{"nonce":"\#(nonce)","allow":\#(allow)}"#
    }

    /// The server's answer as the helper's details: the body as it came on success, else `reason` (the server's own when
    /// it is one of the contract's, `server_too_old` for a bare 404, `token_rejected` for 401, `http_<n>` otherwise) and
    /// its message. Every answer has `reason` (null on success) and `httpStatus`, so the app never reads an error as data.
    static func answer(status: Int?, body: [String: Any]?) -> [String: Any] {
        guard let status else {
            return ["reason": "unreachable", "httpStatus": NSNull(), "message": "The COS server did not answer. Check that it is running."]
        }
        if (200...299).contains(status) {
            var details = body ?? [:]
            details["reason"] = NSNull()
            details["httpStatus"] = status
            return details
        }
        let given = body?["reason"] as? String
        let reason: String
        if let given, serverReasons.contains(given) { reason = given }
        else if status == 404 { reason = "server_too_old" }
        else if status == 401 { reason = "token_rejected" }
        else { reason = "http_\(status)" }
        let message = (body?["message"] as? String).map { String($0.prefix(300)) } ?? message(reason)
        return ["reason": reason, "httpStatus": status, "message": message]
    }

    static func message(_ reason: String) -> String {
        switch reason {
        case "server_too_old": "Pairing needs server 6.67 or newer. Update the server."
        case "token_rejected": "The server refused this Mac's pairing token."
        case "draining": "The server is restarting. Try again in a moment."
        case "rate_limited": "Too many tries. Wait a minute."
        case "expired": "That request expired."
        case "used": "That was already decided."
        case "unknown_code": "That request is no longer waiting."
        default: "Pairing was refused (\(reason))."
        }
    }
}

// MARK: - Open COS on your phone (0.5.367, server 6.99.3)
//
// `cos-control-helper web-handoff` and `web-device-code` (HelperSources/main.swift) POST these two loopback routes with the
// pairing token, behind the same managed-server check as Copy token, and pass only what this maps. Pure, so
// Tests/PairingCoreChecks.swift drives it alone. SECRET BOUNDARY: the phone link carries a one-use sign-in ticket and the code
// signs a browser in. Both go to stdout for the app and nowhere else: never a progress line, a log or a message. The token never
// leaves the helper.
enum WebSignInCore {
    /// One ticket, single use, 2 minutes. `phoneUrl` (6.99.3) is the tailnet link for the QR; older servers send only `url`.
    static let handoffPath = "/api/web-session/handoff"
    /// "XXXX-XXXX", single use, 5 minutes (6.99.1).
    static let deviceCodePath = "/api/web-session/device-code"

    /// A 404 is a server without the route, so it needs a newer server. Any other status is the server's answer.
    static func transport(status: Int) -> String { status == 404 ? "unsupported" : "answered" }

    /// The server's refusal code (`error` or `reason`), never its text.
    static func errorCode(_ body: [String: Any]?) -> String? {
        for key in ["error", "reason"] {
            if let text = body?[key] as? String, text.range(of: #"\A[a-z_]{1,64}\z"#, options: .regularExpression) != nil { return text }
        }
        return nil
    }

    /// An ISO 8601 time the app can read, as the server sent it.
    static func expiry(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty, text.count <= 40 else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) != nil || ISO8601DateFormatter().date(from: text) != nil ? text : nil
    }

    /// A MagicDNS name, as the server keeps it (normalizeTailscaleDnsName): lower case labels under .ts.net.
    static func tailnetName(_ host: String) -> Bool {
        host.count <= 253
            && host.range(of: #"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\.ts\.net\z"#,
                          options: .regularExpression) != nil
    }

    /// The link the QR may carry: http or https, a tailnet host (100.64.0.0/10 or a name under .ts.net, so the QR only works on
    /// the person's tailnet), the /control page, and exactly one query item, `handoff`, in the server's ticket grammar. When the
    /// answer names its ticket, the link must carry that one. No user, password or fragment.
    static func phoneURLValid(_ text: String, ticket: String?) -> Bool {
        guard text.utf8.count <= 512, let parts = URLComponents(string: text),
              let scheme = parts.scheme, scheme == "http" || scheme == "https",
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let host = parts.host, TailscaleCore.isTailnet(host) || tailnetName(host),
              parts.path == "/control",
              let items = parts.queryItems, items.count == 1, items[0].name == "handoff",
              let value = items[0].value, value.range(of: #"\A[A-Za-z0-9_-]{24,64}\z"#, options: .regularExpression) != nil else { return false }
        return ticket.map { $0 == value } ?? true
    }

    /// `web-handoff`'s details. Always `transport` and `httpStatus`. A 200 adds `phone`: `ready` with `phoneUrl` and `expiresAt`;
    /// `no_tailnet` (phoneUrl null: this Mac has no tailnet address); `needs_update` (no phoneUrl at all: a server before 6.99.3);
    /// `unreadable` for anything else. Never the loopback `url`, the `tailnet` pair or the bare ticket: the QR shows one link only,
    /// since the sign-in cookie belongs to the origin it was opened on. Another status adds the server's `error` code.
    static func handoffAnswer(status: Int, body: [String: Any]?) -> [String: Any] {
        var out: [String: Any] = ["transport": transport(status: status), "httpStatus": status]
        guard status == 200 else {
            if let code = errorCode(body) { out["error"] = code }
            return out
        }
        guard let body, body["ok"] as? Bool != false else { out["phone"] = "unreadable"; return out }
        guard body.keys.contains("phoneUrl") else { out["phone"] = "needs_update"; return out }
        if body["phoneUrl"] is NSNull { out["phone"] = "no_tailnet"; return out }
        guard let link = body["phoneUrl"] as? String, phoneURLValid(link, ticket: body["ticket"] as? String),
              let expiresAt = expiry(body["expiresAt"]) else { out["phone"] = "unreadable"; return out }
        out["phone"] = "ready"
        out["phoneUrl"] = link
        out["expiresAt"] = expiresAt
        return out
    }

    /// `web-device-code`'s details. Always `transport` and `httpStatus`. A 200 adds `code` ("XXXX-XXXX", Crockford letters and
    /// digits) and `expiresAt`, or `unreadable: true`. Another status adds the server's `error` code.
    static func deviceCodeAnswer(status: Int, body: [String: Any]?) -> [String: Any] {
        var out: [String: Any] = ["transport": transport(status: status), "httpStatus": status]
        guard status == 200 else {
            if let code = errorCode(body) { out["error"] = code }
            return out
        }
        guard let body, body["ok"] as? Bool != false, let code = body["code"] as? String,
              code.range(of: #"\A[0-9A-Z]{4}-[0-9A-Z]{4}\z"#, options: .regularExpression) != nil,
              let expiresAt = expiry(body["expiresAt"]) else { out["unreadable"] = true; return out }
        out["code"] = code
        out["expiresAt"] = expiresAt
        return out
    }
}

/// Phone approvals (server 6.99.31, flag COS_WEB_KEY_AUTHORITY, default off). `cos-control-helper web-key --op <op>` carries
/// COS Control's calls to /api/web-key/* over loopback with the pairing token (the helper reads it; the app never does).
/// Pure: the op table, the stdin bodies it accepts and the answer it emits. Tests/WebKeyChecks.swift drives it.
enum WebKeyHelperCore {
    struct Call: Equatable {
        let method: String
        let path: String
        /// The exact keys a stdin body must have (every value a short string), or nil for no body.
        let bodyKeys: Set<String>?
    }

    static let calls: [String: Call] = [
        "activation-challenge": Call(method: "POST", path: "/api/web-key/activation/challenge", bodyKeys: ["device"]),
        "activation": Call(method: "POST", path: "/api/web-key/activation", bodyKeys: ["statement", "signature"]),
        "activation-off": Call(method: "DELETE", path: "/api/web-key/activation", bodyKeys: []),
        "status": Call(method: "GET", path: "/api/web-key/status", bodyKeys: nil),
        "pending": Call(method: "GET", path: "/api/web-key/enroll/pending", bodyKeys: nil),
        "keys": Call(method: "GET", path: "/api/web-key/keys", bodyKeys: nil),
        // Review B1: the anchor's self-signed statement. The route takes loopback, no proxy headers, and the token.
        "anchor": Call(method: "POST", path: "/api/web-key/anchor", bodyKeys: ["anchorPub", "statement", "signature"]),
        "approve": Call(method: "POST", path: "/api/web-key/enroll/approve", bodyKeys: ["enrollId", "anchorSig"]),
        "revoke": Call(method: "POST", path: "/api/web-key/revoke", bodyKeys: ["kid", "reason"]),
        "revoke-all": Call(method: "POST", path: "/api/web-key/revoke-all", bodyKeys: []),
    ]
    /// The listener audit (review W9) is local, not a server call. `anchor-listeners` (0.5.383) is bootstrap's narrower
    /// audit for anchor registration alone: 3141 and 3143, no 3144 and no signer files (authority off serves no signer).
    static let ops: Set<String> = Set(calls.keys).union(["listeners", "anchor-listeners"])
    static let auditPorts = [3141, 3143, 3144]
    static let anchorAuditPorts = [3141, 3143]
    static let bodyMax = 4_096

    /// The JSON body to send, or nil when stdin is not exactly the op's shape: an object with the op's keys only, each value
    /// a string of 1 to 2048 characters from the base64url alphabet (plus `_` and lower case for `reason`).
    static func body(op: String, stdin: Data) -> String? {
        guard let call = calls[op], let keys = call.bodyKeys, stdin.count <= bodyMax,
              let object = (try? JSONSerialization.jsonObject(with: stdin.isEmpty ? Data("{}".utf8) : stdin)) as? [String: Any],
              Set(object.keys) == keys else { return nil }
        for (key, value) in object {
            guard let text = value as? String, !text.isEmpty, text.count <= 2048 else { return nil }
            if key == "device" {
                guard TailscaleCore.isTailnet(text) else { return nil }
                continue
            }
            let pattern = key == "reason" ? #"\A[a-z_]{1,64}\z"# : #"\A[A-Za-z0-9_-]+\z"#
            guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// What the app reads: the HTTP status and the server's JSON body as it came.
    static func answer(status: Int, body: [String: Any]?) -> [String: Any] {
        ["transport": "answered", "httpStatus": status, "body": body ?? [:]]
    }

    /// The listener audit's answer: the COS LaunchAgent's PID, and for each audited port every PID listening on it on any
    /// address, each with whether it runs under that LaunchAgent.
    static func listeners(servicePID: Int?, owners: [Int: [Int]], underService: (Int) -> Bool, ports audited: [Int] = auditPorts) -> [String: Any] {
        var ports: [String: Any] = [:]
        for port in audited {
            ports[String(port)] = (owners[port] ?? []).sorted().map { pid -> [String: Any] in ["pid": pid, "underService": underService(pid)] }
        }
        return ["servicePID": servicePID ?? 0, "ports": ports]
    }

    /// Bootstrap's anchor-scope answer: the same rows for 3141 and 3143 only, marked `scope: anchor`, with `stable` false
    /// when the service PID or any listener changed between the two lsof passes. It never carries signer `assets`.
    static func anchorListeners(servicePID: Int?, owners: [Int: [Int]], underService: (Int) -> Bool, stable: Bool) -> [String: Any] {
        var details = listeners(servicePID: servicePID, owners: owners, underService: underService, ports: anchorAuditPorts)
        details["scope"] = "anchor"
        details["stable"] = stable
        return details
    }
}

/// Trust comes from a resource sealed inside the signed Control bundle, never from the running server or active.json.
/// This module only parses and compares bytes. The helper owns signature validation, safe file reads and HTTPS.
enum WebKeyAssetsCore {
    struct Pins: Equatable, Sendable {
        let webControlManifestSha256: String
        let webSignerManifestSha256: String
    }
    static let resourceName = "web-key-assets.json"
    /// The approval page's files through server 7.0.50.
    static let signerPaths: Set<String> = ["/index.html", "/signer-proof.js", "/signer-store.js", "/signer.js", "/signer.css"]
    /// 0.5.400 (X1 and the lead, 2026-11-16): server 7.0.51 serves the approval page in the brand faces Control Web already ships.
    static let signerPathsWithFonts: Set<String> = signerPaths.union(["/fonts/DMSans.ttf", "/fonts/Fraunces.ttf"])
    /// A signer manifest lists EXACTLY one of these sets, never a subset or a mix. Both, because Control installs before the
    /// server (lead 2026-11-16 06:50): 0.5.400 must keep auditing a running 7.0.50 until 7.0.51 replaces it. The pinned manifest
    /// hash in web-key-assets.json still fixes the exact list for each release.
    static let signerPathSets: [Set<String>] = [signerPaths, signerPathsWithFonts]
    static let maximumFileBytes = 8 * 1024 * 1024
    static let maximumTreeBytes = 64 * 1024 * 1024
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func hex(_ value: Any?) -> String? {
        guard let text = value as? String, text.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil else { return nil }
        return text
    }
    static func pins(_ data: Data, version: String) -> Pins? {
        guard data.count <= 64 * 1024,
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(body.keys) == ["v", "releases"], let v = body["v"] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID(), v == 1,
              let releases = body["releases"] as? [String: Any], releases.count <= 32,
              version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil,
              let row = releases[version] as? [String: Any],
              Set(row.keys) == ["webControlManifestSha256", "webSignerManifestSha256"],
              let control = hex(row["webControlManifestSha256"]), let signer = hex(row["webSignerManifestSha256"]) else { return nil }
        return Pins(webControlManifestSha256: control, webSignerManifestSha256: signer)
    }
    static func safePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count <= 512,
              path.range(of: #"\A/[A-Za-z0-9_./-]+\z"#, options: .regularExpression) != nil else { return false }
        return !path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." || $0.hasPrefix(".") }
    }
    static func manifest(_ data: Data, sha: String, signer: Bool) -> [String: String]? {
        guard data.count <= 256 * 1024, hash(data) == sha,
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(body.keys) == ["v", "algorithm", "files"], let v = body["v"] as? NSNumber,
              CFGetTypeID(v) != CFBooleanGetTypeID(), v == 1, body["algorithm"] as? String == "sha256",
              let rows = body["files"] as? [String: Any], !rows.isEmpty, rows.count <= 2048 else { return nil }
        var result: [String: String] = [:]
        for (path, value) in rows { guard safePath(path), let sha = hex(value) else { return nil }; result[path] = sha }
        if signer, !signerPathSets.contains(Set(result.keys)) { return nil }
        return result
    }
    static func statusMatches(_ status: [String: Any], pins: Pins) -> Bool {
        guard status["enabled"] as? Bool == true, let control = status["integrity"] as? [String: Any],
              control["enabled"] as? Bool == true, control["ok"] as? Bool == true,
              control["manifestSha256"] as? String == pins.webControlManifestSha256,
              let signer = control["signer"] as? [String: Any], signer["enabled"] as? Bool == true,
              signer["ok"] as? Bool == true, signer["manifestSha256"] as? String == pins.webSignerManifestSha256 else { return false }
        return true
    }
    static func verified(_ bytes: Data, sha: String) -> Bool { bytes.count <= maximumFileBytes && hash(bytes) == sha }
    static func bundleResource(executable: URL) -> (app: URL, resource: URL)? {
        let executable = executable.standardizedFileURL
        guard executable.path == executable.resolvingSymlinksInPath().path,
              executable.lastPathComponent == "cos-control-helper",
              executable.deletingLastPathComponent().lastPathComponent == "Resources",
              executable.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Contents" else { return nil }
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app" else { return nil }
        let resource = executable.deletingLastPathComponent().appendingPathComponent(resourceName)
        guard resource.path == resource.resolvingSymlinksInPath().path else { return nil }
        return (app, resource)
    }
}

/// Routes the signer audit to this Mac's explicit tailnet listener. The server cannot choose a remote
/// destination: its bind report must intersect fresh local Tailscale identity and the audited PID's socket.
enum SignerAuditRouteCore {
    struct Route: Equatable, Sendable {
        let host: String
        let address: String
        var curlArguments: [String] { ["--resolve", host + ":3144:" + address, "--interface", address] }
    }

    static func route(host: String, status: [String: Any], local: TailscaleCore.Status) -> Route? {
        guard SignerTLSCore.trust(host: host) == .systemRoots,
              local.running, local.selfDNS == host,
              let address = local.selfIPv4, TailscaleCore.isTailnet(address),
              let bind = status["signerBind"] as? [String: Any],
              bind["scope"] as? String == "tailnet", bind["listening"] as? Bool == true,
              let addresses = bind["addresses"] as? [String], addresses.contains(address) else { return nil }
        return Route(host: host, address: address)
    }

    /// lsof is queried for this exact address/port, with -Fpn. A wildcard is not an explicit bind,
    /// and every returned socket must belong to the single previously audited managed process.
    static func ownsListener(_ output: String, pid: Int, route: Route) -> Bool {
        guard pid > 0 else { return false }
        var owner: Int?
        var found = false
        for row in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if row.isEmpty { continue }
            if row.first == "p" {
                guard let value = Int(row.dropFirst()), value == pid else { return false }
                owner = value
            } else if row.first == "f" {
                // macOS lsof emits the descriptor boundary even when only p/n were requested.
                let descriptor = row.dropFirst()
                guard owner == pid, !descriptor.isEmpty,
                      descriptor.utf8.allSatisfy({ (48...57).contains($0) }),
                      let value = Int(descriptor), value >= 0 else { return false }
            } else if row.first == "n" {
                guard owner == pid, row.dropFirst() == route.address + ":3144" else { return false }
                found = true
            } else { return false }
        }
        return found
    }
}

// MARK: - The signer audit's TLS trust (0.5.390; QA 2026-11-09 open question 2)

/// How Control's signer-file audit (HelperSources/main.swift, webKeyAssetAudit) trusts the HTTPS origin it fetches from.
///
/// The ts.net signer host is checked against the certificate authorities macOS ships, for that host name: close to what
/// the phone needs, not equal to it (SR-06: with custom anchors SecTrust applies no Certificate Transparency or by-date
/// distrust rules, and revocation is off). curl alone cannot say even that here. Apple's /usr/bin/curl adds any --cacert to the keychain's trust instead of
/// replacing it (the B2 builder's probe, 2026-11-09), and the keychain also trusts the admin-domain mkcert root for SSL,
/// whose private key is a user-readable file. So for the ts.net host curl writes out the chain it received, and
/// `trusted` judges that chain against the system trust domain ALONE, with the SSL policy for the host name. localhost
/// and IP targets keep Control's managed certificate. Pure: no process, file or network.
enum SignerTLSCore {
    /// The signer host shape the audit has always required: two or more labels, then ts.net, lower case.
    static let tsNetPattern = #"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\.ts\.net\z"#
    static func isTSNetHost(_ host: String) -> Bool {
        host.utf8.count <= 253 && host.range(of: tsNetPattern, options: .regularExpression) != nil
    }

    enum Trust: Equatable, Sendable {
        /// The ts.net signer host: the system trust domain alone, over the chain curl received (`trusted`).
        case systemRoots
        /// localhost and IP literals: Control's managed (mkcert) certificate, as before.
        case managedCert
    }

    static func trust(host: String) -> Trust? {
        if isTSNetHost(host) { return .systemRoots }
        if host == "localhost" || TailscaleCore.isIPv4(host) || isIPv6Literal(host) { return .managedCert }
        return nil
    }

    static func isIPv6Literal(_ host: String) -> Bool {
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        var address = in6_addr()
        return bare.contains(":") && inet_pton(AF_INET6, bare, &address) == 1
    }

    /// curl's trust and write-out arguments for one fetch. Never --insecure: curl keeps its own chain and hostname checks
    /// either way. For the ts.net host there is no --cacert (it would only add to the keychain's trust), and curl writes
    /// the status, its own count of the chain, then the chain it received, so the audit judges THAT connection's chain.
    static func curlTrustArguments(_ trust: Trust, managedCert: String) -> [String] {
        switch trust {
        case .systemRoots: return ["--write-out", "%{http_code}\n%{num_certs}\n%{certs}"]
        case .managedCert: return ["--cacert", managedCert, "--write-out", "%{http_code}"]
        }
    }

    /// curl's --write-out answer: the status code (line 1) and, for the ts.net host, the chain, leaf first. SR-02: curl's
    /// certinfo prints every extension value raw, so a leaf can carry extra PEM blocks ahead of its own; settled on Apple
    /// curl 8.7.1, Tests/fixtures/web-key/tls/curl-certinfo-injected.txt (num_certs 2, 3 blocks, the injected one first).
    /// So the chain is EMPTY (and judged untrusted) unless the PEM blocks number exactly curl's own %{num_certs} (line 2).
    static func curlAnswer(_ output: String) -> (code: String, chain: [Data]) {
        let lines = output.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        let code = lines.first.map(String.init) ?? ""
        let blocks = certificates(output)
        guard lines.count >= 2, let declared = Int(lines[1]), declared > 0, declared == blocks.count else { return (code, []) }
        return (code, blocks)
    }

    /// SR-07: curl's own TLS failures are a TLS problem, not a byte mismatch. 35 handshake, 51 and 60 the peer's
    /// certificate or name, 58 a local certificate problem. Anything else that is not 0 is served_signer_assets, as before.
    static let tlsExitCodes: Set<Int32> = [35, 51, 58, 60]
    static func curlFailureReason(exit: Int32) -> String { tlsExitCodes.contains(exit) ? "signer_tls" : "served_signer_assets" }

    /// The DER of every well-formed CERTIFICATE PEM block, in order. curl's certinfo text around them is ignored.
    static func certificates(_ text: String) -> [Data] {
        guard text.utf8.count <= 256 * 1024,
              let expression = try? NSRegularExpression(pattern: #"-----BEGIN CERTIFICATE-----\r?\n([A-Za-z0-9+/=\r\n]+?)-----END CERTIFICATE-----"#) else { return [] }
        let source = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            let body = source.substring(with: match.range(at: 1)).filter { $0 != "\r" && $0 != "\n" }
            guard let der = Data(base64Encoded: body), !der.isEmpty else { return nil }
            return der
        }
    }

    /// The trust anchors macOS ships: the system trust domain only. Never the admin or user domains, where the mkcert root
    /// (SSL) and any other locally added root live.
    static func systemRoots() -> [SecCertificate] {
        var list: CFArray?
        guard SecTrustSettingsCopyCertificates(.system, &list) == errSecSuccess, let roots = list as? [SecCertificate] else { return [] }
        return roots
    }

    /// Whether `chain` (leaf first) verifies for `host` at `date` against `anchors` ALONE: the SSL policy with the host
    /// name, anchors only, no network fetch. The audit passes systemRoots() and its ts.net host; the checks also pass a
    /// throwaway root, and real Let's Encrypt chains at a pinned date.
    static func trusted(chain: [Data], host: String, at date: Date, anchors: [SecCertificate]) -> Bool {
        evaluate(chain: chain, host: host, at: date, anchors: anchors).trusted
    }

    /// trusted(), with why it said no: "input" (the guard), "certificate" (a block that is not DER), "create" or "setup"
    /// (SecTrust would not take the inputs), or SecTrust's own error. The checks print it as evidence; the audit reads only
    /// the Bool.
    static func evaluate(chain: [Data], host: String, at date: Date, anchors: [SecCertificate]) -> (trusted: Bool, why: String) {
        // chain.count <= 8 is load-bearing: SecTrust accepts a padded chain (mutant TLS-14). The empty-input checks are
        // defence in depth, equivalent by observation on Darwin 27.2 (2026-11-10, otherwise-valid inputs, guard removed):
        // an empty host gets "certificate name does not match input" (no skipped name check), an empty anchor list gets
        // "ISRG Root X2 certificate is not trusted" (no fall back to the system roots), an empty chain gets create -50.
        // This code does not rely on that; "audit empty host", "audit empty anchors" and "audit empty chain" hold it.
        guard !chain.isEmpty, chain.count <= 8, !anchors.isEmpty, !host.isEmpty else { return (false, "input") }
        var certificates: [SecCertificate] = []
        for der in chain {
            guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return (false, "certificate") }
            certificates.append(certificate)
        }
        var made: SecTrust?
        let created = SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateSSL(true, host as CFString), &made)
        guard created == errSecSuccess, let trust = made else { return (false, "create \(created)") }
        guard SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetVerifyDate(trust, date as CFDate) == errSecSuccess else { return (false, "setup") }
        var error: CFError?
        let accepted = SecTrustEvaluateWithError(trust, &error)
        return (accepted, accepted ? "ok" : "SecTrust: " + (error.map { CFErrorCopyDescription($0) as String } ?? "no error"))
    }
}

/// Acceptance may commit even when its reply is lost. Every failed attempt clears the permit before reporting failure.
/// This seam drives the real helper transaction and injected failure-path checks; no environment or storage access here.
enum PhoneApprovalsActivationCore {
    enum Failure: Error { case clearUnconfirmed }
    static func run<T>(attempt: () throws -> Void, apply: () throws -> T, clear: () -> Bool) throws -> T {
        do {
            try attempt()
            return try apply()
        } catch {
            guard clear() else { throw Failure.clearUnconfirmed }
            throw error
        }
    }
    static func offCleared(deleteStatus: Int?, deleteBody: [String: Any]?, status: Int?, body: [String: Any]?) -> Bool {
        deleteStatus == 200 && deleteBody?["ok"] as? Bool == true && status == 200
            && body?["enabled"] as? Bool == false && body?["activationAccepted"] as? Bool == false
    }
}

/// 0.5.400 (X1's contract, 2026-11-16): `set-phone-approvals on` as one ordered sequence the checks drive with a fake server.
/// The server's own status decides first and nothing is written until it passes (onRefusal, with the already-on rule); then
/// the signed activation POST and the apply; any failure after the POST clears (PhoneApprovalsActivationCore). Because On
/// refuses whenever a grant or an enrolled key already exists, a clear can only follow a state that had neither: it removes
/// only this attempt's own permit, never a phone enrolled before it. No environment or storage access here.
enum PhoneApprovalsOnCore {
    struct Refused: Error, Equatable { let message: String }
    static func run<T>(status: Int?, body: [String: Any]?, disclosedName: String, attempt: () throws -> Void, apply: () throws -> T,
                       clear: () -> Bool) throws -> T {
        if let refusal = PhoneApprovalsCore.onRefusal(status: status, body: body, disclosedName: disclosedName) { throw Refused(message: refusal) }
        return try PhoneApprovalsActivationCore.run(attempt: attempt, apply: apply, clear: clear)
    }
}

/// 0.5.400 (X1's signer map, lead 2026-11-16 06:50): what an install, update, repair or rollback carries into the managed
/// server's environment (captureProviderEnvironment in HelperSources/main.swift). Each carried key comes from the prior runtime,
/// then the running LaunchAgent, then the helper's own process environment, EXCEPT the phone approvals switch: only
/// `set-phone-approvals` writes COS_WEB_KEY_AUTHORITY and COS_WEB_KEY_DEVICES, so an install run with either in its environment
/// carries the running value unchanged. Otherwise a stray COS_WEB_KEY_AUTHORITY=0 would write Off without the DELETE, and at boot
/// the server's reconcileOffAtBoot would call off() and revoke every enrolled phone key.
enum ProviderEnvironmentCore {
    static let switchOnly: Set<String> = [PhoneApprovalsCore.authorityKey, PhoneApprovalsCore.devicesKey]

    static func carried(keys: Set<String>, prior: [String: String], launchAgent: [String: String]?, process: [String: String]) -> [String: String] {
        var values = prior.filter { keys.contains($0.key) }
        if let launchAgent {
            for key in keys {
                if let value = launchAgent[key], !value.isEmpty { values[key] = value }
            }
        }
        for key in keys where !switchOnly.contains(key) {
            if let value = process[key], !value.isEmpty { values[key] = value }
        }
        return values
    }

    /// X1's contract (2b): the running LaunchAgent's switch must equal the saved runtime's. A difference means one of them was
    /// changed outside set-phone-approvals, and an install must not pick between them, so it refuses before writing anything.
    /// nil when they agree, when the LaunchAgent has no value, or when the saved runtime has none (adopting a server COS did not
    /// install takes the LaunchAgent's). Never names the values.
    static func switchMismatch(prior: [String: String], launchAgent: [String: String]?) -> String? {
        guard let launchAgent else { return nil }
        for key in switchOnly.sorted() {
            // An EMPTY running value counts (X1): the server reads "" as off, so a saved value it does not match is a change.
            guard let saved = prior[key], let running = launchAgent[key] else { continue }
            if running != saved { return mismatchMessage }
        }
        return nil
    }
    static let mismatchMessage = "Nothing was installed: the phone approvals setting the server runs with differs from the one COS saved, and your phone is still set up. To fix it, turn phone approvals off and on again in Settings (that removes the enrolled phone; enroll it again after), then try again."
}

// MARK: - The phone approvals switch (option A, lead 2026-11-11 21:31)

/// `cos-control-helper set-phone-approvals on <tailnet IPv4> | off`: the Settings switch (PK-02) turns phone approvals on
/// for one named phone, or off, through the managed provider environment (allowlist, drain lease, restart, proof,
/// rollback), never by a session editing ~/.cos-glasses/.env. Pure rules here; HelperSources/main.swift runs them.
///
/// Off WRITES COS_WEB_KEY_AUTHORITY=0. The server loads ~/.cos-glasses/.env only for keys the LaunchAgent did not set
/// (server/env.ts), so removing the key would let a hand-written .env line turn phone approvals back on.
enum PhoneApprovalsCore {
    static let authorityKey = "COS_WEB_KEY_AUTHORITY"
    static let devicesKey = "COS_WEB_KEY_DEVICES"
    /// The first server with the reopened phone approvals (SR-01 to SR-12). The integrator sets it to the integrated
    /// server's version; PhoneApprovalsSwitch.minimumServer (Sources/WebKeyCore.swift) must equal it (a check holds both).
    static let minimumServer = "7.0.50"
    static let legacyMinimumServer = "7.0.30"
    /// PA-C (2026-11-15), the reviewed return of On after the lead ruling of 2026-11-12 19:50 (review finding 9, SR-15). The
    /// helper is the real gate: before it writes anything for On it reads the server's token-authenticated GET
    /// /api/web-key/status itself (onRefusal) and requires the SR-15 fix (signerBindFixVersion at least this), a signer bound
    /// to this Mac's tailnet address only (signerBind.scope "tailnet"), and, before a first certificate, the exact name the
    /// person agreed to make public (--disclosed-name). Off never asks any of it. Both must equal PhoneApprovalsReadiness's
    /// (Sources/WebKeyCore.swift; a check holds both).
    static let requiredFixVersion: Int64 = 1
    static let tailnetScope = "tailnet"
    static let disclosedFlag = "--disclosed-name"

    enum Change: Equatable, Sendable {
        case on(device: String)
        case off
    }

    /// `on <IPv4 in 100.64.0.0/10> [--disclosed-name <name>.ts.net]` or `off`, and nothing else: no list, no other address.
    static func change(_ arguments: [String]) -> Change? {
        switch arguments.count {
        case 1 where arguments[0] == "off": return .off
        case 2 where arguments[0] == "on":
            let device = arguments[1]
            return TailscaleCore.isTailnet(device) ? .on(device: device) : nil
        default: return nil
        }
    }

    /// The name the person agreed may go into public certificate logs, when On carries one.
    static func disclosedName(_ arguments: [String]) -> String? {
        guard change(arguments) != nil, arguments.count == 4 else { return nil }
        return arguments[3]
    }

    /// Why the helper refuses On, from the server's own status read just before the change; nil when On may go ahead.
    /// Fails closed: no answer, an old server (no signerBindFixVersion), a bind that is not tailnet-only, a missing disclosure
    /// before a first certificate, or a disclosure for any name but the server's exact one all refuse.
    static func onRefusal(status: Int?, body: [String: Any]?, disclosedName: String?) -> String? {
        // A server without the fix answers 404 while off (the route falls through); no answer or any other status is not ready.
        guard status == 200, let body else { return status == 404 ? needsFix : notReady }
        guard let fix = integer(body["signerBindFixVersion"]), fix >= requiredFixVersion else { return needsFix }
        guard (body["signerBind"] as? [String: Any])?["scope"] as? String == tailnetScope else { return needsTailnetBind }
        let cert = body["certDisclosure"] as? [String: Any]
        let issued = cert?["issued"] as? Bool == true
        guard let name = (cert?["publicName"] as? String).flatMap(validName) else { return nameUnknown }
        // 0.5.400: after the checks an older or unfixed server answers for itself, before the disclosure decides On.
        if let refusal = alreadyOnRefusal(body) { return refusal }
        if let disclosedName { return disclosedName == name ? nil : disclosureStale }
        return issued ? nil : disclosureMissing
    }
    /// 0.5.400 (X1's signer map, lead 2026-11-16 06:50): On only from a server that holds no accepted activation, is not on,
    /// and reports no enrolled phone key. A failed On rolls back with DELETE /api/web-key/activation, the only clear a 7.0.50
    /// server has, and its disableActivation revokes EVERY key; refusing here means that rollback can only ever remove the
    /// grant this attempt created, never a phone enrolled before it. A key count that is present but not a whole number fails
    /// closed. Off never reads this. PhoneApprovalsReadiness.alreadyOn (Sources/WebKeyCore.swift) must agree (a check).
    static func alreadyOnRefusal(_ body: [String: Any]) -> String? {
        // X1 (2026-11-16): an answer that does not say whether a grant exists is never read as "none" (7.0.50 always sends it).
        guard let accepted = body["activationAccepted"] as? Bool else { return notReady }
        if accepted { return alreadyOn }
        if body["enabled"] as? Bool == true { return alreadyOn }
        if let raw = body["activeKeys"] {
            guard let keys = integer(raw) else { return alreadyOn }
            if keys > 0 { return alreadyOn }
        }
        return nil
    }
    static let alreadyOn = "Phone approvals are already on. To use another phone, turn them off first. That removes the phone enrolled now."
    static let notReady = "COS could not read the server's phone approvals status, so phone approvals stay off. Start the server and try again."
    static let needsFix = "This COS server cannot turn on phone approvals safely yet. Update the server first."
    static let needsTailnetBind = "Phone approvals stay off: the server could not limit your phone's connection to this Mac's Tailscale address. Check that Tailscale is connected."
    static let nameUnknown = "Phone approvals stay off: the server does not know this Mac's Tailscale name yet. Check that Tailscale is connected."
    static let disclosureMissing = "Phone approvals stay off: confirm first that this Mac's Tailscale name goes into public certificate logs."
    static let disclosureStale = "Phone approvals stay off: this Mac's Tailscale name is not the one you confirmed. Turn it on again to see the name."

    /// The server's own public name, validated (nil when null or malformed). onRefusal requires it before On; the helper keeps
    /// it and the post-restart proof requires the restarted server to report exactly the same name (review C4), so a rename or
    /// another tailnet between the check and the boot rolls the change back instead of certifying a name nobody agreed to.
    static func publicName(_ body: [String: Any]?) -> String? {
        ((body?["certDisclosure"] as? [String: Any])?["publicName"] as? String).flatMap(validName)
    }

    /// Review C5: a phone approvals change whose rollback itself failed. The state is unknown, so say plainly that phone
    /// approvals may still be on and how to turn them off. Any phone approvals write (on, or off, whose rollback restores on).
    static func warnsOnFailedRollback(_ values: [String: String]) -> Bool { change(fromEnvironment: values) != nil }
    static let rollbackFailed = "Phone approvals may still be on: COS could not undo this change. Turn them off in Settings, Glasses, phone and web, with the phone approvals switch (Remove phones and turn off), or run cos-control-helper set-phone-approvals off. Revoke all on that card stops every enrolled phone at once."

    /// A non-negative whole number from a server answer, never a boolean or a fraction (NSNumber bridges true to 1).
    static func integer(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d >= 0, d <= 9_007_199_254_740_991, d == d.rounded() else { return nil }
        return Int64(d)
    }

    /// A lowercase MagicDNS name, <node>.<tailnet>.ts.net. Must agree with PhoneApprovalsReadiness.validName (a check).
    static func validName(_ value: String) -> String? {
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.utf8.count <= 253, labels.count >= 4, labels.suffix(2).joined(separator: ".") == "ts.net" else { return nil }
        let ok = labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                && label.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }
        return ok ? value : nil
    }

    /// The provider environment to set and the keys to remove. Off writes "0" and only removes the devices list.
    static func environment(_ change: Change) -> (set: [String: String], remove: Set<String>) {
        switch change {
        case .on(let device): return ([authorityKey: "1", devicesKey: device], [])
        case .off: return ([authorityKey: "0"], [devicesKey])
        }
    }

    /// The restarted server proves the change through GET /api/web-key/status. On: 200, enabled true, authority mode
    /// (mode absent or "authority"). The origin is not required: a boot-time miss of the tailnet name is refreshed later
    /// (S1), and the Phone approvals line says so. Off: anything but an enabled authority answer (no route is a 404).
    /// PA-C: on is proven only when the restarted server also still reports the SR-15 fix, a tailnet-only signer bind and that
    /// 3144 is actually bound (listening true); a server that came back any other way fails the proof (after the bounded wait
    /// in proofStep), and the apply paths roll the change back.
    static func proven(_ change: Change, status: Int?, body: [String: Any]?, expectedName: String? = nil) -> Bool {
        let enabled = status == 200 && body?["enabled"] as? Bool == true
        let mode = body?["mode"]
        let authority = enabled && (mode == nil || mode as? String == "authority")
        let bind = body?["signerBind"] as? [String: Any]
        let bindFixed = (integer(body?["signerBindFixVersion"]) ?? 0) >= requiredFixVersion
            && bind?["scope"] as? String == tailnetScope && bind?["listening"] as? Bool == true
        let sameName = expectedName == nil || publicName(body) == expectedName
        switch change {
        case .on: return authority && bindFixed && sameName
        case .off: return !enabled
        }
    }

    /// PA-C, with PA-S's timing note (2026-11-15): the server plans the signer bind once at boot, and if Tailscale has no address
    /// then it reports scope "none" with reason "no_tailnet_address" until its rescan opens 3144 (up to 30 s after the address
    /// appears). So after an On restart that one answer means wait, for at most proofWaitSeconds; any other failure, including
    /// "bind_host_not_tailnet" or "https_unavailable", fails at once and the apply path rolls back. Off never waits.
    enum ProofStep: Equatable, Sendable { case proven, wait, fail }
    /// The server's not-yet-bound reasons that mean wait (PA-S fix round 1 added address_lost and listen_failed: the server
    /// retries or re-reads its interfaces every 30 s). Anything else that is not scope "tailnet" fails at once.
    static let proofWaitReasons: Set<String> = ["no_tailnet_address", "address_lost", "listen_failed"]
    static let proofWaitSeconds: Double = 45
    static let proofPollSeconds: Double = 2
    static func proofStep(_ change: Change, status: Int?, body: [String: Any]?, expectedName: String? = nil) -> ProofStep {
        if proven(change, status: status, body: body, expectedName: expectedName) { return .proven }
        guard change != .off, status == 200, let body, expectedName == nil || publicName(body) == expectedName,
              body["enabled"] as? Bool == true,
              body["mode"] == nil || body["mode"] as? String == "authority",
              (integer(body["signerBindFixVersion"]) ?? 0) >= requiredFixVersion,
              let bind = body["signerBind"] as? [String: Any] else { return .fail }
        if bind["scope"] as? String == "none", (bind["reason"] as? String).map(proofWaitReasons.contains) == true { return .wait }
        // PA-S: a read in the first milliseconds of boot can find 3144 still binding: scope tailnet, reason null, not listening.
        if bind["scope"] as? String == tailnetScope, bind["listening"] as? Bool == false, bind["reason"] == nil || bind["reason"] is NSNull { return .wait }
        return .fail
    }

    /// The change a provider-environment write makes, so both apply paths run requirePhoneApprovals after the restart.
    static func change(fromEnvironment values: [String: String]) -> Change? {
        switch values[authorityKey] {
        case "1"?: return values[devicesKey].map { .on(device: $0) }
        case "0"?: return .off
        default: return nil
        }
    }

    static let usage = "Use set-phone-approvals on <this phone's Tailscale IPv4 address> [--disclosed-name <this Mac's Tailscale name>], or set-phone-approvals off."
}
