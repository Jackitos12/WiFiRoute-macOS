import SwiftUI
import CoreLocation
import ServiceManagement

@MainActor final class NetworkNameAccess: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let location = CLLocationManager()
    @Published var current: String?
    override init() { super.init(); location.delegate = self }
    func request() {
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        refresh()
    }
    func refresh() { current = RecoveryService.ssid }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in self?.refresh() }
    }
}

struct RecoverySettings: View {
    @ObservedObject var m: Model
    @StateObject private var network = NetworkNameAccess()
    @State private var status = RecoveryService.service.status
    @State private var error = ""
    @State private var confirm = false
    @State private var editing = false
    @State private var target = ""
    @State private var sites = Set<String>()
    @State private var working = false

    private func configure(_ name: String) {
        target = name
        sites = (name.isEmpty ? m.recovery.allNetworks : m.recovery.networks[name] ?? [])
            .intersection(m.watch.sites.keys)
        editing = true
    }

    private func refresh() {
        network.refresh()
        status = RecoveryService.service.status
    }

    private func changeRegistration(_ on: Bool) {
        error = ""
        working = true
        Task { @MainActor in
            defer { working = false; refresh() }
            do {
                if on { try RecoveryService.service.register() }
                else {
                    m.recovery.enabled = false
                    try await RecoveryService.service.unregister()
                }
            } catch {
                SupportLog.shared.record(SupportFault(.helper, .registration, system: SupportSystemError(error)))
                self.error = error.localizedDescription
            }
        }
    }

