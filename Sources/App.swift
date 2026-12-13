// Hangar: the window, the native top bar, the launcher page and the in-app game view.
import AppKit
import SwiftUI
import WebKit
import Network

enum Theme {
    static let accent = Color(red: 1, green: 0.71, blue: 0.28)
    static let text = Color(red: 0.96, green: 0.96, blue: 0.97)
    static let dim = Color(red: 0.63, green: 0.63, blue: 0.65)
    static let mute = Color(red: 0.43, green: 0.43, blue: 0.45)
    static let hover = Color.white.opacity(0.08)
    static let barHeight: CGFloat = 38
}

@MainActor
final class AppModel: ObservableObject {
    struct Playing: Equatable {
        let slug: String
        let name: String
        let local: Bool
    }

    @Published var playing: Playing?
    @Published var online = true
    @Published var updating = false
    @Published var done = 0
    @Published var total = 0
    @Published var current = ""
    @Published var lastUpdate: Date?
    @Published var muted = UserDefaults.standard.bool(forKey: "muted")
    @Published var fullscreen = false

    var onBack: () -> Void = {}
    var onReload: () -> Void = {}
    var onBrowser: () -> Void = {}
    var onUpdate: () -> Void = {}
    var onMute: () -> Void = {}
}

struct BarButton: View {
    let icon: String
    var label: String?
    var active = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                if let label { Text(label).font(.system(size: 12.5, weight: .medium)) }
            }
            .foregroundStyle(active ? Theme.accent : (hover ? Theme.text : Theme.dim))
            .padding(.horizontal, label == nil ? 7 : 9)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct TopBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack {
            WindowDragView()
            if let g = model.playing {
                HStack(spacing: 7) {
                    Text(g.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    if !g.local {
                        Text("LIVE").font(.system(size: 9.5, weight: .bold)).tracking(0.6).foregroundStyle(Theme.mute)
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            HStack(spacing: 6) {
                Color.clear.frame(width: 70, height: 1)
                if model.playing != nil {
                    BarButton(icon: "chevron.left", label: "Hangar", action: model.onBack)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else {
                    Text("Hangar")
                        .font(.system(size: 15, weight: .medium, design: .serif))
                        .foregroundStyle(Theme.text)
                        .padding(.leading, 6)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                Spacer(minLength: 8)
                if !model.online {
                    HStack(spacing: 5) {
                        Image(systemName: "wifi.slash").font(.system(size: 11, weight: .semibold))
                        Text("Offline").font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Theme.mute)
                    .padding(.trailing, 6)
                    .allowsHitTesting(false)
                }
                if model.playing != nil {
                    BarButton(icon: "arrow.clockwise", action: model.onReload).help("Reload (⌘R)")
                    BarButton(icon: "safari", label: "Open in Browser", action: model.onBrowser).help("Open in your browser (⇧⌘O)")
                } else {
                    UpdateStatus(model: model)
                    BarButton(icon: model.updating ? "stop.fill" : "arrow.down.circle", label: model.updating ? "Stop" : "Update",
                              active: model.updating, action: model.onUpdate)
                        .help(model.updating ? "Stop updating" : "Download new games and versions (⌘U)")
                    BarButton(icon: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", action: model.onMute)
                        .help(model.muted ? "Turn sound on" : "Mute music and sounds")
                }
            }
            .padding(.trailing, 10)
        }
        .frame(height: Theme.barHeight)
        .background(Color.black)
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(model.playing != nil ? 0.07 : 0))
                    if model.updating && model.total > 0 {
                        Rectangle().fill(Theme.accent)
                            .frame(width: geo.size.width * CGFloat(model.done) / CGFloat(model.total))
                            .animation(.easeOut(duration: 0.4), value: model.done)
                    }
                }
            }
            .frame(height: model.updating ? 2 : 1)
            .allowsHitTesting(false)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.88), value: model.playing)
        .animation(.easeOut(duration: 0.2), value: model.updating)
    }
}

struct UpdateStatus: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if model.updating {
                HStack(spacing: 6) {
                    Text(model.current).lineLimit(1).foregroundStyle(Theme.dim)
                    Text("\(model.done) of \(model.total)").monospacedDigit().foregroundStyle(Theme.mute)
                }
            } else if let last = model.lastUpdate {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text("Updated \(Self.relative(last))").foregroundStyle(Theme.mute)
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .frame(maxWidth: 260, alignment: .trailing)
        .padding(.trailing, 4)
        .allowsHitTesting(false)
    }

    static func relative(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: d, relativeTo: Date())
    }
}

struct WindowDragView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class DragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}

final class RootView: NSView {
    let bar: NSView
    let launcher: WKWebView
    private(set) var game: NSView?
    var barVisible = true { didSet { needsLayout = true } }

