import AppKit
import Combine
import Network
import SystemConfiguration

/// A value shared between threads.
final class Locked<T> {
    private var v: T
    private let lock = NSLock()
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
    /// Reads and changes the value in one step.
    @discardableResult func withLock<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&v) }
}

/// Runs both web servers, signs phones in, and drives the one live session (screen, sound, cursor, input).
final class ReachServer: ObservableObject {
    static let shared = ReachServer()

    @Published private(set) var running = false
    @Published private(set) var status = "Starting…"
    @Published private(set) var addresses: [NetworkAddresses.Address] = []
    @Published private(set) var connectedName: String?
    @Published private(set) var lastError: String?
    @Published private(set) var code = ""
    @Published private(set) var devices: [Pairing.Device] = []

    private var https: HTTPServer?
    private var setup: HTTPServer?
    private let netQueue = DispatchQueue(label: "reach.net", qos: .userInitiated)
    private let workQueue = DispatchQueue(label: "reach.work", qos: .userInitiated)
    private var pathMonitor: NWPathMonitor?
    private var certNames: [String] = []
    private var pending: [ObjectIdentifier: Session] = [:]
    private(set) var active: Session?
    private var graceWork: DispatchWorkItem?
    private var stateTimer: Timer?
    private var cursorTimer: DispatchSourceTimer?
    private var cursorImageTimer: Timer?
    private var lastCursorPNG: Data?
    private var iconCache: [String: String] = [:]

    let streamer = ScreenStreamer()
    /// Where video, sound and cursor go: the active session's socket.
    private let sink = Locked<WebSocket?>(nil)
    private let codec = Locked<String>("")
    private var waitingForKey = false
    private var keyRequested = false
    private let lastSeq = Locked<Int>(0)

    static let webRoot: URL = {
        if let env = ProcessInfo.processInfo.environment["REACH_WEB"] { return URL(fileURLWithPath: env) }
        if let r = Bundle.main.resourceURL?.appendingPathComponent("web"), FileManager.default.fileExists(atPath: r.path) { return r }
        #if DEBUG
        // Running from the package (swift run): the web folder next to Sources.
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("web")
        #else
        // Only in debug builds, so release builds don't carry the folder they were built in.
        return URL(fileURLWithPath: "web")
        #endif
    }()

    static var macName: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    // MARK: Start and stop

