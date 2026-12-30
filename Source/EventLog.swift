import Foundation

enum EventLog {
    static let days = [0,1,7,30,90]
    static func retaining(_ events: [NetworkEvent], for days: Int, now: Date = Date()) -> [NetworkEvent] {
        guard days != 0, Self.days.contains(days) else { return [] }
        let since = now.addingTimeInterval(-86400 * Double(days))
        return Array(events.filter { $0.date >= since && $0.date <= now }.sorted { $0.date > $1.date }.prefix(500))
    }

    static func filtered(_ events: [NetworkEvent], kind: NetworkEvent.Kind?, search: String) -> [NetworkEvent] {
        events.filter {
            (kind == nil || $0.kind == kind) && (search.isEmpty || $0.message.localizedCaseInsensitiveContains(search))
        }
    }
}
