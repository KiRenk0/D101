import Foundation
import Security

/// iOS 系统钥匙串密钥存储。
public final class KeychainStore: SecretStore {
    private let service: String

    public init(service: String = "com.aicoc.app") {
        self.service = service
    }

    private func baseQuery(_ id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
        ]
    }

    public func set(_ id: String, value: String) {
        let data = Data(value.utf8)
        let query = baseQuery(id)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    public func delete(_ id: String) {
        SecItemDelete(baseQuery(id) as CFDictionary)
    }

    public func get(_ id: String) -> String? {
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// 测试用的内存密钥存储（避免 macOS 无签名 CLI 环境下钥匙串弹窗）。
public final class MemorySecretStore: SecretStore {
    private var map: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    public func set(_ id: String, value: String) {
        lock.lock(); defer { lock.unlock() }
        map[id] = value
    }

    public func delete(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        map.removeValue(forKey: id)
    }

    public func get(_ id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return map[id]
    }
}
