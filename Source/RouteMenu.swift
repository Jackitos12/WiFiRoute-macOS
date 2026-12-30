import SwiftUI

// Monochrome Wi-Fi arcs and the curved arrow from the Orbit icon.
@MainActor enum OrbitMark {
    static func icon(count: Int?, attention: Bool, symbol: String) -> NSImage {
        let image = symbol == "orbit" ? Self.image : (NSImage(systemSymbolName: symbol, accessibilityDescription: "WiFiRoute") ?? Self.image)
        guard attention || count != nil else { return image }
        let label = NSAttributedString(
            string: (count.map(String.init) ?? "") + (attention ? "!" : ""),
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.black,
            ])
        let size = NSSize(width: 26 + ceil(label.size().width), height: 18)
        let mark = image
        let result = NSImage(size: size, flipped: false) { _ in
            mark.draw(in: NSRect(x: 0, y: 0, width: 23, height: 18))
            label.draw(at: NSPoint(x: 26, y: floor((18 - label.size().height) / 2)))
            return true
        }
        result.isTemplate = true
        result.accessibilityDescription = "WiFiRoute · " + label.string
        return result
    }

    static let image: NSImage = {
        let icon = NSImage(size: NSSize(width: 23, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let shape = NSBezierPath()
            shape.lineWidth = 1.9
            shape.lineCapStyle = .round
            shape.lineJoinStyle = .round
            shape.move(to: NSPoint(x: 1.5, y: 5))
            shape.curve(
                to: NSPoint(x: 17.5, y: 5),
                controlPoint1: NSPoint(x: 6, y: 0.7), controlPoint2: NSPoint(x: 13, y: 0.7))
            shape.move(to: NSPoint(x: 4.5, y: 8.3))
            shape.curve(
                to: NSPoint(x: 14.5, y: 8.3),
                controlPoint1: NSPoint(x: 7.2, y: 5.7), controlPoint2: NSPoint(x: 11.8, y: 5.7))
            shape.move(to: NSPoint(x: 2, y: 15.4))
            shape.curve(
                to: NSPoint(x: 21, y: 7.5),
                controlPoint1: NSPoint(x: 10, y: 16.8), controlPoint2: NSPoint(x: 17.5, y: 13.7))
            shape.line(to: NSPoint(x: 16.8, y: 8.7))
            shape.move(to: NSPoint(x: 21, y: 7.5))
            shape.line(to: NSPoint(x: 21, y: 11.8))
            shape.stroke()
            NSBezierPath(ovalIn: NSRect(x: 7.7, y: 9.7, width: 3.6, height: 3.6)).fill()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "WiFiRoute"
        return icon
    }()
}

struct UpdateOffer: View {
    @EnvironmentObject private var updates: UpdateChecker
    @EnvironmentObject private var model: Model

    var body: some View {
        if let phase = model.installPhase {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(phase).font(.callout)
            }.fixedSize()
        } else if let version = updates.available {
            Button {
                guard !updates.checking, updates.available == version else { return }
                model.installUpdate(version)
            } label: {
                Label(bi("Обновиться до ", "Update to ") + version.text, systemImage: "arrow.up.circle.fill")
            }
            .disabled(updates.checking || model.updating || model.prompting)
            .buttonStyle(.link).font(.callout.weight(.semibold)).fixedSize()
            .help(bi("Скачать обновление, проверить подпись, заменить WiFiRoute и перезапустить приложение", "Download and verify before restarting WiFiRoute"))
        }
    }
}

