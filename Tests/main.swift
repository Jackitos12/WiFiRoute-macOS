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
var report = Report()
report.wanted = [b]
precondition(report.canApply)
report.failed = true
precondition(!report.canApply)
print("OK · маршруты, VPN, DNS и ввод адресов")

// The menu and main window must agree without changing the Mac's routing table.
let site: Set<String> = ["example.org"]
var menuReport = Report()
menuReport.summary = vpn
func menu(_ selected: Set<String> = site) -> BypassStatus {
    BypassStatus(report: menuReport, selected: selected, owned: menuReport.existing)
}
precondition(menu([]).state == .empty && !menu([]).canEnable && !menu([]).canDisable)
menuReport.wanted = [a]
precondition(menu().state == .off && menu().canEnable && !menu().canDisable)
menuReport.existing = [a]
menuReport.exceptions = site
precondition(menu().state == .active && !menu().canEnable && menu().canDisable)
precondition(menu().activeCount == 1 && menu().selectedCount == 1)
precondition(menu(["example.org", "example.net"]).state == .partial)
menuReport.staleSites = site
menuReport.repairs.insert(Repair(old: a, new: changed))
precondition(menu().state == .review && !menu().canEnable && menu().canDisable)
menuReport = Report()
menuReport.summary = vpn
menuReport.exceptions = site
menuReport.external = true
precondition(menu().state == .external && !menu().canDisable)
menuReport.failed = true
precondition(menu().state == .review && !menu().canEnable)
print("OK · меню WiFiRoute, включение, отключение, внешние маршруты и смена сети")

precondition(CheckFrequency.allCases.map(\.rawValue) == [10, 30, 60])
for topic in Feedback.allCases {
    let parts = URLComponents(url: topic.draft(version: "1.0.0")!, resolvingAgainstBaseURL: false)!
    precondition(parts.scheme == "mailto" && parts.path == Feedback.address)
    precondition(parts.queryItems?.count == 1 && parts.queryItems?.first?.name == "subject")
    precondition(parts.queryItems?.first?.value?.contains("WiFiRoute 1.0.0") == true)
}
print("OK · настройки и черновики писем")
