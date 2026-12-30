import Foundation

// A profile authorizes recovery of existing managed exceptions only. It
// never turns a newly entered, imported or unchecked name into a new rule.
struct RecoveryRules: Codable, Equatable {
    var enabled = false
    var allNetworks = Set<String>()
    var networks = [String: Set<String>]()
    var pauseUntil: Date?
    var paused = Set<String>()

    mutating func forget(_ names: Set<String>) {
        allNetworks.subtract(names)
        paused.subtract(names)
        for key in Array(networks.keys) {
            networks[key]?.subtract(names)
        }
        if paused.isEmpty { pauseUntil = nil }
    }

    func eligible(ssid: String?, checked: Set<String>, managed: Set<String>, now: Date) -> Set<String> {
        guard enabled, networks.isEmpty || ssid != nil else { return [] }
        let list = ssid.flatMap { networks[$0] } ?? allNetworks
        let held = (pauseUntil ?? .distantPast) > now ? paused : []
        return list.intersection(managed).intersection(checked).subtracting(held)
    }

    func plan(ssid: String?, report: Report, watch: RouteWatch, boot: String, now: Date) -> Restoration? {
        guard report.summary.ready, report.dnsFailures.isEmpty, !report.gateways.isEmpty else { return nil }
        let keys = Set(watch.sites.keys)
        let eligible = eligible(ssid: ssid, checked: report.selectedNames, managed: keys, now: now)
        guard !eligible.isEmpty else { return nil }
        var scoped = watch
        scoped.forget(keys.subtracting(eligible))
        guard let result = RouteReview(watch: scoped, report: report, boot: boot).restore,
              result.sites.isSubset(of: eligible) else { return nil }
        return result
    }
}

struct RecoveryRequest: Codable, Equatable {
    let names: [String]
    let checked: Set<String>
    let watch: RouteWatch
    let owned: Set<Route>
    let bindings: [String: Set<String>]
    let rules: RecoveryRules
    let ssid: String?
    let boot: String
    let plan: Restoration

    // No default, private, link-local, multicast, mapped or loopback
    // destination may be routed by unattended recovery.
    static func publicAddress(_ ip: String) -> Bool {
        guard normalizedIP(ip) == ip, let f = family(ip) else { return false }
        if f == "inet6" {
            guard ip.first == "2" || ip.first == "3" else { return false }
            return !ip.hasPrefix("2001:db8:") && !ip.hasPrefix("2002:") && !ip.hasPrefix("2001:0:") && !ip.hasPrefix("2001::")
        }
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4, p[0] > 0, p[0] < 224 else { return false }
        switch (p[0], p[1]) {
        case (10,_), (127,_), (169,254), (172,16...31), (192,168), (100,64...127),
             (198,18...19), (192,0), (192,88): return false
        case (198,51): return p[2] != 100
        case (203,0): return p[2] != 113
        default: return true
        }
    }

    func validateInputs() throws {
        let sites = Set(names)
        let removed = plan.changes.removals.union(plan.repairs.map(\.old))
        let added = plan.changes.additions.union(plan.repairs.map(\.new))
        guard rules.networks.isEmpty || ssid != nil,
              names.count <= 128, sites.count == names.count, !checked.isEmpty,
              checked.isSubset(of: sites), names.allSatisfy(valid),
              plan.selection == checked, !plan.sites.isEmpty, plan.sites.isSubset(of: checked),
              plan.sites.isSubset(of: watch.sites.keys), !added.isEmpty || !removed.isEmpty,
              added.count + removed.count <= 64, owned.count <= 512,
              removed.isSubset(of: owned),
              added.union(removed).allSatisfy({ $0.safe && Self.publicAddress($0.ip) }) else {
            throw Failure("Автоматически можно восстанавливать только проверенные публичные IP отмеченных сайтов.")
        }
        for route in removed {
            guard let owners = bindings[route.ip], !owners.isEmpty, owners.isSubset(of: plan.sites),
                  owners.allSatisfy({ watch.sites[$0]?.routes.contains(route) == true &&
                      watch.sites[$0]?.boot == boot }) else {
                throw Failure("Не подтверждена принадлежность старого маршрута.")
            }
        }
    }

    func validate(_ report: Report, at now: Date) throws {
        try validateInputs()
        guard owned == report.existing else { throw Failure("Состав маршрутов изменился.") }
        try plan.validate(rules.plan(ssid: ssid, report: report, watch: watch, boot: boot, now: now))
        for route in plan.changes.additions.union(plan.repairs.map(\.new)) {
            guard let hosts = report.namesByIP[route.ip], !hosts.isEmpty, hosts.isSubset(of: plan.sites),
                  let gateway = report.gateways[family(route.ip) ?? ""],
                  gateway.gw == route.gw, gateway.dev == route.dev else {
                throw Failure("Не совпадают DNS или шлюз.")
            }
        }
    }
}

struct RecoveryAnswer: Codable {
    var owned: Set<Route>
    var failure: String
}
