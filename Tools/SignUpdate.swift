// Release tool only. Keychain stores a Secure Enclave reference, never a raw signing key.
import CryptoKit
import Foundation
import Security

let label = "WiFiRoute Release Signing v1"
let args = Array(CommandLine.arguments.dropFirst())
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}
guard args == ["--init"] || args.count == 2 else {
    fail("Use --init once, or pass the path to the DMG and the pinned public key.")
}

func signingKey() throws -> SecureEnclave.P256.Signing.PrivateKey {
    guard SecureEnclave.isAvailable else { fail("Secure Enclave is required.") }
    let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "io.github.Jackitos12.WiFiRoute.release.secure-enclave.v1",
        kSecAttrAccount: label,
    ]
    var query = item
    query[kSecReturnData] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecSuccess, let reference = result as? Data {
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: reference)
    }
    guard status == errSecItemNotFound, args == ["--init"] else {
        fail("Signing reference unavailable in the login keychain (\(status)).")
    }
    let key = try SecureEnclave.P256.Signing.PrivateKey()
    var entry = item
    entry[kSecAttrLabel] = label + " (Secure Enclave)"
    entry[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    entry[kSecValueData] = key.dataRepresentation
    let added = SecItemAdd(entry as CFDictionary, nil)
    guard added == errSecSuccess else { fail("Could not save signing reference (\(added)).") }
    return key
}

let key = try signingKey()
let pin = key.publicKey.x963Representation.base64EncodedString()
if args == ["--init"] { print(pin); exit(0) }
guard pin == args[1] else { fail("Signing key does not match the pinned public key.") }
let image = URL(fileURLWithPath: args[0])
guard image.pathExtension == "dmg" else { fail("DMG required.") }
var message = Data(("WiFiRoute Update v1\n" + image.lastPathComponent + "\n").utf8)
message.append(try Data(contentsOf: image))
let signature = try key.signature(for: message)
guard key.publicKey.isValidSignature(signature, for: message) else { fail("Invalid signature.") }
try signature.derRepresentation.write(to: image.appendingPathExtension("sig"), options: .withoutOverwriting)
print("Secure Enclave signed " + image.lastPathComponent)
