import Foundation

func testWeb() {
    precondition(WebCheck.endpoint("example.org")?.absoluteString == "https://example.org/")
    precondition(WebCheck.endpoint("2001:db8::1")?.absoluteString == "https://[2001:db8::1]/")
    for text in ["example.org/secret", "user:x@example.org", "a.b?token", "a.b\n"] {
        precondition(WebCheck.endpoint(text) == nil)
    }
    precondition(WebCheck.description(403) != WebCheck.description(200))
    precondition(WebCheck.description(503) != WebCheck.description(302))
    precondition(WebCheck.problem(URLError(.timedOut)).contains("время"))
    print("OK · HTTPS, отдельные ответы 2xx/3xx/4xx/5xx, DNS и IPv6")
}
