import Combine
import Network
import SwiftUI

let prefs = UserDefaults.standard
let bootKey =
    "routes-" + ((try? run("/usr/sbin/sysctl", ["-n", "kern.bootsessionuuid"])) ?? UUID().uuidString)
enum Action: Equatable { case check, enable, off, adopt, repair, restore(Restoration) }
@MainActor final class Model: ObservableObject {
    @Published var names = prefs.stringArray(forKey: "names") ?? []
    @Published var selected = Set(prefs.stringArray(forKey: "selected") ?? [])
    @Published var backups = (try? JSONDecoder().decode([SiteArchive].self, from: prefs.data(forKey: "listBackups.v1") ?? Data())) ?? []
    var restoringList = false
    @Published var groups = (try? JSONDecoder().decode(SiteGroups.self, from: prefs.data(forKey: "groups.v1") ?? Data())) ?? SiteGroups() {
        willSet {
            if groups.order != newValue.order || groups.membership != newValue.membership { checkpoint() }
        }
        didSet { if let data = try? JSONEncoder().encode(groups) { prefs.set(data, forKey: "groups.v1") } }
    }
    @Published var welcome = WelcomePolicy.shouldPresent(in: prefs)
    @Published var report = Report()
    @Published var busy = false
    @Published var checking = false
    var updating: Bool { busy || checking || installPhase != nil }
    @Published var confirm = false
    @Published var repairPrompt = false
    @Published var restoration: Restoration?
    @Published private(set) var review = RouteReview()
    @Published private(set) var watch = RouteWatch()
    private let watchKey = "routeWatch.v1"
    var prompting: Bool { confirm || repairPrompt || restoration != nil }
    var canRestore: Bool {
        !updating && !prompting && review.restore?.selection == selected
    }

    private func saveWatch(_ next: RouteWatch) {
        guard watch != next || prefs.data(forKey: watchKey) == nil else { return }
        watch = next
        if let data = try? JSONEncoder().encode(next) { prefs.set(data, forKey: watchKey) }
    }

    func removeSite(_ name: String) {
        guard !busy, !prompting else { return }
        checkpoint()
        restoringList = true
        defer { restoringList = false }
        var next = watch
        next.forget([name])
        saveWatch(next)
        groups.membership[name] = nil
        names.removeAll { $0 == name }
        selected.remove(name)
        update()
    }
    @Published private(set) var events = (try? JSONDecoder().decode([NetworkEvent].self, from: prefs.data(forKey: "events.v1") ?? Data())) ?? []
    @Published var retention = prefs.integer(forKey: "events.days") {
        didSet { prefs.set(retention, forKey: "events.days"); record([]) }
    }
    func clearEvents() {
        events = []
        prefs.removeObject(forKey: "events.v1")
    }
    private func record(_ additions: [NetworkEvent]) {
        let new = EventLog.retaining(additions + events, for: retention)
        guard new != events else { return }
        events = new
        if new.isEmpty { prefs.removeObject(forKey: "events.v1") }
        else if let data = try? JSONEncoder().encode(new) { prefs.set(data, forKey: "events.v1") }
    }
    private var changeDetector = ChangeDetector()
    private let alerts = AlertDelivery()
    private var observers = Set<AnyCancellable>()
    private var periodic: AnyCancellable?
    @Published var frequency = CheckFrequency(rawValue: prefs.integer(forKey: "checkFrequency")) ?? .ten {
        didSet {
            prefs.set(frequency.rawValue, forKey: "checkFrequency")
            scheduleCheck()
        }
    }
    var attention: Bool { !review.issues.isEmpty || !lastCheckError.isEmpty }
    var bypass: BypassStatus { BypassStatus(report: report, selected: selected) }
    var allSitesSelected: Bool { !names.isEmpty && names.allSatisfy(selected.contains) }

    func toggleAllSites() {
        guard !names.isEmpty, !busy, !prompting else { return }
        selected = allSitesSelected ? [] : Set(names)
        if checking { prefs.set(names.filter(selected.contains), forKey: "selected") }
        update()
    }

