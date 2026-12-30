import SwiftUI
import UniformTypeIdentifiers

struct SupportLink: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button {
            openWindow(id: SupportWindow.windowID)
        } label: {
            Label(bi("Журнал ошибок и отчёт…","Error log and report…"), systemImage: "doc.text.magnifyingglass")
        }
        .accessibilityIdentifier("openSupportLog")
    }
}

struct SupportWindow: View {
    static let windowID = "support"
    @ObservedObject var m: Model
    @ObservedObject var log: SupportLog
    @State private var selection: UUID?
    @State private var preview: SupportReport?
    @State private var confirmClear = false
    @State private var reduceTo: Int?
    @State private var query = ""

    private var displayed: [SupportEntry] {
        log.entries.filter {
            query.isEmpty || $0.fault.code.rawValue.localizedCaseInsensitiveContains(query)
                || $0.fault.code.title.localizedCaseInsensitiveContains(query)
                || $0.fault.siteNumber.map { "№" + String($0) == query } == true
                || $0.fault.action.title.localizedCaseInsensitiveContains(query)
                || $0.fault.action.rawValue.localizedCaseInsensitiveContains(query)
        }
    }
    private func prepare(_ entries: [SupportEntry]) {
        preview = SupportReport(date: Date(), entries: entries, current: SupportNetwork(m.report))
    }
    var body: some View {
        let view = displayed
        let chosen = view.first(where: { $0.id == selection }) ?? view.first
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(bi("Журнал ошибок", "Error log"), systemImage: "exclamationmark.bubble").font(.title2.bold())
                Spacer()
                Picker(bi("Хранить", "Retain"), selection: Binding(get: { log.days }, set: { days in
                    if days < log.days && !log.entries.isEmpty { reduceTo = days }
                    else { log.retention(days) }
                })) {
                    Text(bi("Выключено","Off")).tag(0)
                    Text(bi("Сутки","One day")).tag(1)
                    Text(bi("7 дней","7 days")).tag(7)
                    Text(bi("30 дней","30 days")).tag(30)
                }.frame(width: 202)
                .alert(bi("Сократить срок хранения?","Reduce retention?"), isPresented: Binding(
                    get: { reduceTo != nil }, set: { if !$0 { reduceTo = nil } }
                ), presenting: reduceTo) { days in
                    Button(bi("Подтвердить","Confirm"), role: .destructive) { log.retention(days) }
                    Button(bi("Отмена","Cancel"), role: .cancel) {}
                } message: { _ in
                    Text(bi("Старые записи удалятся сразу. При выключении журнал очистится.",
                            "Old entries will be deleted immediately. Turning logging off clears this log."))
                }
            }
            Text(bi("На этом Mac хранится до 150 записей. Повторы автопроверки сайтов объединяются за 6 часов, остальные за 10 минут. Домены, IP, имена Wi-Fi и текст команд сюда не записываются.",
                    "Up to 150 entries on this Mac. Repeats are grouped over 6 hours for automatic site checks and 10 minutes otherwise. No domains, IP addresses, Wi-Fi names or command output."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(bi("Поиск по коду, № сайта, действию или ошибке","Search code, site number (№), action or issue"), text: $query)
                .textFieldStyle(.roundedBorder)
            List(view, selection: Binding(get: { chosen?.id }, set: { selection = $0 })) { item in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.last.formatted(date: .numeric, time: .standard)).monospacedDigit()
                        Text(item.fault.action.title + (item.fault.siteNumber.map { " · №\($0)" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(width: 160, alignment: .leading)
                    Text(item.fault.code.rawValue).font(.system(.body, design: .monospaced).weight(.semibold))
                        .frame(width: 64, alignment: .leading)
                    Text(item.fault.code.title).lineLimit(2)
                    Spacer(minLength: 0)
                    if let http = item.fault.http { Text(verbatim: "HTTP \(http)").font(.callout.monospacedDigit()) }
                    if item.repeats > 1 { Text("×\(item.repeats)").monospacedDigit() }
                }.padding(.vertical, 4).tag(item.id)
            }
            .overlay {
                if view.isEmpty {
                    Text(log.days == 0 ? bi("Запись отключена","Logging is off") :
                        log.entries.isEmpty ? bi("Ошибок пока нет","No issues recorded") : bi("Нет совпадений","No matches"))
                        .foregroundStyle(.secondary)
                }
            }
            Text(bi("Выберите сбой или последние 30 записей за сутки. Перед отправкой вы увидите весь отчёт.",
                    "Select an issue or the latest 30 entries from the last 24 hours. Review the complete report before sharing."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(bi("Очистить журнал","Clear log"), role: .destructive) { confirmClear = true }
                    .disabled(log.entries.isEmpty)
                    .alert(bi("Очистить журнал ошибок?","Clear error log?"), isPresented: $confirmClear) {
                        Button(bi("Очистить","Clear"), role: .destructive) { log.clear(); selection = nil }
                        Button(bi("Отмена","Cancel"),role:.cancel) {}
                    }
                Spacer()
                Button(bi("Последние за сутки…","Last 24 hours…")) {
                    prepare(SupportReport.recent(log.entries, now: Date()))
                }.disabled(SupportReport.recent(log.entries, now: Date()).isEmpty)
                Button(log.entries.isEmpty ? bi("Отчёт о состоянии…","Status report…") : bi("Подготовить отчёт…","Prepare report…")) {
                    prepare(chosen.map { [$0] } ?? [])
                }.buttonStyle(.borderedProminent).disabled(chosen == nil && !log.entries.isEmpty)
            }
        }
        .padding(20).frame(minWidth: 715, minHeight: 430)
        .onAppear { log.prune(); selection = displayed.first?.id }
        .onChange(of: query) { _, _ in selection = displayed.first?.id }
        .sheet(item: $preview) { PreparedReport(report: $0) }
    }
}

struct PreparedReport: View {
    let report: SupportReport
    private let bodyText: String
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var draftService: NSSharingService?

    init(report: SupportReport) {
        self.report = report
        bodyText = (try? report.text()) ?? ""
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = report.filename
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try bodyText.write(to: url, atomically: true, encoding: .utf8)
            message = bi("Файл сохранён","File saved")
        } catch { message = error.localizedDescription }
    }
    private func copy() {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        message = board.setString(bodyText, forType: .string)
            ? bi("Текст скопирован","Text copied") : bi("Буфер обмена недоступен","Clipboard unavailable")
    }
    private func draft() {
        guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: [bodyText]) else {
            message = bi("Почта недоступна. Сохраните файл или скопируйте текст.","Mail unavailable. Save or copy the report.")
            return
        }
        service.recipients = [Feedback.address]
        service.subject = report.subject
        draftService = service
        service.perform(withItems: [bodyText])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(bi("Проверить отчёт","Review report") + " · " + report.reference).font(.title2.bold())
            Text(bi("Получатель черновика — ","Draft recipient: ") + Feedback.address).textSelection(.enabled)
            Text(bi("Проверьте текст ниже. В письме добавьте, что вы делали и какого результата ожидали. Ничего не отправляется автоматически.",
                    "Review the text below. Add your steps and expected result in the draft. Nothing is sent automatically."))
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: bodyText.isEmpty ? bi("Не удалось составить отчёт","Report unavailable") : bodyText)
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            if !message.isEmpty { Text(message).font(.callout) }
            HStack {
                Button(bi("Закрыть","Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Group {
                    Button(bi("Скопировать","Copy")) { copy() }
                    Button(bi("Сохранить TXT…","Save TXT…")) { save() }
                    Button(bi("Черновик письма…","Email draft…")) { draft() }.buttonStyle(.borderedProminent)
                }.disabled(bodyText.isEmpty)
            }
        }.padding(22).frame(width: 666, height: 480)
    }
}
