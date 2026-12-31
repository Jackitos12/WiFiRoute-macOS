import Foundation

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}
func run(_ path: String, _ args: [String], input: String? = nil) throws -> String {
    let p = Process()
    let out = Pipe()
    let stdin = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = out
    p.standardError = out
    if input != nil { p.standardInput = stdin }
    try p.run()
    if let input {
        try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try stdin.fileHandleForWriting.close()
    }
    let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure(s.isEmpty ? "Ошибка запуска \(path)" : s) }
    return s
}
func family(_ s: String) -> String? {
    guard !s.utf8.contains(0) else { return nil }
    var a = in_addr()
    var b = in6_addr()
    if inet_pton(AF_INET, s, &a) == 1 { return "inet" }
    if inet_pton(AF_INET6, s, &b) == 1 { return "inet6" }
    return nil
}
func valid(_ s: String) -> Bool {
    if family(s) != nil { return true }
    return s.count <= 253 && s.contains(".") && s.contains(where: { $0.isLetter })
        && s.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            $0.count <= 63 && $0.wholeMatch(of: /[a-z0-9]([a-z0-9-]*[a-z0-9])?/) != nil
        }
}
// Match alternative spellings of the same IPv6 address, including literal input.
func normalizedIP(_ text: String) -> String {
    var address = in6_addr()
    guard inet_pton(AF_INET6, text, &address) == 1 else { return text }
    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return text }
    return String(cString: buffer)
}

func resolve(_ name: String) throws -> [String] {
    guard valid(name) else { throw Failure("Неверный адрес") }
    if family(name) == nil {
        let raw = try run("/usr/bin/dscacheutil", ["-q", "host", "-a", "name", name])
        let answers = raw.components(separatedBy: "\n").compactMap { line -> String? in
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, ["ip_address:", "ipv6_address:"].contains(String(parts[0])),
                family(String(parts[1])) != nil
            else { return nil }
            return String(parts[1])
        }
        if !answers.isEmpty { return Set(answers.map(normalizedIP)).sorted() }
    }
    var hints = addrinfo()
    var head: UnsafeMutablePointer<addrinfo>?
    hints.ai_socktype = SOCK_STREAM
    let err = getaddrinfo(name, nil, &hints, &head)
    guard err == 0, let head else { throw Failure(String(cString: gai_strerror(err))) }
    defer { freeaddrinfo(head) }
    var ips = Set<String>()
    var node: UnsafeMutablePointer<addrinfo>? = head
    while let item = node?.pointee {
        var buf = [CChar](repeating: 0, count: 1025)
        if getnameinfo(item.ai_addr, item.ai_addrlen, &buf, 1025, nil, 0, NI_NUMERICHOST) == 0 {
            let ip = String(cString: buf)
            if family(ip) != nil { ips.insert(normalizedIP(ip)) }
        }
        node = item.ai_next
    }
    guard !ips.isEmpty else { throw Failure("Нет IP") }
    return ips.sorted()
}
struct Route: Codable, Hashable {
    let ip, gw, dev: String
    var safe: Bool {
        guard dev.wholeMatch(of: /en[0-9]+/) != nil, let f = family(ip) else { return false }
        let g = gw.components(separatedBy: "%")[0]
        return family(g) == f && (gw == g || (f == "inet6" && gw == g + "%" + dev)) && ip != g
            && ip != "0.0.0.0" && ip != "::" && !ip.hasPrefix("127.") && ip != "::1"
    }
}
struct Table {
    var defaults = [String: Route]()
    var hosts = Set<Route>()
    var blocked = Set<String>()
    init(_ raw: String, _ dev: String) {
        for line in raw.components(separatedBy: "\n") {
            let c = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard c.count >= 4 else { continue }
            let r = Route(ip: c[0], gw: c[1], dev: c[3])
            let flags = c[2]
            if r.ip == "default", r.dev == dev, flags.contains("U"), flags.contains("G"),
                let f = family(String(r.gw.prefix { $0 != "%" }))
            {
                defaults[f] = r
            }
            if flags.contains("H"), !flags.contains("I"), !flags.contains("W") {
                blocked.insert(r.ip)
                if flags.contains("U"), flags.contains("G"), flags.contains("S"), !flags.contains("R"),
                    !flags.contains("B"), r.safe
                {
                    hosts.insert(r)
                }
            }
        }
    }
}
struct Lookup {
    let fields: [String: String]
    private(set) var sourceIPv4: String?

