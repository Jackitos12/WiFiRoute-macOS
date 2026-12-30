import SwiftUI
import UniformTypeIdentifiers

extension Model {
    func snapshot() -> SiteArchive {
        SiteArchive(names: names, selected: selected.intersection(names), groups: groups,
                    frequency: frequency.rawValue, count: prefs.bool(forKey: "showCount"),
                    theme: prefs.string(forKey: "ui.theme") ?? "system", compact: prefs.bool(forKey: "ui.compact"),
                    display: Dictionary(uniqueKeysWithValues: ["showCount","showNetwork","showTraffic"].map { ($0, prefs.object(forKey: "ui." + $0) as? Bool ?? true) }))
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
        guard !updating, !prompting else { throw Failure(bi("Дождитесь окончания проверки и повторите.", "Wait for the check to finish and try again.")) }
        let protected = Set(watch.sites.keys).union(report.bindings(for: owned).values.flatMap { $0 })
        try archive.validate(protected: protected.intersection(names))
        checkpoint()
        restoringList = true
        defer { restoringList = false }
        recovery.enabled = false
        recovery.forget(Set(names).subtracting(archive.names))
        health.invalidate()
        for name in Set(health.options.keys).subtracting(archive.names) { health.setService(nil, for: name) }
        names = archive.names
        groups = archive.groups
        selected = archive.selected
        frequency = CheckFrequency(rawValue: archive.frequency) ?? .ten
        prefs.set(archive.count, forKey: "showCount")
        if let theme = archive.theme, ["system","dark","light"].contains(theme) { prefs.set(theme, forKey: "ui.theme") }
        if let compact = archive.compact { prefs.set(compact, forKey: "ui.compact") }
        for key in ["showCount","showNetwork","showTraffic"] {
            if let show = archive.display?[key] { prefs.set(show, forKey: "ui." + key) }
        }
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
            message = bi("Список сохранён", "List saved")
        } catch {
            SupportLog.shared.record(SupportFault(.exportList, .archive, system: SupportSystemError(error)))
            message = error.localizedDescription
        }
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
        } catch {
            SupportLog.shared.record(SupportFault(.importList, .archive, system: SupportSystemError(error)))
            message = error.localizedDescription
        }
    }

    var body: some View {
        Section(bi("Резервные копии", "Backups")) {
            HStack {
                Button(bi("Экспорт…", "Export…")) { save() }
                Button(bi("Импорт…", "Import…")) { load() }
                Menu(bi("Вернуть список", "Restore list")) {
                    ForEach(m.backups) { backup in
                        Button(backup.date.formatted(date: .numeric, time: .standard) + " · " + String(backup.names.count)) {
                            pending = backup
                            before = m.names
                        }
                    }
                }.disabled(m.backups.isEmpty)
            }.disabled(m.busy || m.prompting)
            Text(bi("Файл JSON содержит адреса, группы, выбор и настройки отображения и проверки. Храните его в надёжном месте. Перед изменением списка на Mac сохраняются до пяти копий.", "JSON includes sites, groups, selection and view preferences. Keep it private. Up to five local backups are retained."))
                .font(.callout).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
        }.sheet(item: $pending) { archive in
            VStack(alignment: .leading, spacing: 12) {
                Text(bi("Заменить список сайтов?", "Replace the site list?")).font(.title2.bold())
                Text(bi("Сайтов: \(archive.names.count) · Групп: \(archive.groups.order.count) · Выбрано: \(archive.selected.count)", "Sites: \(archive.names.count) · Groups: \(archive.groups.order.count) · Selected: \(archive.selected.count)"))
                Text(bi("Удалится из списка: \(Set(before).subtracting(archive.names).count). Проверьте имена перед запросом DNS. Системные маршруты из файла не загружаются.", "Sites removed: \(Set(before).subtracting(archive.names).count). Review before DNS lookup. No system routes are imported."))
                List(archive.names, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Text(archive.groups.membership[name] ?? "").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button(bi("Отмена", "Cancel")) { pending = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(bi("Заменить список", "Replace list")) {
                        defer { pending = nil }
                        guard m.names == before else { message = bi("Список изменился, повторите импорт.", "List changed. Import again."); return }
                        do { try m.restoreList(archive); message = bi("Список восстановлен", "List restored") }
                        catch {
                            SupportLog.shared.record(SupportFault(.restoreList, .archive, system: SupportSystemError(error)))
                            message = error.localizedDescription
                        }
                    }.disabled(m.updating || m.prompting)
                }
            }.padding(20).frame(width: 510, height: 390)
        }
    }
}
