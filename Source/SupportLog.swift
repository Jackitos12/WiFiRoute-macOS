import Foundation
import Combine

// This is an allowlist, not a blacklist of strings to redact. Never store an
// Error description, URL, site name, command, raw network output or preference dump.
enum SupportAction: String, Codable {
    case monitor, enable, disable, adopt, repair, pause, restore, automatic, https, related
    case webCheck, smtpCheck
    case updateCheck, updateInstall, startup, notifications, helper, exportList, importList, restoreList, diagnostics

    var title: String {
        switch self {
        case .webCheck: return bi("Авто · HTTPS", "Auto · HTTPS")
        case .smtpCheck: return bi("Авто · SMTP TLS", "Auto · SMTP TLS")
        case .monitor: return bi("Проверка маршрутов", "Route check")
        case .enable: return bi("Включение обхода", "Enable bypass")
        case .disable: return bi("Снятие обхода", "Disable bypass")
        case .adopt: return bi("Принятие маршрута", "Adopt route")
        case .repair: return bi("Обновление шлюза", "Update gateway")
        case .pause: return bi("Пауза", "Pause")
        case .restore: return bi("Восстановление", "Restore")
        case .automatic: return bi("Автовосстановление", "Auto recovery")
        case .https: return bi("Проверка сайта", "Website check")
        case .related: return bi("Связанные домены", "Related domains")
        case .updateCheck: return bi("Поиск обновления", "Update check")
        case .updateInstall: return bi("Установка обновления", "Update installation")
        case .startup: return bi("Автозапуск", "Login item")
        case .notifications: return bi("Уведомления", "Notifications")
        case .helper: return bi("Служба", "Helper")
        case .exportList: return bi("Экспорт списка", "Export sites")
        case .importList: return bi("Импорт списка", "Import sites")
        case .restoreList: return bi("Возврат списка", "Restore sites")
        case .diagnostics: return bi("Диагностика", "Diagnostics")
        }
    }
}

enum SupportCode: String, Codable, CaseIterable {
    case inspect = "RT01", changed = "RT02", apply = "RT03", verify = "RT04", mismatch = "RT05"
    case dns = "DNS01", shared = "RT06", gateway = "RT07", partial = "RT08", lost = "RT09"
    case sourceIP = "RT10"
    case policy = "AUTO01", permission = "AUTO02", connection = "AUTO03", worker = "AUTO04", registration = "AUTO05"
    case https = "WEB01", http = "WEB02", body = "WEB03", related = "WEB04"
    case certificate = "TLS01", tls = "TLS02", timeout = "WEB05", connect = "WEB06", response = "WEB07"
    case feed = "UP01", rate = "UP02", download = "UP03", signature = "UP04", stage = "UP05", restart = "UP06"
    case login = "OS01", notices = "OS02", denied = "OS03"
    case archive = "FILE01", clipboard = "OS04", terminal = "OS05"