    func start() {
        Pairing.shared.onChange = { [weak self] in self?.refreshPairing() }
        refreshPairing()
        wireStreamer()
        Clipboard.shared.onChange = { [weak self] item in self?.sendClipboard(item) }
        // The phone shows the shortcuts made for whichever app is in front.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let a = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let front = Session.frontInfo(a) else { return }
            self?.active?.send(["t": "front"].merging(front) { $1 })
        }
        // Displays rearranged (another main display, one moved or resized in System Settings › Displays): every
        // display's position changes, so the pointer's area and where the phone or TV draws the pointer are worked
        // out again. Left stale, the pointer vanished and stopped short of the edges, or showed on two screens.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let s = self?.active else { return }
            var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
            guard CGGetActiveDisplayList(16, &ids, &n) == .success, ids.prefix(Int(n)).contains(s.displayID) else { return }
            let b = CGDisplayBounds(s.displayID)
            Input.shared.queue.async { Input.shared.bounds = b }
        }
        DisplayDimmer.shared.restoreAfterCrash()
        DisplayDimmer.shared.onLocalUse = { [weak self] in
            self?.active?.toast("Someone is using the Mac, so its screens lit up again")
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.networkChanged() }
        }
        monitor.start(queue: netQueue)
        pathMonitor = monitor
        restartServers()
        stateTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        applyKeepAwake()
    }

    func applyKeepAwake() {
        MacActions.setKeepSystemAwake(Settings.shared.sharing && Settings.shared.keepAwake)
    }

    func setSharing(_ on: Bool) {
        Settings.shared.sharing = on
        if on { restartServers() } else { stopServers() }
        applyKeepAwake()
    }

    private func stopServers() {
        active?.kick(reason: "Sharing was turned off on the Mac")
        for s in pending.values { s.ws.close() }
        pending.removeAll()
        retryWork?.cancel(); retryDelay = 1
        https?.stop(); setup?.stop()
        https = nil; setup = nil
        running = false
        status = "Sharing is off"
    }

    private func networkChanged() {
        let names = currentNames()
        addresses = NetworkAddresses.current()
        if names != certNames, Settings.shared.sharing { restartServers() }
    }

    private func currentNames() -> [String] {
        NetworkAddresses.current().map(\.ip) + [NetworkAddresses.localHostName].compactMap { $0 }
    }

    func restartServers() {
        guard Settings.shared.sharing else { stopServers(); return }
        let addrs = NetworkAddresses.current()
        let ips = addrs.map(\.ip)
        let hosts = [NetworkAddresses.localHostName].compactMap { $0 }
        status = "Starting…"
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                let identity = try Certificates.identity(ips: ips.isEmpty ? ["127.0.0.1"] : ips + ["127.0.0.1"], hostnames: hosts + ["localhost"])
                DispatchQueue.main.async {
                    // Let the old servers close completely before the new ones take the same ports.
                    let old = [self.https, self.setup].compactMap { $0 }
                    self.https = nil; self.setup = nil
                    let closed = DispatchGroup()
                    for server in old { closed.enter(); server.stop { closed.leave() } }
                    closed.notify(queue: .main) { self.startServers(identity: identity, addrs: addrs, ips: ips, hosts: hosts) }
                }
            } catch {
                DispatchQueue.main.async { self.fail("Couldn't make the security certificate: \(error.localizedDescription)") }
            }
        }
    }

    private func startServers(identity: SecIdentity, addrs: [NetworkAddresses.Address], ips: [String], hosts: [String]) {
                    guard Settings.shared.sharing, self.https == nil else { return }
                    let s = Settings.shared
                    let h = HTTPServer(port: s.httpsPort, identity: identity, label: "https") { [weak self] req, conn in self?.handleHTTPS(req, conn) }
                    let p = HTTPServer(port: s.setupPort, identity: nil, label: "setup") { [weak self] req, conn in self?.handleSetup(req, conn) }
                    h.bonjour = (Self.macName, "_reach._tcp")
                    h.onFailure = { [weak self] e in DispatchQueue.main.async { self?.fail("The secure server stopped: \(e.localizedDescription)") } }
                    p.onFailure = { [weak self] e in DispatchQueue.main.async { self?.fail("The setup server stopped: \(e.localizedDescription)") } }
                    // Back to quick retries only once the server is really up.
                    h.onReady = { [weak self] in DispatchQueue.main.async { self?.retryDelay = 1 } }
                    do {
                        try h.start(); try p.start()
                        self.https = h; self.setup = p
                        self.certNames = ips + hosts
                        self.addresses = addrs
                        self.running = true
                        self.lastError = nil
                        self.retryWork?.cancel()
                        self.status = addrs.isEmpty ? "No Wi-Fi network" : "Ready"
                        log("serving https on \(s.httpsPort), setup on \(s.setupPort):", ips.joined(separator: ", "))
                    } catch {
                        self.fail("Couldn't open ports \(s.httpsPort)/\(s.setupPort): \(error.localizedDescription)")
                    }
    }

    private func fail(_ msg: String) {
        log(msg)
        lastError = msg
        running = false
        status = "Not running"
        scheduleRetry()
    }

    // A network change (Wi-Fi, Tailscale or a VPN coming up) restarts the servers, sometimes several
    // times in a row, and a new server can try to take its port before the old one has let go of it.
    // Rather than staying down, keep trying again: after 1 s, 2 s, 4 s… up to every 30 s.
    private var retryDelay: TimeInterval = 1
    private var retryWork: DispatchWorkItem?
    private func scheduleRetry() {
        guard Settings.shared.sharing else { return }
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.restartServers() }
        retryWork = work
        log("trying again in \(Int(retryDelay)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, 30)
    }

    private func refreshPairing() {
        code = Pairing.shared.currentCode()
        devices = Pairing.shared.devices
    }

    /// The address phones use: the first LAN address, else Tailscale.
    var primaryIP: String? { addresses.first?.ip }

    /// The pairing code goes after #, which the phone keeps to itself: it never crosses the network in the clear.
    func setupURL(ip: String) -> String { "http://\(ip):\(Settings.shared.setupPort)/#c=\(Pairing.shared.currentCode())" }
    func appURL(ip: String) -> String { "https://\(ip):\(Settings.shared.httpsPort)/" }

    private func tick() {
        let c = Pairing.shared.currentCode()
        if c != code { code = c }
        if let s = active { s.checkLocked() }
    }

    // MARK: Setup server (plain HTTP, first visit only)

    private func handleSetup(_ req: HTTPRequest, _ conn: HTTPConnection) {
        switch req.path {
        case "/", "/setup", "/index.html":
            serveFile("setup.html", conn: conn)
        case "/setup-info":
            conn.respond(200, json: ["httpsPort": Int(Settings.shared.httpsPort), "mac": Self.macName])
        case "/reach-ca.crt":
            guard let der = Certificates.caDER() else { conn.respond(404); return }
            conn.respond(200, headers: ["Content-Type": "application/x-x509-ca-cert",
                                        "Content-Disposition": "attachment; filename=\"Reach-CA.crt\""], body: der)
        case "/reach.mobileconfig":
            guard let data = Certificates.mobileConfig() else { conn.respond(404); return }
            conn.respond(200, headers: ["Content-Type": "application/x-apple-aspen-config",
                                        "Content-Disposition": "attachment; filename=\"Reach.mobileconfig\""], body: data)
        default:
            if req.path.hasPrefix("/assets/") || req.path == "/setup.css" || req.path == "/icon-192.png" {
                serveFile(String(req.path.dropFirst()), conn: conn)
            } else {
                conn.respond(404, body: Data("Not found".utf8))
            }
        }
    }

    // MARK: Secure server

    private func handleHTTPS(_ req: HTTPRequest, _ conn: HTTPConnection) {
        switch req.path {
        case "/ws":
            guard let ws = conn.upgradeToWebSocket(req) else { return }
            let session = Session(ws: ws, server: self, ip: req.remoteIP)
            ws.delegate = session
            DispatchQueue.main.async { self.pending[ObjectIdentifier(session)] = session }
        case "/api/ping":
            conn.respond(200, json: ["ok": true, "mac": Self.macName], headers: ["Access-Control-Allow-Origin": "*"])
        case "/api/pair":
            conn.readWholeBody(req, max: 4096) { body in
                guard let body, let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let code = obj["code"] as? String else { conn.respond(400, json: ["error": "bad request"]); return }
                let name = String(((obj["name"] as? String) ?? "Device").prefix(60))
                switch Pairing.shared.checkCode(code.trimmingCharacters(in: .whitespaces)) {
                case .ok:
                    // The right code alone isn't enough: someone at the Mac has to allow the phone.
                    DispatchQueue.main.async {
                        PairApproval.ask(name: name, ip: req.remoteIP) { allowed in
                            if allowed {
                                conn.respond(200, json: ["token": Pairing.shared.addDevice(name: name), "mac": Self.macName])
                            } else {
                                conn.respond(403, json: ["error": "The Mac didn't allow this device. To try again, enter the new code from Reach's menu and choose Allow on the Mac."])
                            }
                        }
                    }
                case .wrongCode: conn.respond(401, json: ["error": "That code didn't match. Check the code in Reach's menu on the Mac."])
                case .tooManyTries: conn.respond(429, json: ["error": "Too many tries. Wait 30 seconds and use the new code."])
                }
            }
        case "/api/action":
            handleAction(req, conn)
        case "/api/upload":
            handleUpload(req, conn)
        case "/":
            serveFile("index.html", conn: conn)
        default:
            serveFile(String(req.path.dropFirst()), conn: conn)
        }
    }

    private func authorized(_ req: HTTPRequest) -> Pairing.Device? {
        guard let t = req.bearerToken, !t.isEmpty else { return nil }
        return Pairing.shared.device(forToken: t)
    }

    /// For Apple Shortcuts and similar: GET or POST /api/action?a=lock with "Authorization: Bearer <token>".
    private func handleAction(_ req: HTTPRequest, _ conn: HTTPConnection) {
        guard authorized(req) != nil else { conn.respond(401, json: ["error": "not paired"]); return }
        let action = req.query["a"] ?? req.query["action"] ?? ""
        DispatchQueue.main.async {
            switch action {
            case "lock": MacActions.lock(); conn.respond(200, json: ["ok": true])
            case "sleep": MacActions.sleep(); conn.respond(200, json: ["ok": true])
            case "displaysleep": MacActions.displaySleep(); conn.respond(200, json: ["ok": true])
            case "wake": MacActions.wakeDisplay(); conn.respond(200, json: ["ok": true])
            case "unlock":
                MacActions.unlock { r in conn.respond(r == .ok ? 200 : 409, json: ["ok": r == .ok, "result": r.rawValue]) }
            case "status":
                conn.respond(200, json: ["locked": MacActions.isLocked, "mac": Self.macName, "connected": self.connectedName ?? ""])
            default: conn.respond(400, json: ["error": "unknown action", "actions": ["lock", "sleep", "displaysleep", "wake", "unlock", "status"]])
            }
        }
    }

    /// POST /api/upload?name=photo.jpg&paste=1 with the file as the body.
    private func handleUpload(_ req: HTTPRequest, _ conn: HTTPConnection) {
        guard req.method == "POST" else { conn.respond(400); return }
        guard authorized(req) != nil else { conn.respond(401, json: ["error": "not paired"]); return }
        guard req.contentLength > 0, req.contentLength < 4 << 30 else { conn.respond(413, json: ["error": "too large"]); return }
        let folder = Settings.shared.saveFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = Self.uniqueURL(in: folder, name: req.query["name"] ?? "File")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { conn.respond(500, json: ["error": "can't write"]); return }
        var failed = false
        conn.readBody(req, chunk: { data in
            do { try handle.write(contentsOf: data); return true } catch { failed = true; return false }
        }, done: {
            try? handle.close()
            if failed { try? FileManager.default.removeItem(at: url); return }
            let paste = req.query["paste"] == "1" && Settings.shared.pasteSentFiles
            let isImage = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff"].contains(url.pathExtension.lowercased())
            conn.respond(200, json: ["ok": true, "name": url.lastPathComponent, "pasted": paste])
            DispatchQueue.main.async {
                if paste { MacActions.paste(file: url, isImage: isImage) }
                self.active?.toast("Saved \(url.lastPathComponent) to Downloads/Reach")
            }
        })
    }

    static func uniqueURL(in folder: URL, name raw: String) -> URL {
        var name = (raw as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "File" }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var url = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    private static let types: [String: String] = [
        "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8",
        "json": "application/json", "webmanifest": "application/manifest+json", "png": "image/png", "svg": "image/svg+xml",
        "ico": "image/x-icon", "woff2": "font/woff2",
    ]

    private func serveFile(_ relative: String, conn: HTTPConnection) {
        let root = Self.webRoot.standardizedFileURL
        let url = root.appendingPathComponent(relative).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: url) else {
            conn.respond(404, body: Data("Not found".utf8))
            return
        }
        let type = Self.types[url.pathExtension.lowercased()] ?? "application/octet-stream"
        var headers = ["Content-Type": type]
        if url.lastPathComponent == "sw.js" { headers["Service-Worker-Allowed"] = "/" }
        conn.respond(200, headers: headers, body: data)
    }

    // MARK: Sessions

    /// Called when a phone signs in on the socket.
    fileprivate func sessionReady(_ s: Session, takeover: Bool) {
        if let cur = active, cur !== s {
            if !takeover && !(cur.deviceID == s.deviceID) {
                s.send(["t": "busy", "name": cur.name])
                return
            }
            cur.kick(reason: "\(s.name) took over")
        }
        pending.removeValue(forKey: ObjectIdentifier(s))
        graceWork?.cancel(); graceWork = nil
        active = s
        connectedName = s.name
        sink.value = s.ws
        streamer.resetAutoQuality()  // a new connection may be on a different network
        lastSeq.value = 0
        MacActions.wakeDisplay()
        MacActions.setKeepDisplayAwake(true)
        s.sendWelcome()
        if Settings.shared.shareClipboard { Clipboard.shared.start() }
        startStream(for: s)
        startCursor()
        log("\(s.name) connected from \(s.ip)")
    }

    /// The session whose phone is the Mac's microphone right now.
    fileprivate weak var micSession: Session?

    fileprivate func setMic(_ on: Bool, for s: Session) -> PhoneMic.StartResult {
        if !on {
            if micSession === s { PhoneMic.shared.stop(); micSession = nil }
            return .on
        }
        let r = PhoneMic.shared.start()
        if r == .on { micSession = s }
        return r
    }

    /// "Let devices control this Mac" changed in the menu.
    func controlSettingChanged() {
        guard !Settings.shared.allowControl, let s = micSession else { return }
        PhoneMic.shared.stop()
        micSession = nil
        s.micStopped()
    }

    fileprivate func sessionClosed(_ s: Session) {
        pending.removeValue(forKey: ObjectIdentifier(s))
        if micSession === s { PhoneMic.shared.stop(); micSession = nil }
        guard active === s else { return }
        active = nil
        connectedName = nil
        sink.value = nil
        streamer.stop()
        stopTap()
        stopCursor()
        Clipboard.shared.stop()
        MacActions.setKeepDisplayAwake(false)
        Input.shared.queue.async { Input.shared.releaseAllKeys() }
        log("\(s.name) disconnected")
        DisplayDimmer.shared.restore()
        if VirtualDisplay.shared.isOn { VirtualDisplay.shared.destroy() }
        guard !s.wasKicked else { return }
        let action = Settings.shared.disconnectAction
        guard action != .nothing else { return }
        // A minute's grace, so a dropped connection or a quick app switch on the phone doesn't lock the Mac.
        let work = DispatchWorkItem { [weak self] in
            guard self?.active == nil else { return }
            switch action {
            case .lock: MacActions.lock()
            case .sleep: MacActions.sleep()
            case .nothing: break
            }
        }
        graceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    func disconnectAll() {
        active?.kick(reason: "Disconnected from the Mac")
    }

    // MARK: Sleep timer
    // Set from the TV. It runs here, not on the TV, so it still goes off when the TV turns itself off first.

    private var sleepWork: DispatchWorkItem?
    private var sleepAt: Date?

    /// Puts the Mac to sleep after `minutes`; 0 turns the timer off.
    fileprivate func setSleepTimer(minutes: Int) {
        sleepWork?.cancel()
        sleepWork = nil
        sleepAt = nil
        guard minutes > 0 else { log("Sleep timer off"); return }
        let m = min(minutes, 24 * 60)
        let work = DispatchWorkItem { [weak self] in
            self?.sleepWork = nil
            self?.sleepAt = nil
            log("Sleep timer: going to sleep")
            MacActions.sleep()
        }
        sleepWork = work
        sleepAt = Date().addingTimeInterval(TimeInterval(m * 60))
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(m * 60), execute: work)
        log("Sleep timer: \(m) min")
    }

    /// Seconds until the sleep timer goes off, or 0 when it's off.
    fileprivate var sleepSecondsLeft: Int { sleepAt.map { max(0, Int($0.timeIntervalSinceNow.rounded())) } ?? 0 }

    fileprivate func startStream(for s: Session) {
        let display = s.displayID
        Input.shared.queue.async { Input.shared.bounds = CGDisplayBounds(display) }
        guard !s.remote, !s.awaitingDisplay else { return }
        waitingForKey = false
        keyRequested = false
        // Without permission, asking ScreenCaptureKit would pop a system prompt on the Mac mid-session; the menu's
        // Allow button is the place for that.
        guard CGPreflightScreenCaptureAccess() else {
            s.send(["t": "error", "msg": "Reach needs Screen Recording permission. On the Mac: open Reach in the menu bar and click Allow next to Screen Recording."])
            return
        }
        Task {
            do {
                try await streamer.start(display: display, quality: s.quality, jpeg: s.jpeg,
                                         audio: s.audio && Settings.shared.allowSound && !useTap(for: s))
                DispatchQueue.main.async {
                    // Remote only was turned on while the capture was starting.
                    if s.remote, self.active === s { self.streamer.stop() } else { self.applySound(for: s) }
                }
            } catch {
                let msg = CGPreflightScreenCaptureAccess()
                    ? "Couldn't capture the screen: \(error.localizedDescription)"
                    : "Reach needs Screen Recording permission. On the Mac: System Settings › Privacy & Security › Screen & System Audio Recording."
                DispatchQueue.main.async { s.send(["t": "error", "msg": msg]) }
            }
        }
    }

    /// Remote only on: stop capturing the screen and sound, so protected video plays on the Mac. Off: stream again.
    fileprivate func applyRemote(for s: Session) {
        guard active === s else { return }
        if s.remote {
            streamer.stop()
            stopTap()
            log("\(s.name): remote only, the screen isn't captured")
        } else {
            startStream(for: s)
        }
    }

    private func wireStreamer() {
        streamer.onConfig = { [weak self] cfg in
            guard let self, let ws = self.sink.value else { return }
            self.codec.value = cfg.codec
            ws.send(json: ["t": "vcfg", "codec": cfg.codec, "w": cfg.width, "h": cfg.height,
                           "desc": cfg.description?.base64EncodedString() ?? ""])
        }
        streamer.onVideo = { [weak self] data, key, pts in
            guard let self, let ws = self.sink.value else { return }
            let backlog = ws.pendingBytes
            // On a slow link, skip frames rather than fall behind; restart from a keyframe once it clears. The limit is
            // about 0.4 s of video (it was 1.5 MB, up to 2 s behind at Normal): past that, the picture lags the Mac.
            let limit = max(400_000, self.streamer.bitrateNow / 8 * 4 / 10)
            let drop = backlog > limit || (self.waitingForKey && !key)
            self.streamer.reportNetwork(backlog: backlog, dropped: drop)
            if drop {
                self.waitingForKey = true
                if backlog < 300_000 && !self.keyRequested {
                    self.keyRequested = true
                    self.streamer.requestKeyFrame()
                }
                return
            }
            if key { self.waitingForKey = false; self.keyRequested = false }
            let type: UInt8 = self.codec.value == "jpeg" ? 2 : 1
            ws.send(binary: Self.frame(type: type, key: key, ts: pts, data: data))
        }
        streamer.onAudio = { [weak self] data in self?.sendAudio(data) }
        Input.shared.onCrossDisplay = { [weak self] id in DispatchQueue.main.async { self?.active?.showDisplay(id) } }
        streamer.onError = { [weak self] msg in
            DispatchQueue.main.async { self?.active?.send(["t": "error", "msg": msg]) }
        }
    }

    private func sendAudio(_ data: Data) {
        // The last word: with "Play Mac sound on the device" off, no sound leaves the Mac, whatever is still capturing.
        guard Settings.shared.allowSound, let ws = sink.value, ws.pendingBytes < 600_000 else { return }
        ws.send(binary: Self.frame(type: 3, key: false, ts: 0, data: data))
    }

    // MARK: Mac sound

    /// Set when macOS refused the quiet-Mac tap this run, so sound falls back to playing in both places.
    private var tapRefused = false

    /// Whether this session's sound should come from the tap that keeps the Mac quiet.
    func useTap(for s: Session) -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        return s.audio && Settings.shared.allowSound && Settings.shared.keepMacQuiet && !tapRefused
    }

    /// Starts or stops the quiet-Mac tap to match the session; ScreenCaptureKit carries the sound otherwise.
    fileprivate func applySound(for s: Session) {
        guard #available(macOS 14.2, *), active === s else { return }
        if useTap(for: s) && !s.remote {
            guard !MacAudioTap.shared.running else { return }
            do {
                try MacAudioTap.shared.start { [weak self] data in self?.sendAudio(data) }
            } catch {
                log("mac sound: tap failed:", error.localizedDescription)
                tapRefused = true
                s.toast("Playing here and on the Mac: \(error.localizedDescription)")
                Task { await streamer.setAudio(true) }
            }
        } else {
            MacAudioTap.shared.stop()
        }
    }

    /// A sound setting changed in the menu: stop or start the live session's sound, and try the quiet-Mac tap again.
    func soundSettingChanged(announce: Bool = false) {
        tapRefused = false
        guard let s = active else { return }
        if announce && s.audio { s.toast(Settings.shared.allowSound ? "The Mac turned its sound back on" : "The Mac turned off its sound here") }
        let tap = useTap(for: s)
        Task { await streamer.setAudio(s.audio && Settings.shared.allowSound && !tap) }
        applySound(for: s)
    }

    private func stopTap() {
        if #available(macOS 14.2, *) { MacAudioTap.shared.stop() }
    }

    static func frame(type: UInt8, key: Bool, ts: UInt32, data: Data) -> Data {
        var out = Data(capacity: data.count + 6)
        out.append(type)
        out.append(key ? 1 : 0)
        out.append(UInt8(ts >> 24 & 0xFF)); out.append(UInt8(ts >> 16 & 0xFF))
        out.append(UInt8(ts >> 8 & 0xFF)); out.append(UInt8(ts & 0xFF))
        out.append(data)
        return out
    }

    // MARK: Cursor

    private var lastCursor = CGPoint(x: -1, y: -1)
    private var lastCursorSent = Date.distantPast
    private var lastSentSeq = -1

    private func startCursor() {
        stopCursor()
        let t = DispatchSource.makeTimerSource(queue: netQueue)
        t.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.cursorTick() }
        t.resume()
        cursorTimer = t
        lastCursorPNG = nil
        cursorImageTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.cursorImageTick() }
        cursorImageTick()
    }

    private func stopCursor() {
        cursorTimer?.cancel(); cursorTimer = nil
        cursorImageTimer?.invalidate(); cursorImageTimer = nil
    }

    private func cursorTick() {
        guard let ws = sink.value else { return }
        let seq = lastSeq.value
        let placed = Input.shared.placed.value
        // Right after Reach moves the pointer the system still reports where it was; report where Reach put it.
        let p = Date().timeIntervalSince(placed.at) < 0.3 ? placed.p : (CGEvent(source: nil)?.location ?? .zero)
        let now = Date()
        guard p != lastCursor || seq != lastSentSeq || now.timeIntervalSince(lastCursorSent) > 1 else { return }
        lastCursor = p
        lastSentSeq = seq
        lastCursorSent = now
        let b = Input.shared.bounds
        let nx = (p.x - b.minX) / b.width, ny = (p.y - b.minY) / b.height
        let visible = b.contains(p)
        ws.send(text: String(format: "{\"t\":\"cur\",\"x\":%.5f,\"y\":%.5f,\"s\":%d,\"v\":%d}", nx, ny, seq, visible ? 1 : 0))
    }

    private func cursorImageTick() {
        guard let ws = sink.value, let cursor = NSCursor.currentSystem else { return }
        let img = cursor.image
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        guard png != lastCursorPNG else { return }
        lastCursorPNG = png
        let hs = cursor.hotSpot
        ws.send(json: ["t": "curimg", "png": png.base64EncodedString(), "hx": hs.x, "hy": hs.y,
                       "w": img.size.width, "h": img.size.height])
    }

    // MARK: Clipboard

    private func sendClipboard(_ item: Clipboard.Item) {
        guard let s = active else { return }
        switch item {
        case .text(let t): s.send(["t": "clip", "text": t])
        case .image(let d): s.send(["t": "clip", "img": d.base64EncodedString()])
        }
    }

    // MARK: Helpers for sessions

    fileprivate func noteSeq(_ s: Int) { lastSeq.value = s }

    fileprivate func icons(for paths: [String], reply: @escaping ([String: String]) -> Void) {
        workQueue.async {
            var out: [String: String] = [:]
            for p in paths.prefix(60) {
                if let cached = DispatchQueue.main.sync(execute: { self.iconCache[p] }) { out[p] = cached; continue }
                if let b64 = MacActions.icon(path: p, size: 96) {
                    out[p] = b64
                    DispatchQueue.main.async { self.iconCache[p] = b64 }
                }
            }
            reply(out)
        }
    }

    fileprivate var work: DispatchQueue { workQueue }
}

