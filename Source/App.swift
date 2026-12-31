import Combine
import Network
import SwiftUI

let prefs = UserDefaults.standard
let bootKey =
    "routes-" + ((try? run("/usr/sbin/sysctl", ["-n", "kern.bootsessionuuid"])) ?? UUID().uuidString)
enum Action: Equatable { case check, enable, off, adopt, repair, restore(Restoration), pause(Int), automatic(RecoveryRequest) }
private extension Action {
    var supportAction: SupportAction {
        switch self {
        case .check: return .monitor
        case .enable: return .enable
        case .off: return .disable
        case .repair: return .repair
        case .pause: return .pause
        case .adopt: return .adopt
        case .automatic: return .automatic
        case .restore: return .restore
        }
    }
}
@MainActor final class Model: ObservableObject {
    @Published var names = prefs.stringArray(forKey: "names") ?? []
    @Published var selected = Set(prefs.stringArray(forKey: "selected") ?? [])
    @Published var recovery = (try? JSONDecoder().decode(RecoveryRules.self, from: prefs.data(forKey: "recovery.v2") ?? Data())) ?? RecoveryRules() {
        didSet {
            if let data = try? JSONEncoder().encode(recovery) { prefs.set(data, forKey: "recovery.v2") }
        }
    }
    var lastRecovery = Date.distantPast
    var pauseNames: Set<String> {
        Set(report.bindings(for: report.selectedRoutes).values.flatMap { $0 })
    }
    var canPause: Bool {
        !updating && !prompting && report.selectedNames == selected &&
            report.sharedIPs.isEmpty && !report.failed && report.canRevert &&
            !pauseNames.isEmpty && pauseNames.isSubset(of: watch.sites.keys) &&
            (recovery.pauseUntil ?? .distantPast) <= Date()
    }

    private func tryRecovery() {
        guard recovery.enabled, !prompting, !updating, !restoringList,
              Date().timeIntervalSince(lastRecovery) >= 90,
              report.selectedNames == selected, !review.issues.isEmpty else { return }
        let ssid = recovery.networks.isEmpty ? nil : RecoveryService.ssid
        guard let plan = recovery.plan(ssid: ssid, report: report, watch: watch, boot: bootKey, now: Date()) else { return }
        let job = RecoveryRequest(names: names, checked: selected, watch: watch, owned: owned, bindings: routeSites,
                                  rules: recovery, ssid: ssid, boot: bootKey, plan: plan)
        lastRecovery = Date()
        do {
            try job.validateInputs()
            guard RecoveryService.service.status == .enabled else {
                throw Failure(bi("Разрешите помощник или восстановите вручную.","Approve the helper or restore manually."))
            }
            update(.automatic(job))
        } catch {
            let code: SupportCode = RecoveryService.service.status == .enabled ? .policy : .permission
            SupportLog.shared.record(SupportFault(.automatic, code, report: report, system: SupportSystemError(error)))
            message = error.localizedDescription
        }
    }

