import Foundation

// Independent of checkboxes and of the per-boot ownership ledger. A saved
// address explains what changed, but never authorizes a deletion or an addition.
struct RouteWatch: Codable, Equatable {
    struct Baseline: Codable, Equatable {
        let boot: String
        let routes: Set<Route>
    }
    private(set) var sites = [String: Baseline]()

    init() {}

    init(saved: Data?, names: Set<String>, owned: Set<Route>, known: [String: Set<String>], boot: String) {
        if let saved {
            if let previous = try? JSONDecoder().decode(Self.self, from: saved) {
                sites = previous.sites.filter { names.contains($0.key) }
            }
        } else {
            // 1.3.x recorded associations for the current boot only.
            remember(names, owned: owned, bindings: known, boot: boot)
        }
    }

    mutating func remember(_ names: Set<String>, owned: Set<Route>,
                           bindings: [String: Set<String>], boot: String) {
        for name in names {
            let routes = owned.filter { bindings[$0.ip]?.contains(name) == true && $0.safe }
            if !routes.isEmpty { sites[name] = Baseline(boot: boot, routes: routes) }
        }
    }

    // Seed only missing baselines from a fresh DNS match with actually managed
    // routes. Do not use historical associations, adopt external routes, or
    // update existing baselines while a change is awaiting review.
    mutating func includeManaged(_ report: Report, names: Set<String>, boot: String) {
        guard report.summary.ready else { return }
        let candidates = names.subtracting(sites.keys).intersection(report.exceptions)
            .subtracting(report.partial).subtracting(report.dnsFailures).subtracting(report.staleSites)
        guard !candidates.isEmpty else { return }
        let verified = report.existing.filter { report.confirmedIPs.contains($0.ip) && $0.safe }
        let ownedIPs = Set(verified.map(\.ip))
        for name in candidates {
            let live = Set(report.namesByIP.compactMap { $0.value.contains(name) ? $0.key : nil })
                .subtracting(report.unavailableIPs)
            guard !live.isEmpty, live.isSubset(of: ownedIPs) else { continue }
            sites[name] = Baseline(boot: boot, routes: verified.filter { live.contains($0.ip) })
        }
    }

    mutating func forget(_ names: Set<String>) {
        for name in names { sites[name] = nil }
    }

    // A user may intentionally turn off a lost exception before restoring it.
    func missing(in report: Report) -> Set<String> {
        guard report.summary.ready else { return [] }
        let managed = Set(report.bindings(for: report.existing).values.flatMap { $0 })
        return report.selectedNames.intersection(sites.keys).subtracting(managed)
    }
}

struct Restoration: Codable, Equatable {
    let sites: Set<String>
    let selection: Set<String>
    let addresses: [String: Set<String>]
    let gateways: [String: Route]
    let repairs: Set<Repair>
    let changes: RoutePlan

    var description: String {
        var lines = [sites.sorted().joined(separator: ", ")]
        lines += repairs.map { $0.description }.sorted()
        lines += changes.additions.map { "Добавить · \($0.ip) → \($0.gw)" }.sorted()
        lines += changes.removals.map { "Снять · \($0.ip) → \($0.gw)" }.sorted()
        lines.append("Изменения затронут все подключения к этим IP.")
        return lines.joined(separator: "\n")
    }

    func validate(_ fresh: Restoration?) throws {
        guard self == fresh else {
            throw Failure("Выбор, сеть или IP изменились. Проверьте список и повторите восстановление.")
        }
    }
}

struct RouteReview {
    var issues = [String: String]()
    var restore: Restoration?
    init() {}