    // A static host route can keep the old IFA after DHCP renews on the same gateway.
    // Only interpret a numeric final IFA in the kernel's verbose reply.
    init(_ raw: String) {
        var result = [String: String]()
        var nextIsAddressList = false
        for line in raw.split(separator: "\n") {
            if nextIsAddressList, let last = line.split(whereSeparator: \.isWhitespace).last,
               family(String(last)) == "inet" { sourceIPv4 = String(last) }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            nextIsAddressList = trimmed.hasPrefix("sockaddrs: <DST,") && trimmed.hasSuffix(",IFA>")
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2 {
                result[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(
                    in: .whitespaces)
            }
        }
        fields = result
    }
    static func assignedIPv4(on dev: String) -> Set<String>? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var addresses = Set<String>()
        var node: UnsafeMutablePointer<ifaddrs>? = first
        while let item = node?.pointee {
            node = item.ifa_next
            guard String(cString: item.ifa_name) == dev, let address = item.ifa_addr,
                  address.pointee.sa_family == AF_INET else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            addresses.insert(String(cString: host))
        }
        return addresses
    }

    func direct(_ dev: String) -> Bool {
        let flags = fields["flags"] ?? ""
        return fields["interface"] == dev && flags.contains("UP") && !flags.contains("REJECT")
            && !flags.contains("BLACKHOLE")
    }
}
struct NetworkSummary {
    var vpn = "Нет данных", wifi = "Нет данных", traffic = "Нет данных"
    var verified = Set<String>()
    var noIPv6 = false
    var ready = false
    static func tunnel(_ id: String) -> Bool {
        ["utun", "ppp", "ipsec", "tun"].contains(where: { id.hasPrefix($0) })
    }
    func label(_ id: String) -> String {
        if verified.contains(id) { return "VPN" }
        if Self.tunnel(id) { return "Туннель" }
        return id
    }
    init() {}
    init(services: String?, nwi: String?, dev: String, gateway: Bool, paths: [String]) {
        noIPv6 = nwi?.contains("No IPv6 states found") == true
        var current = ""
        for line in (nwi ?? "").components(separatedBy: "\n") {
            if line.contains(": flags"), let id = line.split(whereSeparator: { $0.isWhitespace }).first {
                current = String(id)
            }
            if line.contains("VPN server"), Self.tunnel(current) { verified.insert(current) }
        }
        let connected =
            services?.components(separatedBy: "\n").contains {
                $0.contains("(Connected)")
                    && ($0.contains(" VPN ") || $0.contains(" PPP ") || $0.contains(" IPSec "))
            } ?? false
        let tunnels = Set(paths.filter(Self.tunnel))

        if connected || !verified.isEmpty {
            vpn = "Подключён"
        } else if !tunnels.isEmpty {
            vpn = "Не подтверждён"
        } else if services != nil {
            vpn = "Не подключён"
        }
        if dev != "—" { wifi = gateway ? "Подключён" : "Нет шлюза" }
        if paths.count == 2 {
            let labels = Set(paths.map { $0 == dev ? "Wi-Fi" : label($0) })
            if labels.count == 1, let label = labels.first {
                traffic = label == "Туннель" ? "Через туннель" : "Через " + label
            } else {
                traffic = "Смешанный"
            }
        }
        ready = true
    }
    static func read(_ dev: String, _ gateway: Bool) -> NetworkSummary {
        // Только запросы к локальной таблице маршрутов в двух половинах IPv4.
        let paths = ["1.1.1.1", "208.67.222.222"].compactMap { ip -> String? in
            let lookup = Lookup((try? run("/sbin/route", ["-n", "get", "-inet", ip])) ?? "")
            guard let id = lookup.fields["interface"], lookup.direct(id) else { return nil }
            return id
        }
        return NetworkSummary(
            services: try? run("/usr/sbin/scutil", ["--nc", "list"]),
            nwi: try? run("/usr/sbin/scutil", ["--nwi"]), dev: dev, gateway: gateway, paths: paths)
    }
}
struct Repair: Codable, Hashable {
    let old: Route, new: Route
    var description: String { "\(old.ip) · \(old.gw) → \(new.gw)" }
    func command(index: Int) throws -> String {
        guard old.safe, new.safe, old.ip == new.ip, old.dev == new.dev, old != new, let f = family(old.ip)
        else { throw Failure("Неверные параметры маршрута") }
        return """
            if /usr/sbin/netstat -rnW -f \(f) | /usr/bin/awk -v a=\(old.ip) -v o=\(old.gw) -v g=\(new.gw) -v d=\(new.dev) '$1==a && $2==o && $4==d && $3~/G/ && $3~/H/ && $3~/S/ && $3~/U/ && $3!~/[IWRB]/ {old=1} $1=="default" && $2==g && $4==d && $3~/U/ && $3~/G/ {gw=1} END {exit !(old && gw)}' && /sbin/route -n change -\(f) -host \(new.ip) \(new.gw) 2>&1; then
              echo FIX\(index)
            else
              echo STOPFIX\(index)
              exit 0
            fi

            """
    }
    func verify() throws {
        guard let f = family(new.ip) else { throw Failure("Неверный IP") }
        let lookup = Lookup(try run("/sbin/route", ["-n", "get", "-" + f, new.ip]))
        guard lookup.direct(new.dev), lookup.fields["gateway"] == new.gw else {
            throw Failure("Новый шлюз не подтверждён")
        }
    }
}
// A plan is a snapshot. Never apply an unseen change after DNS or Wi-Fi changes.
struct RoutePlan: Codable, Equatable {
    let additions: Set<Route>
    let removals: Set<Route>
    init(current: Set<Route>, target: Set<Route>) {
        additions = target.subtracting(current)
        removals = current.subtracting(target)
    }
    var steps: [(Route, Bool)] {
        // Only an interface replacement needs the old IP removed first.
        let reused = Set(additions.map(\.ip))
        let replacements = removals.filter { reused.contains($0.ip) }
        return additions.filter { route in !replacements.contains { $0.ip == route.ip } }.map { ($0, true) }
            + replacements.flatMap { old in
                [(old, false)] + additions.filter { $0.ip == old.ip }.map { ($0, true) }
            }
            + removals.subtracting(replacements).map { ($0, false) }
    }
    var summary: String {
        "Добавить маршрутов: " + String(additions.count) + "  ·  Снять: " + String(removals.count)
    }
}

