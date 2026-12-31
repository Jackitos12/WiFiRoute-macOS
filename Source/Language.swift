import Foundation

enum InterfaceLanguage {
    static var english: Bool { UserDefaults.standard.string(forKey: "ui.language") == "en" }
    static let pairs = [
        "Нет данных о сети":"No network data", "Нет данных":"No data", "Сайты не выбраны":"No sites selected",
        "Обход выключен":"Bypass off", "Обход включён":"Bypass on", "Частичный обход":"Partial bypass",
        "Внешние маршруты":"External routes", "Проверьте маршруты":"Check routes",
        "Подключён":"Connected", "Не подключён":"Disconnected", "Не подтверждён":"Unconfirmed",
        "Нет шлюза":"No gateway", "Через VPN":"Via VPN", "Через туннель":"Via tunnel",
        "Смешанный":"Mixed", "Безопасность":"Security", "Через ":"Via ",
        "Wi-Fi — обход работает":"Wi-Fi — bypass active", "Wi-Fi · без исключения":"Wi-Fi · no exception",
        "Устаревший шлюз":"Outdated gateway", "Ошибка DNS":"DNS error", "Не подтверждено":"Unconfirmed",
        "Другой маршрут":"Other route", "нет шлюза":"no gateway", "нет шлюза Wi-Fi":"no Wi-Fi gateway",
        "Не удалось проверить DNS":"DNS check failed", "Общий IP · проверьте выбор":"Shared IP · check selection",
        "Нет шлюза Wi-Fi":"No Wi-Fi gateway", "IPv6 недоступен":"IPv6 unavailable",
        "Нет шлюза для части адресов":"Missing gateway for some addresses",
        "Изменился шлюз Wi-Fi":"Wi-Fi gateway changed", "Проверьте конфликт маршрутов":"Route conflict",
        "После перезагрузки нет маршрута":"Route missing after restart",
        "Изменился IP сайта":"Site IP changed", "Изменились IP-адреса сайта":"Site IPs changed",
        "Маршрут не подтверждён":"Route not confirmed", "Каждые 10 секунд":"Every 10 seconds",
        "Каждые 30 секунд":"Every 30 seconds","Раз в минуту":"Every minute",
        "Сообщить об ошибке":"Report an issue", "Предложить улучшение":"Request a feature",
        "Проверяем GitHub…":"Checking GitHub…","Проверок пока не было.":"Not checked yet.",
        "Установлена последняя версия":"Up to date","Новых версий нет":"No updates available",
        "Доступна версия ":"Available version ", "Сервер ответил":"Server responded",
        "Перенаправление":"Redirect", "Доступ ограничен":"Access restricted",
        "Страница не найдена":"Page not found", "Ошибка сервера":"Server error", "Запрос отклонён":"Request rejected",
        "Получен ответ":"Response received", "DNS не нашёл адрес сайта":"DNS lookup failed",
        "Истекло время ожидания ответа":"Request timed out", "Нет подключения к интернету":"Offline",
        "Не удалось подтвердить защищённое соединение HTTPS":"HTTPS verification failed",
        "Не удалось подключиться к порту 443":"Could not connect to port 443",
        "У маршрута прежний IP Wi-Fi":"Route uses old Wi-Fi IP", "прежний IP Wi-Fi":"old Wi-Fi IP",
        "Примените обход заново":"Reapply the bypass",
        "Обход":"Bypass", "Шлюз":"Gateway", "Сеть":"Network", "Ошибка":"Error",
        "исключение для ":"exception for ", " из ":" of ", "под управлением":"managed",
        "внешний маршрут":"external route", "уже используется":"already in use",
        "маршрут не определён":"route unknown", "через ":"via ", "можно применить":"ready to apply",
        "Добавить · ":"Add · ", "Снять · ":"Remove · ", "Изменения затронут все подключения к этим IP.":"These changes affect all traffic to these IPs.",
        "Общий IP пропущен. Отметьте все сайты с этим IP. Подробности в сведениях о маршрутах.":"Shared IP skipped. Select all sites sharing it and check route details."
    ]
    static let keys = pairs.keys.sorted { $0.count > $1.count }
}
func bi(_ ru: String, _ en: String) -> String { InterfaceLanguage.english ? en : ru }

func displayText(_ text: String) -> String {
    guard InterfaceLanguage.english else { return text }
    if let match = InterfaceLanguage.pairs[text] { return match }
    guard text.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil else { return text }
    return InterfaceLanguage.keys.reduce(text) { value, key in
        value.replacingOccurrences(of: key, with: InterfaceLanguage.pairs[key] ?? key)
    }
}