    init(bar: NSView, launcher: WKWebView) {
        self.bar = bar
        self.launcher = launcher
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        addSubview(launcher)
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = barVisible ? Theme.barHeight : 0
        bar.isHidden = !barVisible
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Theme.barHeight)
        let content = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        launcher.frame = content
        game?.frame = content
    }

    func show(game view: NSView) {
        game?.removeFromSuperview()
        game = view
        view.alphaValue = 0
        addSubview(view, positioned: .below, relativeTo: bar)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func reveal(_ done: @escaping () -> Void) {
        guard let game else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.15, 1)
            game.animator().alphaValue = 1
        }, completionHandler: done)
    }

    func removeGame(_ done: @escaping () -> Void) {
        guard let view = game else { done(); return }
        game = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            view.animator().alphaValue = 0
        }, completionHandler: {
            view.removeFromSuperview()
            done()
        })
    }
}

final class HangarWindow: NSWindow {
    func layoutTrafficLights() {
        guard !styleMask.contains(.fullScreen), let close = standardWindowButton(.closeButton),
              let container = close.superview?.superview else { return }
        var frame = container.frame
        frame.size.height = Theme.barHeight
        frame.origin.y = self.frame.height - Theme.barHeight
        container.frame = frame
        for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = standardWindowButton(kind) else { continue }
            b.setFrameOrigin(NSPoint(x: 16 + CGFloat(i) * 20, y: (Theme.barHeight - b.frame.height) / 2))
        }
    }
}

