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
    let page = #"<script src="//api.example.org/x.js"></script><img src="https://api.example.org/x"><a href="https://name:pass@bad.test/a">x</a><a href="http://127.0.0.1"><a href="https://example.org/a"><a href="http://router.local/a">"#
        let links = PageLinks.hosts(base: URL(string: "https://example.org")!, location: "https://login.example.org/?token=abc", html: page)
        precondition(links == ["login.example.org", "api.example.org"])
        let many = (1...40).map { "<img src='//s\($0).example.org/a'>" }.joined()
        precondition(PageLinks.hosts(base: URL(string: "https://example.org")!, location: nil, html: many).count == 16)
        print("OK · HTML, редирект, дедупликация, приватные адреса, лимиты")
        print("OK · HTTPS, отдельные ответы 2xx/3xx/4xx/5xx, DNS и IPv6")
}
