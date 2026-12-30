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
        if changes.contains(where: { $0.kind == .bypass }) { reasons.append(bi("Проверьте обход", "Check bypass")) }
        if changes.contains(where: { $0.kind == .address }) { reasons.append(bi("Изменился IP сайта", "Site IP changed")) }
        if changes.contains(where: { $0.kind == .gateway }) { reasons.append(bi("Изменился шлюз Wi-Fi", "Wi-Fi gateway changed")) }
        content.body = reasons.joined(separator: " · ")
        let request = UNNotificationRequest(identifier: "WiFiRoute.change", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                prefs.set(error.localizedDescription, forKey: "notify.error")
                let detail = SupportSystemError(error)
                Task { @MainActor in SupportLog.shared.record(SupportFault(.notifications, .notices, system: detail)) }
            }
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
        Section(bi("Запуск", "Startup")) {
            Toggle(bi("Запускать при входе в macOS", "Launch at login"), isOn: Binding(get: {
                status == .enabled || status == .requiresApproval
            }, set: { on in
                do {
                    if on { try SMAppService.mainApp.register() }
                    else { try SMAppService.mainApp.unregister() }
                    loginError = ""
                } catch {
                    SupportLog.shared.record(SupportFault(.startup, .login, system: SupportSystemError(error)))
                    loginError = error.localizedDescription
                }
                status = SMAppService.mainApp.status
            }))
            if status == .requiresApproval {
                Button(bi("Разрешить в настройках macOS", "Allow in System Settings")) { SMAppService.openSystemSettingsLoginItems() }
            }
            if !loginError.isEmpty { Text(loginError).foregroundStyle(.orange) }
            Toggle(bi("При запуске оставить только строку меню", "Start in menu bar only"), isOn: $hidden)
            Text(bi("Чтобы открыть окно, выберите «Открыть WiFiRoute» в строке меню.", "Choose Open WiFiRoute in the menu bar to show the window."))
                .font(.callout).foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
        Section(bi("Уведомления", "Notifications")) {
            Toggle(bi("Показывать уведомления macOS", "Enable macOS notifications"), isOn: Binding(get: { enabled }, set: { on in
                error = ""
                guard on else { enabled = false; return }
                requesting = true
                Task { @MainActor in
                    defer { requesting = false }
                    do {
                        enabled = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                        if !enabled {
                            SupportLog.shared.record(SupportFault(.notifications, .denied))
                            error = bi("Разрешите уведомления WiFiRoute в настройках macOS.", "Allow WiFiRoute notifications in System Settings.")
                        }
                    } catch {
                        SupportLog.shared.record(SupportFault(.notifications, .notices, system: SupportSystemError(error)))
                        self.error = error.localizedDescription
                    }
                }
            })).disabled(requesting)
            if enabled {
                Toggle(bi("Нарушение обхода", "Bypass issues"), isOn: $loss)
                Toggle(bi("Смена IP сайта", "Site IP changes"), isOn: $ip)
                Toggle(bi("Смена шлюза Wi-Fi", "Wi-Fi gateway changes"), isOn: $gateway)
                Text(bi("Без доменов и IP на экране блокировки. Не чаще раза в минуту для каждого типа.", "No site names or IPs shown. Once per minute per category."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }
    }
}