    var title: String {
        switch self {
        case .inspect: return bi("Не удалось прочитать сеть или маршруты", "Network inspection failed")
        case .changed: return bi("Проверка плана остановила действие", "Plan validation stopped the action")
        case .apply: return bi("Не удалось изменить маршрут", "Route change failed")
        case .verify: return bi("Не удалось перепроверить маршруты", "Could not recheck routes")
        case .mismatch: return bi("Фактические маршруты отличаются от плана", "Result differs from planned routes")
        case .dns: return bi("DNS не вернул адрес", "DNS lookup failed")
        case .shared: return bi("Выбор ограничен общим IP", "Shared IP limits selection")
        case .gateway: return bi("Изменился или недоступен шлюз Wi-Fi", "Wi-Fi gateway changed or unavailable")
        case .partial: return bi("Исключение работает частично", "Partial bypass")
        case .sourceIP: return bi("Маршрут ссылается на прежний IP Wi-Fi", "Route still uses the previous Wi-Fi IP")
        case .lost: return bi("Управляемый обход требует проверки", "Managed bypass needs review")
        case .policy: return bi("Правила не разрешают восстановление", "Recovery blocked by policy")
        case .permission: return bi("Нет разрешения помощника", "Helper not authorized")
        case .connection: return bi("Сбой связи с помощником", "Helper connection failed")
        case .worker: return bi("Помощник остановил восстановление", "Helper stopped recovery")
        case .registration: return bi("Сбой регистрации или отключения службы", "Helper registration change failed")
        case .https: return bi("Сбой соединения HTTPS", "HTTPS connection failed")
        case .http: return bi("Сервер вернул ошибку HTTP", "Server returned an HTTP error")
        case .body: return bi("Страница прочитана не полностью", "Incomplete HTTP response")
        case .related: return bi("Не удалось проверить связанные домены", "Related domain check failed")
        case .certificate: return bi("macOS не доверяет сертификату", "macOS does not trust the certificate")
        case .tls: return bi("Не удалось установить соединение TLS", "TLS handshake failed")
        case .timeout: return bi("Сервер не ответил вовремя", "Server timed out")
        case .connect: return bi("Не удалось подключиться к серверу", "Could not connect to server")
        case .response: return bi("Не получен ожидаемый ответ сервера", "Unexpected or missing server response")
        case .feed: return bi("Не удалось проверить выпуск", "Release check failed")
        case .rate: return bi("GitHub ограничил число запросов", "GitHub rate limit")
        case .download: return bi("Ошибка загрузки обновления", "Update download failed")
        case .signature: return bi("Не удалось проверить подпись обновления", "Update signature check failed")
        case .stage: return bi("Ошибка подготовки обновления", "Update staging failed")
        case .restart: return bi("Сбой замены или перезапуска", "Replacement or relaunch failed")
        case .login: return bi("Не удалось изменить автозапуск", "Login item change failed")
        case .notices: return bi("Сбой службы уведомлений", "Notification service failed")
        case .denied: return bi("Уведомления не разрешены", "Notifications not authorized")
        case .archive: return bi("Ошибка чтения, записи или проверки списка", "List read, write or validation failed")
        case .clipboard: return bi("Буфер обмена недоступен", "Clipboard unavailable")
        case .terminal: return bi("Не удалось открыть Терминал", "Terminal launch failed")
        }
    }

    static func install(_ phase: String?) -> Self {
        switch phase {
        case "Проверка подписи…": return .signature
        case "Подготовка обновления…": return .stage
        case "Перезапуск…": return .restart
        case let text? where text.hasPrefix("Скачивание "): return .download
        default: return .feed
        }
    }
}

struct SupportSystemError: Codable, Equatable {
    enum Source: String, Codable { case url, posix, cocoa, osStatus, service, notifications }
    let source: Source
    let number: Int

    init?(_ error: Error) {
        let ns = error as NSError
        switch ns.domain {
        case NSURLErrorDomain: source = .url
        case NSPOSIXErrorDomain: source = .posix
        case NSCocoaErrorDomain: source = .cocoa
        case NSOSStatusErrorDomain: source = .osStatus
        case "SMAppServiceErrorDomain", "SMErrorDomain": source = .service
        case "UNErrorDomain": source = .notifications
        default: return nil
        }
        number = ns.code
    }
}

struct SupportBuild: Codable, Equatable {
    let app: [Int]
    let build: Int
    let macOS: [Int]
    enum Edition: String, Codable { case personal, standard }
    let edition: Edition
    init(bundle: Bundle = .main) {
        let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        app = raw.split(separator: ".").compactMap { Int($0) }
        build = Int(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        let os = ProcessInfo.processInfo.operatingSystemVersion
        macOS = [os.majorVersion, os.minorVersion, os.patchVersion]
        edition = UpdatePackage.bundleID == "io.github.Jackitos12.WiFiRoute" ? .standard : .personal
    }
    var version: String { app.map(String.init).joined(separator: ".") }
}

struct SupportNetwork: Codable, Equatable {
    enum Connection: String, Codable { case connected, disconnected, unknown }
    let vpn: Connection
    let wifi: Connection
    let gatewayV4, gatewayV6, noIPv6: Bool
    let sites, checked, exceptions, managedRoutes, shared, dnsFailures, partial, stale: Int
    let addressesV4, addressesV6: Int
    let additions, removals, repairs, unavailable, externalCandidates: Int

