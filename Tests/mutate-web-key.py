#!/usr/bin/env python3
"""Phone approvals (server 6.99.31): the mutation pass. Serial, one compile per mutant through Tests/compile-guard.sh (the
lane compiles Sources/WebKeyCore.swift, HelperSources/PairingCore.swift and the checks only), never run by Tests/run.sh.

Usage: mutate-web-key.py [<repo root>]. The unmutated lane must be green first and the run stops on a red one. Each mutant
must be applied exactly once, must fail the lane, and is attributed to the check or pin that names the behaviour
("check failed [<behaviour>]" or "web key pin FAILED [<behaviour>]"). Sources are restored after each, and the run says so.
MUTATE_ONLY="a|b" runs only the mutants whose names contain one of the parts (the baseline still runs first).
"""
import os, pathlib, subprocess, sys

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parents[1])
env = dict(os.environ)
LANE = "zsh Tests/run-web-key.sh"
C, V, P = "Sources/WebKeyCore.swift", "Sources/WebKeyViews.swift", "HelperSources/PairingCore.swift"
H, T = "HelperSources/main.swift", "Tests/WebKeyChecks.swift"
G = "Tests/fixtures/web-key/golden.json"
K = "Sources/SettingsHubCatalog.swift"
R = "Tests/fixtures/web-key/tls/README.md"
MV = "Sources/Views.swift"
RN = "Tests/PhoneApprovalsRender.swift"
M = "Sources/ControllerModel.swift"


def sh(cmd):
    r = subprocess.run(cmd, cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, shell=True)
    return r.returncode, r.stdout


