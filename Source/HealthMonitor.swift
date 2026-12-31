import Combine
import Foundation
import Network
import Security

enum HealthService: String, Codable, CaseIterable {
    case https, serviceHTTPS, tlsOnly, smtp, off

    // Keep the explicit HTTPS diagnostic separate from the automatic probe.
    static func automatic(_ name: String, options: [String: Self]) -> Self {
        if let choice = options[name] { return choice }
        return suggested(name)
    }

    static func suggested(_ name: String) -> Self {
        let labels = name.lowercased().split(separator: ".")
        if labels.contains("smtp") { return .smtp }
        // Only recognize a complete service label, not a substring of a website name.
        guard labels.count >= 3, let first = labels.first,
              first.wholeMatch(of: /(?:api[0-9]*|dw[0-9]+|downloads?)/) != nil else { return .https }
        return .serviceHTTPS
    }

    func warns(for status: Int?) -> Bool {
        self == .serviceHTTPS && (status == 400 || status == 401)
    }

    static func warningText(_ status: Int) -> String {
        status == 401
            ? bi("Сервис запросил авторизацию", "Service requires authentication")
            : bi("Сервис отклонил проверочный запрос", "Service rejected the probe")
    }

    var label: String {
        switch self {
        case .https: return "HTTPS · 443"
        case .serviceHTTPS: return bi("Служебный HTTPS · 443", "Service HTTPS · 443")
        case .tlsOnly: return bi("Только соединение и сертификат · 443", "Connection and certificate only · 443")
        case .smtp: return "SMTP TLS · 465"
        case .off: return bi("Не проверять", "Skip")
        }
    }
}

struct HealthTarget: Equatable {
    let name: String
    let number: Int
    let service: HealthService
    let route: Route

    // Use a confirmed, owned Wi-Fi address, independent of the selection for edits.
    // Don't re-resolve the host between validating DNS and opening the connection.
    static func list(_ names: [String], report r: Report, options: [String: HealthService],
                     paused: Set<String> = []) -> [Self] {
        guard r.summary.ready else { return [] }
        let owned = Dictionary(grouping: r.existing, by: \.ip)
        var addresses = [String: Set<String>]()
        for (ip, sites) in r.namesByIP {
            for name in sites { addresses[name, default: []].insert(ip) }
        }
        return names.enumerated().compactMap { index, name in
            let service = HealthService.automatic(name, options: options)
            guard service != .off, !paused.contains(name), valid(name), family(name) == nil,
                  ![".local", ".localhost", ".internal", ".home.arpa"].contains(where: name.hasSuffix),
                  r.exceptions.contains(name), !r.dnsFailures.contains(name),
                  !r.partial.contains(name), !r.staleSites.contains(name),
                  let ips = addresses[name], ips.allSatisfy(RecoveryRequest.publicAddress) else { return nil }
            let live = ips.subtracting(r.unavailableIPs)
            guard !live.isEmpty, live.isSubset(of: r.confirmedIPs) else { return nil }
            var eligible = [Route]()
            for ip in live {
                guard let choices = owned[ip], choices.count == 1, let route = choices.first,
                      route.safe, let f = family(ip), let gateway = r.gateways[f],
                      route.gw == gateway.gw, route.dev == gateway.dev else { return nil }
                eligible.append(route)
            }
            // Probe one stable address per domain, preferring IPv4 on dual-stack networks.
            guard let route = eligible.min(by: {
                (family($0.ip) == "inet" ? 0 : 1, $0.ip) < (family($1.ip) == "inet" ? 0 : 1, $1.ip)
            }) else { return nil }
            return HealthTarget(name: name, number: index + 1, service: service, route: route)
        }
    }
}

enum HealthResult: Equatable {
    case http(Int), smtp, tlsReady, certificate(Int), tls(Int), timeout, connection(Int), invalid

    var title: String {
        switch self {
        case .http(let n): return (200...299).contains(n) ? "HTTPS ✓" : "HTTP \(n)"
        case .tlsReady: return "TLS ✓"
        case .smtp: return "SMTP TLS ✓"
        case .certificate(let value):
            switch Int32(exactly: value) {
            case errSSLCertExpired, errSecCertificateExpired:
                return bi("Срок сертификата истёк", "Certificate expired")
            case errSSLCertNotYetValid, errSecCertificateNotValidYet:
                return bi("Сертификат ещё не действует", "Certificate not yet valid")
            case errSSLHostNameMismatch:
                return bi("Сертификат для другого имени", "Certificate name mismatch")
            default:
                return SupportCode.certificate.title
            }
        case .tls: return bi("Ошибка TLS", "TLS error")
        case .timeout: return bi("Тайм-аут", "Timeout")
        case .connection: return bi("Нет связи", "Offline")
        case .invalid: return bi("Нет ответа", "Bad reply")
        }
    }

