//
//  KeychainStore.swift
//  CameraApp
//
//  敏感凭据存储：Keychain（ThisDeviceOnly，随服务名隔离）
//  兼容旧版本：首次读取时惰性迁移 UserDefaults 中的明文凭据并清除原文
//

import Foundation
import Security

final class KeychainStore {

    static let shared = KeychainStore()

    private let service: String
    private let defaults: UserDefaults

    init(service: String = (Bundle.main.bundleIdentifier ?? "com.watermarkcamera.app") + ".credentials",
         defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
    }

    /// 读取字符串凭据；若旧版本明文仍存在则迁移到 Keychain 后删除原文。
    func string(forKey key: String) -> String? {
        if let value = read(key) {
            return value
        }

        // 旧版本兼容：UserDefaults 中残留的明文凭据
        if let legacy = defaults.string(forKey: key), !legacy.isEmpty {
            if set(legacy, forKey: key) {
                return legacy
            }
            // Keychain 写入失败时保留原文，避免用户凭据丢失
            return legacy
        }

        return nil
    }

    /// 写入或更新凭据，失败时返回 false。
    @discardableResult
    func set(_ value: String, forKey key: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        var addQuery = query
        attributes.forEach { addQuery[$0.key] = $0.value }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            defaults.removeObject(forKey: key)
            return true
        }
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updateStatus == errSecSuccess {
                defaults.removeObject(forKey: key)
                return true
            }
            return false
        }
        return false
    }

    /// 删除凭据，并清理旧版本可能残留的明文。
    func remove(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        defaults.removeObject(forKey: key)
    }

    // MARK: - Private

    private func read(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
