import Foundation

private final class GuideDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
}

func testGuide() {
    let fresh = GuideDefaults()
    precondition(WelcomePolicy.shouldPresent(in: fresh))
    WelcomePolicy.didPresent(in: fresh)
    precondition(!WelcomePolicy.shouldPresent(in: fresh))
    precondition(fresh.object(forKey: "names") == nil && fresh.object(forKey: "selected") == nil)
    for key in ["names", "selected"] {
        let upgrade = GuideDefaults()
        upgrade.set([String](), forKey: key)
        precondition(!WelcomePolicy.shouldPresent(in: upgrade))
        upgrade.set(["example.org"], forKey: key)
        precondition(!WelcomePolicy.shouldPresent(in: upgrade))
    }
    precondition(GuideTopic.matching("журнал ошибок").contains(.contact))
    let all = GuideTopic.allCases
    precondition(all.count == 8 && Set(all.map(\.id)).count == all.count)
    precondition(GuideTopic.matching("   ") == all && GuideTopic.matching("zzzzzz").isEmpty)
    for topic in all {
        precondition(!topic.english.2.isEmpty && !topic.english.0.isEmpty)
        precondition(!topic.tips.isEmpty && !topic.lead.isEmpty && !topic.symbol.isEmpty)
        precondition(GuideTopic.matching(topic.rawValue).contains(topic))
        precondition(topic.tips.allSatisfy { !$0.title.isEmpty && !$0.text.isEmpty })
    }
    for (query, topic) in [("ГАЛОЧКИ", GuideTopic.selection), ("ipv6 DNS", .problems),
                           ("восстановить", .monitoring), ("API", .addresses), ("gitHUB", .updates)] {
        precondition(GuideTopic.matching(query).contains(topic))
    }
    var demo = GuideDemo()
    let both = Set(demo.names)
    precondition(demo.names.allSatisfy(valid) && demo.active == both)
    demo.selected = []
    demo.apply(false)
    precondition(demo.active == both)
    for name in demo.names {
        demo.selected = [name]
        precondition(demo.active == both)
        demo.apply(false)
        precondition(demo.active == both.subtracting([name]))
        demo.apply(true)
        precondition(demo.active == both)
    }
    print("OK · приветствие при первом запуске, обновление, поиск по восьми разделам и учебный пример")
}