// MARK: - Session

/// One phone's connection. Pointer and key messages go straight to the input queue; everything else runs on main.
final class Session: WebSocketDelegate {
    let ws: WebSocket
    let ip: String
    private weak var server: ReachServer?
    private(set) var name = "Device"
    fileprivate var awaitingDisplay = false  // an extra display is being added; the picture starts on it
    private(set) var deviceID: String?
    private let isActive = Locked(false)
    private(set) var wasKicked = false
    var displayID: CGDirectDisplayID = CGMainDisplayID()
    var quality: ScreenStreamer.Quality = .auto
    var jpeg = false
    var audio = false
    /// Remote only: the phone works as a remote and the screen isn't captured. Protected video (the Apple TV app,
    /// Netflix in Safari…) goes black on the Mac while anything captures the screen, so this lets it play.
    var remote = false
    /// The last screenshot, kept so the phone can then copy or save it on the Mac.
    private var lastShot: (png: Data, name: String)?
    private var shooting = false
    private var lastLocked: Bool?

    init(ws: WebSocket, server: ReachServer, ip: String) {
        self.ws = ws
        self.server = server
        self.ip = ip
    }

    func send(_ obj: [String: Any]) { ws.send(json: obj) }
    func toast(_ msg: String) { send(["t": "toast", "msg": msg]) }

