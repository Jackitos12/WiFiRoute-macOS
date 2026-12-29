import SwiftUI

// Monochrome Wi-Fi arcs and the curved arrow from the Orbit icon.
@MainActor enum OrbitMark {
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

struct RouteMenu: View {
    @ObservedObject var m: Model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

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
                    Text("WiFiRoute").font(.headline)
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
            LabeledContent("VPN", value: m.report.summary.vpn)
            LabeledContent(
                "Через Wi-Fi из выбранных", value: "\(status.activeCount) из \(status.selectedCount)")
            if !m.message.isEmpty {
                Text(m.message).lineLimit(3).foregroundStyle(.red).font(.caption)
            } else if status.state == .review {
                Text("Откройте WiFiRoute, чтобы проверить адреса и шлюз.").font(.caption)
            } else if status.state == .empty {
                Text("Добавьте или отметьте сайты в главном окне.").font(.caption)
            } else if status.state == .external || m.report.external {
                Text("Внешние маршруты останутся включёнными.").font(.caption)
            }
            if status.canEnable && !m.report.plan.removals.isEmpty {
                Text(m.report.plan.summary).font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                Button {
                    m.update(.enable)
                } label: {
                    Label(
                        status.canEnable && status.canDisable ? "Применить выбор" : "Включить обход",
                        systemImage: "wifi"
                    ).frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).disabled(!m.canEnable)
                Button {
                    m.update(.off)
                } label: {
                    Label("Выключить обход", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).disabled(!m.canDisable)
            }.controlSize(.large)
            Divider()
            HStack {
                Button("Открыть WiFiRoute") {
                    dismiss()
                    NSApp.activate()
                    openWindow(id: "main")
                }
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }
                    .help("Завершить WiFiRoute без снятия маршрутов").disabled(m.busy)
            }.buttonStyle(.link)
        }
        .padding(16).frame(width: 310)
    }
}
