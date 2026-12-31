import Foundation

// Synthetic routes only. Never run privileged commands in this suite.
let a = Route(ip: "192.0.2.11", gw: "192.0.2.1", dev: "en0")
let b = Route(ip: "198.51.100.10", gw: a.gw, dev: a.dev)
let changed = Route(ip: a.ip, gw: "192.0.2.2", dev: "en1")
let swap = RoutePlan(current: [a], target: [b])
precondition(swap.steps.count == 2 && swap.steps[0].1 && swap.steps[0].0 == b && !swap.steps[1].1)
precondition(swap != RoutePlan(current: [a], target: [a]))
precondition(RoutePlan(current: [a], target: [a]).steps.isEmpty)
let replacement = RoutePlan(current: [a], target: [changed])
precondition(!replacement.steps[0].1 && replacement.steps[1].1)
let reset = RoutePlan(current: [a, b], target: [])
precondition(reset.steps.count == 2 && reset.steps.allSatisfy { !$0.1 })
let table = Table(
    """
    default 192.0.2.1 UGScIg en0
    192.0.2.11 192.0.2.1 UGHS en0
    192.0.2.12 192.0.2.1 UGHSI en0
    192.0.2.13 192.0.2.1 UGHRS en0
    192.0.2.14 192.0.2.1 UGHSW en0
    """, "en0")
precondition(table.hosts == [a] && table.defaults["inet"]?.gw == a.gw)
precondition(!Route(ip: "127.0.0.1", gw: a.gw, dev: a.dev).safe)
precondition(!Route(ip: a.ip, gw: a.gw, dev: "enX").safe)
precondition(!Lookup("interface: en0\nflags: <UP,BLACKHOLE>").direct("en0"))
precondition(routeHost("https://Example.org/a?key=1") == "example.org")
precondition(routeHost("https://name:password@example.org").isEmpty)
precondition(routeHost("https://[2001:db8::1]/") == "2001:db8::1")
let paths = ["utun5", "utun5"]
let vpn = NetworkSummary(
    services: nil, nwi: "utun5 : flags\n VPN server : 192.0.2.8", dev: "en0", gateway: true, paths: paths)
precondition(vpn.traffic == "Через VPN")
let unset = NetworkSummary(services: nil, nwi: nil, dev: "en0", gateway: true, paths: paths)
precondition(unset.traffic != "Через VPN")
let alpha = "one.example.org", beta = "two.example.org"
let both: Set<String> = [alpha, beta]
let records: [String: Set<String>] = [a.ip: [alpha], b.ip: [beta]]
func scoped(_ sites: Set<String>, _ current: Set<Route>, _ wanted: Set<Route>,
            dns: [String: Set<String>] = records, known: [String: Set<String>] = [:]) -> Report {
    var r = Report()
    r.summary = vpn
    r.existing = current
    r.wanted = wanted
    r.namesByIP = dns
    r.scope(to: sites, known: known)
    return r
}
func menu(_ r: Report) -> BypassStatus { BypassStatus(report: r, selected: r.selectedNames) }

// Every combination of checks and currently managed sites, including none and all.
for selection in [Set<String>(), [alpha], [beta], both] {
    let targets = Set([a, b].filter { !records[$0.ip]!.isDisjoint(with: selection) })
    for active in [Set<Route>(), [a], [b], [a, b]] {
        var r = scoped(selection, active, targets)
        r.exceptions = Set(active.flatMap { records[$0.ip]! })
        let status = menu(r)
        precondition(r.existing == active && r.bindings(for: active).count == active.count)
        precondition(r.plan.additions == targets.subtracting(active) && r.plan.removals.isEmpty)
        precondition(r.offPlan.removals == targets.intersection(active) && r.offPlan.additions.isEmpty)
        precondition(status.canEnable == !targets.isSubset(of: active))
        precondition(status.canDisable == !targets.isDisjoint(with: active))
        precondition(status.activeCount == active.intersection(targets).count)
        precondition(status.selectedCount == selection.count)
        let expected: BypassStatus.State = selection.isEmpty ? .empty :
            status.activeCount == 0 ? .off : status.activeCount == selection.count ? .active : .partial
        precondition(status.state == expected)
        for enabling in [true, false] {
            let plan = try? r.checkedPlan(enabling: enabling, preview: r)
            precondition((plan != nil) == (enabling ? status.canEnable : status.canDisable))
            let shell = try! script(plan?.steps ?? [])
            for untouched in Set([a, b]).subtracting(targets) {
                precondition(!shell.contains(untouched.ip))
            }
        }
    }
}
let single = scoped([alpha], [a, b], [a])
precondition(single.offPlan.removals == [a])
precondition((try? single.checkedPlan(enabling: false, preview: scoped(both, [a, b], [a, b]))) == nil)
precondition(!BypassStatus(report: single, selected: [beta]).canDisable)
let otherOnly = scoped([alpha], [b], [a])
precondition(otherOnly.plan.additions == [a] && !otherOnly.canRevert)
precondition((try? otherOnly.checkedPlan(enabling: true, preview: single)) == nil)
print("OK · все 16 сочетаний выбора и активных маршрутов, обе команды, меню и повторная проверка")