mutants = [
    # Review W4: the card, from the bytes only.
    ("W4-1 extra display fields shown", C, "        guard Set(pending.keys).isSubset(of: WebKeyProtocol.pendingKeys) else { return .failure(.extraDisplayFields) }\n", "",
     "[W4 extra display fields]"),
    ("W4-2 the server's copy is not compared", C, "guard let object = copy as? [String: Any], WebKeyJCS.bytes(object) == bytes else", "guard copy is [String: Any] else",
     "[W4 approval copy]"),
    ("W4-3 the SAS is not recomputed", C, "sas == WebKeyProtocol.sas(challenge: challenge, spki: spki, phoneNonce: nonce) else", "true else", "[W4 sas from bytes]"),
    ("W4-4 the fingerprint is not recomputed", C, 'guard approval["spki_sha256"] as? String == WebKeyHash.sha256Hex(spki),\n              approval["fingerprint"] as? String == WebKeySPKI.fingerprint(spki) else',
     "guard true else", "[W4 fingerprint from bytes]"),
    ("W4-5 the kid is not recomputed", C, 'guard let kid = approval["kid"] as? String, kid == WebKeySPKI.kid(spki) else', 'guard let kid = approval["kid"] as? String else', "[W4 kid from bytes]"),
    ("W4-6 the commitment is not checked", C, 'guard approval["sasCommit"] as? String == WebKeyHash.sha256Hex(nonce) else { return .failure(.commitMismatch) }\n', "", "[W4 commit]"),
    ("W4-7 non-canonical bytes accepted", C, "        guard WebKeyJCS.bytes(approval) == bytes else { return .failure(.approvalNotCanonical) }\n", "", "[W4 canonical bytes]"),
    ("W4-8 aud not checked", C, 'guard approval["aud"] as? String == WebKeyProtocol.aud(anchorDER: anchorDER, rpId: host) else { return .failure(.audMismatch) }\n', "", "[card aud]"),
    ("W4-9 any port signs", C, "guard origin.hasPrefix(prefix), origin.hasSuffix(suffix) else { return nil }", "guard origin.hasPrefix(prefix) else { return nil }", "[origin]"),
    ("W4-10 exact approval keys not required", C, "guard Set(approval.keys) == WebKeyProtocol.approvalKeys else", "guard Set(approval.keys).isSuperset(of: WebKeyProtocol.approvalKeys) else", "[W4 exact keys]"),
    ("W4-11 the card draws the code (pins)", V, '            WebKeyLine(label: "Key", value: card.fingerprint, mono: true)\n',
     '            WebKeyLine(label: "Key", value: card.fingerprint, mono: true)\n            WebKeyLine(label: "Code", value: card.sas)\n', "[W4 card never shows the code]"),
    ("W4-12 a second card builder (pins)", C, "    var approveAllowed: Bool {", "    func spoofCard() -> WebKeyApprovalCard { WebKeyApprovalCard(enrollId: \"\", kid: \"\", fingerprint: \"\", sas: \"\", label: \"\", userAgent: \"\", remote: \"\", rotates: nil, expiresAtMs: 0, approvalBytes: Data()) }\n    var approveAllowed: Bool {",
     "[W4 one builder]"),
    ("W5-1 the epoch is not compared", C, "        if let controlEpoch { guard epoch == controlEpoch else { return .failure(.epochMismatch) } }\n", "", "[W5 epoch]"),
    ("C-1 expired requests accepted", C, "        guard nowMs <= exp else { return .failure(.expired) }\n", "", "[card expiry]"),
    # Review W6: the typed code.
    ("W6-1 any code matches", C, "        return diff == 0\n", "        return true\n", "[W6 typed code]"),
    ("W6-2 the gate skips the code", C, "        return WebKeyCodeEntry.matches(typed: typed, card: card)\n", "        return true\n", "[W6 approve needs the code]"),
    ("W6-3 approve() trusts the button", C, "        guard current(expectedRead), approveAllowed, let card, let anchor else", "        guard current(expectedRead), let card, let anchor else", "[W6 approve needs the code]"),
    ("W6-4 approve() does not audit again (pins)", C, "        if !(audit?.fresh(now: now()) ?? false) { await runAudit() }\n        guard current(expectedRead), approveAllowed", "        guard current(expectedRead), approveAllowed", "[cancelled approval cannot post]"),
    ("W6-5 the button ignores the gate (pins)", V, ".disabled(!state.approveAllowed || state.busy)", ".disabled(state.busy)", "[W6 approve rechecks]"),
    # Review W9: the listener audit.
    ("W9-1 the gate skips freshness", C, "        guard anchor, let card, let audit, audit.fresh(now: now) else { return false }", "        guard anchor, let card, audit != nil else { return false }", "[W9 approve needs a fresh audit]"),
    ("W9-2 a card without the audit", C, "        guard current(id), protectionReady, audit?.fresh(now: now()) == true else {", "        guard current(id), protectionReady else {", "[W9 no card without the audit]"),
    ("W9-3 split listeners pass", C, '        guard owners.count == 1 else { return refuse("listeners_split") }\n', "", "[W9 listener audit]"),
    ("W9-4 a foreign listener passes", C, 'object["underService"] as? Bool == true else { return refuse("port_\\(port)_foreign_listener") }', 'true else { return refuse("port_\\(port)_foreign_listener") }', "[W9 listener audit]"),
    ("W9-5 3144 not audited", C, "    static let ports = [3141, 3143, 3144]\n", "    static let ports = [3141, 3143]\n", "[W9 listener audit]"),
    ("W9-6 an old audit is fresh", C, "        return age <= Self.maxAge && age >= -5\n", "        return true\n", "[W9 audit freshness]"),
    ("W9-7 the helper skips 3144", P, "    static let auditPorts = [3141, 3143, 3144]\n", "    static let auditPorts = [3141, 3143]\n", "[W9 helper answer]"),
    # Review W5: Control's record.
    ("W5-2 a rolled-back file is kept", C, "            if let fileState, fileState.sameRecord(as: mirror), !isSymlink() { return .ok(mirror) }\n", "            if fileState != nil { return .ok(mirror) }\n", "[W5 rollback caught]"),
    ("W5-3 a lone file is trusted", C, "            if FileManager.default.fileExists(atPath: fileURL.path) { return .mirrorMissing(fileState) }\n", "            if let fileState { return .ok(fileState) }\n", "[W5 keychain missing]"),
    ("W5-4 the file before the keychain", C, "        guard WebKeyControlState.parse(state.fileData()) == state, secure.write(Self.mirrorAccount, state.fileData()) else { return false }\n        return writeFile(state)\n",
     "        let wrote = writeFile(state)\n        guard WebKeyControlState.parse(state.fileData()) == state, secure.write(Self.mirrorAccount, state.fileData()) else { return false }\n        return wrote\n", "[W5 keychain first]"),
    ("W5-5 class B (pins)", C, "[.atomic, .completeFileProtectionUntilFirstUserAuthentication]", "[.atomic, .completeFileProtectionUnlessOpen]", "[W5 class C]"),
    ("W5-6 a missing revocation is not caught", C, "        if server.epoch < control.epoch || !missing.isEmpty {\n", "        if server.epoch < control.epoch {\n", "[W5 server rollback]"),
    ("W5-7 a removed entry dropped at the same epoch", C, "            guard stillMissing.isSubset(of: unknown), server.epoch > control.epoch else { return nil }\n", "            guard stillMissing.isSubset(of: unknown) else { return nil }\n", "[W5 repair]"),
    ("W5-8 Control keeps its own revokedAt", C, "        let next = WebKeyControlState(epoch: server.epoch, revoked: server.revoked, anchorSpkiSha256: anchorSpkiSha256, updatedAt: control.updatedAt)\n",
     "        let next = WebKeyControlState(epoch: server.epoch, revoked: control.revoked, anchorSpkiSha256: anchorSpkiSha256, updatedAt: control.updatedAt)\n", "[W5 reconcile]"),
    ("W5-9 an unconfirmed revoke fails open", C,
     '                if store.save(s) { controlState = s; local = (true, nil) } else { local = (false, WebKeyRevokeOutcome.notRecorded) }\n            } else {\n                local = (false, base.problem)\n',
     '                controlState = s; local = (true, nil)\n            } else {\n                local = (false, base.problem)\n', "[revocation intent before HTTP]"),
    ("W5-10 an unconfirmed revoke-all fails open", C,
     '                if store.save(s) { controlState = s; local = (true, nil) } else { local = (false, WebKeyRevokeOutcome.notRecorded) }\n            } else {\n                local = (false, base.problem ?? WebKeyRevokeOutcome.epochFull)\n',
     '                controlState = s; local = (true, nil)\n            } else {\n                local = (false, base.problem ?? WebKeyRevokeOutcome.epochFull)\n', "[epoch intent before HTTP]"),
    ("W5-11 the state file is not strict", C, '              Set(object.keys) == ["v", "epoch", "revoked", "anchorSpkiSha256", "updatedAt"] else { return nil }', '              object["v"] != nil else { return nil }', "[W5 state file]"),
    # Hidden unless the flag; the bootstrap.
    ("F-1 shown when the flag is off", C, 'case false?: return mode as? String == "bootstrap" ? .bootstrap : .off', "case false?: return .bootstrap", "[hidden unless the flag]"),
    ("B1-1 the statement's time is wrong", C, '"createdAt": NSNumber(value: createdAtMs),', '"createdAt": NSNumber(value: createdAtMs + 1),', "[anchor statement]"),
    ("B1-2 the anchor without current biometry (pins)", C, "[.privateKeyUsage, .biometryCurrentSet]", "[.privateKeyUsage]", "[B1 anchor key]"),
    ("B1-3 the blob not kept", C, "guard secure.write(SecureEnclaveWebKeyAnchor.blobAccount, newBlob) else {", "guard !newBlob.isEmpty else {", "[anchor bootstrap]"),
    ("H-1 the helper takes extra keys", P, "              Set(object.keys) == keys else { return nil }", "              Set(object.keys).isSuperset(of: keys) else { return nil }", "[helper body]"),
    ("J-1 JCS escapes \\b as \\u0008", C, '            case "\\u{08}": out += "\\\\b"\n', "", "[jcs]"),
    ("J-2 JCS signs floats", C, '            guard ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(type) else { return nil }\n            let int = number.int64Value\n            guard int >= -maxSafe',
     "            let int = number.int64Value\n            guard int >= -maxSafe", "[jcs]"),
    ("B64-1 lenient base64url", C, "        guard let data = Data(base64Encoded: base), encode(data) == text else { return nil }", "        guard let data = Data(base64Encoded: base) else { return nil }", "[b64]"),
    ("P-1 persistence readiness omitted", C,
     'visible && anchorRegisteredHere && protectionReady && controlState != nil &&',
     'visible && anchorRegisteredHere && controlState != nil &&', "[protected persistence gate]"),
    ("P-2 failed mirror save adopted", C,
     'if next != saved, !store.save(next) {', 'if false {', "[W5 state written]"),
    ("A-1 listener ownership without asset proof", C,
     '        guard let assets = details["assets"] as? [String: Any] else { return refuse("signer_assets_unverified") }',
     '        let assets = details["assets"] as? [String: Any] ?? ["verified": true, "webControlManifestSha256": String(repeating: "a", count: 64), "webSignerManifestSha256": String(repeating: "b", count: 64)]', "[immutable asset gate]"),
    ("A-2 manifest bytes do not match immutable pin", P,
     'guard data.count <= 256 * 1024, hash(data) == sha,', 'guard data.count <= 256 * 1024,', "[immutable manifest]"),
    ("A-3 served bytes do not match pinned asset", P,
     'bytes.count <= maximumFileBytes && hash(bytes) == sha', 'bytes.count <= maximumFileBytes', "[served asset hashes]"),

    ("R-1 absent protected records silently reseeded", C,
     '            guard registeredAnchorNeedsStateRebind else { controlState = nil; recoveryRequired = true; message = "Control\'s protected phone record is missing. Reset phone approvals to enroll again."; return false }\n',
     '', "[protected mirror missing]"),
    ("R-2 reset reuses the old anchor", C,
     '        if recovery, candidate.publicKeyDER == anchor?.publicKeyDER { message = "Reset requires a new Mac key. Nothing was changed."; return }\n',
     '', "[reset requires distinct anchor]"),
    ("R-3 unreadable Keychain reset", C,
     '            case .failed: message = "Control could not read its existing Touch ID key."; return',
     '            case .failed: break', "[locked mirror cannot reset]"),
    ("C-2 disappearing Settings does not cancel", C,
     '    func cancelActions() {\n        actionTask?.cancel(); actionTask = nil\n        readID = nil; card = nil; typedCode = ""; protectionReady = false; audit = nil\n    }',
     '    func cancelActions() {}', "[cancelled approval cannot post]"),
 
    # 0.5.383 bootstrap (server 7.0.9, COS_WEB_KEY_ANCHOR_BOOTSTRAP): the Mac anchor alone.
    ("BS-1 enrollment drawn in bootstrap (pins)", V, "if state.authority && state.anchorRegisteredHere {", "if state.anchorRegisteredHere {", "[bootstrap shows the anchor only]"),
    ("BS-2 bootstrap reads the key list and pending", C, "        if served == .bootstrap {\n", "        if served == .off {\n", "[bootstrap hides enrollment and approval]"),
    ("BS-3 approval ignores the mode (pins)", C, "mode == .authority && visible && anchorRegisteredHere", "visible && anchorRegisteredHere", "[bootstrap hides enrollment and approval]"),
    ("BS-4 revoke in bootstrap", C, "        guard mode == .authority, visible, !busy,\n              kid.range", "        guard visible, !busy,\n              kid.range", "[bootstrap hides enrollment and approval]"),
    ("BS-5 revoke all in bootstrap", C, "        guard mode == .authority, visible, !busy else { return false }\n        busy = true; defer { busy = false }\n        protectionReady = false; card = nil; typedCode = \"\"\n        var local", "        guard visible, !busy else { return false }\n        busy = true; defer { busy = false }\n        protectionReady = false; card = nil; typedCode = \"\"\n        var local", "[bootstrap hides enrollment and approval]"),
    ("BS-6 an anchor audit passes the signer gate", C, "        scope == .signer && genuine && young(now: now)\n", "        genuine && young(now: now)\n", "[bootstrap anchor audit never approves]"),
    ("BS-7 bootstrap runs the signer audit", C, "mode == .bootstrap ? .anchor : .signer", ".signer", "[bootstrap anchor audit]"),
    ("BS-8 anchor audit takes a foreign listener", C, '(object["underService"] as? Bool) == true else', "true else", "[bootstrap anchor audit]"),
    ("BS-9 anchor audit ignores a changed listener", C, '        guard details["stable"] as? Bool == true else { return refuse("listener_changed") }\n', "", "[bootstrap anchor audit]"),
    ("BS-10 helper anchor audit reaches 3144", P, "    static let anchorAuditPorts = [3141, 3143]\n", "    static let anchorAuditPorts = [3141, 3143, 3144]\n", "[bootstrap helper audit]"),
    ("BS-11 no protected record after bootstrap registration", C, "            if let anchor, anchorRegisteredHere { bindBootstrapRecord(", "            if let anchor, anchorRegisteredHere, anchor.publicKeyDER.isEmpty { bindBootstrapRecord(", "[bootstrap starts the protected record]"),
    ("BS-12 record seeded without this run's registration (pins)", C, "        guard registeredAnchorNeedsStateRebind else { return }\n        let sha", "        let sha", "[bootstrap starts the protected record]"),
    ("BS-13 a contradiction reads as authority", C, 'case true?: return mode == nil || mode as? String == "authority" ? .authority : .off', "case true?: return .authority", "[bootstrap mode reader]"),
    ("BS-14 setAt from the registration answer dropped", C, '        if let at = WebKeyServerMode.int(answer.body["setAt"]) { anchorSetAt = at }\n', "", "[bootstrap shows setAt]"),
    ("BS-15 the pin note says Control commits (pins)", V, "Control never writes or commits it.", "Control commits it for you.", "[bootstrap pin by hand]"),
    ("BS-16 reset offered in bootstrap (pins)", C, "        guard registering != .off, !recovery || registering == .authority else { return }\n", "        guard registering != .off else { return }\n", "[bootstrap hides enrollment and approval]"),
    ("BS-17 no full key hash (pins)", V, "WebKeyLine(label: WebKeyCopy.keyHash, value: sha, mono: true, lines: 3)", "EmptyView()", "[bootstrap shows the anchor only]"),
    ("BS-18 bootstrap seed takes the server's epoch away", C, "        let seed = WebKeyControlState(epoch: statusEpoch ?? 0,", "        let seed = WebKeyControlState(epoch: 0,", "[bootstrap starts the protected record]"),
    # The server resets setAt on a same-key registration: never register twice.
    ("RR-1 Register runs over a registered anchor", C, "        guard recovery || replace || (!anchorRegisteredHere && !foreignAnchor) else {", "        guard true else {", "[never registers twice]"),
    ("RR-2 no fresh status before registering", C, '                  fresh.body["anchorRegistered"] as? Bool == false else {', "                  true else {", "[never registers twice]"),
    ("RR-3 replace without confirmation (pins)", V, "Button(WebKeyCopy.replace) { confirmReplace = true }", "Button(WebKeyCopy.replace) { state.startReplace() }", "[confirmed replace]"),
    # 0.5.390 (QA 2026-11-09 open question 2): the signer audit's TLS trust (SignerTLSCore, webKeyAssetAudit). One per guard.
    ("TLS-1 the ts.net host gets the managed cert", P, "        if isTSNetHost(host) { return .systemRoots }", "        if isTSNetHost(host) { return .managedCert }", "[audit trust split]"),
    ("TLS-2 localhost is judged by the system roots", P, 'if host == "localhost" || TailscaleCore.isIPv4(host) || isIPv6Literal(host) { return .managedCert }',
     'if host == "localhost" || TailscaleCore.isIPv4(host) || isIPv6Literal(host) { return .systemRoots }', "[audit trust split]"),
    ("TLS-3 a one-label ts.net name passes", P, r'static let tsNetPattern = #"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\.ts\.net\z"#',
     r'static let tsNetPattern = #"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\.ts\.net\z"#', "[audit trust split]"),
    ("TLS-4 an IPv6 literal is not recognised", P, 'return bare.contains(":") && inet_pton(AF_INET6, bare, &address) == 1', "return false", "[audit trust split]"),
    ("TLS-5 the ts.net fetch passes the managed CA", P, 'case .systemRoots: return ["--write-out", "%{http_code}\\n%{num_certs}\\n%{certs}"]',
     'case .systemRoots: return ["--cacert", managedCert, "--write-out", "%{http_code}\\n%{num_certs}\\n%{certs}"]', "[audit curl trust args]"),
    ("TLS-6 the received chain is not written out", P, 'case .systemRoots: return ["--write-out", "%{http_code}\\n%{num_certs}\\n%{certs}"]',
     'case .systemRoots: return ["--write-out", "%{http_code}\\n%{num_certs}"]', "[audit curl trust args]"),
    ("TLS-7 the status is read from the last line", P, 'let code = lines.first.map(String.init) ?? ""', 'let code = lines.last.map(String.init) ?? ""',
     "[audit curl answer]"),
    ("TLS-8 a block that is not base64 is half read", P, "guard let der = Data(base64Encoded: body), !der.isEmpty else { return nil }",
     "guard let der = Optional(Data(base64Encoded: body) ?? Data(body.utf8)), !der.isEmpty else { return nil }", "[audit curl answer]"),
    ("TLS-9 the admin domain's roots", P, "SecTrustSettingsCopyCertificates(.system, &list)", "SecTrustSettingsCopyCertificates(.admin, &list)", "[audit system roots]"),
    ("TLS-10 no host name in the SSL policy", P, "SecPolicyCreateSSL(true, host as CFString)", "SecPolicyCreateSSL(true, nil)", "[audit hostname]"),
    ("TLS-11 the keychain's trust counts too", P, "SecTrustSetAnchorCertificatesOnly(trust, true)", "SecTrustSetAnchorCertificatesOnly(trust, false)", "[audit anchors only]"),
    ("TLS-12 the date is ignored", P, 'SecTrustSetVerifyDate(trust, date as CFDate) == errSecSuccess else { return (false, "setup") }',
     'true else { return (false, "setup") }', "[audit expiry]"),
    ("TLS-13 the anchors are never set", P, "        guard SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,\n              SecTrustSetAnchorCertificatesOnly",
     "        guard SecTrustSetAnchorCertificatesOnly", "[audit evaluator]"),
    ("TLS-14 more than 8 certificates", P, 'guard !chain.isEmpty, chain.count <= 8, !anchors.isEmpty, !host.isEmpty else { return (false, "input") }',
     'guard !chain.isEmpty, !anchors.isEmpty, !host.isEmpty else { return (false, "input") }', "[audit chain bounds]"),
    # 14:27 (Q1 and the lead): each empty input on an otherwise-valid input, with an EVIDENCE line saying who refused.
    ("TLS-15 an empty host name", P, 'guard !chain.isEmpty, chain.count <= 8, !anchors.isEmpty, !host.isEmpty else { return (false, "input") }',
     'guard !chain.isEmpty, chain.count <= 8, !anchors.isEmpty else { return (false, "input") }', "[audit empty host]"),
    ("TLS-16 no anchors at all", P, 'guard !chain.isEmpty, chain.count <= 8, !anchors.isEmpty, !host.isEmpty else { return (false, "input") }',
     'guard !chain.isEmpty, chain.count <= 8, !host.isEmpty else { return (false, "input") }', "[audit empty anchors]"),
    ("TLS-17 an empty chain", P, 'guard !chain.isEmpty, chain.count <= 8, !anchors.isEmpty, !host.isEmpty else { return (false, "input") }',
     'guard chain.count <= 8, !anchors.isEmpty, !host.isEmpty else { return (false, "input") }', "[audit empty chain]"),
    ("TLS-18 network fetch allowed (pins)", P, "SecTrustSetNetworkFetchAllowed(trust, false)", "SecTrustSetNetworkFetchAllowed(trust, true)", "[audit evaluator wiring]"),
    ("TLS-19 the audit skips the chain check (pins)", H,
     '            guard SignerTLSCore.trusted(chain: answer.chain, host: host, at: Date(), anchors: anchors) else { return refused("signer_tls") }\n', "",
     "[audit judges each chain]"),
    ("TLS-20 the bytes count before the chain is judged (pins)", H,
     '            guard SignerTLSCore.trusted(chain: answer.chain, host: host, at: Date(), anchors: anchors) else { return refused("signer_tls") }\n'
     '            guard let served = safeBytes(output, limit: WebKeyAssetsCore.maximumFileBytes), WebKeyAssetsCore.verified(served, sha: sha) else { return refused("served_signer_assets") }\n',
     '            guard let served = safeBytes(output, limit: WebKeyAssetsCore.maximumFileBytes), WebKeyAssetsCore.verified(served, sha: sha) else { return refused("served_signer_assets") }\n'
     '            guard SignerTLSCore.trusted(chain: answer.chain, host: host, at: Date(), anchors: anchors) else { return refused("signer_tls") }\n',
     "[audit judges each chain]"),
    ("TLS-21 the audit judges with no roots (pins)", H, "        let anchors = SignerTLSCore.systemRoots()\n", "        let anchors: [SecCertificate] = []\n", "[audit judges each chain]"),
    ("TLS-22 the audit gate copies the host pattern (pins)", H, "let host = components.host, SignerTLSCore.trust(host: host) == .systemRoots,",
     'let host = components.host, host.hasSuffix(".ts.net"),', "[audit gate is the split]"),
    ("TLS-23 the audit passes the managed CA again (pins)", H, "arguments += SignerTLSCore.curlTrustArguments(.systemRoots, managedCert: managedCert.path)",
     'arguments += ["--cacert", managedCert.path, "--write-out", "%{http_code}"]', "[audit curl trust args wiring]"),
    # 0.5.390: the Phone approvals line from the server's signerTls.
    ("TLS-24 the line shows in bootstrap", C, "signerTLSLine = served == .authority ? WebKeySignerTLS.problem(body: status.body, now: now()) : nil",
     "signerTLSLine = WebKeySignerTLS.problem(body: status.body, now: now())", "[signer cert line]"),
    ("TLS-25 trusted for any host", C, 'if tls["trusted"] as? Bool == true, let host, tls["host"] as? String == host,', 'if tls["trusted"] as? Bool == true, host != nil || true,',
     "[signer cert line]"),
    ("TLS-26 notAfter ignored", C, 'let end = (tls["notAfter"] as? String).flatMap(date), end > now { return nil }', "true { return nil }", "[signer cert line]"),
    ("TLS-27 the toggle-off sentence is lost", C, '"tailnet_https_certs_off": certsOff,', '"tailnet_https_certs_off": fallback,', "[signer cert line]"),
    ("TLS-28 lastError read instead of reason", C, 'return line(tls["reason"] as? String)', 'return line(tls["lastError"] as? String)', "[signer cert line]"),
    ("TLS-29 milliseconds not parsed", C, "withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]", "withFraction.formatOptions = [.withInternetDateTime]",
     "[signer cert line]"),
    ("TLS-30 the view draws it without authority (pins)", V, "if state.authority, let line = state.signerTLSLine {", "if let line = state.signerTLSLine {", "[signer cert line wiring]"),
    ("TLS-31 not cleared (pins)", C, "        signerTLSLine = nil\n", "", "[signer cert line wiring]"),
    # The lead's 12:5x conditions: one reason list, and an unknown code falls back.
    ("TLS-32 a listed code is dropped", C,
     '        "tailscale_cli_gui_unavailable": "The COS server could not reach Tailscale on this Mac. Open the Tailscale app once; COS tries again later.",\n', "",
     "[signer cert line]"),
    ("TLS-33 the fallback shows the code", C, "reason.flatMap { sentences[$0] } ?? fallback", "reason.flatMap { sentences[$0] ?? $0 } ?? fallback", "[signer cert line]"),
    # Behaviour-preserving on purpose (the same sentence), so the checks stay green and only the pin can catch the copy.
    ("TLS-34 a second copy of a code (pins)", C, "static func line(_ reason: String?) -> String { reason.flatMap { sentences[$0] } ?? fallback }",
     'static func line(_ reason: String?) -> String { if reason == "cert_expired" { return sentences["cert_expired"] ?? fallback }; return reason.flatMap { sentences[$0] } ?? fallback }',
     "[signer reasons one list]"),
    ("TLS-35 the checks hand-copy the codes (pins)", T, "let reasons = Array(WebKeySignerTLS.sentences.keys)", 'let reasons = ["pending", "cert_invalid"]',
     "[signer reasons one list]"),
    # Reopen 2026-11-11: SR-02 (curl's own chain count) and SR-07 (curl's TLS exits).
    ("TLS-37 the PEM count is not compared", P, "guard lines.count >= 2, let declared = Int(lines[1]), declared > 0, declared == blocks.count else { return (code, []) }",
     "guard lines.count >= 2 else { return (code, []) }", "[audit refuses injected blocks]"),
    ("TLS-38 curl's count is not asked for", P, 'case .systemRoots: return ["--write-out", "%{http_code}\\n%{num_certs}\\n%{certs}"]',
     'case .systemRoots: return ["--write-out", "%{http_code}\\n%{certs}"]', "[audit curl trust args]"),
    ("TLS-39 exit 60 is a byte mismatch again", P, "static let tlsExitCodes: Set<Int32> = [35, 51, 58, 60]", "static let tlsExitCodes: Set<Int32> = [35, 51, 58]",
     "[audit curl tls exits]"),
    ("TLS-40 the audit names every curl failure served_signer_assets (pins)", H,
     "guard result.code == 0 else { return refused(SignerTLSCore.curlFailureReason(exit: result.code)) }",
     'guard result.code == 0 else { return refused("served_signer_assets") }', "[audit curl tls exits wiring]"),
    # SR-11: the server's reason list in golden.json must equal Control's sentences plus "ok".
    ("TLS-41 the server lists a code Control does not know", G, '    "cert_daily_cap",\n', "", "[signer reasons match the server]"),
    # Server reopen: signerTls.storedRefused, the hand-placed pair's refusal.
    ("TLS-42 the stored refusal shows in bootstrap", C, "signerTLSStoredLine = served == .authority ? WebKeySignerTLS.storedRefused(body: status.body, now: now()) : nil",
     "signerTLSStoredLine = WebKeySignerTLS.storedRefused(body: status.body, now: now())", "[signer stored refusal]"),
    ("TLS-43 the stored refusal repeats the main line", C, "return sentence == problem(body: body, now: now) ? nil : sentence", "return sentence",
     "[signer stored refusal]"),
    ("TLS-44 the storedRefused field is never read", C, 'let code = tls["storedRefused"] as? String, !code.isEmpty else { return nil }',
     'let code = tls["storedRefusal"] as? String, !code.isEmpty else { return nil }', "[signer stored refusal]"),
    ("TLS-45 the view draws it without authority (pins)", V, "if state.authority, let stored = state.signerTLSStoredLine {", "if let stored = state.signerTLSStoredLine {",
     "[signer stored refusal wiring]"),
    # SR-12: a real-looking tailnet name in a fixture the checks never read, so only the pin can see it. The name is made up.
    ("TLS-46 a tailnet name in a fixture (pins)", R, "# Signer audit TLS fixtures (0.5.390)\n", "# Signer audit TLS fixtures (0.5.390), from cos-mac.tail1b2c3d.ts.net\n",
     "[no private names in tests]"),
    # Option A (lead 2026-11-11 21:31): the phone approvals switch, Settings PK-02. One per guard.
    ("PA-1 a non-tailnet address turns it on", P, "return TailscaleCore.isTailnet(device) ? .on(device: device) : nil", "return .on(device: device)", "[phone switch args]"),
    ("PA-2 off removes the flag instead of writing 0", P, 'case .off: return ([authorityKey: "0"], [devicesKey])', "case .off: return ([:], [authorityKey, devicesKey])",
     "[phone switch off writes 0]"),
    ("PA-3 on is proven by a server that is not on", P, "        case .on: return authority && bindFixed && sameName\n", "        case .on: return bindFixed && sameName\n", "[phone switch proof]"),
    ("PA-4 off is proven by a server that is still on", P, "        case .off: return !enabled\n", "        case .off: return true\n", "[phone switch proof]"),
    ("PA-5 the app sends on with an address off the tailnet", C, "guard let phone, isTailnetIPv4(phone.ipv4) else { return nil }", "guard let phone else { return nil }",
     "[phone switch args]"),
    ("PA-6 the server floor is ignored", C, "return version.lexicographicallyPrecedes(floor) == false", "return true", "[phone switch server floor]"),
    ("PA-7 another account's phone is offered", C, 'guard peer.os == "iOS", peer.sameUser, let ipv4 = peer.ipv4,', 'guard peer.os == "iOS", let ipv4 = peer.ipv4,',
     "[phone switch phones]"),
    ("PA-8 registration-only reads as on", C, "static func isOn(_ mode: WebKeyServerMode) -> Bool { mode == .authority }",
     "static func isOn(_ mode: WebKeyServerMode) -> Bool { mode != .off }", "[phone switch on reads the server]"),
    ("PA-9 the switch in Basic (pins)", K, '"SG-02", "SG-11", "SG-12", "SG-13", "UT-29", "PK-01", "WB-01", "UT-10",',
     '"SG-02", "SG-11", "SG-12", "SG-13", "UT-29", "PK-01", "PK-02", "WB-01", "UT-10",', "[phone switch full settings only]"),
    ("PA-10 the toggle applies by itself (pins)", V, "                        guard PhoneApprovalsSwitch.canStart(state.onReadiness) else { return }\n                        choosing = true\n",
     "                        guard PhoneApprovalsSwitch.canStart(state.onReadiness) else { return }\n                        model.setPhoneApprovals(on: true, phone: phones.first)\n                        choosing = true\n",
     "[phone switch off by default]"),
    ('PA-11 the helper skips the server floor (pins)', H, 'guard runningVersion.map({ versionAtLeast($0, minimum) }) == true', 'guard true', '[phone switch wiring]'),
    ("PA-12 no proof after an in-place restart (pins)", H,
     "            if let phoneApprovals = PhoneApprovalsCore.change(fromEnvironment: values) {\n                try requirePhoneApprovals(phoneApprovals)\n            }\n", "",
     "[phone switch wiring]"),
    ('PA-13 the app and the helper name different servers', C, 'static let minimumServer = "7.0.50"', 'static let minimumServer = "7.0.49"', '[phone switch server floor]'),
    ("PA-14 the confirm drops the certificate-log sentence", C,
     '+ "Your Mac\'s Tailscale name, \\(publicName), becomes public in certificate logs when its first certificate is issued, and stays public. "', '+ ""', "[phone switch confirm]"),
    # Like the nine restart rows: never live while work runs.
    ("PA-15 the switch applies while work runs", C, "static func applyAllowed(locked: Bool, workActive: Bool) -> Bool { !locked && !workActive }",
     "static func applyAllowed(locked: Bool, workActive: Bool) -> Bool { !locked }", "[phone switch waits for work]"),
    ('PA-16 the turn-on confirm skips the work check (pins)', V, 'if PhoneApprovalsSwitch.applyAllowed(locked: locked, workActive: work.active) { model.setPhoneApprovals(on: true, phone: phone, disclosedName: agreedName) } else { held = true }', 'model.setPhoneApprovals(on: true, phone: phone, disclosedName: agreedName)', '[phone switch waits for work]'),
    ("PA-17 the mount hands the row no work (pins)", MV, "work: restartWork, locked: serverSettingsLocked, confirm: phoneConfirm) }", "work: .init(), locked: false, confirm: phoneConfirm) }",
     "[phone switch waits for work]"),
    ("PA-18 the render seed runs with background work on (pins)", V,
     "        precondition(!model.backgroundWorkEnabled)\n        var row = PhoneApprovalsSwitchRow(", "        var row = PhoneApprovalsSwitchRow(",
     "[phone switch render seed]"),
    ("PA-19 the render draws the switch below the approvals block (pins)", RN,
     "                SettingsHubBlock { row }\n                WebKeySettingsBlock(state: model.webKey, refreshes: false)\n",
     "                WebKeySettingsBlock(state: model.webKey, refreshes: false)\n                SettingsHubBlock { row }\n", "[phone switch render order]"),
    # Option A (lead ruling 2026-11-12 10:32): Off revokes every phone at once; only its =0 restart waits for running work.
    ("PA-20 Off's revoke waits for running work", C, "let pending = PhoneApprovalsPendingOff(revokedAll: await revokeAll(), savedAt: now)",
     "let pending = PhoneApprovalsPendingOff(revokedAll: PhoneApprovalsSwitch.applyAllowed(locked: locked(), workActive: workActive()) ? await revokeAll() : false, savedAt: now)",
     "[phone off revokes at once]"),
    ("PA-21 Off's =0 restart skips the wait", C,
     "guard store.load() != nil, PhoneApprovalsSwitch.applyAllowed(locked: locked, workActive: workActive) else { return false }",
     "guard store.load() != nil else { return false }", "[phone off restart waits]"),
    ("PA-22 Off saves its wait only after the revoke", C, "        store.save(PhoneApprovalsPendingOff(revokedAll: false, savedAt: now))\n", "", "[phone off saved first]"),
    ("PA-23 a failed Revoke all reads as stopped", C, "(pending.revokedAll ? stopped : notStopped)", "stopped", "[phone off failed revoke is not stopped]"),
    ("PA-24 a failed restart clears the wait", C, "if helperSucceeded { store.clear() }", "store.clear()", "[phone off failed restart keeps the wait]"),
    ("PA-25 the Off confirm drops the re-enroll sentence", C, "If you turn this on again, enroll each phone again with Touch ID. ", "", "[phone off confirm]"),
    ("PA-26 Revoke all reports success the server refused", C, 'let answer = await ask("revoke-all", body: Data("{}".utf8))\n        let confirmed = answer?.status == 200', 'let answer = await ask("revoke-all", body: Data("{}".utf8))\n        let confirmed = true',
     "[phone off failed revoke is not stopped]"),
    ("PA-27 the wait is not saved across a quit", C,
     '        defaults.set(["revokedAll": pending.revokedAll, "savedAt": NSNumber(value: pending.savedAt)] as [String: Any], forKey: Self.key)\n', "",
     "[phone off wait is saved]"),
    ("PA-28 the Off confirm waits for work again (pins)", V, ".destructive(PhoneApprovalsSwitch.confirmOff) { turnOff() }",
     ".destructive(PhoneApprovalsSwitch.confirmOff) { if PhoneApprovalsSwitch.applyAllowed(locked: locked, workActive: work.active) { turnOff() } else { held = true } }",
     "[phone off revokes at once]"),
    # Security review 2026-11-12, blocker 2: the server's revoke is called in every case; failures are said as they are.
    ("RV-1 a revoke Control cannot save skips the server", C, '\n        let answer = await ask("revoke", body:', '\n        guard local.saved else { return false }\n        let answer = await ask("revoke", body:',
     "[revoke reaches the server]"),
    ("RV-2 a revoke-all Control cannot save skips the server", C, '\n        let answer = await ask("revoke-all", body:', '\n        guard local.saved else { return false }\n        let answer = await ask("revoke-all", body:',
     "[revoke all reaches the server]"),
    ("RV-3 a revoke nobody recorded claims approvals are off", C, 'case (false, false): return "\\(problem), and the server did not confirm. A phone may still approve. Try again."',
     'case (false, false): return "\\(problem). Phone approvals stay off."', "[revoke says what failed]"),
    ("RV-4 revoke needs a local anchor again (pins)", C, "        var local: (saved: Bool, problem: String?) = (false, WebKeyRevokeOutcome.noAnchor)\n        if let anchor {\n            let sha = WebKeyHash.sha256Hex(anchor.publicKeyDER)\n            let base = protectedRevocationBase(anchorSha: sha)\n            if var s",
     "        guard let anchor else { return false }\n        var local: (saved: Bool, problem: String?) = (false, WebKeyRevokeOutcome.noAnchor)\n        do {\n            let sha = WebKeyHash.sha256Hex(anchor.publicKeyDER)\n            let base = protectedRevocationBase(anchorSha: sha)\n            if var s",
     "[revoke needs no anchor]"),
    ("PA-30 the page drops PK-02's confirm (pins)", MV, "    var body: some View {\n        panelWithPhoneConfirm\n", "    var body: some View {\n        panelWithServerConfirm\n",
     "[phone confirm at the page]"),
    # S1's finding 5: the server's new reason stored_readable has its own plain sentence (parity with golden.json).
    ("SR-13 stored_readable has no sentence", C, '        "stored_readable": "COS did not use the certificate files in its folder: other users can read the key.",\n', "",
     "[signer reasons match the server]"),
    ("PA-31 the switch draws its label twice again (pins)", V, "                Toggle(isOn: Binding(get: { (on && pendingOff == nil) || choosing }",
     "                Toggle(PhoneApprovalsSwitch.label, isOn: Binding(get: { (on && pendingOff == nil) || choosing }", "[phone switch label once]"),
    ("PA-32 the title stays an instruction once on", C, "static func title(on: Bool) -> String { on ? labelOn : label }",
     "static func title(on: Bool) -> String { label }", "[phone switch title follows the switch]"),
    ("PA-29 a phone's Revoke waits for work (pins)", V, "Button(WebKeyCopy.revoke) { Task { await state.revoke(row.kid) } }",
     "Button(WebKeyCopy.revoke) { if PhoneApprovalsSwitch.applyAllowed(locked: false, workActive: false) { Task { await state.revoke(row.kid) } } }",
     "[devices revoke is live]"),
    # PA-C (2026-11-15): On returns only behind the server's proof of the SR-15 fix and the disclosure. One per gate.
    ("PC-1 the app ignores the fix version", C, "var bindFixed: Bool { (fixVersion ?? 0) >= Self.requiredFixVersion && bindScope == Self.tailnetScope }",
     "var bindFixed: Bool { bindScope == Self.tailnetScope }", "[phone on needs the server fix]"),
    ("PC-2 the app ignores the bind scope", C, "var bindFixed: Bool { (fixVersion ?? 0) >= Self.requiredFixVersion && bindScope == Self.tailnetScope }",
     "var bindFixed: Bool { (fixVersion ?? 0) >= Self.requiredFixVersion }", "[phone on needs the server fix]"),
    ("PC-3 the app reads a boolean as the fix version", C, 'fixVersion: WebKeyServerMode.int(body["signerBindFixVersion"])',
     'fixVersion: (body["signerBindFixVersion"] as? NSNumber)?.int64Value', "[phone on needs the server fix]"),
    ('PC-4 the app never asks for the disclosure', C, 'var needsDisclosure: Bool { true }', 'var needsDisclosure: Bool { false }', '[phone on disclosure]'),
    ('PC-5 the app offers on without the public name', C, 'var canTurnOn: Bool { bindFixed && publicName != nil && activationProtocol == WebKeyActivationStatement.version && activationEpoch != nil && !onAlready }', 'var canTurnOn: Bool { bindFixed && activationProtocol == WebKeyActivationStatement.version && activationEpoch != nil && !onAlready }', '[phone on disclosure]'),
    ("PC-6 any agreed name counts", C, "func disclosed(_ agreed: String?) -> Bool { !needsDisclosure || (publicName != nil && agreed == publicName) }",
     "func disclosed(_ agreed: String?) -> Bool { !needsDisclosure || agreed != nil }", "[phone on disclosure]"),
    ("PC-7 the app takes a name outside ts.net", C, 'labels.suffix(2).joined(separator: ".") == "ts.net"', "true", "[phone on disclosure]"),
    ("PC-8 the app sends on without the disclosure", C,
     "guard !on || (readiness?.canTurnOn == true && readiness?.disclosed(disclosedName) == true) else { return nil }",
     "guard !on || readiness?.canTurnOn == true else { return nil }", "[phone on disclosure]"),
    ("PC-9 the app sends on without the server's proof", C,
     "guard !on || (readiness?.canTurnOn == true && readiness?.disclosed(disclosedName) == true) else { return nil }",
     "guard !on || readiness?.disclosed(disclosedName) == true else { return nil }", "[phone on needs the server fix]"),
    ('PC-10 on drops the agreed name', C, 'ready.publicName == disclosedName,', 'true,', '[activation status name]'),
    ("PC-11 the turn-on row ignores the server's proof", C, "        serverSupports(serverVersion) && readiness?.canTurnOn == true\n",
     "        serverSupports(serverVersion)\n", "[phone on needs the server fix]"),
    ("PC-12 the turn-on row in Basic", C, "        return rowDrawn && shown(serverVersion: serverVersion, readiness: readiness)\n",
     "        return shown(serverVersion: serverVersion, readiness: readiness)\n", "[phone on needs the server fix]"),
    ("PC-13 the toggle starts without the server's proof", C,
     "static func canStart(_ readiness: PhoneApprovalsReadiness?) -> Bool { readiness?.canTurnOn == true }",
     "static func canStart(_ readiness: PhoneApprovalsReadiness?) -> Bool { true }", "[phone on needs the server fix]"),
    ("PC-14 an off server's readiness is dropped", C, "else { clear(); onReadiness = readiness; return }", "else { clear(); return }",
     "[phone on readiness read]"),
    ('PC-15 a Mac that is on loses its Off row without the proof', C, '        if on || pendingOff { return true }', '        if (on || pendingOff) && readiness?.canTurnOn == true { return true }', '[phone switch off stays reachable]'),
    ("PC-16 Off needs the server's proof", C,
     "guard !on || (readiness?.canTurnOn == true && readiness?.disclosed(disclosedName) == true) else { return nil }",
     "guard (readiness?.canTurnOn == true && readiness?.disclosed(disclosedName) == true) else { return nil }", "[phone switch off stays reachable]"),
    ("PC-17 a waiting Off takes Basic's hidden anchor", C, 'static func anchorID(on: Bool, pendingOff: Bool) -> String { on || pendingOff ? "PK-02-off" : "PK-02" }',
     'static func anchorID(on: Bool, pendingOff: Bool) -> String { on ? "PK-02-off" : "PK-02" }', "[phone switch full settings only]"),
    ("PC-18 the helper ignores the fix version", P,
     "        guard let fix = integer(body[\"signerBindFixVersion\"]), fix >= requiredFixVersion else { return needsFix }\n", "", "[phone on helper gate]"),
    ("PC-19 the helper ignores the bind scope", P,
     "        guard (body[\"signerBind\"] as? [String: Any])?[\"scope\"] as? String == tailnetScope else { return needsTailnetBind }\n", "", "[phone on helper gate]"),
    ("PC-20 the helper takes on without the disclosure", P, "        return issued ? nil : disclosureMissing\n", "        return nil\n", "[phone on helper gate]"),
    ("PC-21 the helper takes any disclosed name", P, "        if let disclosedName { return disclosedName == name ? nil : disclosureStale }\n",
     "        if disclosedName != nil { return nil }\n", "[phone on helper gate]"),
    ("PC-22 the helper reads a boolean as the fix version", P,
     "        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }\n",
     "        guard let n = value as? NSNumber else { return nil }\n", "[phone on helper gate]"),
    ('PC-23 the helper parses any flag', P, 'case 2 where arguments[0] == "on":', 'case 2 where arguments[0] == "on", 4 where arguments[0] == "on":', '[phone switch args]'),
    ("PC-24 the helper takes a name outside ts.net", P, 'labels.suffix(2).joined(separator: ".") == "ts.net"', "true", "[phone on app and helper agree]"),
    ("PC-25 the helper's proof ignores the bind", P, "        case .on: return authority && bindFixed && sameName\n", "        case .on: return authority && sameName\n",
     "[phone on proof needs the bind]"),
    ("PC-26 an old server reads as not ready", P, "return status == 404 ? needsFix : notReady", "return notReady", "[phone on helper gate]"),
    ("PC-27 the app and the helper need different fixes", P, "    static let requiredFixVersion: Int64 = 1\n    static let tailnetScope",
     "    static let requiredFixVersion: Int64 = 0\n    static let tailnetScope", "[phone on app and helper agree]"),
    ("PC-28 the helper never reads the server (pins)", H,
     "        if change != .off {\n            let token = try readToken()\n", "        if false {\n            let token = try readToken()\n", "[phone on helper gate]"),
    ("PC-29 the toggle starts without the server's proof (pins)", V,
     "                        guard PhoneApprovalsSwitch.canStart(state.onReadiness) else { return }\n", "", "[phone on needs the server fix]"),
    ("PC-30 the app's sender skips the gate (pins)", M,
     "guard let arguments = PhoneApprovalsSwitch.request(on: on, phone: phone, readiness: webKey.onReadiness, disclosedName: disclosedName) else { return }",
     "guard let arguments = PhoneApprovalsSwitch.arguments(on: on, phone: phone) else { return }", "[phone on needs the server fix]"),
    ("PC-31 Turn on is live without the disclosure (pins)", V,
     ".disabled(picked == nil || !disclosureAgreed || !PhoneApprovalsSwitch.applyAllowed(locked: locked, workActive: work.active))",
     ".disabled(picked == nil || !PhoneApprovalsSwitch.applyAllowed(locked: locked, workActive: work.active))", "[phone on disclosure]"),
    ('PC-32 the confirm drops the agreed name (pins)', V, '{ model.setPhoneApprovals(on: true, phone: phone, disclosedName: agreedName) } else { held = true }', '{ model.setPhoneApprovals(on: true, phone: phone) } else { held = true }', '[phone on disclosure]'),
    ("PC-33 a defaults key decides On (pins)", C, "    static func canStart(_ readiness: PhoneApprovalsReadiness?) -> Bool {",
     "    static var override: Bool { UserDefaults.standard.bool(forKey: \"cos.phoneApprovals.on\") }\n    static func canStart(_ readiness: PhoneApprovalsReadiness?) -> Bool {",
     "[phone on needs the server fix]"),
    ("PC-34 a build constant returns in the helper (pins)", P, "    static let disclosedFlag = \"--disclosed-name\"\n",
     "    static let disclosedFlag = \"--disclosed-name\"\n    static let available = true\n", "[phone on needs the server fix]"),
    ("PC-35 the mount drops the readiness (pins)", V, "pendingOff: DefaultsPhoneApprovalsPendingStore().load() != nil, readiness: state.onReadiness) {",
     "pendingOff: DefaultsPhoneApprovalsPendingStore().load() != nil, readiness: nil) {", "[phone on needs the server fix]"),
    ("PC-36 the helper writes before it reads (pins)", H,
     "        if change != .off {\n            let token = try readToken()\n",
     "        try applyInPlaceProviderEnvironment(PhoneApprovalsCore.environment(change).set, removingKeys: [], operationLabel: \"Phone approvals\")\n        if change != .off {\n            let token = try readToken()\n",
     "[phone on helper gate]"),
    ("PC-37 the proof waits for any bind failure", P, '(bind["reason"] as? String).map(proofWaitReasons.contains) == true { return .wait }',
     "true { return .wait }", "[phone on proof waits for the tailnet]"),
    ("PC-38 the proof never waits", P, "proofWaitReasons.contains) == true { return .wait }", "proofWaitReasons.contains) == true { return .fail }",
     "[phone on proof waits for the tailnet]"),
    ("PC-39 Off waits too", P, "        guard change != .off, status == 200, let body,", "        guard status == 200, let body,",
     "[phone on proof waits for the tailnet]"),
    ("PC-40 the wait has no deadline (pins)", H, "            case .wait where Date() < deadline: Thread.sleep(", "            case .wait: Thread.sleep(",
     "[phone on proof waits for the tailnet]"),
    # The lead's follow-up (2026-11-15): listening, a null name, and the bounded wait, each at pin level too.
    ("PC-41 the proof drops listening (pins)", P, ' && bind?["listening"] as? Bool == true', "", "[phone on proof needs listening]"),
    ("PC-42 the helper takes a null public name (pins)", P,
     '        guard let name = (cert?["publicName"] as? String).flatMap(validName) else { return nameUnknown }\n',
     '        let name = (cert?["publicName"] as? String).flatMap(validName)\n', "[phone on needs the public name]"),
    ('PC-43 the app offers on without the public name (pins)', C, 'var canTurnOn: Bool { bindFixed && publicName != nil && activationProtocol == WebKeyActivationStatement.version && activationEpoch != nil && !onAlready }', 'var canTurnOn: Bool { bindFixed && activationProtocol == WebKeyActivationStatement.version && activationEpoch != nil && !onAlready }', '[phone on needs the public name]'),
    ("PC-44 the proof waits on any reason (pins)", P, '(bind["reason"] as? String).map(proofWaitReasons.contains) == true { return .wait }',
     "true { return .wait }", "[phone on proof waits for the tailnet]"),
    ("PC-45 the proof fails at once on no_tailnet_address (pins)", P, "proofWaitReasons.contains) == true { return .wait }",
     "proofWaitReasons.contains) == true { return .fail }", "[phone on proof waits for the tailnet]"),
    ("PC-46 Off waits too (pins)", P, "        guard change != .off, status == 200, let body,", "        guard status == 200, let body,",
     "[phone on proof waits for the tailnet]"),
    ("PC-47 the proof never polls (pins)", H, "            case .wait where Date() < deadline: Thread.sleep(", "            case .wait where false: Thread.sleep(",
     "[phone on proof waits for the tailnet]"),
    # Fix round 1 (PA-R review, 2026-11-15): C4 name re-check, C3 copy, C5 rollback message.
    ("PC-48 the proof drops the checked name (pins)", P, "        case .on: return authority && bindFixed && sameName\n", "        case .on: return authority && bindFixed\n",
     "[phone on proof keeps the checked name]"),
    ("PC-49 the proof is never given the name (pins)", H, "expectedName: change == .off ? nil : phoneApprovalsExpectedName)", "expectedName: nil)",
     "[phone on proof waits for the tailnet]"),
    ('PC-50 the checked name is never kept (pins)', H, '            phoneApprovalsExpectedName = name\n', '', '[phone on proof keeps the checked name]'),
    ("PC-51 waiting ignores a changed name (pins)", P, "let body, expectedName == nil || publicName(body) == expectedName,", "let body,",
     "[phone on proof keeps the checked name]"),
    ('PC-52 the disclosure overclaims again (pins)', C, '+ "Anyone can look it up, and turning phone approvals off later does not remove it. "', '+ "Anyone can look it up, and turning phone approvals off later does not remove it. This COS server has not asked for a certificate yet."', '[phone on disclosure copy]'),
    ("PC-53 one rollback is raw again (pins)", H,
     "            let restored = try restoreOrWarnPhoneApprovals(values) { try restoreAfterFailedSwitch(transaction) }\n            throw HelperError.message(\"\\(operationLabel) change failed. \\(restored) Original error: \\(error)\")\n        }\n    }\n\n    /// Review C5",
     "            let restored = try restoreAfterFailedSwitch(transaction)\n            throw HelperError.message(\"\\(operationLabel) change failed. \\(restored) Original error: \\(error)\")\n        }\n    }\n\n    /// Review C5",
     "[phone rollback failure says so]"),
    ("PC-54 the warning skips phone approvals (pins)", H, "            guard PhoneApprovalsCore.warnsOnFailedRollback(values) else { throw error }\n",
     "            guard false else { throw error }\n", "[phone rollback failure says so]"),
    ("PC-55 no change gets the warning", P, "static func warnsOnFailedRollback(_ values: [String: String]) -> Bool { change(fromEnvironment: values) != nil }",
     "static func warnsOnFailedRollback(_ values: [String: String]) -> Bool { false }", "[phone rollback failure says so]"),
    ("PC-56 the public name skips validation", P, '["publicName"] as? String).flatMap(validName)\n    }', '["publicName"] as? String)\n    }',
     "[phone on proof keeps the checked name]"),
    ("PC-57 a bind failure joins the wait list (pins)", P, '"no_tailnet_address", "address_lost", "listen_failed"]',
     '"no_tailnet_address", "address_lost", "listen_failed", "https_unavailable"]', "[phone on proof waits for the tailnet]"),
    ("PC-58 address_lost no longer waits", P, '"no_tailnet_address", "address_lost", "listen_failed"]', '"no_tailnet_address", "listen_failed"]',
     "[phone on proof waits for the tailnet]"),
    ("PC-59 the boot wait ignores listening (pins)", P, 'tailnetScope, bind["listening"] as? Bool == false, bind["reason"]', 'tailnetScope, bind["reason"]',
     "[phone on proof waits for the tailnet]"),
    ("PC-60 the boot wait ignores the reason (pins)", P, 'bind["listening"] as? Bool == false, bind["reason"] == nil || bind["reason"] is NSNull { return .wait }',
     'bind["listening"] as? Bool == false { return .wait }', "[phone on proof waits for the tailnet]"),
    ("PC-61 the boot window rolls back", P, 'bind["reason"] == nil || bind["reason"] is NSNull { return .wait }', 'bind["reason"] == nil || bind["reason"] is NSNull { return .fail }',
     "[phone on proof waits for the tailnet]"),
    ("PA-42 a second sender of set-phone-approvals (pins)", M, "    // ── Morning brief (server 6.43.0) ──\n",
     "    func setPhoneApprovalsAgain() { perform(\"set-phone-approvals\", arguments: [\"on\", \"100.64.0.11\"]) }\n\n    // ── Morning brief (server 6.43.0) ──\n",
     "[phone on needs the server fix]"),
    ("PA-43 search lists the switch again (pins)", K, 'static let unavailableRows: Set<String> = ["PK-01", "PK-02"]', 'static let unavailableRows: Set<String> = ["PK-01"]',
     "[phone switch unavailable]"),
    # 0.5.400 (X1's signer map, lead 2026-11-16 06:50): On refuses while phone approvals are already on, one branch at a time,
    # in the helper (P) and the app (C); and an install carries the phone switch, never the process environment.
    ("D4-1 helper: an accepted activation lets On through", P, "        if accepted { return alreadyOn }\n", "", "[phone on while on: accepted]"),
    ("D4-23 helper: a missing grant reads as none", P, '        guard let accepted = body["activationAccepted"] as? Bool else { return notReady }\n',
     '        let accepted = body["activationAccepted"] as? Bool ?? false\n', "[phone on while on: missing grant]"),
    ("D4-24 app: a missing grant reads as none", C, '        guard let accepted = body["activationAccepted"] as? Bool else { return true }\n',
     '        let accepted = body["activationAccepted"] as? Bool ?? false\n', "[phone on while on: missing grant]"),
    ("D4-25 helper: the already-on rule after the disclosure (pins)", P,
     "        if let refusal = alreadyOnRefusal(body) { return refusal }\n        if let disclosedName { return disclosedName == name ? nil : disclosureStale }\n",
     "        if let disclosedName { return disclosedName == name ? nil : disclosureStale }\n        if let refusal = alreadyOnRefusal(body) { return refusal }\n",
     "[phone on while on: accepted]"),
    ("D4-27 install drops a saved switch value", P, "        var values = prior.filter { keys.contains($0.key) }\n",
     "        var values = prior.filter { keys.contains($0.key) && !switchOnly.contains($0.key) }\n", "[install carries phone switch: never dropped]"),
    # The approval page's fonts (7.0.51): exactly the five or exactly the seven.
    ("D4-28 a subset of the font set passes", P, "        if signer, !signerPathSets.contains(Set(result.keys)) { return nil }\n",
     "        if signer, !Set(result.keys).isSubset(of: signerPathsWithFonts) || !Set(result.keys).isSuperset(of: signerPaths) { return nil }\n",
     "[immutable signer allowlist: other sets]"),
    ("D4-29 the 7.0.50 set is dropped", P, "    static let signerPathSets: [Set<String>] = [signerPaths, signerPathsWithFonts]",
     "    static let signerPathSets: [Set<String>] = [signerPathsWithFonts]", "[immutable signer allowlist: 7.0.50]"),
    ("D4-30 the font set is dropped", P, "    static let signerPathSets: [Set<String>] = [signerPaths, signerPathsWithFonts]",
     "    static let signerPathSets: [Set<String>] = [signerPaths]", "[immutable signer allowlist: fonts]"),
    ("D4-31 the LaunchAgent's empty value is carried", P, "                if let value = launchAgent[key], !value.isEmpty { values[key] = value }\n",
     "                if let value = launchAgent[key] { values[key] = value }\n", "[install carries phone switch: never emptied]"),
    ("D4-32 a running empty value is not a change", P, "            guard let saved = prior[key], let running = launchAgent[key] else { continue }\n",
     "            guard let saved = prior[key], let running = launchAgent[key], !running.isEmpty else { continue }\n", "[install refuses a changed phone switch: empty]"),
    ("D4-26 the Off copy stops saying the phone is removed (pins)", C, "Every enrolled phone is removed now and stops approving at once.",
     "Every enrolled phone stops approving at once.", "[phone off confirm]"),
    ("D4-2 helper: an enabled server lets On through", P, '        if body["enabled"] as? Bool == true { return alreadyOn }\n', "", "[phone on while on: enabled]"),
    ("D4-3 helper: enrolled keys let On through", P, "            if keys > 0 { return alreadyOn }\n", "", "[phone on while on: enrolled keys]"),
    ("D4-4 helper: a malformed key count lets On through", P, "            guard let keys = integer(raw) else { return alreadyOn }\n            if keys > 0 { return alreadyOn }\n",
     "            if let keys = integer(raw), keys > 0 { return alreadyOn }\n", "[phone on while on: malformed keys]"),
    ("D4-5 helper: onRefusal skips the already-on rule", P, "        if let refusal = alreadyOnRefusal(body) { return refusal }\n", "", "[phone on while on: accepted]"),
    ("D4-6 app: an accepted activation offers On", C, "        if accepted { return true }\n", "", "[phone on while on: accepted]"),
    ("D4-7 app: an enabled server offers On", C, '        if body["enabled"] as? Bool == true { return true }\n', "", "[phone on while on: enabled]"),
    ("D4-8 app: enrolled keys offer On", C, "            if keys > 0 { return true }\n", "", "[phone on while on: enrolled keys]"),
    ("D4-9 app: a malformed key count offers On", C, "            guard let keys = WebKeyServerMode.int(raw) else { return true }\n            if keys > 0 { return true }\n",
     "            if let keys = WebKeyServerMode.int(raw), keys > 0 { return true }\n", "[phone on while on: malformed keys]"),
    ("D4-10 app: canTurnOn ignores already on", C, " && activationEpoch != nil && !onAlready }", " && activationEpoch != nil }", "[phone on while on: accepted]"),
    ("D4-11 helper: On bypasses PhoneApprovalsOnCore (pins)", H, "            try PhoneApprovalsOnCore.run(status: onStatus?.status, body: onStatus?.body, disclosedName: onName, attempt: {",
     "            try PhoneApprovalsActivationCore.run(attempt: {", "[phone on while on: wiring]"),
    ("D4-12 install takes the switch from the process environment", P, "        for key in keys where !switchOnly.contains(key) {", "        for key in keys {", "[install carries phone switch: authority]"),
    ("D4-13 install takes the authority flag from the environment", P, "    static let switchOnly: Set<String> = [PhoneApprovalsCore.authorityKey, PhoneApprovalsCore.devicesKey]",
     "    static let switchOnly: Set<String> = [PhoneApprovalsCore.devicesKey]", "[install carries phone switch: authority]"),
    ("D4-14 install takes the phone address from the environment", P, "    static let switchOnly: Set<String> = [PhoneApprovalsCore.authorityKey, PhoneApprovalsCore.devicesKey]",
     "    static let switchOnly: Set<String> = [PhoneApprovalsCore.authorityKey]", "[install carries phone switch: devices]"),
    ("D4-15 captureProviderEnvironment reads the environment itself (pins)", H,
     "        return ProviderEnvironmentCore.carried(keys: providerEnvironmentKeys, prior: priorValues, launchAgent: launchAgent,\n                                               process: ProcessInfo.processInfo.environment)",
     "        var values = ProviderEnvironmentCore.carried(keys: providerEnvironmentKeys, prior: priorValues, launchAgent: launchAgent, process: [:])\n        for key in providerEnvironmentKeys { if let value = ProcessInfo.processInfo.environment[key], !value.isEmpty { values[key] = value } }\n        return values",
     "[install carries phone switch: wiring]"),
    # X1's contract (2026-11-16): the On sequence never revokes an enrolled phone; an install refuses a changed switch; nothing
    # but the switch revokes.
    ("D4-16 On skips its status refusal", P, "        if let refusal = PhoneApprovalsCore.onRefusal(status: status, body: body, disclosedName: disclosedName) { throw Refused(message: refusal) }\n", "",
     "[failed On never revokes an enrolled phone]"),
    ("D4-17 a failed first On never clears", P, "            guard clear() else { throw Failure.clearUnconfirmed }\n", "", "[failed first On clears its permit]"),
    ("D4-18 install accepts a changed switch", P, "            if running != saved { return mismatchMessage }\n", "", "[install refuses a changed phone switch: authority]"),
    ("D4-19 install skips the switch gate (pins)", H, "        if let mismatch = ProviderEnvironmentCore.switchMismatch(prior: priorValues, launchAgent: launchAgent) {\n            throw HelperError.message(mismatch)\n        }\n", "",
     "[install carries phone switch: wiring]"),
    ("D4-20 install drops the authority flag (pins)", H, '        "COS_WEB_KEY_AUTHORITY",\n', "", "[phone switch off by default]"),
    ("D4-21 install drops the phone address (pins)", H, '        "COS_WEB_KEY_DEVICES",\n', "", "[phone switch off by default]"),
    ("D4-22 rollback revokes (pins)", H, "    private func rollback() throws {\n",
     '    private func rollback() throws {\n        _ = request("/api/web-key/activation", method: "DELETE", token: "", body: "{}", timeout: 10, refuseRedirects: true)\n',
     "[phone switch: no revoke outside the switch]"),
]

