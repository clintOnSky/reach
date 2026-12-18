import Foundation
import Security

func log(_ items: Any...) {
    let line = items.map { "\($0)" }.joined(separator: " ")
    FileHandle.standardError.write(("[Reach] " + line + "\n").data(using: .utf8)!)
}

enum DisconnectAction: String, CaseIterable, Identifiable {
    case nothing, lock, sleep
    var id: String { rawValue }
    var label: String {
        switch self {
        case .nothing: return "Do nothing"
        case .lock: return "Lock the Mac"
        case .sleep: return "Put the Mac to sleep"
        }
    }
}

/// Everything the user can change on the Mac side. Stored in UserDefaults.
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: [
            "sharing": true, "allowControl": true, "shareClipboard": true, "allowSound": true,
            "keepAwake": true, "disconnectAction": DisconnectAction.nothing.rawValue,
            "httpsPort": 8781, "setupPort": 8780, "pasteSentFiles": true, "keepMacQuiet": false, "darkenOthers": true, "phoneMicAsDefault": true,
        ])
    }

    var sharing: Bool { get { d.bool(forKey: "sharing") } set { d.set(newValue, forKey: "sharing") } }
    var allowControl: Bool { get { d.bool(forKey: "allowControl") } set { d.set(newValue, forKey: "allowControl") } }
    var shareClipboard: Bool { get { d.bool(forKey: "shareClipboard") } set { d.set(newValue, forKey: "shareClipboard") } }
    var allowSound: Bool { get { d.bool(forKey: "allowSound") } set { d.set(newValue, forKey: "allowSound") } }
    var keepAwake: Bool { get { d.bool(forKey: "keepAwake") } set { d.set(newValue, forKey: "keepAwake") } }
    /// Mute the Mac's speakers while its sound plays on the phone.
    var keepMacQuiet: Bool { get { d.bool(forKey: "keepMacQuiet") } set { d.set(newValue, forKey: "keepMacQuiet") } }
    /// Dim the Mac's other screens while the phone uses only the phone-shaped display.
    var darkenOthers: Bool { get { d.bool(forKey: "darkenOthers") } set { d.set(newValue, forKey: "darkenOthers") } }
    /// While the phone's microphone is on, make it the Mac's microphone too, and put the old one back after.
    var phoneMicAsDefault: Bool { get { d.bool(forKey: "phoneMicAsDefault") } set { d.set(newValue, forKey: "phoneMicAsDefault") } }
    var pasteSentFiles: Bool { get { d.bool(forKey: "pasteSentFiles") } set { d.set(newValue, forKey: "pasteSentFiles") } }
    var disconnectAction: DisconnectAction {
        get { DisconnectAction(rawValue: d.string(forKey: "disconnectAction") ?? "") ?? .nothing }
        set { d.set(newValue.rawValue, forKey: "disconnectAction") }
    }
    var httpsPort: UInt16 { UInt16(d.integer(forKey: "httpsPort")) }
    var setupPort: UInt16 { UInt16(d.integer(forKey: "setupPort")) }

    var saveFolder: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        return downloads.appendingPathComponent("Reach", isDirectory: true)
    }

    static var supportDir: URL {
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reach", isDirectory: true)
        #if DEBUG
        // Tests run a development copy with its own paired phones and certificates, so they can't touch the real ones.
        if let test = ProcessInfo.processInfo.environment["REACH_SUPPORT_DIR"] { dir = URL(fileURLWithPath: test, isDirectory: true) }
        #endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// The Mac's login password, kept in this Mac's Keychain so a phone can unlock the lock screen.
enum MacPassword {
    private static let service = "Reach Mac password"
    private static let account = NSUserName()

    static var isSaved: Bool { read() != nil }

    static func save(_ password: String) -> Bool {
        delete()
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func read() -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
