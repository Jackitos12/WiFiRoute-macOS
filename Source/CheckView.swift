import SwiftUI

struct CheckView: View {
    @ObservedObject var m: Model
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var result: WebCheck?
    @State private var attempt = 0

    var body: some View {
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
            } else {
                ProgressView("Проверяем DNS, маршруты и HTTPS…").frame(maxWidth: .infinity)
            }
            HStack {
                Button("Повторить") { result = nil; attempt += 1 }.disabled(result == nil)
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 540)
        .task(id: attempt) {
            let value = await WebCheck.run(name)
            if !Task.isCancelled { result = value }
        }
    }
}