mutants += [
    ('AC-1 wrong activation domain', C, 'body["v"] as? String == version, body["action"] as? String == "on",', 'true, body["action"] as? String == "on",', '[activation binding v]'),
    ('AC-2 another phone is signed', C, 'body["publicName"] as? String == publicName, body["device"] as? String == device,', 'body["publicName"] as? String == publicName, true,', '[activation binding device]'),
    ('AC-3 activation epoch ignored', C, 'WebKeyServerMode.int(body["epoch"]) == epoch,', 'true,', '[activation freshness epoch]'),
    ('AC-4 challenge lasts too long', C, 'expires > issued, expires - issued <= 120', 'expires > issued', '[activation freshness exp]'),
    ('AC-5 noncanonical activation signed', C, 'Set(body.keys) == keys, WebKeyJCS.bytes(body) == bytes,', 'Set(body.keys) == keys,', '[activation canonical]'),
    ('AC-6 signature width ignored', C, 'guard signature.count == 64 else { return nil }', 'guard !signature.isEmpty else { return nil }', '[activation signed bytes]'),
    ('AC-7 epoch changes during Touch ID', C, 'guard !Task.isCancelled, try await checkServer() == epoch,', 'guard !Task.isCancelled, true,', '[activation race]'),
    ('AC-8 no Touch ID signature', C, 'let signature = try await anchor.sign(statement.bytes, reason: statement.reason)', 'let signature = Data(repeating: 0, count: 64)', '[activation flow]'),
    ('AC-9 immature activation anchor', C, 'status.body["anchorMature"] as? Bool == true,', 'true,', '[activation immature]'),
]