struct Report {
    // Keep the full routing table for status and ownership. Only eligible routes enter the two plans.
    var namesByIP = [String: Set<String>]()
    private(set) var selectedNames = Set<String>()
    private(set) var selectedRoutes = Set<Route>()
    private(set) var sharedIPs = Set<String>()
    private(set) var associations = [String: Set<String>]()
    private var retained = Set<Route>()
    var plan: RoutePlan { RoutePlan(current: selectedRoutes, target: wanted.union(retained)) }
    var offPlan: RoutePlan { RoutePlan(current: selectedRoutes, target: []) }

    func bindings(for routes: Set<Route>) -> [String: Set<String>] {
        var result = [String: Set<String>]()
        for route in routes {
            if let sites = associations[route.ip], !sites.isEmpty {
                result[route.ip] = sites
            }
        }
        return result
    }

    mutating func scope(to selected: Set<String>, known: [String: Set<String>]) {
        selectedNames = selected
        associations = namesByIP
        for route in existing {
            // Legacy installations have only a list of routes. Never guess an unknown owner.
            if let previous = known[route.ip], !previous.isEmpty {
                associations[route.ip, default: []].formUnion(previous)
            }
        }
        var eligible = Set<String>()
        for (ip, sites) in associations where !sites.isDisjoint(with: selected) {
            if sites.isSubset(of: selected) {
                eligible.insert(ip)
            } else {
                sharedIPs.insert(ip)
                lines.append("Без изменений · общий IP \(ip) · \(sites.sorted().joined(separator: ", "))")
            }
        }
        selectedRoutes = existing.filter { eligible.contains($0.ip) }
        wanted = wanted.filter { eligible.contains($0.ip) }
        candidates = candidates.filter { eligible.contains($0.ip) }
        repairs = repairs.filter { eligible.contains($0.old.ip) && $0.old.ip == $0.new.ip }

        // A DNS change may retire an old address, but only when a replacement is ready
        // for every affected site. A missing gateway or a DNS failure is not a reset.
        let targets = Set(wanted.map(\.ip))
        let covered = Set(targets.flatMap { namesByIP[$0] ?? [] })
        for route in selectedRoutes where !targets.contains(route.ip) {
            let owners = associations[route.ip] ?? []
            if namesByIP[route.ip] != nil || !owners.isSubset(of: covered) {
                retained.insert(route)
            } else {
                lines.append("Прежний IP отмеченного сайта · \(route.ip) → \(route.gw)")
            }
        }
        for route in existing where associations[route.ip] == nil {
            lines.append("Без изменений · \(route.ip) · сайт не определён")
        }
    }

