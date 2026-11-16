import Foundation

/// Exercises the production selector/parser and exact curl routing arguments. No live sockets, credentials or keys.
@main
enum SignerAuditRouteChecks {
    static func main() {
        var passed = 0
        func check(_ condition: Bool, _ name: String) {
            guard condition else { FileHandle.standardError.write(Data("FAIL signer audit route: \(name)\n".utf8)); exit(1) }
            passed += 1
        }
        let host = "example-mac.tail00000a.ts.net"
        let ip = "100.91.2.3"
        let good: [String: Any] = ["signerBind": ["scope": "tailnet", "listening": true, "addresses": [ip, "fd7a:115c:a1e0::1"]]]
        func local(_ address: String = "100.91.2.3", _ name: String = "example-mac.tail00000a.ts.net", running: Bool = true) -> TailscaleCore.Status {
            TailscaleCore.parseStatus(installed: true, bundle: nil, output: """
                {"BackendState":"\(running ? "Running" : "Stopped")","Self":{"TailscaleIPs":["\(address)"],"DNSName":"\(name)."}}
                """)
        }
        func select(_ status: [String: Any]? = nil, _ identity: TailscaleCore.Status? = nil, name: String? = nil) -> SignerAuditRouteCore.Route? {
            SignerAuditRouteCore.route(host: name ?? host, status: status ?? good, local: identity ?? local())
        }
        guard let route = select() else { FileHandle.standardError.write(Data("FAIL valid local tailnet route\n".utf8)); exit(1) }
        check(route.host == host && route.address == ip, "select exact self tailnet listener")
        check(route.curlArguments == ["--resolve", host + ":3144:" + ip, "--interface", ip], "preserve host/SNI and bind local source/destination")
        check(!route.curlArguments.contains("-k") && !route.curlArguments.contains("--insecure") && !route.curlArguments.joined().contains("127.0.0.1"), "no TLS bypass/loopback bridge")
        for address in ["127.0.0.1", "0.0.0.0", "192.168.1.2", "100.63.2.3", "100.128.2.3", "100.091.2.3", "100.91.2.3:3144", "100.91.2.999", ""] {
            check(select(good, local(address)) == nil, "reject noncanonical/non-tailnet local address \(address)")
        }
        check(select(good, local("100.91.2.4")) == nil, "reject local address absent from bound set")
        check(select(good, local(ip, "other.tail00000a.ts.net")) == nil, "server cannot redirect to foreign tailnet host")
        check(select(good, local(running: false)) == nil, "require running local Tailscale")
        for raw in ["not JSON", "{}", "{\"BackendState\":\"Running\",\"Self\":{}}", "{\"BackendState\":true,\"Self\":{\"DNSName\":17}}"] {
            check(select(good, TailscaleCore.parseStatus(installed: true, bundle: nil, output: raw)) == nil, "malformed or incomplete local identity fails closed")
        }
        for name in ["localhost", "127.0.0.1", "example.org", "https://" + host, host + ".", host.uppercased()] {
            check(select(name: name) == nil, "reject unexpected origin host \(name)")
        }
        for bind: [String: Any] in [[:], ["scope": "loopback", "listening": true, "addresses": [ip]],
                ["scope": "tailnet", "listening": false, "addresses": [ip]],
                ["scope": "tailnet", "listening": true, "addresses": ["100.91.2.4"]],
                ["scope": "tailnet", "listening": true, "addresses": ip]] {
            check(select(["signerBind": bind]) == nil, "require explicit listening tailnet bind containing self")
        }
        check(SignerAuditRouteCore.ownsListener("p8799\nn\(ip):3144\n", pid: 8799, route: route), "exact audited managed PID/address accepted")
        let liveRoute = SignerAuditRouteCore.Route(host: host, address: "100.108.149.114")
        check(SignerAuditRouteCore.ownsListener("p8799\nf19\nn100.108.149.114:3144\n", pid: 8799, route: liveRoute), "actual macOS lsof p/f/n output accepted")
        for raw in ["f19\np8799\nn\(ip):3144\n", "p8799\nf\nn\(ip):3144\n", "p8799\nf-1\nn\(ip):3144\n",
                "p8799\nf19junk\nn\(ip):3144\n", "p8799\nf19\nn*:3144\n", "p8888\nf19\nn\(ip):3144\n",
                "p8799\nf19\nn100.91.2.4:3144\n", "p8799\nf19\nn\(ip):3144\np8888\nf20\nn\(ip):3144\n"] {
            check(!SignerAuditRouteCore.ownsListener(raw, pid: 8799, route: route), "descriptor rows never bypass owner/address/format checks")
        }
        for raw in ["", "p8799\n", "n\(ip):3144\np8799\n", "p8888\nn\(ip):3144\n",
                "p8799\nn127.0.0.1:3144\n", "p8799\nn*:3144\n", "p8799\nn0.0.0.0:3144\n",
                "p8799\nn100.91.2.4:3144\n", "p8799\nn\(ip):3143\n", "p8799\nn\(ip):3144\np8888\nn\(ip):3144\n",
                "p8799\nn\(ip):3144\nn*:3144\n", "p8799\nn\(ip):3144\ngarbage\n"] {
            check(!SignerAuditRouteCore.ownsListener(raw, pid: 8799, route: route), "reject absent/foreign/wildcard/malformed listener")
        }
        check(!SignerAuditRouteCore.ownsListener("p0\nn\(ip):3144\n", pid: 0, route: route), "reject invalid owner PID")
        check(!SignerAuditRouteCore.ownsListener("p8799\nn\(ip):3144\n", pid: 8800, route: route), "old listener snapshot cannot prove replacement PID")
        check(select(good, local("100.91.2.4")) != route, "post-fetch identity change invalidates route")
        print("Signer audit route checks: \(passed) passed")
    }
}