    var canEnable: Bool { !updating && !prompting && bypass.canEnable }
    var canDisable: Bool {
        !updating && !prompting && (bypass.canDisable ||
            (report.selectedNames == selected && !watch.missing(in: report).isEmpty))
    }
    var disableHint: String {
        let count = watch.missing(in: report).count
        return "Снять маршрутов: \(report.offPlan.removals.count)" +
            (count == 0 ? "" : " · Отключить напоминания о пропавших маршрутах (\(count))")
    }

    @Published private(set) var installPhase: String?
    func installUpdate(_ version: ReleaseVersion) {
        guard !updating, !prompting else { return }
        installPhase = "Проверка выпуска…"
        Task { @MainActor in
            do {
                try await AppInstaller.install(version) { self.installPhase = $0 }
                NSApp.terminate(nil)
            } catch {
                installPhase = nil
                let alert = NSAlert()
                alert.messageText = "Не удалось обновить WiFiRoute"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                NSApp.activate()
                alert.runModal()
                refresh()
            }
        }
    }

    @Published private var lastCheckError = ""
    @Published var message = ""
    @Published var checkedAt: Date?
    var stamp: String { checkedAt?.formatted(date: .omitted, time: .standard) ?? "—" }
    var owned =
        (try? JSONDecoder().decode(Set<Route>.self, from: prefs.data(forKey: bootKey) ?? Data())) ?? []
    private var routeSites =
        (try? JSONDecoder().decode([String: Set<String>].self, from: prefs.data(forKey: bootKey + "-sites") ?? Data())) ?? [:]
    private let monitor = NWPathMonitor()
    private var pending = false
    init() {
        record([])
        saveWatch(RouteWatch(saved: prefs.data(forKey: watchKey), names: Set(names),
                             owned: owned, known: routeSites, boot: bootKey))
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        monitor.start(queue: DispatchQueue(label: "WiFiRoute.path"))
        // Keep the network state current even with no open windows.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &observers)
        scheduleCheck()
    }

