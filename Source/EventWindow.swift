import SwiftUI

struct EventSettings: View {
    @ObservedObject var m: Model
    @State private var open = false

    var body: some View {
        Section(bi("Журнал событий", "Event log")) {
            Picker(bi("Хранить на этом Mac", "Retain locally"), selection: $m.retention) {
                Text(bi("Выключено", "Off")).tag(0)
                Text(bi("Сутки", "One day")).tag(1)
                Text(bi("7 дней", "7 days")).tag(7)
                Text(bi("30 дней", "30 days")).tag(30)
                Text(bi("90 дней", "90 days")).tag(90)
            }
            Text(bi("До 500 событий с именами сайтов и IP. Сокращение срока сразу удаляет старые записи. При выключении журнал очищается.", "Up to 500 events with sites and IPs. Reducing retention discards older entries. Turning logging off clears the log."))
                .font(.callout).foregroundStyle(.secondary)
            Button(bi("Открыть журнал (\(m.events.count))", "Open log (\(m.events.count))")) { open = true }.disabled(m.retention == 0)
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
            Text(bi("Журнал событий", "Event log")).font(.title2.bold())
            HStack {
                TextField(bi("Найти домен, IP или событие", "Search domain, IP or event"), text: $search)
                Picker(bi("Тип", "Type"), selection: $kind) {
                    Text(bi("Все события", "All events")).tag(NetworkEvent.Kind?.none)
                    ForEach(NetworkEvent.Kind.allCases, id: \.self) { item in
                        Text(displayText(item.rawValue)).tag(Optional(item))
                    }
                }.frame(width: 190)
            }
            List(shown) { item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(item.date.formatted(date: .numeric, time: .standard))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Text(displayText(item.kind.rawValue)).font(.callout.bold()).frame(width: 64, alignment: .leading)
                    Text(item.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 3)
            }.overlay {
                if shown.isEmpty { Text(bi("Нет записей", "No entries")).foregroundStyle(.secondary) }
            }
            HStack {
                Button(bi("Очистить весь журнал", "Clear entire log"), role: .destructive) { confirm = true }
                    .disabled(m.events.isEmpty)
                    .alert(bi("Удалить все записи журнала?", "Delete all log entries?"), isPresented: $confirm) {
                        Button(bi("Очистить", "Clear"), role: .destructive) { m.clearEvents() }
                        Button(bi("Отмена", "Cancel"), role: .cancel) {}
                    }
                Spacer()
                Button(bi("Закрыть", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(18).frame(width: 700, height: 460)
    }
}
