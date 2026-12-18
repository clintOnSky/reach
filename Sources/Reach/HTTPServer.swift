import CryptoKit
import Foundation
import Network
import Security

/// A small HTTP/1.1 server with WebSocket upgrade, on Network.framework, with optional TLS.
/// It serves the phone app's files, a few JSON endpoints and the control WebSocket.
final class HTTPServer {
    let port: UInt16
    private var listener: NWListener?
    private let queue: DispatchQueue
    private let handler: (HTTPRequest, HTTPConnection) -> Void
    private let identity: SecIdentity?
    var onFailure: ((Error) -> Void)?

    init(port: UInt16, identity: SecIdentity?, label: String, handler: @escaping (HTTPRequest, HTTPConnection) -> Void) {
        self.port = port
        self.identity = identity
        self.handler = handler
        self.queue = DispatchQueue(label: "reach.http.\(label)")
    }

    /// Advertised over Bonjour when set. Besides letting the network see Reach, it lets a Bonjour Sleep Proxy
    /// (an Apple TV or HomePod) hold this port while the Mac sleeps and wake the Mac when the phone connects.
    var bonjour: (name: String, type: String)?

    func start() throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let params: NWParameters
        if let identity, let secId = sec_identity_create(identity) {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secId)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            params = NWParameters(tls: tls, tcp: tcp)
        } else {
            params = NWParameters(tls: nil, tcp: tcp)
        }
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        if let bonjour { l.service = NWListener.Service(name: bonjour.name, type: bonjour.type) }
        l.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            HTTPConnection(conn, queue: self.queue, handler: self.handler).start()
        }
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let err):
                log("listener \(self?.port ?? 0) failed:", err)
                self?.onFailure?(err)
            case .ready:
                self?.onReady?()
            default: break
            }
        }
        l.start(queue: queue)
        listener = l
    }

    var onReady: (() -> Void)?

    /// Stops listening. `done` runs (on the main queue) once the port has really been let go, so a
    /// new server can take it.
    func stop(then done: (() -> Void)? = nil) {
        onFailure = nil; onReady = nil
        guard let l = listener else { if let done { DispatchQueue.main.async(execute: done) }; return }
        listener = nil
        l.stateUpdateHandler = { state in
            switch state {
            case .cancelled, .failed: if let done { DispatchQueue.main.async(execute: done) }
            default: break
            }
        }
        l.cancel()
    }
}

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var remoteIP: String

    var contentLength: Int { Int(headers["content-length"] ?? "") ?? 0 }
    var bearerToken: String? {
        guard let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") else { return query["token"] }
        return String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
    }
}

final class HTTPConnection {
    let conn: NWConnection
    let queue: DispatchQueue
    private let handler: (HTTPRequest, HTTPConnection) -> Void
    private var buffer = Data()
    private var bodyRemaining = 0
    private var bodyChunk: ((Data) -> Bool)?
    private var bodyDone: (() -> Void)?
    private var waitingForResponse = false
    private(set) var webSocket: WebSocket?
    private var closed = false

    init(_ conn: NWConnection, queue: DispatchQueue, handler: @escaping (HTTPRequest, HTTPConnection) -> Void) {
        self.conn = conn
        self.queue = queue
        self.handler = handler
    }

    var remoteIP: String {
        if case .hostPort(let host, _) = conn.endpoint {
            switch host {
            case .ipv4(let a): return "\(a)"
            case .ipv6(let a): return "\(a)"
            case .name(let n, _): return n
            @unknown default: return "?"
            }
        }
        return "?"
    }

