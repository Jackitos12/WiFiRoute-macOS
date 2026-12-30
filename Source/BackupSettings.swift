import SwiftUI
import UniformTypeIdentifiers

extension Model {
    func snapshot() -> SiteArchive {
        SiteArchive(names: names, selected: selected.intersection(names), groups: groups,
                    frequency: frequency.rawValue, count: prefs.bool(forKey: "showCount"))
    }

    func checkpoint() {
        guard !restoringList else { return }
        let copy = snapshot()
        guard (try? copy.validate()) != nil else { return }
        let next = [copy] + Array(backups.prefix(4))
        guard let data = try? JSONEncoder().encode(next) else { return }
        prefs.set(data, forKey: "listBackups.v1")
        backups = Array(next)
    }

    func restoreList(_ archive: SiteArchive) throws {
        guard !updating, !prompting else { throw Failure("Дождитесь окончания проверки и повторите.") }
        let protected = Set(watch.sites.keys).union(report.bindings(for: owned).values.flatMap { $0 })
        try archive.validate(protected: protected.intersection(names))
        checkpoint()
        restoringList = true
        defer { restoringList = false }
        names = archive.names
        groups = archive.groups
        selected = archive.selected
        frequency = CheckFrequency(rawValue: archive.frequency) ?? .ten
        prefs.set(archive.count, forKey: "showCount")
        update()
    }
}

struct BackupSettings: View {
    @ObservedObject var m: Model
    @State private var pending: SiteArchive?
    @State private var message = ""
    @State private var before = [String]()

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "WiFiRoute.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try m.snapshot().data().write(to: url, options: .atomic)
            message = "Список сохранён"
        } catch { message = error.localizedDescription }
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            pending = try SiteArchive.read(file.read(upToCount: SiteArchive.limit + 1) ?? Data())
            before = m.names
        } catch { message = error.localizedDescription }
    }

    var body: some View {
        Section("Резервные копии") {
            HStack {
                Button("Экспорт…") { save() }
                Button("Импорт…") { load() }
                Menu("Вернуть список") {
                    ForEach(m.backups) { backup in
                        Button(backup.date.formatted(date: .numeric, time: .standard) + " · " + String(backup.names.count)) {
                            pending = backup
                            before = m.names
                        }
                    }
                }.disabled(m.backups.isEmpty)
            }.disabled(m.busy || m.prompting)
            Text("Файл JSON содержит адреса, группы, выбор и настройки отображения и проверки. Храните его в надёжном месте. Перед изменением списка на Mac сохраняются до пяти копий.")
                .font(.callout).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
        }.sheet(item: $pending) { archive in
            VStack(alignment: .leading, spacing: 12) {
                Text("Заменить список сайтов?").font(.title2.bold())
                Text("Сайтов: \(archive.names.count) · Групп: \(archive.groups.order.count) · Выбрано: \(archive.selected.count)")
                Text("Удалится из списка: \(Set(before).subtracting(archive.names).count). Проверьте имена перед запросом DNS. Системные маршруты из файла не загружаются.")
                List(archive.names, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Text(archive.groups.membership[name] ?? "").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Отмена") { pending = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Заменить список") {
                        defer { pending = nil }
                        guard m.names == before else { message = "Список изменился, повторите импорт."; return }
                        do { try m.restoreList(archive); message = "Список восстановлен" }
                        catch { message = error.localizedDescription }
                    }.disabled(m.updating || m.prompting)
                }
            }.padding(20).frame(width: 510, height: 390)
        }
    }
}
