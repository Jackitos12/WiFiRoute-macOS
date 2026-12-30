import Foundation

// Isolate check times, preferences and fake responses from the running app.
private final class UpdateDefaults: UserDefaults {
    private var memory: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { memory[key] }
    override func string(forKey key: String) -> String? { memory[key] as? String }
    override func set(_ value: Any?, forKey key: String) { memory[key] = value }
    override func set(_ value: Bool, forKey key: String) { memory[key] = value }
}

@MainActor func testUpdates() async {
    let old = ReleaseVersion("1.3.9")!
    let installed = ReleaseVersion("1.3.14")!
    let new = ReleaseVersion("1.3.15")!
    precondition(old < installed && installed < new)
    precondition(ReleaseVersion("1.9.99")! < ReleaseVersion("1.10.0")!)
    precondition(ReleaseVersion("1.99.99")! < ReleaseVersion("2.0.0")!)
    for bad in ["", "1", "1.2", "1.3.15-beta", "-1.3.15", "1.03.15", "1..15", "v1.2.3",
                "1.2.3.4", "1.2.3/other", "1.2.3\n", "1.2.999999999999999999999999"] {
        precondition(ReleaseVersion(bad) == nil)
    }
    func sample(_ tag: String = "v1.3.15", draft: Bool = false, beta: Bool = false,
                asset: String = "WiFiRoute-1.3.15-arm64.dmg", state: String = "uploaded", signed: Bool = true) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": beta, "html_url": "https://example.org/",
            "assets": [["state": state, "name": asset, "browser_download_url": "file:///tmp/untrusted"]]
                + (signed ? [["state": state, "name": asset + ".sig"]] : []),
        ])
    }
    let parsed = try! UpdateFeed.version(from: sample(), status: 200)
    precondition(parsed == new)
    for bad in [sample("v1.3.15-rc"), sample("x1.3.15"), sample(draft: true), sample(beta: true),
                sample(signed: false), sample(asset: "other.dmg"), sample(state: "new"), Data(), Data("{}".utf8)] {
        precondition((try? UpdateFeed.version(from: bad, status: 200)) == nil)
    }
    for code in [302, 403, 404, 429, 500] {
        precondition((try? UpdateFeed.version(from: sample(), status: code)) == nil)
    }
    print("OK · порядок версий, стабильный выпуск с DMG, наличие подписи и ошибки API")

    func settle(_ checker: UpdateChecker) async {
        for _ in 0..<100 where checker.checking { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(!checker.checking)
    }

    let defaults = UpdateDefaults()
    var requests = 0
    let checker = UpdateChecker(installed: installed.text, defaults: defaults, fetch: {
        requests += 1
        return new
    })
    precondition(checker.automatic && checker.checking)
    checker.check()
    await settle(checker)
    precondition(requests == 1 && checker.available == new && checker.error == nil)
    let date = checker.checkedAt!
    checker.checkIfDue(now: date.addingTimeInterval(86399))
    precondition(!checker.checking)
    let restored = UpdateChecker(installed: installed.text, defaults: defaults, fetch: {
        preconditionFailure("Не нужна новая проверка при повторном запуске")
    })
    precondition(restored.available == new && !restored.checking)
    checker.checkIfDue(now: date.addingTimeInterval(86400))
    await settle(checker)
    precondition(requests == 2)
    checker.automatic = false
    checker.checkIfDue(now: date.addingTimeInterval(90000))
    precondition(!checker.checking)
    let updated = UpdateChecker(installed: new.text, defaults: defaults, fetch: { installed })
    precondition(!updated.automatic && updated.available == nil && !updated.checking)
    updated.check()
    await settle(updated)
    precondition(updated.available == nil && updated.latest == installed)
    var failureCount = 0
    let unavailable = UpdateChecker(installed: old.text, defaults: defaults, onFailure: { error in
        guard case UpdateFeed.Problem.limited = error else { preconditionFailure() }
        failureCount += 1
    }, fetch: { throw UpdateFeed.Problem.limited })
    unavailable.check()
    await settle(unavailable)
    precondition(failureCount == 1 && unavailable.error != nil && unavailable.available == installed)
    let offline = UpdateChecker(installed: installed.text, defaults: defaults, fetch: { installed })
    precondition(offline.error != nil && offline.checkedAt != nil && !offline.checking)
    unavailable.automatic = true
    precondition(!unavailable.checking)
    let attempt = defaults.object(forKey: "updates.attempt") as! Date
    unavailable.checkIfDue(now: attempt.addingTimeInterval(3601))
    precondition(unavailable.checking)
    await settle(unavailable)
    let cancelled = UpdateChecker(installed: old.text, defaults: UpdateDefaults(), onFailure: { _ in preconditionFailure() }, fetch: { new })
    cancelled.automatic = false
    await Task.yield()
    precondition(!cancelled.checking && cancelled.latest == nil)
    await testInstall()
    print("OK · автопроверка, повторный запуск, отключение, ручная проверка, отмена и повтор после ошибки")
}
