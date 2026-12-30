import Foundation

enum PageLinks {
    // Only read a bounded prefix of HTML. No WebView, scripting, cookies or
    // subresource requests. Domain names are suggestions, never route rules.
    static let limit = 196608
    static func hosts(base: URL, location: String?, html: String) -> [String] {
        var names = [String]()
        let source = base.host?.lowercased()
        func append(_ raw: String) {
            guard raw.utf8.count <= 2048, !raw.contains("\\"),
                  let url = URL(string: raw, relativeTo: base)?.absoluteURL,
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.user == nil, url.password == nil else { return }
            let name = routeHost(url.absoluteString)
            guard name != source, valid(name), family(name) == nil, !names.contains(name),
                  ![".local",".internal",".localhost",".home.arpa"].contains(where: name.hasSuffix) else { return }
            names.append(name)
        }
        if let location { append(location) }
        let sample = String(decoding: html.utf8.prefix(limit), as: UTF8.self)
        let matches = sample.matches(of: /(?i)(?:\b(?:src|href|action|poster)\s*=\s*["']?|["'(]\s*)(https?:\/\/[^\s"'()<>]+|\/\/[^\s"'()<>]+)/)
        for match in matches {
            if names.count >= 16 { break }
            append(String(match.output.1))
        }
        return names
    }

    static func paths(_ hosts: [String]) async throws -> [String: String] {
        guard !hosts.isEmpty, hosts.count <= 16, hosts.allSatisfy(valid) else { return [:] }
        return try inspect(hosts, []).status
    }
}
