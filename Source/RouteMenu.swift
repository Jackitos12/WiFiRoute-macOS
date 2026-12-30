import SwiftUI

// Monochrome Wi-Fi arcs and the curved arrow from the Orbit icon.
@MainActor enum OrbitMark {
    static func icon(count: Int?, attention: Bool) -> NSImage {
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
            mark.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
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
                Label("Обновиться до " + version.text, systemImage: "arrow.up.circle.fill")
            }
            .disabled(updates.checking || model.updating || model.prompting)
            .buttonStyle(.link).font(.callout.weight(.semibold)).fixedSize()
            .help("Скачать обновление, проверить подпись, заменить WiFiRoute и перезапустить приложение")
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
                    Text(updates.status)
                        .foregroundStyle(updates.error == nil ? Color.primary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let date = updates.checkedAt {
                    Text("Проверено " + date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button("Проверить сейчас") { updates.check() }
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
                                .accessibilityLabel("Установленная версия " + version)
                        }
                    }
                    HStack(spacing: 6) {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(m.busy ? "Обновление…" : status.title).font(.callout)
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
                        Label("Проверить маршруты", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }.buttonStyle(.borderless).help("Проверить маршруты")
                }
            }
            Divider()
            HStack {
                Text("VPN")
                Spacer()
                Text(m.report.summary.vpn).foregroundStyle(.secondary)
            }
            HStack {
                Text("Выбранные через Wi-Fi")
                Spacer()
                Text("\(status.activeCount) из \(status.selectedCount)").foregroundStyle(.secondary)
            }
            if !m.review.issues.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Сайтов с проблемами · \(m.review.issues.count)", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                    Text(m.review.issues.keys.sorted().joined(separator: ", "))
                        .font(.caption).lineLimit(2).truncationMode(.middle)
                    if m.review.issues.count == 1, let reason = m.review.issues.values.first {
                        Text(reason).font(.caption).foregroundStyle(.secondary)
                    }
                    if let plan = m.review.restore {
                        Text("В главном окне можно восстановить обход (\(plan.sites.count)).")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !m.message.isEmpty {
                Text(m.message).lineLimit(3).foregroundStyle(.red).font(.caption)
            } else if let warning = m.report.sharedWarning {
                Text(warning).font(.caption).foregroundStyle(.orange)
            } else if status.state == .review && m.review.issues.isEmpty {
                Text("Откройте WiFiRoute, чтобы проверить адреса и шлюз.").font(.caption)
            } else if status.state == .empty {
                Text("Добавьте или отметьте сайты в главном окне.").font(.caption)
            } else if status.state == .external || m.report.external {
                Text("Внешние маршруты останутся включёнными.").font(.caption)
            }
            if status.selectedCount > 0 {
                Text("Обе команды действуют только на отмеченные сайты.").font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                Button {
                    m.update(.enable)
                } label: {
                    Label("Включить обход", systemImage: "wifi").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).disabled(!m.canEnable)
                Button {
                    m.update(.off)
                } label: {
                    Label("Выключить обход", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).disabled(!m.canDisable)
            }.controlSize(.large)
            UpdateOffer()
            Divider()
            HStack {
                Button("Открыть WiFiRoute") {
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
                    Label("Настройки", systemImage: "gearshape").labelStyle(.iconOnly)
                }.help("Настройки и обратная связь")
                Button("Выйти") { NSApp.terminate(nil) }
                    .help("Завершить WiFiRoute без снятия маршрутов").disabled(m.busy || m.installPhase != nil)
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
            StartupSettings()
            EventSettings(m: m)
            BackupSettings(m: m)
            Section("Проверка маршрутов") {
                Picker("Проверять", selection: $m.frequency) {
                    ForEach(CheckFrequency.allCases, id: \.self) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                Text("После запуска, смены сети и выхода из сна WiFiRoute проверяет обход. Знак «!» в строке меню означает, что нужно проверить маршруты. Изменения требуют вашего подтверждения.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Строка меню") {
                Toggle("Число активных исключений рядом со значком", isOn: $showCount)
                    .toggleStyle(.switch)
            }
            Section("Обновления WiFiRoute · " + version) {
                Toggle("Проверять обновления на GitHub раз в сутки", isOn: $updates.automatic)
                    .toggleStyle(.switch)
                UpdateControls()
                Text("Кнопка «Обновиться» скачает проверенный выпуск и перезапустит WiFiRoute. Список сайтов и маршруты не передаются.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Обратная связь") {
                LabeledContent("Электронная почта") {
                    Text(Feedback.address).textSelection(.enabled)
                    Button {
                        let board = NSPasteboard.general
                        board.clearContents()
                        board.setString(Feedback.address, forType: .string)
                    } label: {
                        Label("Скопировать адрес", systemImage: "doc.on.doc").labelStyle(.iconOnly)
                    }.buttonStyle(.borderless).help("Скопировать адрес")
                }
                ForEach(Feedback.allCases, id: \.self) { option in
                    if let url = option.draft(version: version) {
                        Link(destination: url) {
                            Label(option.rawValue, systemImage: option == .issue ? "ladybug" : "lightbulb")
                        }
                    }
                }
                Text(
                    "Откроется черновик письма с версией WiFiRoute в теме. Сайты и IP-адреса не прикладываются."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 510, height: 660)
        .navigationTitle("Настройки WiFiRoute")
    }
}