    var canRevert: Bool { !selectedRoutes.isEmpty }
    var sharedWarning: String? {
        guard !sharedIPs.isEmpty else { return nil }
        return "Общий IP пропущен. Отметьте все сайты с этим IP. Подробности в сведениях о маршрутах."
    }

    func checkedPlan(enabling: Bool, preview: Report) throws -> RoutePlan {
        let next = enabling ? plan : offPlan
        guard !selectedNames.isEmpty, selectedNames == preview.selectedNames,
            next == (enabling ? preview.plan : preview.offPlan)
        else { throw Failure("Выбор, сеть или IP изменились. Проверьте список и повторите действие.") }
        if enabling && failed { throw Failure("Проверьте отмеченные сайты с ошибкой DNS.") }
        if enabling && !repairs.isEmpty { throw Failure("Сначала обновите шлюз.") }
        guard (enabling ? canApply : canRevert) else {
            throw Failure(sharedWarning ?? "Для отмеченных сайтов нет доступных изменений.")
        }
        return next
    }

    var staleSites = Set<String>()
    var staleSources = Set<String>()
    var interfaceIPv4: Set<String>?
    var repairs = Set<Repair>()
    var gateways = [String: Route]()
    var confirmedIPs = Set<String>()
    var unavailableIPs = Set<String>()
    var dnsFailures = Set<String>()
    var directDefaults = Set<Route>()

    var summary = NetworkSummary()
    var exceptions = Set<String>()
    var unavailableIPv6 = Set<String>()
    var partial = Set<String>()
    var wifiSites = Set<String>()
    var status = [String: String]()
    var canApply: Bool {
        !selectedNames.isEmpty && repairs.isEmpty && !failed && !wanted.isEmpty
            && (!plan.additions.isEmpty || !plan.removals.isEmpty)
    }
    var lines = [String]()
    var siteLines = [String: [String]]()
    var wanted = Set<Route>(), existing = Set<Route>(), candidates = Set<Route>()
    var failed = false, external = false
}

