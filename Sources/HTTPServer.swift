// Hangar: a small HTTP/1.1 server bound to the loopback interface, with keep-alive, byte ranges and ETags.
import Foundation
import Network

struct HTTPRequest {
    let method: String
    let target: String
    let path: String
    let query: String
    let headers: [String: String]
}

struct HTTPResponse {
    enum Body { case none, data(Data), file(URL, Int64) }
    var status: Int
    var headers: [(String, String)] = []
    var body: Body = .none
    var etag: String?

    static func text(_ status: Int, _ s: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: .data(Data(s.utf8)))
    }

    static func redirect(_ location: String, status: Int = 302) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Location", location)])
    }
}

enum MIME {
    static let types: [String: String] = [
        "html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
        "mjs": "text/javascript; charset=utf-8", "cjs": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8",
        "json": "application/json; charset=utf-8", "map": "application/json; charset=utf-8", "webmanifest": "application/manifest+json",
        "txt": "text/plain; charset=utf-8", "md": "text/plain; charset=utf-8", "csv": "text/csv; charset=utf-8", "xml": "application/xml",
        "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "avif": "image/avif", "ico": "image/x-icon", "bmp": "image/bmp", "ktx2": "image/ktx2", "basis": "application/octet-stream",
        "hdr": "application/octet-stream", "exr": "application/octet-stream", "wasm": "application/wasm",
        "glb": "model/gltf-binary", "gltf": "model/gltf+json", "bin": "application/octet-stream", "obj": "text/plain", "fbx": "application/octet-stream",
        "drc": "application/octet-stream", "vrm": "model/gltf-binary", "usdz": "model/vnd.usdz+zip",
        "mp3": "audio/mpeg", "ogg": "audio/ogg", "oga": "audio/ogg", "opus": "audio/ogg", "wav": "audio/wav", "m4a": "audio/mp4", "aac": "audio/aac",
        "flac": "audio/flac", "mp4": "video/mp4", "m4v": "video/mp4", "webm": "video/webm", "mov": "video/quicktime",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf", "pdf": "application/pdf", "zip": "application/zip",
        "gz": "application/gzip", "frag": "text/plain", "vert": "text/plain", "glsl": "text/plain", "wgsl": "text/plain", "onnx": "application/octet-stream",
    ]

    static func type(_ ext: String) -> String { types[ext.lowercased()] ?? "application/octet-stream" }
}

final class HTTPServer {
    let port: Int
    private let handler: (HTTPRequest) async -> HTTPResponse
    private var listener: NWListener?
    private let queue: DispatchQueue

    init(port: Int, handler: @escaping (HTTPRequest) async -> HTTPResponse) {
        self.port = port
        self.handler = handler
        queue = DispatchQueue(label: "hangar.http.\(port)", qos: .userInitiated)
    }

    func start() async -> Bool {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)), let l = try? NWListener(using: params, on: nwPort) else { return false }
        listener = l
        let handler = self.handler, queue = self.queue
        l.newConnectionHandler = { conn in HTTPConnection(conn, queue: queue, handler: handler).start() }
        return await withCheckedContinuation { cont in
            var resumed = false
            l.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed { resumed = true; cont.resume(returning: true) }
                case .failed, .cancelled:
                    if !resumed { resumed = true; cont.resume(returning: false) }
                default: break
                }
            }
            l.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}

private final class HTTPConnection {
    private let conn: NWConnection
    private let queue: DispatchQueue
    private let handler: (HTTPRequest) async -> HTTPResponse
    private var buffer = Data()
    private static let headEnd = Data("\r\n\r\n".utf8)
    private static let chunk = 1 << 20

    init(_ conn: NWConnection, queue: DispatchQueue, handler: @escaping (HTTPRequest) async -> HTTPResponse) {
        self.conn = conn
        self.queue = queue
        self.handler = handler
    }

