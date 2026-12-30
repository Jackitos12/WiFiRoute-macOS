import Combine
import Foundation

struct ReleaseVersion: Comparable, Sendable {
    private let numbers: [Int]

    init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        let digits = parts.compactMap { Int($0) }
        guard parts.count == 3, digits.count == 3, digits.allSatisfy({ $0 >= 0 }),
            digits.map(String.init).joined(separator: ".") == value
        else { return nil }
        numbers = digits
    }

    var text: String { numbers.map(String.init).joined(separator: ".") }
    var tag: String { "v" + text }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
    }
}

enum UpdateFeed {
    static let endpoint = URL(string: "https://api.github.com/repos/Jackitos12/WiFiRoute-macOS/releases/latest")!

    private struct Release: Decodable {
        struct Asset: Decodable { let name, state: String }
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [Asset]
    }

    enum Problem: LocalizedError {
        case unavailable, limited, invalid, incomplete
        var errorDescription: String? {
            switch self {
            case .unavailable: return "GitHub недоступен. Повторите проверку позже."
            case .limited: return "GitHub ограничил число запросов. Повторите проверку через час."
            case .invalid: return "Не удалось проверить данные выпуска GitHub."
            case .incomplete: return "Образ или подпись ещё не готовы. Проверьте позже."
            }
        }
    }

    static func version(from data: Data, status: Int) throws -> ReleaseVersion {
        if status == 403 || status == 429 { throw Problem.limited }
        guard status == 200 else { throw Problem.unavailable }
        guard data.count <= 512 * 1024,
            let release = try? JSONDecoder().decode(Release.self, from: data),
            !release.draft, !release.prerelease,
            let version = ReleaseVersion(String(release.tag_name.dropFirst())),
            release.tag_name == version.tag
        else { throw Problem.invalid }
        let image = "WiFiRoute-\(version.text)-arm64.dmg"
        let files = Set(release.assets.filter { $0.state == "uploaded" }.map(\.name))
        guard files.contains(image), files.contains(image + ".sig")
        else { throw Problem.incomplete }
        return version
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    static func latest() async throws -> ReleaseVersion {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("WiFiRoute-UpdateCheck", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw Problem.invalid }
        return try version(from: data, status: http.statusCode)
    }
}

@MainActor final class UpdateChecker: ObservableObject {
    private let defaults: UserDefaults
    private let onFailure: (@MainActor (Error) -> Void)?
    private let fetch: () async throws -> ReleaseVersion
    private let current: ReleaseVersion?
    private var timer: AnyCancellable?
    private var task: Task<Void, Never>?
    @Published private(set) var latest: ReleaseVersion?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var checking = false
    @Published private(set) var error: String?
    @Published var automatic: Bool {
        didSet {
            guard automatic != oldValue else { return }
            defaults.set(automatic, forKey: "updates.automatic")
            schedule()
        }
    }

    init(
        installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        defaults: UserDefaults = .standard,
        onFailure: (@MainActor (Error) -> Void)? = nil,
        fetch: @escaping () async throws -> ReleaseVersion = UpdateFeed.latest
    ) {
        self.defaults = defaults
        self.onFailure = onFailure
        self.fetch = fetch
        current = ReleaseVersion(installed)
        automatic = defaults.object(forKey: "updates.automatic") as? Bool ?? true
        latest = defaults.string(forKey: "updates.latest").flatMap(ReleaseVersion.init)
        checkedAt = defaults.object(forKey: "updates.checked") as? Date
        if let attempt = defaults.object(forKey: "updates.attempt") as? Date, attempt != checkedAt {
            error = "Последняя проверка не удалась. Повторите позже."
        }
        schedule()
    }

    var available: ReleaseVersion? {
        guard let latest, let current, latest > current else { return nil }
        return latest
    }

    var status: String {
        if checking { return "Проверяем GitHub…" }
        if let error { return error }
        guard let current else { return "Не удалось определить версию WiFiRoute." }
        guard let latest, checkedAt != nil else { return "Проверок пока не было." }
        if latest > current { return "Доступна версия \(latest.text)" }
        return latest == current ? "Установлена последняя версия" : "Новых версий нет"
    }

    // Keep this independent of route refreshes. Recheck the deadline after sleep.
    private func schedule() {
        timer?.cancel()
        guard automatic else {
            task?.cancel()
            checking = false
            return
        }
        checkIfDue()
        timer = Timer.publish(every: 900, tolerance: 60, on: .main, in: .common)
            .autoconnect().sink { [weak self] _ in self?.checkIfDue() }
    }

    func checkIfDue(now: Date = Date()) {
        guard automatic, !checking else { return }
        let date = defaults.object(forKey: "updates.attempt") as? Date
        if let date, date <= now {
            let interval: TimeInterval = date == checkedAt && latest != nil ? 86400 : 3600
            if now.timeIntervalSince(date) < interval { return }
        }
        check()
    }

    func check() {
        guard !checking, current != nil else { return }
        checking = true
        error = nil
        task = Task { [weak self, fetch] in
            guard !Task.isCancelled else { return }
            let result: Result<ReleaseVersion, Error>
            do { result = .success(try await fetch()) }
            catch { result = .failure(error) }
            guard !Task.isCancelled, let self else { return }
            let now = Date()
            defaults.set(now, forKey: "updates.attempt")
            switch result {
            case .success(let version):
                latest = version
                checkedAt = now
                defaults.set(version.text, forKey: "updates.latest")
                defaults.set(now, forKey: "updates.checked")
            case .failure(let problem):
                self.onFailure?(problem)
                error = (problem as? UpdateFeed.Problem)?.errorDescription
                    ?? "Не удалось связаться с GitHub. Проверьте подключение."
            }
            checking = false
        }
    }
}
