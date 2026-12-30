import SwiftUI

struct AppearanceOptions: View {
    @AppStorage("ui.language") private var language = "ru"
    @AppStorage("ui.theme") private var theme = "system"
    @AppStorage("ui.compact") private var compact = false
    @AppStorage("ui.showNetwork") private var network = true
    @AppStorage("ui.showTraffic") private var traffic = true
    @AppStorage("ui.showCount") private var count = true
    @AppStorage("ui.symbol") private var symbol = "orbit"

    var body: some View {
        Section(bi("Оформление","Appearance")) {
            Picker("Язык / Language", selection: $language) {
                Text("Русский").tag("ru")
                Text("English").tag("en")
            }
            Picker(bi("Тема","Theme"), selection: $theme) {
                Text(bi("Системная","System")).tag("system")
                Text(bi("Светлая","Light")).tag("light")
                Text(bi("Тёмная","Dark")).tag("dark")
            }
            Toggle(bi("Компактный режим","Compact view"), isOn: $compact)
            Toggle(bi("Адреса шлюзов","Gateway addresses"), isOn: $network)
            Toggle(bi("Трафик IPv4","IPv4 traffic"), isOn: $traffic)
            Toggle(bi("Счётчик исключений","Exception count"), isOn: $count)
            Picker(bi("Значок в строке меню","Menu bar icon"), selection: $symbol) {
                Text("WiFiRoute").tag("orbit")
                Label("Wi-Fi", systemImage: "wifi").tag("wifi")
                Label(bi("Щит","Shield"), systemImage: "lock.shield").tag("lock.shield")
            }
        }
    }
}

struct AppLook: ViewModifier {
    @AppStorage("ui.theme") var theme = "system"
    @AppStorage("ui.language") var language = "ru"
    func body(content: Content) -> some View {
        content.id(language)
            .environment(\.locale, Locale(identifier: language))
            .preferredColorScheme(theme == "dark" ? .dark : theme == "light" ? .light : nil)
    }
}
