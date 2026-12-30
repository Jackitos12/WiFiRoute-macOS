import AppKit
import CryptoKit
import Darwin

struct InstallFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct UpdatePackage: Sendable {
    static let publicKey = "BJ6aqfzjUcxEiqgG2d7pXkMHRu+R7OlEpslJ6W8rPBwWSAX+OarUhpOmzQ1uONq/re+d4slYxC2xqJlrgemwPaA="
    static let bundleID = "io.github.Jackitos12.WiFiRoute"
    static let maxImage = 64 * 1024 * 1024
    let version: ReleaseVersion
    var name: String { "WiFiRoute-\(version.text)-arm64.dmg" }

    func verify(image: Data, signature: Data, pin: String = publicKey) throws {
        guard !image.isEmpty, image.count <= Self.maxImage, signature.count <= 128,
            let raw = Data(base64Encoded: pin),
            let key = try? P256.Signing.PublicKey(x963Representation: raw),
            let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { throw InstallFailure("Не удалось прочитать образ или его подпись.") }
        var message = Data(("WiFiRoute Update v1\n" + name + "\n").utf8)
        message.append(image)
        guard key.isValidSignature(sig, for: message) else {
            throw InstallFailure("Подпись обновления не совпадает. Установка остановлена.")
        }
    }

    func validateBundle(_ url: URL, identifier: String = bundleID) throws {
        // Read the plist directly. Bundle(path:) can refer to a previous version at the same path.
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
            let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
                as? [String: Any],
            info["CFBundleIdentifier"] as? String == identifier,
            info["CFBundleShortVersionString"] as? String == version.text,
            info["CFBundleExecutable"] as? String == "WiFiRoute",
            info["CFBundlePackageType"] as? String == "APPL",
            FileManager.default.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS/WiFiRoute").path)
        else { throw InstallFailure("Версия или тип сборки WiFiRoute не совпадает.") }
        try Self.tool("/usr/bin/codesign", ["--verify", "--strict", "--deep", url.path],
                      error: "Не удалось проверить целостность приложения.")
    }

    // Only fixed executables and individual arguments. No shell or administrator request.
    static func tool(_ path: String, _ args: [String], error: String, timeout: TimeInterval = 60) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_HOST": "github.com",
        ]
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        guard done.wait(timeout: .now() + timeout) == .success else {
            if process.isRunning { process.terminate() }
            throw InstallFailure("Превышено время ожидания. " + error)
        }
        guard process.terminationStatus == 0 else { throw InstallFailure(error) }
    }

    private func file(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, (1...limit).contains(size)
        else { throw InstallFailure("Некорректный файл обновления.") }
        return try Data(contentsOf: url)
    }

    // All disk and network work is off the main actor. The image is never mounted before verification.
    func prepare(in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        try await download(into: folder)
        await progress("Проверка подписи…")
        let image = folder.appendingPathComponent(name)
        let signature = image.appendingPathExtension("sig")
        try verify(image: file(image, limit: Self.maxImage), signature: file(signature, limit: 128))
        await progress("Подготовка обновления…")
        let fm = FileManager.default
        let mount = folder.appendingPathComponent("mount")
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        try Self.tool("/usr/bin/hdiutil", [
            "attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen",
            "-mountpoint", mount.path, image.path,
        ], error: "Не удалось открыть проверенный образ.")
        let source = mount.appendingPathComponent("WiFiRoute.app")
        let candidate = folder.appendingPathComponent("WiFiRoute.app")
        let copy = Result {
            try validateBundle(source)
            try fm.copyItem(at: source, to: candidate)
            try validateBundle(candidate)
        }
        try Self.tool("/usr/bin/hdiutil", ["detach", "-quiet", mount.path],
                      error: "Не удалось извлечь образ. Извлеките его в Finder и повторите проверку.")
        try copy.get()
    }

    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.port == nil || url.port == 443,
            url.user == nil, url.password == nil, let host = url.host?.lowercased()
        else { return false }
        return ["github.com", "release-assets.githubusercontent.com",
                "objects.githubusercontent.com", "github-releases.githubusercontent.com"].contains(host)
    }

    private final class Assets: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(UpdatePackage.allowed(request.url) ? request : nil)
        }
    }

    func download(into folder: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config, delegate: Assets(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        for file in [name + ".sig", name] {
            let limit = file == name ? Self.maxImage : 128
            let url = URL(string: "https://github.com/Jackitos12/WiFiRoute-macOS/releases/download/\(version.tag)/\(file)")!
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                Self.allowed(http.url), response.expectedContentLength <= limit
            else { throw InstallFailure("Файл обновления недоступен на GitHub.") }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw InstallFailure("Слишком большой файл обновления.") }
                data.append(byte)
            }
            try data.write(to: folder.appendingPathComponent(file), options: .withoutOverwriting)
        }
    }
}

