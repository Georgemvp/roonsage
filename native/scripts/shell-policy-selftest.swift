// Test driver for native/iosapp/Sources/WebShellPolicy.swift. Run it with native/scripts/check-shell-policy.sh.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

let server = URL(string: "http://192.168.1.10:5767")!
let tail = URL(string: "https://mini.tail1234.ts.net")!
let allowed = [server, tail]

// Origins
check(WebShellPolicy.origin(of: URL(string: "HTTP://Mini.Local/x?y=1")) == "http://mini.local:80", "origin spelling")
check(WebShellPolicy.origin(of: URL(string: "https://a.b")) == "https://a.b:443", "https default port")
check(WebShellPolicy.origin(of: URL(string: "about:blank")) == nil, "about has no origin")
check(WebShellPolicy.origin(of: URL(string: "javascript:alert(1)")) == nil, "javascript has no origin")
check(WebShellPolicy.sameOrigin(URL(string: "http://192.168.1.10:5767/a"), server), "same origin with path")
check(!WebShellPolicy.sameOrigin(URL(string: "http://192.168.1.10:5768"), server), "other port")
check(!WebShellPolicy.sameOrigin(URL(string: "https://192.168.1.10:5767"), server), "other scheme")

// What may load and talk to the bridge
check(WebShellPolicy.isAllowed(URL(string: "http://192.168.1.10:5767/#speelt"), allowed: allowed), "server page")
check(WebShellPolicy.isAllowed(URL(string: "https://mini.tail1234.ts.net/x"), allowed: allowed), "fallback page")
check(!WebShellPolicy.isAllowed(URL(string: "https://github.com/x"), allowed: allowed), "github")
check(!WebShellPolicy.isAllowed(URL(string: "http://192.168.1.10:5767@evil.com/"), allowed: allowed), "userinfo trick")
check(!WebShellPolicy.isAllowed(nil, allowed: allowed), "nil url")
check(WebShellPolicy.isAllowed(URL(string: "blob:http://192.168.1.10:5767/1234-abcd"), allowed: allowed), "own blob")
check(!WebShellPolicy.isAllowed(URL(string: "blob:https://evil.example/1234"), allowed: allowed), "foreign blob")
check(WebShellPolicy.isAllowed(scheme: "http", host: "192.168.1.10", port: 5767, allowed: allowed), "security origin")
check(WebShellPolicy.isAllowed(scheme: "https", host: "mini.tail1234.ts.net", port: 0, allowed: allowed), "security origin default port")
check(!WebShellPolicy.isAllowed(scheme: "https", host: "evil.example", port: 443, allowed: allowed), "security origin foreign")
check(!WebShellPolicy.isAllowed(scheme: "file", host: "", port: 0, allowed: allowed), "file origin")
check(WebShellPolicy.isBlankPage(URL(string: "about:blank")), "blank page")

// Typed addresses
check(WebShellPolicy.normalizeServer("192.168.1.10:5767/")?.absoluteString == "http://192.168.1.10:5767", "bare host")
check(WebShellPolicy.normalizeServer("  HTTPS://Mini.ts.net/path?x=1 ")?.absoluteString == "https://Mini.ts.net", "https with path")
check(WebShellPolicy.normalizeServer("") == nil, "empty")
check(WebShellPolicy.normalizeServer("javascript:alert(1)") == nil, "javascript")
check(WebShellPolicy.normalizeServer("ftp://192.168.1.2") == nil, "ftp is refused")

// Plain http rules
for ok in ["http://10.0.0.5:5767", "http://172.16.0.1", "http://172.31.255.1", "http://100.127.0.1", "http://192.168.1.2",
           "http://mini.local:5767", "http://x.tail1.ts.net", "http://localhost:5767", "http://[fd7a:115c:a1e0::1]:5767",
           "https://music.example.com", "http://169.254.1.1"] {
    check(WebShellPolicy.isAcceptableServer(URL(string: ok)), "should accept \(ok)")
}
for bad in ["http://music.example.com", "http://8.8.8.8", "http://172.32.0.1", "http://100.128.0.1", "http://100.63.0.1",
            "http://10.evil.com", "http://192.168.1.10.evil.com", "http://192.168.1.300", "ftp://192.168.1.2", "http://nottailscale.net"] {
    check(!WebShellPolicy.isAcceptableServer(URL(string: bad)), "should refuse \(bad)")
}

// Bonjour
check(WebShellPolicy.bonjourOrigin(host: "192.168.1.2", port: 5767) == "http://192.168.1.2:5767", "bonjour v4")
check(WebShellPolicy.bonjourOrigin(host: "fe80::1%en0", port: 5800) == "http://[fe80::1]:5800", "bonjour v6 zone")
check(WebShellPolicy.bonjourOrigin(host: "192.168.1.2", port: 0) == "http://192.168.1.2:5767", "bonjour default port")
check(WebShellPolicy.bonjourOrigin(host: "", port: 5767) == nil, "bonjour empty host")

// JavaScript text
let nasty = "a\"b\\c\n</script>'\u{2028}é"
let literal = WebShellPolicy.jsStringLiteral(nasty)
check(literal.hasPrefix("\"") && literal.hasSuffix("\""), "literal is quoted")
check(!literal.contains("\n"), "no raw newline")
check(!literal.contains("</"), "no closing tag")
if let data = "[\(literal)]".data(using: .utf8),
   let back = (try? JSONSerialization.jsonObject(with: data)) as? [String] {
    check(back == [nasty], "literal reads back the same: \(back)")
} else {
    check(false, "literal is valid JSON")
}
check(WebShellPolicy.jsStringLiteral("") == "\"\"", "empty literal")
check(WebShellPolicy.jsonLiteral([["name": "Mini", "url": "http://192.168.1.2:5767"]]) == "[{\"name\":\"Mini\",\"url\":\"http:\\/\\/192.168.1.2:5767\"}]", "json list")


// A pairing link pasted into the picker
let pair = WebShellPolicy.pairLink(" http://192.168.1.5:5767/#pair=AbC123_-xyz ")
check(pair?.server.absoluteString == "http://192.168.1.5:5767" && pair?.ticket == "AbC123_-xyz", "pair link is understood")
check(WebShellPolicy.pairLink("http://192.168.1.5:5767") == nil, "an address is not a pair link")
check(WebShellPolicy.pairLink("#pair=abcdef") == nil, "a ticket without an address is not a pair link")
check(WebShellPolicy.pairLink("http://192.168.1.5:5767/#pair=ab") == nil, "a short ticket is refused")
check(WebShellPolicy.pairLink("http://192.168.1.5:5767/#pair=ab cd<x>") == nil, "an odd ticket is refused")

if failures == 0 { print("shell policy: all checks passed") } else { print("shell policy: \(failures) failed"); exit(1) }