    var transient: Bool {
        switch self {
        case .timeout, .connection, .invalid: return true
        default: return false
        }
    }

    var code: SupportCode? {
        switch self {
        case .http(let n): return n >= 400 ? .http : nil
        case .smtp, .tlsReady: return nil
        case .certificate: return .certificate
        case .tls: return .tls
        case .timeout: return .timeout
        case .connection: return .connect
        case .invalid: return .response
        }
    }

    var detail: String {
        switch self {
        case .http(let n): return "HTTP \(n) · " + displayText(WebCheck.description(n))
        case .tlsReady: return bi("Сертификат действителен, HTTP не проверялся", "Certificate valid, HTTP not checked")
        case .smtp: return bi("SMTP ответил по TLS", "SMTP replied over TLS")
        case .certificate: return title
        default: return code?.title ?? title
        }
    }

    func fault(target: HealthTarget, report: Report, elapsed: Int) -> SupportFault? {
        guard let code else { return nil }
        var system: SupportSystemError?
        var status: Int?
        switch self {
        case .certificate(let value), .tls(let value):
            system = SupportSystemError(NSError(domain: NSOSStatusErrorDomain, code: value))
        case .connection(let value):
            system = SupportSystemError(NSError(domain: NSPOSIXErrorDomain, code: value))
        case .http(let value): status = value
        case .timeout: system = SupportSystemError(URLError(.timedOut))
        default: break
        }
        return SupportFault(target.service == .smtp ? .smtpCheck : .webCheck, code, report: report,
                            system: system, http: status, elapsedMS: elapsed, route: .wifiException,
                            siteNumber: target.number, service: target.service)
    }

    static func failure(_ error: NWError) -> Self {
        switch error {
        case .tls(let value):
            switch value {
            case errSSLXCertChainInvalid, errSSLBadCert, errSSLUnknownRootCert, errSSLNoRootCert,
                 errSSLCertExpired, errSSLCertNotYetValid, errSSLHostNameMismatch,
                 errSecNotTrusted, errSecCertificateExpired, errSecCertificateNotValidYet:
                return .certificate(Int(value))
            default: return .tls(Int(value))
            }
        case .posix(let value): return value == .ETIMEDOUT ? .timeout : .connection(Int(value.rawValue))
        default: return .invalid
        }
    }

    static func firstLine(_ line: String, for service: HealthService) -> Self {
        if service == .smtp { return line.hasPrefix("220 ") || line.hasPrefix("220-") ? .smtp : .invalid }
        let parts = line.split(separator: " ", maxSplits: 2)
        guard service == .https || service == .serviceHTTPS, parts.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(parts[0]),
              parts[1].count == 3, let n = Int(parts[1]), (200...599).contains(n) else { return .invalid }
        return .http(n)
    }
}

enum HealthProbe {
    enum Method: String { case head = "HEAD", get = "GET", handshake, greeting }

    static func run(_ target: HealthTarget) async -> HealthResult {
        await check(target, send: HealthConnection.request)
    }

    // One deadline, one validated Wi-Fi target. Publish only the final result.
    static func check(_ target: HealthTarget,
                      send: (HealthTarget, Method, DispatchTime) async -> HealthResult) async -> HealthResult {
        guard !Task.isCancelled else { return .invalid }
        let end = DispatchTime.now() + 10
        switch target.service {
        case .off: return .invalid
        case .tlsOnly: return await send(target, .handshake, end)
        case .smtp: return await send(target, .greeting, end)
        case .https, .serviceHTTPS: break
        }
        let first = await send(target, .head, end)
        guard target.service == .https, case .http(let status) = first,
              (400...599).contains(status), status != 429, status != 503 else { return first }
        guard !Task.isCancelled else { return .invalid }
        guard DispatchTime.now() < end else { return .timeout }
        return await send(target, .get, end)
    }
}

// Only this serial queue accesses the connection, continuation and timeout.
// Trust evaluation stays with macOS. The original DNS name is the TLS identity.
private final class HealthConnection: @unchecked Sendable {
    private let queue = DispatchQueue(label: "WiFiRoute.health")
    private var socket: NWConnection?
    private var deadline: DispatchWorkItem?
    private var completion: CheckedContinuation<HealthResult, Never>?
    private var interrupted = false
    private var buffer = Data()