    private func scheduleCheck() {
        periodic?.cancel()
        periodic = Timer.publish(every: TimeInterval(frequency.rawValue), on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, !self.prompting, !self.updating else { return }
                self.update()
            }
    }
    deinit { monitor.cancel() }
    func refresh() {
        if updating || prompting { pending = true } else { update() }
    }
    func update(_ action: Action = .check) {
        guard !updating else {
            if action == .check { pending = true }
            return
        }
        busy = action != .check
        checking = action == .check
        if prefs.stringArray(forKey: "names") != names { prefs.set(names, forKey: "names") }
        if Set(prefs.stringArray(forKey: "selected") ?? []) != selected
            || prefs.object(forKey: "selected") == nil
        {
            prefs.set(names.filter(selected.contains), forKey: "selected")
        }
        let preview = report
        let baseline = watch
        let savedSites = routeSites
        let others = names.filter { !selected.contains($0) }
        let list = names.filter(selected.contains)
        let old = owned
        let shown = report.candidates
        let fixes = report.repairs
        DispatchQueue.global(qos: .userInitiated).async {
            var current = old
            var info = Report()
            var nextWatch = baseline
            var touched = Set<String>()
            var associations = savedSites
            var errorText = ""
            do {
                info = try inspect(list, current, others: others, known: savedSites)
                current = info.existing
                associations = info.bindings(for: current)
                if case let .restore(plan) = action {
                    try plan.validate(RouteReview(watch: baseline, report: info, boot: bootKey).restore)
                    touched = plan.sites
                    try apply(plan.changes.steps, &current, repairs: plan.repairs)
                }
                if action == .repair {
                    guard !fixes.isEmpty, fixes == info.repairs else {
                        throw Failure("Маршруты изменились. Проверьте их ещё раз.")
                    }
                    touched = Set(fixes.flatMap { info.namesByIP[$0.old.ip] ?? [] })
                    try apply([], &current, repairs: fixes)
                }
                if action == .adopt {
                    let adopt = info.candidates.intersection(shown)
                    touched = Set(adopt.flatMap { info.namesByIP[$0.ip] ?? [] })
                    current.formUnion(adopt)
                }
                if action == .enable || action == .off {
                    if action == .off, !info.canRevert, !preview.canRevert,
                       info.selectedNames == preview.selectedNames,
                       !baseline.missing(in: info).isEmpty,
                       baseline.missing(in: info) == baseline.missing(in: preview) {
                        // Already gone. Only clear reminders, without elevation.
                        nextWatch.forget(baseline.missing(in: info))
                    } else {
                        let changes = try info.checkedPlan(enabling: action == .enable, preview: preview)
                        touched = Set(changes.additions.flatMap { info.namesByIP[$0.ip] ?? [] })
                        try apply(changes.steps, &current)
                    }
                }
            } catch { errorText = error.localizedDescription }
            if action != .check {
                do {
                    if info.summary.ready {
                        associations = info.bindings(for: current)
                        nextWatch.remember(touched.intersection(list), owned: current.subtracting(old),
                                           bindings: associations, boot: bootKey)
                    }
                    info = try inspect(list, current.union(old), others: others, known: associations)
                    if current != info.existing {
                        errorText += " Таблица маршрутов отличается от ожидаемой. Проверьте состояние."
                    }
                    current = info.existing
                } catch {
                    info = Report()
                    errorText += " " + error.localizedDescription
                }
            }
            if info.summary.ready {
                associations = info.bindings(for: current)
                if errorText.isEmpty {
                    if action == .off {
                        nextWatch.forget(nextWatch.missing(in: info))
                    } else if action != .check {
                        nextWatch.remember(touched.intersection(list), owned: current, bindings: associations, boot: bootKey)
                    }
                }
            }
            DispatchQueue.main.async { [current, info, errorText, associations, nextWatch] in
                if action != .check { self.saveWatch(nextWatch) }
                if self.routeSites != associations, let data = try? JSONEncoder().encode(associations) {
                    self.routeSites = associations
                    prefs.set(data, forKey: bootKey + "-sites")
                }
                if self.owned != current, let encoded = try? JSONEncoder().encode(current) {
                    self.owned = current
                    prefs.set(encoded, forKey: bootKey)
                }
                self.checking = false
                self.busy = false
                if self.pending && action == .check {
                    self.pending = false
                    self.update()
                    return
                }
                self.review = RouteReview(watch: self.watch, report: info, boot: bootKey)
                let events = self.changeDetector.compare(info, issues: self.review.issues, error: errorText)
                self.alerts.notify(events)
                var history = events
                if action != .check && errorText.isEmpty {
                    let verb: String
                    switch action {
                    case .enable: verb = "Применён обход"
                    case .off: verb = "Возвращён обычный маршрут"
                    case .repair: verb = "Обновлён шлюз"
                    case .adopt: verb = "Маршрут принят под управление"
                    case .restore: verb = "Восстановление маршрутов"
                    default: verb = ""
                    }
                    history.append(NetworkEvent(.bypass, verb + " · Выбор: " + list.joined(separator: ", ")))
                }
                self.record(history)
                self.report = info
                if action != .check || !errorText.isEmpty || self.message == self.lastCheckError {
                    self.message = errorText
                }
                self.lastCheckError = action == .check ? errorText : ""
                self.checkedAt = Date()
                if self.pending {
                    self.pending = false
                    self.update()
                }
            }
        }
    }
}
struct VersionFooter: View {
    @State private var show = false
    private let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    private struct Release: Decodable { let version, date, note: String }
    private let history: [Release] = {
        guard let url = Bundle.main.url(forResource: "History", withExtension: "json"),
            let entries = try? JSONDecoder().decode([Release].self, from: Data(contentsOf: url))
        else { return [] }
        return entries
    }()
    var body: some View {
        Button("Версия " + version) { show.toggle() }
            .buttonStyle(.link).font(.callout).fixedSize()
            .help("История версий WiFiRoute")
            .popover(isPresented: $show, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("WiFiRoute " + version).font(.title2.bold())
                        Spacer()
                        Text("Сборка " + build).foregroundStyle(.secondary)
                    }
                    UpdateControls()
                    Divider()
                    Text("Время по Москве · ≈ по первому запуску").font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 13) {
                            ForEach(history, id: \.version) { release in
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(release.version).monospacedDigit().bold().frame(
                                        width: 62, alignment: .leading)
                                    Text(release.date).monospacedDigit().foregroundStyle(.secondary)
                                        .fixedSize()
                                    Text(release.note).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 315)
                }.padding(20).frame(width: 565)
            }
    }
}