    init?(_ report: Report) {
        guard report.summary.ready else { return nil }
        vpn = report.summary.vpn == "Подключён" ? .connected :
            report.summary.vpn == "Не подключён" ? .disconnected : .unknown
        gatewayV4 = report.gateways["inet"] != nil
        gatewayV6 = report.gateways["inet6"] != nil
        wifi = report.summary.wifi == "Подключён" ? .connected :
            report.summary.wifi == "Нет шлюза" ? .disconnected : .unknown
        noIPv6 = report.summary.noIPv6
        sites = report.status.count
        checked = report.selectedNames.count
        exceptions = report.exceptions.count
        managedRoutes = report.existing.count
        shared = report.sharedIPs.count
        dnsFailures = report.dnsFailures.count
        partial = report.partial.count
        stale = report.staleSites.union(report.staleSources).count
        additions = report.plan.additions.count
        removals = report.plan.removals.count
        repairs = report.repairs.count
        unavailable = report.unavailableIPs.count
        externalCandidates = report.candidates.count
        addressesV4 = report.namesByIP.keys.filter { family($0) == "inet" }.count
        addressesV6 = report.namesByIP.keys.filter { family($0) == "inet6" }.count
    }

    static func findings(_ r: Report, review: RouteReview) -> [SupportCode] {
        guard r.summary.ready else { return [] }
        var codes = [SupportCode]()
        if !r.dnsFailures.isEmpty { codes.append(.dns) }
        if !r.sharedIPs.isEmpty { codes.append(.shared) }
        if !r.staleSites.isEmpty || (!review.issues.isEmpty && r.gateways.isEmpty) { codes.append(.gateway) }
        if !r.staleSources.isEmpty { codes.append(.sourceIP) }
        if !r.partial.isEmpty { codes.append(.partial) }
        let unresolved = Set(review.issues.keys).subtracting(r.dnsFailures).subtracting(r.staleSites).subtracting(r.staleSources).subtracting(r.partial)
        if !unresolved.isEmpty && !r.gateways.isEmpty { codes.append(.lost) }
        return codes
    }
}

enum SupportSeverity: String, Codable {
    case error, warning

    var title: String {
        self == .warning ? bi("Предупреждение", "Warning") : bi("Ошибка", "Error")
    }
}

struct SupportFault: Codable, Equatable {
    let build: SupportBuild
    let action: SupportAction
    let code: SupportCode
    let network: SupportNetwork?
    let system: SupportSystemError?
    let http: Int?
    let elapsedMS: Int?
    let route: WebPath?
    // One-based position in the local list when the incident occurred. Never a hostname.
    let siteNumber: Int?
    // 2.2.0 recorded a position, not the site identity. Never reinterpret it from today's list.
    let severity: SupportSeverity?
    var level: SupportSeverity? {
        if code == .http, http == 400 || http == 401, action == .webCheck || action == .https {
            return severity
        }
        return .error
    }
    var levelTitle: String { level?.title ?? bi("Ранее", "Earlier") }
    var description: String {
        if level == .warning, let http { return HealthService.warningText(http) }
        if level == nil { return bi("Тип адреса не сохранён", "Address type not recorded") }
        if code == .certificate, let system {
            if system.source == .osStatus { return HealthResult.certificate(system.number).title }
            if system.source == .url { return WebCheck.problem(URLError(URLError.Code(rawValue: system.number))) }
        }
        return code.title
    }
    enum WebPath: String, Codable { case wifiException, wifi, vpn, partial, unknown }
    init(_ action: SupportAction, _ code: SupportCode, report: Report? = nil,
         system: SupportSystemError? = nil, http: Int? = nil, elapsedMS: Int? = nil, route: WebPath? = nil,
         siteNumber: Int? = nil, service: HealthService = .https) {
        let warning = (action == .https || action == .webCheck) && code == .http && service.warns(for: http)
        self.severity = warning ? .warning : .error
        self.siteNumber = siteNumber
        self.build = SupportBuild()
        self.action = action
        self.code = code
        network = report.flatMap(SupportNetwork.init)
        self.system = system
        self.http = http
        self.elapsedMS = elapsedMS
        self.route = route
    }
    func sameFailure(as other: Self) -> Bool {
        level == other.level && build == other.build && action == other.action && code == other.code && system == other.system &&
            siteNumber == other.siteNumber && network == other.network && http == other.http && route == other.route
    }
}

struct SupportEntry: Codable, Identifiable, Equatable {
    let id: UUID
    var first: Date
    var last: Date
    var repeats: Int
    var fault: SupportFault
}

struct SupportReport: Identifiable {
    let id = UUID()
    let date: Date
    let entries: [SupportEntry]
    let current: SupportNetwork?
    var reference: String { String(id.uuidString.prefix(8)) }
    var subject: String { "WiFiRoute " + SupportBuild().version + " · " + (entries.first?.fault.code.rawValue ?? "Support") + " · " + reference }
    var filename: String { "WiFiRoute-\(reference).txt" }

