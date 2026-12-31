import Foundation

// The clock is advanced by the test, including completions that arrive after cancellation.
@MainActor private final class WakeClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var pending: [(Int, CheckedContinuation<Void, Never>)] = []
    func wait(_ seconds: Int) async {
        await withCheckedContinuation { pending.append((seconds, $0)) }
    }
    var next: Int? { pending.first?.0 }
    func advance(_ seconds: Int) async throws {
        try await eventually { self.next != nil }
        precondition(next == seconds)
        now.addTimeInterval(TimeInterval(seconds))
        pending.removeFirst().1.resume()
        await Task.yield()
    }
}

@MainActor private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<500 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(2))
    }
    preconditionFailure("Expected wake event did not occur")
}

private actor ProbeScript {
    var responses: [String: [HealthResult]]
    var calls = [String: Int]()
    init(_ responses: [String: [HealthResult]]) { self.responses = responses }
    func reply(_ target: HealthTarget) -> HealthResult {
        let name = target.name
        calls[name, default: 0] += 1
        guard responses[name]?.isEmpty == false else { preconditionFailure("Unexpected probe") }
        return responses[name]!.removeFirst()
    }
}

@MainActor func testWake() async throws {
    let suite = "test.WiFiRoute.wake.\(UUID())"
    let memory = UserDefaults(suiteName: suite)!
    defer { memory.removePersistentDomain(forName: suite) }
    let log = SupportLog(defaults: memory)
    let names = ["one.example.org", "api.example.org", "three.example.org"]
    let a = Route(ip:"8.8.8.8", gw:"192.0.2.1", dev:"en0")
    let b = Route(ip:"9.9.9.9", gw:a.gw, dev:a.dev)
    let known: [String: Set<String>] = [a.ip:[names[0],names[1]], b.ip:[names[2]]]
    let vpn = NetworkSummary(services:nil, nwi:"utun5 : flags\n VPN server : 192.0.2.8",
                             dev:a.dev, gateway:true, paths:["utun5","utun5"])
    let local = "192.0.2.43", old = "192.0.2.40"
    func route(_ src: String) -> Lookup {
        Lookup("""
        sockaddrs: <DST,IFP>
         8.8.8.8 index: 0
        interface: en0
        gateway: \(a.gw)
        flags: <UP,GATEWAY,HOST,DONE,STATIC>
        sockaddrs: <DST,GATEWAY,IFP,IFA>
         8.8.8.8 \(a.gw) index: 15 en0:aa.bb \(src)
        """)
    }
    func snapshot(source: String, addresses: Set<String>, selected: [String]) -> Report {
        let rows = "default \(a.gw) UGScIg en0\n\(a.ip) \(a.gw) UGHS en0\n\(b.ip) \(b.gw) UGHS en0"
        return evaluate(selected, [a,b], others:names.filter { !selected.contains($0) }, known:known,
                        table:Table(rows,a.dev), dev:a.dev, summary:vpn, interfaceIPv4:addresses,
                        resolver:{ [$0 == names[2] ? b.ip : a.ip] }, lookup:{ _,ip in route(ip == a.ip ? source : local) })
    }
    let good = snapshot(source:local, addresses:[local], selected:names)
    let stale = snapshot(source:old, addresses:[local], selected:Array(names.prefix(2)))
    let alias = snapshot(source:old, addresses:[old,local], selected:names)
    let shared = snapshot(source:old, addresses:[local], selected:[names[0]])
    let watch = RouteWatch(saved:nil, names:Set(names), owned:[a,b], known:known, boot:"A")
    let review = RouteReview(watch:watch, report:stale, boot:"A")
    precondition(route(old).sourceIPv4 == old && route("bad").sourceIPv4 == nil)
    precondition(Lookup("sockaddrs: <DST,IFP>\n 8.8.8.8 192.0.2.1").sourceIPv4 == nil)
    precondition(good.exceptions == Set(names) && alias.exceptions == good.exceptions)
    precondition(stale.staleSources == Set(names.prefix(2)) && stale.exceptions == [names[2]])
    precondition(stale.existing == [a,b] && stale.confirmedIPs == [b.ip] && stale.plan.steps.isEmpty)
    precondition(stale.offPlan.removals == [a] && shared.offPlan.steps.isEmpty)
    precondition(Set(review.issues.keys) == stale.staleSources && review.restore == nil)
    precondition(SupportNetwork.findings(stale,review:review) == [.sourceIP])
    precondition(HealthTarget.list(names,report:stale,options:[:]).map(\.name) == [names[2]])
    precondition(stale.summary.traffic == "Через VPN" && stale.summary.vpn == good.summary.vpn)
    precondition(RecoveryRules().plan(ssid:nil,report:stale,watch:watch,boot:"A",now:Date()) == nil)
    print("OK · прежний исходный IPv4 при том же шлюзе, алиасы, RT10, общий IP и неизменный VPN")

    let clock = WakeClock(), retry = WakeClock()
    let script = ProbeScript([names[0]:[.http(200),.timeout,.connection(49),.http(204)],
                              names[1]:[.http(200),.http(401)], names[2]:[.http(200),.certificate(-9808),.http(200)]])
    let monitor = HealthMonitor(defaults:memory,log:log,defaultMinutes:15,clock:{ retry.now },delay:retry.wait,probe:{ await script.reply($0) })
    var inspections = 0
    var network: WakeRefresh!
    var current = good
    network = WakeRefresh(health:monitor,delay:clock.wait) {
        inspections += 1
        if network.canProbe { monitor.update(names:names, report:current, paused:[]) }
    }
    defer { network = nil }
    monitor.update(names:names,report:good,paused:[])
    try await eventually { !monitor.running }
    let before = monitor.samples[names[0]]!.date
    monitor.update(names:names,report:good,paused:[],now:before.addingTimeInterval(300))
    precondition(!monitor.running)
    let ticket = network.generation
    network.sleep()
    network.networkChanged(online:true)
    precondition(!network.canCheck && !network.accepts(ticket) && monitor.samples.isEmpty)
    network.wake(online:false)
    precondition(!network.canProbe && !network.accepts(ticket))
    try await clock.advance(2)
    try await eventually { inspections == 1 }
    precondition(network.keepLedger(previous:[a,b], report:Report()))
    try await clock.advance(5)
    try await clock.advance(15)
    try await eventually { inspections == 3 }
    precondition(!network.canProbe && monitor.samples.isEmpty && log.entries.isEmpty)
    network.networkChanged(online:true)
    current = Report()
    try await clock.advance(2)
    try await eventually { inspections == 4 }
    precondition(monitor.samples.isEmpty && network.canProbe)
    current = good
    try await clock.advance(5)
    try await eventually { retry.next == 5 }
    precondition(monitor.awaitingResponse(names[0]))
    precondition(monitor.retrying == [names[0]] && monitor.samples[names[1]]?.isWarning == true)
    precondition(monitor.samples[names[2]]?.result == .certificate(-9808) && log.entries.count == 2)
    try await clock.advance(15)
    try await eventually { inspections == 6 }
    precondition(!monitor.running && monitor.retrying == [names[0]])
    try await retry.advance(5)
    try await eventually { retry.next == 15 }
    try await retry.advance(15)
    try await eventually { monitor.samples[names[0]]?.result == .http(204) }
    precondition(!monitor.awaitingResponse(names[0]))
    let counts = await script.calls
    precondition(counts == [names[0]:4,names[1]:2,names[2]:2] && inspections == 8)
    precondition(log.entries.count == 2 && monitor.retrying.isEmpty && monitor.checking.isEmpty)
    print("OK · сон, задержка Wi-Fi и шлюза, обход интервала 15 минут, два повтора только временных ошибок")

    // A wake without an earlier sleep event must replace even a fresh timeout
    // on the exact same Wi-Fi route. An intervening DNS failure blocks probing.
    let cached = ProbeScript([names[0]:[.timeout,.http(200)]])
    let last = HealthMonitor(defaults:memory,log:log,defaultMinutes:15,probe:{ await cached.reply($0) })
    last.update(names:[names[0]],report:good,paused:[])
    try await eventually { last.samples[names[0]]?.result == .timeout }
    last.update(names:[names[0]],report:good,paused:[])
    precondition(!last.running)
    var snapshotAfterWake = good
    snapshotAfterWake.dnsFailures = [names[0]]
    let resumed = WakeRefresh(health:last,delay:clock.wait) {
        last.update(names:[names[0]],report:snapshotAfterWake,paused:[])
    }
    resumed.wake(online:true)
    precondition(last.samples.isEmpty)
    try await clock.advance(2)
    try await eventually { clock.next == 5 }
    precondition(last.samples.isEmpty && !last.running)
    snapshotAfterWake = good
    try await clock.advance(5)
    try await eventually { last.samples[names[0]]?.result == .http(200) }
    try await clock.advance(15)
    try await eventually { !resumed.stabilizing }
    let repeated = await cached.calls
    precondition(repeated[names[0]] == 2 && !last.running)
    print("OK · пропуск уведомления о сне, свежий тайм-аут, задержка DNS и тот же маршрут после пробуждения")
    log.clear()

    let block = WakeClock()
    let late = HealthMonitor(defaults:memory,log:log,defaultMinutes:15,probe:{ _ in
        await block.wait(1)
        return .timeout
    })
    let cycle = WakeRefresh(health:late,delay:clock.wait) { inspections += 1 }
    late.update(names:[names[0]],report:good,paused:[])
    try await eventually { block.next == 1 }
    precondition(late.checking == [names[0]])
    cycle.sleep()
    cycle.wake(online:true)
    try await eventually { clock.next == 2 }
    let discarded = cycle.generation
    cycle.networkChanged(online:false)
    try await clock.advance(2)
    try await block.advance(1)
    try await eventually { clock.next == 2 }
    precondition(!cycle.accepts(discarded) && inspections == 8 && late.samples.isEmpty)
    cycle.sleep()
    try await clock.advance(2)
    precondition(log.entries.isEmpty && !late.running && inspections == 8)
    print("OK · запоздалый ответ до сна, повторное засыпание и отмена устаревшей проверки сети")

    log.clear()
    // The five- and fifteen-second retries already used 20 seconds of the
    // certificate's minute. A sibling on the same IP must keep its own interval.
    let healthyDate = monitor.lastCheck(names[0])
    let warningDate = monitor.lastCheck(names[1])
    try await retry.advance(40)
    try await eventually { monitor.samples[names[2]]?.result == .http(200) }
    precondition(!monitor.awaitingResponse(names[2]) && monitor.lastCheck(names[2]) == retry.now)
    precondition(monitor.lastCheck(names[0]) == healthyDate && monitor.lastCheck(names[1]) == warningDate)
    precondition(retry.next == nil && inspections == 9)
    print("OK · устранение ошибки сертификата без повтора исправных сайтов и предупреждений")

    let slow = ProbeScript([names[0]: [.timeout, .timeout, .timeout, .timeout, .http(200), .timeout]])
    let failed = HealthMonitor(defaults:memory,log:log,defaultMinutes:15,clock:{ retry.now },delay:retry.wait,
                               probe:{ await slow.reply($0) })
    failed.setService(.off,for:names[1])
    func inspectAgain() { failed.update(names:names,report:good,paused:[names[2]]) }
    failed.requestInspection = inspectAgain
    defer { failed.requestInspection = nil }
    inspectAgain()
    try await retry.advance(5)
    try await retry.advance(15)
    try await eventually { failed.samples[names[0]]?.result == .timeout }
    inspectAgain()
    precondition(failed.awaitingResponse(names[0]))
    precondition(!failed.running && failed.samples.count == 1 && failed.retrying.isEmpty)
    precondition(log.entries.count == 1 && log.entries.first?.repeats == 1)
    try await eventually { retry.next == 60 }
    let firstTimeout = failed.lastCheck(names[0])!
    try await retry.advance(60)
    try await eventually { retry.next == 60 }
    precondition(log.entries[0].repeats == 2 && failed.lastCheck(names[0]) == firstTimeout.addingTimeInterval(60))
    try await retry.advance(60)
    try await eventually { failed.samples[names[0]]?.result == .http(200) }
    let hits = await slow.calls
    precondition(hits == [names[0]:5] && !failed.awaitingResponse(names[0]) && retry.next == nil)
    precondition(!failed.samples[names[0]]!.due(at: retry.now.addingTimeInterval(899), minutes: 15))
    precondition(failed.samples[names[0]]!.due(at: retry.now.addingTimeInterval(900), minutes: 15))
    precondition(log.entries.count == 1 && log.entries.first?.repeats == 2)
    print("OK · тайм-ауты через 5, 15, 60, 60 секунд, снятие красного статуса и возврат к 15 минутам")
    var changed = good
    changed.summary.vpn = "Не подключён"
    failed.update(names:names,report:changed,paused:[names[2]])
    try await eventually { retry.next == 5 }
    failed.interval(0)
    try await retry.advance(5)
    inspectAgain()
    precondition(!failed.running && failed.samples.isEmpty && log.entries.count == 1)
    print("OK · предел повторов, одна итоговая ошибка, возврат VPN, исключённый сайт, пауза и отключение")
}
