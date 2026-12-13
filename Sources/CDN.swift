// Hangar: offline copies of CDN libraries (three.js, Rapier, Firebase SDK, fonts) and the rewriting that points games at them.
import Foundation
import CryptoKit

enum Rewriter {
    static let hosts: [String] = [
        "cdn.jsdelivr.net", "unpkg.com", "esm.sh", "cdn.esm.sh", "cdnjs.cloudflare.com", "www.gstatic.com",
        "fonts.googleapis.com", "fonts.gstatic.com", "ga.jspm.io", "cdn.skypack.dev", "threejs.org",
        "raw.githubusercontent.com", "cdn.tailwindcss.com", "api.fontshare.com", "cdn.fontshare.com", "rsms.me",
        "fonts.bunny.net", "code.jquery.com", "cdn.babylonjs.com", "unpkg.org", "jspm.dev",
    ]
    static let hostSet = Set(hosts)
    private static let integrity = try! NSRegularExpression(pattern: #"\s(?:integrity|nonce)\s*=\s*(?:"[^"]*"|'[^']*')"#)
    private static let rootImport = try! NSRegularExpression(pattern: #"((?:\bfrom|\bimport)\s*\(?\s*)(["'])/(?!/|_cdn/)"#)
    private static let rootURL = try! NSRegularExpression(pattern: #"(url\(\s*["']?)/(?!/|_cdn/)"#)
    private static let rootCSSImport = try! NSRegularExpression(pattern: #"(@import\s*["'])/(?!/|_cdn/)"#)

    static func base(_ port: Int) -> String { "http://localhost:\(port)" }

    static func needsWork(_ text: String) -> Bool {
        hosts.contains { text.contains($0) }
    }

    static func game(_ text: String, port: Int, html: Bool) -> String {
        var out = text
        let b = base(port)
        for h in hosts where out.contains(h) {
            out = out.replacingOccurrences(of: "https://\(h)/", with: "\(b)/_cdn/\(h)/")
            out = out.replacingOccurrences(of: "http://\(h)/", with: "\(b)/_cdn/\(h)/")
            out = out.replacingOccurrences(of: "https:\\/\\/\(h)\\/", with: "\(b)/_cdn/\(h)/".replacingOccurrences(of: "/", with: "\\/"))
        }
        if html { out = replace(integrity, in: out, with: "") }
        return out
    }

    static func cdn(_ text: String, host: String, port: Int, css: Bool) -> String {
        var out = game(text, port: port, html: false)
        let prefix = NSRegularExpression.escapedTemplate(for: "\(base(port))/_cdn/\(host)/")
        if css {
            out = replace(rootURL, in: out, with: "$1" + prefix)
            out = replace(rootCSSImport, in: out, with: "$1" + prefix)
        } else {
            out = replace(rootImport, in: out, with: "$1$2" + prefix)
        }
        return out
    }

    static func localize(_ location: String, upstream: String, port: Int) -> String {
        guard let abs = URL(string: location, relativeTo: URL(string: upstream))?.absoluteURL,
              let host = abs.host, hostSet.contains(host) else { return location }
        var s = abs.absoluteString
        if let r = s.range(of: "://\(host)/") { s = "\(base(port))/_cdn/\(host)/" + s[r.upperBound...] }
        return s
    }

    private static func replace(_ rx: NSRegularExpression, in s: String, with template: String) -> String {
        rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor CDNCache {
    static let shared = CDNCache()

    struct Entry: Codable {
        var url: String
        var status: Int
        var type: String
        var location: String?
        var size: Int64
    }

    private var inflight: [String: Task<Entry?, Never>] = [:]
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg, delegate: NoRedirects(), delegateQueue: nil)
    }()

    nonisolated static func key(_ url: String) -> String {
        let canonical = (url.removingPercentEncoding ?? url).replacingOccurrences(of: "&amp;", with: "&")
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func bodyURL(_ url: String) -> URL { Paths.cdn.appendingPathComponent(key(url) + ".bin") }
    nonisolated static func metaURL(_ url: String) -> URL { Paths.cdn.appendingPathComponent(key(url) + ".json") }

    nonisolated static func cached(_ url: String) -> Entry? {
        guard let data = try? Data(contentsOf: metaURL(url)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    func entry(for url: String, network: Bool) async -> Entry? {
        if let e = Self.cached(url) { return e }
        guard network else { return nil }
        if let t = inflight[url] { return await t.value }
        let session = self.session
        let t = Task { await Self.download(url, session: session) }
        inflight[url] = t
        let e = await t.value
        inflight[url] = nil
        return e
    }

    private static func download(_ url: String, session: URLSession) async -> Entry? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue(Net.safariUA, forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: req), let http = response as? HTTPURLResponse else { return nil }
        var type = http.value(forHTTPHeaderField: "Content-Type") ?? MIME.type(u.pathExtension)
        if type.isEmpty { type = "application/octet-stream" }
        var entry = Entry(url: url, status: http.statusCode, type: type, location: nil, size: Int64(data.count))
        switch http.statusCode {
        case 200:
            do { try data.write(to: bodyURL(url), options: .atomic) } catch { return nil }
        case 301, 302, 303, 307, 308:
            guard let loc = http.value(forHTTPHeaderField: "Location") else { return nil }
            entry.location = loc
            entry.size = 0
        default:
            hangarLog("cdn \(http.statusCode) \(url)")
            return nil
        }
        if let meta = try? JSONEncoder().encode(entry) { try? meta.write(to: metaURL(url), options: .atomic) }
        return entry
    }
}

enum Scan {
    static let onlineMarkers = ["firebasedatabase.app", "firebaseio.com", "firestore.googleapis.com", "api.anthropic.com",
                                "workers.dev", "generativelanguage.googleapis.com", "supabase.co", "peerjs", "socket.io"]
    static let textExtensions: Set<String> = ["html", "htm", "js", "mjs", "css", "json", "webmanifest"]

    private static let absolute: NSRegularExpression = {
        let hosts = Rewriter.hosts.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        return try! NSRegularExpression(pattern: #"https?:(?://|\\/\\/)(?:"# + hosts + #")(?:/|\\/)[^\s"'`<>()\\{}|^$]*"#)
    }()
    private static let staticImport = try! NSRegularExpression(pattern: #"(?:^|[^\w$.])(?:import|export)\s*(?:[\w$*{}\s,]*?\s*from\s*)?(["'])([^"'\n]{1,300})\1"#)
    private static let dynamicImport = try! NSRegularExpression(pattern: #"\bimport\s*\(\s*(["'])([^"'\n]{1,300})\1\s*\)"#)
    private static let urlCtor = try! NSRegularExpression(pattern: #"new\s+URL\(\s*(["'])([^"'\n]{1,300})\1\s*,\s*import\.meta\.url"#)
    private static let cssURL = try! NSRegularExpression(pattern: #"url\(\s*["']?([^"')\s]{1,400})["']?\s*\)"#)
    private static let cssImport = try! NSRegularExpression(pattern: #"@import\s+["']([^"']{1,400})["']"#)
    private static let importMap = try! NSRegularExpression(pattern: #"<script[^>]*type\s*=\s*["']importmap["'][^>]*>([\s\S]*?)</script>"#, options: [.caseInsensitive])
    private static let versionRef = try! NSRegularExpression(pattern: #"(?:^|["'=(\s/])(?:\./)?(v\d+(?:\.\d+)*)/"#)

    static func matches(_ rx: NSRegularExpression, _ s: String, group: Int) -> [String] {
        rx.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            Range(m.range(at: group), in: s).map { String(s[$0]) }
        }
    }

    static func absoluteURLs(_ s: String) -> [String] {
        matches(absolute, s, group: 0).map { raw in
            var u = raw.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "&amp;", with: "&")
            while let last = u.last, ".,:;".contains(last) { u.removeLast() }
            return u
        }
    }

    static func moduleSpecifiers(_ s: String) -> [String] {
        matches(staticImport, s, group: 2) + matches(dynamicImport, s, group: 2)
    }

    static func relativeAssets(_ s: String) -> [String] { matches(urlCtor, s, group: 2) }

    static func cssRefs(_ s: String) -> [String] {
        (matches(cssURL, s, group: 1) + matches(cssImport, s, group: 1)).filter { !$0.hasPrefix("data:") }
    }

    static func importMaps(_ html: String) -> [String: String] {
        var out = [String: String]()
        for body in matches(importMap, html, group: 1) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
                  let imports = json["imports"] as? [String: String] else { continue }
            out.merge(imports) { a, _ in a }
        }
        return out
    }

    static func versionFolders(_ html: String) -> [String] {
        Array(Set(matches(versionRef, html, group: 1))).sorted()
    }

    static func isBare(_ spec: String) -> Bool {
        !spec.hasPrefix(".") && !spec.hasPrefix("/") && !spec.contains(":")
    }

    static func resolveBare(_ spec: String, _ map: [String: String]) -> String? {
        if let exact = map[spec] { return exact }
        let key = map.keys.filter { $0.hasSuffix("/") && spec.hasPrefix($0) }.max { $0.count < $1.count }
        guard let key, let base = map[key] else { return nil }
        return base + spec.dropFirst(key.count)
    }

    static func resolve(_ spec: String, from base: String, map: [String: String], bareIsRelative: Bool) -> String? {
        if spec.hasPrefix("data:") || spec.hasPrefix("blob:") || spec.contains("${") { return nil }
        if spec.hasPrefix("//") { return "https:" + spec }
        if spec.hasPrefix("http://") || spec.hasPrefix("https://") { return spec }
        if isBare(spec) && !bareIsRelative { return resolveBare(spec, map).flatMap { $0.hasPrefix("http") ? $0 : nil } }
        return URL(string: spec, relativeTo: URL(string: base))?.absoluteURL.absoluteString
    }

    static func isText(type: String, url: String) -> Bool {
        let t = type.lowercased()
        if t.contains("javascript") || t.contains("css") || t.contains("json") || t.contains("text/") { return true }
        let ext = URL(string: url)?.pathExtension.lowercased() ?? ""
        return ["js", "mjs", "css", "json"].contains(ext) || url.hasSuffix("/+esm")
    }
}

struct Prefetcher {
    static let version = 3
    let root: URL
    var limit = 900

    struct Result {
        var fetched = 0
        var missing: [String] = []
        var online = false
        var bytes: Int64 = 0
    }

    func run(network: Bool) async -> Result {
        var result = Result()
        var map = [String: String]()
        var bare = Set<String>()
        var queue = [String]()
        var seen = Set<String>()
        var prefixes = Set<String>()

        func enqueue(_ raw: String) {
            var u = raw
            if let hash = u.firstIndex(of: "#") { u = String(u[..<hash]) }
            guard let url = URL(string: u), let host = url.host, Rewriter.hostSet.contains(host) else { return }
            if u.hasSuffix("/") { prefixes.insert(u); return }
            if u.hasSuffix("@") || seen.contains(u) { return }
            seen.insert(u)
            queue.append(u)
        }

        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey]
        if let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys) {
            while let file = walker.nextObject() as? URL {
                let name = file.lastPathComponent
                let values = try? file.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true {
                    if name == ".git" || name == "node_modules" { walker.skipDescendants() }
                    continue
                }
                let size = Int64(values?.fileSize ?? 0)
                result.bytes += size
                let ext = file.pathExtension.lowercased()
                guard Scan.textExtensions.contains(ext), size < 8_000_000,
                      let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                if !result.online, Scan.onlineMarkers.contains(where: { text.contains($0) }) { result.online = true }
                Scan.absoluteURLs(text).forEach(enqueue)
                if ext == "html" || ext == "htm" { map.merge(Scan.importMaps(text)) { a, _ in a } }
                if ext == "html" || ext == "htm" || ext == "js" || ext == "mjs" {
                    Scan.moduleSpecifiers(text).filter(Scan.isBare).forEach { bare.insert($0) }
                }
            }
        }
        for spec in bare {
            if let u = Scan.resolveBare(spec, map), u.hasPrefix("http") { enqueue(u) }
        }
        map.values.filter { $0.hasPrefix("http") && !$0.hasSuffix("/") }.forEach(enqueue)

        var i = 0
        while i < queue.count && i < limit {
            let url = queue[i]
            i += 1
            guard let entry = await CDNCache.shared.entry(for: url, network: network) else {
                result.missing.append(url)
                continue
            }
            result.fetched += 1
            if let loc = entry.location {
                if let abs = URL(string: loc, relativeTo: URL(string: url))?.absoluteURL.absoluteString { enqueue(abs) }
                continue
            }
            guard Scan.isText(type: entry.type, url: url), entry.size < 8_000_000,
                  let text = try? String(contentsOf: CDNCache.bodyURL(url), encoding: .utf8) else { continue }
            Scan.absoluteURLs(text).forEach(enqueue)
            if entry.type.contains("css") || url.hasSuffix(".css") || url.contains("fonts.googleapis.com/css") {
                Scan.cssRefs(text).compactMap { Scan.resolve($0, from: url, map: map, bareIsRelative: true) }.forEach(enqueue)
            } else {
                Scan.moduleSpecifiers(text).compactMap { Scan.resolve($0, from: url, map: map, bareIsRelative: false) }.forEach(enqueue)
                Scan.relativeAssets(text).compactMap { Scan.resolve($0, from: url, map: map, bareIsRelative: true) }.forEach(enqueue)
            }
        }
        for p in prefixes {
            let lower = p.lowercased()
            if lower.contains("draco") { ["draco_decoder.js", "draco_decoder.wasm", "draco_wasm_wrapper.js"].forEach { enqueue(p + $0) } }
            if lower.contains("basis") { ["basis_transcoder.js", "basis_transcoder.wasm"].forEach { enqueue(p + $0) } }
        }
        var versions = Set<String>()
        for u in seen.union(prefixes) {
            if let r = u.range(of: #"firebasejs/\d+\.\d+\.\d+"#, options: .regularExpression) { versions.insert(String(u[r])) }
        }
        for v in versions {
            ["app", "database", "auth", "firestore", "storage", "analytics", "functions", "app-check"].forEach {
                enqueue("https://www.gstatic.com/\(v)/firebase-\($0).js")
            }
        }
        let guesses = result.missing.filter { !($0.split(separator: "/").last ?? "").contains(".") }
        result.missing.removeAll { m in guesses.contains(m) }
        var extra = [String]()
        for g in guesses { for ext in [".js", ".wasm", ".data", ".json"] where !seen.contains(g + ext) { seen.insert(g + ext); extra.append(g + ext) } }
        while i < queue.count && i < limit * 2 {
            let url = queue[i]
            i += 1
            if await CDNCache.shared.entry(for: url, network: network) != nil {
                result.fetched += 1
                if let text = try? String(contentsOf: CDNCache.bodyURL(url), encoding: .utf8), Scan.isText(type: "", url: url) {
                    Scan.absoluteURLs(text).forEach(enqueue)
                    Scan.moduleSpecifiers(text).compactMap { Scan.resolve($0, from: url, map: map, bareIsRelative: false) }.forEach(enqueue)
                }
            } else { result.missing.append(url) }
        }
        for url in extra where await CDNCache.shared.entry(for: url, network: network) != nil { result.fetched += 1 }
        return result
    }
}

final class Site {
    let port: Int
    let root: URL
    let isGame: Bool
    private var memo = [String: (String, Data)]()
    private let lock = NSLock()

    init(port: Int, root: URL, isGame: Bool) {
        self.port = port
        self.root = root
        self.isGame = isGame
    }

    func handle(_ req: HTTPRequest) async -> HTTPResponse {
        guard req.method == "GET" || req.method == "HEAD" else { return .text(405, "Method not allowed") }
        if req.path.hasPrefix("/_cdn/") { return await serveCDN(req) }
        if !isGame, req.path.hasPrefix("/img/") { return serveImage(String(req.path.dropFirst(5))) }
        return serveFile(req)
    }

    private func serveFile(_ req: HTTPRequest) -> HTTPResponse {
        let parts = req.path.split(separator: "/")
        if parts.contains(where: { $0 == ".." || $0.hasPrefix(".git") }) { return notFound() }
        var url = root.appendingPathComponent(parts.joined(separator: "/"))
        if url.isDirectoryOnDisk {
            if !req.path.hasSuffix("/") { return .redirect(req.path + "/" + (req.query.isEmpty ? "" : "?" + req.query), status: 301) }
            url = url.appendingPathComponent("index.html")
        } else if !FileManager.default.fileExists(atPath: url.path), url.pathExtension.isEmpty,
                  FileManager.default.fileExists(atPath: url.path + ".html") {
            url = url.appendingPathExtension("html")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            if isGame { hangarLog("404 :\(port) \(req.path)") }
            return notFound()
        }
        return file(url)
    }

    private func notFound() -> HTTPResponse {
        let page = root.appendingPathComponent("404.html")
        if isGame, FileManager.default.fileExists(atPath: page.path) {
            var r = file(page)
            r.status = 404
            r.etag = nil
            return r
        }
        return .text(404, "Not found")
    }

    private func file(_ url: URL) -> HTTPResponse {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let etag = "\"\(size)-\(Int(mtime))-\(port)\""
        let ext = url.pathExtension.lowercased()
        let type = MIME.type(ext)
        if isGame, Scan.textExtensions.contains(ext), size < 24_000_000 {
            lock.lock()
            let hit = memo[url.path]
            lock.unlock()
            if let hit, hit.0 == etag { return HTTPResponse(status: 200, headers: [("Content-Type", type)], body: .data(hit.1), etag: etag) }
            if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8), Rewriter.needsWork(text) {
                let out = Data(Rewriter.game(text, port: port, html: ext == "html" || ext == "htm").utf8)
                lock.lock()
                memo[url.path] = (etag, out)
                lock.unlock()
                return HTTPResponse(status: 200, headers: [("Content-Type", type)], body: .data(out), etag: etag)
            }
        }
        return HTTPResponse(status: 200, headers: [("Content-Type", type)], body: .file(url, size), etag: etag)
    }

    private func serveImage(_ name: String) -> HTTPResponse {
        let slug = name.replacingOccurrences(of: "/", with: "")
        for dir in [Paths.images, Paths.web.appendingPathComponent("covers")] {
            let url = dir.appendingPathComponent(slug + ".webp")
            if FileManager.default.fileExists(atPath: url.path) { return file(url) }
        }
        return .text(404, "No image")
    }

    private func serveCDN(_ req: HTTPRequest) async -> HTTPResponse {
        let rest = String(req.target.dropFirst("/_cdn/".count))
        guard let slash = rest.firstIndex(of: "/") else { return .text(404, "Bad CDN path") }
        let host = String(rest[..<slash])
        guard Rewriter.hostSet.contains(host) else { return .text(404, "Unknown CDN") }
        let upstream = "https://" + rest
        guard let entry = await CDNCache.shared.entry(for: upstream, network: !Paths.simulateOffline) else {
            hangarLog("cdn miss \(upstream)")
            return .text(504, "Not available offline: \(upstream)")
        }
        let cors = ("Access-Control-Allow-Origin", "*")
        if let loc = entry.location {
            var r = HTTPResponse.redirect(Rewriter.localize(loc, upstream: upstream, port: port))
            r.headers.append(cors)
            return r
        }
        let body = CDNCache.bodyURL(upstream)
        let etag = "\"\(CDNCache.key(upstream).prefix(16))-\(port)\""
        if Scan.isText(type: entry.type, url: upstream), entry.size < 24_000_000,
           let data = try? Data(contentsOf: body), let text = String(data: data, encoding: .utf8) {
            let css = entry.type.contains("css") || upstream.contains(".css") || upstream.contains("fonts.googleapis.com/css")
            let out = Rewriter.cdn(text, host: host, port: port, css: css)
            return HTTPResponse(status: 200, headers: [("Content-Type", entry.type), cors], body: .data(Data(out.utf8)), etag: etag)
        }
        return HTTPResponse(status: 200, headers: [("Content-Type", entry.type), cors], body: .file(body, entry.size), etag: etag)
    }
}