    var body: some View {
        Section(bi("Автовосстановление", "Auto recovery")) {
            Text(bi("Только отмеченные управляемые сайты из правил. Помощник повторно проверяет DNS и шлюз. Для сетей с одинаковым именем действует одно правило. Смена правила не снимает действующие маршруты.",
                    "Only checked, managed sites in your rules. The helper rechecks DNS and gateways. Rules allow recovery without removing other routes on network changes."))
                .font(.callout).foregroundStyle(.secondary)
            Text(bi("Экспериментальная функция. Если macOS не разрешит службу, доступно ручное восстановление.","Experimental. Manual recovery remains available if macOS blocks the service."))
                .font(.callout).foregroundStyle(.orange)
            if status == .enabled || status == .requiresApproval {
                if status == .requiresApproval {
                    Button(bi("Разрешить помощник в macOS","Approve helper in macOS")) { SMAppService.openSystemSettingsLoginItems() }
                }
                Button(bi("Отключить системный помощник","Disable system helper")) { changeRegistration(false) }
            } else {
                Button(bi("Настроить системный помощник…","Set up system helper…")) { confirm = true }
                    .alert(bi("Разрешить регистрацию помощника?","Register the helper?"), isPresented: $confirm) {
                        Button(bi("Продолжить","Continue")) { changeRegistration(true) }
                        Button(bi("Отмена","Cancel"), role: .cancel) {}
                    } message: {
                        Text(bi("macOS запросит разрешение на фоновую службу с правами администратора. Она работает по запросу этой сборки. Для восстановления без повторного ввода пароля отдельно сохраните правило и включите переключатель.",
                                "macOS must approve a privileged background service. It acts on requests from this build. Save a rule and enable recovery separately."))
                    }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            Button(bi("Правило по умолчанию","Default rule") + " · \(m.recovery.allNetworks.count)") { configure("") }
            if let ssid = network.current {
                Button(bi("Настроить для сети ","Configure network ") + ssid) { configure(ssid) }
            } else {
                Button(bi("Запросить доступ к имени Wi-Fi","Request Wi-Fi name access")) { network.request() }
                Text(bi("Если macOS скрывает имя сети, правила отдельных сетей не применяются. Когда они есть, автоматическое восстановление без имени отключено.",
                        "When per-network rules exist, recovery stops if macOS hides the Wi-Fi name."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(m.recovery.networks.keys.sorted(), id: \.self) { name in
                HStack {
                    Button(name + " · \(m.recovery.networks[name]?.count ?? 0)") { configure(name) }
                    Spacer()
                    Button(bi("Убрать правило","Remove rule")) {
                        m.recovery.enabled = false
                        m.recovery.networks[name] = nil
                    }
                }
            }
            Toggle(bi("Восстанавливать автоматически","Restore automatically"), isOn: Binding(
                get: { m.recovery.enabled },
                set: { enabled in
                    m.recovery.enabled = enabled
                    m.lastRecovery = .distantPast
                    m.refresh()
                }))
                .disabled(!m.recovery.enabled && (status != .enabled ||
                    (m.recovery.allNetworks.isEmpty && m.recovery.networks.values.allSatisfy(\.isEmpty))))
            if m.recovery.enabled && status != .enabled {
                Text(bi("Нет разрешения. Доступно ручное восстановление.","Not authorized. Use manual recovery.")).foregroundStyle(.orange)
            }
            Text(bi("Для восстановления после перезагрузки включите также запуск при входе. Если служба недоступна, используйте «Восстановить».",
                    "Enable launch at login for recovery after restart. Use Restore if the service is unavailable."))
                .font(.callout).foregroundStyle(.secondary)
        }
        .disabled(working || m.busy || m.prompting)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onChange(of: m.checkedAt) { _, _ in if !editing { refresh() } }
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 12) {
                Text(target.isEmpty ? bi("Для сетей без отдельного правила","Networks without a specific rule") : target).font(.title2.bold())
                Text(bi("Индивидуальное правило заменяет общее. Пустое запрещает восстановление в этой сети. При смене IP обход может затронуть другие сайты на новом IP. После сохранения включите автовосстановление.",
                        "A network rule replaces the default. An empty rule blocks recovery here. A new IP may be shared. Enable recovery after saving."))
                List(m.watch.sites.keys.sorted(), id: \.self) { name in
                    Toggle(name, isOn: Binding(get: { sites.contains(name) }, set: { on in
                        if on { sites.insert(name) } else { sites.remove(name) }
                    }))
                }.overlay {
                    if m.watch.sites.isEmpty { Text(bi("Сначала примените обход к нужным сайтам.","Apply bypass to your sites first.")) }
                }
                HStack {
                    Button(bi("Отмена","Cancel")) { editing = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(bi("Сохранить","Save")) {
                        m.recovery.enabled = false
                        let keep = sites.intersection(m.watch.sites.keys)
                        if target.isEmpty { m.recovery.allNetworks = keep }
                        else { m.recovery.networks[target] = keep }
                        editing = false
                    }.disabled(m.busy)
                }
            }.padding(20).frame(width: 480,height: 400)
        }
    }
}

struct PauseControl: View {
    @ObservedObject var m: Model
    @State private var duration = 0

    var body: some View {
        if let until = m.recovery.pauseUntil, until > Date() {
            Button(bi("Пауза до ","Paused until ") + until.formatted(date:.omitted,time:.shortened)) {
                m.recovery.pauseUntil = nil
                m.recovery.paused = []
                m.lastRecovery = .distantPast
                m.refresh()
            }.help(bi("Завершить паузу и проверить маршруты","End pause and recheck routes"))
            .disabled(m.updating || m.prompting)
        } else {
            Menu {
                ForEach([15,30,60], id: \.self) { minutes in
                    Button("\(minutes)" + bi(" минут"," minutes")) { duration = minutes }
                }
            } label: { Label(bi("Пауза","Pause"), systemImage:"pause.circle") }
            .fixedSize().disabled(!m.canPause)
            .help(bi("Временно снять управляемый обход отмеченных сайтов","Temporarily remove managed routes for checked sites"))
            .alert(bi("Приостановить обход?","Pause bypass?"), isPresented: Binding(
                get: { duration != 0 }, set: { if !$0 { duration = 0 } }
            ), presenting: duration) { value in
                Button(bi("Приостановить","Pause")) { if m.canPause { m.update(.pause(value)) } }
                Button(bi("Отмена","Cancel"),role:.cancel) {}
            } message: { value in
                Text(m.pauseNames.sorted().joined(separator: ", ") + "\n" +
                     bi("На \(value) мин. Автовозврат только у отмеченных сайтов с правилом и разрешённым помощником. Для остальных нажмите «Восстановить» после паузы.",
                        "For \(value) min. Only checked sites with rules and an approved helper can return automatically. Restore the rest manually."))
            }
        }
    }
}
