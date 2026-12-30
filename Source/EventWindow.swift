import SwiftUI

struct EventSettings: View {
    @ObservedObject var m: Model
    @State private var open = false

    var body: some View {
        Section("Журнал событий") {
            Picker("Хранить на этом Mac", selection: $m.retention) {
                Text("Выключено").tag(0)
                Text("Сутки").tag(1)
                Text("7 дней").tag(7)
                Text("30 дней").tag(30)
                Text("90 дней").tag(90)
            }
            Text("До 500 событий с именами сайтов и IP. Сокращение срока сразу удаляет старые записи. При выключении журнал очищается.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Открыть журнал (\(m.events.count))") { open = true }.disabled(m.retention == 0)
        }.sheet(isPresented: $open) { EventWindow(m: m) }
    }
}

struct EventWindow: View {
    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: NetworkEvent.Kind?
    @State private var search = ""
    @State private var confirm = false

    var body: some View {
        let shown = EventLog.filtered(m.events, kind: kind, search: search)
        VStack(alignment: .leading, spacing: 14) {
            Text("Журнал событий").font(.title2.bold())
            HStack {
                TextField("Найти домен, IP или событие", text: $search)
                Picker("Тип", selection: $kind) {
                    Text("Все события").tag(NetworkEvent.Kind?.none)
                    ForEach(NetworkEvent.Kind.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(Optional(item))
                    }
                }.frame(width: 190)
            }
            List(shown) { item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(item.date.formatted(date: .numeric, time: .standard))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Text(item.kind.rawValue).font(.callout.bold()).frame(width: 64, alignment: .leading)
                    Text(item.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 3)
            }.overlay {
                if shown.isEmpty { Text("Нет записей").foregroundStyle(.secondary) }
            }
            HStack {
                Button("Очистить весь журнал", role: .destructive) { confirm = true }
                    .disabled(m.events.isEmpty)
                    .alert("Удалить все записи журнала?", isPresented: $confirm) {
                        Button("Очистить", role: .destructive) { m.clearEvents() }
                        Button("Отмена", role: .cancel) {}
                    }
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(18).frame(width: 700, height: 460)
    }
}