struct UpdateControls: View {
    @EnvironmentObject private var model: Model
    @EnvironmentObject private var updates: UpdateChecker
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if updates.available != nil {
                    UpdateOffer()
                }
                if updates.available == nil || updates.checking || updates.error != nil {
                    Text(displayText(updates.status))
                        .foregroundStyle(updates.error == nil ? Color.primary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let date = updates.checkedAt {
                    Text(bi("Проверено ", "Checked ") + date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(bi("Проверить сейчас", "Check now")) { updates.check() }
                .buttonStyle(.bordered).disabled(updates.checking || model.installPhase != nil).fixedSize()
        }
    }
}

struct RouteMenu: View {
    @ObservedObject var m: Model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    private var tint: Color {
        switch m.bypass.state {
        case .active: return .green
        case .partial, .review: return .orange
        case .external: return .blue
        default: return .secondary
        }
    }

    var body: some View {
        let status = m.bypass
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("WiFiRoute").font(.headline)
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                            Text(version)
                                .font(.caption.weight(.medium)).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.primary.opacity(0.08), in: Capsule())
                                .accessibilityLabel(bi("Установленная версия ", "Installed version ") + version)
                        }
                    }
                    HStack(spacing: 6) {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(m.busy ? bi("Обновление…", "Updating…") : displayText(status.title)).font(.callout)
                    }
                }
                Spacer()
                if m.updating {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        m.message = ""
                        m.update()
                    } label: {
                        Label(bi("Проверить маршруты", "Check routes"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }.buttonStyle(.borderless).help(bi("Проверить маршруты", "Check routes"))
                }
            }
            Divider()
            HStack {
                Text("VPN")
                Spacer()
                Text(displayText(m.report.summary.vpn)).foregroundStyle(.secondary)
            }
            HStack {
                Text(bi("Выбранные через Wi-Fi", "Selected via Wi-Fi"))
                Spacer()
                Text(bi("\(status.activeCount) из \(status.selectedCount)", "\(status.activeCount) of \(status.selectedCount)")).foregroundStyle(.secondary)
            }
            if !m.review.issues.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(bi("Сайтов с проблемами · \(m.review.issues.count)", "Sites with issues · \(m.review.issues.count)"), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                    Text(m.review.issues.keys.sorted().joined(separator: ", "))
                        .font(.caption).lineLimit(2).truncationMode(.middle)
                    if m.review.issues.count == 1, let reason = m.review.issues.values.first {
                        Text(displayText(reason)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let plan = m.review.restore {
                        Text(bi("В главном окне можно восстановить обход (\(plan.sites.count)).", "Open the main window to restore routes (\(plan.sites.count))."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !m.message.isEmpty {
                Text(m.message).lineLimit(3).foregroundStyle(.red).font(.caption)
            } else if let warning = m.report.sharedWarning {
                Text(displayText(warning)).font(.caption).foregroundStyle(.orange)
            } else if status.state == .review && m.review.issues.isEmpty {
                Text(bi("Откройте WiFiRoute, чтобы проверить адреса и шлюз.", "Open WiFiRoute to review addresses and gateways.")).font(.caption)
            } else if status.state == .empty {
                Text(bi("Добавьте или отметьте сайты в главном окне.", "Add or select sites in the main window.")).font(.caption)
            } else if status.state == .external || m.report.external {
                Text(bi("Внешние маршруты останутся включёнными.", "External routes will remain active.")).font(.caption)
            }
            if status.selectedCount > 0 {
                Text(bi("Обе команды действуют только на отмеченные сайты.", "Both actions apply only to checked sites.")).font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                Button {
                    m.update(.enable)
                } label: {
                    Label(bi("Включить обход", "Enable bypass"), systemImage: "wifi").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).disabled(!m.canEnable)
                Button {
                    m.update(.off)
                } label: {
                    Label(bi("Выключить обход", "Disable bypass"), systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).disabled(!m.canDisable)
            }.controlSize(.large)
            UpdateOffer()
            Divider()
            HStack {
                Button(bi("Открыть WiFiRoute", "Open WiFiRoute")) {
                    dismiss()
                    NSApp.activate()
                    NSApp.setActivationPolicy(.regular)
                    NSApp.unhide(nil)
                    openWindow(id: "main")
                }
                Spacer()
                GuideButton {
                    dismiss()
                    NSApp.activate()
                }
                Button {
                    dismiss()
                    NSApp.activate()
                    openSettings()
                } label: {
                    Label(bi("Настройки", "Settings"), systemImage: "gearshape").labelStyle(.iconOnly)
                }.help(bi("Настройки и обратная связь", "Settings and feedback"))
                Button(bi("Выйти", "Quit")) { NSApp.terminate(nil) }
                    .help(bi("Завершить WiFiRoute без снятия маршрутов", "Quit without removing routes")).disabled(m.busy || m.installPhase != nil)
            }.buttonStyle(.link)
        }
        .padding(16).frame(width: 310)
    }
}

struct RouteSettings: View {
    @EnvironmentObject private var updates: UpdateChecker
    @ObservedObject var m: Model
    @AppStorage("showCount") private var showCount = false
    private let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    var body: some View {
        Form {
            AppearanceOptions()
            RecoverySettings(m: m)
            StartupSettings()
            SiteHealthSettings(monitor: m.health) { m.refresh() }
            Section(bi("Журнал ошибок", "Error log")) {
                SupportLink()
                Text(bi("Для поддержки. Хранится отдельно от журнала событий, без имён сайтов и IP.",
                        "For support. Stored separately from events, without site names or IPs."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            EventSettings(m: m)
            BackupSettings(m: m)
            Section(bi("Проверка маршрутов", "Route checks")) {
                Picker(bi("Проверять", "Check"), selection: $m.frequency) {
                    ForEach(CheckFrequency.allCases, id: \.self) { interval in
                        Text(displayText(interval.title)).tag(interval)
                    }
                }
                Text(bi("После запуска, смены сети и выхода из сна WiFiRoute проверяет обход. Знак «!» в строке меню означает, что нужно проверить маршруты. Без активного правила восстановление нужно подтвердить вручную.", "WiFiRoute checks routes on launch, wake and network changes. A ! in the menu bar means a route needs attention."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section(bi("Строка меню", "Menu bar")) {
                Toggle(bi("Число активных исключений рядом со значком", "Show active exception count"), isOn: $showCount)
                    .toggleStyle(.switch)
            }
            Section(bi("Обновления WiFiRoute · ", "WiFiRoute updates · ") + version) {
                Toggle(bi("Проверять обновления на GitHub раз в сутки", "Check GitHub daily"), isOn: $updates.automatic)
                    .toggleStyle(.switch)
                UpdateControls()
                Text(bi("Кнопка «Обновиться» скачает проверенный выпуск и перезапустит WiFiRoute. Список сайтов и маршруты не передаются.", "Update downloads a verified release and restarts WiFiRoute. Sites and routes stay on this Mac."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section(bi("Обратная связь", "Feedback")) {
                LabeledContent(bi("Электронная почта", "Email")) {
                    Text(Feedback.address).textSelection(.enabled)
                    Button {
                        let board = NSPasteboard.general
                        board.clearContents()
                        board.setString(Feedback.address, forType: .string)
                    } label: {
                        Label(bi("Скопировать адрес", "Copy address"), systemImage: "doc.on.doc").labelStyle(.iconOnly)
                    }.buttonStyle(.borderless).help(bi("Скопировать адрес", "Copy address"))
                }
                SupportLink()
                ForEach(Feedback.allCases, id: \.self) { option in
                    if let url = option.draft(version: version) {
                        Link(destination: url) {
                            Label(displayText(option.rawValue), systemImage: option == .issue ? "ladybug" : "lightbulb")
                        }
                    }
                }
                Text(
                    bi("Откроется черновик письма с версией WiFiRoute в теме. Сайты и IP-адреса не прикладываются.", "Opens a draft with the current version. Sites and IPs are not included.")
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 510, height: 660)
        .navigationTitle(bi("Настройки WiFiRoute", "WiFiRoute Settings"))
    }
}
