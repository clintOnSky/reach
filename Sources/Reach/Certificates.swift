import Foundation
import Security
import SystemConfiguration

/// Reach's own small certificate authority. A phone trusts its certificate once; after that the Mac's
/// HTTPS server, whose certificate names the Mac's current addresses, is trusted with no warnings.
/// That makes the phone page a secure context, which browsers require for video decoding (WebCodecs),
/// audio worklets, the clipboard and keeping the screen awake.
enum Certificates {
    static let dir: URL = {
        let d = Settings.supportDir.appendingPathComponent("certs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
        return d
    }()
    static var caCert: URL { dir.appendingPathComponent("ca.crt") }
    static var caKey: URL { dir.appendingPathComponent("ca.key") }
    static var leafCert: URL { dir.appendingPathComponent("server.crt") }
    static var leafKey: URL { dir.appendingPathComponent("server.key") }
    static var leafP12: URL { dir.appendingPathComponent("server.p12") }
    static var leafNames: URL { dir.appendingPathComponent("server.names") }
    private static let p12Password = "reach"
    /// The Mac's name in plain ASCII: openssl writes other characters (like the ’ in "Sam’s Mac") garbled.
    private static var macName: String {
        let name = (Host.current().localizedName ?? "Mac").replacingOccurrences(of: "’", with: "'")
        let ascii = String(name.unicodeScalars.filter { $0.isASCII && $0 != "/" && $0 != "\\" }.map(Character.init))
        return ascii.trimmingCharacters(in: .whitespaces).isEmpty ? "Mac" : ascii
    }

    /// The server identity for these addresses, creating the CA and/or a new server certificate as needed.
    static func identity(ips: [String], hostnames: [String]) throws -> SecIdentity {
        try ensureCA()
        let names = (hostnames.map { "DNS:\($0)" } + ips.map { "IP:\($0)" }).joined(separator: ",")
        let current = (try? String(contentsOf: leafNames, encoding: .utf8)) ?? ""
        let age = (try? FileManager.default.attributesOfItem(atPath: leafCert.path)[.creationDate] as? Date)
            .map { Date().timeIntervalSince($0) } ?? .infinity
        if current != names || !FileManager.default.fileExists(atPath: leafP12.path) || age > 300 * 86400 {
            try makeLeaf(subjectAltNames: names)
            try names.write(to: leafNames, atomically: true, encoding: .utf8)
        }
        let data = try Data(contentsOf: leafP12)
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: p12Password] as CFDictionary, &items)
        guard status == errSecSuccess, let arr = items as? [[String: Any]], let first = arr.first,
              let idRef = first[kSecImportItemIdentity as String] else {
            throw NSError(domain: "Reach", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Couldn't load the server certificate (\(status))"])
        }
        return (idRef as! SecIdentity)
    }

