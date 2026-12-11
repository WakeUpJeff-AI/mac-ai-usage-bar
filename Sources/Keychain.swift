import Foundation
import Security

/// Read-only access to the macOS Keychain.
/// This file is the only place that touches the Keychain, and the only Keychain function it calls is
/// `SecItemCopyMatching` (look up / read). There is no code here or anywhere else in the app that
/// adds, changes or deletes a Keychain item.
enum Keychain {
    enum ReadResult {
        case found(Data)
        case notFound
        /// The user answered "Deny", or macOS could not ask.
        case denied
        case failed(OSStatus)
    }

    /// Whether an item with this service name exists. Asks only for the item's attributes, not its
    /// secret, so macOS shows no dialog.
    static func exists(service: String) -> Bool {
        guard Runtime.isLive else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    /// Reads the secret of a generic password item. The first time, macOS asks the user for permission.
    static func read(service: String) -> ReadResult {
        guard Runtime.isLive else { return .notFound }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            if let data = item as? Data { return .found(data) }
            return .failed(status)
        case errSecItemNotFound:
            return .notFound
        case errSecAuthFailed, errSecUserCanceled, errSecInteractionNotAllowed:
            return .denied
        default:
            return .failed(status)
        }
    }
}
