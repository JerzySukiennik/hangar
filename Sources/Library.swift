// Hangar: the catalog from Gzowo Labs, what is installed, and the Update run that pulls live versions from GitHub.
import Foundation

@MainActor
final class Library {
    static let shared = Library()

    struct Progress {
        var running = false
        var done = 0
        var total = 0
        var current = ""
        var failed = 0
    }

    private(set) var projects: [Project] = []
    private(set) var state = HangarState()
    private(set) var syncing = Set<String>()
    private(set) var progress = Progress()
    var playingSlug: String?
    var onChange: (() -> Void)?
    private var task: Task<Void, Never>?
    private var pendingSave = false

    func load() {
        Paths.prepare()
        if let data = try? Data(contentsOf: Paths.catalog), let list = Project.parse(data), !list.isEmpty {
            projects = list
        } else if let data = try? Data(contentsOf: Paths.web.appendingPathComponent("catalog.json")), let list = Project.parse(data) {
            projects = list
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: Paths.state), let s = try? decoder.decode(HangarState.self, from: data) { state = s }
        for p in projects { _ = record(p.slug) }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) { try? data.write(to: Paths.state, options: .atomic) }
    }

    func project(_ slug: String) -> Project? { projects.first { $0.slug == slug } }

    func record(_ slug: String) -> GameRecord {
        if let r = state.games[slug] { return r }
        let r = GameRecord(port: state.nextPort)
        state.nextPort += 1
        state.games[slug] = r
        save()
        return r
    }

    private func put(_ slug: String, _ r: GameRecord) {
        state.games[slug] = r
        save()
        onChange?()
    }

    func isInstalled(_ slug: String) -> Bool {
        guard let r = state.games[slug], r.installed != nil, r.webOnly != true else { return false }
        return FileManager.default.fileExists(atPath: Paths.games.appendingPathComponent(slug).path)
    }

    func siteRoot(_ slug: String) -> URL? {
        guard isInstalled(slug), let r = state.games[slug] else { return nil }
        let dir = Paths.games.appendingPathComponent(slug, isDirectory: true)
        return (r.webPath ?? "").isEmpty ? dir : dir.appendingPathComponent(r.webPath!, isDirectory: true)
    }

    func port(_ slug: String) -> Int { record(slug).port + Paths.portOffset }

    func markPlayed(_ slug: String) {
        var r = record(slug)
        r.lastPlayed = Date()
        r.plays = (r.plays ?? 0) + 1
        put(slug, r)
    }

    var isUpdating: Bool { task != nil }

    func startUpdate() {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.runUpdate()
            self?.task = nil
            self?.progress = Progress()
            self?.onChange?()
        }
    }

    func cancelUpdate() { task?.cancel() }

    private func runUpdate() async {
        progress = Progress(running: true, done: 0, total: projects.count, current: "Catalog", failed: 0)
        onChange?()
        if let url = URL(string: "https://gzowo.fun/data/projects.json"),
           let (data, http) = try? await Net.get(url), http.statusCode == 200, let list = Project.parse(data), !list.isEmpty {
            try? data.write(to: Paths.catalog, options: .atomic)
            projects = list
            for p in list { _ = record(p.slug) }
        }
        var list = projects
        if let only = Paths.env["HANGAR_ONLY"]?.split(separator: ",").map(String.init), !only.isEmpty {
            list = list.filter { only.contains($0.slug) }
        }
        progress.total = list.count
        onChange?()
        await fetchImages(list)
        let token = await GitHub.token()
        var iterator = list.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                if let p = iterator.next() { group.addTask { await self.sync(p, token: token) } }
            }
            while await group.next() != nil {
                if Task.isCancelled { continue }
                if let p = iterator.next() { group.addTask { await self.sync(p, token: token) } }
            }
        }
        if !Task.isCancelled { state.lastUpdate = Date() }
        save()
    }

    private func fetchImages(_ list: [Project]) async {
        let wanted = list.filter { p in
            guard let image = p.image else { return false }
            let file = Paths.images.appendingPathComponent(p.slug + ".webp")
            return state.games[p.slug]?.imageKey != image || !FileManager.default.fileExists(atPath: file.path)
        }
        await withTaskGroup(of: (String, String)?.self) { group in
            for p in wanted {
                guard let image = p.image, let url = URL(string: "https://gzowo.fun/" + image) else { continue }
                group.addTask {
                    guard let (data, http) = try? await Net.get(url), http.statusCode == 200, !data.isEmpty else { return nil }
                    try? data.write(to: Paths.images.appendingPathComponent(p.slug + ".webp"), options: .atomic)
                    return (p.slug, image)
                }
            }
            for await done in group {
                guard let (slug, image) = done else { continue }
                var r = record(slug)
                r.imageKey = image
                state.games[slug] = r
            }
        }
        save()
    }

    private func sync(_ p: Project, token: String?) async {
        if Task.isCancelled { return }
        defer { progress.done += 1; onChange?() }
        if p.slug == playingSlug { return }
        syncing.insert(p.slug)
        progress.current = p.name
        onChange?()
        let updated = await Syncer.sync(p, record(p.slug), token: token)
        syncing.remove(p.slug)
        if updated.error != nil { progress.failed += 1 }
        hangarLog("sync \(p.slug): \(updated.error ?? "ok") \(updated.commit?.prefix(7) ?? "")")
        put(p.slug, updated)
    }

    func uiState(online: Bool) -> [String: Any] {
        let df = ISO8601DateFormatter()
        var games = [[String: Any]]()
        for p in projects {
            let r = state.games[p.slug]
            var g: [String: Any] = [
                "slug": p.slug, "name": p.name, "category": p.category, "status": p.status, "year": p.year,
                "blurb": p.blurb, "url": p.liveURL?.absoluteString ?? "", "installed": isInstalled(p.slug),
                "webOnly": r?.webOnly == true || p.repo == nil, "online": r?.online == true, "plays": r?.plays ?? 0,
                "syncing": syncing.contains(p.slug), "image": "/img/\(p.slug)?k=" + ((r?.imageKey ?? "bundled").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""),
            ]
            if let b = r?.bytes { g["bytes"] = b }
            if let d = r?.lastPlayed { g["lastPlayed"] = d.timeIntervalSince1970 * 1000 }
            if let e = r?.error { g["error"] = e }
            if let d = r?.installed { g["installedAt"] = df.string(from: d) }
            games.append(g)
        }
        var out: [String: Any] = [
            "games": games, "online": online, "updating": isUpdating,
            "progress": ["done": progress.done, "total": progress.total, "current": progress.current, "failed": progress.failed],
        ]
        if let d = state.lastUpdate { out["lastUpdate"] = d.timeIntervalSince1970 * 1000 }
        return out
    }
}

