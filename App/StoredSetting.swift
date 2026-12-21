import Foundation
import Observation
import SwiftUI

/// `@AppStorage` for a setting whose key has a dot in it (`player.showsTags`, `subscriptions.autoUpdate`), so a change
/// shows at once on iOS and tvOS 17 too (#3926). Use it in place of `@AppStorage` for any such key.
///
/// On iOS and tvOS 17, `@AppStorage` redraws the body of the view that declares it, but not a part built in a content
/// closure that another view runs (`ScrollViewReader`, `GeometryReader`): for a key without a dot that part is redrawn
/// too, for a key with one it keeps the old value. So Update on Launch saved a tap but its switch didn't move, and
/// Discover kept a shelf hidden in Edit Layout. UserDefaults' key-value observing takes a dotted key for a key path
/// (`player` › `showsTags`) and never reports it, which is what iOS 17 relies on there. iOS 18 and macOS 15 are fine.
///
/// This stores through `@AppStorage` as before (same keys, same stored values), which still redraws the declaring view.
/// Every read also reads a per-key signal that Observation tracks wherever the read happens, and takes the value from
/// UserDefaults itself: a closure holds a copy of the view from its last redraw, whose `@AppStorage` value can be the
/// old one. The signal changes when the setting is set here or anywhere else in the app (another page, the assistant's
/// settings tool).
@propertyWrapper
struct StoredSetting<Value>: DynamicProperty {
    @AppStorage private var storage: Value
    private let signal: StoredSettingSignal
    /// The stored value, or the default when there is none.
    private let read: (UserDefaults) -> Value

    var wrappedValue: Value {
        get {
            signal.track()
            return read(signal.store)
        }
        nonmutating set {
            storage = newValue
            signal.refresh()
        }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { wrappedValue }, set: { value, transaction in withTransaction(transaction) { wrappedValue = value } })
    }

    private init(_ storage: AppStorage<Value>, key: String, store: UserDefaults?, read: @escaping (UserDefaults) -> Value) {
        _storage = storage
        signal = StoredSettingSignal.signal(for: key, in: store ?? .standard)
        self.read = read
    }
}

// Like @AppStorage, it's only read and set by SwiftUI on the main thread; its binding's closures capture it.
extension StoredSetting: @unchecked Sendable {}

// The value types `@AppStorage` takes, stored and read back the way it does.
extension StoredSetting {
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Bool {
        self.init(AppStorage(wrappedValue: wrappedValue, key, store: store), key: key, store: store) {
            $0.object(forKey: key) == nil ? wrappedValue : $0.bool(forKey: key)
        }
    }
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Int {
        self.init(AppStorage(wrappedValue: wrappedValue, key, store: store), key: key, store: store) {
            $0.object(forKey: key) == nil ? wrappedValue : $0.integer(forKey: key)
        }
    }
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Double {
        self.init(AppStorage(wrappedValue: wrappedValue, key, store: store), key: key, store: store) {
            $0.object(forKey: key) == nil ? wrappedValue : $0.double(forKey: key)
        }
    }
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == String {
        self.init(AppStorage(wrappedValue: wrappedValue, key, store: store), key: key, store: store) {
            $0.string(forKey: key) ?? wrappedValue
        }
    }
    init(_ key: String, store: UserDefaults? = nil) where Value == Data? {
        self.init(AppStorage(key, store: store), key: key, store: store) { $0.data(forKey: key) }
    }
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Data {
        self.init(AppStorage(wrappedValue: wrappedValue, key, store: store), key: key, store: store) {
            $0.data(forKey: key) ?? wrappedValue
        }
    }
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value: RawRepresentable, Value.RawValue == String {
        self.init(AppStorage(wrappedValue: wrappedValue, key, store: store), key: key, store: store) {
            $0.string(forKey: key).flatMap(Value.init(rawValue:)) ?? wrappedValue
        }
    }
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value: RawRepresentable, Value.RawValue == Int {
        self.init(AppStorage(wrappedValue: wrappedValue, key, store: store), key: key, store: store) {
            $0.object(forKey: key) == nil ? wrappedValue : Value(rawValue: $0.integer(forKey: key)) ?? wrappedValue
        }
    }
}

/// One setting's change counter, shared by every `@StoredSetting` on the same key and defaults. Reading `version` in
/// a view's body (or any closure SwiftUI runs to draw it) makes Observation redraw that part when it changes.
@Observable
final class StoredSettingSignal: @unchecked Sendable {
    private var version = 0
    @ObservationIgnored private let key: String
    @ObservationIgnored let store: UserDefaults
    /// The stored object last seen, so a write that leaves it the same redraws nothing. Main thread only.
    @ObservationIgnored private var last: NSObject?

    private init(key: String, store: UserDefaults) {
        self.key = key
        self.store = store
        last = store.object(forKey: key) as? NSObject
    }

    func track() { _ = version }

    /// Bumps the counter if the stored value changed since last seen.
    func refresh() {
        let now = store.object(forKey: key) as? NSObject
        guard now != last else { return }
        last = now
        version &+= 1
    }

    private static let lock = NSLock()
    private struct ID: Hashable { let store: ObjectIdentifier; let key: String }
    /// Kept for good, one per setting; each holds its defaults, so a store's identifier is never reused.
    nonisolated(unsafe) private static var signals: [ID: StoredSettingSignal] = [:]
    nonisolated(unsafe) private static var observer: NSObjectProtocol?

    static func signal(for key: String, in store: UserDefaults) -> StoredSettingSignal {
        lock.lock()
        defer { lock.unlock() }
        let id = ID(store: ObjectIdentifier(store), key: key)
        if let signal = signals[id] { return signal }
        let signal = StoredSettingSignal(key: key, store: store)
        signals[id] = signal
        if observer == nil {
            // Any write to any defaults (another page's own @AppStorage, the assistant, iCloud sync, a QA flag) lands
            // here; each signal checks its own key. Writes from another thread are looked at on the main thread.
            observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
                if Thread.isMainThread { refreshAll() } else { DispatchQueue.main.async { refreshAll() } }
            }
        }
        return signal
    }

    private static func refreshAll() {
        lock.lock()
        let all = Array(signals.values)
        lock.unlock()
        for signal in all { signal.refresh() }
    }
}
