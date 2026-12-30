import Foundation

// Requests are only made after an explicit click. A response from another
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

    static func problem(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .timedOut: return "Истекло время ожидания ответа"
        case .cannotFindHost, .dnsLookupFailed: return "DNS не нашёл адрес сайта"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return "Не удалось подтвердить защищённое соединение HTTPS"
        case .notConnectedToInternet: return "Нет подключения к интернету"
        case .cannotConnectToHost: return "Не удалось подключиться к порту 443"
        default: return error.localizedDescription
        }
    }

    static func run(_ name: String) async -> WebCheck {
        var result = WebCheck()
        guard let url = endpoint(name) else { result.error = "Неверный адрес"; return result }
        do {
            let info = try inspect([name], [])
            result.dns = info.namesByIP.keys.sorted()
            result.status = info.status[name] ?? "Нет данных"
            if result.dns.isEmpty { result.error = "DNS не нашёл адрес сайта"; return result }
        } catch { result.error = error.localizedDescription; return result }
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
                let redirect = (300...399).contains(http.statusCode) ? http.value(forHTTPHeaderField: "Location") : nil
                var html = Data()
                if http.mimeType?.lowercased() == "text/html" {
                    do {
                        for try await byte in bytes {
                            html.append(byte)
                            if html.count >= PageLinks.limit || Task.isCancelled { break }
                        }
                    } catch {
                        if !Task.isCancelled { result.error = "Страница прочитана не полностью" }
                    }
                }
                result.links = PageLinks.hosts(base: url, location: redirect, html: String(decoding: html, as: UTF8.self))
        } catch { result.error = problem(error) }
        return result
    }
}
