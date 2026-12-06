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

    /// An item's identity: its class, service and account.
    private static func key(_ query: CFDictionary) -> String {
        let query = query as NSDictionary
        return [kSecClass, kSecAttrService, kSecAttrAccount].map { "\(query[$0 as String] ?? "")" }.joined(separator: "\u{1F}")
    }
}
