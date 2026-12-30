#if canImport(Security)
import Foundation
import Security

struct KeychainError: Error {
    let status: OSStatus
}

enum KeychainGroup {
    /// What signing puts before the name of a group, with its dot. It differs between the
    /// simulator and a phone, and only an item of the app's own group tells.
    static func prefix() throws -> String {
        let probe: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "app.ccysoft.mainfo.prefix",
            kSecAttrAccount: "prefix",
        ]
        var attributes = probe
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecValueData] = Data()
        let added = SecItemAdd(attributes as CFDictionary, nil)
        guard added == errSecSuccess || added == errSecDuplicateItem else {
            throw KeychainError(status: added)
        }
        var query = probe
        query[kSecReturnAttributes] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
            let group = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String,
            let dot = group.firstIndex(of: ".")
        else { throw KeychainError(status: status == errSecSuccess ? errSecInternalError : status) }
        return String(group[...dot])
    }
}
#endif
