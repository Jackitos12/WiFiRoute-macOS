import Foundation

struct SiteArchive: Codable, Equatable, Identifiable {
    var format = 1
    var id = UUID()
    var date = Date()
    let names: [String]
    let selected: Set<String>
    let groups: SiteGroups
    let frequency: Int
    let count: Bool
    var theme: String? = nil
    var compact: Bool? = nil
    var display: [String:Bool]? = nil
    static let limit = 1024 * 1024

    func validate(protected: Set<String> = []) throws {
        let sites = Set(names)
        let namesOK = names.allSatisfy { valid($0) && routeHost($0) == $0 }
        let unique = Set(names.map(normalizedIP))
        let folders = Set(groups.order)
        guard format == 1, names.count <= 1000, names.count == sites.count,
              sites.count == unique.count, namesOK,
              CheckFrequency(rawValue: frequency) != nil,
              groups.order.count <= 200, groups.order.allSatisfy(SiteGroups.acceptable),
              Set(groups.order.map { $0.lowercased() }).count == groups.order.count,
              selected.isSubset(of: sites), Set(groups.membership.keys).isSubset(of: sites),
              Set(groups.membership.values).isSubset(of: folders),
              groups.folded.isSubset(of: folders.union([""])) else {
            throw Failure("Некорректный файл WiFiRoute, дубликаты или превышен лимит сайтов и групп.")
        }
        guard protected.isSubset(of: sites) else {
            throw Failure("В файле нет части управляемых сайтов. Сначала снимите их обход или добавьте их в файл.")
        }
    }
    static func read(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw Failure("Файл больше 1 МБ") }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }
    func data() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.limit else { throw Failure("Список больше 1 МБ") }
        return data
    }
}