    func start() {
        conn.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled: conn.stateUpdateHandler = nil
            default: break
            }
        }
        conn.start(queue: queue)
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [self] data, _, complete, error in
            if let data, !data.isEmpty { buffer.append(data) }
            if dispatchNext() { return }
            if complete || error != nil { conn.cancel(); return }
            receive()
        }
    }

    private func dispatchNext() -> Bool {
        guard let end = buffer.range(of: Self.headEnd) else {
            if buffer.count > 64 * 1024 { conn.cancel(); return true }
            return false
        }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard first.count >= 2 else { conn.cancel(); return true }
        var headers = [String: String]()
        for line in lines {
            guard let i = line.firstIndex(of: ":") else { continue }
            headers[line[..<i].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let bodyLength = Int(headers["content-length"] ?? "") ?? 0
        let consumed = (end.upperBound - buffer.startIndex) + bodyLength
        guard buffer.count >= consumed else { return false }
        buffer = buffer.subdata(in: (buffer.startIndex + consumed)..<buffer.endIndex)
        let target = first[1]
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = parts.first.map(String.init) ?? "/"
        let request = HTTPRequest(method: first[0].uppercased(), target: target, path: rawPath.removingPercentEncoding ?? rawPath,
                                  query: parts.count > 1 ? String(parts[1]) : "", headers: headers)
        let version = first.count > 2 ? first[2] : "HTTP/1.0"
        let keepAlive = version == "HTTP/1.1" ? headers["connection"]?.lowercased() != "close" : headers["connection"]?.lowercased() == "keep-alive"
        let handler = self.handler
        Task {
            let response = await handler(request)
            self.queue.async { self.send(response, for: request, keepAlive: keepAlive) }
        }
        return true
    }

    private func send(_ response: HTTPResponse, for req: HTTPRequest, keepAlive: Bool) {
        var status = response.status
        var headers = response.headers
        var body = response.body
        let total: Int64
        switch body {
        case .none: total = 0
        case .data(let d): total = Int64(d.count)
        case .file(_, let size): total = size
        }
        var start: Int64 = 0, length = total
        if let etag = response.etag {
            headers.append(("ETag", etag))
            if status == 200, req.headers["if-none-match"] == etag, req.headers["range"] == nil {
                status = 304
                body = .none
            }
        }
        if status == 200, total > 0, let range = req.headers["range"] {
            if let (a, b) = Self.parseRange(range, total: total) {
                status = 206
                start = a
                length = b - a + 1
                headers.append(("Content-Range", "bytes \(a)-\(b)/\(total)"))
            } else {
                status = 416
                headers.append(("Content-Range", "bytes */\(total)"))
                body = .none
            }
        }
        if case .none = body { length = 0 }
        if status == 200 || status == 206 { headers.append(("Accept-Ranges", "bytes")) }
        if !headers.contains(where: { $0.0 == "Cache-Control" }) { headers.append(("Cache-Control", "no-cache")) }
        headers.append(("Content-Length", "\(length)"))
        headers.append(("Connection", keepAlive ? "keep-alive" : "close"))
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        let sendBody = req.method != "HEAD" && length > 0
        conn.send(content: Data(head.utf8), completion: .contentProcessed { [self] error in
            if error != nil { conn.cancel(); return }
            guard sendBody else { finish(keepAlive); return }
            switch body {
            case .data(let d):
                let slice = d.subdata(in: Int(start)..<Int(start + length))
                conn.send(content: slice, completion: .contentProcessed { [self] err in
                    if err != nil { conn.cancel() } else { finish(keepAlive) }
                })
            case .file(let url, _):
                guard let handle = try? FileHandle(forReadingFrom: url) else { conn.cancel(); return }
                try? handle.seek(toOffset: UInt64(start))
                pump(handle, remaining: length, keepAlive: keepAlive)
            case .none:
                finish(keepAlive)
            }
        })
    }

    private func pump(_ handle: FileHandle, remaining: Int64, keepAlive: Bool) {
        guard remaining > 0 else { try? handle.close(); finish(keepAlive); return }
        let n = Int(min(Int64(Self.chunk), remaining))
        let data = (try? handle.read(upToCount: n)) ?? Data()
        guard !data.isEmpty else { try? handle.close(); conn.cancel(); return }
        conn.send(content: data, completion: .contentProcessed { [self] error in
            if error != nil { try? handle.close(); conn.cancel(); return }
            pump(handle, remaining: remaining - Int64(data.count), keepAlive: keepAlive)
        })
    }

    private func finish(_ keepAlive: Bool) {
        guard keepAlive else {
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in conn.cancel() })
            return
        }
        if !dispatchNext() { receive() }
    }

    private static func parseRange(_ header: String, total: Int64) -> (Int64, Int64)? {
        guard header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let spec = header.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard spec.count == 2 else { return nil }
        if spec[0].isEmpty {
            guard let suffix = Int64(spec[1]), suffix > 0 else { return nil }
            return (max(0, total - suffix), total - 1)
        }
        guard let a = Int64(spec[0]), a < total else { return nil }
        let b = spec[1].isEmpty ? total - 1 : min(Int64(spec[1]) ?? total - 1, total - 1)
        return b >= a ? (a, b) : nil
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"
        case 504: return "Gateway Timeout"
        default: return "Status"
        }
    }
}
