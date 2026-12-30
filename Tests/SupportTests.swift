import Foundation

@MainActor func testSupportLog() async throws {
    let suite = "test.WiFiRoute.\(UUID().uuidString)"
    let memory = UserDefaults(suiteName: suite)!
    defer { memory.removePersistentDomain(forName: suite) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let secret = "private-name.example.org"
    let ip = "192.0.2.119"
    let raw = "https://\(secret)/?key=APISecret WiFiSecret \(ip) /private/tmp/FileSecret"
    let error = NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [NSLocalizedDescriptionKey: raw])
    let detail = SupportSystemError(error)
    precondition(detail?.source == .url && detail?.number == -1001)
    precondition(SupportSystemError(NSError(domain: raw, code: 1)) == nil)
    precondition(SupportCode.install("Проверка подписи…") == .signature)
    precondition(SupportCode.install("Скачивание 2.1.0…") == .download)
    var report = Report()
    precondition(SupportNetwork(report) == nil)
    report.summary = NetworkSummary(services: nil, nwi: "No IPv6 states found", dev: "en0", gateway: true, paths: ["utun5","utun5"])
    report.status[secret] = raw
    report.namesByIP[ip] = [secret]
    report.scope(to: [secret], known: [:])
    let review = RouteReview()
    precondition(SupportNetwork.findings(report, review: review).isEmpty)
    report.dnsFailures = [secret]
    report.partial = ["other.example.org"]
    precondition(SupportNetwork.findings(report, review: review) == [.dns, .partial])
    report.namesByIP[ip] = [secret,"other.example.org"]
    report.scope(to: [secret], known: [:])
    report.staleSites = [secret]
    precondition(SupportNetwork.findings(report, review: review) == [.dns, .shared, .gateway, .partial])
    let journal = SupportLog(defaults: memory, now: now)
    let first = SupportFault(.https, .https, report: report, system: detail, elapsedMS: 22, route: .vpn)
    let next = SupportFault(.https, .https, report: report, system: detail, elapsedMS: 42, route: .vpn)
    let denied = SupportFault(.https, .http, report: report, http: 403, elapsedMS: 11, route: .wifiException)
    journal.record(first, at: now)
    journal.record(denied, at: now.addingTimeInterval(10))
    journal.record(next, at: now.addingTimeInterval(599))
    precondition(journal.entries.count == 2 && journal.entries[0].repeats == 2)
    precondition(journal.entries[0].first == now && journal.entries[0].fault.elapsedMS == 42)
    journal.record(next, at: now.addingTimeInterval(600))
    let later = now.addingTimeInterval(601)
    let restored = SupportLog(defaults: memory, now: later)
    precondition(restored.days == 7 && restored.entries == journal.entries && restored.entries.count == 3)
    let record = SupportReport(date: later, entries: restored.entries, current: SupportNetwork(report))
    let text = try record.text()
    precondition(text.contains("WEB02") && text.contains("403") && text.contains("wifiException") && text.contains("-1001"))
    precondition(text.contains(record.reference) && record.subject.contains(record.reference) && record.filename.contains(record.reference))
    let data = String(decoding: memory.data(forKey: "support.errors.v1")!, as: UTF8.self)
    for value in [secret, ip, "APISecret", "WiFiSecret", "FileSecret", "utun5", "other.example.org"] {
        precondition(!text.contains(value) && !data.contains(value))
    }
    let tomorrow = later.addingTimeInterval(86401)
    precondition(SupportReport.recent(restored.entries, now: tomorrow).isEmpty)
    restored.retention(1, now: tomorrow)
    precondition(restored.entries.isEmpty)
    for offset in 0...159 {
        restored.record(denied, at: tomorrow.addingTimeInterval(Double(offset) * 601))
    }
    let end = tomorrow.addingTimeInterval(159 * 601)
    precondition(restored.entries.count == 144 && SupportReport.recent(restored.entries, now: end).count == 30)
    restored.retention(7, now: end)
    for offset in 1...10 {
        restored.record(denied, at: end.addingTimeInterval(Double(offset) * 601))
    }
    precondition(restored.entries.count == 150)
    restored.retention(0, now: end.addingTimeInterval(7000))
    restored.record(first)
    precondition(restored.entries.isEmpty && memory.data(forKey: "support.errors.v1") == nil)
    precondition(SupportLog(defaults: memory).days == 0)
    restored.retention(7)
    restored.record(first)
    restored.clear()
    precondition(memory.data(forKey: "support.errors.v1") == nil)
    memory.set(Data("invalid".utf8), forKey: "support.errors.v1")
    precondition(SupportLog(defaults: memory).entries.isEmpty)
    print("Support log, retention and private data checks passed")
}