enum Syncer {
    static func patterns(_ r: GameRecord) -> [String] {
        let web = r.webPath ?? ""
        let base = web.isEmpty ? "/" : "/\(web)/"
        var p = ["\(base)*", "!\(base)v[0-9]*/", "!\(base)Niepotrzebne/", "!\(base)node_modules/"]
        p += (r.extra ?? []).map { "\(base)\($0)/" }
        return p
    }

    static func root(_ dir: URL, _ r: GameRecord) -> URL {
        let web = r.webPath ?? ""
        return web.isEmpty ? dir : dir.appendingPathComponent(web, isDirectory: true)
    }

    static func entryFile(_ root: URL, _ entry: String) -> URL {
        if entry.isEmpty || entry.hasSuffix("/") { return root.appendingPathComponent(entry).appendingPathComponent("index.html") }
        return root.appendingPathComponent(entry)
    }

    static func sync(_ p: Project, _ input: GameRecord, token: String?) async -> GameRecord {
        var rec = input
        guard let repo = p.repo else {
            rec.webOnly = true
            rec.error = nil
            return rec
        }
        if rec.repo != repo || rec.branch == nil {
            switch await GitHub.pages(repo, token: token) {
            case .site(let branch, let path):
                rec.branch = branch
                rec.webPath = path
            case .missing:
                rec.repo = repo
                rec.branch = nil
                rec.webOnly = true
                rec.error = nil
                return rec
            case .unknown:
                guard let branch = await GitHub.guessBranch(repo) else {
                    rec.error = "GitHub is not reachable"
                    return rec
                }
                rec.branch = branch
                rec.webPath = rec.webPath ?? ""
            }
            rec.repo = repo
        }
        rec.webOnly = false
        let branch = rec.branch ?? "main"
        let dir = Paths.games.appendingPathComponent(p.slug, isDirectory: true)
        let remote = "https://github.com/\(repo).git"
        do {
            var changed = false
            var fresh = !FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path)
            if !fresh, (try? await Git.run(["remote", "get-url", "origin"], in: dir)) != remote { fresh = true }
            if fresh {
                try? FileManager.default.removeItem(at: dir)
                try await Git.run(["clone", "-q", "--filter=blob:none", "--no-checkout", "--depth", "1", "--single-branch",
                                   "--branch", branch, remote, dir.path])
                try await Git.run(["sparse-checkout", "set", "--no-cone"] + patterns(rec), in: dir)
                try await Git.run(["checkout", "-q", branch], in: dir)
                changed = true
            } else {
                let line = try await Git.run(["ls-remote", "origin", "refs/heads/\(branch)"], in: dir)
                let remoteHead = line.split(separator: "\t").first.map(String.init) ?? ""
                let local = try await Git.run(["rev-parse", "HEAD"], in: dir)
                if !remoteHead.isEmpty, remoteHead != local {
                    try await Git.run(["fetch", "-q", "--depth", "1", "--filter=blob:none", "origin", branch], in: dir)
                    try await Git.run(["sparse-checkout", "set", "--no-cone"] + patterns(rec), in: dir)
                    try await Git.run(["reset", "-q", "--hard", "FETCH_HEAD"], in: dir)
                    try? await Git.run(["reflog", "expire", "--expire=now", "--all"], in: dir)
                    try? await Git.run(["gc", "-q", "--prune=now"], in: dir)
                    changed = true
                }
            }
            let entry = p.entry
            if (rec.webPath ?? "").isEmpty, !FileManager.default.fileExists(atPath: entryFile(dir, entry).path),
               FileManager.default.fileExists(atPath: entryFile(dir.appendingPathComponent("docs"), entry).path) {
                rec.webPath = "docs"
                try await Git.run(["sparse-checkout", "set", "--no-cone"] + patterns(rec), in: dir)
                changed = true
            }
            let root = root(dir, rec)
            if let html = try? String(contentsOf: entryFile(root, entry), encoding: .utf8) {
                let tree = (try? await Git.run(["ls-tree", "--name-only", "HEAD" + ((rec.webPath ?? "").isEmpty ? "" : ":\(rec.webPath!)")], in: dir)) ?? ""
                let present = Set(tree.split(separator: "\n").map(String.init))
                let wanted = Scan.versionFolders(html).filter { present.contains($0) && !(rec.extra ?? []).contains($0) }
                if !wanted.isEmpty {
                    rec.extra = (rec.extra ?? []) + wanted
                    try await Git.run(["sparse-checkout", "set", "--no-cone"] + patterns(rec), in: dir)
                    changed = true
                }
            }
            if changed || rec.installed == nil || rec.scan != Prefetcher.version {
                let result = await Prefetcher(root: root).run(network: true)
                rec.online = result.online
                rec.bytes = result.bytes
                rec.scan = Prefetcher.version
                if !result.missing.isEmpty { hangarLog("prefetch \(p.slug) missing: \(result.missing.prefix(8).joined(separator: " "))") }
                hangarLog("prefetch \(p.slug): \(result.fetched) cdn files")
            }
            rec.commit = try? await Git.run(["rev-parse", "HEAD"], in: dir)
            if rec.installed == nil || changed { rec.installed = Date() }
            rec.error = nil
        } catch {
            rec.error = "\(error)"
        }
        return rec
    }
}
