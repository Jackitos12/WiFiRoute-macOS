import Foundation

struct NetworkEvent: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case bypass = "Обход", address = "IP", gateway = "Шлюз", network = "Сеть", error = "Ошибка"
    }
    var id = UUID()
    var date = Date()
    let kind: Kind
    let message: String
    init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

struct ChangeDetector {
    var previous: Report?
    var issues = [String: String]()
    var failure = ""

    mutating func compare(_ report: Report, issues next: [String: String], error: String) -> [NetworkEvent] {
        var result = [NetworkEvent]()
        if !error.isEmpty && error != failure {
            result.append(NetworkEvent(.error, String(error.prefix(420))))
        }
        failure = error
        guard report.summary.ready else { return result }
        for site in next.keys.sorted() where issues[site] != next[site] {
            result.append(NetworkEvent(.bypass, site + " · " + (next[site] ?? "")))
        }
        defer { previous = report; issues = next }
        guard let before = previous else { return result }
        for site in report.status.keys.sorted() where before.status[site] != nil {
            let old = Set(before.namesByIP.keys.filter { before.namesByIP[$0]?.contains(site) == true })
            let new = Set(report.namesByIP.keys.filter { report.namesByIP[$0]?.contains(site) == true })
            if !old.isEmpty && !new.isEmpty && old != new {
                result.append(NetworkEvent(.address, site + " · " + old.sorted().joined(separator: ", ") + " → " + new.sorted().joined(separator: ", ")))
            }
            if next[site] == nil && (before.status[site] != report.status[site] || issues[site] != nil) {
                result.append(NetworkEvent(report.dnsFailures.contains(site) ? .error : .network,
                    site + " · " + (report.status[site] ?? "")))
            }
        }
        if before.gateways != report.gateways {
            func describe(_ r: Report) -> String {
                let values = r.gateways.values.map { $0.dev + " " + $0.gw }.sorted()
                return values.isEmpty ? "—" : values.joined(separator: ", ")
            }
            result.append(NetworkEvent(.gateway, describe(before) + " → " + describe(report)))
        }
        if before.summary.vpn != report.summary.vpn {
            result.append(NetworkEvent(.network, "VPN · " + report.summary.vpn))
        }
        if before.summary.wifi != report.summary.wifi {
            result.append(NetworkEvent(.network, "Wi-Fi · " + report.summary.wifi))
        }
        return result
    }
}

struct NoticeFilter {
    var sent = [NetworkEvent.Kind: Date]()
    mutating func allowed(_ events: [NetworkEvent], kinds: Set<NetworkEvent.Kind>, now: Date) -> [NetworkEvent] {
        let result = events.filter { kinds.contains($0.kind) && now.timeIntervalSince(sent[$0.kind] ?? .distantPast) >= 60 }
        for event in result { sent[event.kind] = now }
        return result
    }
}