// Generate text only. Use validated hostnames and numeric addresses from the last
// check, never URLs, error strings or rendered report lines as shell arguments.
extension Report {
    func diagnosticCommands(for sites: Set<String>) -> String? {
        guard !sites.isEmpty, sites.allSatisfy(valid) else { return nil }
        var commands = ["/usr/sbin/scutil --nc list", "/usr/sbin/scutil --nwi"]
        var addresses = Set<String>()
        for site in sites.sorted() {
            if family(site) != nil {
                addresses.insert(normalizedIP(site))
            } else {
                commands.append("/usr/bin/dscacheutil -q host -a name '\(site)'")
            }
        }
        for (ip, names) in namesByIP where !sites.isDisjoint(with: names) && family(ip) != nil {
            addresses.insert(normalizedIP(ip))
        }
        for ip in addresses.sorted() {
            guard let f = family(ip) else { continue }
            commands.append("/sbin/route -n get -\(f) '\(ip)'")
        }
        // A single line without a final return lets the user review it before Enter.
        return commands.joined(separator: "; ")
    }

    func diagnosticReport(
        version: String, checkedAt: Date, error: String
    ) -> String {
        let time = checkedAt.formatted(date: .numeric, time: .standard)
        var text = [
            "WiFiRoute \(version) · \(time)",
            "VPN · \(summary.vpn)    Wi-Fi · \(summary.wifi)    Трафик IPv4 · \(summary.traffic)",
        ]
        if let network = lines.first { text.append(network) }
        if !error.isEmpty { text.append("Ошибка · " + error) }
        if summary.ready && selectedNames.isEmpty {
            text.append("Нет отмеченных сайтов")
        }
        for name in selectedNames.sorted() {
            text.append("\n\(name) · \(status[name] ?? "Нет данных")")
            if unavailableIPv6.contains(name) { text.append("IPv6 недоступен в этой сети") }
            text.append(contentsOf: siteLines[name] ?? [])
        }
        for ip in sharedIPs.sorted() {
            text.append("Общий IP \(ip) · без изменений")
        }
        return text.joined(separator: "\n")
    }
}

func inspect(_ names: [String], _ owned: Set<Route>, others: [String] = [],
             known: [String: Set<String>] = [:]) throws -> Report {
    let ports = try run("/usr/sbin/networksetup", ["-listallhardwareports"]).components(separatedBy: "\n")
    let dev =
        ports.indices.first { ports[$0].hasSuffix(": Wi-Fi") && $0 + 1 < ports.count }
        .flatMap { ports[$0 + 1].split(separator: " ").last.map(String.init) } ?? "—"
    let raw =
        try run("/usr/sbin/netstat", ["-rnW", "-f", "inet"]) + "\n"
        + run("/usr/sbin/netstat", ["-rnW", "-f", "inet6"])
    guard raw.contains("Internet:"), raw.contains("Internet6:") else {
        throw Failure("Не удалось прочитать таблицы маршрутов")
    }
    let t = Table(raw, dev)
    return evaluate(names, owned, others: others, known: known, table: t, dev: dev,
                    summary: .read(dev, !t.defaults.isEmpty), interfaceIPv4: Lookup.assignedIPv4(on: dev),
                    resolver: resolve) { f, ip in
        let flags = f == "inet" ? "-nv" : "-n"
        return Lookup((try? run("/sbin/route", [flags, "get", "-" + f, ip])) ?? "")
    }
}

