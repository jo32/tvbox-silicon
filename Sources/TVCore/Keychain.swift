import Foundation
import os
import Security

/// Every Keychain call in the app goes through here. QA runs (`-qaIsolatedData 1`, or `-qaNoKeychain 1` alone) keep their
/// items in memory instead: a Debug build on the Mac reading an item the release app made has the system ask for the
/// login password ("wants to use your confidential information"), on every test launch.
public enum Keychain {
    /// Read once: launch arguments don't change while the app runs.
    public static let inMemory: Bool = {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "qaIsolatedData") || defaults.bool(forKey: "qaNoKeychain")
    }()

    public static func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        guard inMemory else { return SecItemCopyMatching(query, result) }
        if (query as NSDictionary)[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
            let prefix = key(query, account: false)
            let found = memory.withLock { items in
                items.keys.filter { $0.hasPrefix(prefix) }.map { [kSecAttrAccount as String: String($0.dropFirst(prefix.count))] }
            }
            guard !found.isEmpty else { return errSecItemNotFound }
            result?.pointee = found as CFArray
            return errSecSuccess
        }
        let name = key(query)
        guard let data = memory.withLock({ $0[name] }) else { return errSecItemNotFound }
        if (query as NSDictionary)[kSecReturnData as String] as? Bool == true { result?.pointee = data as CFData }
        return errSecSuccess
    }

    @discardableResult
    public static func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        guard inMemory else { return SecItemAdd(attributes, result) }
        let name = key(attributes), data = (attributes as NSDictionary)[kSecValueData as String] as? Data ?? Data()
        return memory.withLock { items in
            guard items[name] == nil else { return errSecDuplicateItem }
            items[name] = data
            return errSecSuccess
        }
    }

    public static func update(_ query: CFDictionary, _ changes: CFDictionary) -> OSStatus {
        guard inMemory else { return SecItemUpdate(query, changes) }
        let name = key(query), data = (changes as NSDictionary)[kSecValueData as String] as? Data
        return memory.withLock { items in
            guard items[name] != nil else { return errSecItemNotFound }
            if let data { items[name] = data }
            return errSecSuccess
        }
    }

    @discardableResult
    public static func delete(_ query: CFDictionary) -> OSStatus {
        guard inMemory else { return SecItemDelete(query) }
        let name = key(query)
        return memory.withLock { items in items.removeValue(forKey: name) == nil ? errSecItemNotFound : errSecSuccess }
    }

    private static let memory = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])

    /// An item's identity: its class, service, whether it syncs, and account (left off for a search of every account).
    private static func key(_ query: CFDictionary, account: Bool = true) -> String {
        let query = query as NSDictionary
        let synced = query[kSecAttrSynchronizable as String] as? Bool == true ? "synced" : ""
        let name = ["\(query[kSecClass as String] ?? "")", "\(query[kSecAttrService as String] ?? "")", synced, ""]
            .joined(separator: "\u{1F}")
        return account ? name + "\(query[kSecAttrAccount as String] ?? "")" : name
    }
}