    static func ensureCA() throws {
        if FileManager.default.fileExists(atPath: caCert.path), FileManager.default.fileExists(atPath: caKey.path) { return }
        let cnf = dir.appendingPathComponent("ca.cnf")
        try """
        [req]
        distinguished_name = dn
        x509_extensions = v3_ca
        prompt = no
        [dn]
        CN = Reach Local CA (\(macName))
        O = Reach
        [v3_ca]
        basicConstraints = critical,CA:TRUE
        keyUsage = critical,keyCertSign,cRLSign
        subjectKeyIdentifier = hash
        """.write(to: cnf, atomically: true, encoding: .utf8)
        try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "3650",
                     "-keyout", caKey.path, "-out", caCert.path, "-config", cnf.path])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: caKey.path)
    }

    private static func makeLeaf(subjectAltNames: String) throws {
        let csr = dir.appendingPathComponent("server.csr")
        let ext = dir.appendingPathComponent("server.ext")
        try """
        basicConstraints = CA:FALSE
        keyUsage = critical,digitalSignature,keyEncipherment
        extendedKeyUsage = serverAuth
        subjectAltName = \(subjectAltNames)
        """.write(to: ext, atomically: true, encoding: .utf8)
        try openssl(["req", "-newkey", "rsa:2048", "-nodes", "-sha256", "-keyout", leafKey.path, "-out", csr.path,
                     "-subj", "/CN=Reach on \(macName)/O=Reach"])
        // iOS refuses server certificates that last longer than 398 days.
        try openssl(["x509", "-req", "-in", csr.path, "-CA", caCert.path, "-CAkey", caKey.path, "-CAcreateserial",
                     "-sha256", "-days", "390", "-extfile", ext.path, "-out", leafCert.path])
        try openssl(["pkcs12", "-export", "-inkey", leafKey.path, "-in", leafCert.path, "-certfile", caCert.path,
                     "-out", leafP12.path, "-passout", "pass:\(p12Password)"])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: leafKey.path)
    }

    private static func openssl(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "Reach", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "openssl \(args.first ?? ""): \(msg)"])
        }
    }

    /// The CA certificate in DER form (what Android and iOS install).
    static func caDER() -> Data? {
        guard let pem = try? String(contentsOf: caCert, encoding: .utf8) else { return nil }
        let b64 = pem.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: b64)
    }

    /// An iOS configuration profile that installs the CA. iOS still asks the user to turn on full trust.
    static func mobileConfig() -> Data? {
        guard let der = caDER() else { return nil }
        let name = Host.current().localizedName ?? "Mac"
        let uuid1 = UUID().uuidString, uuid2 = UUID().uuidString
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>PayloadContent</key><array><dict>
            <key>PayloadCertificateFileName</key><string>reach-ca.cer</string>
            <key>PayloadContent</key><data>\(der.base64EncodedString())</data>
            <key>PayloadDisplayName</key><string>Reach Local CA (\(xmlEscape(name)))</string>
            <key>PayloadIdentifier</key><string>local.reach.ca.\(uuid1)</string>
            <key>PayloadType</key><string>com.apple.security.root</string>
            <key>PayloadUUID</key><string>\(uuid1)</string>
            <key>PayloadVersion</key><integer>1</integer>
          </dict></array>
          <key>PayloadDescription</key><string>Lets this device connect securely to Reach on \(xmlEscape(name)).</string>
          <key>PayloadDisplayName</key><string>Reach for \(xmlEscape(name))</string>
          <key>PayloadIdentifier</key><string>local.reach.profile.\(uuid2)</string>
          <key>PayloadType</key><string>Configuration</string>
          <key>PayloadUUID</key><string>\(uuid2)</string>
          <key>PayloadVersion</key><integer>1</integer>
        </dict></plist>
        """
        return Data(xml.utf8)
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// This Mac's IPv4 addresses that a phone could reach: the local network and Tailscale (100.64.0.0/10).
enum NetworkAddresses {
    struct Address { let name: String; let ip: String; var isTailscale: Bool { ip.hasPrefix("100.") } }

    static func current() -> [Address] {
        var out: [Address] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            let name = String(cString: ifa.ifa_name)
            if ip.hasPrefix("169.254.") { continue }
            let isPrivate = ip.hasPrefix("10.") || ip.hasPrefix("192.168.") || isIn172(ip) || isTailscaleRange(ip)
            if isPrivate { out.append(Address(name: name, ip: ip)) }
        }
        // Wi-Fi/Ethernet first, Tailscale last.
        return out.sorted { a, b in
            if a.isTailscale != b.isTailscale { return !a.isTailscale }
            return a.name < b.name
        }
    }

    private static func isIn172(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        return p.count == 4 && p[0] == 172 && (16...31).contains(p[1])
    }

    private static func isTailscaleRange(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        return p.count == 4 && p[0] == 100 && (64...127).contains(p[1])
    }

    static var localHostName: String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else { return nil }
        return name + ".local"
    }
}
