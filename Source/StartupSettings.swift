import AppKit
import ServiceManagement
import UserNotifications
import SwiftUI

@MainActor final class AlertDelivery {
    private var filter = NoticeFilter()
    func notify(_ events: [NetworkEvent]) {
        guard prefs.bool(forKey: "notify.enabled") else { return }
        var kinds = Set<NetworkEvent.Kind>()
        if prefs.object(forKey: "notify.loss") as? Bool ?? true { kinds.insert(.bypass) }
        if prefs.object(forKey: "notify.ip") as? Bool ?? true { kinds.insert(.address) }
        if prefs.object(forKey: "notify.gateway") as? Bool ?? true { kinds.insert(.gateway) }
        let changes = filter.allowed(events, kinds: kinds, now: Date())
        guard !changes.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = "WiFiRoute"
        var reasons = [String]()
        if changes.contains(where: { $0.kind == .bypass }) { reasons.append("Проверьте обход") }
        if changes.contains(where: { $0.kind == .address }) { reasons.append("Изменился IP сайта") }
        if changes.contains(where: { $0.kind == .gateway }) { reasons.append("Изменился шлюз Wi-Fi") }
        content.body = reasons.joined(separator: " · ")
        let request = UNNotificationRequest(identifier: "WiFiRoute.change", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { prefs.set(error.localizedDescription, forKey: "notify.error") }
        }
    }
}

struct StartupSettings: View {
    @State private var status = SMAppService.mainApp.status
    @State private var loginError = ""
    @State private var requesting = false
    @AppStorage("startHidden") private var hidden = false
    @AppStorage("notify.enabled") private var enabled = false
    @AppStorage("notify.loss") private var loss = true
    @AppStorage("notify.ip") private var ip = true
    @AppStorage("notify.gateway") private var gateway = true
    @AppStorage("notify.error") private var error = ""

    var body: some View {
        Section("Запуск") {
            Toggle("Запускать при входе в macOS", isOn: Binding(get: {
                status == .enabled || status == .requiresApproval
            }, set: { on in
                do {
                    if on { try SMAppService.mainApp.register() }
                    else { try SMAppService.mainApp.unregister() }
                    loginError = ""
                } catch { loginError = error.localizedDescription }
                status = SMAppService.mainApp.status
            }))
            if status == .requiresApproval {
                Button("Разрешить в настройках macOS") { SMAppService.openSystemSettingsLoginItems() }
            }
            if !loginError.isEmpty { Text(loginError).foregroundStyle(.orange) }
            Toggle("При запуске оставить только строку меню", isOn: $hidden)
            Text("Чтобы открыть окно, выберите «Открыть WiFiRoute» в строке меню.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
        Section("Уведомления") {
            Toggle("Показывать уведомления macOS", isOn: Binding(get: { enabled }, set: { on in
                error = ""
                guard on else { enabled = false; return }
                requesting = true
                Task { @MainActor in
                    defer { requesting = false }
                    do {
                        enabled = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                        if !enabled { error = "Разрешите уведомления WiFiRoute в настройках macOS." }
                    } catch { self.error = error.localizedDescription }
                }
            })).disabled(requesting)
            if enabled {
                Toggle("Нарушение обхода", isOn: $loss)
                Toggle("Смена IP сайта", isOn: $ip)
                Toggle("Смена шлюза Wi-Fi", isOn: $gateway)
                Text("Без доменов и IP на экране блокировки. Не чаще раза в минуту для каждого типа.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }
    }
}
