import Foundation
import Security
import UIKit

final class KeychainService {
    static let shared = KeychainService()

    private let serviceName = "com.tiktoktimer.liveapp"
    private let deviceAccount = "device_id"
    private let keyAccount = "app_key"
    private let serverAccount = "server_url"
    private let defaultServerURL = "http://192.168.1.67:8090"

    private init() {}

    func getOrCreateDeviceId() -> String {
        if let existing = loadString(account: deviceAccount), existing.count >= 4 {
            return existing
        }
        let vendor = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        let cleanId = "ios-\(vendor.lowercased())"
        saveString(cleanId, account: deviceAccount)
        return cleanId
    }

    var savedKey: String? {
        get {
            guard let k = loadString(account: keyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !k.isEmpty else {
                return nil
            }
            return k.uppercased()
        }
        set {
            if let val = newValue?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !val.isEmpty {
                saveString(val, account: keyAccount)
            } else {
                delete(account: keyAccount)
            }
        }
    }

    var savedServerURL: String {
        get {
            let raw = loadString(account: serverAccount) ?? defaultServerURL
            return normalizeServerURL(raw)
        }
        set {
            let normalized = normalizeServerURL(newValue)
            if !normalized.isEmpty {
                saveString(normalized, account: serverAccount)
            }
        }
    }

    func normalizeServerURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if !trimmed.isEmpty && !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://" + trimmed
        }
        return trimmed.isEmpty ? defaultServerURL : trimmed
    }

    private func saveString(_ value: String, account: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private func loadString(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