// An overlapping address may not be edited, adopted or repaired for one site alone.
let sharedDNS: [String: Set<String>] = [a.ip: both, b.ip: [alpha]]
var shared = Report()
shared.summary = vpn
shared.namesByIP = sharedDNS
shared.existing = [a]
shared.wanted = [changed, b]
shared.candidates = [a]
shared.repairs = [Repair(old: a, new: changed)]
shared.scope(to: [alpha], known: records)
precondition(shared.sharedIPs == [a.ip] && shared.sharedWarning != nil)
precondition(shared.bindings(for: [a])[a.ip] == both)
precondition(shared.candidates.isEmpty && shared.repairs.isEmpty)
precondition(shared.plan.additions == [b] && shared.plan.removals.isEmpty)
precondition(!shared.canRevert && menu(shared).state == .review)
let allShared = scoped(both, [a], [a, b], dns: sharedDNS)
precondition(allShared.offPlan.removals == [a] && allShared.plan.additions == [b])
let blocked = scoped([alpha], [], [a], dns: [a.ip: both])
precondition(!blocked.canApply && !blocked.canRevert)
let moved = scoped([alpha], [a, b], [changed])
precondition(moved.plan == replacement && moved.offPlan.removals == [a])
let fresh = Route(ip: "203.0.113.24", gw: a.gw, dev: a.dev)
let newDNS: [String: Set<String>] = [fresh.ip: [alpha], b.ip: [beta]]
let refreshed = scoped([alpha], [a, b], [fresh], dns: newDNS, known: records)
precondition(refreshed.plan == RoutePlan(current: [a], target: [fresh]))
precondition(refreshed.bindings(for: [fresh, b]) == newDNS)
precondition(scoped([beta], [a, b], [b], dns: newDNS, known: records).offPlan.removals == [b])
let orphan = scoped([alpha], [a, b], [fresh], dns: newDNS)
precondition(orphan.plan.removals.isEmpty && !orphan.canRevert)
let noGateway = scoped(both, [a, b], [b], dns: newDNS, known: records)
precondition(noGateway.plan.removals.isEmpty)
var failed = scoped([alpha], [a, b], [], dns: [:], known: records)
failed.failed = true
precondition(!menu(failed).canEnable && menu(failed).canDisable && failed.offPlan.removals == [a])
let wasShared = scoped([alpha], [a], [a], known: [a.ip: both])
precondition(!wasShared.canRevert && wasShared.sharedIPs == [a.ip])
var external = scoped([alpha], [b], [])
external.exceptions = both
external.external = true
precondition(menu(external).state == .external && !menu(external).canDisable)
external.failed = true
precondition(menu(external).state == .review && !menu(external).canEnable)
var stale = single
stale.staleSites = [alpha]
stale.repairs = [Repair(old: a, new: changed)]
precondition(menu(stale).state == .review && !menu(stale).canEnable && menu(stale).canDisable)
let v6 = Route(ip: "2001:db8::12", gw: "fe80::1%en0", dev: "en0")
precondition(normalizedIP("2001:0DB8:0000:0::12") == v6.ip)
let mixed = scoped([alpha], [a, b, v6], [a, v6], dns: [a.ip: [alpha], b.ip: [beta], v6.ip: both])
precondition(mixed.offPlan.removals == [a] && mixed.sharedIPs == [v6.ip])
print("OK · общие IPv4 и IPv6, смена IP и шлюза, DNS, внешние и неизвестные маршруты")

