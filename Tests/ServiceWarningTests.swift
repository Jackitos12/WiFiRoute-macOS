import Foundation

@MainActor func testServiceWarnings() throws {
    for name in ["api.region.example.org", "api3.example.org", "DW1.EXAMPLE.ORG", "dw2.example.org",
                 "download.example.org", "downloads.example.org"] {
        precondition(HealthService.suggested(name) == .serviceHTTPS)
    }
    for name in ["api.org", "dw.org", "shop.example.org", "apiary.example.org", "dw4x.example.org",
                 "www.api.example.org", "mydownload.example.org", "192.0.2.1"] {
        precondition(HealthService.suggested(name) == .https)
    }
    precondition(HealthService.suggested("api.smtp.example.org") == .smtp)
    let site = "api.region.example.org"
    let route = Route(ip: "8.8.8.8", gw: "192.0.2.1", dev: "en0")
    let target = HealthTarget(name: site, number: 3, service: .suggested(site), route: route)
    let standard = HealthTarget(name: site, number: 3, service: .https, route: route)
    let report = Report()
    let now = Date()
    for status in [200, 302, 400, 401, 403, 404, 405, 429, 500, 503] {
        let result = HealthResult.firstLine("HTTP/1.1 \(status) Test", for: .serviceHTTPS)
        precondition(result == .http(status))
        let warning = status == 400 || status == 401
        precondition(HealthSample(target: target, result: result, date: now).isWarning == warning)
        precondition(!HealthSample(target: standard, result: result, date: now).isWarning)
        let serviceFault = result.fault(target: target, report: report, elapsed: 21)
        let ordinary = result.fault(target: standard, report: report, elapsed: 21)
        if status < 400 {
            precondition(serviceFault == nil && ordinary == nil)
        } else {
            let manual = SupportFault(.https, .http, http: status, service: .serviceHTTPS)
            precondition(manual.level == (warning ? .warning : .error))
            precondition(serviceFault?.level == manual.level && ordinary?.level == .error)
            precondition(serviceFault?.http == status && serviceFault?.siteNumber == 3)
            precondition(serviceFault!.sameFailure(as: ordinary!) == !warning)
        }
    }
    for result in [HealthResult.certificate(-9808), .timeout, .tls(-9800), .connection(61), .invalid] {
        precondition(result.fault(target: target, report: report, elapsed: 0)?.level == .error)
        precondition(!HealthSample(target: target, result: result, date: now).isWarning)
    }
    precondition(SupportFault(.https, .body, http: 400, service: .serviceHTTPS).level == .error)
    print("OK · служебный HTTPS, обычный сайт, ответы 400/401, 403, 5xx и TLS")

    let suite = "test.WiFiRoute.warnings.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let warning = HealthResult.http(401).fault(target: target, report: report, elapsed: 13)!
    let ordinary = HealthResult.http(401).fault(target: standard, report: report, elapsed: 16)!
    let old = SupportEntry(id: UUID(), first: now, last: now, repeats: 2, fault: ordinary)
    var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
    var fields = saved["fault"] as! [String: Any]
    fields.removeValue(forKey: "severity")
    saved["fault"] = fields
    defaults.set(try JSONSerialization.data(withJSONObject: [saved]), forKey: "support.errors.v1")
    let log = SupportLog(defaults: defaults, now: now)
    precondition(log.entries.count == 1 && log.entries[0].fault.level == nil && log.entries[0].repeats == 2)
    log.record(warning, at: now)
    log.record(ordinary, at: now)
    log.record(warning, at: now)
    let reloaded = SupportLog(defaults: defaults, now: now)
    precondition(reloaded.entries.count == 3 && reloaded.entries[2].id == old.id)
    precondition(reloaded.entries[0].fault.level == .warning && reloaded.entries[0].repeats == 2)
    precondition(reloaded.entries[1].fault.level == .error && reloaded.entries[1].repeats == 1)
    let text = try SupportReport(date: now, entries: reloaded.entries, current: nil).text()
    precondition(text.contains("\"severity\":\"warning\"") && text.contains("\"severity\":\"error\""))
    precondition(text.contains(warning.levelTitle) && !text.contains(site) && !text.contains(route.ip))
    print("OK · чтение старого журнала, разделение уровней и отчёт без доменов и IP")
}