extension GuideTopic {
    var heading: String { InterfaceLanguage.english ? english.0 : rawValue }
    var intro: String { InterfaceLanguage.english ? english.1 : lead }
    var instructions: [GuideTip] { InterfaceLanguage.english ? english.2 : tips }
    var english: (String, String, [GuideTip]) {
        switch self {
        case .start: return ("Quick start","Keep the VPN connected while using Wi-Fi for selected sites.",[
            .init("Connect","Connect to Wi-Fi and your VPN. Check the indicators at the top."),
            .init("Choose sites","Add a domain or URL. Check the sites you want, click Apply via Wi-Fi and approve the system prompt."),
            .init("Shared IPs","A route affects all applications using the same IP. Check the addresses before applying.")])
        case .addresses: return ("Add sites","Enter a URL, domain or IP.",[
            .init("Subdomains","Paths are ignored. Sign-in and API hosts may use separate IPs. Add them individually."),
            .init("Related domains","Use the pulse icon and Check DNS. Review suggestions before adding them. Links may be unrelated and scripts may load more domains after sign-in.")])
        case .selection: return ("Selection","Try the example without changing your network.",[
            .init("Checkboxes","Both buttons affect all checked sites, including hidden ones. Unchecking keeps active routes but excludes sites from automatic recovery."),
            .init("Groups","Use the toolbar folder to search and create groups. Drag a site onto a group. Right-click to move it back."),
            .init("Backups","Settings can export or restore lists. The JSON contains site names. Keep it private.")])
        case .indicators: return ("Indicators","Check the actual routes separately from site availability.",[
            .init("Wi-Fi and VPN","The dashboard shows routing by interface. A green bypass check confirms a host route. It does not guarantee the site will respond."),
            .init("IPv6","Expand Route details to check both IP families. An unavailable IPv6 network may still support IPv4.")])
        case .monitoring: return ("Monitoring","Review changes after sleep or switching networks.",[
            .init("After sleep or a network change","WiFiRoute rechecks Wi-Fi, VPN, DNS and routes. If enabled, automatic site checks resume when the network returns without waiting for the usual interval. The first two retries for temporary connection failures run after 5 and then 15 seconds. Wi-Fi route describes only the path."),
            .init("The site opens but the check fails","Some sites reject HEAD. For regular websites, a 4xx or 5xx response other than 429 or 503 triggers one GET request to the same root path. Only the final result counts. Checks do not sign in or follow redirects. Service addresses and certificate errors do not trigger GET."),
            .init("Retries and check time","Each result shows the time of the last check. When automatic checks are enabled, red errors are rechecked every minute and clear on recovery. Successes and orange warnings keep the selected interval. Previous errors remain in the log."),
            .init("Connection and certificate only","Right-click a site and choose Automatic site check → Connection and certificate only · 443. TLS ✓ confirms a connection and a certificate trusted by macOS for this hostname. No HTTP request is sent and API functionality is not tested. The pulse button runs a separate HTTPS check."),
            .init("Certificate trust","If macOS does not trust the certificate, WiFiRoute cannot confirm a secure connection. Retrying changes neither certificate trust nor routing."),
            .init("Route uses old Wi-Fi IP","Your Mac has a new address. If this persists, select only affected managed sites, including any sharing an IP. Choose Restore normal route, then Apply via Wi-Fi. In between, traffic follows the normal route, possibly via VPN. Checks alone do not change routes."),
            .init("Restore","Select affected sites and inspect the proposed changes. Shared routes may require selecting all affected sites."),
            .init("Automatic recovery","Approve the helper, save rules and enable automatic recovery. Only selected managed sites qualify. Pause removes routes temporarily. Use Restore after the pause without a rule."),
            .init("Settings","Configure login, notifications and local log retention. Turning off the log clears previous entries.")])
        case .problems: return ("Troubleshooting","Check DNS, HTTPS and IP routing.",[
            .init("Automatic checks","Choose an interval in Settings → Availability and certificates. Active managed exceptions are checked on one public IP per domain. Right-click to choose HTTPS, SMTP TLS or skip. Routing and server responses are separate. Domains sharing an IP are monitored individually. Select them together to change their route."),
            .init("HTTP 400 and 401 warnings","A service may reject the root request or require authentication. Right-click a domain and open Automatic site check to choose Service HTTPS or regular HTTPS. Regular HTTPS treats these codes as errors. Earlier indicates a previous version did not record the address type."),
            .init("HTTPS","The pulse icon checks the home page without signing in. A 403 response means the server denied access."),
            .init("Diagnostics","Expand Route details to see IPs. Review commands before pasting into Terminal. Remove personal data before sharing any report.")])
        case .updates: return ("Updates","Click the version number at the bottom.",[
            .init("Check now","Choose Update to download a signed package from GitHub. WiFiRoute verifies the update, replaces the app and restarts.")])
        case .contact: return ("Feedback","Contact the developer from Settings.",[
            .init("Error log","Choose Help → Error log and report. Select one issue or recent entries. Review the text, then copy, save or draft an email. Include steps to reproduce and what you expected. Delivery is manual."),
            .init("Privacy","A draft email opens with the version. Do not send private addresses or log entries without reviewing them.")])
        }
    }
}