@MainActor
final class WindowController: NSWindowController, NSWindowDelegate, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    let model = AppModel()
    let library = Library.shared
    let servers = ServerHub()
    private(set) var launcher: WKWebView!
    private var root: RootView!
    private(set) var game: GameController?
    private var monitor: NWPathMonitor?
    private var pushPending = false
    var rules: WKContentRuleList?
    var debug: DebugHooks?

    init(rules: WKContentRuleList?) {
        self.rules = rules
        let window = HangarWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = true
        window.backgroundColor = .black
        window.minSize = NSSize(width: 820, height: 560)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.title = "Hangar"
        super.init(window: window)
        window.delegate = self
        if let dir = Paths.debugDir { debug = DebugHooks(dir: dir, controller: self) }

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = DataStore.shared
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15 Hangar/1.0"
        cfg.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "hangar")
        debug?.install(in: cfg, tag: "launcher")
        launcher = WKWebView(frame: .zero, configuration: cfg)
        launcher.isInspectable = true
        launcher.underPageBackgroundColor = .black
        launcher.setValue(false, forKey: "drawsBackground")
        launcher.navigationDelegate = self
        launcher.uiDelegate = self
        launcher.allowsBackForwardNavigationGestures = false

        let bar = NSHostingView(rootView: TopBar(model: model))
        bar.sizingOptions = []
        root = RootView(bar: bar, launcher: launcher)
        window.contentView = root

        model.onBack = { [weak self] in self?.back() }
        model.onReload = { [weak self] in self?.reloadGame() }
        model.onBrowser = { [weak self] in self?.openInBrowser() }
        model.onUpdate = { [weak self] in self?.toggleUpdate() }
        model.onMute = { [weak self] in self?.toggleMute() }
        library.onChange = { [weak self] in self?.schedulePush() }
        model.lastUpdate = library.state.lastUpdate

        if let frame = Paths.env["HANGAR_WINDOW"]?.split(separator: ",").compactMap({ Double($0) }), frame.count == 4 {
            window.setFrame(NSRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3]), display: false)
        } else {
            window.center()
            window.setFrameAutosaveName("HangarMain")
        }
        window.layoutTrafficLights()
        startNetworkMonitor()
    }

    required init?(coder: NSCoder) { fatalError() }

    func start() async {
        let ok = await servers.ensure(port: Paths.launcherPort, root: Paths.web, isGame: false)
        if !ok { hangarLog("launcher port \(Paths.launcherPort) is busy") }
        launcher.load(URLRequest(url: URL(string: "http://localhost:\(Paths.launcherPort)/")!))
        debug?.attach()
    }

    private func startNetworkMonitor() {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied && !Paths.simulateOffline
            DispatchQueue.main.async {
                guard let self, self.model.online != online else { return }
                self.model.online = online
                self.schedulePush()
            }
        }
        m.start(queue: .main)
        monitor = m
        model.online = !Paths.simulateOffline
    }

    var activeWebView: WKWebView { game?.webView ?? launcher }

    func js(_ code: String) {
        launcher.evaluateJavaScript(code, completionHandler: nil)
    }

    func schedulePush() {
        model.updating = library.isUpdating
        model.done = library.progress.done
        model.total = library.progress.total
        model.current = library.progress.current
        model.lastUpdate = library.state.lastUpdate
        guard !pushPending else { return }
        pushPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.pushPending = false
            self.push()
        }
    }

    private func push() {
        guard let data = try? JSONSerialization.data(withJSONObject: library.uiState(online: model.online)),
              let json = String(data: data, encoding: .utf8) else { return }
        js("window.hangar && hangar.state(\(json))")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { replyHandler(nil, nil); return }
        let slug = body["slug"] as? String ?? ""
        switch type {
        case "state":
            var s = library.uiState(online: model.online)
            s["muted"] = model.muted || Paths.debugDir != nil
            replyHandler(s, nil)
            return
        case "play": play(slug)
        case "browser": play(slug, inBrowser: true)
        case "update": toggleUpdate()
        case "open":
            if let s = body["url"] as? String, let url = URL(string: s) { NSWorkspace.shared.open(url) }
        default: break
        }
        replyHandler(true, nil)
    }

    func toggleUpdate() {
        if library.isUpdating { library.cancelUpdate() } else { library.startUpdate() }
        schedulePush()
    }

    func toggleMute() {
        model.muted.toggle()
        UserDefaults.standard.set(model.muted, forKey: "muted")
        js("window.hangar && hangar.mute(\(model.muted))")
    }

    func target(for slug: String) async -> (URL, Bool)? {
        guard let p = library.project(slug) else { return nil }
        if let root = library.siteRoot(slug) {
            let port = library.port(slug)
            if await servers.ensure(port: port, root: root, isGame: true) {
                let entry = p.entry.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
                if let url = URL(string: "http://localhost:\(port)/\(entry)") { return (url, true) }
            }
        }
        if model.online, let live = p.liveURL { return (live, false) }
        return nil
    }

    func play(_ slug: String, inBrowser: Bool = false) {
        Task {
            guard let p = library.project(slug) else { return }
            guard let (url, local) = await target(for: slug) else {
                js("window.hangar && hangar.blocked('\(slug)')")
                return
            }
            if inBrowser {
                NSWorkspace.shared.open(url)
                return
            }
            library.markPlayed(slug)
            library.playingSlug = slug
            showGame(url, project: p, local: local)
        }
    }

    private func showGame(_ url: URL, project p: Project, local: Bool) {
        game?.teardown()
        let ctl = GameController(url: url, local: local, rules: Paths.simulateOffline ? rules : nil, debug: debug)
        game = ctl
        ctl.onFirstPaint = { [weak self] in
            guard let self, self.game === ctl else { return }
            self.root.reveal { [weak self] in
                guard let self, self.game === ctl else { return }
                self.launcher.isHidden = true
            }
        }
        root.show(game: ctl.webView)
        js("window.hangar && hangar.leaving()")
        model.playing = .init(slug: p.slug, name: p.name, local: local)
        updateBar()
        ctl.load()
        window?.makeFirstResponder(ctl.webView)
    }

    func back() {
        guard let ctl = game, let slug = model.playing?.slug else { return }
        game = nil
        launcher.isHidden = false
        model.playing = nil
        library.playingSlug = nil
        updateBar()
        js("window.hangar && hangar.back('\(slug)')")
        root.removeGame { ctl.teardown() }
        window?.makeFirstResponder(launcher)
        schedulePush()
    }

    func reloadGame() { game?.webView.reload() }

    func openInBrowser() {
        guard let slug = model.playing?.slug else { return }
        Task {
            if let (url, _) = await target(for: slug) { NSWorkspace.shared.open(url) }
        }
    }

    private func updateBar() {
        root.barVisible = !(model.fullscreen && model.playing != nil)
    }

    func windowDidResize(_ notification: Notification) { (window as? HangarWindow)?.layoutTrafficLights() }
    func windowDidBecomeKey(_ notification: Notification) { (window as? HangarWindow)?.layoutTrafficLights() }
    func windowDidEnterFullScreen(_ notification: Notification) {
        model.fullscreen = true
        updateBar()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        model.fullscreen = false
        updateBar()
        (window as? HangarWindow)?.layoutTrafficLights()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.allow); return }
        if url.host == "localhost" || url.scheme == "about" { decisionHandler(.allow); return }
        NSWorkspace.shared.open(url)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
}

@MainActor
final class ServerHub {
    private var servers: [Int: (HTTPServer, Site)] = [:]

    func ensure(port: Int, root: URL, isGame: Bool) async -> Bool {
        if let existing = servers[port], existing.1.root == root { return true }
        servers[port]?.0.stop()
        let site = Site(port: port, root: root, isGame: isGame)
        let server = HTTPServer(port: port) { await site.handle($0) }
        guard await server.start() else {
            hangarLog("could not listen on \(port)")
            return false
        }
        servers[port] = (server, site)
        return true
    }
}