    static func recent(_ entries: [SupportEntry], now: Date) -> [SupportEntry] {
        Array(entries.filter { $0.last >= now.addingTimeInterval(-86400) && $0.last <= now }.prefix(30))
    }

    func text() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func json<T: Encodable>(_ item: T) throws -> String {
            String(decoding: try encoder.encode(item), as: UTF8.self)
        }
        var lines = ["WiFiRoute Support / 1", "Report: " + reference,
                     "UTC: " + date.ISO8601Format(), "Version: " + SupportBuild().version,
                     "System: " + (try json(SupportBuild())), "Current: " + (try json(current)),
                     "Entries: \(entries.count)"]
        for entry in entries {
            lines.append("")
            lines.append(entry.fault.levelTitle + " · " + entry.fault.code.rawValue + " · " + entry.fault.description)
            lines.append(entry.fault.action.title + " · " + entry.last.ISO8601Format() + " · ×\(entry.repeats)")
            lines.append(try json(entry))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

@MainActor final class SupportLog: ObservableObject {
    static let shared = SupportLog(defaults: .standard)
    static let limits = [0, 1, 7, 30]
    private let store: UserDefaults
    private let key = "support.errors.v1"
    private let durationKey = "support.days.v1"
    @Published private(set) var entries: [SupportEntry] = []
    @Published private(set) var days = 7

    init(defaults: UserDefaults, now: Date = Date()) {
        store = defaults
        if let value = defaults.object(forKey: durationKey) as? Int, Self.limits.contains(value) { days = value }
        if let data = defaults.data(forKey: key) {
            if let saved = try? JSONDecoder().decode([SupportEntry].self, from: data) { entries = saved }
            else { defaults.removeObject(forKey: key) }
        }
        prune(now: now)
    }

    func retention(_ days: Int, now: Date = Date()) {
        guard Self.limits.contains(days) else { return }
        self.days = days
        store.set(days, forKey: durationKey)
        prune(now: now)
    }

    func clear() {
        entries = []
        store.removeObject(forKey: key)
    }

    func prune(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let kept = days == 0 ? [] : Array(entries.filter { $0.last >= cutoff && $0.last <= now }.prefix(150))
        if kept != entries { persist(kept) }
    }

    private func persist(_ value: [SupportEntry]) {
        if value.isEmpty { clear(); return }
        guard let data = try? JSONEncoder().encode(value) else { return }
        entries = value
        store.set(data, forKey: key)
    }

    func record(_ fault: SupportFault, at now: Date = Date()) {
        guard days > 0 else { return }
        prune(now: now)
        var list = entries
        let window: TimeInterval = fault.action == .webCheck || fault.action == .smtpCheck ? 6 * 3600 : 600
        if let index = list.firstIndex(where: { $0.fault.sameFailure(as: fault) && now.timeIntervalSince($0.first) < window }) {
            var item = list.remove(at: index)
            item.last = now
            item.repeats = min(item.repeats, 999999) + 1
            item.fault = fault
            list.insert(item, at: 0)
        } else {
            list.insert(SupportEntry(id: UUID(), first: now, last: now, repeats: 1, fault: fault), at: 0)
        }
        persist(Array(list.prefix(150)))
    }
}