mutants += [
    ("AC-10 uncertain accept skips cleanup", P, "guard clear() else { throw Failure.clearUnconfirmed }", "guard true else { throw Failure.clearUnconfirmed }", "[activation uncertain reply]"),
    ("AC-11 active grant proves Off", P, ' && body?["activationAccepted"] as? Bool == false', '', "[activation off durable proof]"),
]

only = [part for part in os.environ.get("MUTATE_ONLY", "").split("|") if part]
if only:
    mutants = [m for m in mutants if any(part in m[0] for part in only)]
log_dir = os.environ.get("MUTATE_LOG_DIR")
if log_dir:
    # Evidence mode (0.5.390): the commit and the worktree state up front, then each mutant's exact substitution and the
    # whole lane output, so a survivor's log shows the guard removed and what the lane printed with it gone.
    log_dir = pathlib.Path(log_dir)
    log_dir.mkdir(parents=True, exist_ok=True)
    head = sh("git rev-parse HEAD")[1].strip()
    porcelain = sh("git status --porcelain")[1]
    state = "clean" if not porcelain.strip() else "DIRTY"
    (log_dir / "stamp.txt").write_text("commit " + head + "\nworktree " + state + "\n" + porcelain)
    print("stamp: commit " + head + ", worktree " + state, flush=True)
