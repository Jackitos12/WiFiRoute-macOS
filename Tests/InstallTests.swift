import Foundation
import CryptoKit

@MainActor func testInstall() async {
    let package = UpdatePackage(version: ReleaseVersion("1.4.2")!)
    precondition(UpdatePackage.allowed(URL(string: "https://release-assets.githubusercontent.com/file")))
    precondition(!UpdatePackage.allowed(URL(string: "http://github.com/file")))
    precondition(!UpdatePackage.allowed(URL(string: "https://github.com.example.org/file")))
    precondition(!UpdatePackage.allowed(URL(string: "https://user@github.com/file")))
    precondition(!UpdatePackage.allowed(URL(string: "file:///tmp/example")))
    let other = UpdatePackage(version: ReleaseVersion("1.4.3")!)
    let key = P256.Signing.PrivateKey()
    let pin = key.publicKey.x963Representation.base64EncodedString()
    let data = Data("Test image".utf8)
    let input = Data(("WiFiRoute Update v1\n" + package.name + "\n").utf8) + data
    let sig = try! key.signature(for: input).derRepresentation
    try! package.verify(image: data, signature: sig, pin: pin)
    precondition((try? package.verify(image: data + Data([0]), signature: sig, pin: pin)) == nil)
    precondition((try? package.verify(image: data, signature: sig)) == nil)
    precondition((try? package.verify(image: data, signature: Data(), pin: pin)) == nil)
    precondition((try? other.verify(image: data, signature: sig, pin: pin)) == nil)
    precondition((try? P256.Signing.PublicKey(x963Representation: Data(base64Encoded: UpdatePackage.publicKey)!)) != nil)
    print("OK · подпись образа, изменённый файл, неверная версия и чужой ключ")

    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! fm.createDirectory(at: tmp, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: tmp) }
    let app = tmp.appendingPathComponent("current.app")
    let candidate = tmp.appendingPathComponent("next.app")
    try! fm.createDirectory(at: app, withIntermediateDirectories: false)
    try! fm.createDirectory(at: candidate, withIntermediateDirectories: false)
    let marker = candidate.appendingPathComponent("marker")
    try! data.write(to: marker)
    precondition((try? package.validateBundle(candidate)) == nil)
    let swap = try! AppReplacement(installed: app, candidate: candidate)
    do {
        try await swap.perform { url in
            precondition(fm.fileExists(atPath: url.appendingPathComponent("marker").path))
            throw InstallFailure("Тест отказа запуска")
        }
        preconditionFailure("Смоделированный сбой не обработан")
    } catch {
        precondition(swap.originalInPlace && fm.fileExists(atPath: marker.path))
    }
    try! await swap.perform { url in
        precondition(fm.fileExists(atPath: url.appendingPathComponent("marker").path))
    }
    precondition(!swap.originalInPlace && !fm.fileExists(atPath: marker.path))
    do {
        try await swap.perform { _ in preconditionFailure("Недопустимая повторная замена") }
        preconditionFailure("Повторная замена пропущена")
    } catch { precondition(!swap.originalInPlace) }
    print("OK · замена тестовой копии, откат при ошибке запуска и защита от повторной замены")
}
