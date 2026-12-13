// Hangar: disk locations, catalog and state models, and small helpers for the network, git and GitHub.
import Foundation

enum Paths {
    static let env = ProcessInfo.processInfo.environment
    static let home: URL = {
        if let custom = env["HANGAR_HOME"], !custom.isEmpty { return URL(fileURLWithPath: custom, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hangar", isDirectory: true)
    }()
    static let games = home.appendingPathComponent("games", isDirectory: true)
    static let cdn = home.appendingPathComponent("cdn", isDirectory: true)
    static let catalogDir = home.appendingPathComponent("catalog", isDirectory: true)
    static let images = catalogDir.appendingPathComponent("images", isDirectory: true)
    static let catalog = catalogDir.appendingPathComponent("projects.json")
    static let state = home.appendingPathComponent("state.json")
    static let web = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true)
    static let portOffset = Int(env["HANGAR_PORT_OFFSET"] ?? "") ?? 0
    static let launcherPort = 47800 + portOffset
    static let debugDir: URL? = env["HANGAR_DEBUG"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    static let simulateOffline = env["HANGAR_OFFLINE"] == "1"

    static func prepare() {
        for dir in [home, games, cdn, catalogDir, images] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

struct Project {
    var slug: String
    var name: String
    var category: String
    var status: String
    var year: String
    var url: String
    var repo: String?
    var blurb: String
    var image: String?

    init?(_ json: [String: Any]) {
        guard let slug = json["slug"] as? String, let name = json["name"] as? String else { return nil }
        if (json["hidden"] as? Bool) == true { return nil }
        guard let url = (json["url"] as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty else { return nil }
        self.slug = slug
        self.name = name
        self.url = url
        category = json["category"] as? String ?? "Experiment"
        status = json["status"] as? String ?? "live"
        year = (json["year"] as? String) ?? (json["year"] as? Int).map(String.init) ?? ""
        repo = Project.repoName(json["repo"] as? String)
        blurb = json["blurb"] as? String ?? ""
        image = json["image"] as? String
    }

    static func parse(_ data: Data) -> [Project]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["projects"] as? [[String: Any]] else { return nil }
        return list.compactMap(Project.init)
    }

    static func repoName(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespaces), s.contains("github.com/") else { return nil }
        s = String(s[s.range(of: "github.com/")!.upperBound...])
        if s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        let parts = s.split(separator: "/")
        return parts.count >= 2 ? "\(parts[0])/\(parts[1])" : nil
    }

    var liveURL: URL? { URL(string: url.contains("://") ? url : "https://\(url)") }

    var entry: String {
        guard let u = liveURL else { return "" }
        var parts = u.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if u.host?.hasSuffix(".github.io") == true, !parts.isEmpty { parts.removeFirst() }
        var path = parts.joined(separator: "/")
        if u.path.hasSuffix("/"), !path.isEmpty { path += "/" }
        return path
    }
}

struct GameRecord: Codable {
    var port: Int
    var repo: String?
    var branch: String?
    var webPath: String?
    var extra: [String]?
    var commit: String?
    var installed: Date?
    var bytes: Int64?
    var online: Bool?
    var lastPlayed: Date?
    var plays: Int?
    var error: String?
    var webOnly: Bool?
    var imageKey: String?
    var scan: Int?
}

struct HangarState: Codable {
    var games: [String: GameRecord] = [:]
    var nextPort: Int = 47801
    var lastUpdate: Date?
}

enum Net {
    static let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    static func get(_ url: URL, timeout: TimeInterval = 25, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue(safariUA, forHTTPHeaderField: "User-Agent")
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

struct ToolError: Error, CustomStringConvertible {
    let description: String
}

enum Shell {
    static func run(_ tool: String, _ args: [String], in dir: URL? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                if let dir { p.currentDirectoryURL = dir }
                var env = ProcessInfo.processInfo.environment
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["GIT_ASKPASS"] = "/usr/bin/true"
                env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
                p.environment = env
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                p.qualityOfService = .utility
                do { try p.run() } catch { cont.resume(throwing: error); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if p.terminationStatus == 0 { cont.resume(returning: text) } else { cont.resume(throwing: ToolError(description: text.isEmpty ? "\(args.first ?? tool) failed" : String(text.suffix(300)))) }
            }
        }
    }

    static func which(_ names: [String]) -> String? {
        names.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

enum Git {
    static let tool = Shell.which(["/usr/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git"]) ?? "/usr/bin/git"

    @discardableResult
    static func run(_ args: [String], in dir: URL? = nil) async throws -> String {
        try await Shell.run(tool, ["-c", "core.quotepath=off", "-c", "advice.detachedHead=false"] + args, in: dir)
    }
}

enum GitHub {
    enum Pages { case site(branch: String, path: String), missing, unknown }

    static func token() async -> String? {
        guard let gh = Shell.which(["/usr/local/bin/gh", "/opt/homebrew/bin/gh"]) else { return nil }
        let t = try? await Shell.run(gh, ["auth", "token"])
        return (t?.isEmpty == false) ? t : nil
    }

    static func pages(_ repo: String, token: String?) async -> Pages {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/pages") else { return .unknown }
        var headers = ["Accept": "application/vnd.github+json"]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        guard let (data, http) = try? await Net.get(url, timeout: 15, headers: headers) else { return .unknown }
        if http.statusCode == 404 { return .missing }
        guard http.statusCode == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .unknown }
        let source = json["source"] as? [String: Any]
        let branch = source?["branch"] as? String ?? "main"
        var path = source?["path"] as? String ?? "/"
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return .site(branch: branch, path: path)
    }

    static func guessBranch(_ repo: String) async -> String? {
        guard let out = try? await Git.run(["ls-remote", "--symref", "https://github.com/\(repo).git", "HEAD", "refs/heads/gh-pages"]) else { return nil }
        let lines = out.split(separator: "\n")
        if lines.contains(where: { !$0.hasPrefix("ref:") && $0.hasSuffix("\trefs/heads/gh-pages") }) { return "gh-pages" }
        for line in lines where line.hasPrefix("ref: refs/heads/") {
            return String(line.dropFirst("ref: refs/heads/".count).split(separator: "\t").first ?? "main")
        }
        return nil
    }
}

extension URL {
    var isDirectoryOnDisk: Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }
}

func hangarLog(_ text: String) {
    guard let dir = Paths.debugDir else { return }
    let line = "[\(String(format: "%.2f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)))] \(text)\n"
    let file = dir.appendingPathComponent("hangar.log")
    if let h = try? FileHandle(forWritingTo: file) {
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        try? h.close()
    } else {
        try? Data(line.utf8).write(to: file)
    }
}