    static func request(_ target: HealthTarget, method: HealthProbe.Method, end: DispatchTime) async -> HealthResult {
        let probe = HealthConnection()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                probe.queue.async {
                    probe.completion = reply
                    if probe.interrupted { probe.finish(.invalid) } else { probe.start(target, method: method, end: end) }
                }
            }
        } onCancel: {
            probe.queue.async {
                probe.interrupted = true
                probe.finish(.invalid)
            }
        }
    }

    private func finish(_ result: HealthResult) {
        guard let reply = completion else { return }
        completion = nil
        deadline?.cancel()
        deadline = nil
        socket?.stateUpdateHandler = nil
        socket?.cancel()
        socket = nil
        reply.resume(returning: result)
    }

    private func start(_ target: HealthTarget, method: HealthProbe.Method, end: DispatchTime) {
        guard DispatchTime.now() < end else { finish(.timeout); return }
        guard target.service != .off, valid(target.name), family(target.name) == nil,
              RecoveryRequest.publicAddress(target.route.ip) else { finish(.invalid); return }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, target.name)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredInterfaceType = .wifi
        let connection = NWConnection(host: NWEndpoint.Host(target.route.ip),
                                      port: target.service == .smtp ? 465 : 443, using: parameters)
        socket = connection
        let timer = DispatchWorkItem { [weak self] in self?.finish(.timeout) }
        deadline = timer
        queue.asyncAfter(deadline: end, execute: timer)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.completion != nil else { return }
            switch state {
            case .ready:
                switch method {
                case .handshake:
                    // NWConnection reached ready with the system TLS policy and the original hostname.
                    self.finish(.tlsReady)
                case .greeting:
                    self.readLine(.smtp)
                case .head, .get:
                    let request = "\(method.rawValue) / HTTP/1.1\r\nHost: \(target.name)\r\nConnection: close\r\n\r\n"
                    self.socket?.send(content: Data(request.utf8), completion: .contentProcessed { [weak self] error in
                        if let error { self?.finish(.failure(error)) } else { self?.readLine(.https) }
                    })
                }
            case .failed(let error), .waiting(let error): self.finish(.failure(error))
            case .cancelled: self.finish(.invalid)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func readLine(_ service: HealthService) {
        socket?.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, end, error in
            guard let self, self.completion != nil else { return }
            if let data { self.buffer.append(data) }
            if let newline = self.buffer.firstIndex(of: 10) {
                let line = String(decoding: self.buffer[..<newline], as: UTF8.self)
                    .trimmingCharacters(in: .newlines)
                self.finish(.firstLine(line, for: service))
            } else if let error { self.finish(.failure(error)) }
            else if end || self.buffer.count >= 2048 { self.finish(.invalid) }
            else { self.readLine(service) }
        }
    }
}

struct HealthSample {
    let target: HealthTarget
    let result: HealthResult
    let date: Date
    var isWarning: Bool {
        if case .http(let status) = result { return target.service.warns(for: status) }
        return false
    }

    var needsRecheck: Bool { result.code != nil && !isWarning }
    var checkTime: String { date.formatted(date: .omitted, time: .standard) }

    func due(at now: Date, minutes: Int) -> Bool {
        guard minutes > 0 else { return false }
        return date > now || now.timeIntervalSince(date) >= (needsRecheck ? 60 : Double(minutes * 60))
    }

    var detail: String {
        let response: String
        if case .http(let status) = result, isWarning {
            response = bi("Предупреждение", "Warning") + " · HTTP \(status) · " + HealthService.warningText(status)
        } else {
            response = result.detail
        }
        return target.service.label + " · " + response + " · " + checkTime
    }
}

@MainActor final class HealthMonitor: ObservableObject {
    typealias Probe = (HealthTarget) async -> HealthResult
    static let intervals = [0, 5, 15, 60]
    @Published private(set) var samples = [String: HealthSample]()
    @Published private(set) var running = false
    @Published private(set) var checking = Set<String>()
    private struct Retry {
        let attempt: Int
        let checked: Date
        var due: Date { checked.addingTimeInterval(attempt == 1 ? 5 : 15) }
    }
    @Published private var retries = [String: Retry]()
    var retrying: Set<String> { Set(retries.keys) }
    func lastCheck(_ name: String) -> Date? { retries[name]?.checked ?? samples[name]?.date }
    var requestInspection: (() -> Void)?
    private let delay: WakeRefresh.Delay
    private var retryTask: Task<Void, Never>?
    private let clock: @MainActor () -> Date

    private struct ConnectionState: Equatable {
        let vpn, traffic: String
        let gateways: [String: Route]
        let addresses: Set<String>?
    }
    private var connection: ConnectionState?
    @Published private(set) var minutes: Int
    @Published private(set) var options: [String: HealthService]
    private let defaults: UserDefaults
    private let log: SupportLog
    private let probe: Probe
    private var task: Task<Void, Never>?
    private var lastTargets = [HealthTarget]()
    private var generation = 0

