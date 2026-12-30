import SwiftUI

struct GuideCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Binding var welcome: Bool

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(bi("Справка WiFiRoute", "WiFiRoute Help")) { openWindow(id: GuideView.windowID) }
                .keyboardShortcut("?", modifiers: .command)
            Button(bi("Журнал ошибок и отчёт…", "Error log and report…")) {
                openWindow(id: SupportWindow.windowID)
            }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button(bi("Показать приветствие", "Show welcome screen")) {
                openWindow(id: "main")
                welcome = true
            }
        }
    }
}

struct GuideButton: View {
    @Environment(\.openWindow) private var openWindow
    var beforeOpening: () -> Void = {}

    var body: some View {
        Button {
            beforeOpening()
            openWindow(id: GuideView.windowID)
        } label: {
            Label(bi("Справка WiFiRoute", "WiFiRoute Help"), systemImage: "questionmark.circle").labelStyle(.iconOnly)
        }
        .accessibilityIdentifier("openGuide")
        .help(bi("Справка WiFiRoute", "WiFiRoute Help"))
    }
}

struct WelcomeSheet: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @Binding var presented: Bool
    @State private var wantsGuide = false

    func body(content: Content) -> some View {
        content.sheet(isPresented: $presented, onDismiss: {
            if wantsGuide {
                wantsGuide = false
                openWindow(id: GuideView.windowID)
            }
        }) {
            WelcomeView { guide in
                wantsGuide = guide
                presented = false
            }
            .onAppear { WelcomePolicy.didPresent(in: .standard) }
        }
    }
}

