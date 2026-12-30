import SwiftUI

struct CheckView: View {
    @ObservedObject var m: Model
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var result: WebCheck?
    @State private var attempt = 0
        @State private var picked = Set<String>()
        @State private var routes = [String: String]()
        @State private var resolving = false
        @State private var dnsError = ""

        private func links(_ hosts: [String]) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                HStack {
                    Text(bi("Связанные адреса", "Related domains")).font(.headline)
                    Spacer()
                    Button(bi("Проверить DNS", "Check DNS")) { resolving = true }
                        .disabled(resolving)
                }
                Text(bi("HTML и первое перенаправление могут содержать сторонние ссылки. Проверка отправит имена в DNS. Добавляйте только знакомые адреса.", "HTML and redirects may include third parties. Checking sends names to DNS. Add only domains you trust."))
                    .font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    VStack {
                        ForEach(hosts, id: \.self) { host in
                            HStack {
                                Toggle(host, isOn: Binding(get: { picked.contains(host) }, set: { on in
                                    if on { picked.insert(host) } else { picked.remove(host) }
                                })).disabled(m.names.contains(host)).lineLimit(1)
                                Spacer()
                                Text(routes[host].map(displayText) ?? (m.names.contains(host) ? bi("Уже в списке", "Already listed") : "—"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(height: min(128, CGFloat(hosts.count * 26)))
                if !dnsError.isEmpty { Text(dnsError).foregroundStyle(.orange) }
                Button(bi("Добавить выбранные в список (\(picked.count))", "Add selected sites (\(picked.count))")) {
                    let added = hosts.filter { picked.contains($0) && !m.names.contains($0) && valid($0) }
                    guard !added.isEmpty, !m.busy, !m.prompting else { return }
                    m.checkpoint()
                m.names += added
                    m.selected.formUnion(added)
                    m.update()
                    dismiss()
                }.disabled(picked.isEmpty || m.updating || m.prompting)
            }
            .task(id: resolving) {
                guard resolving else { return }
                dnsError = ""
                do {
                    let values = try await PageLinks.paths(hosts)
                    if !Task.isCancelled {
                        routes = values
                        if values.values.contains("Ошибка DNS") { SupportLog.shared.record(SupportFault(.related, .dns)) }
                    }
                } catch {
                    if !Task.isCancelled {
                        dnsError = error.localizedDescription
                        SupportLog.shared.record(SupportFault(.related, .related, system: SupportSystemError(error)))
                    }
                }
                if !Task.isCancelled { resolving = false }
            }
        }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
            VStack(alignment: .leading, spacing: 14) {
            Label(name, systemImage: "globe").font(.title2.bold()).lineLimit(2)
            Text(bi("Проверка HTTPS на главной странице без входа, cookie и перехода на другой сайт.", "HTTPS home page check without login, cookies or following redirects."))
                .foregroundStyle(.secondary)
            Divider()
            if let r = result {
                Group {
                    LabeledContent(bi("Маршрут macOS", "macOS route"), value: r.status.isEmpty ? bi("Нет данных", "No data") : displayText(r.status))
                    ForEach(["inet", "inet6"], id: \.self) { f in
                        let ips = r.dns.filter { family($0) == f }
                        LabeledContent(f == "inet" ? "IPv4" : "IPv6", value: ips.isEmpty ? bi("Нет адресов", "No addresses") : ips.joined(separator: ", "))
                    }
                    if let code = r.code, let ms = r.ms {
                        if let issue = r.issue, issue.level == .warning {
                            LabeledContent("HTTPS", value: issue.levelTitle + " · HTTP \(code)")
                                .foregroundStyle(.orange)
                            Text(issue.description).foregroundStyle(.secondary)
                        } else {
                            LabeledContent("HTTPS", value: "\(code) · \(displayText(WebCheck.description(code)))")
                                .foregroundStyle(code >= 400 ? Color.red : code >= 300 ? .secondary : .green)
                        }
                        LabeledContent(bi("До ответа сервера", "Time to response"), value: bi("\(ms) мс", "\(ms) ms"))
                    }
                    if !r.error.isEmpty { Text(displayText(r.error)).foregroundStyle(.red) }
                }.textSelection(.enabled)
                Text(bi("Показан маршрут к IP и один ответ HTTPS. Вход в аккаунт и загрузка данных приложения проверяются отдельно.", "Shows IP routing and one HTTPS response. Sign-in and API calls may differ."))
                    .font(.callout).foregroundStyle(.secondary)
                if !r.links.isEmpty { links(r.links) }
                    else if r.code != nil { Text(bi("Других доменов в начале страницы не найдено. Содержимое после входа и скрипты не проверяются.", "No other domains found in the page prefix. Signed-in content and scripts are not checked.")).font(.callout) }
                } else {
                    ProgressView(bi("Проверяем DNS, маршруты и HTTPS…", "Checking DNS, routes and HTTPS…")).frame(maxWidth: .infinity)
            }
            }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button(bi("Повторить", "Retry")) {
                        picked.removeAll()
                        resolving = false
                        routes.removeAll()
                        dnsError = ""
                        result = nil
                        attempt += 1
                    }.disabled(result == nil)
                Spacer()
                Button(bi("Закрыть", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 570, height: 522)
        .task(id: attempt) {
            let value = await WebCheck.run(name, mode: m.health.options[name])
            if !Task.isCancelled {
                result = value
                if let issue = value.issue { SupportLog.shared.record(issue) }
            }
        }
    }
}
