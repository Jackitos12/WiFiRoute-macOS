import SwiftUI

struct GroupTools: View {
    @ObservedObject var m: Model
    @Binding var query: String
    @State private var show = false
    @State private var title = ""

    var body: some View {
        Button { show.toggle() } label: {
            Label(bi("Поиск и группы", "Search and groups"), systemImage: query.isEmpty ? "folder.badge.plus" : "line.3.horizontal.decrease.circle.fill")
        }.help(bi("Поиск и группы сайтов", "Search and group sites"))
        .popover(isPresented: $show) {
            VStack(alignment: .leading, spacing: 12) {
                Text(bi("Поиск и группы", "Search and groups")).font(.headline)
                HStack {
                    TextField(bi("Найти сайт или группу", "Find site or group"), text: $query)
                    Button(bi("Сбросить", "Clear")) { query = "" }.disabled(query.isEmpty)
                }
                Text(bi("Поиск не снимает галочки. Кнопки действуют и на скрытые отмеченные адреса.", "Search keeps selections. Actions include hidden checked sites."))
                    .font(.callout).foregroundStyle(.secondary)
                Divider()
                HStack {
                    TextField(bi("Новая группа", "New group"), text: $title)
                    Button(bi("Создать", "Create")) {
                        guard m.groups.canCreate(title) else { return }
                        m.groups.order.append(title)
                        title = ""
                        query = ""
                    }.disabled(!m.groups.canCreate(title))
                }
                Text(bi("Перетащите сайт на название группы или нажмите на него правой кнопкой. При удалении группы адреса сохранятся.", "Drop a site on a group or right-click it. Removing a group keeps all its sites."))
                    .font(.callout).foregroundStyle(.secondary)
                if !m.groups.order.isEmpty {
                    ScrollView {
                        VStack {
                            ForEach(m.groups.order, id: \.self) { name in
                                HStack {
                                    Text(name).lineLimit(1)
                                    Spacer()
                                    Button(bi("Перенести отмеченные", "Move checked sites")) {
                                        var changed = m.groups
                                        for site in m.names where m.selected.contains(site) {
                                            changed.membership[site] = name
                                        }
                                        m.groups = changed
                                    }.disabled(m.selected.isEmpty)
                                    Button { m.groups.remove(name) } label: {
                                        Image(systemName: "folder.badge.minus")
                                    }.help(bi("Расформировать группу", "Remove group"))
                                }
                            }
                        }
                    }.frame(maxHeight: 164)
                }
            }.padding(18).frame(width: 390).disabled(m.busy || m.prompting)
        }
    }
}

struct GroupLine: View {
    @ObservedObject var m: Model
    let name: String
    let searching: Bool
    @State private var targeted = false

    var body: some View {
        let sites = m.groups.members(name, names: m.names)
        let active = sites.filter { m.report.exceptions.contains($0) && !m.report.partial.contains($0) && m.review.issues[$0] == nil }.count
        let marked = m.selected.intersection(sites).count
        HStack {
            Button {
                if !m.groups.folded.insert(name).inserted { m.groups.folded.remove(name) }
            } label: {
                Image(systemName: m.groups.folded.contains(name) && !searching ? "chevron.right" : "chevron.down")
                    .frame(width: 16)
            }.buttonStyle(.plain).disabled(searching).help(bi("Свернуть или раскрыть группу", "Collapse or expand group"))
            Toggle(isOn: Binding(get: { marked > 0 && marked == sites.count }, set: { _ in
                m.selected = m.groups.toggled(name, names: m.names, selected: m.selected)
                m.update()
            })) { Text(name.isEmpty ? bi("Без группы", "Ungrouped") : name).font(.headline).lineLimit(1) }
            .disabled(sites.isEmpty || searching || m.prompting)
            Spacer()
            Text(bi("Отмечено \(marked) · Wi-Fi \(active) из \(sites.count)", "Selected \(marked) · Wi-Fi \(active) of \(sites.count)")).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).frame(maxHeight: .infinity)
        .background(Color.accentColor.opacity(targeted ? 0.26 : 0.08))
        .dropDestination(for: String.self) { items, _ in
            guard !m.busy, !m.prompting, items.count == 1, let site = items.first, m.names.contains(site) else { return false }
            m.groups.membership[site] = name.isEmpty ? nil : name
            return true
        } isTargeted: { targeted = $0 }
    }
}