private struct RouteDiagnostics: View {
    @ObservedObject var m: Model
    private enum Item { case commands, report }
    @State private var expanded = false
    @State private var copied: Item?
    @State private var error: String?

    private func openTerminal() {
        // Launch the system app without AppleScript, documents, shell input or arguments.
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        Task { @MainActor in
            do {
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
            } catch {
                self.error = "Не удалось открыть Терминал. " + error.localizedDescription
            }
        }
    }

    private func copy(_ item: Item) {
        let text: String
        switch item {
        case .commands:
            guard let commands = m.report.diagnosticCommands(for: m.selected) else {
                error = "Отметьте сайты с корректными доменами или IP."
                return
            }
            text = commands
        case .report:
            guard let checkedAt = m.checkedAt else { return }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            text = m.report.diagnosticReport(version: version ?? "—", checkedAt: checkedAt, error: m.message)
        }
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.setString(text, forType: .string) else {
            error = "Не удалось записать текст в буфер обмена."
            return
        }
        copied = item
    }

    private func copyLabel(_ item: Item, _ title: String, _ icon: String, _ success: String) -> some View {
        ZStack {
            Label(title, systemImage: icon).opacity(copied == item ? 0 : 1)
            if copied == item { Label(success, systemImage: "checkmark") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copied == item ? success : title)
    }

    private var buttons: some View {
        HStack(spacing: 16) {
            Button(action: openTerminal) {
                Label("Открыть Терминал", systemImage: "terminal")
            }
            .help("Открыть Терминал без вставки и запуска команд")
            Button { copy(.commands) } label: {
                copyLabel(.commands, "Скопировать команды диагностики", "chevron.left.forwardslash.chevron.right", "Команды скопированы")
            }
            .disabled(m.selected.isEmpty)
            .help(m.selected.isEmpty ? "Отметьте сайты для диагностики" :
                "Проверка VPN, DNS и маршрутов отмеченных сайтов. Вставьте в Терминал и проверьте перед нажатием Enter.")
            Button { copy(.report) } label: {
                copyLabel(.report, "Скопировать отчёт", "doc.on.doc", "Отчёт скопирован")
            }
            .disabled(m.checkedAt == nil || (m.report.summary.ready && m.report.selectedNames != m.selected))
            .help("Сведения о сети, шлюзах, ошибках и отмеченных сайтах. Проверьте данные перед отправкой.")
        }
        .font(.callout).buttonStyle(.link).fixedSize()
    }

    private var header: some View {
        let title = Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).frame(width: 10)
                Text("Сведения о маршрутах").font(.headline)
            }
        }
        .buttonStyle(.link).fixedSize()
        .accessibilityIdentifier("toggleRouteDetails")
        .accessibilityValue(expanded ? "Раскрыто" : "Свёрнуто")
        .help(expanded ? "Свернуть сведения о маршрутах" : "Показать IP и маршруты сайтов")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title
                Spacer(minLength: 0)
                buttons
            }
            VStack(alignment: .leading, spacing: 8) {
                title
                buttons
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header.frame(minHeight: 22)
            if expanded {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if !m.message.isEmpty { Text(m.message).foregroundStyle(.red) }
                        if m.report.lines.count <= 1 && m.message.isEmpty {
                            Text(m.checking ? "Проверяем маршруты…" : "Нет сведений о маршрутах.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(Array(m.report.lines.dropFirst().enumerated()), id: \.offset) { _, line in
                            Text(line).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(height: 90)
            } else if !m.message.isEmpty {
                Text(m.message).foregroundStyle(.red).lineLimit(2)
                    .textSelection(.enabled).help(m.message)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
        .alert("Диагностика", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("ОК") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }
}

private struct RouteControl: View {
    @ObservedObject var m: Model

    var body: some View {
        let count = m.review.issues.count
        let plan = m.review.restore
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Проверьте маршруты · \(count)").font(.headline)
            Text(plan == nil
                 ? (m.selected.isDisjoint(with: m.review.issues.keys)
                    ? "Отметьте нужные сайты для восстановления." : "Смотрите причины рядом с сайтами.")
                 : "Восстановление затронет только отмеченные сайты с проблемами.")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let plan {
                Button("Восстановить (\(plan.sites.count))") { m.restoration = plan }
                    .disabled(!m.canRestore).fixedSize()
                    .help(plan.description)
                    .accessibilityIdentifier("restoreRoutes")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .alert("Восстановить обход через Wi-Fi?", isPresented: Binding(
            get: { m.restoration != nil }, set: { if !$0 { m.restoration = nil } }
        ), presenting: m.restoration) { saved in
            Button("Восстановить") { m.update(.restore(saved)) }
            Button("Отмена", role: .cancel) {}
        } message: { saved in
            Text(saved.description)
        }
    }
}

struct Panel: View {
    @ObservedObject var m: Model
    @State var entry = ""
    @State private var query = ""
    @State private var siteCheck: SiteCheck?
    @Environment(\.accessibilityReduceTransparency) var reduced
    var name: String { routeHost(entry) }
    func addSite() {
        let host = name
        guard !m.busy, !host.isEmpty, !m.names.contains(host) else { return }
        query = ""
        m.checkpoint()
        m.names.append(host)
        m.selected.insert(host)
        entry = ""
        m.update()
    }
    var network: String { m.report.lines.first ?? "Определяем сеть…" }
    var actions: some View {
        HStack(spacing: 12) {
            Button {
                m.update(.off)
            } label: {
                Label("Вернуть обычный маршрут", systemImage: "arrow.uturn.backward")
            }.disabled(!m.canDisable)
                .help(m.disableHint)
            Button {
                m.update(.enable)
            } label: {
                Label("Применить через Wi-Fi", systemImage: "wifi")
            }.buttonStyle(.borderedProminent).disabled(!m.canEnable)
                .help(m.report.plan.summary + " · Изменения действуют для всех программ на этих IP.")
        }.controlSize(.large)
    }
    @available(macOS 26.0, *)
    var glassActions: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    m.update(.off)
                } label: {
                    Label("Вернуть обычный маршрут", systemImage: "arrow.uturn.backward")
                }.buttonStyle(.glass).disabled(!m.canDisable)
                    .help(m.disableHint)
                Button {
                    m.update(.enable)
                } label: {
                    Label("Применить через Wi-Fi", systemImage: "wifi")
                }.buttonStyle(.glassProminent).tint(.blue)
                    .disabled(!m.canEnable)
                    .help(m.report.plan.summary + " · Изменения действуют для всех программ на этих IP.")
            }
        }.controlSize(.large)
    }
    private var siteList: some View {
        let rows = m.groups.rows(m.names, query: query)
        // Measure the space left by the real controls, including any warnings.
        // Keep a single scroll view so a resize doesn't discard the scroll position.
        return GeometryReader { space in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows, id: \.self) { item in
                        Group {
                            switch item {
                            case let .site(n):
                                row(n).draggable(n)
                                    .contextMenu {
                                        Button("Проверить сайт") { siteCheck = SiteCheck(id: n) }
                                        ForEach(m.groups.order, id: \.self) { group in
                                            Button("В группу «" + group + "»") { m.groups.membership[n] = group }
                                        }
                                        if m.groups.membership[n] != nil {
                                            Button("Без группы") { m.groups.membership[n] = nil }
                                        }
                                    }
                            case let .group(name):
                                GroupLine(m: m, name: name, searching: !query.isEmpty)
                            }
                        }
                        .frame(height: SiteListSize.row)
                        .overlay(alignment: .bottom) { if item != rows.last { Divider().padding(.horizontal, 16) } }
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .overlay {
                if rows.isEmpty {
                    Text(query.isEmpty ? "Добавьте первый сайт" : "Нет совпадений").foregroundStyle(.secondary)
                }
            }
            .frame(height: SiteListSize.height(fitting: space.size.height))
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.10)))
            .accessibilityIdentifier("siteList")
            .frame(maxHeight: .infinity)
        }
        .frame(minHeight: SiteListSize.minimum, idealHeight: SiteListSize.maximum, maxHeight: SiteListSize.maximum)
        .layoutPriority(-1)
    }

    func row(_ n: String) -> some View {
        let state = m.report.status[n] ?? "Проверка…"
        let issue = m.review.issues[n]
        let stale = m.report.staleSites.contains(n)
        let partial = m.report.partial.contains(n)
        let ok = m.report.exceptions.contains(n) && !partial && issue == nil
        return HStack(spacing: 12) {
            Toggle(
                n,
                isOn: Binding(
                    get: { m.selected.contains(n) },
                    set: { on in
                        if on { m.selected.insert(n) } else { m.selected.remove(n) }
                        m.update()
                    })
            ).toggleStyle(.checkbox).font(.body.weight(.semibold)).lineLimit(1)
            Spacer()
            Image(
                systemName: stale || issue != nil
                    ? "exclamationmark.triangle.fill"
                    : ok ? "checkmark.circle.fill" : partial ? "circle.lefthalf.filled" : "circle"
            )
            .foregroundStyle(
                stale
                    ? Color.red
                    : issue != nil ? Color.orange : ok
                        ? Color.green
                        : partial ? Color.orange : state.hasPrefix("VPN") ? Color.blue : Color.secondary)
            VStack(alignment: .trailing, spacing: 2) {
                Text(state).font(.callout.weight(.medium))
                    .foregroundStyle(stale ? Color.red : ok ? Color.green : Color.primary)
                if let issue {
                    Text(issue).font(.caption).foregroundStyle(.orange)
                } else if m.report.unavailableIPv6.contains(n) {
                    Text("IPv6 недоступен в этой сети").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { siteCheck = SiteCheck(id: n) } label: {
                    Image(systemName: "waveform.path.ecg").foregroundStyle(.blue)
                }.buttonStyle(.plain).help("Проверить сайт по HTTPS").accessibilityLabel("Проверить сайт " + n)
                Button {
                    m.removeSite(n)
            } label: {
                Image(systemName: "trash").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help("Удалить из списка").accessibilityLabel("Удалить " + n)
        }.padding(.horizontal, 16)
    }
    func indicator(_ title: String, _ icon: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var dashboard: some View {
        let r = m.report
        let s = r.summary
        let count = r.exceptions.count
        let part = r.exceptions.intersection(r.partial).count
        let totals = part > 0 ? "\(count) · частично \(part)" : "\(count) из \(m.names.count)"
        return HStack(spacing: 14) {
            indicator("VPN", "lock.shield", s.vpn, s.vpn == "Подключён" ? .green : .orange)
            Divider()
            indicator("Wi-Fi", "wifi", s.wifi, s.wifi == "Подключён" ? .green : .orange)
            Divider()
            indicator(
                "Трафик IPv4", "arrow.left.arrow.right", s.traffic,
                s.traffic == "Через VPN" ? .green : .orange
            )
            .help("Маршруты macOS к 1.1.1.1 и 208.67.222.222. Доступность интернета не проверяется.")
            Divider()
            indicator(
                "Исключения", "point.3.connected.trianglepath.dotted", s.ready ? totals : "Нет данных",
                !r.staleSites.isEmpty ? .red : part > 0 ? .orange : count > 0 ? .green : .secondary
            )
            .help("Сайты с отдельным маршрутом через Wi-Fi. Частичные включены в общее число.")
        }.padding(13).frame(height: 68).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.10)))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(
                    width: 58, height: 58)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Маршруты Wi-Fi").font(.largeTitle.bold())
                    Text(network).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text("Под управлением · " + String(m.owned.count)).font(.headline)
                    Text(m.busy ? "Обновление…" : "Проверено в " + m.stamp).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            dashboard
            if !m.review.issues.isEmpty { RouteControl(m: m) }
            if !m.report.repairs.isSubset(of: m.review.restore?.repairs ?? []) {
                HStack {
                    Label("Устаревший шлюз Wi-Fi", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Обновить маршруты") { m.repairPrompt = true }.disabled(m.checking)
                        .alert("Обновить шлюз и взять маршруты под управление?", isPresented: $m.repairPrompt) {
                            Button("Обновить") { m.update(.repair) }
                            Button("Отмена", role: .cancel) {}
                        } message: {
                            Text(m.report.repairs.map { $0.description }.sorted().joined(separator: "\n"))
                        }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "globe").foregroundStyle(.secondary)
                    TextField("Ссылка, домен или IP", text: $entry).textFieldStyle(.plain).onSubmit { addSite() }
                    Button("Добавить") { addSite() }.disabled(name.isEmpty || m.names.contains(name))
                }.padding(.horizontal, 12).padding(.vertical, 7).background(
                    Color(nsColor: .textBackgroundColor), in: Capsule()
                ).overlay(Capsule().stroke(.primary.opacity(0.14)))
                HStack(spacing: 12) {
                    Label("Если сайт использует поддомены для входа или загрузки данных, добавьте их отдельно.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(m.allSitesSelected ? "Снять все" : "Выбрать все") { m.toggleAllSites() }
                        .disabled(!query.isEmpty)
                        .fixedSize()
                        .disabled(m.names.isEmpty || m.confirm || m.repairPrompt)
                        .accessibilityIdentifier("toggleAllSites")
                        .help("Изменить все галочки в списке без изменения маршрутов")
                }.padding(.horizontal, 12)
                if !entry.isEmpty {
                    Text(
                        name.isEmpty
                            ? "Проверьте ссылку, домен или IP"
                            : m.names.contains(name) ? name + " уже в списке" : "Будет добавлен " + name
                    )
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 12)
                }
            }
            if !query.isEmpty {
                HStack {
                    Text("Фильтр «" + query + "» · Действия затронут и скрытые отмеченные сайты.").lineLimit(1)
                    Spacer()
                    Button("Показать все") { query = "" }
                }
            }
            siteList
            HStack {
                Spacer()
                if #available(macOS 26.0, *) { glassActions } else { actions }
                Spacer()
            }
            if m.selected.isEmpty {
                Text("Отметьте сайты, для которых хотите изменить маршрут.").font(.callout).foregroundStyle(.secondary)
            } else if let warning = m.report.sharedWarning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            } else if m.report.failed {
                Label(
                    "Ошибка DNS. Отключить можно только известные маршруты отмеченных сайтов.",
                    systemImage: "exclamationmark.triangle"
                ).foregroundStyle(.orange)
            } else {
                Text("Обе кнопки действуют только на отмеченные сайты (\(m.selected.count) из \(m.names.count)). Галочки сами по себе маршрут не меняют.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            RouteDiagnostics(m: m)
            if !m.report.candidates.isEmpty {
                Button("Взять под управление временные маршруты (\(m.report.candidates.count))") {
                    m.confirm = true
                }.disabled(m.checking)
                    .alert("Разрешить последующее удаление этих маршрутов?", isPresented: $m.confirm) {
                        Button("Взять под управление") { m.update(.adopt) }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text(m.report.candidates.map { "\($0.ip) → \($0.gw)" }.joined(separator: "\n"))
                    }
            }
            HStack(alignment: .bottom, spacing: 16) {
                Text("Сайтов под контролем · \(m.watch.sites.count)    Проверка при смене сети и \(m.frequency.title.lowercased())").font(
                    .caption
                ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                UpdateOffer()
                VersionFooter()
            }
        }.padding(.horizontal, 26).padding(.vertical, 14).frame(minWidth: 770)
            .background {
                if reduced {
                    LinearGradient(
                        colors: [
                            Color.blue.opacity(0.15), Color(nsColor: .windowBackgroundColor),
                            Color.indigo.opacity(0.13),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing
                    ).ignoresSafeArea()
                } else {
                    LinearGradient(
                        colors: [
                            Color.cyan.opacity(0.10), Color.blue.opacity(0.035), Color.indigo.opacity(0.10),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing
                    ).ignoresSafeArea()
                }
            }
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    GroupTools(m: m, query: $query)
                }
                ToolbarItem(placement: .automatic) {
                    GuideButton()
                }
                ToolbarItem(placement: .automatic) {
                    SettingsLink {
                        Label("Настройки", systemImage: "gearshape")
                    }.help("Настройки и обратная связь")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        m.message = ""
                        m.update()
                    } label: {
                        Label("Проверить", systemImage: "arrow.clockwise")
                    }.help("Проверить маршруты").disabled(m.updating)
                }
            }
            .disabled(m.busy || m.installPhase != nil)
            .onAppear { if !m.updating { m.update() } }
            .sheet(item: $siteCheck) { CheckView(m: m, name: $0.id) }
            .modifier(WelcomeSheet(presented: $m.welcome))
    }
}
// macOS restores the previous frame before applying a scene's default size.
// Enlarge older windows once, then leave subsequent manual resizing alone.
private struct WindowFit: NSViewRepresentable {
    static let preferred = NSSize(width: 1020, height: 800)

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, let screen = window.screen,
                    !window.styleMask.contains(.fullScreen), !prefs.bool(forKey: "windowFit138")
                else { return }

