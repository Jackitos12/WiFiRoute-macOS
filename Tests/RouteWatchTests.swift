import Foundation

// Exercise the production evaluator and plan builder without invoking the
// resolver, a shell, administrator privileges or the real preference domain.
func testRouteWatch() {
    let alpha = "one.example.org", beta = "two.example.org", all: Set<String> = [alpha, beta]
    let a = Route(ip: "192.0.2.17", gw: "192.0.2.1", dev: "en0")
    let b = Route(ip: "198.51.100.71", gw: a.gw, dev: "en0")
    let c = Route(ip: "203.0.113.3", gw: a.gw, dev: "en0")
    let v6 = Route(ip: "2001:db8::1", gw: "fe80::1%en0", dev: "en0")
    let known: [String: Set<String>] = [a.ip: [alpha], b.ip: [beta]]
    let watch = RouteWatch(saved: nil, names: all, owned: [a], known: known, boot: "A")
    precondition(Set(watch.sites.keys) == [alpha])
    let data = try! JSONEncoder().encode(watch)
    let reboot = RouteWatch(saved: data, names: all, owned: [], known: [:], boot: "B")
    precondition(reboot == watch)
    precondition(RouteWatch(saved: data, names: [beta], owned: [], known: [:], boot: "B").sites.isEmpty)
    precondition(RouteWatch(saved: nil, names: all, owned: [a], known: [:], boot: "A").sites.isEmpty)
    precondition(RouteWatch(saved: Data(), names: all, owned: [a], known: known, boot: "A").sites.isEmpty)

    func inspectFixture(_ selection: Set<String>, owned: Set<Route> = [], hosts: Set<Route> = [],
                        first: [String]? = nil, second: [String]? = nil, gw: String? = "192.0.2.1",
                        dev: String = "en0", direct: Bool = false, noIPv6: Bool = true,
                        failDNS: Bool = false, blocked: Bool = false) -> Report {
        var raw = hosts.map { "\($0.ip) \($0.gw) UGHS \($0.dev)" }
        if let gw { raw.append("default \(gw) UGScIg \(dev)") }
        if !noIPv6 { raw.append("default \(v6.gw) UGScIg \(dev)") }
        if blocked { raw.append("\(a.ip) 192.0.2.5 UGHRS en0") }
        let summary = NetworkSummary(services: nil, nwi: noIPv6 ? "No IPv6 states found" : "",
                                     dev: dev, gateway: gw != nil, paths: ["utun3", "utun3"])
        return evaluate(selection.sorted(), owned, others: all.subtracting(selection).sorted(),
                        known: known, table: Table(raw.joined(separator: "\n"), dev), dev: dev,
                        summary: summary, resolver: { name in
            if failDNS && name == alpha { throw Failure("Test DNS") }
            return name == alpha ? first ?? [a.ip] : second ?? [b.ip]
        }, lookup: { _, ip in
            if ip == v6.ip && noIPv6 { return Lookup("") }
            if let r = hosts.first(where: { $0.ip == ip }) {
                return Lookup("interface: \(r.dev)\ngateway: \(r.gw)\nflags: <UP,GATEWAY,HOST,STATIC>")
            }
            if direct, let gw { return Lookup("interface: \(dev)\ngateway: \(gw)\nflags: <UP,GATEWAY>") }
            return Lookup("interface: utun3\nflags: <UP>")
        })
    }
    func check(_ r: Report, _ saved: RouteWatch = watch, boot: String = "A") -> RouteReview {
        RouteReview(watch: saved, report: r, boot: boot)
    }
    let healthy = inspectFixture(all, owned: [a], hosts: [a])
    precondition(check(healthy).issues.isEmpty && check(healthy).restore == nil)
    precondition(check(Report()).restore == nil && watch.missing(in: Report()).isEmpty)
    let lost = inspectFixture(all)
    let afterBoot = check(lost, reboot, boot: "B")
    precondition(afterBoot.issues[alpha]!.contains("перезагрузки") && afterBoot.issues[beta] == nil)
    let restore = afterBoot.restore!
    precondition(restore.changes.additions == [a] && restore.sites == [alpha])
    precondition(restore.changes.removals.isEmpty && !restore.description.contains(b.ip))
    precondition(check(inspectFixture(all, direct: true)).restore?.changes.additions == [a])
    let unchecked = check(inspectFixture([beta]))
    precondition(unchecked.issues[alpha] != nil && unchecked.restore == nil)
    var stopped = reboot
    stopped.forget(stopped.missing(in: lost))
    precondition(check(lost, stopped).issues.isEmpty)
    stopped.remember([alpha], owned: [a, b], bindings: known, boot: "B")
    precondition(stopped.sites.count == 1 && stopped.sites[alpha]?.boot == "B")
    print("OK · перенос 1.3.x, перезагрузка, Wi-Fi до подключения VPN, галочки и отключение контроля")

    let rotation = inspectFixture(all, owned: [a], hosts: [a], first: [c.ip])
    let plan = check(rotation).restore!
    precondition(plan.changes.additions == [c] && plan.changes.removals == [a])
    precondition(plan.changes.steps.first!.1 && !plan.changes.steps.last!.1)
    let partial = inspectFixture(all, owned: [a], hosts: [a], first: [a.ip, c.ip])
    precondition(check(partial).restore?.changes.additions == [c])
    precondition(check(partial).restore?.changes.removals.isEmpty == true)
    let directMixed = inspectFixture(all, owned: [a], hosts: [a], first: [a.ip, c.ip], direct: true)
    precondition(directMixed.partial == [alpha] && check(directMixed).restore?.changes.additions == [c])
    let offline = inspectFixture(all, owned: [a], hosts: [a], first: [c.ip], gw: nil)
    let dns = inspectFixture(all, owned: [a], hosts: [a], failDNS: true)
    precondition(check(offline).restore == nil && check(offline).issues[alpha] != nil)
    precondition(check(dns).restore == nil && check(dns).issues[alpha]!.contains("DNS"))
    precondition(check(inspectFixture(all, blocked: true)).restore == nil)
    precondition(check(inspectFixture(all, hosts: [a])).issues.isEmpty)
    precondition(check(inspectFixture(all, hosts: [a], gw: "192.0.2.2")).restore == nil)
    let gateway = inspectFixture(all, owned: [a], hosts: [a], gw: "192.0.2.2")
    let fix = Repair(old: a, new: Route(ip: a.ip, gw: "192.0.2.2", dev: "en0"))
    precondition(check(gateway).restore?.repairs == [fix])
    precondition(check(gateway).restore?.changes.steps.isEmpty == true)
    let moved = inspectFixture(all, owned: [a], hosts: [a], dev: "en1")
    precondition(check(moved).restore?.changes.removals == [a])
    precondition(check(moved).restore?.changes.additions.first?.dev == "en1")
    let mixed = inspectFixture(all, owned: [a], hosts: [a], first: [a.ip, v6.ip])
    precondition(check(mixed).issues.isEmpty && mixed.unavailableIPv6 == [alpha])
    let available = inspectFixture(all, owned: [a], hosts: [a], first: [a.ip, v6.ip], noIPv6: false)
    precondition(check(available).restore?.changes.additions == [v6])
    print("OK · смена DNS, шлюза и интерфейса, частичный обход, внешние правила, конфликты и IPv6")

    let shared = inspectFixture(all, second: [a.ip])
    precondition(check(shared).restore == nil)
    precondition(check(inspectFixture([alpha], second: [a.ip])).restore == nil)
    let pair = RouteWatch(saved: nil, names: all, owned: [a, b], known: known, boot: "A")
    precondition(check(shared, pair).restore?.changes.additions == [a])
    precondition(check(shared, pair).restore?.sites == all)
    let overlap = inspectFixture(all, second: [a.ip], failDNS: true)
    precondition(check(overlap, pair).restore == nil)
    try! restore.validate(check(lost).restore)
    for changed in [check(rotation).restore, check(inspectFixture([alpha])).restore,
                    check(gateway).restore, check(healthy).restore, check(shared).restore] {
        precondition((try? restore.validate(changed)) == nil)
    }
    let sequence = [(c, true), (b, false)]
    let shell = try! script(sequence, repairs: [fix])
    precondition(shell.contains("FIX0") && shell.contains("route -n change") && shell.contains("STOPFIX0"))
    precondition((try? script([], repairs: [Repair(old: a, new: b)])) == nil)
    var current: Set<Route> = [a, b]
    precondition((try? recordChanges("FIX0\rOK0\rSTOP1", fixes: [fix], steps: sequence, owned: &current)) == nil)
    precondition(current == [fix.new, b, c])
    print("OK · защита общих IP, повторная сверка перед восстановлением и частичный сбой")
}