    init(defaults: UserDefaults, log: SupportLog, defaultMinutes: Int,
         clock: @escaping @MainActor () -> Date = Date.init,
         delay: @escaping WakeRefresh.Delay = { try await Task.sleep(for: .seconds($0)) },
         probe: @escaping Probe = HealthProbe.run) {
        self.clock = clock
        self.delay = delay
        self.defaults = defaults
        self.log = log
        self.probe = probe
        let saved = defaults.object(forKey: "health.minutes") as? Int ?? defaultMinutes
        minutes = Self.intervals.contains(saved) ? saved : 0
        options = (defaults.dictionary(forKey: "health.services") as? [String: String] ?? [:])
            .compactMapValues(HealthService.init(rawValue:))
    }

    func awaitingResponse(_ name: String) -> Bool {
        checking.contains(name) || retries[name] != nil || samples[name]?.needsRecheck == true
    }

    func interval(_ value: Int) {
        guard Self.intervals.contains(value) else { return }
        invalidate()
        minutes = value
        defaults.set(value, forKey: "health.minutes")
    }

    func setService(_ value: HealthService?, for name: String) {
        cancel()
        options[name] = value
        samples[name] = nil
        defaults.set(options.mapValues(\.rawValue), forKey: "health.services")
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        retryTask?.cancel()
        retryTask = nil
        checking = []
        retries = [:]
        running = false
    }

    func invalidate() {
        cancel()
        connection = nil
        lastTargets = []
        samples = [:]
    }

    // One timer for all sites. A timer only requests a fresh DNS and route
    // inspection. It never opens a socket against a previously saved address.
    private func scheduleRecheck() {
        guard retryTask == nil, requestInspection != nil, minutes > 0 else { return }
        let failures = samples.values.filter(\.needsRecheck).map { $0.date.addingTimeInterval(60) }
        guard let next = (failures + retries.values.map(\.due)).min() else { return }
        let seconds = Int(min(60, max(0, next.timeIntervalSince(clock()).rounded(.up))))
        let ticket = generation
        retryTask = Task { [weak self, delay] in
            do { try await delay(seconds) } catch { return }
            guard !Task.isCancelled, let self, self.generation == ticket else { return }
            self.retryTask = nil
            self.requestInspection?()
        }
    }

    func update(names: [String], report: Report, paused: Set<String>, now override: Date? = nil) {
        let now = override ?? clock()
        guard minutes > 0 else { return }
        let state = ConnectionState(vpn: report.summary.vpn, traffic: report.summary.traffic,
                                    gateways: report.gateways, addresses: report.interfaceIPv4)
        if let connection, state != connection { invalidate() }
        connection = state
        let targets = HealthTarget.list(names, report: report, options: options, paused: paused)
        if targets != lastTargets {
            cancel()
            lastTargets = targets
            samples = samples.filter { targets.contains($0.value.target) }
        }
        guard !running else { return }
        let due = targets.filter {
            if let retry = retries[$0.name] { return retry.checked > now || retry.due <= now }
            return samples[$0.name]?.due(at: now, minutes: minutes) ?? true
        }
        guard !due.isEmpty else { scheduleRecheck(); return }
        retryTask?.cancel()
        retryTask = nil
        checking = Set(due.map(\.name))
        let ticket = generation
        running = true
        task = Task { [weak self, probe] in
            await withTaskGroup(of: (HealthTarget, HealthResult, Int).self) { group in
                var work = due.makeIterator()
                func submit(_ target: HealthTarget) {
                    group.addTask {
                        guard !Task.isCancelled else { return (target, .invalid, 0) }
                        let start = DispatchTime.now().uptimeNanoseconds
                        let value = await probe(target)
                        return (target, value, Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
                    }
                }
                for _ in 0..<3 { if let target = work.next() { submit(target) } }
                for await (target, result, ms) in group {
                    guard !Task.isCancelled, let self, self.generation == ticket else { group.cancelAll(); return }
                    self.checking.remove(target.name)
                    let finished = self.clock()
                    let attempt = self.retries[target.name]?.attempt ?? 0
                    // An established fault gets one probe per minute, without
                    // restarting the initial burst on each failed minute check.
                    if result.transient && attempt < 2 && self.requestInspection != nil
                        && self.samples[target.name]?.needsRecheck != true {
                        self.samples[target.name] = nil
                        self.retries[target.name] = Retry(attempt: attempt + 1, checked: finished)
                    } else {
                        self.retries[target.name] = nil
                        self.samples[target.name] = HealthSample(target: target, result: result, date: finished)
                        if let fault = result.fault(target: target, report: report, elapsed: ms) { self.log.record(fault) }
                    }
                    if let target = work.next() { submit(target) }
                }
            }
            guard let self, self.generation == ticket else { return }
            self.running = false
            self.task = nil
            self.scheduleRecheck()
        }
    }
}
