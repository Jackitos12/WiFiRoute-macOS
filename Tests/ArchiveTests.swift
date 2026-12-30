import Foundation
func testArchive() throws {
    var groups = SiteGroups()
    groups.order = ["Team"]
    groups.membership["example.org"] = "Team"
    let copy = SiteArchive(names: ["example.org"], selected: ["example.org"], groups: groups, frequency: 10, count: true)
    let data = try copy.data()
    let decoded = try SiteArchive.read(data)
    precondition(decoded == copy)
    precondition((try? copy.validate(protected: ["other.org"])) == nil)
    let text = String(decoding: data, as: UTF8.self)
    for invalid in ["example.org/user", "user@other.org", "cmd", "127.0.0.1;sh"] {
        precondition((try? SiteArchive.read(Data(text.replacingOccurrences(of:"example.org", with:invalid).utf8))) == nil)
    }
    precondition((try? SiteArchive.read(Data(repeating: 32, count: SiteArchive.limit+1))) == nil)
    var bad = copy
    bad.format = 100
    precondition((try? bad.data()) == nil)
    precondition(!text.contains("routes") && !text.contains("events") && !text.contains("notify"))
    print("OK · JSON, группы, параметры, защита действующих сайтов, объём, версия и недопустимые адреса")
}
