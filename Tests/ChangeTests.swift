import Foundation
func testChanges() {
    var detector = ChangeDetector()
    var report = Report()
    report.summary.ready = true
    report.status["a.example.org"] = "Wi-Fi"
    report.namesByIP["192.0.2.10"] = ["a.example.org"]
    precondition(detector.compare(report, issues: [:], error: "").isEmpty)
    report.namesByIP = ["192.0.2.11": ["a.example.org"]]
    report.gateways["inet"] = Route(ip:"default",gw:"192.0.2.1",dev:"en0")
    let issues = ["a.example.org": "Проверьте"]
    let events = detector.compare(report, issues: issues, error: "")
    precondition(Set(events.map(\.kind)) == [.address,.gateway,.bypass])
    precondition(detector.compare(report, issues: issues, error: "").isEmpty)
    var gate = NoticeFilter()
    let now = Date()
    precondition(gate.allowed(events, kinds: [.address], now: now).count == 1)
    precondition(gate.allowed(events, kinds: [.address], now: now.addingTimeInterval(59)).isEmpty)
    precondition(gate.allowed(events, kinds: [.address], now: now.addingTimeInterval(60)).count == 1)
    precondition(gate.allowed(events, kinds: [], now: now.addingTimeInterval(200)).isEmpty)
    print("OK · оповещения об изменениях, фильтрация, ограничение повторов")
}
