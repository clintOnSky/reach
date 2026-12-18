import CryptoKit
import Foundation

/// Phones that may control this Mac. A phone proves itself with a long random token; only a SHA-256 of
/// each token is stored. A new phone gets its token by entering the 6-digit code shown on the Mac.
final class Pairing {
    static let shared = Pairing()

    struct Device: Codable, Identifiable {
        var id: String
        var name: String
        var tokenHash: String
        var created: Date
        var lastSeen: Date?
    }

    private let queue = DispatchQueue(label: "reach.pairing")
    private let file = Settings.supportDir.appendingPathComponent("devices.json")
    private(set) var devices: [Device] = []
    private(set) var code: String = ""
    private var codeIssued = Date()
    private var failures = 0
    private var lockedUntil = Date.distantPast
    var onChange: (() -> Void)?

    private init() {
        if let data = try? Data(contentsOf: file),
           let list = try? JSONDecoder().decode([Device].self, from: data) { devices = list }
        newCode()
    }

    /// A fresh code. Codes last 10 minutes and work once.
    func newCode() {
        code = String(format: "%06d", Int.random(in: 0...999_999))
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["REACH_TEST_CODE"] { code = test } // local tests only
        #endif
        codeIssued = Date()
        failures = 0
        DispatchQueue.main.async { self.onChange?() }
    }

    func currentCode() -> String {
        if Date().timeIntervalSince(codeIssued) > 600 { newCode() }
        return code
    }

    enum CodeResult { case ok, wrongCode, tooManyTries }

    /// Checks a pairing code. A right code is used up at once, so it can't be tried twice while the
    /// Mac is still asking whether to allow the phone.
    func checkCode(_ attempt: String) -> CodeResult {
        queue.sync {
            if Date() < lockedUntil { return .tooManyTries }
            guard attempt == currentCode() else {
                failures += 1
                if failures >= 5 { lockedUntil = Date().addingTimeInterval(30); newCode() }
                return .wrongCode
            }
            newCode()
            return .ok
        }
    }

    /// Adds a phone the Mac allowed and returns its token.
    func addDevice(name: String) -> String {
        queue.sync {
            let token = Self.randomToken()
            let device = Device(id: UUID().uuidString, name: String(name.prefix(60)), tokenHash: Self.hash(token),
                                created: Date(), lastSeen: Date())
            devices.append(device)
            save()
            return token
        }
    }

    /// The device a token belongs to, if any.
    func device(forToken token: String) -> Device? {
        queue.sync {
            let h = Self.hash(token)
            guard let i = devices.firstIndex(where: { $0.tokenHash == h }) else { return nil }
            devices[i].lastSeen = Date()
            save()
            return devices[i]
        }
    }

    func forget(_ id: String) {
        queue.sync {
            devices.removeAll { $0.id == id }
            save()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(devices) {
            try? data.write(to: file, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        DispatchQueue.main.async { self.onChange?() }
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
