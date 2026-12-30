import Foundation

func testRecovery() throws {
    let name = "one.example.org", other = "two.example.org"
    let route = Route(ip:"8.8.8.8", gw:"192.0.2.1", dev:"en0")
    let all: Set<String> = [name, other]
    let saved = RouteWatch(saved:nil, names:all, owned:[route], known:[route.ip:[name]], boot:"A")
    let now = Date()
    var rules = RecoveryRules()
    rules.allNetworks = [name]
    func fixture(_ ip: String, gateway: String = "192.0.2.1", existing: Bool = false,
                 conflict: Bool = false, failing: Bool = false, selection: Set<String>? = nil) -> Report {
        let selected = selection ?? all
        let text = "default \(gateway) UGScIg en0\n" + (existing ? "\(route.ip) \(route.gw) UGHS en0" : "")
        let summary = NetworkSummary(services:nil,nwi:"No IPv6 states found",dev:"en0",gateway:true,paths:["utun5","utun5"])
        return evaluate(selected.sorted(), existing ? [route] : [], others:all.subtracting(selected).sorted(),
                        known:[route.ip:[name]],table:Table(text,"en0"),dev:"en0",summary:summary,resolver:{ host in
            if failing { throw Failure("synthetic") }
            return host == name || conflict ? [ip] : ["9.9.9.9"]
        },lookup:{ _,_ in Lookup("interface: utun5\nflags: <UP>") })
    }
    let missing = fixture(route.ip)
    func plan(_ r: Report, _ network: String? = "Home") -> Restoration? {
        rules.plan(ssid:network,report:r,watch:saved,boot:"B",now:now)
    }
    precondition(plan(missing) == nil)
    rules.enabled = true
    precondition(plan(missing)?.changes.additions == [route])
    precondition(plan(fixture(route.ip,selection:[other])) == nil)
    precondition(plan(fixture(route.ip,conflict:true)) == nil)
    precondition(plan(fixture(route.ip,failing:true)) == nil)
    rules.networks["Office"] = []
    precondition(plan(missing,"Office") == nil && plan(missing,nil) == nil)
    rules.paused = [name]
    rules.pauseUntil = now.addingTimeInterval(900)
    precondition(plan(missing) == nil)
    precondition(rules.eligible(ssid:"Home",checked:all,managed:[name],now:now.addingTimeInterval(900)) == [name])
    rules.pauseUntil = nil
    let job = RecoveryRequest(names:all.sorted(), checked:all, watch:saved, owned:[], bindings:[:],
                              rules:rules, ssid:"Home",boot:"B",plan:plan(missing)!)
    let copy = try JSONDecoder().decode(RecoveryRequest.self, from:JSONEncoder().encode(job))
    precondition(copy == job)
    try job.validate(missing, at:now)
    precondition((try? job.validate(fixture("8.8.4.4"),at:now)) == nil)
    precondition((try? job.validate(fixture(route.ip,gateway:"192.0.2.2"),at:now)) == nil)
    var held = rules
    held.pauseUntil = now.addingTimeInterval(900)
    held.paused = [name]
    let denied = RecoveryRequest(names:all.sorted(),checked:all,watch:saved,owned:[],bindings:[:],
                                 rules:held,ssid:"Home",boot:"B",plan:job.plan)
    precondition((try? denied.validate(missing,at:now)) == nil)
    let moved = fixture("8.8.4.4",existing:true)
    let rotation = rules.plan(ssid:"Home",report:moved,watch:saved,boot:"A",now:now)!
    let swap = RecoveryRequest(names:all.sorted(), checked:all, watch:saved, owned:[route],
                               bindings:[route.ip:[name]], rules:rules,ssid:"Home",boot:"A",plan:rotation)
    try swap.validate(moved, at:now)
    let wrong = RecoveryRequest(names:all.sorted(), checked:all, watch:saved, owned:[route],
                                bindings:[route.ip:[other]],rules:rules,ssid:"Home",boot:"A",plan:rotation)
    precondition((try? wrong.validate(moved,at:now)) == nil)
    let wrongBoot = RecoveryRequest(names:all.sorted(),checked:all,watch:saved,owned:[route],
                                    bindings:[route.ip:[name]],rules:rules,ssid:"Home",boot:"B",plan:rotation)
    precondition((try? wrongBoot.validate(moved,at:now)) == nil)
    let changed = fixture(route.ip, gateway:"192.0.2.2", existing:true)
    let repair = rules.plan(ssid:"Home",report:changed,watch:saved,boot:"A",now:now)!
    precondition(repair.repairs.count == 1)
    try RecoveryRequest(names:all.sorted(),checked:all,watch:saved,owned:[route],bindings:[route.ip:[name]],
                        rules:rules,ssid:"Home",boot:"A",plan:repair).validate(changed,at:now)
    for addr in ["::","::1","127.0.0.1","::ffff:10.0.0.1","192.168.1.1","10.0.0.1","169.254.1.1",
                 "0.0.0.0","224.0.0.1","fe80::1","fd00::1","172.16.0.1","8.8.8.8;whoami"] {
        precondition(!RecoveryRequest.publicAddress(addr))
    }
    precondition(RecoveryRequest.publicAddress("2606:4700:4700::1111"))
    rules.forget([name])
    precondition(plan(missing) == nil && rules.networks["Office"] == [])
    print("OK · восстановление после перезагрузки, профиль Wi-Fi, отмеченные сайты, пауза и отказ при смене данных")
    print("OK · независимый пересчёт, контроль собственного IP, замена шлюза, отказ для локальных адресов")
}
