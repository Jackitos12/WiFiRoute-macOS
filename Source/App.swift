import Network
import SwiftUI
let prefs = UserDefaults.standard
let bootKey = "routes-" + ((try? run("/usr/sbin/sysctl",["-n","kern.bootsessionuuid"])) ?? UUID().uuidString)
enum Action { case check, enable, off, adopt, repair }
@MainActor final class Model:ObservableObject {
    @Published var names = prefs.stringArray(forKey:"names") ?? []
    @Published var selected = Set(prefs.stringArray(forKey:"selected") ?? [])
    @Published var report = Report()
    @Published var busy = false
    @Published var message = ""
    @Published var changed = false
    private var previousKey = ""
    @Published var stamp = ""
    var owned = (try? JSONDecoder().decode(Set<Route>.self,from:prefs.data(forKey:bootKey) ?? Data())) ?? []
    private let monitor = NWPathMonitor()
    private var pending = false
    init() {
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        monitor.start(queue: DispatchQueue(label:"WiFiRoute.path"))
    }
    deinit { monitor.cancel() }
    func refresh() {
        if busy { pending = true } else { update() }
    }
    func update(_ action:Action = .check) {
        guard !busy else { return }
        busy = true
        prefs.set(names,forKey:"names")
        prefs.set(Array(selected),forKey:"selected")
        let others = names.filter{!selected.contains($0)}
        let list = names.filter(selected.contains), old = owned, shown = report.candidates, fixes = report.repairs
        DispatchQueue.global(qos:.userInitiated).async {
            var current = old, info = Report(), errorText = ""
            do {
                info = try inspect(list,current,dns:action != .off,others:others)
                current = info.existing
                if action == .repair {
                    guard !fixes.isEmpty, fixes == info.repairs else { throw Failure("Маршруты изменились. Проверьте их ещё раз.") }
                    for fix in fixes {
                        try fix.perform()
                        current.remove(fix.old)
                        current.insert(fix.new)
                    }
                }
                if action == .adopt {
                    current.formUnion(info.candidates.intersection(shown))
                }
                if action == .enable || action == .off {
                    if action == .enable && !info.repairs.isEmpty { throw Failure("Сначала обновите шлюз") }
                    if info.failed { throw Failure("Проверьте DNS или снимите выбор с недоступного адреса.") }
                    if action == .enable && info.wanted.isEmpty && !info.external { throw Failure("Нет доступных маршрутов. Для сброса нажмите «Вернуть обычный маршрут».") }
                    let target = info.wanted
                    let remove = current.subtracting(target)
                    let add = target.subtracting(current)
                    try apply(remove.map{($0,false)} + add.map{($0,true)},&current)
                }
            } catch { errorText = error.localizedDescription }
            if action != .check {
                do {
                    info = try inspect(list,current.union(old),others:others)
                    if current != info.existing { errorText += " Таблица маршрутов отличается от ожидаемой. Проверьте состояние." }
                    current = info.existing
                } catch { errorText += " "+error.localizedDescription }
            }
            DispatchQueue.main.async { [current,info,errorText] in
                self.owned = current
                prefs.set(try? JSONEncoder().encode(current),forKey:bootKey)
                if !info.gatewayKey.isEmpty && !info.gatewayKey.hasSuffix("|") {
                    if !self.previousKey.isEmpty && self.previousKey != info.gatewayKey { self.changed = true }
                    self.previousKey = info.gatewayKey
                    if !info.canApply && !info.failed && info.repairs.isEmpty { self.changed = false }
                }
                self.report = info
                if action != .check || !errorText.isEmpty { self.message = errorText }
                self.stamp = Date().formatted(date:.omitted,time:.standard)
                self.busy = false
                if self.pending { self.pending = false; self.update() }
            }
        }
    }
}
struct VersionFooter:View {
    @State private var show = false
    private let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
    private let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—"
    private struct Release:Decodable { let version,date,note:String }
    private let history:[Release] = {
        guard let url = Bundle.main.url(forResource:"History",withExtension:"json"),
              let entries = try? JSONDecoder().decode([Release].self,from:Data(contentsOf:url)) else { return [] }
        return entries
    }()
    var body:some View {
        Button("Версия "+version){show.toggle()}
            .buttonStyle(.link).font(.callout).fixedSize()
            .help("История версий WiFiRoute")
            .popover(isPresented:$show,arrowEdge:.bottom) {
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Text("WiFiRoute "+version).font(.title2.bold())
                        Spacer()
                        Text("Сборка "+build).foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("Время по Москве · ≈ по первому запуску").font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment:.leading,spacing:13) {
                            ForEach(history,id:\.version) { release in
                                HStack(alignment:.firstTextBaseline,spacing:12) {
                                    Text(release.version).monospacedDigit().bold().frame(width:48,alignment:.leading)
                                    Text(release.date).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                                    Text(release.note).fixedSize(horizontal:false,vertical:true)
                                }
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(height:315)
                }.padding(20).frame(width:565)
            }
    }
}
struct Panel:View {
    @StateObject var m = Model()
    @State var repairPrompt = false
    @State var entry = ""
    @State var confirm = false
    @Environment(\.accessibilityReduceTransparency) var reduced
    var name:String { routeHost(entry) }
    func addSite() {
        let host = name
        guard !m.busy, !host.isEmpty, !m.names.contains(host) else { return }
        m.names.append(host); m.selected.insert(host); entry = ""; m.update()
    }
    var network:String { m.report.lines.first ?? "Определяем сеть…" }
    var actions:some View {
        HStack(spacing:12) {
            Button { m.update(.off) } label:{
                Label("Вернуть обычный маршрут",systemImage:"arrow.uturn.backward")
            }.disabled(m.owned.isEmpty)
            Button { m.update(.enable) } label:{
                Label("Применить через Wi-Fi",systemImage:"wifi")
            }.buttonStyle(.borderedProminent).disabled(m.selected.isEmpty || !m.report.canApply)
        }.controlSize(.large)
    }
    @available(macOS 26.0,*)
    var glassActions:some View {
        GlassEffectContainer(spacing:12) {
            HStack(spacing:12) {
                Button { m.update(.off) } label:{
                    Label("Вернуть обычный маршрут",systemImage:"arrow.uturn.backward")
                }.buttonStyle(.glass).disabled(m.owned.isEmpty)
                Button { m.update(.enable) } label:{
                    Label("Применить через Wi-Fi",systemImage:"wifi")
                }.buttonStyle(.glassProminent).tint(.blue)
                .disabled(m.selected.isEmpty || !m.report.canApply)
            }
        }.controlSize(.large)
    }
    func row(_ n:String) -> some View {
        let state = m.report.status[n] ?? "Проверка…"
        let stale = m.report.staleSites.contains(n)
        let partial = m.report.partial.contains(n)
        let ok = m.report.wifiSites.contains(n) && !partial
        return HStack(spacing:12) {
            Toggle(n,isOn:Binding(get:{m.selected.contains(n)},set:{ on in
                if on { m.selected.insert(n) } else { m.selected.remove(n) }
                m.update()
            })).toggleStyle(.checkbox).font(.body.weight(.semibold)).lineLimit(1)
            Spacer()
            Image(systemName:stale ? "exclamationmark.triangle.fill" : ok ? "checkmark.circle.fill" : partial ? "circle.lefthalf.filled" : "circle")
                .foregroundStyle(stale ? Color.red : ok ? Color.green : partial ? Color.orange : state.hasPrefix("VPN") ? Color.blue : Color.secondary)
            VStack(alignment:.trailing,spacing:2) {
                Text(state).font(.callout.weight(.medium))
                    .foregroundStyle(stale ? Color.red : ok ? Color.green : Color.primary)
                if m.report.unavailableIPv6.contains(n) {
                    Text("IPv6 недоступен в этой сети").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { m.names.removeAll{$0 == n}; m.selected.remove(n); m.update() }
                label:{Image(systemName:"trash").foregroundStyle(.secondary)}
                .buttonStyle(.plain).help("Удалить из списка").accessibilityLabel("Удалить "+n)
        }.padding(.horizontal,16).frame(minHeight:45)
    }
    func indicator(_ title:String,_ icon:String,_ value:String,_ color:Color) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Label(title,systemImage:icon).font(.callout).foregroundStyle(.secondary)
            HStack(spacing:7) {
                Circle().fill(color).frame(width:8,height:8)
                Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var dashboard:some View {
        let r = m.report, s = r.summary
        let count = r.exceptions.count
        let part = r.exceptions.intersection(r.partial).count
        let totals = part > 0 ? "\(count) · частично \(part)" : "\(count) из \(m.names.count)"
        return HStack(spacing:14) {
            indicator("VPN","lock.shield",s.vpn,s.vpn == "Подключён" ? .green : .orange)
            Divider()
            indicator("Wi-Fi","wifi",s.wifi,s.wifi == "Подключён" ? .green : .orange)
            Divider()
            indicator("Трафик IPv4","arrow.left.arrow.right",s.traffic,s.traffic == "Через VPN" ? .green : .orange)
                .help("Маршруты macOS к 1.1.1.1 и 208.67.222.222. Доступность интернета не проверяется.")
            Divider()
            indicator("Исключения","point.3.connected.trianglepath.dotted",s.ready ? totals : "Нет данных",!r.staleSites.isEmpty ? .red : part > 0 ? .orange : count > 0 ? .green : .secondary)
                .help("Сайты с отдельным маршрутом через Wi-Fi. Частичные включены в общее число.")
        }.padding(16).frame(height:76).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
        .overlay(RoundedRectangle(cornerRadius:18).stroke(.primary.opacity(0.10)))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:14) {
                Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:66,height:66)
                VStack(alignment:.leading,spacing:5) {
                    Text("Маршруты Wi-Fi").font(.largeTitle.bold())
                    Text(network).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                VStack(alignment:.trailing,spacing:5) {
                    Text("Под управлением · "+String(m.owned.count)).font(.headline)
                    Text(m.busy ? "Проверка…" : "Проверено в "+m.stamp).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            dashboard
            if !m.report.repairs.isEmpty {
                HStack {
                    Label("Устаревший шлюз Wi-Fi",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.red)
                    Spacer()
                    Button("Обновить маршруты"){ repairPrompt = true }
                        .alert("Обновить шлюз и взять маршруты под управление?",isPresented:$repairPrompt){
                            Button("Обновить"){m.update(.repair)}
                            Button("Отмена",role:.cancel){}
                        } message:{Text(m.report.repairs.map{$0.description}.sorted().joined(separator:"\n"))}
                }
            } else if m.changed && m.report.canApply {
                Label("Сеть изменилась. Нажмите «Применить через Wi-Fi», чтобы обновить маршруты.",systemImage:"wifi").foregroundStyle(.orange)
            }
            HStack(spacing:10) {
                Image(systemName:"globe").foregroundStyle(.secondary)
                TextField("Ссылка, домен или IP",text:$entry).textFieldStyle(.plain).onSubmit { addSite() }
                Button("Добавить"){ addSite() }.disabled(name.isEmpty || m.names.contains(name))
            }.padding(.horizontal,12).padding(.vertical,7).background(Color(nsColor:.textBackgroundColor),in:Capsule()).overlay(Capsule().stroke(.primary.opacity(0.14)))
            if !entry.isEmpty {
                Text(name.isEmpty ? "Проверьте ссылку, домен или IP" : m.names.contains(name) ? name + " уже в списке" : "Будет добавлен " + name)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.leading,12)
            }
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(m.names,id:\.self){ n in
                        row(n)
                        if n != m.names.last { Divider().padding(.horizontal,16) }
                    }
                    if m.names.isEmpty { Text("Добавьте первый сайт").foregroundStyle(.secondary).padding() }
                }
            }.frame(minHeight:94,maxHeight:max(94,min(CGFloat(m.names.count)*46+2,210))).background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:18)).overlay(RoundedRectangle(cornerRadius:18).stroke(.primary.opacity(0.10)))
            HStack {
                Spacer()
                if #available(macOS 26.0,*) { glassActions } else { actions }
                Spacer()
            }
            Text(m.report.canApply ? "Нажмите «Применить через Wi-Fi», чтобы обновить маршруты выбранных сайтов. Это затронет все программы на тех же IP." : "Кнопка «Применить через Wi-Fi» активна, когда есть изменения для выбранных сайтов. Обход затрагивает все программы на тех же IP.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Text("Сведения о маршрутах").font(.headline)
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    if !m.message.isEmpty { Text(m.message).foregroundStyle(.red) }
                    ForEach(Array(m.report.lines.dropFirst().enumerated()),id:\.offset){ _,line in
                        Text(line).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
            }.frame(minHeight:100)
            if !m.report.candidates.isEmpty {
                Button("Взять под управление временные маршруты (\(m.report.candidates.count))"){confirm = true}
                    .alert("Разрешить последующее удаление этих маршрутов?",isPresented:$confirm){
                        Button("Взять под управление"){m.update(.adopt)}
                        Button("Отмена",role:.cancel){}
                    } message:{ Text(m.report.candidates.map{"\($0.ip) → \($0.gw)"}.joined(separator:"\n")) }
            }
            HStack(alignment:.bottom,spacing:16) {
                Text("Проверка при смене сети и каждые 10 секунд. При смене шлюза нажмите «Обновить маршруты», если появится эта кнопка. Маршруты сохраняются до сброса или перезагрузки.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                VersionFooter()
            }
        }.padding(.horizontal,26).padding(.vertical,18).frame(minWidth:770,minHeight:665)
        .background {
            if reduced {
                LinearGradient(colors:[Color.blue.opacity(0.15),Color(nsColor:.windowBackgroundColor),Color.indigo.opacity(0.13)],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
            } else {
                LinearGradient(colors:[Color.cyan.opacity(0.10),Color.blue.opacity(0.035),Color.indigo.opacity(0.10)],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
            }
        }
        .toolbar {
            ToolbarItem(placement:.primaryAction) {
                Button { m.message = ""; m.update() } label:{ Label("Проверить",systemImage:"arrow.clockwise") }.help("Проверить маршруты").disabled(m.busy)
            }
        }
        .disabled(m.busy)
        .onAppear{m.update()}
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didWakeNotification)){_ in m.refresh()}
        .onReceive(Timer.publish(every:10,on:.main,in:.common).autoconnect()){_ in if !confirm {m.update()} }
    }
}
@main struct WiFiRoute:App {
    var body:some Scene { Window("WiFiRoute",id:"main"){Panel()}.defaultSize(width:810,height:710) }
}