code, out = sh(LANE)
if log_dir:
    (log_dir / "baseline.log").write_text(out)
if code != 0 or "web key pins: all passed" not in out:
    print(f"BASELINE RED:\n{out[-3000:]}")
    sys.exit(1)
print("baseline: green (" + [l for l in out.splitlines() if "web key checks:" in l][-1] + ", pins all passed)", flush=True)
files = (C, V, P, H, T, G, K, R, MV, RN)
before = {f: (root / f).read_text() for f in files}
results = []
for name, path, old, new, expect in mutants:
    p = root / path
    src = p.read_text()
    n = src.count(old)
    if n != 1:
        results.append((name, f"NOT APPLIED (found {n}x)"))
        print(results[-1], flush=True)
        continue
    mutated = src.replace(old, new)
    p.write_text(mutated)
    landed = p.read_text() == mutated and mutated != src
    try:
        code, out = sh(LANE)
    finally:
        p.write_text(src)
    by = expect in out and ("check failed " + expect in out or "web key pin FAILED " + expect in out)
    killed = code != 0 and by
    verdict = ("KILLED" if killed else "SURVIVED") + (f" by {expect}" if killed and by else " (other failure)" if killed else "") + ("" if landed else " (MUTATION DID NOT LAND)")
    results.append((name, verdict))
    print(f"{verdict:70s} {name}", flush=True)
    if log_dir:
        slug = name.split(" ")[0]
        (log_dir / f"{slug}.log").write_text(f"mutant {name}\nfile {path}\nlanded {landed}\nexit {code}\nverdict {verdict}\n"
                                             f"--- removed\n{old}\n--- put in its place\n{new}\n--- lane output\n{out}")
    if killed and not by:
        print(out[-1500:])
print("\nsummary:")
for name, r in results:
    print(f"{r:70s} {name}")
print("sources restored:", all((root / f).read_text() == text for f, text in before.items()))
sys.exit(0 if all(r.startswith("KILLED by") and "DID NOT LAND" not in r for _, r in results) else 1)
