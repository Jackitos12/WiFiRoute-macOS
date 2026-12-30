import Foundation

struct SiteGroups: Codable, Equatable {
    var order = [String]()
    var membership = [String: String]()
    var folded = Set<String>()

    enum Row: Hashable {
        case group(String)
        case site(String)
    }

    static func acceptable(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 48 &&
        value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
        !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    func canCreate(_ value: String) -> Bool {
        Self.acceptable(value) && !order.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
    }

    mutating func remove(_ name: String) {
        order.removeAll { $0 == name }
        membership = membership.filter { $0.value != name }
        folded.remove(name)
    }

    func members(_ group: String, names: [String]) -> [String] {
        names.filter { (membership[$0] ?? "") == group }
    }

    func rows(_ names: [String], query: String) -> [Row] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !order.isEmpty else {
            return names.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }.map(Row.site)
        }
        var result = [Row]()
        for group in order + [""] {
            let list = members(group, names: names)
            if group.isEmpty && list.isEmpty { continue }
            let all = filter.isEmpty || group.localizedCaseInsensitiveContains(filter)
            let visible = all ? list : list.filter { $0.localizedCaseInsensitiveContains(filter) }
            if !all && visible.isEmpty { continue }
            result.append(.group(group))
            if !folded.contains(group) || !filter.isEmpty { result += visible.map(Row.site) }
        }
        return result
    }

    func toggled(_ group: String, names: [String], selected: Set<String>) -> Set<String> {
        let set = Set(members(group, names: names))
        return set.isSubset(of: selected) ? selected.subtracting(set) : selected.union(set)
    }
}