// Keep both bundles intact until Launch Services confirms the new process is running.
struct AppReplacement {
    let installed: URL
    let candidate: URL
    private let identity: Identity

    private struct Identity: Equatable {
        let volume: dev_t
        let file: ino_t
    }

    private static func identity(_ url: URL) throws -> Identity {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw InstallFailure("Не удалось определить расположение приложения.")
        }
        return Identity(volume: info.st_dev, file: info.st_ino)
    }

    var originalInPlace: Bool { (try? Self.identity(installed)) == identity }

    init(installed: URL, candidate: URL) throws {
        self.installed = installed
        self.candidate = candidate
        identity = try Self.identity(installed)
    }

    private func exchange() throws {
        guard renamex_np(installed.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
            throw InstallFailure("macOS не разрешила замену. Проверьте права на папку приложения.")
        }
    }

    @MainActor func perform(launch: (URL) async throws -> Void) async throws {
        guard try Self.identity(installed) == identity else {
            throw InstallFailure("Копия WiFiRoute изменилась. Перезапустите приложение.")
        }
        let replacement = try Self.identity(candidate)
        try exchange()
        do {
            try await launch(installed)
        } catch {
            do {
                guard try Self.identity(installed) == replacement, try Self.identity(candidate) == identity
                else { throw InstallFailure("Файлы были перемещены.") }
                try exchange()
            } catch {
                throw InstallFailure("Не удалось вернуть старую версию. Сохранённая копия — " + candidate.path)
            }
            throw InstallFailure("Новая версия не запустилась. Возвращена предыдущая. " + error.localizedDescription)
        }
    }
}

@MainActor enum AppInstaller {
    static var replacing = false

    private static func launch(_ url: URL) async throws {
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        options.activates = true
        let child = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        guard child.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            child.bundleIdentifier == UpdatePackage.bundleID,
            child.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        else { throw InstallFailure("Не удалось подтвердить запуск нужной копии.") }
        for _ in 0..<100 {
            if child.isTerminated { break }
            if child.isFinishedLaunching {
                try await Task.sleep(for: .seconds(1))
                if !child.isTerminated { return }
                break
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        if !child.isTerminated { child.terminate() }
        throw InstallFailure("Запуск WiFiRoute не подтверждён.")
    }

    static func install(_ version: ReleaseVersion, progress: @escaping @MainActor (String) -> Void) async throws {
        let fm = FileManager.default
        let app = Bundle.main.bundleURL
        let parent = app.deletingLastPathComponent()
        guard Bundle.main.bundleIdentifier == UpdatePackage.bundleID,
            let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            let current = ReleaseVersion(raw), version > current
        else { throw InstallFailure("Обновление не соответствует установленной версии.") }
        guard !app.path.contains("/AppTranslocation/"), fm.isWritableFile(atPath: parent.path),
            try app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly == false
        else { throw InstallFailure("Поместите WiFiRoute в доступную для записи папку и запустите оттуда.") }
        progress("Проверка выпуска…")
        guard try await UpdateFeed.latest() == version else {
            throw InstallFailure("Выпуск изменился. Нажмите «Проверить сейчас».")
        }
        let folder = parent.appendingPathComponent(".WiFiRoute-update-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let staged = folder.appendingPathComponent("WiFiRoute.app")
        let mount = folder.appendingPathComponent("mount")
        let swap = try AppReplacement(installed: app, candidate: staged)
        var committed = false
        defer {
            // Never discard a recovery copy or recurse into an attached image.
            if (swap.originalInPlace || (committed && !fm.fileExists(atPath: staged.path)))
                && (!fm.fileExists(atPath: mount.path) || (try? fm.contentsOfDirectory(atPath: mount.path).isEmpty) == true) {
                try? fm.removeItem(at: folder)
            }
        }
        let package = UpdatePackage(version: version)
        progress("Скачивание " + version.text + "…")
        try await package.prepare(in: folder, progress: progress)
        try await UpdatePackage(version: current).validateInstalled(app)
        progress("Перезапуск…")
        replacing = true
        defer { replacing = false }
        try await swap.perform(launch: launch)
        // The former bundle remains recoverable, including when the Trash is unavailable.
        try? fm.trashItem(at: staged, resultingItemURL: nil)
        committed = true
    }
}

extension UpdatePackage {
    func validateInstalled(_ app: URL) async throws {
        try validateBundle(app)
    }
}