                let bounds = screen.visibleFrame
                let old = window.frame
                let content = window.contentLayoutRect
                let width = min(bounds.width, old.width + max(0, WindowFit.preferred.width - content.width))
                let height = min(bounds.height, old.height + max(0, WindowFit.preferred.height - content.height))
                if width > old.width || height > old.height {
                    let x = min(max(bounds.minX, old.midX - width / 2), bounds.maxX - width)
                    let y = min(max(bounds.minY, old.midY - height / 2), bounds.maxY - height)
                    window.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
                }
                prefs.set(true, forKey: "windowFit138")
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ nsView: Anchor, context: Context) {}
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard prefs.bool(forKey: "startHidden"), !WelcomePolicy.shouldPresent(in: prefs) else { return }
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
            NSApp.hide(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppInstaller.replacing ? .terminateCancel : .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main struct WiFiRoute: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()
    @StateObject private var updates = UpdateChecker()
    @AppStorage("showCount") private var showCount = false

    var body: some Scene {
        Window("WiFiRoute", id: "main") { Panel(m: model).background(WindowFit()).environmentObject(updates).environmentObject(model) }
            .defaultSize(WindowFit.preferred)
            .windowResizability(.contentMinSize)
            .commands { GuideCommands(welcome: $model.welcome) }
        Window("Справка WiFiRoute", id: GuideView.windowID) { GuideView() }
            .defaultSize(width: 860, height: 610)
            .windowResizability(.contentMinSize)
        Settings { RouteSettings(m: model).environmentObject(updates).environmentObject(model) }
        MenuBarExtra {
            RouteMenu(m: model).environmentObject(updates).environmentObject(model)
        } label: {
            Image(nsImage: OrbitMark.icon(count: showCount ? model.report.exceptions.count : nil,
                                          attention: model.attention))
                .accessibilityLabel(model.attention ? "WiFiRoute · проверьте маршруты" : "WiFiRoute")
        }.menuBarExtraStyle(.window)
    }
}