// Keep the same decision logic for live inspections and synthetic network transitions.
func evaluate(_ names: [String], _ owned: Set<Route>, others: [String], known: [String: Set<String>],
              table t: Table, dev: String, summary: NetworkSummary, interfaceIPv4: Set<String>? = nil,
              resolver: (String) throws -> [String],
              lookup: (String, String) -> Lookup) -> Report {
    var a = Report()
    a.gateways = t.defaults
    a.interfaceIPv4 = interfaceIPv4
    a.existing = owned.intersection(t.hosts)
    a.lines = [
        "Wi-Fi · \(dev)    IPv4 · \(t.defaults["inet"]?.gw ?? "нет шлюза")    IPv6 · \(t.defaults["inet6"]?.gw ?? "нет шлюза")"
    ]
    a.summary = summary
    var cache = [String: Lookup]()
    for name in names + others {
        let selected = names.contains(name)
        let start = a.lines.count
        defer {
            if selected { a.siteLines[name] = Array(a.lines.dropFirst(start)) }
        }
        do {
            let ips = try resolver(name)
            for ip in ips { a.namesByIP[ip, default: []].insert(name) }
            var active = 0
            var unavailable = 0
            var unknown = 0
            var routed = 0
            var explicit = false
            for ip in ips {
                guard let f = family(ip) else { throw Failure("Некорректный IP") }
                if cache[ip] == nil {
                    cache[ip] = lookup(f, ip)
                }
                guard let path = cache[ip] else { throw Failure("Маршрут не определён") }
                let iface = path.fields["interface"]
                let direct = path.direct(dev)
                if let id = iface, path.direct(id), a.summary.verified.contains(id) { routed += 1 }
                let managed = a.existing.first { $0.ip == ip }
                let g = t.defaults[f]
                let r = Route(ip: ip, gw: g?.gw ?? "", dev: dev)
                if f == "inet6", iface == nil, g == nil, managed == nil, a.summary.noIPv6 {
                    unavailable += 1
                    a.unavailableIPv6.insert(name)
                    a.unavailableIPs.insert(ip)
                }
                let prior = t.hosts.first { $0.ip == ip && $0.dev == dev && $0.gw != r.gw }
                if let old = prior ?? managed, old != r {
                    a.staleSites.insert(name)
                    let replacement = r.safe ? r.gw : "нет шлюза Wi-Fi"
                    a.lines.append("\(name)   \(ip) · устаревший шлюз \(old.gw) → \(replacement)")
                    if selected && r.safe && old.dev == dev {
                        a.repairs.insert(Repair(old: old, new: r))
                    } else if selected && r.safe {
                        a.wanted.insert(r)
                    } else if selected && managed != nil {
                        a.wanted.insert(old)
                    }
                    continue
                }
                let stale =
                    direct && g != nil && path.fields["gateway"] != nil && path.fields["gateway"] != r.gw
                    && path.fields["flags"]?.contains("GATEWAY") == true
                if stale { a.staleSites.insert(name) }
                var state = iface.map { "через " + $0 } ?? "маршрут не определён"
                if direct && !stale && f == "inet", t.hosts.contains(r),
                   let source = path.sourceIPv4, let interfaceIPv4, !interfaceIPv4.contains(source) {
                    // Preserve ownership and both action scopes. A failed source check
                    // does not authorize replacing, adopting or removing this route.
                    a.staleSources.insert(name)
                    if selected && managed == r { a.wanted.insert(r) }
                    a.lines.append("\(name)   \(ip) · прежний IP Wi-Fi · \(source) → \(interfaceIPv4.sorted().joined(separator: ", "))")
                    continue
                }
                if direct && !stale && g != nil {
                    active += 1
                    if managed != nil || t.hosts.contains(r) {
                        explicit = true
                        a.confirmedIPs.insert(ip)
                    } else if selected, r.safe, !t.blocked.contains(ip), path.fields["gateway"] == r.gw,
                              path.fields["flags"]?.contains("HOST") == false {
                        // Wi-Fi may be the default before the VPN reconnects after a reboot.
                        a.directDefaults.insert(r)
                    }
                    if managed != nil {
                        state = "Wi-Fi · под управлением"
                        if selected { a.wanted.insert(r) }
                    } else {
                        state =
                            "Wi-Fi · "
                            + (path.fields["flags"]?.contains("HOST") == true
                                ? "внешний маршрут" : "уже используется")
                        if selected {
                            a.external = true
                            if t.hosts.contains(r) { a.candidates.insert(r) }
                        }
                    }
                } else {
                    if iface == nil || stale { unknown += 1 }
                    if g == nil {
                        state += " · нет шлюза Wi-Fi"
                    } else if t.hosts.contains(r) || (t.blocked.contains(ip) && managed == nil) {
                        state += " · конфликт маршрутов"
                        if selected && managed == r { a.wanted.insert(r) }
                    } else if selected && r.safe {
                        a.wanted.insert(r)
                        state += stale ? " · обновить шлюз" : " · можно применить"
                    }
                }
                a.lines.append("\(name)   \(ip)   ·   \(state)")
            }
            if a.staleSources.contains(name) {
                a.status[name] = "У маршрута прежний IP Wi-Fi"
                continue
            }
            if a.staleSites.contains(name) {
                a.status[name] = "Устаревший шлюз"
                continue
            }
            if explicit { a.exceptions.insert(name) }
            if active > 0 { a.wifiSites.insert(name) }
            let confirmed = ips.filter(a.confirmedIPs.contains).count
            if explicit && confirmed < active && active + unavailable == ips.count {
                a.partial.insert(name)
                a.status[name] = "Wi-Fi · исключение для \(confirmed) из \(active) IP"
            } else if active > 0 && active + unavailable == ips.count {
                a.status[name] = explicit ? "Wi-Fi — обход работает" : "Wi-Fi · без исключения"
            } else if active > 0 {
                a.partial.insert(name)
                a.status[name] = "Wi-Fi · \(active) из \(ips.count) IP"
            } else if routed > 0 {
                a.status[name] = routed == ips.count ? "VPN" : "VPN · \(routed) из \(ips.count) IP"
            } else {
                a.status[name] = unknown > 0 ? "Не подтверждено" : "Другой маршрут"
            }
        } catch {
            a.dnsFailures.insert(name)
            if selected { a.failed = true }
            a.status[name] = "Ошибка DNS"
            a.lines.append("\(name) · DNS · \(error.localizedDescription)")
        }
    }
    a.scope(to: Set(names), known: known)
    return a
}
func script(_ steps: [(Route, Bool)], repairs: [Repair] = []) throws -> String {
    var s = "export LC_ALL=C\n"
    for (i, fix) in repairs.enumerated() { s += try fix.command(index: i) }
    for (i, step) in steps.enumerated() {
        let (r, add) = step
        guard r.safe, let f = family(r.ip) else { throw Failure("Некорректный маршрут") }
        let check =
            add
            ? #"$1=="default" && $2==g && $4==d && $3~/U/ && $3~/G/ {ok=1} $1==a && $3~/H/ && $3!~/[IW]/ {busy=1} END {exit !(ok && !busy)}"#
            : #"$1==a && $2==g && $4==d && $3~/G/ && $3~/H/ && $3~/S/ && $3!~/[IW]/ {ok=1} END {exit !ok}"#
        s += """
            if /usr/sbin/netstat -rnW -f \(f) | /usr/bin/awk -v a=\(r.ip) -v g=\(r.gw) -v d=\(r.dev) '\(check)' && /sbin/route -n \(add ? "add" : "delete") -\(f) -host \(r.ip) \(r.gw) 2>&1; then
              echo OK\(i)
            else
              echo STOP\(i)
              exit 0
            fi

            """
    }
    return s
}
func apply(_ steps: [(Route, Bool)], _ owned: inout Set<Route>, repairs: Set<Repair> = []) throws {
    if steps.isEmpty && repairs.isEmpty { return }
    let fixes = repairs.sorted { $0.old.ip < $1.old.ip }
    let shell = try script(steps, repairs: fixes)
    let code =
        "do shell script \""
        + shell.replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
        + "\" with administrator privileges"
    let result = try run("/usr/bin/osascript", ["-"], input: code)
    try recordChanges(result, fixes: fixes, steps: steps, owned: &owned)
    for fix in fixes { try fix.verify() }
}