    init(watch: RouteWatch, report r: Report, boot: String) {
        guard r.summary.ready else { return }
        let owned = r.bindings(for: r.existing)
        let repairs = r.repairs.filter { r.existing.contains($0.old) }
        let additions = r.plan.additions.union(r.directDefaults)
        let possible = r.confirmedIPs.union(additions.map(\.ip)).union(repairs.map(\.new.ip))
        var addresses = [String: Set<String>]()
        for (ip, names) in r.namesByIP {
            for name in names { addresses[name, default: []].insert(ip) }
        }

        var eligible = Set<String>()
        var retired = Set<Route>()
        for (name, prior) in watch.sites {
            if r.staleSources.contains(name) {
                issues[name] = "Примените обход заново"
                continue
            }
            guard !r.dnsFailures.contains(name), let ips = addresses[name] else {
                issues[name] = "Не удалось проверить DNS"
                continue
            }
            let live = ips.subtracting(r.unavailableIPs)
            let old = r.existing.filter { owned[$0.ip]?.contains(name) == true && r.namesByIP[$0.ip] == nil }
            let missing = live.subtracting(r.confirmedIPs)
            guard !missing.isEmpty || !old.isEmpty || live.isEmpty else { continue }

            let changedGateway = prior.routes.contains { route in
                guard let f = family(route.ip), let now = r.gateways[f] else { return false }
                return route.gw != now.gw || route.dev != now.dev
            }
            if !missing.isDisjoint(with: r.sharedIPs) {
                issues[name] = "Общий IP · проверьте выбор"
            } else if r.gateways.isEmpty {
                issues[name] = "Нет шлюза Wi-Fi"
            } else if live.isEmpty || missing.contains(where: { r.gateways[family($0) ?? ""] == nil }) {
                issues[name] = live.isEmpty ? "IPv6 недоступен" : "Нет шлюза для части адресов"
            } else if r.staleSites.contains(name) || changedGateway {
                issues[name] = "Изменился шлюз Wi-Fi"
            } else if !live.isSubset(of: possible), r.selectedNames.contains(name) {
                issues[name] = "Проверьте конфликт маршрутов"
            } else if prior.boot != boot {
                issues[name] = "После перезагрузки нет маршрута"
            } else if !old.isEmpty || !missing.isSubset(of: Set(prior.routes.map(\.ip))) {
                issues[name] = live.count == 1 ? "Изменился IP сайта" : "Изменились IP-адреса сайта"
            } else {
                issues[name] = "Маршрут не подтверждён"
            }
            // Never retire an address when DNS failed or there is no complete replacement.
            guard r.selectedNames.contains(name), !live.isEmpty, live.isSubset(of: possible) else { continue }
            eligible.insert(name)
            retired.formUnion(old)
        }

        // If a shared address would affect an unchecked or intentionally disabled
        // site, exclude its entire group, including indirect overlaps.
        var owners = r.associations
        for (name, prior) in watch.sites where r.dnsFailures.contains(name) {
            for route in prior.routes { owners[route.ip, default: []].insert(name) }
        }
        let edits = Set(additions.map(\.ip) + repairs.map(\.old.ip) + retired.map(\.ip))
        var previous: Set<String>
        repeat {
            previous = eligible
            for ip in edits {
                let group = owners[ip] ?? []
                if !group.isSubset(of: eligible) {
                    for name in group.intersection(eligible) { issues[name] = "Общий IP · проверьте выбор" }
                    eligible.subtract(group)
                }
            }
        } while previous != eligible
        guard !eligible.isEmpty else { return }
        func included(_ ip: String) -> Bool {
            guard let group = owners[ip], !group.isEmpty else { return false }
            return group.isSubset(of: eligible)
        }
        let fixes = repairs.filter { included($0.old.ip) }
        let add = additions.filter { included($0.ip) }
        let replaced = Set(add.map(\.ip))
        let remove = r.existing.filter { included($0.ip) && (retired.contains($0) || replaced.contains($0.ip)) }
        let changes = RoutePlan(current: remove, target: add)
        guard !fixes.isEmpty || !changes.steps.isEmpty else { return }
        restore = Restoration(sites: eligible, selection: r.selectedNames,
                              addresses: addresses.filter { eligible.contains($0.key) },
                              gateways: r.gateways, repairs: fixes, changes: changes)
    }
}
