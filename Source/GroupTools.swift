import SwiftUI

struct GroupTools: View {
    @ObservedObject var m: Model
    @Binding var query: String
    @State private var show = false
    @State private var title = ""

    var body: some View {
        Button { show.toggle() } label: {
            Label("Поиск и группы", systemImage: query.isEmpty ? "folder.badge.plus" : "line.3.horizontal.decrease.circle.fill")
        }.help("Поиск и группы сайтов")
        .popover(isPresented: $show) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Поиск и группы").font(.headline)
                HStack {
                    TextField("Найти сайт или группу", text: $query)
                    Button("Сбросить") { query = "" }.disabled(query.isEmpty)
                }
                Text("Поиск не снимает галочки. Кнопки действуют и на скрытые отмеченные адреса.")
                    .font(.callout).foregroundStyle(.secondary)
                Divider()
                HStack {
                    TextField("Новая группа", text: $title)
                    Button("Создать") {
                        guard m.groups.canCreate(title) else { return }
                        m.groups.order.append(title)
                        title = ""
                        query = ""
                    }.disabled(!m.groups.canCreate(title))
                }
                Text("Перетащите сайт на название группы или нажмите на него правой кнопкой. При удалении группы адреса сохранятся.")
                    .font(.callout).foregroundStyle(.secondary)
                if !m.groups.order.isEmpty {
                    ScrollView {
                        VStack {
                            ForEach(m.groups.order, id: \.self) { name in
                                HStack {
                                    Text(name).lineLimit(1)
                                    Spacer()
                                    Button("Перенести отмеченные") {
                                        var changed = m.groups
                                        for site in m.names where m.selected.contains(site) {
                                            changed.membership[site] = name
                                        }
                                        m.groups = changed
                                    }.disabled(m.selected.isEmpty)
                                    Button { m.groups.remove(name) } label: {
                                        Image(systemName: "folder.badge.minus")
                                    }.help("Расформировать группу")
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
            }.buttonStyle(.plain).disabled(searching).help("Свернуть или раскрыть группу")
            Toggle(isOn: Binding(get: { marked > 0 && marked == sites.count }, set: { _ in
                m.selected = m.groups.toggled(name, names: m.names, selected: m.selected)
                m.update()
            })) { Text(name.isEmpty ? "Без группы" : name).font(.headline).lineLimit(1) }
            .disabled(sites.isEmpty || searching || m.prompting)
            Spacer()
            Text("Отмечено \(marked) · Wi-Fi \(active) из \(sites.count)").foregroundStyle(.secondary)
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