func recordChanges(_ result: String, fixes: [Repair], steps: [(Route, Bool)], owned: inout Set<Route>) throws {
    let marks = result.split(whereSeparator: { $0.isNewline })
    for (i, fix) in fixes.enumerated() {
        guard marks.contains(Substring("FIX\(i)")) else {
            throw Failure("Не удалось обновить шлюз для \(fix.old.ip). Проверьте сеть. " + result)
        }
        owned.remove(fix.old)
        owned.insert(fix.new)
    }
    for (i, item) in steps.enumerated() {
        guard marks.contains(Substring("OK\(i)")) else {
            throw Failure("Остановлено на \(item.0.ip). Проверьте сеть. " + result)
        }
        if item.1 { owned.insert(item.0) } else { owned.remove(item.0) }
    }
}

func routeHost(_ input: String) -> String {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    else { return "" }
    if family(value) != nil { return value.lowercased() }
    let lower = value.lowercased()
    let url = lower.hasPrefix("https://") || lower.hasPrefix("http://") ? value : "https://" + value
    guard !value.contains("\\"), let parsed = URLComponents(string: url),
        parsed.user == nil, parsed.password == nil,
        parsed.port.map({ (1...65535).contains($0) }) ?? true,
        var host = parsed.url?.host()?.lowercased()
    else { return "" }
    if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    if host.hasSuffix(".") { host.removeLast() }
    return valid(host) ? host : ""
}

