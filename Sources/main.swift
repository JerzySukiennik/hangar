// Hangar: app entry point and menus.
import AppKit
import WebKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var controller: WindowController?
    private var previous: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Paths.debugDir != nil { previous = NSWorkspace.shared.frontmostApplication }
        Library.shared.load()
        buildMenu()
        Task {
            let rules = Paths.simulateOffline ? await Self.offlineRules() : nil
            let c = WindowController(rules: rules)
            controller = c
            if Paths.debugDir != nil { c.window?.orderFrontRegardless() } else { c.showWindow(nil) }
            await c.start()
            if Paths.env["HANGAR_AUTOUPDATE"] == "1" { c.toggleUpdate() }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard Paths.debugDir != nil, let previous, previous != NSRunningApplication.current else { return }
        previous.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    static func offlineRules() async -> WKContentRuleList? {
        let json = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^https?://localhost[:/]"},"action":{"type":"ignore-previous-rules"}},{"trigger":{"url-filter":"^(blob|data|about):"},"action":{"type":"ignore-previous-rules"}}]"#
        return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "hangar-offline", encodedContentRuleList: json)
    }

    @objc func updateGames(_ sender: Any?) { controller?.toggleUpdate() }
    @objc func backOrClose(_ sender: Any?) {
        if controller?.model.playing != nil { controller?.back() } else { controller?.window?.performClose(sender) }
    }
    @objc func reloadGame(_ sender: Any?) {
        if controller?.model.playing != nil { controller?.reloadGame() } else { controller?.launcher.reload() }
    }
    @objc func openInBrowser(_ sender: Any?) { controller?.openInBrowser() }
    @objc func toggleSound(_ sender: Any?) { controller?.toggleMute() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let playing = controller?.model.playing != nil
        switch item.action {
        case #selector(backOrClose(_:)): item.title = playing ? "Back to Hangar" : "Close Window"
        case #selector(openInBrowser(_:)): return playing
        case #selector(updateGames(_:)): item.title = Library.shared.isUpdating ? "Stop Updating" : "Update Games"
        case #selector(toggleSound(_:)): item.title = controller?.model.muted == true ? "Turn Sound On" : "Mute Sound"
        default: break
        }
        return true
    }

    private func buildMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        let hideOthers = item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add("Hangar", [
            item("About Hangar", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
            item("Update Games", #selector(updateGames(_:)), "u"), .separator(),
            item("Hide Hangar", #selector(NSApplication.hide(_:)), "h"), hideOthers,
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""), .separator(),
            item("Quit Hangar", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("Game", [
            item("Back to Hangar", #selector(backOrClose(_:)), "w"),
            item("Reload", #selector(reloadGame(_:)), "r"),
            item("Open in Browser", #selector(openInBrowser(_:)), "o", [.command, .shift]),
        ])
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("View", [
            item("Mute Sound", #selector(toggleSound(_:)), "m", [.command, .shift]), .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        let window = NSMenuItem()
        let wm = NSMenu(title: "Window")
        wm.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        wm.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        window.submenu = wm
        main.addItem(window)
        NSApp.windowsMenu = wm
        NSApp.mainMenu = main
    }
}

if CommandLine.arguments.contains("--update") {
    MainActor.assumeIsolated {
        let lib = Library.shared
        lib.load()
        var last = -1
        lib.onChange = {
            guard lib.progress.done != last else { return }
            last = lib.progress.done
            print("\(lib.progress.done)/\(lib.progress.total) \(lib.progress.current)")
            fflush(stdout)
        }
        lib.startUpdate()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if !lib.isUpdating {
                    let failed = lib.state.games.filter { $0.value.error != nil }
                    failed.forEach { print("FAILED \($0.key): \($0.value.error ?? "")") }
                    print("DONE \(lib.state.games.values.filter { $0.installed != nil && $0.webOnly != true }.count) installed")
                    exit(0)
                }
            }
        }
    }
    RunLoop.main.run()
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