precondition(CheckFrequency.allCases.map(\.rawValue) == [10, 30, 60])
for topic in Feedback.allCases {
    let parts = URLComponents(url: topic.draft(version: "1.0.0")!, resolvingAgainstBaseURL: false)!
    precondition(parts.scheme == "mailto" && parts.path == Feedback.address)
    precondition(parts.queryItems?.count == 1 && parts.queryItems?.first?.name == "subject")
    precondition(parts.queryItems?.first?.value?.contains("WiFiRoute 1.0.0") == true)
}
print("OK · настройки и черновики писем")

// Diagnostics are plain strings. Do not pass them to a shell, including in tests.
var diagnostics = Report()
diagnostics.summary = vpn
diagnostics.lines = ["Wi-Fi · en0    IPv4 · 192.0.2.1", "two.example.org · unrelated"]
diagnostics.namesByIP = [a.ip: both, b.ip: [beta], v6.ip: [alpha], "1.1.1.1\nexit": [alpha]]
diagnostics.status = [alpha: "VPN", beta: "Wi-Fi"]
diagnostics.siteLines = [alpha: ["one.example.org   192.0.2.11 · через utun5"], beta: ["two.example.org"]]
diagnostics.unavailableIPv6 = [alpha]
diagnostics.scope(to: [alpha], known: [:])
let commands = diagnostics.diagnosticCommands(for: [alpha])!
precondition(commands == [
    "/usr/sbin/scutil --nc list", "/usr/sbin/scutil --nwi",
    "/usr/bin/dscacheutil -q host -a name 'one.example.org'",
    "/sbin/route -n get -inet '192.0.2.11'", "/sbin/route -n get -inet6 '2001:db8::12'",
].joined(separator: "; "))
precondition(commands.rangeOfCharacter(from: .newlines) == nil)
precondition(diagnostics.diagnosticCommands(for: []) == nil)
for unsafe in ["host.test; exit", "x.test'\nexit", "$(hostname).test", "x.test\u{0}", "--help", "https://x.test/"] {
    precondition(diagnostics.diagnosticCommands(for: [alpha, unsafe]) == nil)
}
let multi = diagnostics.diagnosticCommands(for: both)!
precondition(multi.contains(beta) && multi.contains(b.ip))
precondition(multi.components(separatedBy: a.ip).count == 2)
let literal = Report().diagnosticCommands(for: [a.ip, "2001:0DB8::12"])!
precondition(!literal.contains("dscacheutil") && literal.contains(a.ip) && literal.contains(v6.ip))
let unresolved = Report().diagnosticCommands(for: [alpha])!
precondition(unresolved.contains(alpha) && !unresolved.contains("route -n get"))
let instant = Date(timeIntervalSince1970: 1700000000)
let diagnosticText = diagnostics.diagnosticReport(version: "1.2.3", checkedAt: instant, error: "Ошибка проверки")
for value in ["WiFiRoute 1.2.3", instant.formatted(date: .numeric, time: .standard), "Ошибка проверки",
              alpha, "en0", "utun5", "IPv6 недоступен", "Общий IP", "Через VPN"] {
    precondition(diagnosticText.contains(value))
}
precondition(!diagnosticText.contains(beta) && !diagnosticText.contains(b.ip) && !diagnosticText.contains("/sbin/"))
precondition(Report().diagnosticReport(version: "1", checkedAt: instant, error: "Нет сети").contains("Нет сети"))
print("OK · текст диагностики и отчёт, IPv4/IPv6, общий IP, DNS, фильтрация выбора и небезопасного ввода")

// Check every full-row transition in both resizing directions, including fractional pixels.
let listSizes = (0...1000).map { CGFloat($0) / 2 }
for available in listSizes + listSizes.reversed() {
    let height = SiteListSize.height(fitting: available)
    precondition((4...8).contains(Int(height / SiteListSize.row)))
    precondition(height.truncatingRemainder(dividingBy: SiteListSize.row) == 0)
    if available >= SiteListSize.minimum { precondition(height <= available) }
    if available >= SiteListSize.maximum { precondition(height == SiteListSize.maximum) }
}
for rows in 4...8 {
    let threshold = CGFloat(rows) * SiteListSize.row
    precondition(SiteListSize.height(fitting: threshold) == threshold)
    precondition(SiteListSize.height(fitting: threshold - 0.5) == CGFloat(max(4, rows - 1)) * SiteListSize.row)
}
print("OK · список от четырёх до восьми полных строк при уменьшении и увеличении окна")
try await testSupportLog()
try await testHealth()
try await testWake()
try testServiceWarnings()
try testRecovery()
try testArchive()
testChanges()
testGroups()
testWeb()
testGuide()
testRouteWatch()
await testUpdates()
