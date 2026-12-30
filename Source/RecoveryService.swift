import Foundation
import Security
import SystemConfiguration
import ServiceManagement
import CoreWLAN

@objc protocol RecoveryEndpoint {
    func recover(_ request: Data, reply: @escaping (Data) -> Void)
}

@objc protocol RecoveryConsent {
    func stillApproved(_ reply: @escaping (Bool) -> Void)
}

// The daemon cannot assume that the app is still open or on the same
// network after slow DNS responses. No hostnames cross this callback.
private final class ActiveConsent: NSObject, RecoveryConsent {
    let request: RecoveryRequest
    let started = ProcessInfo.processInfo.systemUptime
    init(_ request: RecoveryRequest) { self.request = request }

    func stillApproved(_ reply: @escaping (Bool) -> Void) {
        let current = try? JSONDecoder().decode(RecoveryRules.self, from: prefs.data(forKey: "recovery.v2") ?? Data())
        reply(ProcessInfo.processInfo.systemUptime - started < 35 &&
            current == request.rules && RecoveryService.service.status == .enabled &&
            prefs.stringArray(forKey: "names") == request.names &&
            Set(prefs.stringArray(forKey: "selected") ?? []) == request.checked &&
            (request.rules.networks.isEmpty || (request.ssid != nil && request.ssid == RecoveryService.ssid)))
    }
}

enum RecoveryService {
    static let label = UpdatePackage.bundleID + ".recovery"
    static var service: SMAppService { .daemon(plistName: label + ".plist") }
    static var ssid: String? {
        guard let name = CWWiFiClient.shared().interface()?.ssid(), !name.isEmpty else { return nil }
        return name
    }

    // Both roles run the very same hardened executable. Pin the running
    // CodeDirectory hash, never an identifier, file path or caller PID alone.
    static func requirement() throws -> String {
        var me: SecCode?
        var disk: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &disk) == errSecSuccess, let disk,
              SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let cdhash = values[kSecCodeInfoUnique as String] as? Data, cdhash.count == 20
        else { throw Failure("Не удалось проверить подпись процесса.") }
        let literal = cdhash.map { String(format: "%02x", $0) }.joined()
        let condition = "cdhash H\"\(literal)\""
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(condition as CFString, [], &parsed) == errSecSuccess, let parsed,
              SecCodeCheckValidity(me, [], parsed) == errSecSuccess
        else { throw Failure("Проверка кода помощника не пройдена.") }
        return condition
    }

    static func send(_ request: RecoveryRequest) throws -> RecoveryAnswer {
        guard geteuid() != 0, service.status == .enabled,
              (request.rules.networks.isEmpty || (request.ssid != nil && request.ssid == ssid)) else { throw Failure("Проверьте разрешение помощника и сеть Wi-Fi.") }
        try request.validateInputs()
        let data = try JSONEncoder().encode(request)
        guard data.count <= 262144 else { throw Failure("Слишком много адресов для автовосстановления.") }
        let connection = NSXPCConnection(machServiceName: label, options: .privileged)
        connection.exportedInterface = NSXPCInterface(with: RecoveryConsent.self)
        connection.exportedObject = ActiveConsent(request)
        connection.remoteObjectInterface = NSXPCInterface(with: RecoveryEndpoint.self)
        connection.setCodeSigningRequirement(try requirement())
        let pending = RecoveryResponse()
        connection.invalidationHandler = { pending.complete(nil) }
        connection.interruptionHandler = { pending.complete(nil) }
        connection.resume()
        defer { connection.invalidate() }
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in pending.complete(nil) }
        guard let api = proxy as? RecoveryEndpoint else { throw Failure("Помощник недоступен.") }
        api.recover(data) { pending.complete($0) }
        guard let response = pending.wait() else {
            throw Failure("Нет ответа помощника. Проверьте маршруты и разрешение в настройках macOS.")
        }
        return try JSONDecoder().decode(RecoveryAnswer.self, from: response)
    }
}

private final class RecoveryResponse: @unchecked Sendable {
    private let signal = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var data: Data?
    private var done = false
    func complete(_ result: Data?) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        data = result
        done = true
        signal.signal()
    }
    func wait(seconds: Int = 45) -> Data? {
        guard signal.wait(timeout: .now() + .seconds(seconds)) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private final class RouteListener: NSObject, NSXPCListenerDelegate {
    let requirement: String
    init(_ value: String) { requirement = value }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection client: NSXPCConnection) -> Bool {
        let uid = client.effectiveUserIdentifier
        guard RouteWorker.permitted(uid) else { return false }
        client.setCodeSigningRequirement(requirement)
        client.exportedInterface = NSXPCInterface(with: RecoveryEndpoint.self)
        client.remoteObjectInterface = NSXPCInterface(with: RecoveryConsent.self)
        client.exportedObject = RouteWorker(uid, client)
        client.resume()
        return true
    }
}

