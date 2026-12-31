import Foundation
import Network
import Security

@MainActor func testHealth() async throws {
    let suite = "test.WiFiRoute.health.\(UUID().uuidString)"
    let memory = UserDefaults(suiteName: suite)!
    defer { memory.removePersistentDomain(forName: suite) }
    let one = "one.example.org", two = "two.example.org", mail = "mx.smtp.example.org"
    let names = [one, two, mail]
    let a = Route(ip: "8.8.8.8", gw: "192.0.2.1", dev: "en0")
    let b = Route(ip: "9.9.9.9", gw: a.gw, dev: a.dev)
    let meta = NetworkSummary(services: nil, nwi: "No IPv6 states found", dev: "en0",
                              gateway: true, paths: ["utun5","utun5"])
    func fixture(_ selected: Set<String>, owned: Set<Route> = [a, b]) -> Report {
        let rows = "default \(a.gw) UGScIg en0\n\(a.ip) \(a.gw) UGHS en0\n\(b.ip) \(b.gw) UGHS en0"
        return evaluate(selected.sorted(), owned, others: names.filter { !selected.contains($0) },
                        known: [a.ip: [one], b.ip: [mail]], table: Table(rows,"en0"), dev: "en0",
                        summary: meta, resolver: { [$0 == mail ? b.ip : a.ip] },
                        lookup: { _,_ in Lookup("interface: en0\ngateway: \(a.gw)\nflags: <UP,GATEWAY,HOST,STATIC>") })
    }
    let all = Set(names)
    let report = fixture([mail])
    let initial = RouteWatch(saved: nil, names: all, owned: [a,b], known: [a.ip: [one], b.ip:[mail]], boot: "A")
    var watch = initial
    let before = report.offPlan
    watch.includeManaged(report, names: all, boot: "A")
    precondition(watch.sites.count == 3 && watch.sites[two]?.routes == [a])
    precondition(before == report.offPlan && before.removals == [b] && report.selectedNames == [mail])
    precondition(RouteReview(watch: watch, report: report, boot: "A").issues.isEmpty)
    precondition(fixture([one]).offPlan.removals.isEmpty && fixture([one,two]).offPlan.removals == [a])
    let saved = try JSONEncoder().encode(watch)
    let restored = RouteWatch(saved: saved, names: all, owned: [], known: [:], boot: "B")
    precondition(restored == watch)
    var external = initial
    external.includeManaged(fixture([],owned: [b]), names: all, boot: "A")
    precondition(external == initial)
    var missing = report
    missing.namesByIP[a.ip] = [one]
    external.includeManaged(missing, names: all, boot: "A")
    precondition(external == initial)
    var partial = report
    partial.partial = [two]
    external.includeManaged(partial, names: all, boot: "A")
    precondition(external == initial)
    var dns = report
    dns.dnsFailures = [two]
    external.includeManaged(dns, names: all, boot: "A")
    precondition(external == initial)
    var held = report
    held.existing = [b]
    held.confirmedIPs = [b.ip]
    held.exceptions = [mail]
    let lost = RouteReview(watch: watch, report: held, boot: "A")
    precondition(Set(lost.issues.keys) == [one, two] && lost.restore == nil)
    print("OK · общий IP, миграция контроля, перезапуск, внешние маршруты и границы выбора")

    let targets = HealthTarget.list(names, report: report, options: [:])
    await testGETFallback(targets[0], report: report)
    await testTLSOnly(targets[0], report: report, memory: memory)
    precondition(targets.map(\.name) == names && targets.map(\.service) == [.https, .https, .smtp])
    precondition(HealthTarget.list(names, report: report, options: [one:.off], paused:[mail]).map(\.name) == [two])
    precondition(HealthTarget.list(names, report: fixture([],owned: []), options: [:]).isEmpty)
    var mixed = report
    mixed.namesByIP["10.0.0.1"] = [one]
    precondition(HealthTarget.list(names, report: mixed, options: [:]).map(\.name) == [two,mail])
    mixed = report
    mixed.namesByIP["2001:4860:4860::8888"] = [two]
    mixed.unavailableIPs.insert("2001:4860:4860::8888")
    precondition(HealthTarget.list(names, report: mixed, options: [:]) == targets)
    mixed.staleSites = [one]
    mixed.partial = [mail]
    precondition(HealthTarget.list(names, report: mixed, options: [:]).map(\.name) == [two])
    precondition(HealthResult.firstLine("HTTP/1.1 301 Moved", for: .https).code == nil)
    precondition(HealthResult.firstLine("HTTP/1.0 503 Unavailable", for: .https).code == .http)
    precondition(HealthResult.firstLine("HTTP/1.1 401", for: .https) == .http(401))
    precondition(HealthResult.firstLine("bad", for: .https) == .invalid)
    precondition(HealthResult.firstLine("220 hello", for: .smtp) == .smtp)
    precondition(HealthResult.firstLine("421 unavailable", for: .smtp) == .invalid)
    for value in [errSSLBadCert, errSSLHostNameMismatch, errSSLCertExpired, errSSLUnknownRootCert] {
        precondition(HealthResult.failure(.tls(value)).code == .certificate)
    }
    precondition(HealthResult.failure(.tls(errSSLProtocol)).code == .tls)
    precondition(HealthResult.failure(.posix(.ETIMEDOUT)).code == .timeout)
    precondition(HealthResult.failure(.posix(.ECONNREFUSED)).code == .connect)
    precondition(WebCheck.issue(for: URLError(.serverCertificateUntrusted)) == .certificate)
    precondition(WebCheck.issue(for: URLError(.secureConnectionFailed)) == .tls)
    precondition(WebCheck.issue(for: URLError(.timedOut)) == .timeout)
    print("OK · HTTPS, коды сервера, SMTP TLS, сертификаты, пауза и фильтр адресов")

    let moment = Date()
    func sample(_ result: HealthResult, _ service: HealthService = .https) -> HealthSample {
        let target = HealthTarget(name: one, number: 1, service: service, route: a)
        return HealthSample(target: target, result: result, date: moment)
    }
    for minutes in [5, 15, 60] {
        for healthy in [sample(.http(301)), sample(.smtp, .smtp), sample(.http(401), .serviceHTTPS), sample(.http(400), .serviceHTTPS)] {
            precondition(!healthy.needsRecheck)
            precondition(!healthy.due(at: moment.addingTimeInterval(Double(minutes * 60 - 1)), minutes: minutes))
            precondition(healthy.due(at: moment.addingTimeInterval(Double(minutes * 60)), minutes: minutes))
        }
        for result in [HealthResult.timeout, .invalid, .tls(-9800), .certificate(-9808), .connection(49), .http(401), .http(503)] {
            let fault = sample(result)
            precondition(fault.needsRecheck && !fault.due(at: moment.addingTimeInterval(59), minutes: minutes))
            precondition(fault.due(at: moment.addingTimeInterval(60), minutes: minutes))
            precondition(!fault.due(at: moment.addingTimeInterval(600), minutes: 0))
        }
    }
    print("OK · 60 секунд только для ошибок, сохранение 5/15/60 минут и служебных предупреждений")
    let rejected = HealthResult.certificate(-9808)
    precondition(rejected.title == bi("macOS не доверяет сертификату", "macOS does not trust the certificate"))
    precondition(rejected.detail == WebCheck.problem(URLError(.serverCertificateUntrusted)))
    precondition(rejected.fault(target: targets[0], report: report, elapsed: 10)?.description == rejected.title)
    let expired = HealthResult.failure(.tls(errSSLCertExpired))
    let wrongName = HealthResult.failure(.tls(errSSLHostNameMismatch))
    precondition(Set([rejected.title, expired.title, wrongName.title]).count == 3)
    precondition(sample(rejected).detail.contains(sample(rejected).checkTime))
    print("OK · недоверенный сертификат, срок, имя, журнал и время проверки")
    let log = SupportLog(defaults: memory)
    let checks = HealthMonitor(defaults: memory, log: log, defaultMinutes: 0, probe: { target in
        target.service == .smtp ? .certificate(-9808) : .http(400)
    })
    func settle(_ monitor: HealthMonitor) async throws {
        for _ in 0..<200 where monitor.running { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(!monitor.running)
    }
    checks.update(names: names, report: report, paused: [])
    precondition(!checks.running && checks.samples.isEmpty)
    checks.interval(15)
    checks.update(names: names, report: report, paused: [])
    checks.update(names: names, report: report, paused: [])
    try await settle(checks)
    precondition(log.entries.count == 3 && checks.samples.count == 3)
    precondition(Set(log.entries.compactMap { $0.fault.siteNumber }) == [1,2,3])
    precondition(log.entries.allSatisfy { $0.repeats == 1 })
    let last = checks.samples.values.map(\.date).max()!
    checks.update(names: names, report: report, paused: [], now: last.addingTimeInterval(50))
    precondition(!checks.running)
    checks.update(names: names, report: report, paused: [], now: last.addingTimeInterval(61))
    precondition(checks.running)
    try await settle(checks)
    let text = try SupportReport(date: Date(), entries: log.entries, current: SupportNetwork(report)).text()
    precondition(text.contains("TLS01") && text.contains("WEB02") && text.contains("siteNumber"))
    precondition(!names.contains(where: text.contains) && !text.contains(a.ip) && !text.contains(a.gw))
    let repeatFault = log.entries[0].fault
    let firstDate = log.entries[0].first
    log.record(repeatFault, at: firstDate.addingTimeInterval(3600))
    precondition(log.entries.count == 3 && log.entries[0].repeats >= 2)
    log.record(repeatFault, at: firstDate.addingTimeInterval(21600))
    precondition(log.entries.count == 4 && log.entries[0].repeats == 1)
    let data = String(decoding: memory.data(forKey: "support.errors.v1")!, as: UTF8.self)
    precondition(!names.contains(where: data.contains))
    checks.setService(.off, for: two)
    checks.update(names: names, report: report, paused: [])
    precondition(checks.samples[two] == nil)
    let next = HealthMonitor(defaults: memory, log: log, defaultMinutes: 0, probe: { _ in .http(200) })
    precondition(next.minutes == 15 && next.options[two] == .off)
    log.clear()
    next.update(names: names, report: report, paused: [])
    next.interval(0)
    try await Task.sleep(nanoseconds: 25_000_000)
    precondition(next.samples.isEmpty && log.entries.isEmpty)
    let cancelled = HealthMonitor(defaults: memory, log: log, defaultMinutes: 15, probe: { _ in
        try? await Task.sleep(nanoseconds: 20_000_000)
        return .timeout
    })
    cancelled.interval(5)
    cancelled.update(names: names, report: report, paused: [])
    await Task.yield()
    cancelled.update(names: names, report: Report(), paused: [])
    try await Task.sleep(nanoseconds: 50_000_000)
    precondition(cancelled.samples.isEmpty && log.entries.isEmpty)
    print("OK · интервал, отмена, независимые ошибки двух доменов и конфиденциальность отчёта")
}

private func testGETFallback(_ site: HealthTarget, report: Report) async {
    func check(_ first: HealthResult, then second: HealthResult? = nil, service: HealthService = .https) async {
        let target = HealthTarget(name: site.name, number: site.number, service: service, route: site.route)
        var methods = [HealthProbe.Method]()
        var deadline: DispatchTime?
        let result = await HealthProbe.check(target) { same, method, end in
            precondition(same == target && (deadline == nil || deadline == end))
            deadline = end
            methods.append(method)
            return method == .get ? second! : first
        }
        precondition(methods == (service == .smtp ? [.greeting] : second == nil ? [.head] : [.head, .get]))
        precondition(result == (second ?? first))
        if result == .http(200) {
            let sample = HealthSample(target: target, result: result, date: Date())
            precondition(!sample.needsRecheck && sample.result.title == "HTTPS ✓")
            precondition(result.fault(target: target, report: report, elapsed: 10) == nil)
        }
    }
    for code in [400, 401, 403, 404, 405, 500, 501] { await check(.http(code), then: .http(200)) }
    for failure in [HealthResult.http(401), .http(503), .certificate(-9808), .timeout, .invalid] {
        await check(.http(401), then: failure)
    }
    for single in [HealthResult.http(200), .http(302), .http(429), .http(503), .tls(-9800),
                   .certificate(-9808), .connection(54), .timeout, .invalid] { await check(single) }
    for code in [400, 401, 405] { await check(.http(code), service: .serviceHTTPS) }
    await check(.smtp, service: .smtp)
    let cancelled = await Task {
        await HealthProbe.check(site) { _, method, _ in
            precondition(method == .head)
            withUnsafeCurrentTask { $0?.cancel() }
            return .http(401)
        }
    }.value
    precondition(cancelled == .invalid)
    print("OK · HEAD → GET один раз, общий срок и IP, отмена, ошибки TLS и итоговый статус")
}

@MainActor private func testTLSOnly(_ site: HealthTarget, report: Report, memory: UserDefaults) async {
    for name in ["api.region.example.org", "dw1.example.org", "dw2.example.org"] {
        precondition(HealthService.automatic(name, options: [:]) == .serviceHTTPS)
        precondition(HealthService.suggested(name) == .serviceHTTPS)
        for choice in HealthService.allCases {
            precondition(HealthService.automatic(name, options: [name: choice]) == choice)
        }
    }
    precondition(HealthService.automatic("api.other.example.org", options: [:]) == .serviceHTTPS)
    precondition(HealthService.automatic("dw3.example.org", options: [:]) == .serviceHTTPS)
    let target = HealthTarget(name: site.name, number: site.number, service: .tlsOnly, route: site.route)
    for expected in [HealthResult.tlsReady, .certificate(-9808), .tls(-9800), .timeout, .connection(61)] {
        var calls = 0
        let result = await HealthProbe.check(target) { same, method, _ in
            precondition(same == target && method == .handshake)
            calls += 1
            return expected
        }
        let sample = HealthSample(target: target, result: result, date: Date())
        let fault = result.fault(target: target, report: report, elapsed: 12)
        precondition(calls == 1 && result == expected && !sample.isWarning)
        if expected == .tlsReady {
            precondition(result.title == "TLS ✓" && fault == nil && !sample.needsRecheck)
            precondition(!sample.due(at: sample.date.addingTimeInterval(61), minutes: 15))
        } else {
            precondition(fault?.level == .error && sample.needsRecheck)
        }
    }
    let log = SupportLog(defaults: memory)
    let monitor = HealthMonitor(defaults: memory, log: log, defaultMinutes: 15)
    monitor.setService(.tlsOnly, for: site.name)
    let restored = HealthMonitor(defaults: memory, log: log, defaultMinutes: 15)
    let names = [site.name]
    precondition(HealthTarget.list(names, report: report, options: restored.options) == [target])
    precondition(HealthTarget.list(names, report: report, options: restored.options, paused: [site.name]).isEmpty)
    restored.setService(nil, for: site.name)
    precondition(HealthTarget.list(names, report: report, options: restored.options) == [site])
    print("OK · TLS без HTTP, режимы адресов, приоритет выбора, пауза, журнал и ошибки соединения")
}
