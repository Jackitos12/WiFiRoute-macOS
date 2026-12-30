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
    var stale = NetworkEvent(.network, "Wi-Fi")
    stale.date = now.addingTimeInterval(-86401)
    let fresh = NetworkEvent(.address, "test.example.org")
    precondition(EventLog.retaining([stale,fresh], for:1) == [fresh])
    precondition(EventLog.retaining([fresh], for:0).isEmpty)
    precondition(EventLog.retaining(Array(repeating:fresh,count:501), for:7).count == 500)
    precondition(EventLog.filtered([fresh,stale], kind:.address, search:"TEST") == [fresh])
    precondition(EventLog.filtered([fresh], kind:.network, search:"").isEmpty)
    print("OK · срок хранения, очистка, фильтр и ограничение журнала")
    print("OK · оповещения об изменениях, фильтрация, ограничение повторов")
}
