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
                    Text("Связанные адреса").font(.headline)
                    Spacer()
                    Button("Проверить DNS") { resolving = true }
                        .disabled(resolving)
                }
                Text("HTML и первое перенаправление могут содержать сторонние ссылки. Проверка отправит имена в DNS. Добавляйте только знакомые адреса.")
                    .font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    VStack {
                        ForEach(hosts, id: \.self) { host in
                            HStack {
                                Toggle(host, isOn: Binding(get: { picked.contains(host) }, set: { on in
                                    if on { picked.insert(host) } else { picked.remove(host) }
                                })).disabled(m.names.contains(host)).lineLimit(1)
                                Spacer()
                                Text(routes[host] ?? (m.names.contains(host) ? "Уже в списке" : "—"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(height: min(128, CGFloat(hosts.count * 26)))
                if !dnsError.isEmpty { Text(dnsError).foregroundStyle(.orange) }
                Button("Добавить выбранные в список (\(picked.count))") {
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
                    if !Task.isCancelled { routes = values }
                } catch { if !Task.isCancelled { dnsError = error.localizedDescription } }
                if !Task.isCancelled { resolving = false }
            }
        }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
            VStack(alignment: .leading, spacing: 14) {
            Label(name, systemImage: "globe").font(.title2.bold()).lineLimit(2)
            Text("Проверка HTTPS на главной странице без входа, cookie и перехода на другой сайт.")
                .foregroundStyle(.secondary)
            Divider()
            if let r = result {
                Group {
                    LabeledContent("Маршрут macOS", value: r.status.isEmpty ? "Нет данных" : r.status)
                    ForEach(["inet", "inet6"], id: \.self) { f in
                        let ips = r.dns.filter { family($0) == f }
                        LabeledContent(f == "inet" ? "IPv4" : "IPv6", value: ips.isEmpty ? "Нет адресов" : ips.joined(separator: ", "))
                    }
                    if let code = r.code, let ms = r.ms {
                        LabeledContent("HTTPS", value: "\(code) · \(WebCheck.description(code))")
                            .foregroundStyle((200...299).contains(code) ? Color.green : Color.orange)
                        LabeledContent("До ответа сервера", value: "\(ms) мс")
                    }
                    if !r.error.isEmpty { Text(r.error).foregroundStyle(.red) }
                }.textSelection(.enabled)
                Text("Показан маршрут к IP и один ответ HTTPS. Вход в аккаунт и загрузка данных приложения проверяются отдельно.")
                    .font(.callout).foregroundStyle(.secondary)
                if !r.links.isEmpty { links(r.links) }
                    else if r.code != nil { Text("Других доменов в начале страницы не найдено. Содержимое после входа и скрипты не проверяются.").font(.callout) }
                } else {
                    ProgressView("Проверяем DNS, маршруты и HTTPS…").frame(maxWidth: .infinity)
            }
            }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("Повторить") {
                        picked.removeAll()
                        resolving = false
                        routes.removeAll()
                        dnsError = ""
                        result = nil
                        attempt += 1
                    }.disabled(result == nil)
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 570, height: 522)
        .task(id: attempt) {
            let value = await WebCheck.run(name)
            if !Task.isCancelled { result = value }
        }
    }
}
