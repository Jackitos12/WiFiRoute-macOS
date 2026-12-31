import SwiftUI

struct SiteHealthBadge: View {
    @ObservedObject var monitor: HealthMonitor
    let name: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            status
            if let date = monitor.lastCheck(name) {
                Text(date.formatted(date: .omitted, time: .standard))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .help(bi("Последняя проверка сайта", "Last site check"))
                    .accessibilityLabel(bi("Проверено в ", "Checked at ") + date.formatted(date: .omitted, time: .standard))
            }
        }
    }

    @ViewBuilder private var status: some View {
        if monitor.checking.contains(name) || monitor.retrying.contains(name) {
            Text(monitor.checking.contains(name) ? bi("Проверка…", "Checking…") : bi("Повтор…", "Retrying…"))
                .font(.caption).foregroundStyle(.secondary).fixedSize()
        } else if let sample = monitor.samples[name] {
            let result = sample.result
            let color: Color = {
                if result == .tlsReady { return .green }
                if sample.isWarning { return .orange }
                return result.code == nil ? .secondary : .red
            }()
            HStack(spacing: 3) {
                if sample.isWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(bi("Предупреждение", "Warning") + " · " + result.title)
                } else {
                    if result.code != nil { Image(systemName: "exclamationmark.circle.fill") }
                    Text(verbatim: result.title)
                }
            }
            .font(.caption.weight(.medium)).foregroundStyle(color).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(color.opacity(0.09), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .help("№\(sample.target.number) · " + sample.detail)
            .accessibilityLabel(sample.detail)
        }
    }
}

struct SiteHealthMenu: View {
    @ObservedObject var monitor: HealthMonitor
    let name: String
    let refresh: () -> Void

    var body: some View {
        Menu(bi("Автопроверка сайта", "Automatic site check")) {
            if !monitor.checking.contains(name), let sample = monitor.samples[name] {
                Text("№\(sample.target.number) · " + sample.detail)
            }
            ForEach(HealthService.allCases, id: \.self) { service in
                Button {
                    monitor.setService(service, for: name)
                    refresh()
                } label: {
                    if HealthService.automatic(name, options: monitor.options) == service {
                        Label(service.label, systemImage: "checkmark")
                    } else { Text(service.label) }
                }
            }
        }
    }
}

struct SiteHealthSettings: View {
    @ObservedObject var monitor: HealthMonitor
    let refresh: () -> Void

    var body: some View {
        Section(bi("Доступность и сертификаты", "Availability and certificates")) {
            Picker(bi("Автопроверка", "Auto check"), selection: Binding(
                get: { monitor.minutes },
                set: { monitor.interval($0); refresh() }
            )) {
                Text(bi("Выключена", "Off")).tag(0)
                Text(bi("Каждые 5 минут", "Every 5 minutes")).tag(5)
                Text(bi("Каждые 15 минут", "Every 15 minutes")).tag(15)
                Text(bi("Раз в час", "Hourly")).tag(60)
            }
            Text(bi("Для активных исключений Wi-Fi проверяем сертификат и ответ сервера. Сайт видит ваш IP. Без входа, cookies и переходов по ссылкам. Для адресов с меткой smtp проверяем SMTP по TLS. Режим для сайта меняется правой кнопкой мыши.",
                    "Checks the certificate and server response for active Wi-Fi exceptions. Servers see your IP. No sign-in, cookies or redirects. Names with an smtp label use SMTP over TLS. Right-click a site to change its mode."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(bi("Для служебного HTTPS коды 400 и 401 считаются предупреждениями. В меню «Автопроверка сайта» можно выбрать «Только соединение и сертификат». TLS ✓ означает, что защищённое соединение установлено. Ответ HTTP не проверяется.",
                    "Service HTTPS treats 400 and 401 as warnings. Select Connection and certificate only in Automatic site check for TLS without HTTP. TLS ✓ confirms a secure connection."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if monitor.minutes > 0 {
                Text(bi("Сайты с ошибкой проверяются раз в минуту до восстановления. Для остальных сайтов, включая предупреждения, действует выбранный интервал.",
                        "Sites with errors are rechecked every minute until recovery. Other sites, including warnings, keep the selected interval."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if monitor.running {
                        ProgressView().controlSize(.small)
                        Text(bi("Проверяем…", "Checking…"))
                    } else if !monitor.retrying.isEmpty {
                        Text(bi("Ожидают повтора · ", "Pending retry · ") + String(monitor.retrying.count))
                    } else {
                        Text(bi("Проверено сайтов · ", "Sites checked · ") + String(monitor.samples.count))
                    }
                    Spacer()
                    Button(bi("Проверить сейчас", "Check now")) { monitor.invalidate(); refresh() }
                        .disabled(monitor.running)
                }
            }
        }
    }
}