    @Published var backups = (try? JSONDecoder().decode([SiteArchive].self, from: prefs.data(forKey: "listBackups.v1") ?? Data())) ?? []
    var restoringList = false
    @Published var groups = (try? JSONDecoder().decode(SiteGroups.self, from: prefs.data(forKey: "groups.v1") ?? Data())) ?? SiteGroups() {
        willSet {
            if groups.order != newValue.order || groups.membership != newValue.membership { checkpoint() }
        }
        didSet { if let data = try? JSONEncoder().encode(groups) { prefs.set(data, forKey: "groups.v1") } }
    }
    @Published var welcome = WelcomePolicy.shouldPresent(in: prefs)
    let health = HealthMonitor(defaults: prefs, log: .shared, defaultMinutes: 0)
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
        recovery.forget([name])
        health.setService(nil, for: name)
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
        return bi("Снять маршрутов: \(report.offPlan.removals.count)", "Remove routes: \(report.offPlan.removals.count)") +
            (count == 0 ? "" : bi(" · Отключить напоминания о пропавших маршрутах (\(count))", " · Forget missing routes (\(count))"))
    }

    @Published private(set) var installPhase: String?
    func installUpdate(_ version: ReleaseVersion) {
        guard !updating, !prompting else { return }
        installPhase = bi("Проверка выпуска…", "Checking release…")
        Task { @MainActor in
            do {
                try await AppInstaller.install(version) { self.installPhase = $0 }
                NSApp.terminate(nil)
            } catch {
                SupportLog.shared.record(SupportFault(.updateInstall, .install(installPhase), system: SupportSystemError(error)))
                installPhase = nil
                let alert = NSAlert()
                alert.messageText = bi("Не удалось обновить WiFiRoute", "Could not update WiFiRoute")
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
    private var lastPath: NWPath?
    private lazy var wake = WakeRefresh(health: health) { [weak self] in self?.refresh() }
    @Published private(set) var waitingForNetwork = false

    private func transition(_ path: NWPath, woke: Bool = false) {
        guard woke || (!wake.sleeping && path != lastPath) else { return }
        lastPath = path
        let online = path.status == .satisfied
        if woke { wake.wake(online: online) } else { wake.networkChanged(online: online) }
        waitingForNetwork = !online
        report = Report()
        review = RouteReview()
        checkedAt = nil
    }

    init() {
        record([])
        saveWatch(RouteWatch(saved: prefs.data(forKey: watchKey), names: Set(names),
                             owned: owned, known: routeSites, boot: bootKey))
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.transition(path) }
        }
        monitor.start(queue: .main)
        // Workspace power notifications arrive on the main thread. Invalidate
        // before sleep, not on a later run loop tick after waking.
        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.wake.sleep() }
            .store(in: &observers)
        center.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.transition(self.monitor.currentPath, woke: true)
            }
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
        if prefs.stringArray(forKey: "names") != names { prefs.set(names, forKey: "names") }
        if Set(prefs.stringArray(forKey: "selected") ?? []) != selected
            || prefs.object(forKey: "selected") == nil
        {
            prefs.set(names.filter(selected.contains), forKey: "selected")
        }
        guard wake.canCheck else { return }
        let ticket = wake.generation
        if action == .check { pending = false } else { health.cancel() }
        busy = action != .check
        checking = action == .check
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
            var stage = SupportCode.inspect
            var failures = [SupportFault]()
            do {
                info = try inspect(list, current, others: others, known: savedSites)
                current = info.existing
                associations = info.bindings(for: current)
                stage = .changed
                if case let .automatic(job) = action {
                    try job.validate(info, at: Date())
                    guard current == job.owned, associations == job.bindings else {
                        throw Failure("Маршруты изменились. Автовосстановление остановлено.")
                    }
                    stage = .connection
                    let reply = try RecoveryService.send(job)
                    stage = .worker
                    let allowed = old.union(job.plan.changes.additions).union(job.plan.repairs.map(\.new))
                    guard reply.owned.isSubset(of: allowed) else { throw Failure("Проверьте ответ помощника.") }
                    current = reply.owned
                    touched = job.plan.sites
                    if !reply.failure.isEmpty { throw Failure(reply.failure) }
                }
                if case let .pause(minutes) = action {
                    let changes = try info.checkedPlan(enabling: false, preview: preview)
                    let sites = Set(info.bindings(for: info.selectedRoutes).values.flatMap { $0 })
                    guard [15,30,60].contains(minutes), !sites.isEmpty, !info.failed, info.sharedIPs.isEmpty,
                          sites.isSubset(of: baseline.sites.keys),
                          info.bindings(for: info.selectedRoutes) == preview.bindings(for: preview.selectedRoutes)
                    else { throw Failure("Изменились условия паузы. Повторите проверку.") }
                    stage = .apply
                    try apply(changes.steps, &current)
                }
                if case let .restore(plan) = action {
                    try plan.validate(RouteReview(watch: baseline, report: info, boot: bootKey).restore)
                    touched = plan.sites
                    stage = .apply
                    try apply(plan.changes.steps, &current, repairs: plan.repairs)
                }
                if action == .repair {
                    guard !fixes.isEmpty, fixes == info.repairs else {
                        throw Failure(bi("Маршруты изменились. Проверьте их ещё раз.", "Routes changed. Check them again."))
                    }
                    touched = Set(fixes.flatMap { info.namesByIP[$0.old.ip] ?? [] })
                    stage = .apply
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
                        stage = .apply
                        try apply(changes.steps, &current)
                    }
                }
            } catch {
                errorText = error.localizedDescription
                failures.append(SupportFault(action.supportAction, stage, report: info, system: SupportSystemError(error)))
            }
            if action != .check {
                do {
                    if info.summary.ready {
                        associations = info.bindings(for: current)
                        nextWatch.remember(touched.intersection(list), owned: current.subtracting(old),
                                           bindings: associations, boot: bootKey)
                    }
                    info = try inspect(list, current.union(old), others: others, known: associations)
                    if current != info.existing {
                        failures.append(SupportFault(action.supportAction, .mismatch, report: info))
                        errorText += bi(" Таблица маршрутов отличается от ожидаемой. Проверьте состояние.", " Route table differs from expected. Check again.")
                    }
                    current = info.existing
                } catch {
                    failures.append(SupportFault(action.supportAction, .verify, system: SupportSystemError(error)))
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
            DispatchQueue.main.async { [current, info, errorText, associations, nextWatch, failures] in
                // A route scan that crossed sleep or a path transition cannot
                // overwrite newer state, ownership, history, or the health cache.
                self.checking = false
                self.busy = false
                if action == .check && (!self.wake.accepts(ticket) || self.pending) {
                    self.pending = false
                    if self.wake.canCheck { self.refresh() }
                    return
                }
                let preserve = action == .check && self.wake.keepLedger(previous: old, report: info)
                let support = SupportLog.shared
                support.prune()
                for fault in failures { support.record(fault) }
                if action != .check { self.saveWatch(nextWatch) }
                if !preserve, self.routeSites != associations, let data = try? JSONEncoder().encode(associations) {
                    self.routeSites = associations
                    prefs.set(data, forKey: bootKey + "-sites")
                }
                if !preserve, self.owned != current, let encoded = try? JSONEncoder().encode(current) {
                    self.owned = current
                    prefs.set(encoded, forKey: bootKey)
                }
                if (self.recovery.pauseUntil ?? .distantFuture) <= Date() {
                    self.recovery.pauseUntil = nil
                    self.recovery.paused = []
                    self.lastRecovery = .distantPast
                }
                if case let .pause(minutes) = action, errorText.isEmpty {
                    self.recovery.paused = Set(preview.bindings(for: preview.selectedRoutes).values.flatMap { $0 })
                    self.recovery.pauseUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
                }
                if action == .off && errorText.isEmpty {
                    self.recovery.forget(Set(list).subtracting(self.watch.sites.keys))
                }
                if action == .enable && errorText.isEmpty {
                    self.recovery.paused.subtract(list)
                    if self.recovery.paused.isEmpty { self.recovery.pauseUntil = nil }
                }
                var monitored = self.watch
                monitored.includeManaged(info, names: Set(self.names), boot: bootKey)
                if monitored != self.watch { self.saveWatch(monitored) }
                var visible = self.watch
                if (self.recovery.pauseUntil ?? .distantPast) > Date() { visible.forget(self.recovery.paused) }
                self.review = RouteReview(watch: visible, report: info, boot: bootKey)
                for code in SupportNetwork.findings(info, review: self.review) {
                    support.record(SupportFault(action.supportAction, code, report: info))
                }
                let events = self.changeDetector.compare(info, issues: self.review.issues, error: errorText)
                self.alerts.notify(events)
                var history = events
                if action != .check && errorText.isEmpty {
                    let verb: String
                    switch action {
                    case .enable: verb = bi("Применён обход", "Bypass applied")
                    case .off: verb = bi("Возвращён обычный маршрут", "Normal route restored")
                    case .repair: verb = bi("Обновлён шлюз", "Gateway updated")
                    case .adopt: verb = bi("Маршрут принят под управление", "Route adopted")
                    case .automatic: verb = bi("Автовосстановление","Automatic recovery")
                    case .pause: verb = bi("Пауза обхода","Bypass paused")
                    case .restore: verb = bi("Восстановление маршрутов", "Restoring routes")
                    default: verb = ""
                    }
                    history.append(NetworkEvent(.bypass, verb + bi(" · Выбор: ", " · Selection: ") + list.joined(separator: ", ")))
                }
                self.record(history)
                self.report = info
                if action != .check || !errorText.isEmpty || self.message == self.lastCheckError {
                    self.message = errorText
                }
                self.lastCheckError = action == .check ? errorText : ""
                self.checkedAt = Date()
                if !self.pending && self.wake.accepts(ticket) && self.wake.canProbe {
                    let paused: Set<String> = (self.recovery.pauseUntil ?? .distantPast) > Date() ? self.recovery.paused : []
                    self.health.update(names: self.names, report: info, paused: paused)
                }
                if action == .check && errorText.isEmpty && !self.pending && self.wake.canProbe
                    && !self.wake.stabilizing && !preserve { self.tryRecovery() }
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
        Button(bi("Версия ", "Version ") + version) { show.toggle() }
            .buttonStyle(.link).font(.callout).fixedSize()
            .help(bi("История версий WiFiRoute", "WiFiRoute release history"))
            .popover(isPresented: $show, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("WiFiRoute " + version).font(.title2.bold())
                        Spacer()
                        Text(bi("Сборка ", "Build ") + build).foregroundStyle(.secondary)
                    }
                    UpdateControls()
                    Divider()
                    Text(bi("Время по Москве · ≈ по первому запуску", "Moscow time · ≈ first launch")).font(.caption).foregroundStyle(.secondary)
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
                SupportLog.shared.record(SupportFault(.diagnostics, .terminal, system: SupportSystemError(error)))
                self.error = bi("Не удалось открыть Терминал. ", "Could not open Terminal. ") + error.localizedDescription
            }
        }
    }

    private func copy(_ item: Item) {
        let text: String
        switch item {
        case .commands:
            guard let commands = m.report.diagnosticCommands(for: m.selected) else {
                error = bi("Отметьте сайты с корректными доменами или IP.", "Select valid domains or IPs.")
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
            SupportLog.shared.record(SupportFault(.diagnostics, .clipboard))
            error = bi("Не удалось записать текст в буфер обмена.", "Could not copy text.")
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
                Label(bi("Открыть Терминал", "Open Terminal"), systemImage: "terminal")
            }
            .help(bi("Открыть Терминал без вставки и запуска команд", "Open Terminal without inserting or running commands"))
            Button { copy(.commands) } label: {
                copyLabel(.commands, bi("Скопировать команды диагностики", "Copy diagnostic commands"), "chevron.left.forwardslash.chevron.right", bi("Команды скопированы", "Commands copied"))
            }
            .disabled(m.selected.isEmpty)
            .help(m.selected.isEmpty ? bi("Отметьте сайты для диагностики", "Select sites to diagnose") :
                bi("Проверка VPN, DNS и маршрутов отмеченных сайтов. Вставьте в Терминал и проверьте перед нажатием Enter.", "Review the commands before running them in Terminal."))
            Button { copy(.report) } label: {
                copyLabel(.report, bi("Скопировать отчёт", "Copy report"), "doc.on.doc", bi("Отчёт скопирован", "Report copied"))
            }
            .disabled(m.checkedAt == nil || (m.report.summary.ready && m.report.selectedNames != m.selected))
            .help(bi("Сведения о сети, шлюзах, ошибках и отмеченных сайтах. Проверьте данные перед отправкой.", "Review the report for personal information before sharing."))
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
                Text(bi("Сведения о маршрутах", "Route details")).font(.headline)
            }
        }
        .buttonStyle(.link).fixedSize()
        .accessibilityIdentifier("toggleRouteDetails")
        .accessibilityValue(expanded ? bi("Раскрыто", "Expanded") : bi("Свёрнуто", "Collapsed"))
        .help(expanded ? bi("Свернуть сведения о маршрутах", "Hide route details") : bi("Показать IP и маршруты сайтов", "Show addresses and routes"))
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
                            Text(m.checking ? bi("Проверяем маршруты…", "Checking routes…") : bi("Нет сведений о маршрутах.", "No route data."))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(Array(m.report.lines.dropFirst().enumerated()), id: \.offset) { _, line in
                            Text(displayText(line)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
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
        .alert(bi("Диагностика", "Diagnostics"), isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button(bi("ОК", "OK")) { error = nil }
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
            Text(bi("Проверьте маршруты · \(count)", "Review routes · \(count)")).font(.headline)
            Text(!m.report.staleSources.isEmpty && plan == nil
                 ? bi("Для затронутых сайтов верните обычный маршрут, затем снова примените обход через Wi-Fi.",
                      "For affected sites, restore the normal route, then apply the Wi-Fi bypass again.")
                 : plan == nil
                 ? (m.selected.isDisjoint(with: m.review.issues.keys)
                    ? bi("Отметьте нужные сайты для восстановления.", "Select sites to restore.") : bi("Смотрите причины рядом с сайтами.", "See the issues next to each site."))
                 : bi("Восстановление затронет только отмеченные сайты с проблемами.", "Only selected sites with issues will be restored."))
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let plan {
                Button(bi("Восстановить (\(plan.sites.count))", "Restore (\(plan.sites.count))")) { m.restoration = plan }
                    .disabled(!m.canRestore).fixedSize()
                    .help(plan.description)
                    .accessibilityIdentifier("restoreRoutes")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .alert(bi("Восстановить обход через Wi-Fi?", "Restore Wi-Fi bypass?"), isPresented: Binding(
            get: { m.restoration != nil }, set: { if !$0 { m.restoration = nil } }
        ), presenting: m.restoration) { saved in
            Button(bi("Восстановить", "Restore")) { m.update(.restore(saved)) }
            Button(bi("Отмена", "Cancel"), role: .cancel) {}
        } message: { saved in
            Text(displayText(saved.description))
        }
    }
}

struct Panel: View {
    @ObservedObject var m: Model
    @ObservedObject private var health: HealthMonitor

    init(m: Model) {
        self.m = m
        health = m.health
    }

    @State var entry = ""
    @AppStorage("ui.compact") private var compact = false
    @AppStorage("ui.showNetwork") private var showNetwork = true
    @AppStorage("ui.showTraffic") private var showTraffic = true
    @AppStorage("ui.showCount") private var showExceptions = true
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
    var network: String { m.report.lines.first ?? bi("Определяем сеть…", "Detecting network…") }
    var actions: some View {
        HStack(spacing: 12) {
            Button {
                m.update(.off)
            } label: {
                Label(bi("Вернуть обычный маршрут", "Restore normal route"), systemImage: "arrow.uturn.backward")
            }.disabled(!m.canDisable)
                .help(m.disableHint)
            Button {
                m.update(.enable)
            } label: {
                Label(bi("Применить через Wi-Fi", "Apply via Wi-Fi"), systemImage: "wifi")
            }.buttonStyle(.borderedProminent).disabled(!m.canEnable)
                .help(m.report.plan.summary + bi(" · Изменения действуют для всех программ на этих IP.", " · Affects all apps using these IPs."))
        }.controlSize(.large)
    }
    @available(macOS 26.0, *)
    var glassActions: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    m.update(.off)
                } label: {
                    Label(bi("Вернуть обычный маршрут", "Restore normal route"), systemImage: "arrow.uturn.backward")
                }.buttonStyle(.glass).disabled(!m.canDisable)
                    .help(m.disableHint)
                Button {
                    m.update(.enable)
                } label: {
                    Label(bi("Применить через Wi-Fi", "Apply via Wi-Fi"), systemImage: "wifi")
                }.buttonStyle(.glassProminent).tint(.blue)
                    .disabled(!m.canEnable)
                    .help(m.report.plan.summary + bi(" · Изменения действуют для всех программ на этих IP.", " · Affects all apps using these IPs."))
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
                                        Button(bi("Проверить сайт", "Check site")) { siteCheck = SiteCheck(id: n) }
                                        SiteHealthMenu(monitor: m.health, name: n) { m.refresh() }
                                        ForEach(m.groups.order, id: \.self) { group in
                                            Button(bi("В группу «", "Move to «") + group + "»") { m.groups.membership[n] = group }
                                        }
                                        if m.groups.membership[n] != nil {
                                            Button(bi("Без группы", "Ungrouped")) { m.groups.membership[n] = nil }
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
                    Text(query.isEmpty ? bi("Добавьте первый сайт", "Add your first site") : bi("Нет совпадений", "No matches")).foregroundStyle(.secondary)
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
        let issue = m.review.issues[n]
        let stale = m.report.staleSites.contains(n) || m.report.staleSources.contains(n)
        let partial = m.report.partial.contains(n)
        let routed = !m.waitingForNetwork && m.report.exceptions.contains(n) && !partial && issue == nil
        let pendingResponse = routed && health.awaitingResponse(n)
        let ok = routed && !pendingResponse
        let state = m.waitingForNetwork ? bi("Ожидание сети", "Waiting for network")
            : pendingResponse ? bi("Маршрут через Wi-Fi", "Wi-Fi route")
            : m.report.status[n] ?? bi("Проверка…", "Checking…")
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
            SiteHealthBadge(monitor: m.health, name: n)
            Image(
                systemName: stale || issue != nil
                    ? "exclamationmark.triangle.fill"
                    : pendingResponse ? "wifi" : ok ? "checkmark.circle.fill" : partial ? "circle.lefthalf.filled" : "circle"
            )
            .foregroundStyle(
                stale
                    ? Color.red
                    : issue != nil ? Color.orange : ok
                        ? Color.green
                        : partial ? Color.orange : state.hasPrefix("VPN") ? Color.blue : Color.secondary)
            VStack(alignment: .trailing, spacing: 2) {
                Text(displayText(state)).font(.callout.weight(.medium))
                    .foregroundStyle(stale ? Color.red : ok ? Color.green : Color.primary)
                if let issue {
                    Text(displayText(issue)).font(.caption).foregroundStyle(.orange)
                } else if m.recovery.paused.contains(n), let until = m.recovery.pauseUntil, until > Date() {
                    Text(bi("Пауза до ","Paused until ") + until.formatted(date:.omitted,time:.shortened)).font(.caption)
                } else if m.report.unavailableIPv6.contains(n) {
                    Text(bi("IPv6 недоступен в этой сети", "IPv6 unavailable on this network")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { siteCheck = SiteCheck(id: n) } label: {
                    Image(systemName: "waveform.path.ecg").foregroundStyle(.blue)
                }.buttonStyle(.plain).help(bi("Проверить сайт по HTTPS", "Check site via HTTPS")).accessibilityLabel(bi("Проверить сайт ", "Check site ") + n)
                Button {
                    m.removeSite(n)
            } label: {
                Image(systemName: "trash").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help(bi("Удалить из списка", "Remove from list")).accessibilityLabel(bi("Удалить ", "Remove ") + n)
        }.padding(.horizontal, 16)
    }
    func indicator(_ title: String, _ icon: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(displayText(value)).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var dashboard: some View {
        let r = m.report
        let s = r.summary
        let count = r.exceptions.count
        let part = r.exceptions.intersection(r.partial).count
        let totals = m.waitingForNetwork ? bi("Ожидание сети", "Waiting for network") : part > 0 ? bi("\(count) · частично \(part)", "\(count) · partial \(part)") : bi("\(count) из \(m.names.count)", "\(count) of \(m.names.count)")
        return HStack(spacing: 14) {
            indicator("VPN", "lock.shield", s.vpn, s.vpn == "Подключён" ? .green : .orange)
            Divider()
            indicator("Wi-Fi", "wifi", s.wifi, s.wifi == "Подключён" ? .green : .orange)
            if showTraffic {
            Divider()
            indicator(
                bi("Трафик IPv4", "IPv4 traffic"), "arrow.left.arrow.right", s.traffic,
                s.traffic == "Через VPN" ? .green : .orange
            )
            .help(bi("Маршруты macOS к 1.1.1.1 и 208.67.222.222. Доступность интернета не проверяется.", "macOS routes to 1.1.1.1 and 208.67.222.222. This does not test internet access."))
            }
            if showExceptions {
            Divider()
            indicator(
                bi("Исключения", "Exceptions"), "point.3.connected.trianglepath.dotted", s.ready ? totals : bi("Нет данных", "No data"),
                m.waitingForNetwork ? .secondary : !r.staleSites.isEmpty || !r.staleSources.isEmpty ? .red : part > 0 ? .orange : count > 0 ? .green : .secondary
            )
            .help(bi("Сайты с отдельным маршрутом через Wi-Fi. Частичные включены в общее число.", "Sites with a Wi-Fi route, including partial exceptions."))
            }
        }.padding(compact ? 8 : 13).frame(height: compact ? 55 : 68).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.10)))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(
                    width: compact ? 36 : 58, height: compact ? 36 : 58)
                VStack(alignment: .leading, spacing: 5) {
                    Text(bi("Маршруты Wi-Fi", "Wi-Fi Routes")).font(compact ? .headline : .largeTitle.bold())
                    if showNetwork { Text(displayText(network)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text(bi("Под управлением · ", "Managed · ") + String(m.owned.count)).font(.headline)
                    Text(m.busy ? bi("Обновление…", "Updating…") : bi("Проверено в ", "Checked at ") + m.stamp).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            dashboard
            if !m.review.issues.isEmpty { RouteControl(m: m) }
            if !m.report.repairs.isSubset(of: m.review.restore?.repairs ?? []) {
                HStack {
                    Label(bi("Устаревший шлюз Wi-Fi", "Outdated Wi-Fi gateway"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Spacer()
                    Button(bi("Обновить маршруты", "Update routes")) { m.repairPrompt = true }.disabled(m.checking)
                        .alert(bi("Обновить шлюз и взять маршруты под управление?", "Update the gateway and manage these routes?"), isPresented: $m.repairPrompt) {
                            Button(bi("Обновить", "Update")) { m.update(.repair) }
                            Button(bi("Отмена", "Cancel"), role: .cancel) {}
                        } message: {
                            Text(m.report.repairs.map { $0.description }.sorted().joined(separator: "\n"))
                        }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "globe").foregroundStyle(.secondary)
                    TextField(bi("Ссылка, домен или IP", "URL, domain or IP"), text: $entry).textFieldStyle(.plain).onSubmit { addSite() }
                    Button(bi("Добавить", "Add")) { addSite() }.disabled(name.isEmpty || m.names.contains(name))
                }.padding(.horizontal, 12).padding(.vertical, 7).background(
                    Color(nsColor: .textBackgroundColor), in: Capsule()
                ).overlay(Capsule().stroke(.primary.opacity(0.14)))
                HStack(spacing: 12) {
                    Label(bi("Если сайт использует поддомены для входа или загрузки данных, добавьте их отдельно.", "Add separate subdomains for sign-in and data requests."), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(m.allSitesSelected ? bi("Снять все", "Deselect all") : bi("Выбрать все", "Select all")) { m.toggleAllSites() }
                        .disabled(!query.isEmpty)
                        .fixedSize()
                        .disabled(m.names.isEmpty || m.confirm || m.repairPrompt)
                        .accessibilityIdentifier("toggleAllSites")
                        .help(bi("Изменить выбор всех сайтов", "Change selection of all sites"))
                }.padding(.horizontal, 12)
                if !entry.isEmpty {
                    Text(
                        name.isEmpty
                            ? bi("Проверьте ссылку, домен или IP", "Check the URL, domain or IP")
                            : m.names.contains(name) ? name + bi(" уже в списке", " is already listed") : bi("Будет добавлен ", "Will add ") + name
                    )
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 12)
                }
            }
            if !query.isEmpty {
                HStack {
                    Text(bi("Фильтр «", "Filter «") + query + bi("» · Действия затронут и скрытые отмеченные сайты.", "» · Actions include hidden checked sites.")).lineLimit(1)
                    Spacer()
                    Button(bi("Показать все", "Show all")) { query = "" }
                }
            }
            siteList
            HStack {
                Spacer()
                if #available(macOS 26.0, *) { glassActions } else { actions }
                PauseControl(m: m)
                Spacer()
            }
            if m.selected.isEmpty {
                Text(bi("Отметьте сайты, для которых хотите изменить маршрут.", "Select sites to change their routes.")).font(.callout).foregroundStyle(.secondary)
            } else if let warning = m.report.sharedWarning {
                Label(displayText(warning), systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            } else if m.report.failed {
                Label(
                    bi("Ошибка DNS. Отключить можно только известные маршруты отмеченных сайтов.", "DNS error. Only known routes for checked sites can be removed."),
                    systemImage: "exclamationmark.triangle"
                ).foregroundStyle(.orange)
            } else {
                if m.recovery.enabled {
                    Text(bi("Автовосстановление включено. Отмеченные сайты из правил могут восстановиться при проверке.",
                            "Auto recovery is on. Checked sites in your rules may be restored during checks."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                Text(bi("Обе кнопки действуют только на отмеченные сайты (\(m.selected.count) из \(m.names.count)). Галочки сами по себе маршрут не меняют.", "Both buttons affect checked sites only (\(m.selected.count) of \(m.names.count)). Checking a box does not change routes."))
                    .font(.callout).foregroundStyle(.secondary)
                }
            }
            RouteDiagnostics(m: m)
            if !m.report.candidates.isEmpty {
                Button(bi("Взять под управление временные маршруты (\(m.report.candidates.count))", "Manage temporary routes (\(m.report.candidates.count))")) {
                    m.confirm = true
                }.disabled(m.checking)
                    .alert(bi("Разрешить последующее удаление этих маршрутов?", "Allow removing these routes later?"), isPresented: $m.confirm) {
                        Button(bi("Взять под управление", "Take control")) { m.update(.adopt) }
                        Button(bi("Отмена", "Cancel"), role: .cancel) {}
                    } message: {
                        Text(m.report.candidates.map { "\($0.ip) → \($0.gw)" }.joined(separator: "\n"))
                    }
            }
            HStack(alignment: .bottom, spacing: 16) {
                Text(bi("Сайтов под контролем · \(m.watch.sites.count)    Проверка при смене сети и \(m.frequency.title.lowercased())", "Monitored · \(m.watch.sites.count)    Check on network changes and every \(m.frequency.rawValue) seconds")).font(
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
                        Label(bi("Настройки", "Settings"), systemImage: "gearshape")
                    }.help(bi("Настройки и обратная связь", "Settings and feedback"))
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        m.message = ""
                        m.update()
                    } label: {
                        Label(bi("Проверить", "Check"), systemImage: "arrow.clockwise")
                    }.help(bi("Проверить маршруты", "Check routes")).disabled(m.updating)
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

struct WiFiRoute: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()
    @StateObject private var updates = UpdateChecker(onFailure: { error in
        let code: SupportCode
        if case UpdateFeed.Problem.limited = error { code = .rate } else { code = .feed }
        SupportLog.shared.record(SupportFault(.updateCheck, code, system: SupportSystemError(error)))
    })
    @AppStorage("ui.symbol") private var symbol = "orbit"
    @AppStorage("showCount") private var showCount = false

    var body: some Scene {
        Window("WiFiRoute", id: "main") { Panel(m: model).background(WindowFit()).environmentObject(updates).environmentObject(model).modifier(AppLook()) }
            .defaultSize(WindowFit.preferred)
            .windowResizability(.contentMinSize)
            .commands { GuideCommands(welcome: $model.welcome) }
        Window(bi("Справка WiFiRoute", "WiFiRoute Help"), id: GuideView.windowID) { GuideView().modifier(AppLook()) }
            .defaultSize(width: 860, height: 610)
            .windowResizability(.contentMinSize)
        Window(bi("Журнал ошибок WiFiRoute", "WiFiRoute error log"), id: SupportWindow.windowID) {
            SupportWindow(m: model, log: .shared).modifier(AppLook())
        }
        .defaultSize(width: 800, height: 510)
        .windowResizability(.contentMinSize)
        Settings { RouteSettings(m: model).environmentObject(updates).environmentObject(model).modifier(AppLook()) }
        MenuBarExtra {
            RouteMenu(m: model).environmentObject(updates).environmentObject(model).modifier(AppLook())
        } label: {
            Image(nsImage: OrbitMark.icon(count: showCount ? model.report.exceptions.count : nil,
                                          attention: model.attention, symbol: symbol))
                .accessibilityLabel(model.attention ? bi("WiFiRoute · проверьте маршруты", "WiFiRoute · review routes") : "WiFiRoute")
        }.menuBarExtraStyle(.window)
    }
}
