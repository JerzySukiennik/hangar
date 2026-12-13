// Hangar: test hooks, active only when HANGAR_DEBUG names a folder (console.log, cmd.js -> out.json, shot -> shot.png, launch, back, update, quit).
import AppKit
import WebKit

@MainActor
final class DebugHooks: NSObject, WKScriptMessageHandler {
    private let dir: URL
    private weak var controller: WindowController?
    private var timer: Timer?

    init(dir: URL, controller: WindowController) {
        self.dir = dir
        self.controller = controller
        super.init()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("console.log").path, contents: nil)
    }

    func install(in cfg: WKWebViewConfiguration, tag: String) {
        let source = """
        (function () {
          const send = (level, args) => { try { window.webkit.messageHandlers.hangarLog.postMessage("[\(tag)] " + level + " " + args.map((x) => { try { return typeof x === "string" ? x : (x && x.stack) || JSON.stringify(x); } catch (e) { return String(x); } }).join(" ").slice(0, 600)); } catch (e) {} };
          ["log", "warn", "error"].forEach((level) => { const orig = console[level]; console[level] = function () { send(level, [].slice.call(arguments)); orig.apply(console, arguments); }; });
          window.addEventListener("error", (e) => send("ERROR", [e.message || (e.target && (e.target.src || e.target.href)) || "resource", (e.filename || "") + ":" + (e.lineno || "")]), true);
          window.addEventListener("unhandledrejection", (e) => send("REJECT", [(e.reason && (e.reason.stack || e.reason.message)) || String(e.reason)]));
        })();
        """
        cfg.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.add(self, name: "hangarLog")
    }

    func attach() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let line = message.body as? String else { return }
        append("console.log", line)
    }

    private func append(_ name: String, _ line: String) {
        guard let h = try? FileHandle(forWritingTo: dir.appendingPathComponent(name)) else { return }
        h.seekToEndOfFile()
        h.write(Data((line + "\n").utf8))
        try? h.close()
    }

    private func take(_ name: String) -> String? {
        let url = dir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: url)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func poll() {
        guard let controller else { return }
        if take("quit") != nil { NSApp.terminate(nil); return }
        if let slug = take("launch") { controller.play(slug) }
        if take("back") != nil { controller.back() }
        if take("update") != nil { controller.toggleUpdate() }
        if take("shot") != nil {
            let cfg = WKSnapshotConfiguration()
            cfg.afterScreenUpdates = true
            controller.activeWebView.takeSnapshot(with: cfg) { [dir] image, _ in
                guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { return }
                try? png.write(to: dir.appendingPathComponent("shot.png"), options: .atomic)
            }
        }
        if take("barshot") != nil, let view = controller.window?.contentView {
            let rect = NSRect(x: 0, y: 0, width: view.bounds.width, height: Theme.barHeight)
            if let rep = view.bitmapImageRepForCachingDisplay(in: rect) {
                view.cacheDisplay(in: rect, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: dir.appendingPathComponent("bar.png"), options: .atomic) }
            }
        }
        guard let code = take("cmd.js") else { return }
        let out = dir.appendingPathComponent("out.json")
        controller.activeWebView.callAsyncJavaScript(code, arguments: [:], in: nil, in: .page) { result in
            var payload: [String: Any]
            switch result {
            case .success(let value): payload = ["ok": true, "value": JSONSerialization.isValidJSONObject([value]) ? value : String(describing: value)]
            case .failure(let error): payload = ["ok": false, "error": String(describing: error)]
            }
            let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed])) ?? Data("{\"ok\":false}".utf8)
            try? data.write(to: out, options: .atomic)
        }
    }
}