private final class RouteWorker: NSObject, RecoveryEndpoint {
    static let serial = DispatchQueue(label: "WiFiRoute.checkedRecovery")
    let uid: uid_t
    weak var client: NSXPCConnection?
    init(_ user: uid_t, _ client: NSXPCConnection) { uid = user; self.client = client }

    private func confirm() throws {
        let pending = RecoveryResponse()
        let proxy = client?.remoteObjectProxyWithErrorHandler { _ in pending.complete(nil) }
        guard let app = proxy as? RecoveryConsent else { throw Failure("Связь с приложением потеряна.") }
        app.stillApproved { pending.complete($0 ? Data([1]) : nil) }
        guard pending.wait(seconds: 3) == Data([1]) else {
            throw Failure("Приложение, сеть или правила изменились. Восстановление остановлено.")
        }
    }

    static func permitted(_ uid: uid_t) -> Bool {
        var active: uid_t = 0
        guard geteuid() == 0, uid >= 501,
              SCDynamicStoreCopyConsoleUser(nil, &active, nil) != nil, uid == active,
              let url = Bundle.main.executableURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == uid else { return false }
        return true
    }

    func recover(_ data: Data, reply: @escaping (Data) -> Void) {
        guard data.count <= 262144, Self.permitted(uid) else { reply(Data()); return }
        Self.serial.async { [self, uid] in
            guard let job = try? JSONDecoder().decode(RecoveryRequest.self, from: data) else { reply(Data()); return }
            var result = RecoveryAnswer(owned: job.owned, failure: "")
            do {
                try job.validateInputs()
                guard Self.permitted(uid), job.boot == bootKey else { throw Failure("Сеанс Mac изменился.") }
                let before = try inspect(job.checked.sorted(), job.owned,
                    others: job.names.filter { !job.checked.contains($0) }, known: job.bindings)
                try job.validate(before, at: Date())
                // Never process arbitrary commands or command arguments sent
                // by the app. Rebuild the plan in the daemon, then recheck the
                // exact Wi-Fi gateway and host entry before each bounded edit.
                guard let fresh = job.rules.plan(ssid: job.ssid, report: before, watch: job.watch,
                                                 boot: job.boot, now: Date()), fresh == job.plan
                else { throw Failure("План устарел.") }
                for repair in fresh.repairs {
                    try self.confirm()
                    try Self.change(repair.new, old: repair.old, deleting: false, uid: uid)
                    result.owned.remove(repair.old)
                    result.owned.insert(repair.new)
                    try repair.verify()
                }
                for (route, adding) in fresh.changes.steps {
                    try self.confirm()
                    try Self.change(route, old: nil, deleting: !adding, uid: uid)
                    if adding {
                        result.owned.insert(route)
                        try Repair(old: route, new: route).verify()
                    } else { result.owned.remove(route) }
                }
            } catch { result.failure = error.localizedDescription }
            reply((try? JSONEncoder().encode(result)) ?? Data())
        }
    }

    private static func change(_ route: Route, old: Route?, deleting: Bool, uid: uid_t) throws {
        guard permitted(uid), route.safe, let f = family(route.ip), RecoveryRequest.publicAddress(route.ip)
        else { throw Failure("Изменение адреса запрещено.") }
        let raw = try run("/usr/sbin/netstat", ["-rnW", "-f", f])
        let table = Table(raw, route.dev)
        guard raw.contains(f == "inet" ? "Internet:" : "Internet6:"),
              deleting ? table.hosts.contains(route) : (table.defaults[f]?.gw == route.gw &&
                (old.map { table.hosts.contains($0) } ?? !table.blocked.contains(route.ip)))
        else { throw Failure("Шлюз или маршрут изменился во время восстановления.") }
        if let old {
            guard old.safe, old.dev == route.dev, old.ip == route.ip, !deleting else {
                throw Failure("Некорректная замена шлюза.")
            }
        }
        let verb = deleting ? "delete" : (old == nil ? "add" : "change")
        _ = try run("/sbin/route", ["-n",verb,"-"+f,"-host",route.ip,route.gw])
    }
}

@main enum WiFiRouteEntry {
    @MainActor static func main() {
        if geteuid() != 0 {
            guard !CommandLine.arguments.contains("--recovery-service") else { exit(1) }
            WiFiRoute.main()
            return
        }
        guard CommandLine.arguments.count == 2, CommandLine.arguments.last == "--recovery-service",
              getppid() == 1, let requirement = try? RecoveryService.requirement() else { exit(1) }
        let listener = NSXPCListener(machServiceName: RecoveryService.label)
        let delegate = RouteListener(requirement)
        listener.delegate = delegate
        listener.resume()
        withExtendedLifetime(delegate) { withExtendedLifetime(listener) { dispatchMain() } }
    }
}