// The status reflects the routing table, not just the saved checkboxes.
struct BypassStatus {
    enum State { case unknown, empty, off, active, partial, external, review }
    let state: State
    let canEnable: Bool
    let canDisable: Bool
    let activeCount: Int
    let selectedCount: Int

    init(report: Report, selected: Set<String>) {
        selectedCount = selected.count
        activeCount = report.exceptions.intersection(selected).count
        let ready = report.summary.ready && !selected.isEmpty && selected == report.selectedNames
        canDisable = ready && report.canRevert
        canEnable = ready && report.canApply
        if selected.isEmpty {
            state = .empty
        } else if !ready {
            state = .unknown
        } else if report.failed || !report.repairs.isEmpty || !report.sharedIPs.isEmpty
                    || !report.staleSites.isDisjoint(with: selected) || !report.staleSources.isDisjoint(with: selected) {
            state = .review
        } else if activeCount == 0 {
            state = report.selectedRoutes.isEmpty ? .off : .review
        } else if activeCount != selectedCount || !report.partial.isDisjoint(with: selected) {
            state = .partial
        } else if report.selectedRoutes.isEmpty {
            state = .external
        } else {
            state = .active
        }
    }

    var title: String {
        switch state {
        case .unknown: return "Нет данных о сети"
        case .empty: return "Сайты не выбраны"
        case .off: return "Обход выключен"
        case .active: return "Обход включён"
        case .partial: return "Частичный обход"
        case .external: return "Внешние маршруты"
        case .review: return "Проверьте маршруты"
        }
    }
}

enum CheckFrequency: Int, CaseIterable {
    case ten = 10
    case thirty = 30
    case minute = 60
    var title: String {
        switch self {
        case .ten: return "Каждые 10 секунд"
        case .thirty: return "Каждые 30 секунд"
        case .minute: return "Раз в минуту"
        }
    }
}

enum Feedback: String, CaseIterable {
    case issue = "Сообщить об ошибке"
    case suggestion = "Предложить улучшение"

    static let address = "jackito@ya.ru"

    // Only the topic and version go into the draft, never the network report.
    func draft(version: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = Self.address
        let topic = self == .issue ? "Ошибка" : "Предложение"
        parts.queryItems = [URLQueryItem(name: "subject", value: "WiFiRoute \(version) — \(topic)")]
        return parts.url
    }
}