    func start() {
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.teardown()
            default: break
            }
        }
        conn.start(queue: queue)
        receive()
    }

    private func teardown() {
        guard !closed else { return }
        closed = true
        webSocket?.connectionClosed()
    }

    private func receive() {
        // The pending read holds this connection alive (nothing else does) until the socket ends.
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                if let ws = self.webSocket { ws.feed(data) } else { self.buffer.append(data); self.process() }
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            self.receive()
        }
    }

    private func process() {
        while !closed {
            if bodyRemaining > 0 {
                guard !buffer.isEmpty else { return }
                let n = min(bodyRemaining, buffer.count)
                let chunk = buffer.prefix(n)
                buffer.removeFirst(n)
                bodyRemaining -= n
                if let sink = bodyChunk, !sink(Data(chunk)) {
                    respond(413, json: ["error": "Couldn't save that"])
                    close()
                    return
                }
                if bodyRemaining == 0 {
                    let done = bodyDone
                    bodyChunk = nil
                    bodyDone = nil
                    done?()
                }
                continue
            }
            if waitingForResponse || webSocket != nil { return }
            guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > 64 * 1024 { close() }
                return
            }
            let head = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex..<headEnd.upperBound)
            guard let req = parse(head) else { close(); return }
            waitingForResponse = true
            bodyRemaining = 0
            handler(req, self)
            if req.contentLength > 0 && bodyChunk == nil && bodyRemaining == 0 && webSocket == nil {
                // The handler answered without reading the body: drop it.
                bodyRemaining = req.contentLength
                bodyChunk = { _ in true }
                bodyDone = {}
            }
        }
    }

    private func parse(_ head: String) -> HTTPRequest? {
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let target = String(first[1])
        var path = target
        var query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            for pair in target[target.index(after: q)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                let v = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "") : ""
                query[k] = v
            }
        }
        return HTTPRequest(method: String(first[0]), path: path.removingPercentEncoding ?? path, query: query,
                           headers: headers, remoteIP: remoteIP)
    }

    /// Streams the request body to `chunk` (return false to abort), then calls `done`.
    func readBody(_ req: HTTPRequest, chunk: @escaping (Data) -> Bool, done: @escaping () -> Void) {
        bodyRemaining = req.contentLength
        bodyChunk = chunk
        bodyDone = done
        if bodyRemaining == 0 { bodyChunk = nil; bodyDone = nil; done() }
    }

    func readWholeBody(_ req: HTTPRequest, max: Int = 1 << 20, done: @escaping (Data?) -> Void) {
        guard req.contentLength <= max else { done(nil); return }
        var body = Data()
        readBody(req, chunk: { body.append($0); return true }, done: { done(body) })
    }

    func respond(_ status: Int, headers: [String: String] = [:], body: Data = Data()) {
        var h = headers
        h["Content-Length"] = "\(body.count)"
        h["Connection"] = h["Connection"] ?? "keep-alive"
        h["Cache-Control"] = h["Cache-Control"] ?? "no-store"
        h["X-Content-Type-Options"] = "nosniff"
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (k, v) in h { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in })
        waitingForResponse = false
        queue.async { [weak self] in self?.process() }
    }

    func respond(_ status: Int, json: Any, headers: [String: String] = [:]) {
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        var h = headers
        h["Content-Type"] = "application/json"
        respond(status, headers: h, body: data)
    }

    func upgradeToWebSocket(_ req: HTTPRequest) -> WebSocket? {
        guard let key = req.headers["sec-websocket-key"], req.headers["upgrade"]?.lowercased() == "websocket" else {
            respond(400, body: Data("Expected a WebSocket".utf8))
            return nil
        }
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        let ws = WebSocket(conn: conn, queue: queue, owner: self)
        webSocket = ws
        waitingForResponse = false
        if !buffer.isEmpty { let rest = buffer; buffer.removeAll(); queue.async { ws.feed(rest) } }
        return ws
    }

    func close() {
        conn.cancel()
        teardown()
    }

    static func reason(_ s: Int) -> String {
        switch s {
        case 200: return "OK"
        case 204: return "No Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 429: return "Too Many Requests"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }
}

protocol WebSocketDelegate: AnyObject {
    func webSocket(_ ws: WebSocket, text: String)
    func webSocket(_ ws: WebSocket, binary: Data)
    func webSocketClosed(_ ws: WebSocket)
}

/// RFC 6455 framing over the upgraded connection.
final class WebSocket {
    private let conn: NWConnection
    let queue: DispatchQueue
    weak var delegate: WebSocketDelegate?
    private weak var owner: HTTPConnection?
    private var buffer = Data()
    private var fragments = Data()
    private var fragmentOpcode: UInt8 = 0
    private var isClosed = false
    private let lock = NSLock()
    private var _pendingBytes = 0
    /// Bytes handed to the network that it hasn't taken yet. Video uses it to skip frames when the link is slow.
    var pendingBytes: Int { lock.lock(); defer { lock.unlock() }; return _pendingBytes }

    init(conn: NWConnection, queue: DispatchQueue, owner: HTTPConnection) {
        self.conn = conn
        self.queue = queue
        self.owner = owner
    }

    func feed(_ data: Data) {
        buffer.append(data)
        while let frame = nextFrame() {
            handle(opcode: frame.opcode, fin: frame.fin, payload: frame.payload)
            if isClosed { return }
        }
    }

    private func nextFrame() -> (fin: Bool, opcode: UInt8, payload: Data)? {
        let b = [UInt8](buffer.prefix(14))
        guard b.count >= 2 else { return nil }
        let fin = b[0] & 0x80 != 0
        let opcode = b[0] & 0x0F
        let masked = b[1] & 0x80 != 0
        var len = Int(b[1] & 0x7F)
        var offset = 2
        if len == 126 {
            guard b.count >= 4 else { return nil }
            len = Int(b[2]) << 8 | Int(b[3]); offset = 4
        } else if len == 127 {
            guard b.count >= 10 else { return nil }
            len = 0
            for i in 2..<10 { len = len << 8 | Int(b[i]) }
            offset = 10
        }
        guard len <= 64 << 20 else { close(); return nil }
        let maskLen = masked ? 4 : 0
        guard buffer.count >= offset + maskLen + len else { return nil }
        let start = buffer.startIndex
        var payload = Data(buffer[(start + offset + maskLen)..<(start + offset + maskLen + len)])
        if masked {
            let mask = [UInt8](buffer[(start + offset)..<(start + offset + 4)])
            payload.withUnsafeMutableBytes { raw in
                let p = raw.bindMemory(to: UInt8.self)
                for i in 0..<p.count { p[i] ^= mask[i & 3] }
            }
        }
        buffer.removeSubrange(start..<(start + offset + maskLen + len))
        if buffer.isEmpty { buffer = Data() }
        return (fin, opcode, payload)
    }

    private func handle(opcode: UInt8, fin: Bool, payload: Data) {
        switch opcode {
        case 0x0:
            fragments.append(payload)
            if fin { deliver(opcode: fragmentOpcode, payload: fragments); fragments = Data() }
        case 0x1, 0x2:
            if fin { deliver(opcode: opcode, payload: payload) } else { fragmentOpcode = opcode; fragments = payload }
        case 0x8:
            close()
        case 0x9:
            send(opcode: 0xA, payload: payload)
        default:
            break
        }
    }

    private func deliver(opcode: UInt8, payload: Data) {
        if opcode == 0x1 { delegate?.webSocket(self, text: String(decoding: payload, as: UTF8.self)) } else { delegate?.webSocket(self, binary: payload) }
    }

    func send(text: String) { send(opcode: 0x1, payload: Data(text.utf8)) }
    func send(binary: Data) { send(opcode: 0x2, payload: binary) }

    func send(json: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        send(opcode: 0x1, payload: data)
    }

    private func send(opcode: UInt8, payload: Data) {
        if isClosed { return }
        var frame = Data(capacity: payload.count + 10)
        frame.append(0x80 | opcode)
        let n = payload.count
        if n < 126 { frame.append(UInt8(n)) } else if n < 65536 {
            frame.append(126); frame.append(UInt8(n >> 8)); frame.append(UInt8(n & 0xFF))
        } else {
            frame.append(127)
            for i in (0..<8).reversed() { frame.append(UInt8((n >> (i * 8)) & 0xFF)) }
        }
        frame.append(payload)
        let size = frame.count
        lock.lock(); _pendingBytes += size; lock.unlock()
        conn.send(content: frame, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self._pendingBytes -= size; self.lock.unlock()
        })
    }

    /// Sends a close frame after anything already queued (like a "kicked" message), then ends the connection.
    func close() {
        guard !isClosed else { return }
        send(opcode: 0x8, payload: Data([0x03, 0xE8])) // 1000: normal closure
        isClosed = true
        let conn = self.conn
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
        queue.asyncAfter(deadline: .now() + 2) { conn.cancel() } // a phone that stopped reading
        delegate?.webSocketClosed(self)
    }

    fileprivate func connectionClosed() {
        guard !isClosed else { return }
        isClosed = true
        delegate?.webSocketClosed(self)
    }
}