    func kick(reason: String) {
        wasKicked = true
        send(["t": "kicked", "msg": reason])
        ws.queue.asyncAfter(deadline: .now() + 0.3) { self.ws.close() }
    }

    func checkLocked() {
        let locked = MacActions.isLocked
        if locked != lastLocked {
            lastLocked = locked
            send(["t": "state", "locked": locked])
            if !locked { server?.streamer.requestKeyFrame() }
        }
    }

    /// The app in front, for the phone's per-app shortcuts. Reach itself (its menu, a pairing prompt) doesn't count.
    static func frontInfo(_ a: NSRunningApplication?) -> [String: Any]? {
        guard let a, let id = a.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return nil }
        return ["app": id, "appName": a.localizedName ?? id]
    }

    /// Shows another display: picked on the phone, or the pointer was pushed onto it.
    func showDisplay(_ id: CGDirectDisplayID, force: Bool = false) {
        guard force || id != displayID else { return }
        displayID = id
        if displayID != VirtualDisplay.shared.displayID { DisplayDimmer.shared.restore() }
        server?.startStream(for: self)
        sendWelcome()
    }

    func sendWelcome() {
        isActive.value = true
        let displays = MacActions.displays()
        if !displays.contains(where: { $0.id == displayID }) { displayID = CGMainDisplayID() }
        let s = Settings.shared
        send([
            "t": "welcome", "mac": ReachServer.macName, "displays": displays.map(\.json), "displayId": Int(displayID),
            "control": s.allowControl && Input.trusted, "controlAllowed": s.allowControl, "accessibility": Input.trusted,
            "clipboard": s.shareClipboard, "sound": s.allowSound, "password": MacPassword.isSaved,
            "natural": UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true,
            "gestures": MacActions.trackpadGestures(),
            "layout": KeyLayout.shared.layoutName, "locked": MacActions.isLocked,
            "micInstalled": PhoneMic.shared.deviceVisible, "sleepIn": server?.sleepSecondsLeft ?? 0,
            // Lets a page left open across an update notice that the Mac now serves a newer one, and reload.
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
        ].merging(Self.frontInfo(MacActions.frontApp) ?? [:]) { $1 })
        lastLocked = MacActions.isLocked
    }

    // MARK: WebSocketDelegate (network queue)

    /// Binary from the phone: its microphone. Byte 0 is the type (5), then 16-bit 24 kHz mono samples.
    private let micOn = Locked(false)
    /// The Mac turned off control: the phone stops being its microphone.
    func micStopped() {
        micOn.value = false
        send(["t": "mic", "on": false, "state": "noControl"])
    }

    func webSocket(_ ws: WebSocket, binary: Data) {
        guard isActive.value, micOn.value, binary.count > 1, binary.first == 5 else { return }
        PhoneMic.shared.push(binary.dropFirst())
    }

    func webSocketClosed(_ ws: WebSocket) {
        isActive.value = false
        DispatchQueue.main.async { self.server?.sessionClosed(self) }
    }

    func webSocket(_ ws: WebSocket, text: String) {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let t = obj["t"] as? String else { return }
        if t == "ping" { send(["t": "pong", "ts": obj["ts"] ?? 0]); return }
        if t == "hello" { DispatchQueue.main.async { self.hello(obj) }; return }
        guard isActive.value else {
            if t == "takeover" { DispatchQueue.main.async { if self.deviceID != nil { self.server?.sessionReady(self, takeover: true) } } }
            return
        }
        if handleInput(t, obj) { return }
        DispatchQueue.main.async { self.handleControl(t, obj) }
    }

    private func hello(_ obj: [String: Any]) {
        guard let token = obj["token"] as? String, let device = Pairing.shared.device(forToken: token) else {
            send(["t": "auth", "msg": "This device isn't paired with this Mac any more. Pair it again with the code in Reach's menu."])
            ws.queue.asyncAfter(deadline: .now() + 0.3) { self.ws.close() }
            return
        }
        guard Settings.shared.sharing else { send(["t": "error", "msg": "Sharing is turned off on the Mac."]); return }
        deviceID = device.id
        name = (obj["name"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(60)) } ?? device.name
        if let q = obj["quality"] as? String, let qq = ScreenStreamer.Quality(rawValue: q) { quality = qq }
        jpeg = (obj["h264"] as? Bool) == false
        audio = (obj["audio"] as? Bool) ?? false
        remote = (obj["remote"] as? Bool) ?? false
        if let d = obj["display"] as? Int, d > 0 { displayID = CGDirectDisplayID(d) }
        server?.sessionReady(self, takeover: (obj["takeover"] as? Bool) ?? false)
    }

    // MARK: Input (network queue → input queue)

    private func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
    private func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    /// Returns true if `t` was a pointer or keyboard message.
    private func handleInput(_ t: String, _ o: [String: Any]) -> Bool {
        let inputTypes: Set<String> = ["mv", "ma", "btn", "click", "sc", "key", "char", "mod", "text", "bs", "media", "release"]
        guard inputTypes.contains(t) else { return false }
        guard Settings.shared.allowControl else { return true }
        let input = Input.shared
        let seq = o["s"] as? Int
        input.queue.async { [self] in
            // Count a move as done only once it's posted, so the phone never drops its guess for a move the Mac hasn't made.
            defer { if let seq { server?.noteSeq(seq) } }
            switch t {
            case "mv": input.moveBy(dx: num(o["dx"]), dy: num(o["dy"]))
            case "ma": input.moveTo(nx: num(o["x"]), ny: num(o["y"]))
            case "btn": input.button(int(o["b"]), down: (o["d"] as? Bool) ?? false, clicks: max(1, int(o["n"])))
            case "click":
                if o["x"] != nil { input.moveTo(nx: num(o["x"]), ny: num(o["y"])); usleep(8000) }
                input.click(int(o["b"]), clicks: max(1, int(o["n"])))
            case "sc": input.scroll(dx: num(o["dx"]), dy: num(o["dy"]), phase: int(o["ph"]), momentum: int(o["mph"]))
            case "key":
                let mods = (o["mods"] as? [String]) ?? []
                input.key(CGKeyCode(int(o["code"])), mods: mods, down: o["d"] as? Bool)
            case "char": input.press(char: (o["c"] as? String) ?? "", mods: (o["mods"] as? [String]) ?? [])
            case "mod": input.modifier((o["k"] as? String) ?? "", down: (o["d"] as? Bool) ?? false)
            case "text":
                input.type(text: (o["s"] as? String) ?? "", softBreaks: (o["soft"] as? Bool) == true)
                if (o["ret"] as? Bool) == true { input.key(36) }
            case "bs": input.backspace(int(o["n"]))
            case "media": input.media((o["k"] as? String) ?? "")
            case "release": input.releaseAllKeys()
            default: break
            }
        }
        return true
    }

    // MARK: Control (main thread)

    private func handleControl(_ t: String, _ o: [String: Any]) {
        guard let server else { return }
        let control = Settings.shared.allowControl
        switch t {
        case "kf":
            server.streamer.requestKeyFrame()
        case "remote":
            remote = (o["on"] as? Bool) ?? false
            server.applyRemote(for: self)
        case "quality":
            if let q = o["q"] as? String, let qq = ScreenStreamer.Quality(rawValue: q) { quality = qq }
            server.startStream(for: self)
        case "display":
            showDisplay(CGDirectDisplayID(int(o["id"])), force: true)
        case "audio":
            audio = (o["on"] as? Bool) ?? false
            let on = audio && Settings.shared.allowSound
            let tap = server.useTap(for: self)
            Task { await server.streamer.setAudio(on && !tap) }
            server.applySound(for: self)
            if audio && !Settings.shared.allowSound { toast("Sound is turned off in Reach on the Mac") }
        case "vdisp":
            if (o["on"] as? Bool) == true {
                if let id = VirtualDisplay.shared.create(width: int(o["w"]), height: int(o["h"])) {
                    // Until it's ready, nothing else starts the picture: leaving remote mode would otherwise show
                    // the main display for a moment first.
                    awaitingDisplay = true
                    // Give macOS a moment to arrange the new display before capturing it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        self.awaitingDisplay = false
                        self.displayID = id
                        server.startStream(for: self)
                        self.sendWelcome()
                        if Settings.shared.darkenOthers { DisplayDimmer.shared.dim(except: id) }
                    }
                } else {
                    toast("Couldn't add the extra display on this Mac")
                }
            } else {
                DisplayDimmer.shared.restore()
                VirtualDisplay.shared.destroy()
                displayID = CGMainDisplayID()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    server.startStream(for: self)
                    self.sendWelcome()
                }
            }
        case "sys":
            let a = (o["a"] as? String) ?? ""
            switch a {
            case "lock": MacActions.lock()
            case "sleep": MacActions.sleep()
            case "displaysleep": MacActions.displaySleep()
            case "wake": MacActions.wakeDisplay()
            case "unlock":
                MacActions.unlock { r in
                    switch r {
                    case .ok: self.toast("Unlocking…")
                    case .notLocked: self.toast("The Mac isn't locked")
                    case .noPassword: self.send(["t": "error", "msg": "Save your Mac password in Reach's menu on the Mac to unlock from the phone."])
                    case .untypeable: self.toast("Your password has characters the keyboard layout can't type")
                    case .noAccess: self.toast("Reach needs Accessibility permission on the Mac")
                    }
                }
            default:
                log("system action \(a)" + (control ? "" : " ignored: control is off") + (Input.trusted ? "" : " (no Accessibility permission)"))
                if control { MacActions.system(a) }
            }
        case "mic":
            let want = o["on"] as? Bool ?? false
            // A voice can control the Mac (Voice Control, Siri), so with control off the phone can't be its microphone.
            if want && !control { micStopped(); break }
            let r = server.setMic(want, for: self)
            micOn.value = want && r == .on
            var reply: [String: Any] = ["t": "mic", "on": micOn.value, "state": want ? r.rawValue : "off"]
            if want && r == .on { reply["asDefault"] = Settings.shared.phoneMicAsDefault }
            send(reply)
        case "shot":
            guard !shooting else { break }
            shooting = true
            let display = displayID
            Task {
                let png = try? await Screenshot.take(display: display)
                DispatchQueue.main.async {
                    self.shooting = false
                    guard let png else {
                        self.send(["t": "error", "msg": "Couldn't take a screenshot. Check that Reach has Screen Recording permission on the Mac."])
                        return
                    }
                    let name = Screenshot.name()
                    self.lastShot = (png, name)
                    self.send(["t": "shot", "img": png.base64EncodedString(), "name": name,
                               "folder": FileManager.default.displayName(atPath: Screenshot.folder.path)])
                }
            }
        case "shotkeep":
            guard let shot = lastShot else { toast("Take the screenshot again"); break }
            if (o["a"] as? String) == "file" {
                if let url = try? Screenshot.save(shot.png, name: shot.name) {
                    toast("Saved on the Mac in \(FileManager.default.displayName(atPath: url.deletingLastPathComponent().path))")
                } else {
                    toast("Couldn't save it on the Mac")
                }
            } else {
                Clipboard.shared.setImage(shot.png)
                toast("Copied on the Mac")
            }
        case "clip":
            if let text = o["text"] as? String {
                Clipboard.shared.setText(text)
                if (o["paste"] as? Bool) == true && control { Input.shared.queue.async { Input.shared.press(char: "v", mods: ["cmd"]) } }
            } else if let b64 = o["img"] as? String, let data = Data(base64Encoded: b64) {
                Clipboard.shared.setImage(data)
            }
        case "clipget":
            if !Clipboard.canRead {
                send(["t": "clip", "text": "", "asked": true, "blocked": true])
            } else if let item = Clipboard.shared.current() {
                switch item {
                case .text(let s): send(["t": "clip", "text": s, "asked": true])
                case .image(let d): send(["t": "clip", "img": d.base64EncodedString(), "asked": true])
                }
            } else {
                send(["t": "clip", "text": "", "asked": true])
            }
        case "apps":
            server.work.async {
                let apps = MacActions.installedApps()
                let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                let list = apps.map { ["n": $0.name, "p": $0.path, "id": $0.bundleID, "r": running.contains($0.bundleID)] as [String: Any] }
                self.send(["t": "apps", "list": list, "front": MacActions.frontApp?.bundleIdentifier ?? ""])
            }
        case "icons":
            let paths = (o["paths"] as? [String]) ?? []
            server.icons(for: paths) { map in self.send(["t": "icons", "map": map]) }
        case "open":
            if control, let p = o["path"] as? String, p.hasSuffix(".app") { MacActions.openApp(path: p) }
        case "menus":
            server.work.async {
                if let r = MacActions.menuCommands() {
                    let items = r.items.map { ["p": $0.path, "k": $0.shortcut, "e": $0.enabled] as [String: Any] }
                    self.send(["t": "menus", "app": r.app, "id": r.bundleID, "items": items])
                } else {
                    self.send(["t": "menus", "app": MacActions.frontApp?.localizedName ?? "", "items": [], "err": Input.trusted ? "none" : "access"])
                }
            }
        case "menurun":
            guard control, let path = o["path"] as? [String] else { return }
            server.work.async {
                if !MacActions.runMenu(path: path) { self.toast("Couldn't run \(path.last ?? "that")") }
            }
        case "win":
            guard control else { return }
            let a = (o["a"] as? String) ?? ""
            let target = displayID
            server.work.async {
                let r = MacActions.window(a, target: target)
                if r != .ok {
                    let msg = r == .noWindow ? "No window to move" : r == .cantMove ? "That window can't be moved" : "Reach needs Accessibility permission"
                    self.toast(msg)
                }
            }
        case "sleeptimer":
            server.setSleepTimer(minutes: int(o["min"]))
            send(["t": "sleeptimer", "in": server.sleepSecondsLeft])
        case "takeover":
            break
        default:
            break
        }
    }
}