struct WelcomeView: View {
    let finish: (Bool) -> Void

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 84, height: 84).accessibilityHidden(true)
                Text(bi("Добро пожаловать в WiFiRoute", "Welcome to WiFiRoute")).font(.title.bold())
                Text(bi("Открывайте выбранные сайты через Wi-Fi,\nоставляя свой VPN включённым.", "Route selected sites via Wi-Fi\nwhile keeping your VPN connected."))
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 13) {
                step("wifi", bi("Подключитесь к Wi-Fi и включите свой VPN.", "Connect to Wi-Fi and enable your VPN."))
                step("globe", bi("Добавьте ссылку или домен и отметьте нужные сайты.", "Add a URL or domain and select sites."))
                step("checkmark.circle", bi("Нажмите «Применить через Wi-Fi» и проверьте статус.", "Choose Apply via Wi-Fi and check status."))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            Text(bi("Обход действует на все подключения к тому же IP. Если сайт использует поддомены для входа или загрузки данных, добавьте их отдельно.", "A route affects all connections to the same IP. Add sign-in and data subdomains separately."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(bi("Открыть справку", "Open Help")) { finish(true) }
                    .accessibilityIdentifier("welcomeHelp")
                Spacer()
                Button(bi("Начать работу", "Get started")) { finish(false) }
                    .accessibilityIdentifier("welcomeStart")
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }
        .padding(26).frame(width: 492)
        .background(LinearGradient(colors: [.cyan.opacity(0.11), .clear, .indigo.opacity(0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func step(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.blue).font(.title3).frame(width: 22)
                .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GuideView: View {
    static let windowID = "wifiRouteGuide"
    @State private var query = ""
    @State private var selection: GuideTopic? = .start

    var body: some View {
        let results = GuideTopic.matching(query)
        let current = selection.flatMap { results.contains($0) ? $0 : nil } ?? results.first
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(bi("Поиск по справке", "Search help"), text: $query).textFieldStyle(.plain)
                        .accessibilityIdentifier("guideSearch")
                    if !query.isEmpty {
                        Button { selection = current ?? .start; query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel(bi("Очистить поиск", "Clear search"))
                    }
                }
                .padding(8).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 12).padding(.top, 14)
                List(results, selection: Binding(get: { current }, set: { if let value = $0 { selection = value } })) { item in
                    Label(item.heading, systemImage: item.symbol)
                        .padding(.vertical, 5).tag(item)
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden)
                Label(bi("Доступно без интернета", "Available offline"), systemImage: "book.closed")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 16)
            }.frame(width: 215).background(.thinMaterial)
            Divider()
            if let current {
                ScrollView {
                    article(current)
                }.id(current)
            } else {
                ContentUnavailableView {
                    Label(bi("Ничего не найдено", "Nothing found"), systemImage: "magnifyingglass")
                } description: {
                    Text(bi("Попробуйте «DNS», «галочки» или «обновления».", "Try DNS, selection or updates."))
                } actions: {
                    Button(bi("Все разделы", "All topics")) { query = ""; selection = .start }
                }
            }
        }
        .frame(minWidth: 760, minHeight: 490)
    }

    private func article(_ topic: GuideTopic) -> some View {
        VStack(alignment: .leading, spacing: 19) {
            VStack(alignment: .leading, spacing: 5) {
                Text(topic.heading).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(topic.intro).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            GuideIllustration(topic: topic)
            ForEach(Array(topic.instructions.enumerated()), id: \.offset) { index, tip in
                HStack(alignment: .top, spacing: 11) {
                    if topic == .start && index < 3 {
                        Text(String(index + 1)).font(.headline).foregroundStyle(Color.accentColor)
                            .frame(width: 24, height: 24).background(Color.accentColor.opacity(0.12), in: Circle())
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tip.title).font(.headline).accessibilityAddTraits(.isHeader)
                        Text(tip.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    }.textSelection(.enabled)
                }
            }
            if let i = GuideTopic.allCases.firstIndex(of: topic) {
                Divider()
                HStack {
                    if i > 0 {
                        let previous = GuideTopic.allCases[i - 1]
                        Button { open(previous) } label: {
                            Label(previous.heading, systemImage: "chevron.left")
                        }
                    }
                    Spacer()
                    if i + 1 < GuideTopic.allCases.count {
                        let next = GuideTopic.allCases[i + 1]
                        Button { open(next) } label: {
                            HStack { Text(next.heading); Image(systemName: "chevron.right") }
                        }
                    }
                }.buttonStyle(.link)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(26)
    }

    private func open(_ topic: GuideTopic) {
        query = ""
        selection = topic
    }
}

// Native illustrations follow the user's light/dark appearance and display scale.
private struct GuideIllustration: View {
    let topic: GuideTopic

    var body: some View {
        Group {
            switch topic {
            case .start:
                HStack(spacing: 20) {
                    Image(systemName: "laptopcomputer").font(.system(size: 38))
                        .foregroundStyle(.indigo).accessibilityLabel("Mac")
                    VStack(alignment: .leading, spacing: 12) {
                        path("example.org", "wifi", bi("Через Wi-Fi", "Via Wi-Fi"), .green)
                        path(bi("Другие IP", "Other IPs"), "lock.shield.fill", bi("Через VPN","Via VPN"), .blue)
                    }
                }
            case .addresses:
                VStack(spacing: 12) {
                    path("example.org/profile", "globe", "example.org", .blue)
                    path(bi("Вход на сайт", "Sign in"), "person.crop.circle", "login.example.org", .indigo)
                }
            case .selection:
                GuidePractice()
            case .indicators:
                VStack(alignment: .leading, spacing: 10) {
                    path("example.org", "checkmark.circle.fill", bi("Wi-Fi — обход работает", "Wi-Fi — bypass active"), .green)
                    path("login.example.org", "circle", "VPN", .blue)
                    path("api.example.org", "exclamationmark.triangle.fill", bi("Изменился IP сайта", "Site IP changed"), .orange)
                }
            case .monitoring:
                path(bi("Изменился IP сайта", "Site IP changed"), "arrow.clockwise.circle.fill", bi("Восстановить (1)", "Restore (1)"), .orange)
            case .problems:
                path(bi("Проверить маршруты", "Check routes"), "list.bullet.rectangle", bi("Сведения о маршрутах", "Route details"), .blue)
            case .updates:
                path(bi("Проверить сейчас", "Check now"), "arrow.down.circle.fill", bi("Обновиться до …", "Update to …"), .blue)
            case .contact:
                HStack(spacing: 12) {
                    Image(systemName: "envelope.fill").foregroundStyle(.blue).font(.title)
                    Text(Feedback.address).font(.title3.weight(.medium)).textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity).padding(18)
        .background(LinearGradient(colors: [.cyan.opacity(0.11), .indigo.opacity(0.10)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16))
    }

    private func path(_ from: String, _ symbol: String, _ to: String, _ tint: Color) -> some View {
        HStack(spacing: 10) {
            Text(from).fontWeight(.medium)
            Spacer(minLength: 4)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
            Label { Text(to).fontWeight(.medium) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
        }.accessibilityElement(children: .combine)
    }
}

private struct GuidePractice: View {
    @State private var demo = GuideDemo()

    var body: some View {
        VStack(spacing: 12) {
            ForEach(demo.names, id: \.self) { name in
                HStack {
                    Toggle(name, isOn: Binding(
                        get: { demo.selected.contains(name) },
                        set: { if $0 { demo.selected.insert(name) } else { demo.selected.remove(name) } }
                    )).toggleStyle(.checkbox)
                    Spacer()
                    let active = demo.active.contains(name)
                    Label(active ? "Wi-Fi" : "VPN", systemImage: active ? "wifi" : "lock.shield")
                        .foregroundStyle(active ? Color.green : Color.blue)
                }
            }
            Divider()
            HStack {
                Button(bi("Вернуть обычный маршрут", "Restore normal route")) { demo.apply(false) }
                    .disabled(demo.active.isDisjoint(with: demo.selected))
                Button(bi("Применить через Wi-Fi", "Apply via Wi-Fi")) { demo.apply(true) }
                    .disabled(demo.selected.isSubset(of: demo.active))
                Spacer(minLength: 0)
                Button { demo = GuideDemo() } label: { Image(systemName: "arrow.counterclockwise") }
                    .help(bi("Сбросить учебный пример", "Reset exercise")).accessibilityLabel(bi("Сбросить учебный пример", "Reset exercise"))
            }
        }
    }
}
