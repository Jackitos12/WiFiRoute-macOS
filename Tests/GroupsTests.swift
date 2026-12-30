import Foundation
func testGroups() {
    var g = SiteGroups()
    let sites = ["a.example.org", "b.example.org", "other.example.org"]
    precondition(g.rows(sites, query:"").count == 3)
    g.order = ["Work", "Home"]
    precondition(!g.canCreate("work") && !g.canCreate(" ") && g.canCreate("New"))
    for s in sites.prefix(2) { g.membership[s] = "Work" }
    g.folded.insert("Work")
    precondition(!g.rows(sites, query:"").contains(.site(sites[0])))
    precondition(g.rows(sites, query:"A.EX") == [.group("Work"),.site(sites[0])])
    precondition(g.toggled("Work", names: sites, selected: [sites[2]]) == Set(sites))
    precondition(g.toggled("Work", names: sites, selected: Set(sites)) == [sites[2]])
    g.remove("Work")
    precondition(g.members("", names:sites) == sites)
    print("OK · группы, выбор, поиск, сворачивание, расформирование")
}
