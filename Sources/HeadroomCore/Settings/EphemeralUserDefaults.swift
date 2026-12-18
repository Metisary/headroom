import Foundation

/// In-memory `UserDefaults` that never registers a suite with `cfprefsd` and never
/// writes under `~/Library/Preferences`.
///
/// `UserDefaults(suiteName:)` opens a preferences domain (one DIR handle per active
/// domain on the daemon) and leaves a plist behind even after
/// `removePersistentDomain(forName:)`. Tests and disposable harnesses use this
/// instead (#14).
public final class EphemeralUserDefaults: UserDefaults {
    private var store: [String: Any] = [:]
    private let lock = NSLock()

    public init() {
        // `suiteName: nil` is the designated initializer; overriding every
        // accessor keeps this instance off the shared search list and disk.
        super.init(suiteName: nil)!
    }

    public override func object(forKey defaultName: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return store[defaultName]
    }

    public override func set(_ value: Any?, forKey defaultName: String) {
        lock.lock(); defer { lock.unlock() }
        if let value {
            store[defaultName] = value
        } else {
            store.removeValue(forKey: defaultName)
        }
    }

    public override func removeObject(forKey defaultName: String) {
        lock.lock(); defer { lock.unlock() }
        store.removeValue(forKey: defaultName)
    }

    public override func string(forKey defaultName: String) -> String? {
        object(forKey: defaultName) as? String
    }

    public override func array(forKey defaultName: String) -> [Any]? {
        object(forKey: defaultName) as? [Any]
    }

    public override func dictionary(forKey defaultName: String) -> [String: Any]? {
        object(forKey: defaultName) as? [String: Any]
    }

    public override func data(forKey defaultName: String) -> Data? {
        object(forKey: defaultName) as? Data
    }

    public override func stringArray(forKey defaultName: String) -> [String]? {
        object(forKey: defaultName) as? [String]
    }

    public override func integer(forKey defaultName: String) -> Int {
        switch object(forKey: defaultName) {
        case let number as NSNumber: return number.intValue
        case let value as Int: return value
        default: return 0
        }
    }

    public override func float(forKey defaultName: String) -> Float {
        switch object(forKey: defaultName) {
        case let number as NSNumber: return number.floatValue
        case let value as Float: return value
        default: return 0
        }
    }

    public override func double(forKey defaultName: String) -> Double {
        switch object(forKey: defaultName) {
        case let number as NSNumber: return number.doubleValue
        case let value as Double: return value
        default: return 0
        }
    }

    public override func bool(forKey defaultName: String) -> Bool {
        switch object(forKey: defaultName) {
        case let number as NSNumber: return number.boolValue
        case let value as Bool: return value
        default: return false
        }
    }

    public override func dictionaryRepresentation() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return store
    }

    public override func persistentDomain(forName domainName: String) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        return store
    }

    public override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        lock.lock(); defer { lock.unlock() }
        store = domain
    }

    public override func removePersistentDomain(forName domainName: String) {
        lock.lock(); defer { lock.unlock() }
        store.removeAll()
    }

    public override func synchronize() -> Bool { true }
}

extension UserDefaults {
    /// Fresh isolated defaults for tests and disposable harnesses. Prefer this over
    /// `UserDefaults(suiteName:)` so a run never touches `cfprefsd` or
    /// `~/Library/Preferences` (#14).
    public static func makeEphemeral() -> UserDefaults {
        EphemeralUserDefaults()
    }
}
