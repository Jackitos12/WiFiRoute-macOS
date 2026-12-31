import Foundation

// This manual check reads HTML only after an explicit click. A response from another
// server is never counted as a success for the original host.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else { completionHandler(.rejectProtectionSpace, nil) }
    }
}

struct SiteCheck: Identifiable {
    let id: String
}

struct WebCheck {
    var issue: SupportFault?
    var dns = [String]()
    var status = ""
    var links = [String]()
    var ms: Int?
    var code: Int?
    var error = ""
    static func endpoint(_ host: String) -> URL? {
        guard valid(host) else { return nil }
        return URL(string: family(host) == "inet6" ? "https://[\(host)]/" : "https://\(host)/")
    }

    static func description(_ status: Int) -> String {
        switch status {
        case 200...299: return "Сервер ответил"
        case 300...399: return "Перенаправление"
        case 401, 403: return "Доступ ограничен"
        case 404: return "Страница не найдена"
        case 400...499: return "Запрос отклонён"
        case 500...599: return "Ошибка сервера"
        default: return "Получен ответ"
        }
    }

    static func issue(for error: Error) -> SupportCode {
        switch (error as? URLError)?.code {
        case .cannotFindHost, .dnsLookupFailed: return .dns
        case .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: return .certificate
        case .secureConnectionFailed: return .tls
        case .timedOut: return .timeout
        case .cannotConnectToHost, .notConnectedToInternet: return .connect
        default: return .https
        }
    }

    static func problem(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .timedOut: return "Истекло время ожидания ответа"
        case .cannotFindHost, .dnsLookupFailed: return "DNS не нашёл адрес сайта"
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot: return SupportCode.certificate.title
        case .serverCertificateHasBadDate: return bi("Проверьте срок сертификата", "Check certificate dates")
        case .serverCertificateNotYetValid: return bi("Сертификат ещё не действует", "Certificate not yet valid")
        case .secureConnectionFailed:
            return "Не удалось подтвердить защищённое соединение HTTPS"
        case .notConnectedToInternet: return "Нет подключения к интернету"
        case .cannotConnectToHost: return "Не удалось подключиться к порту 443"
        default: return error.localizedDescription
        }
    }

    static func run(_ name: String, mode: HealthService? = nil) async -> WebCheck {
        let service: HealthService
        switch mode {
        case .https: service = .https
        case .serviceHTTPS: service = .serviceHTTPS
        default: service = .suggested(name)
        }
        var result = WebCheck()
        guard let url = endpoint(name) else { result.error = "Неверный адрес"; return result }
        let info: Report
        do {
            info = try inspect([name], [])
            result.dns = info.namesByIP.keys.sorted()
            result.status = info.status[name] ?? "Нет данных"
            if result.dns.isEmpty {
                result.issue = SupportFault(.https, .dns, report: info)
                result.error = "DNS не нашёл адрес сайта"
                return result
            }
        } catch {
            result.issue = SupportFault(.https, .inspect, system: SupportSystemError(error))
            result.error = error.localizedDescription
            return result
        }
        let path: SupportFault.WebPath = info.partial.contains(name) ? .partial :
            info.exceptions.contains(name) ? .wifiException : info.wifiSites.contains(name) ? .wifi :
            result.status == "VPN" ? .vpn : .unknown
        guard !Task.isCancelled else { return result }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.urlCredentialStorage = nil
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        let session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let start = DispatchTime.now().uptimeNanoseconds
            let (bytes, response) = try await session.bytes(from: url)
            result.ms = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            result.code = http.statusCode
            if (400...599).contains(http.statusCode) {
                result.issue = SupportFault(.https, .http, report: info, http: http.statusCode, elapsedMS: result.ms, route: path, service: service)
            }
            let redirect = (300...399).contains(http.statusCode) ? http.value(forHTTPHeaderField: "Location") : nil
            var html = Data()
            if http.mimeType?.lowercased() == "text/html" {
                do {
                    for try await byte in bytes {
                        html.append(byte)
                        if html.count >= PageLinks.limit || Task.isCancelled { break }
                    }
                } catch {
                    if !Task.isCancelled {
                        result.issue = SupportFault(.https, .body, report: info, system: SupportSystemError(error),
                                                    http: result.code, elapsedMS: result.ms, route: path)
                        result.error = "Страница прочитана не полностью"
                    }
                }
            }
            result.links = PageLinks.hosts(base: url, location: redirect, html: String(decoding: html, as: UTF8.self))
        } catch {
            let issue = Self.issue(for: error)
            result.issue = SupportFault(.https, issue, report: info, system: SupportSystemError(error), route: path)
            result.error = problem(error)
        }
        return result
    }
}
